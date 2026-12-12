/// The three answers a debugger can give to one offered synchronous
/// exception. The raw scalar values are the exact public
/// `Debug.answerException` vocabulary: zero leaves the exception unhandled,
/// one resumes the thread and two terminates it.
public enum ExceptionExchangeResponse: UInt64, Equatable, Sendable {
  case unhandled = 0
  case resumeThread = 1
  case terminateThread = 2

  /// Convert an already scalar-width-validated public response word. Values
  /// outside zero through two are malformed input and have no exchange
  /// meaning.
  public init?(scalar: UInt64) {
    self.init(rawValue: scalar)
  }

  /// The exact public scalar spelling of this response.
  public var scalar: UInt64 { rawValue }
}

/// Terminal or transitional state an occupied exchange reaches before its
/// owner closes the wait-slot record. `.pending` is the state after opening
/// and is also the exact end state when an offer never reaches the wait;
/// `.stopping` is interruption of the faulting thread, never a handler
/// answer.
public enum ExceptionExchangeEndState: Equatable, Sendable {
  case pending
  case unhandled
  case resumeThread
  case terminateThread
  case stopping

  /// The exact routing meaning of this end state. Pending is reachable as an
  /// end state only when the offer never reached the wait or the owner closed
  /// before settlement, so it continues to the next lane exactly like an
  /// unhandled answer. Stopping is deliberately not termination: it is the
  /// independent execution-stop interruption defined by exception routing.
  public var exceptionHandlerResult: ExceptionHandlerResult {
    switch self {
    case .pending, .unhandled: .unavailable
    case .resumeThread: .resumeThread
    case .terminateThread: .terminateThread
    case .stopping: .waitStopped
    }
  }
}

/// Opaque exact-generation ownership token for one occupied exchange slot.
/// The execution owner uses the token to interrupt or close the wait-slot
/// record it opened. A stale token can never name a later occupant because
/// recycling advances the generation and exhaustion retires the slot.
public struct ExceptionExchangeToken: Equatable, Sendable {
  let slot: Int
  let generation: UInt32
}

/// Reason an exchange cannot open. Keeping refusal separate from success
/// makes the once-only issuance edge total without giving refusal outcomes an
/// impossible token or serial.
public enum ExceptionExchangeOpenIssue: Equatable, Sendable {
  /// Thread or handler object identity was zero. Neither zero identity can be
  /// exact answer evidence.
  case invalidIdentity
  /// The thread already owns an unclosed exchange record. A thread cannot be
  /// waiting for two synchronous exception decisions at once.
  case duplicateThread
  /// Every fixed exchange record is occupied or retired.
  case capacityExhausted
  /// The nonzero serial numbering reached its terminal exhausted state.
  case serialExhausted
}

public enum ExceptionExchangeOpenOutcome: Equatable, Sendable {
  /// The exchange occupies one fixed slot and carries a nonzero never-reused
  /// serial. The owner must eventually close the returned token even when the
  /// channel offer is refused before the thread can wait.
  case opened(token: ExceptionExchangeToken, serial: UInt64)
  /// No storage state or serial numbering was mutated.
  case refused(ExceptionExchangeOpenIssue)
}

public enum ExceptionExchangeAnswerOutcome: Equatable, Sendable {
  /// The exact pending `(thread, exchange, handler)` triple was settled once.
  case settled
  /// No pending exchange has exactly that triple. A wrong thread, stale or
  /// zero serial, wrong handler, repeated answer or already settled exchange
  /// is indistinguishably absent and mutates nothing.
  case notFound
}

public enum ExceptionExchangeInterruptionOutcome: Equatable, Sendable {
  /// The pending exchange was interrupted because the faulting thread was
  /// told to stop while waiting.
  case stopping
  /// The exact exchange exists but already has an answer or interruption.
  case notPending
  /// The token does not name the live generation of the slot.
  case invalidToken
}

public enum ExceptionExchangeCloseOutcome: Equatable, Sendable {
  /// The record was unlinked and its slot recycled or retired. The carried
  /// state is exact: `.pending` means the owner closed before any settlement
  /// (the normal offer-refusal cleanup path), while the other states are the
  /// answer or interruption the waiter observed.
  case closed(ExceptionExchangeEndState)
  case invalidToken
}

