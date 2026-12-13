import TarwinSync

/// Reset behavior of a kernel event.
///
/// An auto-reset event carries at most one latched signal. A wait that
/// observes the latched signal consumes it, while a signal published into a
/// nonempty FIFO is transferred directly to the oldest waiter and never
/// becomes visible as free state. A manual-reset event remains signaled until
/// explicitly reset; setting it releases the complete committed FIFO batch.
public enum KernelEventMode: UInt8, Equatable, Sendable {
  case autoReset = 1
  case manualReset = 2
}

/// Signal state pinned beside a `KernelEvent` by its caller.
///
/// `signaled` is the event's free signal state only. Directly transferred
/// auto-reset signals and waiter slots are not represented here, which keeps
/// the count shape exact: a queued waiter is demand, never negative or
/// hidden signal storage.
public struct KernelEventState {
  fileprivate var signaled = false
  fileprivate var manualReset = false

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One committed event wait. As with the other fixed-queue compositions, the
/// embedded ticket is module-private so a composition cannot bypass the
/// event's outer signal gate and cancel directly against the queue.
public struct EventTicket: Equatable, Sendable {
  let wait: WaitTicket
}

public enum EventWaitResult: Equatable {
  /// The event was already signaled. For an auto-reset event this edge also
  /// consumed the latched signal.
  case signaled
  /// The event was not signaled and the caller occupies fixed FIFO storage.
  case queued(EventTicket)
  /// Fixed waiter storage had no slot.
  case full
  /// The thread identifier was zero.
  case invalid
}

public enum EventSetResult: Equatable {
  /// The unpublished signal was accepted. `grants` is the exact number of
  /// waiters released in FIFO order. `latched` is true when unclaimed signal
  /// state remains visible to later waits; it is always true for a manual
  /// event and for an auto-reset signal published with no waiter.
  case set(grants: UInt32, latched: Bool)
  /// The event already carried an unconsumed signal. Republishing does not
  /// manufacture a second auto-reset token and does not disturb the manual
  /// signal edge.
  case alreadySignaled
}

/// Result of a scoped nonblocking event observation section. `.signaled`
/// means a latched signal was visible at the atomic try edge — consuming it
/// for an auto-reset event or observing it for a manual-reset event — and
/// the body ran exactly once after that edge. `.unsignaled` means no latched
/// signal existed; the scope manufactured no waiter and ran no body. There is
/// no compensation edge after a throwing body: auto-reset consumption or
/// manual observation was already complete, and republishing a signal would
/// duplicate or reorder event evidence.
public enum KernelEventScopedTryWaitResult<R: ~Copyable>: ~Copyable {
  case signaled(R)
  case unsignaled
}

/// Exact gate-consistent event evidence for diagnostics and tests.
public struct KernelEventSnapshot: Equatable, Sendable {
  public let signaled: Bool
  public let manualReset: Bool
  public let queued: Int

  @_semantics("tarwin.context.any")
  public init(signaled: Bool, manualReset: Bool, queued: Int) {
    self.signaled = signaled
    self.manualReset = manualReset
    self.queued = queued
  }
}

/// Fixed-storage reusable auto-reset or manual-reset event.
///
/// Events are signaling edges rather than ownership edges, so they carry no
/// priority inheritance: no thread owns the missing signal in a way the
/// scheduler can boost. Their exactness contract is instead the union of the
/// signal state and the FIFO as one serialized edge. A waiter cannot insert
/// behind a signal already visible to it, a manual set cannot miss a waiter
/// committed before the set, and an auto-reset signal is either consumed by
/// exactly one waiter or latched for exactly one later wait.
///
/// Cancellation uses the same exactly-once ticket rule as a semaphore. If
/// cancellation removes the ticket, timeout or cancellation won. If it does
/// not, the signal transfer had already removed that live ticket and the
/// scheduler boundary reports the signal. Resetting an event never retracts
/// committed waiters; it only clears unconsumed latched state.
///
/// The primitive allocates nothing and performs no scheduler transition.
/// Interrupt-safe forms mask exactly the event state gate; because the queue
/// is private to the event, that outer gate also serializes the embedded
/// queue gate in one unambiguous nesting order.
///
/// The caller's bounded architecture `pause` shapes only contention on that
/// short state gate. It never represents waiting for a signal, which is exact
/// FIFO admission followed by scheduler parking, never runs on an uncontended
/// gate fast path and cannot change direct FIFO transfer order because queue
/// mutation still occurs only inside the gate. Interrupt forms run any lost
/// gate retry inside the caller's mask, so the closure remains bounded,
/// non-sleeping, non-faulting and non-allocating fixed work.
public struct KernelEvent: ~Copyable {
  private let gate = KernelSpinLock(class: .eventState)
  private let state: AdvancedPinnedCell<KernelEventState>
  private let queue: KernelWaitQueue

