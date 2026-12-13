import TarwinSync

/// Counting state pinned beside a `KernelSemaphore` by its caller.
///
/// `permits` is the number of immediately available permits. Queued waiters
/// are not represented as negative permits: a signal that reaches a waiter
/// transfers one permit directly instead of first publishing it as free
/// storage. `maximum` is the semaphore's invariant capacity.
public struct KernelSemaphoreState {
  fileprivate var permits: UInt64 = 0
  fileprivate var maximum: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One queued semaphore wait. A ticket is admission evidence only; it becomes
/// a permit when `signal` removes it from the FIFO before cancellation can.
public struct SemaphoreTicket: Equatable, Sendable {
  /// Exact wait-queue ticket carried inside the module to the scheduler
  /// boundary. Keeping it out of the public surface prevents a composition
  /// from bypassing the semaphore's outer count gate and cancelling directly
  /// against the embedded queue.
  let wait: WaitTicket
}

public enum SemaphoreWaitResult: Equatable {
  /// One free permit was consumed atomically.
  case acquired
  /// No permit was free and the caller occupies a fixed FIFO waiter slot.
  case queued(SemaphoreTicket)
  /// No permit was free and fixed waiter storage had no slot.
  case full
  /// The thread identifier was zero.
  case invalid
}

public enum SemaphoreSignalResult: Equatable {
  /// The complete signal was applied. `grants` counts permits transferred
  /// directly to FIFO waiters; `freePermits` is the exact count remaining
  /// after those transfers and after any unclaimed permits were published.
  case signaled(grants: UInt32, freePermits: UInt64)
  /// Applying the complete signal would exceed maximum capacity. Nothing was
  /// granted and the free count did not change; there is no partial signal.
  case atMaximum
  /// `count` was zero. Nothing changed.
  case invalid
}

/// Result of a scoped nonblocking semaphore-permit consumption section.
/// `.acquired` means one immediately available permit was consumed exactly
/// once before the body ran as that unit's consumer. `.unavailable` means
/// the count was empty at the admission edge; no waiter was manufactured,
/// no count changed and the body did not run. A throwing body has no
/// compensation publication: ownership of the consumed unit had already
/// transferred, and manufacturing a replacement permit would inflate the
/// producer's supply.
public enum KernelSemaphoreScopedTryWaitResult<R: ~Copyable>: ~Copyable {
  case acquired(R)
  case unavailable
}

/// Fixed-storage FIFO counting semaphore.
///
/// A semaphore is not a sleeping mutex and carries no ownership or priority
/// inheritance: a signaler is not the owner of a permit held by a waiter.
/// Its fairness contract is instead exact FIFO grant order. `wait` consumes
/// one free permit when one exists; otherwise it commits the caller to an
/// intrusive FIFO slot. `signal` validates the complete batch against maximum
/// capacity before mutation, transfers permits to the oldest queued waiters
/// first and publishes only the unclaimed remainder as free permits.
///
/// Timeout and cancellation use the same grant-before-cancellation
/// linearization as the sleeping locks. If cancellation removes the queued
/// ticket, the cancellation won. If it does not, either the ticket was stale
/// or a signal had already transferred the permit; a scheduler-boundary
/// adapter that knows the ticket was live therefore reports acquisition.
///
/// All state and waiter storage is caller-pinned. The primitive allocates
/// nothing and performs no blocking transition itself. Interrupt-safe forms
/// mask exactly the semaphore state gate; because the embedded wait queue is
/// private to the semaphore, that one outer gate makes count mutation,
/// admission, wake transfer and cancellation one serialized edge.
///
/// The caller's bounded architecture `pause` shapes only contention on that
/// short state gate. It never represents permit waiting, which is exact FIFO
/// admission followed by scheduler parking, never runs on an uncontended gate
/// fast path and cannot change FIFO grant order because queue mutation still
/// occurs only inside the gate. Interrupt forms run any lost gate retry inside
/// the caller's mask, so the closure remains bounded, non-sleeping,
/// non-faulting and non-allocating fixed work.
public struct KernelSemaphore: ~Copyable {
  private let gate = KernelSpinLock(class: .semaphoreState)
  private let state: AdvancedPinnedCell<KernelSemaphoreState>
  private let queue: KernelWaitQueue

  /// Create a semaphore over caller-pinned counting state by adopting one
  /// empty fixed-storage wait queue. Consumption is part of the contract:
  /// after adoption the queue is private to the semaphore and cannot be used
  /// as an independently serialized object. `maximumPermits` must be nonzero
  /// and `initialPermits` no larger than it. The queue's sleeper storage
  /// determines how many threads may wait; it is not a semantic limit on the
  /// number of permits.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the state storage is initialized, pinned and reached only through this
  // value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<KernelSemaphoreState>,
    queue: consuming KernelWaitQueue,
    initialPermits: UInt64,
    maximumPermits: UInt64
  ) {
    guard maximumPermits != 0, initialPermits <= maximumPermits else { return nil }
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = KernelSemaphoreState()
    state.pointee.permits = initialPermits
    state.pointee.maximum = maximumPermits
    self.state = state
    self.queue = consume queue
  }

  @_semantics("tarwin.context.any")
  private borrowing func waitCritical(thread: UInt64, context: UInt64) -> SemaphoreWaitResult {
    guard thread != 0 else { return .invalid }
    if state.pointee.permits != 0 {
      state.pointee.permits -= 1
      return .acquired
    }
    guard let ticket = queue.prepare(thread: thread, context: context) else { return .full }
    return .queued(SemaphoreTicket(wait: ticket))
  }