/// Fixed storage of one exception exchange. The table owns all fields; the
/// public initializer merely lets callers pin zero-valued backing storage of
/// the right type.
public struct ExceptionExchangeSlot {
  fileprivate static var free: UInt8 { 0 }
  fileprivate static var live: UInt8 { 1 }
  fileprivate static var tombstone: UInt8 { 2 }

  fileprivate static var endPending: UInt8 { 0 }
  fileprivate static var endUnhandled: UInt8 { 1 }
  fileprivate static var endResume: UInt8 { 2 }
  fileprivate static var endTerminate: UInt8 { 3 }
  fileprivate static var endStopping: UInt8 { 4 }

  fileprivate var state: UInt8 = ExceptionExchangeSlot.free
  fileprivate var generation: UInt32 = 1
  fileprivate var thread: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var handler: UInt64 = 0
  fileprivate var end: UInt8 = ExceptionExchangeSlot.endPending
  fileprivate var nextOfThread = -1
  fileprivate var nextOfHandler = -1
  fileprivate var nextFree = -1

  public init() {}
}

/// Fixed-capacity exact owner of exception-exchange identity and settlement.
///
/// Tarwin §11.4 makes an exception offer a once-only decision: the handler
/// that received the offer may resume the thread, terminate it, or decline it
/// exactly once. This table owns the evidence needed for that rule without
/// owning channel transport or sleep scheduling. Opening allocates one fixed
/// record and issues a nonzero never-reused serial through
/// `ExceptionExchangeSerialIssuer`; answering succeeds only when thread koid,
/// serial and handler koid all match one pending record; closing unlinks the
/// exact generationed wait-slot record after the execution owner has consumed
/// its end state.
///
/// Records live in caller-pinned storage. Thread lookup and answer matching
/// use a hash chain keyed by thread koid, while handler-vanished fanout uses
/// a second hash chain keyed by handler koid. No operation scans unrelated
/// fixed capacity: opening consumes a free-chain head, answering follows only
/// the thread bucket chain, handler closure follows only the handler bucket
/// chain, and closing unlinks the two chains directly. Hash collisions remain
/// correct because every chain node carries its complete identity.
///
/// The table deliberately does not put a thread to sleep and does not send an
/// offer. Those effects belong to the scheduler/IPC owners, which must be
/// serialized around the same exchange lock in a production composition. In
/// particular an answer is a settlement edge rather than a completed wake;
/// close is the execution owner's exact edge that retires the wait record.
public struct ExceptionExchangeTable: ~Copyable {
  private let exchanges: UnsafeMutableBufferPointer<ExceptionExchangeSlot>
  private let threadIndex: UnsafeMutableBufferPointer<Int>
  private let handlerIndex: UnsafeMutableBufferPointer<Int>
  private var freeHead = -1
  private var issuer: ExceptionExchangeSerialIssuer
  private var occupied = 0

  /// Construct a table over caller-pinned fixed storage. Both indexes must be
  /// nonempty so bucket selection is total; they may be smaller or larger
  /// than the exchange backing, with collisions handled by the chains.
  /// `firstSerial` has the same nonzero fail-closed lattice contract as
  /// `ExceptionExchangeSerialIssuer`: production uses one and conformance
  /// machinery may begin near the end of numbering.
  @unsafe public init?(
    exchangeStorage: UnsafeMutableBufferPointer<ExceptionExchangeSlot>,
    threadIndex: UnsafeMutableBufferPointer<Int>,
    handlerIndex: UnsafeMutableBufferPointer<Int>,
    firstSerial: UInt64 = 1
  ) {
    guard !threadIndex.isEmpty, !handlerIndex.isEmpty,
      let issuer = ExceptionExchangeSerialIssuer(first: firstSerial)
    else { return nil }
    exchanges = exchangeStorage
    self.threadIndex = threadIndex
    self.handlerIndex = handlerIndex
    self.issuer = issuer
    for index in exchangeStorage.indices {
      exchanges[index] = ExceptionExchangeSlot()
      exchanges[index].nextFree = index + 1 == exchangeStorage.count ? -1 : index + 1
    }
    for index in threadIndex.indices { self.threadIndex[index] = -1 }
    for index in handlerIndex.indices { self.handlerIndex[index] = -1 }
    freeHead = exchangeStorage.isEmpty ? -1 : 0
  }

  /// Number of fixed records currently occupied, including settled records
  /// whose wait owner has not closed them yet. Capacity occupied by a
  /// generation-exhausted tombstone is not included because it can never be
  /// opened again.
  public var occupiedCount: Int { occupied }

