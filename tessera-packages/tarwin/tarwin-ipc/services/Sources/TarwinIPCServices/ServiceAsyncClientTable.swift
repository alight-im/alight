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
  /// Lifecycle epoch at submission. Epoch evidence is exact client routing
  /// state, not transport ownership: a retiring operation still completes
  /// exactly once on the key and transaction it was submitted with.
  var epoch: UInt64 = 0
  /// Whether a lifecycle boundary has sealed this operation into the drain
  /// of an older epoch or of the closed table.
  var retiring = false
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
  /// The table is terminally closed. No request was encoded and no request
  /// handles moved; unlike `noSpace`, later capacity cannot change this
  /// answer because the lifecycle edge is not reversible.
  case closed
  case failed(ServiceClientFailure)
}

/// The result of completing through a client table. `unknownKey` means the
/// packet cannot be evidence of a live operation in this table and is not
/// interpreted against any response storage. A completed operation carries
/// the lifecycle evidence captured before its slot was released: after this
/// result the key is stale, so without that terminal evidence a reconnection
/// owner could not distinguish the drain of an old epoch from completion of
/// replacement work.
public enum ServiceAsyncClientTableCompletion: Equatable {
  case completed(
    key: UInt64, outcome: ServiceClientOutcome,
    lifecycle: ServiceAsyncClientOperationLifecycle)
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
/// packets the table could not attribute to a live operation. Their sum is
/// the packet count when the batch ran. `retiringCompleted` is the subset of
/// completed operations already sealed behind an epoch or close boundary.
/// `newlyDrained` is the exact drain edge: the batch began with retiring
/// operations outstanding and left none. It is not merely the drained state —
/// a batch consumed while no retirement exists, or after an earlier batch
/// already emptied the drain, does not create a second lifecycle edge.
public struct ServiceAsyncClientBatchCompletionReport: Equatable {
  public let completed: Int
  public let unknownKeys: Int
  public let retiringCompleted: Int
  public let newlyDrained: Bool

