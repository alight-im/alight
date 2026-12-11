import TarwinSync

/// Countdown state pinned beside a `KernelLatch` by its caller.
///
/// `count` is the immutable number of count-down events required to open the
/// latch. `remaining` decreases monotonically; reaching zero is the permanent
/// open edge. A latch is single-use: unlike a reusable barrier there is no
/// successor generation and no reset operation.
public struct KernelLatchState {
  fileprivate var count: UInt64 = 0
  fileprivate var remaining: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One committed latch wait. The wrapped wait-queue ticket is private so a
/// composition cannot bypass the latch's count gate and cancel directly
/// against the embedded queue.
public struct LatchTicket: Equatable, Sendable {
  /// Fixed waiter slot occupied by this use. The slot is diagnostic evidence
  /// only; the wrapped serial decides whether cancellation is still exact.
  public let slot: Int
  /// Exact wait-queue ticket carried inside the module to the scheduler
  /// boundary.
  let wait: WaitTicket

  @_semantics("tarwin.context.any")
  fileprivate init(_ wait: WaitTicket) {
    self.slot = wait.slot
    self.wait = wait
  }
}

/// Result of one nonblocking latch wait admission.
public enum LatchWaitResult: Equatable {
  /// The latch was already permanently open; the caller does not park.
  case open
  /// The caller occupies fixed FIFO storage until the latch opens or
  /// timeout/cancellation removes this exact ticket.
  case queued(LatchTicket)
  /// Fixed waiter storage had no slot. The wait was not committed.
  case full
  /// The thread identifier was zero.
  case invalid
}

/// Result of one count-down event.
public enum LatchCountDownResult: Equatable {
  /// The event was consumed and `remaining` count-down events are still
  /// required before the latch opens.
  case counted(remaining: UInt64)
  /// This event consumed the final count and permanently opened the latch.
  /// `releases` is the number of already queued waiters whose evidence was
  /// published in FIFO order.
  case opened(releases: UInt32)
  /// The latch had already opened. The event was not needed and changed no
  /// state; this is evidence of an extra producer rather than a failure of
  /// the permanent open edge.
  case alreadyOpen
}

/// Result of one atomically serialized batch of count-down events.
///
/// `consumed` is the exact prefix of the batch needed by the latch. When the
/// batch crosses the open edge, events after that edge are not consumed,
/// exactly as repeated single count-down calls would be `.alreadyOpen`; unlike
/// repeated calls, no wait admission or other producer can interleave between
/// the events that reach the edge.
public enum LatchCountDownBatchResult: Equatable {
  /// The whole batch was consumed and the latch remains closed.
  case counted(consumed: UInt32, remaining: UInt64)
  /// A prefix of the batch consumed the final count and permanently opened
  /// the latch. `releases` is the exact FIFO release population.
  case opened(consumed: UInt32, releases: UInt32)
  /// The latch had already opened. No batch event was consumed.
  case alreadyOpen
  /// The batch count was zero. Nothing changed.
  case invalid
}

/// Gate-consistent diagnostic snapshot of one countdown latch.
public struct KernelLatchSnapshot: Equatable, Sendable {
  /// Immutable number of count-down events required to open.
  public let count: UInt64
  /// Count-down events still required; zero means permanently open.
  public let remaining: UInt64
  /// Number of waiters currently occupying fixed FIFO storage.
  public let queued: Int

