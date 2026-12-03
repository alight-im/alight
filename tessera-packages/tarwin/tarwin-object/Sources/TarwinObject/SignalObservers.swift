/// LibTessera WaitOptions. `repeating` is the multi-shot form; the kernel
/// object boundary keeps one completion in flight for it so rearming cannot
/// recursively produce an unbounded stream while the level remains asserted.
public enum SignalWaitMode: UInt8, Sendable {
  case once = 0
  case repeating = 1
  case edge = 2
}

/// One object-owned observer slot. The port pointer is opaque here: the
/// syscall/IPC composition resolves and pins that object before arming, uses
/// it only as the destination of a completion, and unpins it after removal.
/// Never turn this stored pointer into authority by itself.
@safe
public struct SignalObserver {
  fileprivate var signals: UInt32 = 0
  fileprivate var observed: UInt32 = 0
  fileprivate var mode = SignalWaitMode.once
  fileprivate var port: UnsafeRawPointer?
  fileprivate var key: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var armed = false
  fileprivate var completionInFlight = false
  fileprivate var next = -1
  fileprivate var previous = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct SignalObserverState {
  fileprivate var head = -1
  fileprivate var tail = -1
  fileprivate var freeHead = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct SignalObserverTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public enum SignalObserverArm: Equatable {
  case invalid
  case capacity
  /// The observer remains armed. `delivered` records whether arming already
  /// put one repeating completion in flight.
  case armed(SignalObserverTicket, delivered: Bool)
  /// A level-triggered one-shot observer was already satisfied while being
  /// armed; it was removed before returning and therefore has no live ticket.
  case completed
}

@safe
public struct SignalPosting {
  public let port: UnsafeRawPointer
  public let key: UInt64
  /// The exact signal bits placed in result0. Edge observers report the
  /// rising bits; level observers report the asserted intersection.
  public let signals: UInt32
}

@safe
public struct SignalObserverEnd {
  public let port: UnsafeRawPointer
  public let key: UInt64
  /// True when a repeating completion had already been posted but not taken.
  /// In that case object destruction or cancellation must not synthesize a
  /// second completion for the same wait; the queued completion owns the
  /// operation's terminal reporting path.
  public let completionInFlight: Bool
}

public enum SignalObserverAcknowledge: Equatable {
  case stale
  case acknowledged(delivered: Bool)
}

/// The observer list embedded in a kernel object. Every call is made under
/// the object's observer lock (the same lock that serializes signal-word
/// publication). No allocation or scan of unused storage occurs: free slots
/// are intrusive, arming order is a doubly linked FIFO list, and cancellation
/// is exact slot surgery. Callbacks only enqueue completions; they must not
/// reenter this set or release the underlying object while it is locked.
public struct SignalObserverSet: ~Copyable {
  private let observers: PinnedSlab<SignalObserver>
  private let state: PinnedCell<SignalObserverState>

  // Invariant: The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    observers: UnsafeMutableBufferPointer<SignalObserver>,
    state: UnsafeMutablePointer<SignalObserverState>
  ) {
    guard !observers.isEmpty else { return nil }
    let observers = unsafe PinnedSlab(observers)
    let state = unsafe PinnedCell(state)
    state.pointee = SignalObserverState()
    state.pointee.freeHead = 0
    for i in observers.indices {
      observers[i] = SignalObserver()
      observers[i].next = i + 1 == observers.count ? -1 : i + 1
    }
    self.observers = observers
    self.state = state
  }

  @_semantics("tarwin.context.any")
  private func valid(_ ticket: SignalObserverTicket) -> Bool {
    observers.indices.contains(ticket.slot)
      && observers[ticket.slot].armed
      && observers[ticket.slot].serial == ticket.serial
  }

  @_semantics("tarwin.context.any")
  private func append(_ slot: Int) {
    let tail = state.pointee.tail
    observers[slot].previous = tail
    observers[slot].next = -1
    if tail == -1 {
      state.pointee.head = slot
    } else {
      observers[tail].next = slot
    }
    state.pointee.tail = slot
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    let previous = observers[slot].previous
    let next = observers[slot].next
    if previous == -1 { state.pointee.head = next } else { observers[previous].next = next }
    if next == -1 { state.pointee.tail = previous } else { observers[next].previous = previous }
    let serial = observers[slot].serial
    observers[slot] = SignalObserver()
    observers[slot].serial = serial
    if serial != .max {
      observers[slot].next = state.pointee.freeHead
      state.pointee.freeHead = slot
    } else {
      observers[slot].next = -1
    }
  }

  /// Arm in FIFO order. A level-triggered mode is evaluated against the
  /// signal word current under the same object lock; Edge instead snapshots
  /// that intersection as already observed and reports only later rising bits.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func arm(
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    currentSignals: UInt32,
    post: (SignalPosting) -> Void
  ) -> SignalObserverArm {
    guard signals != 0, unsafe port != nil else { return .invalid }
    let slot = state.pointee.freeHead
    guard slot != -1, observers[slot].serial != .max else { return .capacity }
    observers[slot].serial += 1
    state.pointee.freeHead = observers[slot].next
    observers[slot].signals = signals
    observers[slot].observed = mode == .edge ? currentSignals & signals : 0
    observers[slot].mode = mode
    unsafe observers[slot].port = port
    observers[slot].key = key
    observers[slot].armed = true
    observers[slot].completionInFlight = false
    append(slot)

    let ticket = SignalObserverTicket(slot: slot, serial: observers[slot].serial)
    let asserted = currentSignals & signals
    switch mode {
    case .once:
      guard asserted != 0 else { return .armed(ticket, delivered: false) }
      let end = removeLive(slot)!
      unsafe post(SignalPosting(port: end.port, key: end.key, signals: asserted))
      return .completed
    case .repeating:
      guard asserted != 0 else { return .armed(ticket, delivered: false) }
      observers[slot].completionInFlight = true
      unsafe post(SignalPosting(port: port!, key: key, signals: asserted))
      return .armed(ticket, delivered: true)
    case .edge:
      return .armed(ticket, delivered: false)
    }
  }

  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  private func removeLive(_ slot: Int) -> SignalObserverEnd? {
    guard observers.indices.contains(slot), observers[slot].armed,
      let port = unsafe observers[slot].port
    else { return nil }
    let end = unsafe SignalObserverEnd(
      port: port, key: observers[slot].key,
      completionInFlight: observers[slot].completionInFlight)
    unlink(slot)
    return end
  }

