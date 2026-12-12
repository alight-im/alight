/// User-memory locations chosen by the caller for one asynchronous
/// Channel.call. They are stored as integers only: the syscall provider owns
/// pinning, copying and handle installation, while this table owns the
/// exactly-once transaction state machine.
public struct ChannelCallResponse: Equatable {
  /// Kernel koid of the process whose handle table and address space own the
  /// response outputs. The provider needs it when a reply arrives on another
  /// process's thread; the value is never user-supplied at match time.
  public let process: UInt64
  /// User address of the response byte output range.
  public let bytesAddress: UInt64
  /// Capacity of the response byte output range.
  public let byteCapacity: UInt64
  /// User address of the response handle-name output array.
  public let handlesAddress: UInt64
  /// Capacity of the response handle-name output array.
  public let handleCapacity: UInt64

  /// Capture the caller-owned response destinations. The initializer stores
  /// addresses only; pinning and validation belong to the syscall provider.
  public init(
    process: UInt64, bytesAddress: UInt64, byteCapacity: UInt64,
    handlesAddress: UInt64, handleCapacity: UInt64
  ) {
    self.process = process
    self.bytesAddress = bytesAddress
    self.byteCapacity = byteCapacity
    self.handlesAddress = handlesAddress
    self.handleCapacity = handleCapacity
  }
}

/// A live call removed by response matching, timeout, cancellation or peer
/// close. `operation` is the completion-port reservation whose ownership now
/// passes to the provider; it must finish or finish-cancel it exactly once.
public struct PendingChannelCall: Equatable {
  /// The service-wire transaction identifier of the removed call.
  public let transaction: UInt64
  /// The call's absolute deadline.
  public let deadline: UInt64
  /// KOID of the completion port reserved for this call.
  public let port: UInt64
  /// The caller's completion key.
  public let key: UInt64
  /// The completion-port reservation now owned by the removing provider.
  public let operation: PortOperation
  /// The caller-owned response destinations captured at submission.
  public let response: ChannelCallResponse

  /// Assemble the complete state of a removed call.
  public init(
    transaction: UInt64, deadline: UInt64, port: UInt64, key: UInt64,
    operation: PortOperation, response: ChannelCallResponse
  ) {
    self.transaction = transaction
    self.deadline = deadline
    self.port = port
    self.key = key
    self.operation = operation
    self.response = response
  }
}

/// The stable completion-work identity of one activated asynchronous call.
/// `source` is the channel end KOID stored in the port operation and
/// `transaction` the service-wire transaction; together they are the exact
/// key a scheduler-donation table can use without depending on the port's
/// private slot token. `port` is the completion port reserved for the call.
public struct ChannelCallCompletionWork: Equatable {
  public let port: UInt64
  public let source: UInt64
  public let transaction: UInt64

  public init(port: UInt64, source: UInt64, transaction: UInt64) {
    self.port = port
    self.source = source
    self.transaction = transaction
  }
}

/// Reservation state returned before a request becomes visible. `attachment`
/// is the opaque token the provider passes as the completion operation's
/// attachment; generation bits make attachments left behind by a reused slot
/// inert. The reservation is copyable only so it can cross composer function
/// boundaries: copying it cannot double-activate or double-abandon a call
/// because the table state remains authoritative.
public struct ChannelCallReservation: Equatable {
  /// Opaque generation-checked token to place in the paired completion
  /// operation's attachment.
  public let attachment: UInt64
  fileprivate let index: Int
  fileprivate let generation: UInt32
  fileprivate let transactionToken: UInt64

  fileprivate init(attachment: UInt64, index: Int, generation: UInt32, transactionToken: UInt64) {
    self.attachment = attachment
    self.index = index
    self.generation = generation
    self.transactionToken = transactionToken
  }
}

