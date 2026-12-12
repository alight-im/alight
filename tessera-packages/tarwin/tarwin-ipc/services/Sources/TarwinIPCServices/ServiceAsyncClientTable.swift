import TarwinIPC

/// One caller-pinned operation slot of an asynchronous service-client table.
/// The table owns every mutable field while the slot is inside it. Response
/// addresses are evidence of the caller's pinning promise, not ownership of
/// user memory; they let the terminal completion reconstitute exactly the
/// buffers submitted for the operation without a scan or allocation.
public struct ServiceAsyncClientCallSlot {
  var generation: UInt32 = 1
  var active = false
  var transaction: UInt64 = 0
  var ordinal: UInt64 = 0
  var responseAddress: UInt = 0
  var responseByteCapacity = 0
  var responseHandlesAddress: UInt = 0
  var responseHandleCapacity = 0
  var nextFree = -1

  public init() {}
}

/// The result of submitting through a client table. The key is the completion
/// key the transport was given; it routes the terminal packet back to the
/// operation in constant time. `noSpace` is exact backpressure before the
/// channel is entered, so no request handles have moved.
public enum ServiceAsyncClientTableSubmission: Equatable {
  case submitted(key: UInt64, transaction: UInt64)
  case noSpace
  case failed(ServiceClientFailure)
}

/// The result of completing through a client table. `unknownKey` means the
/// packet cannot be evidence of a live operation in this table and is not
/// interpreted against any response storage.
public enum ServiceAsyncClientTableCompletion: Equatable {
  case completed(key: UInt64, outcome: ServiceClientOutcome)
  case unknownKey
}

/// The result of routing one cancellation through a client table. The slot
/// deliberately stays live after the request: `Port.cancel` changes how the
/// operation ends, not the exactly-once terminal completion that ends it in
/// this table. `unknownKey` performs no transport call.
public enum ServiceAsyncClientTableCancellation: Equatable {
  case requested(key: UInt64, outcome: ServiceAsyncClientCancellation)
  case unknownKey
}

/// Exact evidence of consuming one batch of completion packets through a
/// client table. `completed` counts packets that ended a live operation,
/// including packets whose evidence was malformed; `unknownKeys` counts
/// packets the table could not attribute to a live operation. The sum is the
/// packet count when the batch ran.
public struct ServiceAsyncClientBatchCompletionReport: Equatable {
  public let completed: Int
  public let unknownKeys: Int

  @_semantics("tarwin.context.any")
  public init(completed: Int, unknownKeys: Int) {
    self.completed = completed
    self.unknownKeys = unknownKeys
  }
}

/// Exact evidence of a lifecycle cancellation sweep. The sweep is for client
/// teardown, service reconnection or another exceptional transition, not for
/// per-call routing: it visits the table's fixed slot array once. `live` is
/// how many operations it found. Every one still remains live after the
/// sweep because cancellation never replaces the terminal completion;
/// `acceptedOperations` is only the transport's exact count of in-flight
/// operations it accepted for cancellation. `alreadyTerminal` counts the
/// accepted zero answers that mean the operation was already ending, and
/// `failed` counts malformed or refused cancellation evidence.
public struct ServiceAsyncClientCancellationSweep: Equatable {
  public let live: Int
  public let requests: Int
  public let acceptedOperations: UInt64
  public let alreadyTerminal: Int
  public let failed: Int

  @_semantics("tarwin.context.any")
  public init(
    live: Int, requests: Int, acceptedOperations: UInt64, alreadyTerminal: Int,
    failed: Int
  ) {
    self.live = live
    self.requests = requests
    self.acceptedOperations = acceptedOperations
    self.alreadyTerminal = alreadyTerminal
    self.failed = failed
  }
}

/// Fixed-storage routing of concurrent asynchronous service calls.
///
/// `ServiceAsyncClient` validates one operation when the caller supplies its
/// transaction, ordinal and pinned response storage. This table is the fixed
/// production form of that caller state: slots are pinned by the composition
/// or generated client, submission mints a key containing the slot and its
/// generation, and completion indexes that key directly. There is no heap
/// allocation, transaction scan or cost proportional to unrelated live or
/// completed calls. The table has no lock; the client task or pump that owns
/// it serializes mutation, exactly as it serializes the channel adapter.
///
/// Pinning contract: for every submitted operation the request storage,
/// response byte storage and response-handle storage remain valid, mutually
/// unaliased and untouched by the caller until `complete` consumes the
/// operation's terminal completion. This is the asynchronous `Channel.call`
/// contract, not an additional table rule. A malformed transport that does
/// not actually submit after reporting `.submitted` is outside that contract.
@safe
public struct ServiceAsyncClientCallTable {
  private let slots: IPCPinnedSlab<ServiceAsyncClientCallSlot>
  private var freeHead = -1
  /// Live asynchronous operations; the ceiling is the slot count.
  public private(set) var count = 0