  /// Consume one permit or queue in FIFO order. This operation never blocks
  /// by itself; a `.queued` result is the exact ticket a scheduler parks.
  @_semantics("tarwin.context.any")
  public borrowing func wait(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64
  ) -> SemaphoreWaitResult {
    gate.lock(pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `wait`. The architecture mask covers the count
  /// test and, when necessary, the complete FIFO insertion edge.
  @_semantics("tarwin.context.any")
  public borrowing func waitInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> SemaphoreWaitResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  private borrowing func tryWaitCritical() -> Bool {
    guard state.pointee.permits != 0 else { return false }
    state.pointee.permits -= 1
    return true
  }

  /// Consume one permit only if it is immediately available.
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

  /// Run `body` once as the consumer of one immediately available permit.
  /// Empty-count evidence consumes nothing, manufactures no waiter and runs
  /// no body. Consumption is complete before the body because the permit is
  /// the consumer work's input; a throwing body therefore cannot trigger a
  /// compensation publication without inflating supply the producer never
  /// published. Unlike `withTryPermitBlocking`, this scope is for
  /// producer/consumer accounting and deliberately does not publish the
  /// unit back afterward.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWait<R: ~Copyable>(
    pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> KernelSemaphoreScopedTryWaitResult<R> {
    guard tryWait(pause: pause) else { return .unavailable }
    return .acquired(try body())
  }

  /// Interrupt-safe form of `withTryWait`. The mask covers only the atomic
  /// empty/free count consumption edge; the arbitrary consumer body runs
  /// after restoration and is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWaitInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> KernelSemaphoreScopedTryWaitResult<R> {
    guard tryWaitInterrupts(pause: pause, mask: mask, restore: restore) else {
      return .unavailable
    }
    return .acquired(try body())
  }

  @_semantics("tarwin.context.any")
  private borrowing func signalCritical(
    count: UInt32,
    wake: (WaitWake) -> Void
  ) -> SemaphoreSignalResult {
    guard count != 0 else { return .invalid }
    let requested = UInt64(count)
    let queued = UInt64(queue.queuedCount())
    let direct = requested < queued ? requested : queued
    let freeIncrease = requested - direct
    let maximum = state.pointee.maximum
    guard freeIncrease <= maximum,
      state.pointee.permits <= maximum - freeIncrease
    else { return .atMaximum }

    state.pointee.permits += freeIncrease
    let woken = queue.wake(count: UInt32(direct), ready: wake)
    if UInt64(woken) != direct {
      // The outer gate makes this impossible for a well-formed private queue:
      // cancellation cannot interleave. Returning ungranted permits is still
      // the only count-preserving response if fixed storage were corrupted.
      state.pointee.permits += direct - UInt64(woken)
    }
    return .signaled(grants: woken, freePermits: state.pointee.permits)
  }

  /// Publish `count` permits. Queued waiters receive permits in exact FIFO
  /// order before any remainder becomes free. The whole batch is validated
  /// against maximum capacity before mutation, so overflow is non-destructive
  /// rather than partially applied.
  ///
  /// `wake` receives frozen evidence for each direct transfer. As with the
  /// underlying wait queue, it runs inside the synchronization gate and must
  /// be bounded, non-sleeping, non-faulting and non-allocating fixed work.
  @_semantics("tarwin.context.any")
  public borrowing func signal(
    count: UInt32 = 1,
    wake: (WaitWake) -> Void = { _ in }
  ) -> SemaphoreSignalResult {
    signal(pause: {}, count: count, wake: wake)
  }

  /// Publish `count` permits with the caller's architecture relaxation hint
  /// shaping contention on the short state gate. The hint never represents
  /// permit waiting and cannot change FIFO grant order.
  @_semantics("tarwin.context.any")
  public borrowing func signal(
    pause: () -> Void,
    count: UInt32 = 1,
    wake: (WaitWake) -> Void = { _ in }
  ) -> SemaphoreSignalResult {
    gate.lock(pause: pause)
    let result = signalCritical(count: count, wake: wake)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `signal`. The complete capacity validation,
  /// direct FIFO transfer batch and free-count publication occur inside the
  /// architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func signalInterrupts(
    count: UInt32 = 1,
    wake: (WaitWake) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> SemaphoreSignalResult {
    signalInterrupts(
      pause: {}, count: count, wake: wake, mask: mask, restore: restore)
  }

  /// Interrupt-safe permit publication with the caller's architecture
  /// relaxation hint shaping lost state-gate retries inside the mask.
  @_semantics("tarwin.context.any")
  public borrowing func signalInterrupts(
    pause: () -> Void,
    count: UInt32 = 1,
    wake: (WaitWake) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> SemaphoreSignalResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = signalCritical(count: count, wake: wake)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Attempt to retract one still-queued wait. True means timeout or
  /// cancellation won before any permit transfer. False means the ticket is
  /// stale or its permit had already been granted; exactly-once resolution at
  /// the scheduler boundary treats the latter as acquisition.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: SemaphoreTicket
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
    _ ticket: SemaphoreTicket,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let removed = queue.cancel(ticket.wait)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return removed
  }

  /// Exact number of permits currently free. Queued demands are not negative
  /// permits, so this count does not change merely because a thread waits.
  @_semantics("tarwin.context.any")
  public borrowing func permitCount() -> UInt64 {
    gate.lock()
    let count = state.pointee.permits
    gate.unlock()
    return count
  }

  /// Interrupt-safe form of `permitCount`.
  @_semantics("tarwin.context.any")
  public borrowing func permitCountInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> UInt64 {
    let ticket = gate.lockInterrupts(mask: mask)
    let count = state.pointee.permits
    gate.unlockInterrupts(ticket, restore: restore)
    return count
  }

  /// Exact number of committed FIFO waiters. Grants removed from this count
  /// already carry permits even if their threads have not yet resumed.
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
}