/// Fixed per-endpoint slot storage. The response fields and the completion
/// operation stay outside ServiceTransactionSlot so the transaction matcher
/// remains reusable by providers with different response representations.
public struct ChannelCallSlot {
  var generation: UInt32 = 0
  /// Occupied means the transaction is reserved in the transaction table.
  /// Attached means a completion-port operation has been paired with it and
  /// the request may become visible to the peer.
  var occupied = false
  var attached = false
  var transactionToken: UInt64 = 0
  var operation: PortOperation?
  var response = ChannelCallResponse(
    process: 0, bytesAddress: 0, byteCapacity: 0, handlesAddress: 0, handleCapacity: 0)
  var nextFree = -1

  /// Create zeroed fixed slot storage for a freshly allocated endpoint slab.
  public init() {}
}

/// The outcome of reserving one asynchronous `Channel.call` transaction
/// before the request can be observed (IP-005). `expired` means the
/// deadline had already passed at submission: nothing is sent and the call
/// completes at once rather than occupying a slot. `duplicate` means the
/// transaction id is already live on this end.
public enum ChannelCallBeginResult: Equatable {
  /// The transaction was reserved; the value must be activated or abandoned.
  case reserved(ChannelCallReservation)
  /// The transaction identifier cannot be used by the service wire.
  case invalidTransaction
  /// The response destination has no owning process identity.
  case invalidProcess
  /// The transaction identifier is already live on this endpoint.
  case duplicate
  /// No fixed transaction or response slot is free.
  case noSpace
  /// The deadline had already passed at submission time.
  case expired
}

/// The outcome of matching one reply against the outstanding calls of an
/// end. `matched` consumes the call and yields its pending completion work;
/// `expired` means the matching call had already passed its deadline, so
/// the reply is discarded and the call ends as Timeout instead. `none`
/// leaves the reply as ordinary channel input.
public enum ChannelCallMatch: Equatable {
  /// The transaction does not name an outstanding asynchronous call.
  case none
  /// The reply matched and consumed a live call.
  case matched(PendingChannelCall)
  /// The transaction matched a call whose deadline had already passed; the
  /// reply is discarded and the call completes as a timeout.
  case expired(PendingChannelCall)
}

/// Per-endpoint asynchronous Channel.call owner. It composes the bounded
/// transaction matcher with a same-sized fixed array of response/completion
/// slots. There is no response copy in the kernel table and no operation may
/// be completed twice: the removal path that wins consumes both the
/// transaction-table entry and the paired completion reservation before any
/// user-memory or scheduler action is attempted.
///
/// Composition order is deliberate:
/// 1. `begin` reserves the transaction before the request can be observed;
/// 2. the provider reserves a completion operation using `attachment`;
/// 3. `activate` atomically pairs the two under the channel lock;
/// 4. only then is the request written or directly delivered.
/// A failed completion reservation uses `abandon`; a failed send after
/// activation is just an ordinary error completion for the activated call.
public struct ChannelCallTable: ~Copyable {
  private var transactions: ServiceTransactionTable
  private let slots: IPCPinnedSlab<ChannelCallSlot>
  private var freeHead = -1
  public private(set) var count = 0

  // Invariant: `calls` is pinned storage that outlives this table and is
  // never touched outside it; each element is already initialized by the
  // caller as a `ChannelCallSlot`. `transactions` carries the same contract
  // into `ServiceTransactionTable`.
  public init?(
    transactions: UnsafeMutableBufferPointer<ServiceTransactionSlot>,
    calls: UnsafeMutableBufferPointer<ChannelCallSlot>
  ) {
    let hasBase = unsafe calls.baseAddress != nil
    let transactionTable = unsafe ServiceTransactionTable(slots: transactions)
    guard let transactions = transactionTable,
      transactions.capacity == calls.count, hasBase
    else { return nil }
    self.transactions = transactions
    unsafe self.slots = IPCPinnedSlab(calls)
    for index in calls.indices {
      unsafe calls[index].nextFree = index + 1 == calls.count ? -1 : index + 1
    }
    freeHead = 0
  }

  /// The fixed maximum number of asynchronous calls live on this endpoint.
  public var capacity: Int { slots.count }
  /// The earliest deadline among live calls, or nil when none is live.
  public var nextDeadline: UInt64? { transactions.nextDeadline }