  @_semantics("tarwin.context.any")
  public init(
    completed: Int, unknownKeys: Int, retiringCompleted: Int, newlyDrained: Bool
  ) {
    self.completed = completed
    self.unknownKeys = unknownKeys
    self.retiringCompleted = retiringCompleted
    self.newlyDrained = newlyDrained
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

/// The lifecycle state of the whole asynchronous client table. `live` is
/// every operation whose terminal completion is still owed. `retiring` is
/// the subset sealed behind an epoch boundary or terminal close; a retiring
/// operation never loses its response-storage ownership until that completion
/// is consumed. `drained` means no retiring operation remains. Operations of
/// the current epoch do not count against it: a reconnection drain is exact
/// evidence about the old service epoch, not a demand that the replacement
/// epoch stop accepting work.
public struct ServiceAsyncClientLifecycleState: Equatable {
  public let epoch: UInt64
  public let live: Int
  public let retiring: Int
  public let accepting: Bool

  public var drained: Bool { retiring == 0 }

  @_semantics("tarwin.context.any")
  public init(epoch: UInt64, live: Int, retiring: Int, accepting: Bool) {
    self.epoch = epoch
    self.live = live
    self.retiring = retiring
    self.accepting = accepting
  }
}

/// The lifecycle evidence of one live operation. Nil from the query means
/// the key is stale or unknown. `retiring` means an epoch boundary or close
/// has already requested cancellation of the operation; `epoch` is the
/// client epoch in which it was submitted.
public struct ServiceAsyncClientOperationLifecycle: Equatable {
  public let epoch: UInt64
  public let retiring: Bool

  @_semantics("tarwin.context.any")
  public init(epoch: UInt64, retiring: Bool) {
    self.epoch = epoch
    self.retiring = retiring
  }
}

/// Exact evidence of starting a new service epoch. `newlyRetiring` counts
/// operations that crossed a retiring boundary for the first time; operations
/// already retiring from an older boundary are not counted twice but are
/// still included in the cancellation sweep, so a transition can retry a
/// cancellation the previous transport refused. `retiring` is the total
/// drain obligation after the boundary.
public struct ServiceAsyncClientEpochTransition: Equatable {
  public let epoch: UInt64
  public let newlyRetiring: Int
  public let retiring: Int
  public let cancellation: ServiceAsyncClientCancellationSweep

  @_semantics("tarwin.context.any")
  public init(
    epoch: UInt64, newlyRetiring: Int, retiring: Int,
    cancellation: ServiceAsyncClientCancellationSweep
  ) {
    self.epoch = epoch
    self.newlyRetiring = newlyRetiring
    self.retiring = retiring
    self.cancellation = cancellation
  }
}

/// Exact evidence of closing a client table. The first close is terminal for
/// submissions; later close calls are cancellation retries for operations
/// whose terminal packets are still outstanding, not new lifecycle edges.
public struct ServiceAsyncClientCloseTransition: Equatable {
  public let newlyClosed: Bool
  public let epoch: UInt64
  public let newlyRetiring: Int
  public let retiring: Int
  public let cancellation: ServiceAsyncClientCancellationSweep

  @_semantics("tarwin.context.any")
  public init(
    newlyClosed: Bool, epoch: UInt64, newlyRetiring: Int, retiring: Int,
    cancellation: ServiceAsyncClientCancellationSweep
  ) {
    self.newlyClosed = newlyClosed
    self.epoch = epoch
    self.newlyRetiring = newlyRetiring
    self.retiring = retiring
    self.cancellation = cancellation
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
/// Lifecycle epochs are client ownership boundaries, not transport generation
/// numbers. `beginEpoch` is the reconnection edge: it seals the operations
/// already live into a constant-time retirement count while new work may be
/// submitted for the replacement epoch. `close` is terminal for submissions.
/// Neither edge changes exactly-once completion ownership. Retirement is
/// drain evidence only; every old operation still owns its pinned response
/// storage until its terminal packet is consumed and validated.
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
  /// Live operations sealed behind an epoch boundary or terminal close.
  /// Maintained incrementally at slot release; reading it never scans.
  public private(set) var retiringCount = 0
  private var currentEpoch: UInt64 = 1
  private var acceptingSubmissions = true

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

  /// The exact lifecycle state of the table. This is constant-time evidence
  /// over the same fixed slots as submission and completion.
  public var lifecycle: ServiceAsyncClientLifecycleState {
    @_semantics("tarwin.context.any") get {
      ServiceAsyncClientLifecycleState(
        epoch: currentEpoch, live: count, retiring: retiringCount,
        accepting: acceptingSubmissions)
    }
  }

  /// The lifecycle evidence of the live operation `key` names, or nil for a
  /// stale or unknown key. Reading it never exposes or mutates response
  /// storage.
  @_semantics("tarwin.context.any")
  public func operationLifecycle(for key: UInt64) -> ServiceAsyncClientOperationLifecycle? {
    guard let index = liveIndex(for: key) else { return nil }
    return ServiceAsyncClientOperationLifecycle(
      epoch: slots[index].epoch, retiring: slots[index].retiring)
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
    if slots[index].retiring { retiringCount -= 1 }
    slots[index].epoch = 0
    slots[index].retiring = false
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
  }

  /// Mark every live operation that is not already retiring as part of the
  /// drain of the lifecycle boundary being made. Returns only newly marked
  /// operations; a repeated boundary never double-counts an older one.
  private mutating func retireLiveOperations() -> Int {
    var newly = 0
    for index in slots.indices {
      guard slots[index].active, !slots[index].retiring else { continue }
      slots[index].retiring = true
      newly += 1
    }
    retiringCount += newly
    return newly
  }

  private mutating func advanceEpoch() {
    currentEpoch = currentEpoch &+ 1
    if currentEpoch == 0 { currentEpoch = 1 }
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
    guard acceptingSubmissions else { return .closed }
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
    slots[index].epoch = currentEpoch
    slots[index].retiring = false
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

  /// Begin a new service epoch, sealing every operation of older epochs into
  /// the retirement drain and requesting cancellation of all of them. This is
  /// the reconnection boundary: after it returns, the owner can replace its
  /// channel adapter and keep submitting work of the new epoch while the old
  /// epoch's terminal completions drain. Retirement never releases a slot or
  /// publishes a completion; pinned response storage remains owned until each
  /// old operation's one terminal packet is consumed.
  ///
  /// The cancellation sweep deliberately covers operations already retiring
  /// from an older epoch as well as the ones this boundary newly seals. A
  /// transport refusal is therefore retryable at the next lifecycle boundary
  /// without making the earlier operation look current again. Nil means the
  /// table is terminally closed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func beginEpoch<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    each: (UInt64, ServiceAsyncClientCancellation) -> Void
  ) -> ServiceAsyncClientEpochTransition? {
    guard acceptingSubmissions else { return nil }
    let newly = retireLiveOperations()
    advanceEpoch()
    let sweep = cancelAll(channel: &channel, each: each)
    return ServiceAsyncClientEpochTransition(
      epoch: currentEpoch, newlyRetiring: newly, retiring: retiringCount,
      cancellation: sweep)
  }

  /// The observational form of `beginEpoch`, for a reconnection edge that
  /// needs only exact aggregate evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func beginEpoch<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel
  ) -> ServiceAsyncClientEpochTransition? {
    beginEpoch(channel: &channel) { _, _ in }
  }

  /// Terminally close the table to new submissions and request cancellation
  /// of every live operation. The first close is a lifecycle edge; subsequent
  /// calls are exact cancellation retries for still-outstanding operations.
  /// Neither form releases a slot: only terminal completion consumption does,
  /// so teardown cannot reuse response storage early even when every
  /// cancellation request was accepted.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func close<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    each: (UInt64, ServiceAsyncClientCancellation) -> Void
  ) -> ServiceAsyncClientCloseTransition {
    let newlyClosed = acceptingSubmissions
    acceptingSubmissions = false
    let newly = retireLiveOperations()
    if newlyClosed { advanceEpoch() }
    let sweep = cancelAll(channel: &channel, each: each)
    return ServiceAsyncClientCloseTransition(
      newlyClosed: newlyClosed, epoch: currentEpoch, newlyRetiring: newly,
      retiring: retiringCount, cancellation: sweep)
  }

  /// The observational form of `close`, for teardown that needs only exact
  /// aggregate evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func close<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel
  ) -> ServiceAsyncClientCloseTransition {
    close(channel: &channel) { _, _ in }
  }