  /// Whether serial issuance is terminally exhausted. Exhaustion opens no
  /// exchange and cannot be reversed by closing existing records.
  public var serialExhausted: Bool { issuer.exhausted }

  private static func mix(_ value: UInt64) -> UInt64 {
    var mixed = value &* 0x9E37_79B9_7F4A_7C15
    mixed ^= mixed >> 29
    mixed &*= 0xBF58_476D_1CE4_E5B9
    mixed ^= mixed >> 32
    return mixed
  }

  private func threadBucket(_ thread: UInt64) -> Int {
    Int(Self.mix(thread) % UInt64(threadIndex.count))
  }

  private func handlerBucket(_ handler: UInt64) -> Int {
    Int(Self.mix(handler) % UInt64(handlerIndex.count))
  }

  private func findThreadRecord(_ thread: UInt64) -> Int {
    var slot = threadIndex[threadBucket(thread)]
    while slot != -1 {
      if exchanges[slot].state == ExceptionExchangeSlot.live,
        exchanges[slot].thread == thread
      { return slot }
      slot = exchanges[slot].nextOfThread
    }
    return -1
  }

  private func exactSlot(of token: ExceptionExchangeToken) -> Int? {
    guard token.slot >= 0, token.slot < exchanges.count,
      exchanges[token.slot].state == ExceptionExchangeSlot.live,
      exchanges[token.slot].generation == token.generation
    else { return nil }
    return token.slot
  }

  private static func endState(of slot: ExceptionExchangeSlot) -> ExceptionExchangeEndState {
    switch slot.end {
    case ExceptionExchangeSlot.endUnhandled: return .unhandled
    case ExceptionExchangeSlot.endResume: return .resumeThread
    case ExceptionExchangeSlot.endTerminate: return .terminateThread
    case ExceptionExchangeSlot.endStopping: return .stopping
    default: return .pending
    }
  }

  private mutating func unlink(_ slot: Int) {
    let threadBucket = threadBucket(exchanges[slot].thread)
    var previous = -1
    var current = threadIndex[threadBucket]
    while current != -1, current != slot {
      previous = current
      current = exchanges[current].nextOfThread
    }
    if current == slot {
      if previous == -1 {
        threadIndex[threadBucket] = exchanges[slot].nextOfThread
      } else {
        exchanges[previous].nextOfThread = exchanges[slot].nextOfThread
      }
    }

    let handlerBucket = handlerBucket(exchanges[slot].handler)
    previous = -1
    current = handlerIndex[handlerBucket]
    while current != -1, current != slot {
      previous = current
      current = exchanges[current].nextOfHandler
    }
    if current == slot {
      if previous == -1 {
        handlerIndex[handlerBucket] = exchanges[slot].nextOfHandler
      } else {
        exchanges[previous].nextOfHandler = exchanges[slot].nextOfHandler
      }
    }
  }

  private mutating func retireSlot(_ slot: Int) {
    if exchanges[slot].generation == .max {
      exchanges[slot] = ExceptionExchangeSlot()
      exchanges[slot].state = ExceptionExchangeSlot.tombstone
      return
    }
    let nextGeneration = exchanges[slot].generation + 1
    exchanges[slot] = ExceptionExchangeSlot()
    exchanges[slot].generation = nextGeneration
    exchanges[slot].nextFree = freeHead
    freeHead = slot
  }

  /// Open one pending exchange for `(thread, handler)` and return its exact
  /// owner token plus the nonzero serial that must be written into the public
  /// offer. Capacity and duplicate evidence are validated before a serial is
  /// consumed; serial exhaustion therefore never manufactures or destroys
  /// exchange storage state. The thread may have at most one unclosed record
  /// because it can wait on only one synchronous exception decision.
  public mutating func open(thread: UInt64, handler: UInt64) -> ExceptionExchangeOpenOutcome {
    guard thread != 0, handler != 0 else { return .refused(.invalidIdentity) }
    guard findThreadRecord(thread) == -1 else { return .refused(.duplicateThread) }
    guard freeHead != -1 else { return .refused(.capacityExhausted) }
    guard case .issued(let serial) = issuer.issue() else { return .refused(.serialExhausted) }

    let slot = freeHead
    freeHead = exchanges[slot].nextFree
    exchanges[slot].state = ExceptionExchangeSlot.live
    exchanges[slot].thread = thread
    exchanges[slot].serial = serial
    exchanges[slot].handler = handler
    exchanges[slot].end = ExceptionExchangeSlot.endPending
    exchanges[slot].nextFree = -1

    let threadBucket = threadBucket(thread)
    exchanges[slot].nextOfThread = threadIndex[threadBucket]
    threadIndex[threadBucket] = slot
    let handlerBucket = handlerBucket(handler)
    exchanges[slot].nextOfHandler = handlerIndex[handlerBucket]
    handlerIndex[handlerBucket] = slot
    occupied += 1
    return .opened(
      token: ExceptionExchangeToken(slot: slot, generation: exchanges[slot].generation),
      serial: serial)
  }