  private func attachment(index: Int, generation: UInt32) -> UInt64 {
    UInt64(generation) << 32 | UInt64(UInt32(index))
  }

  private func decode(_ attachment: UInt64) -> (index: Int, generation: UInt32) {
    (
      Int(UInt32(truncatingIfNeeded: attachment)),
      UInt32(truncatingIfNeeded: attachment >> 32)
    )
  }

  /// Begin a call before the request is visible. A transaction remains
  /// reserved even if the direct-switch handoff runs the server immediately;
  /// no response can therefore arrive before the matcher knows about it.
  /// Validation precedence is fixed before the end's capacity is measured:
  /// ownership-shape evidence, then an already-passed deadline, then a
  /// duplicate live transaction, and only then the end's call bound.
  /// Validation never consumes capacity, including when the end is full.
  public mutating func begin(
    transaction: UInt64, deadline: UInt64, port: UInt64, key: UInt64,
    response: ChannelCallResponse, now: UInt64
  ) -> ChannelCallBeginResult {
    guard response.process != 0 else { return .invalidProcess }
    // Validation never consumes end capacity. The transaction table already
    // orders an expired deadline and then a duplicate before its own slot
    // measurement; because its fixed extent is the same extent as the outer
    // response slots, reaching `.noSpace` there is exactly this end's
    // post-validation capacity refusal. Choosing the outer slot here is not
    // consumption: it is committed only after `.opened`.
    let index = freeHead
    var generation: UInt32 = 0
    var context: UInt64 = 0
    if index >= 0 {
      generation = slots[index].generation &+ 1
      if generation == 0 { generation = 1 }
      context = attachment(index: index, generation: generation)
    }
    switch transactions.open(
      transaction: transaction, deadline: deadline, port: port, key: key,
      context: context, now: now)
    {
    case .opened(let transactionToken):
      precondition(index >= 0, "transaction storage and response storage diverged")
      freeHead = slots[index].nextFree
      slots[index].nextFree = -1
      slots[index].generation = generation
      slots[index].occupied = true
      slots[index].attached = false
      slots[index].transactionToken = transactionToken
      slots[index].operation = nil
      slots[index].response = response
      count += 1
      return .reserved(
        ChannelCallReservation(
          attachment: context, index: index, generation: generation,
          transactionToken: transactionToken))
    case .invalidTransaction: return .invalidTransaction
    case .duplicate: return .duplicate
    case .noSpace: return .noSpace
    case .expired: return .expired
    }
  }

  /// Abandon a transaction whose completion operation could not be reserved.
  /// Once activation succeeds this method rejects the reservation: the
  /// operation-owning completion path is then the only way out.
  @discardableResult
  public mutating func abandon(_ reservation: ChannelCallReservation) -> Bool {
    guard valid(reservation), slots[reservation.index].occupied,
      !slots[reservation.index].attached,
      transactions.cancel(token: reservation.transactionToken) != nil
    else { return false }
    release(reservation.index)
    return true
  }

  /// Pair the completion operation with the reserved transaction. The port's
  /// token must carry the attachment chosen by `begin`; equality of the whole
  /// operation is checked on later cancellation too, so a stale attachment
  /// cannot steal a newer call after slot reuse.
  @discardableResult
  public mutating func activate(
    _ reservation: ChannelCallReservation, operation: PortOperation
  ) -> Bool {
    guard valid(reservation), slots[reservation.index].occupied,
      !slots[reservation.index].attached,
      slots[reservation.index].transactionToken == reservation.transactionToken,
      operation.attachment == reservation.attachment
    else { return false }
    slots[reservation.index].operation = operation
    slots[reservation.index].attached = true
    return true
  }

  private func valid(_ reservation: ChannelCallReservation) -> Bool {
    reservation.index >= 0 && reservation.index < slots.count
      && slots[reservation.index].generation == reservation.generation
      && reservation.generation != 0
  }

  private mutating func release(_ index: Int) {
    slots[index].occupied = false
    slots[index].attached = false
    slots[index].transactionToken = 0
    slots[index].operation = nil
    slots[index].response = ChannelCallResponse(
      process: 0, bytesAddress: 0, byteCapacity: 0, handlesAddress: 0, handleCapacity: 0)
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
  }