  /// Initialize a table over initialized slot storage pinned for its life.
  /// Nil when there is no slot or the index cannot fit in the low key word.
  // Invariant: the caller's pinning promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(slots storage: UnsafeMutableBufferPointer<ServiceAsyncClientCallSlot>) {
    guard storage.count > 0, storage.count < Int(UInt32.max) else { return nil }
    self.slots = unsafe IPCPinnedSlab(storage)
    for index in storage.indices {
      unsafe storage[index] = ServiceAsyncClientCallSlot()
      unsafe storage[index].nextFree = index + 1 < storage.count ? index + 1 : -1
    }
    freeHead = 0
  }

  public var capacity: Int {
    @_semantics("tarwin.context.any") get { slots.count }
  }

  private static func key(index: Int, generation: UInt32) -> UInt64 {
    // The low word is index + 1 so slot zero never has a zero key. The high
    // word makes reuse after a terminal completion distinct to debuggers and
    // to a client that logs keys; correctness never depends on uniqueness
    // because a Channel.call completes exactly once and the transaction is
    // validated independently.
    UInt64(generation) << 32 | UInt64(UInt32(index + 1))
  }

  private static func keyIndex(_ key: UInt64) -> Int? {
    let low = UInt32(truncatingIfNeeded: key)
    guard low != 0 else { return nil }
    return Int(low - 1)
  }

  /// The live slot `key` names, checked by index and generation.
  private func liveIndex(for key: UInt64) -> Int? {
    guard let index = Self.keyIndex(key), index < slots.count,
      slots[index].active,
      UInt32(truncatingIfNeeded: key >> 32) == slots[index].generation
    else { return nil }
    return index
  }

  private mutating func release(_ index: Int) {
    var generation = slots[index].generation &+ 1
    if generation == 0 { generation = 1 }
    slots[index].generation = generation
    slots[index].active = false
    slots[index].transaction = 0
    slots[index].ordinal = 0
    slots[index].responseAddress = 0
    slots[index].responseByteCapacity = 0
    slots[index].responseHandlesAddress = 0
    slots[index].responseHandleCapacity = 0
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
  }

  /// Allocate one operation, encode and submit it, and pin its response
  /// metadata under the key passed to the channel. A malformed generated
  /// request or exact pre-entry transport refusal releases the slot before
  /// returning; after a successful transport submission the operation remains
  /// live until its one terminal completion is consumed.
  @_semantics("tarwin.context.any")
  public mutating func submit<
    Channel: ServiceAsyncClientChannel & ~Copyable,
    Encoder: ServiceClientRequestEncoder
  >(
    channel: inout Channel,
    ordinal: UInt64,
    version: UInt32,
    protocolFlags: UInt32 = 0,
    encoder: inout Encoder,
    request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeMutableBufferPointer<UInt64>,
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>,
    deadline: UInt64
  ) -> ServiceAsyncClientTableSubmission {
    guard freeHead != -1 else { return .noSpace }
    let index = freeHead
    freeHead = slots[index].nextFree
    slots[index].nextFree = -1
    let key = Self.key(index: index, generation: slots[index].generation)
    let submitted = unsafe ServiceAsyncClient.submit(
      channel: &channel, ordinal: ordinal, version: version,
      protocolFlags: protocolFlags, encoder: &encoder,
      request: request, requestHandles: requestHandles,
      response: response, responseHandles: responseHandles,
      deadline: deadline, key: key)
    guard case .submitted(let transaction) = submitted else {
      slots[index].nextFree = freeHead
      freeHead = index
      if case .failed(let failure) = submitted { return .failed(failure) }
      return .failed(.malformedTransport)
    }

    slots[index].active = true
    slots[index].transaction = transaction
    slots[index].ordinal = ordinal
    slots[index].responseAddress = UInt(bitPattern: response.baseAddress)
    slots[index].responseByteCapacity = response.count
    slots[index].responseHandlesAddress = UInt(bitPattern: responseHandles.baseAddress)
    slots[index].responseHandleCapacity = responseHandles.count
    count += 1
    return .submitted(key: key, transaction: transaction)
  }

  /// Route one cancellation request to the live operation `key` names. The
  /// operation is not released here even when the port accepts the request:
  /// cancellation is completion ordering, and the terminal packet remains the
  /// only point at which the caller's pinned response storage may be reused.
  /// Unknown or stale keys never reach the transport.
  @_semantics("tarwin.context.any")
  public mutating func cancel<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    key: UInt64
  ) -> ServiceAsyncClientTableCancellation {
    guard liveIndex(for: key) != nil else { return .unknownKey }
    let outcome = ServiceAsyncClient.cancel(channel: &channel, key: key)
    // The table mints a distinct key for every live operation, so a correct
    // transport can accept at most one in-flight operation for it. A larger
    // count is not merely surprising evidence: it proves the transport is
    // not honoring the key contract this table depends on.
    if case .operations(let count) = outcome, count > 1 {
      return .requested(key: key, outcome: .failed(.malformedTransport))
    }
    return .requested(key: key, outcome: outcome)
  }

  /// Request cancellation of every operation live in the table. This is a
  /// lifecycle edge for teardown, service reconnection or a controlled
  /// reset: it visits the fixed slot array once and sends one cancellation
  /// for each live key. It deliberately releases no slot. Every operation
  /// still ends only when its terminal completion is consumed, so pinned
  /// response storage remains owned by those outstanding completions.
  ///
  /// `each` receives the key and validated cancellation outcome in slot
  /// order for callers that keep an exact transition audit. The returned
  /// aggregate is exact even when the callback is only observational. An
  /// impossible `.unknownKey` from the table's own live slot is contained as
  /// malformed transport evidence rather than silently treated as success.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancelAll<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    each: (UInt64, ServiceAsyncClientCancellation) -> Void
  ) -> ServiceAsyncClientCancellationSweep {
    var live = 0
    var requests = 0
    var acceptedOperations: UInt64 = 0
    var alreadyTerminal = 0
    var failed = 0
    for index in slots.indices {
      guard slots[index].active else { continue }
      live += 1
      let key = Self.key(index: index, generation: slots[index].generation)
      let outcome: ServiceAsyncClientCancellation
      switch cancel(channel: &channel, key: key) {
      case .requested(_, let routed):
        requests += 1
        outcome = routed
      case .unknownKey:
        outcome = .failed(.malformedTransport)
      }
      each(key, outcome)
      switch outcome {
      case .operations(let count):
        acceptedOperations += count
        if count == 0 { alreadyTerminal += 1 }
      case .failed:
        failed += 1
      }
    }
    return ServiceAsyncClientCancellationSweep(
      live: live, requests: requests, acceptedOperations: acceptedOperations,
      alreadyTerminal: alreadyTerminal, failed: failed)
  }

  /// The observational form of `cancelAll`, for a lifecycle edge that needs
  /// only exact aggregate evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancelAll<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel
  ) -> ServiceAsyncClientCancellationSweep {
    cancelAll(channel: &channel) { _, _ in }
  }

  /// Consume a batch of terminal packets in the order a port pump obtained
  /// them. Keys still index the table directly; batching adds no scan,
  /// transaction history or allocation. `outcomes` receives exactly one
  /// result at the same index as every packet, including `.unknownKey`.
  ///
  /// Nil means the outcome storage cannot represent the whole batch. That
  /// shape refusal happens before any packet is consumed, so a caller never
  /// has to infer whether a prefix of its input already ended operations.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func completeBatch<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    completions: UnsafeBufferPointer<PortPacket>,
    outcomes: UnsafeMutableBufferPointer<ServiceAsyncClientTableCompletion>
  ) -> ServiceAsyncClientBatchCompletionReport? {
    guard outcomes.count >= completions.count else { return nil }
    var completed = 0
    var unknownKeys = 0
    for index in completions.indices {
      let outcome = complete(channel: &channel, completion: unsafe completions[index])
      unsafe outcomes[index] = outcome
      switch outcome {
      case .completed: completed += 1
      case .unknownKey: unknownKeys += 1
      }
    }
    return ServiceAsyncClientBatchCompletionReport(
      completed: completed, unknownKeys: unknownKeys)
  }

  /// Consume the terminal packet addressed by `completion.key`. A live key
  /// identifies its slot directly; the packet is then validated against the
  /// transaction, ordinal and pinned response storage recorded at submission.
  /// The operation ends even when the packet is malformed transport evidence,
  /// because Channel.call owes exactly one terminal completion and waiting for
  /// a second would strand the operation. Unknown or stale keys move nothing.
  @_semantics("tarwin.context.any")
  public mutating func complete<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    completion: PortPacket
  ) -> ServiceAsyncClientTableCompletion {
    guard let index = liveIndex(for: completion.key) else { return .unknownKey }

    let transaction = slots[index].transaction
    let ordinal = slots[index].ordinal
    let responseAddress = slots[index].responseAddress
    let responseCapacity = slots[index].responseByteCapacity
    let handlesAddress = slots[index].responseHandlesAddress
    let handleCapacity = slots[index].responseHandleCapacity
    guard let responseBase = unsafe UnsafeMutableRawPointer(bitPattern: responseAddress)
    else {
      release(index)
      return .completed(key: completion.key, outcome: .failed(.malformedTransport))
    }
    let response = unsafe UnsafeRawBufferPointer(start: responseBase, count: responseCapacity)
    let handles = unsafe UnsafeMutableBufferPointer<UInt64>(
      start: unsafe UnsafeMutablePointer<UInt64>(bitPattern: handlesAddress), count: handleCapacity)
    let outcome = unsafe ServiceAsyncClient.complete(
      channel: &channel, completion: completion, transaction: transaction,
      ordinal: ordinal, response: response, responseHandles: handles)
    let key = completion.key
    release(index)
    return .completed(key: key, outcome: outcome)
  }
}