  @_semantics("tarwin.context.any")
  public init(count: UInt64, remaining: UInt64, queued: Int) {
    self.count = count
    self.remaining = remaining
    self.queued = queued
  }
}

/// Fixed-storage countdown latch.
///
/// A latch is the one-use fan-in edge that neither a completion nor a
/// semaphore expresses exactly: `count` independent events are required once,
/// and when the final event arrives every waiter is released permanently.
/// Count-down events do not park and carry no thread identity, so interrupt
/// or machine-context producers can use the same primitive as threads.
///
/// Wait admission and count-down share one outer gate. This closes the race
/// a composition would otherwise have between a separate atomic count and a
/// wait queue: a waiter cannot queue after the final count-down has already
/// drained the queue, and the final count-down cannot miss a waiter whose
/// admission had already committed. Waiters released by the open edge are
/// removed in exact FIFO order. Later waits complete immediately without
/// consuming waiter storage.
///
/// Timeout and cancellation affect only the waiting thread. Retracting a
/// still queued ticket never adds a count-down event back: producers, not
/// waiters, own the fan-in count. If cancellation fails for a ticket the
/// scheduler knows was live, the open edge had already won and the blocking
/// adapter reports `.open` even when the machine resumed for timeout.
///
/// A latch has no owner and therefore no priority-inheritance edge. Missing
/// count-down events are not a thread that can be boosted. All state and
/// waiter storage is caller-pinned, the primitive allocates nothing and it
/// never performs a scheduler transition itself. Interrupt-safe forms mask
/// exactly the outer latch gate; because the embedded wait queue is private,
/// that one mask covers count mutation, admission, the open edge, release
/// publication and cancellation as one serialized edge.
///
/// The caller's bounded architecture `pause` shapes only contention on that
/// short state gate. It never represents waiting for the open edge, which is
/// exact FIFO admission followed by scheduler parking, never runs on an
/// uncontended gate fast path and cannot change FIFO release order because
/// queue mutation still occurs only inside the gate. Interrupt forms run any
/// lost gate retry inside the caller's mask, so the closure remains bounded,
/// non-sleeping, non-faulting and non-allocating fixed work.
public struct KernelLatch: ~Copyable {
  private let gate = KernelSpinLock(class: .latchState)
  private let state: AdvancedPinnedCell<KernelLatchState>
  private let queue: KernelWaitQueue

  /// Create a one-use countdown latch over caller-pinned state by adopting
  /// one empty fixed-storage wait queue. Consumption is part of the contract:
  /// after adoption the queue is private to the latch and cannot be used as
  /// an independently serialized object. `count` must be nonzero.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the state storage is initialized, pinned and reached only through this
  // value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<KernelLatchState>,
    queue: consuming KernelWaitQueue,
    count: UInt64
  ) {
    guard count != 0 else { return nil }
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = KernelLatchState()
    state.pointee.count = count
    state.pointee.remaining = count
    self.state = state
    self.queue = consume queue
  }

  // Caller holds the outer gate. Because the queue is private, no operation
  // can take its embedded gate before the outer gate in the opposite order.
  @_semantics("tarwin.context.any")
  private borrowing func waitCritical(thread: UInt64, context: UInt64) -> LatchWaitResult {
    guard thread != 0 else { return .invalid }
    if state.pointee.remaining == 0 { return .open }
    guard let ticket = queue.prepare(thread: thread, context: context) else {
      return .full
    }
    return .queued(LatchTicket(ticket))
  }