  private mutating func takeOuter(_ service: PendingServiceCall) -> PendingChannelCall {
    let token = decode(service.context)
    precondition(
      token.index >= 0 && token.index < slots.count && token.generation != 0,
      "transaction context does not denote a channel-call slot")
    precondition(
      slots[token.index].occupied && slots[token.index].attached,
      "transaction removed before its completion operation was attached")
    guard let operation = slots[token.index].operation else {
      preconditionFailure("channel call lost its completion operation")
    }
    let pending = PendingChannelCall(
      transaction: service.transaction, deadline: service.deadline,
      port: service.port, key: service.key,
      operation: operation, response: slots[token.index].response)
    release(token.index)
    return pending
  }

  /// Non-consuming exact-match probe. Transport-level validation of a
  /// candidate response runs between this probe and `matchResponse` under
  /// the same channel lock; an invalid write never consumes the call it
  /// tried to answer.
  public func wouldMatchResponse(transaction: UInt64) -> Bool {
    transactions.contains(transaction: transaction)
  }

  /// Non-consuming lookup of the completion-work identity of an activated
  /// transaction. Nil means the transaction is absent, still only reserved,
  /// or internally inconsistent; in the last case the table refuses to mint
  /// a second identity rather than guessing from partial slot state. The
  /// caller holds the endpoint's channel lock across lookup and use.
  public func completionWork(for transaction: UInt64) -> ChannelCallCompletionWork? {
    guard let service = transactions.lookup(transaction: transaction) else { return nil }
    let token = decode(service.context)
    guard token.generation != 0, token.index >= 0, token.index < slots.count,
      slots[token.index].occupied, slots[token.index].attached,
      slots[token.index].generation == token.generation,
      let operation = slots[token.index].operation
    else { return nil }
    return ChannelCallCompletionWork(
      port: service.port, source: operation.source, transaction: transaction)
  }

  /// Consume the response's transaction if it names a live call. Expiry wins
  /// over response delivery at the same instant, matching Channel.call's
  /// deadline semantics; in both cases the transaction is removed exactly
  /// once before the provider touches response memory.
  public mutating func matchResponse(transaction: UInt64, now: UInt64) -> ChannelCallMatch {
    switch transactions.match(transaction: transaction, now: now) {
    case .none: return .none
    case .matched(let service): return .matched(takeOuter(service))
    case .expired(let service): return .expired(takeOuter(service))
    }
  }

  /// Completion-port cancellation callback. The attachment is only a lookup
  /// hint; the operation itself must be the operation stored at activation.
  public mutating func cancelOperation(_ operation: PortOperation) -> PendingChannelCall? {
    let token = decode(operation.attachment)
    guard token.generation != 0, token.index >= 0, token.index < slots.count,
      slots[token.index].occupied, slots[token.index].attached,
      slots[token.index].generation == token.generation,
      slots[token.index].operation == operation
    else { return nil }
    let response = slots[token.index].response
    guard let service = transactions.cancel(token: slots[token.index].transactionToken)
    else { return nil }
    let pending = PendingChannelCall(
      transaction: service.transaction, deadline: service.deadline,
      port: service.port, key: service.key,
      operation: operation, response: response)
    release(token.index)
    return pending
  }

  /// Remove one expired call. Repeat until nil; every returned operation is
  /// independently owned and must be finished with Timeout exactly once.
  public mutating func takeExpired(now: UInt64) -> PendingChannelCall? {
    guard let service = transactions.takeExpired(now: now) else { return nil }
    return takeOuter(service)
  }

  /// Peer close consumes every outstanding call. Repeat until nil and finish
  /// each operation with PeerClosed; queued unrelated messages remain normal
  /// channel input under the channel close-draining rules.
  public mutating func takePeerClosed() -> PendingChannelCall? {
    guard let service = transactions.takePeerClosed() else { return nil }
    return takeOuter(service)
  }
}