  /// Request cancellation of every operation live in the table. This is the
  /// transport sweep primitive used by lifecycle edges: it visits the fixed
  /// slot array once and sends one cancellation for each live key. It does
  /// not itself open a service epoch or close the table; `beginEpoch` and
  /// `close` own those lifecycle transitions and their exact retirement
  /// accounting. The sweep deliberately releases no slot. Every operation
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
  /// result at the same index as every packet, including `.unknownKey`; every
  /// completed result carries the operation lifecycle captured before its
  /// slot was released, and the returned aggregate exposes the batch's exact
  /// retirement count and drain edge.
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
    let retiringAtStart = retiringCount
    var completed = 0
    var unknownKeys = 0
    var retiringCompleted = 0
    for index in completions.indices {
      let outcome = complete(channel: &channel, completion: unsafe completions[index])
      unsafe outcomes[index] = outcome
      switch outcome {
      case .completed(_, _, let lifecycle):
        completed += 1
        if lifecycle.retiring { retiringCompleted += 1 }
      case .unknownKey: unknownKeys += 1
      }
    }
    return ServiceAsyncClientBatchCompletionReport(
      completed: completed, unknownKeys: unknownKeys,
      retiringCompleted: retiringCompleted,
      newlyDrained: retiringAtStart != 0 && retiringCount == 0)
  }

  /// Consume the terminal packet addressed by `completion.key`. A live key
  /// identifies its slot directly; the packet is then validated against the
  /// transaction, ordinal and pinned response storage recorded at submission.
  /// The operation ends even when the packet is malformed transport evidence,
  /// because Channel.call owes exactly one terminal completion and waiting for
  /// a second would strand the operation. Unknown or stale keys move nothing.
  /// The lifecycle in a completed result is terminal evidence captured before
  /// release; querying the same key afterward correctly answers nil because
  /// the operation no longer exists.
  @_semantics("tarwin.context.any")
  public mutating func complete<Channel: ServiceAsyncClientChannel & ~Copyable>(
    channel: inout Channel,
    completion: PortPacket
  ) -> ServiceAsyncClientTableCompletion {
    guard let index = liveIndex(for: completion.key) else { return .unknownKey }

    let transaction = slots[index].transaction
    let ordinal = slots[index].ordinal
    let lifecycle = ServiceAsyncClientOperationLifecycle(
      epoch: slots[index].epoch, retiring: slots[index].retiring)
    let responseAddress = slots[index].responseAddress
    let responseCapacity = slots[index].responseByteCapacity
    let handlesAddress = slots[index].responseHandlesAddress
    let handleCapacity = slots[index].responseHandleCapacity
    guard let responseBase = unsafe UnsafeMutableRawPointer(bitPattern: responseAddress)
    else {
      release(index)
      return .completed(
        key: completion.key, outcome: .failed(.malformedTransport), lifecycle: lifecycle)
    }
    let response = unsafe UnsafeRawBufferPointer(start: responseBase, count: responseCapacity)
    let handles = unsafe UnsafeMutableBufferPointer<UInt64>(
      start: unsafe UnsafeMutablePointer<UInt64>(bitPattern: handlesAddress), count: handleCapacity)
    let outcome = unsafe ServiceAsyncClient.complete(
      channel: &channel, completion: completion, transaction: transaction,
      ordinal: ordinal, response: response, responseHandles: handles)
    let key = completion.key
    release(index)
    return .completed(key: key, outcome: outcome, lifecycle: lifecycle)
  }
}
