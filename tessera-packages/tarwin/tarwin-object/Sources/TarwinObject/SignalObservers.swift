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
  /// Rising edge bits that occurred while an edge-triggered completion was
  /// already in flight. They are event evidence, not a level snapshot: a bit
  /// remains pending even if the signal later clears before userspace takes
  /// the earlier completion. Level-triggered modes never use this word.
  fileprivate var pending: UInt32 = 0
  fileprivate var mode = SignalWaitMode.once
  fileprivate var port: UnsafeRawPointer?
  fileprivate var key: UInt64 = 0
  /// The exact process/handle capability through which this asynchronous wait
  /// was admitted. Zero means a kernel-owned observer outside handle
  /// revocation; userspace-admitted waits must use `armOwned` so close of the
  /// exact capability can cancel them without touching duplicate handles.
  fileprivate var handleOwner: UInt64 = 0
  fileprivate var handle: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var armed = false
  fileprivate var completionInFlight = false
  fileprivate var next = -1
  fileprivate var previous = -1
  fileprivate var nextInHandle = -1
  fileprivate var previousInHandle = -1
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

/// Caller-storage hash bucket for exact process/handle observer revocation.
/// Kernel-issued process koids and generationed handle names are not chosen
/// by userspace; mixing only distributes the fixed chains, while equality of
/// both fields remains the authority.
public struct SignalObserverHandleBucket {
  fileprivate var first = -1
  fileprivate var last = -1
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
  /// The exact process/handle capability that armed the wait, or zero for a
  /// kernel-owned observer. Rights-aware compositions use this ownership to
  /// retire the wait's exact revocation route when the posting is terminal.
  public let handleOwner: UInt64
  public let handle: UInt64
  /// True when this delivery removed a one-shot observer, ending the
  /// asynchronous wait operation. Repeating and edge deliveries are not
  /// terminal because the observer remains armed after them.
  public let terminal: Bool
}