  /// Evaluate one published signal word. The list order is exactly arming
  /// order, independent of slot reuse. Repeating observers whose previous
  /// completion is still in flight remain armed but do not queue another one.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func signalChanged(_ signals: UInt32, post: (SignalPosting) -> Void) {
    var slot = state.pointee.head
    while slot != -1 {
      let current = slot
      let next = observers[current].next
      let asserted = signals & observers[current].signals
      switch observers[current].mode {
      case .once:
        if asserted != 0, let end = removeLive(current) {
          unsafe post(SignalPosting(port: end.port, key: end.key, signals: asserted))
        }
      case .repeating:
        if asserted != 0 && !observers[current].completionInFlight {
          observers[current].completionInFlight = true
          unsafe post(SignalPosting(
            port: observers[current].port!, key: observers[current].key, signals: asserted))
        }
      case .edge:
        let rising = asserted & ~observers[current].observed
        observers[current].observed = asserted
        if rising != 0 {
          unsafe post(SignalPosting(
            port: observers[current].port!, key: observers[current].key, signals: rising))
        }
      }
      slot = next
    }
  }

  /// The port calls this after userspace takes the repeating completion.
  /// Only then may the observer post again for a still-asserted level. This
  /// is the kernel-side form of LibTessera's "one each time the last was
  /// taken and it still is" rule.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func completionTaken(
    _ ticket: SignalObserverTicket, currentSignals: UInt32,
    post: (SignalPosting) -> Void
  ) -> SignalObserverAcknowledge {
    guard valid(ticket), observers[ticket.slot].mode == .repeating,
      observers[ticket.slot].completionInFlight
    else { return .stale }
    observers[ticket.slot].completionInFlight = false
    let asserted = currentSignals & observers[ticket.slot].signals
    guard asserted != 0 else { return .acknowledged(delivered: false) }
    observers[ticket.slot].completionInFlight = true
    unsafe post(SignalPosting(
      port: observers[ticket.slot].port!, key: observers[ticket.slot].key, signals: asserted))
    return .acknowledged(delivered: true)
  }

  /// Remove an armed observer. A stale ticket can never cancel a later use
  /// of the same fixed slot. Ownership of the opaque port pin passes back to
  /// the caller in the returned value.
  @_semantics("tarwin.context.any")
  public func cancel(_ ticket: SignalObserverTicket) -> SignalObserverEnd? {
    guard valid(ticket) else { return nil }
    return removeLive(ticket.slot)
  }

  /// Destruction cancels observers in arming order. The object must already
  /// be unreachable for new arming; queued repeating completions retain their
  /// own ordering and are identified by `completionInFlight`.
  @_semantics("tarwin.context.any")
  public func drain(cancelled: (SignalObserverEnd) -> Void) {
    var slot = state.pointee.head
    while slot != -1 {
      let next = observers[slot].next
      if let end = removeLive(slot) { cancelled(end) }
      slot = next
    }
  }

  /// Diagnostic/test visibility only; not a kernel fast path.
  @_semantics("tarwin.context.any")
  public func armedCount() -> Int {
    var count = 0
    var slot = state.pointee.head
    while slot != -1 {
      count += 1
      slot = observers[slot].next
    }
    return count
  }
}