  /// Create an event over caller-pinned state by adopting one empty
  /// fixed-storage wait queue. Consumption is part of the contract: after
  /// adoption the queue is private to the event and cannot be used as an
  /// independently serialized object. The queue's sleeper capacity is the
  /// exact number of threads that can be committed to wait at once.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the state storage is initialized, pinned and reached only through this
  // value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<KernelEventState>,
    queue: consuming KernelWaitQueue,
    mode: KernelEventMode,
    initiallySignaled: Bool = false
  ) {
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = KernelEventState()
    state.pointee.signaled = initiallySignaled
    state.pointee.manualReset = mode == .manualReset
    self.state = state
    self.queue = consume queue
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func consumeLatchedLocked() {
    if !state.pointee.manualReset {
      state.pointee.signaled = false
    }
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func waitCritical(thread: UInt64, context: UInt64) -> EventWaitResult {
    guard thread != 0 else { return .invalid }
    if state.pointee.signaled {
      consumeLatchedLocked()
      return .signaled
    }
    guard let ticket = queue.prepare(thread: thread, context: context) else { return .full }
    return .queued(EventTicket(wait: ticket))
  }

  /// Wait on the event. If a signal is already latched this consumes or
  /// observes it immediately according to the mode; otherwise the result is
  /// the exact FIFO ticket a scheduler parks. The primitive itself never
  /// blocks.
  @_semantics("tarwin.context.any")
  public borrowing func wait(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64
  ) -> EventWaitResult {
    gate.lock(pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `wait`. The architecture mask covers both the
  /// signal-state test and the complete FIFO insertion edge.
  @_semantics("tarwin.context.any")
  public borrowing func waitInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> EventWaitResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func tryWaitCritical() -> Bool {
    guard state.pointee.signaled else { return false }
    consumeLatchedLocked()
    return true
  }

  /// Consume or observe a latched signal only if one is immediately visible.
  /// This nonblocking form never queues and therefore cannot overtake any
  /// already committed waiter: a latched auto-reset signal exists only when
  /// the FIFO is empty, while a manual signal admits every waiter anyway.
  @_semantics("tarwin.context.any")
  public borrowing func tryWait(pause: () -> Void = {}) -> Bool {
    gate.lock(pause: pause)
    let result = tryWaitCritical()
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `tryWait`.
  @_semantics("tarwin.context.any")
  public borrowing func tryWaitInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryWaitCritical()
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Run `body` once after one successful nonblocking signal observation.
  /// Unsignaled evidence consumes nothing, manufactures no waiter and runs
  /// no body. For an auto-reset event the latched token is already consumed
  /// before the body; for a manual-reset event the visible signal is already
  /// observed. A throwing body therefore cannot trigger compensation: the
  /// observation edge is complete, and republishing would manufacture signal
  /// evidence rather than restore the exact prior edge.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWait<R: ~Copyable>(
    pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> KernelEventScopedTryWaitResult<R> {
    guard tryWait(pause: pause) else { return .unsignaled }
    return .signaled(try body())
  }

  /// Interrupt-safe form of `withTryWait`. The mask covers only the atomic
  /// signal observation or token-consumption edge; the arbitrary consumer
  /// body runs after restoration and is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWaitInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> KernelEventScopedTryWaitResult<R> {
    guard tryWaitInterrupts(pause: pause, mask: mask, restore: restore) else {
      return .unsignaled
    }
    return .signaled(try body())
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func setCritical(wake: (WaitWake) -> Void) -> EventSetResult {
    guard !state.pointee.signaled else { return .alreadySignaled }
    if state.pointee.manualReset {
      state.pointee.signaled = true
      let grants = queue.wake(count: .max, ready: wake)
      return .set(grants: grants, latched: true)
    }

    // An auto-reset signal with a committed waiter is transferred directly
    // and does not become latched. With no waiter it becomes exactly one
    // latched token for the next wait. The queue drain is inside the same
    // outer gate, so cancellation cannot race this choice.
    let grants = queue.wake(count: 1, ready: wake)
    let latched = grants == 0
    state.pointee.signaled = latched
    return .set(grants: grants, latched: latched)
  }

  /// Publish one signal. Manual-reset mode releases the complete committed
  /// FIFO batch and remains latched until `reset`. Auto-reset mode releases
  /// exactly the oldest waiter when one exists, or otherwise latches exactly
  /// one token. Republishing an already signaled event is idempotent rather
  /// than a way to accumulate tokens.
  ///
  /// `wake` receives frozen evidence for each released waiter inside the
  /// synchronization gate. It must be bounded, non-sleeping, non-faulting
  /// and non-allocating fixed work in the kernel path.
  @_semantics("tarwin.context.any")
  public borrowing func set(wake: (WaitWake) -> Void = { _ in }) -> EventSetResult {
    set(pause: {}, wake: wake)
  }

  /// Publish one signal with the caller's architecture relaxation hint
  /// shaping contention on the short state gate. The hint never represents
  /// signal waiting and cannot change direct FIFO transfer order.
  @_semantics("tarwin.context.any")
  public borrowing func set(
    pause: () -> Void,
    wake: (WaitWake) -> Void = { _ in }
  ) -> EventSetResult {
    gate.lock(pause: pause)
    let result = setCritical(wake: wake)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `set`. Signal publication, direct transfer or
  /// latching and every wake publication occur inside the masked state edge.
  @_semantics("tarwin.context.any")
  public borrowing func setInterrupts(
    wake: (WaitWake) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> EventSetResult {
    setInterrupts(pause: {}, wake: wake, mask: mask, restore: restore)
  }

  /// Interrupt-safe signal publication with the caller's architecture
  /// relaxation hint shaping lost state-gate retries inside the mask.
  @_semantics("tarwin.context.any")
  public borrowing func setInterrupts(
    pause: () -> Void,
    wake: (WaitWake) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> EventSetResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = setCritical(wake: wake)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Clear unconsumed latched signal state. The result is true exactly when
  /// this call withdrew a visible signal. Reset never retracts or completes
  /// committed waiters: their tickets continue to belong to the FIFO until a
  /// later signal, timeout or cancellation resolves them.
  @_semantics("tarwin.context.any")
  public borrowing func reset(pause: () -> Void = {}) -> Bool {
    gate.lock(pause: pause)
    let wasSignaled = state.pointee.signaled
    state.pointee.signaled = false
    gate.unlock()
    return wasSignaled
  }

  /// Interrupt-safe form of `reset`.
  @_semantics("tarwin.context.any")
  public borrowing func resetInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let wasSignaled = state.pointee.signaled
    state.pointee.signaled = false
    gate.unlockInterrupts(ticket, restore: restore)
    return wasSignaled
  }

  /// Attempt to retract one still-queued wait. True means timeout or
  /// cancellation won before signal transfer. False means the ticket is
  /// stale or its signal had already been published; the scheduler boundary
  /// treats the latter as `.signaled` for a ticket it knows was live.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: EventTicket
  ) -> Bool {
    gate.lock(pause: pause)
    let removed = queue.cancel(ticket.wait)
    gate.unlock()
    return removed
  }

  /// Interrupt-safe form of `cancel`.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: EventTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let removed = queue.cancel(ticket.wait)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return removed
  }

  /// Exact number of committed FIFO waiters. Signals removed from this count
  /// already carry their transfer edge even if their threads have not yet
  /// resumed.
  @_semantics("tarwin.context.any")
  public borrowing func queuedCount() -> Int {
    gate.lock()
    let count = queue.queuedCount()
    gate.unlock()
    return count
  }

  /// Interrupt-safe form of `queuedCount`.
  @_semantics("tarwin.context.any")
  public borrowing func queuedCountInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Int {
    let ticket = gate.lockInterrupts(mask: mask)
    let count = queue.queuedCount()
    gate.unlockInterrupts(ticket, restore: restore)
    return count
  }

  /// Non-destructive signal visibility. For an auto-reset event this is only
  /// a snapshot: a later wait or try-wait may consume the token first.
  @_semantics("tarwin.context.any")
  public borrowing func isSignaled() -> Bool {
    gate.lock()
    let signaled = state.pointee.signaled
    gate.unlock()
    return signaled
  }

  /// Interrupt-safe form of `isSignaled`.
  @_semantics("tarwin.context.any")
  public borrowing func isSignaledInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let ticket = gate.lockInterrupts(mask: mask)
    let signaled = state.pointee.signaled
    gate.unlockInterrupts(ticket, restore: restore)
    return signaled
  }

  /// Exact gate-consistent state and queue cardinality. This diagnostic
  /// snapshot is constant-time because the embedded queue maintains its own
  /// cardinality incrementally.
  @_semantics("tarwin.context.any")
  public borrowing func snapshot() -> KernelEventSnapshot {
    gate.lock()
    let snapshot = KernelEventSnapshot(
      signaled: state.pointee.signaled,
      manualReset: state.pointee.manualReset,
      queued: queue.queuedCount())
    gate.unlock()
    return snapshot
  }

  /// Interrupt-safe form of `snapshot`.
  @_semantics("tarwin.context.any")
  public borrowing func snapshotInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> KernelEventSnapshot {
    let ticket = gate.lockInterrupts(mask: mask)
    let snapshot = KernelEventSnapshot(
      signaled: state.pointee.signaled,
      manualReset: state.pointee.manualReset,
      queued: queue.queuedCount())
    gate.unlockInterrupts(ticket, restore: restore)
    return snapshot
  }
}