@safe
public struct SignalObserverEnd {
  public let port: UnsafeRawPointer
  public let key: UInt64
  /// The exact process/handle capability that armed the wait, or zero for a
  /// kernel-owned observer. Cancellation and destruction use this copied
  /// ownership evidence after the slot has been recycled; it never becomes a
  /// new capability or lookup key by itself.
  public let handleOwner: UInt64
  public let handle: UInt64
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
  private let handleBuckets: PinnedSlab<SignalObserverHandleBucket>?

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
    self.handleBuckets = nil
  }

  /// Construct an observer set with exact process/handle revocation indexing.
  /// The handle buckets are fixed caller storage like the observer slots. A
  /// composition that admits userspace `Object.waitAsync` operations must use
  /// this form: without the index there is no exact revocation lane for the
  /// capability that armed the wait.
  // Invariant: The bucket storage is pinned and owned exactly as the observer
  // storage named on the type.
  @_semantics("tarwin.context.any")
  public init?(
    observers: UnsafeMutableBufferPointer<SignalObserver>,
    state: UnsafeMutablePointer<SignalObserverState>,
    handleBuckets: UnsafeMutableBufferPointer<SignalObserverHandleBucket>
  ) {
    guard !observers.isEmpty, !handleBuckets.isEmpty else { return nil }
    let observers = unsafe PinnedSlab(observers)
    let state = unsafe PinnedCell(state)
    state.pointee = SignalObserverState()
    state.pointee.freeHead = 0
    for i in observers.indices {
      observers[i] = SignalObserver()
      observers[i].next = i + 1 == observers.count ? -1 : i + 1
    }
    let buckets = unsafe PinnedSlab(handleBuckets)
    for bucket in buckets.indices {
      buckets[bucket] = SignalObserverHandleBucket()
    }
    self.observers = observers
    self.state = state
    self.handleBuckets = buckets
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
  private func handleBucket(owner: UInt64, handle: UInt64) -> Int? {
    guard owner != 0, handle != 0, let buckets = handleBuckets else { return nil }
    var mixed = owner &+ handle &* 0x9e37_79b9_7f4a_7c15
    mixed ^= mixed >> 30
    mixed &*= 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 27
    mixed &*= 0x94d0_49bb_1331_11eb
    mixed ^= mixed >> 31
    return Int(mixed % UInt64(buckets.count))
  }

  @_semantics("tarwin.context.any")
  private func appendHandle(_ slot: Int) {
    guard let bucketIndex = handleBucket(
      owner: observers[slot].handleOwner, handle: observers[slot].handle),
      let buckets = handleBuckets
    else {
      observers[slot].nextInHandle = -1
      observers[slot].previousInHandle = -1
      return
    }
    let previous = buckets[bucketIndex].last
    observers[slot].previousInHandle = previous
    observers[slot].nextInHandle = -1
    if previous == -1 {
      buckets[bucketIndex].first = slot
    } else {
      observers[previous].nextInHandle = slot
    }
    buckets[bucketIndex].last = slot
  }

  /// Insert one migrated survivor before every wait that already armed through
  /// the replacement name. Such waits are younger than every survivor because
  /// the replacement did not name this object until substitution. `after` is
  /// the previously migrated survivor, preserving the survivor half's exact
  /// arming order with no allocation or second scan.
  @_semantics("tarwin.context.any")
  private func insertMigratedHandle(_ slot: Int, after predecessor: Int) {
    guard let bucketIndex = handleBucket(
      owner: observers[slot].handleOwner, handle: observers[slot].handle),
      let buckets = handleBuckets
    else {
      observers[slot].nextInHandle = -1
      observers[slot].previousInHandle = -1
      return
    }
    let next: Int
    if predecessor == -1 {
      next = buckets[bucketIndex].first
    } else {
      next = observers[predecessor].nextInHandle
    }
    observers[slot].previousInHandle = predecessor
    observers[slot].nextInHandle = next
    if predecessor == -1 {
      buckets[bucketIndex].first = slot
    } else {
      observers[predecessor].nextInHandle = slot
    }
    if next == -1 {
      buckets[bucketIndex].last = slot
    } else {
      observers[next].previousInHandle = slot
    }
  }

  @_semantics("tarwin.context.any")
  private func unlinkHandle(_ slot: Int) {
    guard let bucketIndex = handleBucket(
      owner: observers[slot].handleOwner, handle: observers[slot].handle),
      let buckets = handleBuckets
    else { return }
    let previous = observers[slot].previousInHandle
    let next = observers[slot].nextInHandle
    if previous == -1 {
      buckets[bucketIndex].first = next
    } else {
      observers[previous].nextInHandle = next
    }
    if next == -1 {
      buckets[bucketIndex].last = previous
    } else {
      observers[next].previousInHandle = previous
    }
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    unlinkHandle(slot)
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

  /// Arm a kernel-owned observer in FIFO order. A level-triggered mode is
  /// evaluated against the signal word current under the same object lock;
  /// Edge instead snapshots that intersection as already observed and reports
  /// only later rising bits. A zero mask is a valid asynchronous observer
  /// that can never be satisfied by publication but still occupies its exact
  /// cancellation and destruction edges. This form deliberately has no
  /// process/handle revocation identity and is not for userspace-admitted
  /// `waitAsync`.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func arm(
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    currentSignals: UInt32,
    post: (SignalPosting) -> Void
  ) -> SignalObserverArm {
    unsafe armImplementation(
      signals: signals, mode: mode, port: port, key: key,
      handleOwner: 0, handle: 0, currentSignals: currentSignals, post: post)
  }

  /// Arm one userspace asynchronous wait with the exact process/handle
  /// capability that admitted it. Closing that capability cancels this
  /// observer; duplicate capabilities, even duplicates of the same object in
  /// the same process, remain armed. This is the handle-revocation form of
  /// LibTessera `Object.waitAsync`.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func armOwned(
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    handleOwner: UInt64, handle: UInt64,
    currentSignals: UInt32,
    post: (SignalPosting) -> Void
  ) -> SignalObserverArm {
    guard handleOwner != 0, handle != 0, handleBuckets != nil else { return .invalid }
    return unsafe armImplementation(
      signals: signals, mode: mode, port: port, key: key,
      handleOwner: handleOwner, handle: handle,
      currentSignals: currentSignals, post: post)
  }

  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  private func armImplementation(
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    handleOwner: UInt64, handle: UInt64,
    currentSignals: UInt32,
    post: (SignalPosting) -> Void
  ) -> SignalObserverArm {
    guard unsafe port != nil else { return .invalid }
    let slot = state.pointee.freeHead
    guard slot != -1, observers[slot].serial != .max else { return .capacity }
    observers[slot].serial += 1
    state.pointee.freeHead = observers[slot].next
    observers[slot].signals = signals
    observers[slot].observed = mode == .edge ? currentSignals & signals : 0
    observers[slot].pending = 0
    observers[slot].mode = mode
    unsafe observers[slot].port = port
    observers[slot].key = key
    observers[slot].handleOwner = handleOwner
    observers[slot].handle = handle
    observers[slot].armed = true
    observers[slot].completionInFlight = false
    append(slot)
    appendHandle(slot)

    let ticket = SignalObserverTicket(slot: slot, serial: observers[slot].serial)
    let asserted = currentSignals & signals
    switch mode {
    case .once:
      guard asserted != 0 else { return .armed(ticket, delivered: false) }
      let end = removeLive(slot)!
      unsafe post(SignalPosting(
        port: end.port, key: end.key, signals: asserted,
        handleOwner: end.handleOwner, handle: end.handle, terminal: true))
      return .completed
    case .repeating:
      guard asserted != 0 else { return .armed(ticket, delivered: false) }
      observers[slot].completionInFlight = true
      unsafe post(SignalPosting(
        port: port!, key: key, signals: asserted,
        handleOwner: handleOwner, handle: handle, terminal: false))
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
      handleOwner: observers[slot].handleOwner,
      handle: observers[slot].handle,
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
          unsafe post(SignalPosting(
            port: end.port, key: end.key, signals: asserted,
            handleOwner: end.handleOwner, handle: end.handle, terminal: true))
        }
      case .repeating:
        if asserted != 0 && !observers[current].completionInFlight {
          observers[current].completionInFlight = true
          unsafe post(SignalPosting(
            port: observers[current].port!, key: observers[current].key, signals: asserted,
            handleOwner: observers[current].handleOwner,
            handle: observers[current].handle, terminal: false))
        }
      case .edge:
        let rising = asserted & ~observers[current].observed
        observers[current].observed = asserted
        if rising != 0 {
          if observers[current].completionInFlight {
            // The earlier completion owns the port slot. Edge events are
            // cumulative evidence, so every rise that occurs before that
            // completion is taken is carried into the next completion rather
            // than flooded into independent packets.
            observers[current].pending |= rising
          } else {
            observers[current].completionInFlight = true
            unsafe post(SignalPosting(
              port: observers[current].port!, key: observers[current].key, signals: rising,
              handleOwner: observers[current].handleOwner,
              handle: observers[current].handle, terminal: false))
          }
        }
      }
      slot = next
    }
  }

  /// The port calls this after userspace takes a repeating or edge-triggered
  /// completion. Only then may the observer post again: a repeating observer
  /// evaluates whether its level still is asserted, while an edge observer
  /// publishes exactly the union of rising edges accumulated behind the
  /// completion just taken. This is the kernel-side form of LibTessera's
  /// consumption-gated multi-shot rule and keeps one observer from flooding a
  /// port faster than userspace can drain it.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func completionTaken(
    _ ticket: SignalObserverTicket, currentSignals: UInt32,
    post: (SignalPosting) -> Void
  ) -> SignalObserverAcknowledge {
    guard valid(ticket), observers[ticket.slot].completionInFlight else { return .stale }
    switch observers[ticket.slot].mode {
    case .once:
      return .stale
    case .repeating:
      observers[ticket.slot].completionInFlight = false
      let asserted = currentSignals & observers[ticket.slot].signals
      guard asserted != 0 else { return .acknowledged(delivered: false) }
      observers[ticket.slot].completionInFlight = true
      unsafe post(SignalPosting(
        port: observers[ticket.slot].port!, key: observers[ticket.slot].key, signals: asserted,
        handleOwner: observers[ticket.slot].handleOwner,
        handle: observers[ticket.slot].handle, terminal: false))
      return .acknowledged(delivered: true)
    case .edge:
      observers[ticket.slot].completionInFlight = false
      let pending = observers[ticket.slot].pending
      guard pending != 0 else { return .acknowledged(delivered: false) }
      observers[ticket.slot].pending = 0
      observers[ticket.slot].completionInFlight = true
      unsafe post(SignalPosting(
        port: observers[ticket.slot].port!, key: observers[ticket.slot].key, signals: pending,
        handleOwner: observers[ticket.slot].handleOwner,
        handle: observers[ticket.slot].handle, terminal: false))
      return .acknowledged(delivered: true)
    }
  }

  /// Remove an armed observer. A stale ticket can never cancel a later use
  /// of the same fixed slot. Ownership of the opaque port pin passes back to
  /// the caller in the returned value.
  @_semantics("tarwin.context.any")
  public func cancel(_ ticket: SignalObserverTicket) -> SignalObserverEnd? {
    guard valid(ticket) else { return nil }
    return removeLive(ticket.slot)
  }

  /// Move every still-armed wait of a replaced capability from the
  /// invalidated old name to the atomically substituted replacement name.
  /// Replacement is a downgrade of one capability, not close-plus-create:
  /// waits whose Wait authority survived the downgrade must remain reachable
  /// by the replacement's later close edge. The scan follows only the old
  /// exact-handle hash chain; unrelated observers and unrelated objects are
  /// never touched. When the replacement hashes into that same modulo bucket,
  /// the key is advanced in place instead of relinking the chain being scanned,
  /// so one fixed chain cannot reintroduce an already migrated observer behind
  /// the scan cursor. A different destination bucket receives the survivor
  /// population ahead of waits that already armed through the replacement
  /// because those waits are necessarily younger; arming order therefore
  /// remains exact across the merge. Signal masks, modes, keys, destination
  /// pins, repeating-completion-in-flight state and accumulated edge evidence
  /// are unchanged.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func migrateHandle(owner: UInt64, handle: UInt64, replacement: UInt64) -> Int {
    guard owner != 0, handle != 0, replacement != 0, replacement != handle,
      let buckets = handleBuckets,
      let bucketIndex = handleBucket(owner: owner, handle: handle)
    else { return 0 }
    var migrated = 0
    let destinationIndex = handleBucket(owner: owner, handle: replacement)
    var insertionPredecessor = -1
    var slot = buckets[bucketIndex].first
    while slot != -1 {
      let next = observers[slot].nextInHandle
      if observers[slot].handleOwner == owner, observers[slot].handle == handle {
        if destinationIndex == bucketIndex {
          // A modulo collision makes the replacement select this same chain.
          // Relinking inside the chain would append a migrated node behind
          // itself and visit it forever. Leaving the node in place preserves
          // both chain integrity and the exact arming order.
          observers[slot].handle = replacement
        } else {
          unlinkHandle(slot)
          observers[slot].handle = replacement
          insertMigratedHandle(slot, after: insertionPredecessor)
          insertionPredecessor = slot
        }
        migrated += 1
      }
      slot = next
    }
    return migrated
  }

  /// Cancel every wait admitted through exactly `(owner, handle)`, in the
  /// order those waits armed. The exact-handle hash chain is the scan bound:
  /// unrelated objects are never touched and unrelated capabilities on this
  /// object are skipped by equality, not cancelled. Returned ends transfer the
  /// opaque port-pin ownership to the caller's cancellation path. A repeating
  /// completion already in flight remains the terminal completion owner, so
  /// this method reports that fact rather than inventing a second completion.
  @_semantics("tarwin.context.any")
  public func cancelHandle(
    owner: UInt64, handle: UInt64,
    cancelled: (SignalObserverEnd) -> Void
  ) -> Int {
    guard owner != 0, handle != 0, let buckets = handleBuckets,
      let bucketIndex = handleBucket(owner: owner, handle: handle)
    else { return 0 }
    var cancelledCount = 0
    var slot = buckets[bucketIndex].first
    while slot != -1 {
      let next = observers[slot].nextInHandle
      if observers[slot].handleOwner == owner, observers[slot].handle == handle,
        let end = removeLive(slot)
      {
        cancelledCount += 1
        cancelled(end)
      }
      slot = next
    }
    return cancelledCount
  }

  /// Rights-reduction revocation for asynchronous waits. Every userspace
  /// `Object.waitAsync` admission requires the Wait right, so withdrawing a
  /// rights set that intersects Wait cancels exactly the waits admitted
  /// through `(owner, handle)`; withdrawing any other rights leaves them
  /// armed. This is selective replacement revocation, never close semantics:
  /// the capability and its remaining operations remain live.
  @_semantics("tarwin.context.any")
  public func downgradeHandle(
    owner: UInt64, handle: UInt64, revokedRights: UInt64,
    cancelled: (SignalObserverEnd) -> Void
  ) -> Int {
    guard revokedRights & TarwinRights.wait != 0 else { return 0 }
    return cancelHandle(owner: owner, handle: handle, cancelled: cancelled)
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