  /// Settle a pending exchange through the exact public answer triple.
  /// Handler authority is proved by the caller; this owner proves only that
  /// the channel identity in that triple is the same handler object that was
  /// offered the exception. Anything less than the complete pending triple
  /// is absent evidence and leaves the exchange untouched.
  @discardableResult
  public mutating func answer(
    thread: UInt64,
    exchange: UInt64,
    handler: UInt64,
    response: ExceptionExchangeResponse
  ) -> ExceptionExchangeAnswerOutcome {
    var slot = threadIndex[threadBucket(thread)]
    while slot != -1 {
      if exchanges[slot].state == ExceptionExchangeSlot.live,
        exchanges[slot].thread == thread
      {
        guard exchanges[slot].end == ExceptionExchangeSlot.endPending,
          exchanges[slot].serial == exchange,
          exchanges[slot].handler == handler
        else { return .notFound }
        switch response {
        case .unhandled: exchanges[slot].end = ExceptionExchangeSlot.endUnhandled
        case .resumeThread: exchanges[slot].end = ExceptionExchangeSlot.endResume
        case .terminateThread: exchanges[slot].end = ExceptionExchangeSlot.endTerminate
        }
        return .settled
      }
      slot = exchanges[slot].nextOfThread
    }
    return .notFound
  }

  /// Mark every pending exchange waiting on `handler` as unhandled because
  /// that handler can answer nothing more. Settled records are left for their
  /// wait owners to close and are not redecided. The walk follows only the
  /// handler's hash-bucket chain and returns exactly how many pending
  /// exchanges changed state.
  @discardableResult
  public mutating func handlerClosed(_ handler: UInt64) -> Int {
    guard handler != 0 else { return 0 }
    var released = 0
    var slot = handlerIndex[handlerBucket(handler)]
    while slot != -1 {
      let next = exchanges[slot].nextOfHandler
      if exchanges[slot].state == ExceptionExchangeSlot.live,
        exchanges[slot].handler == handler,
        exchanges[slot].end == ExceptionExchangeSlot.endPending
      {
        exchanges[slot].end = ExceptionExchangeSlot.endUnhandled
        released += 1
      }
      slot = next
    }
    return released
  }

  /// Interrupt the wait of the exact exchange generation because the
  /// faulting thread was told to stop. This is not an answer and does not
  /// consume the handler's once-only decision capability: a later exact
  /// answer still cannot match because the record is no longer pending.
  @discardableResult
  public mutating func interrupt(
    _ token: ExceptionExchangeToken
  ) -> ExceptionExchangeInterruptionOutcome {
    guard let slot = exactSlot(of: token) else { return .invalidToken }
    guard exchanges[slot].end == ExceptionExchangeSlot.endPending else { return .notPending }
    exchanges[slot].end = ExceptionExchangeSlot.endStopping
    return .stopping
  }

  /// Read the current end state of an exact live exchange generation. This
  /// is evidence for the wait owner after it wakes; it does not consume or
  /// recycle the record.
  public func endState(of token: ExceptionExchangeToken) -> ExceptionExchangeEndState? {
    guard let slot = exactSlot(of: token) else { return nil }
    return Self.endState(of: exchanges[slot])
  }

  /// Close and unlink the exact exchange generation after its wait owner has
  /// consumed the end state. Closing a still-pending record is the exact
  /// cleanup edge for an offer that never reached the wait. Recycling bumps
  /// the slot generation; a generation-`.max` slot is retired permanently
  /// rather than allowing a stale token to become valid again.
  @discardableResult
  public mutating func close(_ token: ExceptionExchangeToken) -> ExceptionExchangeCloseOutcome {
    guard let slot = exactSlot(of: token) else { return .invalidToken }
    let end = Self.endState(of: exchanges[slot])
    unlink(slot)
    retireSlot(slot)
    occupied -= 1
    return .closed(end)
  }
}