  /// Commit one wait if the latch is not already open. The operation itself
  /// never sleeps: `.queued` is the exact ticket a scheduler parks, while
  /// `.open` means permanent opening was already visible in the same
  /// serialized state.
  @_semantics("tarwin.context.any")
  public borrowing func wait(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64
  ) -> LatchWaitResult {
    gate.lock(pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `wait`. The architecture mask covers the open
  /// test and, when necessary, the complete FIFO insertion edge.
  @_semantics("tarwin.context.any")
  public borrowing func waitInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> LatchWaitResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func countDownCritical(
    release: (WaitWake) -> Void
  ) -> LatchCountDownResult {
    guard state.pointee.remaining != 0 else { return .alreadyOpen }
    state.pointee.remaining -= 1
    if state.pointee.remaining != 0 {
      return .counted(remaining: state.pointee.remaining)
    }
    let releases = queue.wake(count: .max, ready: release)
    return .opened(releases: releases)
  }

  /// Consume one count-down event. The operation never parks. When it is the
  /// final required event, the latch becomes permanently open and every
  /// already queued waiter is released in FIFO order inside the same state
  /// edge. `release` receives frozen evidence for each such waiter and runs
  /// inside synchronization gates, so it must be bounded, non-sleeping,
  /// non-faulting and non-allocating fixed work.
  @_semantics("tarwin.context.any")
  public borrowing func countDown(
    release: (WaitWake) -> Void = { _ in }
  ) -> LatchCountDownResult {
    countDown(pause: {}, release: release)
  }

  /// Consume one count-down event with the caller's architecture relaxation
  /// hint shaping contention on the short state gate. The hint never
  /// represents waiting for the open edge and cannot change FIFO release order.
  @_semantics("tarwin.context.any")
  public borrowing func countDown(
    pause: () -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> LatchCountDownResult {
    gate.lock(pause: pause)
    let result = countDownCritical(release: release)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `countDown`. Count mutation, permanent opening
  /// and the complete FIFO release batch occur inside the architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func countDownInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> LatchCountDownResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = countDownCritical(release: release)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate. A batch is exactly the prefix semantics of
  // repeated count-down events, serialized as one edge: consume no more than
  // the remaining count and open at most once.
  @_semantics("tarwin.context.any")
  private borrowing func countDownBatchCritical(
    count: UInt32,
    release: (WaitWake) -> Void
  ) -> LatchCountDownBatchResult {
    guard count != 0 else { return .invalid }
    let remaining = state.pointee.remaining
    guard remaining != 0 else { return .alreadyOpen }
    let consumed64 = remaining < UInt64(count) ? remaining : UInt64(count)
    let consumed = UInt32(truncatingIfNeeded: consumed64)
    state.pointee.remaining = remaining - consumed64
    guard state.pointee.remaining == 0 else {
      return .counted(consumed: consumed, remaining: state.pointee.remaining)
    }
    let releases = queue.wake(count: .max, ready: release)
    return .opened(consumed: consumed, releases: releases)
  }

  /// Consume a caller-selected batch of count-down events as one serialized
  /// edge. The batch is exact prefix semantics rather than a loop inside the
  /// gate: if it crosses the open edge, `consumed` stops at the final required
  /// event and later events are unneeded. No waiter or other producer can
  /// interleave between the events that reach the edge, and the complete FIFO
  /// release batch is published once. Use this when machine completion already
  /// arrives in fixed batches; independent single events should continue to
  /// use `countDown` so their producers serialize independently.
  ///
  /// `release` has the same bounded non-sleeping fixed-work contract as the
  /// single-event operation.
  @_semantics("tarwin.context.any")
  public borrowing func countDownBatch(
    pause: () -> Void = {},
    count: UInt32,
    release: (WaitWake) -> Void = { _ in }
  ) -> LatchCountDownBatchResult {
    gate.lock(pause: pause)
    let result = countDownBatchCritical(count: count, release: release)
    gate.unlock()
    return result
  }

  /// Interrupt-safe batch count-down. Prefix consumption, permanent opening
  /// and the complete FIFO release batch occur in one architecture-masked
  /// outer-gate edge rather than one mask/count pair per event.
  @_semantics("tarwin.context.any")
  public borrowing func countDownBatchInterrupts(
    pause: () -> Void = {},
    count: UInt32,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> LatchCountDownBatchResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = countDownBatchCritical(count: count, release: release)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelCritical(_ ticket: LatchTicket) -> Bool {
    return queue.cancel(ticket.wait)
  }

  /// Retract one still-queued wait. True means timeout or cancellation won
  /// before the permanent open edge. False means the ticket is stale or the
  /// open edge had already removed it; exactly-once resolution at the
  /// scheduler boundary treats the latter as `.open`.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: LatchTicket
  ) -> Bool {
    gate.lock(pause: pause)
    let removed = cancelCritical(ticket)
    gate.unlock()
    return removed
  }

  /// Interrupt-safe form of `cancel`. Ticket generation validation and queue
  /// list surgery occur in the same masked edge.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: LatchTicket,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> Bool {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let removed = cancelCritical(ticket)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return removed
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func snapshotCritical() -> KernelLatchSnapshot {
    KernelLatchSnapshot(
      count: state.pointee.count,
      remaining: state.pointee.remaining,
      queued: queue.queuedCount())
  }

  /// Exact constant-time diagnostic state, serialized with wait admission,
  /// count-down and cancellation rather than assembled from racy samples.
  @_semantics("tarwin.context.any")
  public borrowing func snapshot() -> KernelLatchSnapshot {
    gate.lock()
    let snapshot = snapshotCritical()
    gate.unlock()
    return snapshot
  }

  /// Interrupt-safe form of `snapshot`.
  @_semantics("tarwin.context.any")
  public borrowing func snapshotInterrupts(
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelLatchSnapshot {
    let ticket = gate.lockInterrupts(mask: mask)
    let snapshot = snapshotCritical()
    gate.unlockInterrupts(ticket, restore: restore)
    return snapshot
  }
}
