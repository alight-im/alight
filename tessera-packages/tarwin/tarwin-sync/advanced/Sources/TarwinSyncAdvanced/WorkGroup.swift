import TarwinSync

/// Activity-count state pinned beside a `KernelWorkGroup` by its caller.
///
/// `active` is the exact number of unfinished work items in the current or
/// accumulating activity epoch. Reaching zero releases every waiter in FIFO
/// order but does not make the group single-use: a later `add` begins a new
/// epoch over the same fixed storage. `maximum` is the invariant capacity of
/// the activity count, independent of how many threads can wait.
public struct KernelWorkGroupState {
  fileprivate var active: UInt64 = 0
  fileprivate var maximum: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One committed work-group wait. The wrapped wait-queue ticket is private so
/// a composition cannot bypass the work group's count gate and cancel directly
/// against the embedded queue.
public struct WorkGroupTicket: Equatable, Sendable {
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

/// Result of one nonblocking work-group wait admission.
public enum WorkGroupWaitResult: Equatable {
  /// No work item was active; the caller does not park.
  case inactive
  /// Work was active and the caller occupies fixed FIFO storage until the
  /// active count reaches zero or timeout/cancellation removes this ticket.
  case queued(WorkGroupTicket)
  /// Fixed waiter storage had no slot. The wait was not committed.
  case full
  /// The thread identifier was zero.
  case invalid
}

/// Result of one batch of work-item admission.
public enum WorkGroupAddResult: Equatable {
  /// The complete batch was added and `active` is the exact new count.
  case added(active: UInt64)
  /// Applying the complete batch would exceed maximum capacity. Nothing was
  /// added; there is no partial batch.
  case atMaximum
  /// `count` was zero. Nothing changed.
  case invalid
}

/// Result of one batch of work-item completion.
public enum WorkGroupDoneResult: Equatable {
  /// The complete batch was consumed and `remaining` work items are still
  /// active.
  case active(remaining: UInt64)
  /// This batch consumed the final active work item. `releases` is the exact
  /// number of already queued waiters whose evidence was published in FIFO
  /// order. The group may be reused by a later `add`.
  case inactive(releases: UInt32)
  /// `count` exceeded the active count. Nothing was consumed; there is no
  /// partial completion batch and no clamped zero transition.
  case underflow
  /// `count` was zero. Nothing changed.
  case invalid
}

/// Gate-consistent diagnostic snapshot of one work group.
public struct KernelWorkGroupSnapshot: Equatable, Sendable {
  /// Maximum number of simultaneously active work items.
  public let maximum: UInt64
  /// Exact number of unfinished work items.
  public let active: UInt64
  /// Number of waiters currently occupying fixed FIFO storage.
  public let queued: Int

  @_semantics("tarwin.context.any")
  public init(maximum: UInt64, active: UInt64, queued: Int) {
    self.maximum = maximum
    self.active = active
    self.queued = queued
  }
}

/// Completion of a scheduler-boundary blocking work-group wait.
public enum BlockingWorkGroupEnd: Equatable, Sendable {
  /// No work was active or the zero transition won. This includes the race
  /// in which timeout or cancellation resumed a waiter after the final
  /// completion had already released its exact ticket.
  case inactive
  /// The deadline won before the zero transition and removed the exact wait.
  case timeout
  /// Cancellation won before the zero transition and removed the exact wait.
  case cancelled
  /// Fixed waiter storage had no slot; the wait was not committed.
  case full
  /// The thread identifier was not valid for admission.
  case invalid
}

/// Result of a scoped work-group drain observation section. `.inactive`
/// means no work was active or the zero transition won and the body ran once
/// after that wait completed. Every other case is the exact blocking
/// admission evidence and means no body ran. A throwing body escapes without
/// changing producer-owned activity or reinserting a synthetic waiter: the
/// wait was already resolved exactly once, and compensation would reorder
/// unrelated FIFO demand or fabricate work completion.
public enum BlockingScopedWorkGroupWaitResult<R: ~Copyable>: ~Copyable {
  case inactive(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped work-group activity section. `.completed` means one
/// work item was admitted, the body ran exactly once while it was active
/// and exactly that item was completed before the result returned,
/// including when the body threw. Every other case is the exact admission
/// evidence and means the body did not run and no item is active. A work
/// item carries no owner identity, so unlike scoped sleeping-lock
/// ownership the completion edge cannot validate the finisher; the
/// exact-completion guarantee is instead structural in the scoped
/// composition, which never completes the admitted item through any other
/// path.
public enum BlockingScopedWorkResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case atMaximum
  case invalid
}

/// Result of a scoped work-group batch activity section. `.completed` means
/// the complete batch was admitted as one all-or-nothing edge, the body ran
/// exactly once while every item in it was active and exactly that batch was
/// completed before the result returned, including when the body threw.
/// `.atMaximum` and `.invalid` are the exact batch admission evidence and
/// mean the body did not run and no item became active.
public enum BlockingScopedWorkBatchResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case atMaximum
  case invalid
}

/// Result of a scoped completion publication for work already counted by a
/// producer. The body runs before the completion edge, so even exact
/// underflow refusal carries the body result: the work happened even though
/// the active count no longer contained the units it was required to finish.
/// `.active` and `.inactive` preserve the primitive's exact remaining-count
/// or FIFO-release evidence beside that result. `.invalid` is upfront refusal
/// of a zero count and runs no body because batch validity does not depend
/// on the body.
public enum BlockingScopedWorkDoneResult<R: ~Copyable>: ~Copyable {
  case active(R, remaining: UInt64)
  case inactive(R, releases: UInt32)
  case underflow(R)
  case invalid
}

/// Fixed-storage dynamically counted work-completion group.
///
/// A work group is the reusable fan-in edge neither a countdown latch nor a
/// semaphore expresses exactly. A latch has an immutable one-use count; a
/// semaphore treats every count as an independently consumable permit. A work
/// group instead tracks a bounded population of unfinished work items whose
/// count may rise and fall, and a wait completes only when the whole active
/// population has drained to zero. Reaching zero is a broadcast edge over the
/// exact committed FIFO batch. The group is reusable: a later `add` begins a
/// new activity epoch without reallocating state or waiter storage.
///
/// Admission and completion share one outer gate. This closes the race a
/// composition would otherwise have between a separate atomic counter and a
/// wait queue: a waiter cannot queue after the final completion has already
/// drained the queue, and the final completion cannot miss a waiter whose
/// admission had already committed. `add` and `done` validate complete batches
/// before mutation, so capacity overflow and count underflow are exact
/// non-destructive evidence rather than partially applied arithmetic.
///
/// Timeout and cancellation affect only the waiting thread. Retracting a
/// still queued ticket never adds work back: producers own the activity
/// count. If cancellation fails for a ticket the scheduler knows was live,
/// the zero transition had already won and the blocking adapter reports
/// `.inactive` even when the machine resumed for timeout.
///
/// A work group has no owner and therefore no priority-inheritance edge.
/// Missing work items are not one executable thread the scheduler can boost;
/// a composition that knows an important producer must represent that policy
/// explicitly. All state and waiter storage is caller-pinned, the primitive
/// allocates nothing and it never performs a scheduler transition itself.
/// Interrupt-safe forms mask exactly the outer work-group gate; because the
/// embedded wait queue is private, that one mask covers count mutation,
/// admission, the zero transition, release publication and cancellation as
/// one serialized edge.
///
/// The caller's bounded architecture `pause` shapes only contention on that
/// short outer gate. It never represents work-drain waiting, which is exact
/// FIFO admission followed by scheduler parking, never runs on an uncontended
/// gate fast path and cannot change FIFO release order because every mutation
/// still occurs only inside the gate. Interrupt forms run any lost gate retry
/// inside the caller's mask, so the closure remains bounded, non-sleeping,
/// non-faulting and non-allocating fixed work.
public struct KernelWorkGroup: ~Copyable {
  private let gate = KernelSpinLock(class: .workGroupState)
  private let state: AdvancedPinnedCell<KernelWorkGroupState>
  private let queue: KernelWaitQueue

  /// Create a dynamically counted work group over caller-pinned state by
  /// adopting one empty fixed-storage wait queue. Consumption is part of the
  /// contract: after adoption the queue is private to the work group and
  /// cannot be used as an independently serialized object.
  /// `maximumActive` must be nonzero and `initialActive` no larger than it.
  /// The queue's sleeper storage determines how many threads may wait; it is
  /// not a semantic limit on active work items.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the state storage is initialized, pinned and reached only through this
  // value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<KernelWorkGroupState>,
    queue: consuming KernelWaitQueue,
    initialActive: UInt64 = 0,
    maximumActive: UInt64
  ) {
    guard maximumActive != 0, initialActive <= maximumActive else { return nil }
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = KernelWorkGroupState()
    state.pointee.active = initialActive
    state.pointee.maximum = maximumActive
    self.state = state
    self.queue = consume queue
  }

  // Caller holds the outer gate. Because the queue is private, no operation
  // can take its embedded gate before the outer gate in the opposite order.
  @_semantics("tarwin.context.any")
  private borrowing func waitCritical(thread: UInt64, context: UInt64) -> WorkGroupWaitResult {
    guard thread != 0 else { return .invalid }
    if state.pointee.active == 0 { return .inactive }
    guard let ticket = queue.prepare(thread: thread, context: context) else {
      return .full
    }
    return .queued(WorkGroupTicket(ticket))
  }

  /// Commit one wait if work is active. The operation itself never sleeps:
  /// `.queued` is the exact ticket a scheduler parks, while `.inactive` means
  /// the zero state was already visible in the same serialized state.
  @_semantics("tarwin.context.any")
  public borrowing func wait(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64
  ) -> WorkGroupWaitResult {
    gate.lock(pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `wait`. The architecture mask covers the active
  /// count test and, when necessary, the complete FIFO insertion edge.
  @_semantics("tarwin.context.any")
  public borrowing func waitInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> WorkGroupWaitResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = waitCritical(thread: thread, context: context)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func addCritical(count: UInt32) -> WorkGroupAddResult {
    guard count != 0 else { return .invalid }
    let increase = UInt64(count)
    let maximum = state.pointee.maximum
    guard increase <= maximum,
      state.pointee.active <= maximum - increase
    else { return .atMaximum }
    state.pointee.active += increase
    return .added(active: state.pointee.active)
  }

  /// Add `count` unfinished work items. The complete batch is validated
  /// against maximum capacity before mutation, so overflow is non-destructive
  /// rather than partially applied. Adding while waiters are queued is exact:
  /// those waiters belong to the still-active accounting epoch and complete
  /// when it next reaches zero.
  @_semantics("tarwin.context.any")
  public borrowing func add(
    pause: () -> Void = {}, count: UInt32 = 1
  ) -> WorkGroupAddResult {
    gate.lock(pause: pause)
    let result = addCritical(count: count)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `add`. Capacity validation and count mutation
  /// occur inside the architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func addInterrupts(
    pause: () -> Void = {},
    count: UInt32 = 1,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> WorkGroupAddResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = addCritical(count: count)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func doneCritical(
    count: UInt32,
    release: (WaitWake) -> Void
  ) -> WorkGroupDoneResult {
    guard count != 0 else { return .invalid }
    let finished = UInt64(count)
    guard state.pointee.active >= finished else { return .underflow }
    state.pointee.active -= finished
    if state.pointee.active != 0 {
      return .active(remaining: state.pointee.active)
    }
    let releases = queue.wake(count: .max, ready: release)
    return .inactive(releases: releases)
  }

  /// Complete `count` work items. The operation never parks. When it consumes
  /// the final active item, every already queued waiter is released in FIFO
  /// order inside the same state edge. `release` receives frozen evidence for
  /// each such waiter and runs inside synchronization gates, so it must be
  /// bounded, non-sleeping, non-faulting and non-allocating fixed work.
  @_semantics("tarwin.context.any")
  public borrowing func done(
    pause: () -> Void = {},
    count: UInt32 = 1,
    release: (WaitWake) -> Void = { _ in }
  ) -> WorkGroupDoneResult {
    gate.lock(pause: pause)
    let result = doneCritical(count: count, release: release)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `done`. Count mutation, zero detection and the
  /// complete FIFO release batch occur inside the architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func doneInterrupts(
    pause: () -> Void = {},
    count: UInt32 = 1,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> WorkGroupDoneResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = doneCritical(count: count, release: release)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelCritical(_ ticket: WorkGroupTicket) -> Bool {
    queue.cancel(ticket.wait)
  }

  /// Retract one still-queued wait. True means timeout or cancellation won
  /// before the zero transition. False means the ticket is stale or the zero
  /// transition had already removed it; exactly-once resolution at the
  /// scheduler boundary treats the latter as `.inactive`.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: WorkGroupTicket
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
    _ ticket: WorkGroupTicket,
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
  private borrowing func snapshotCritical() -> KernelWorkGroupSnapshot {
    KernelWorkGroupSnapshot(
      maximum: state.pointee.maximum,
      active: state.pointee.active,
      queued: queue.queuedCount())
  }

  /// Exact constant-time diagnostic state, serialized with admission, count
  /// mutation and cancellation rather than assembled from racy samples.
  @_semantics("tarwin.context.any")
  public borrowing func snapshot() -> KernelWorkGroupSnapshot {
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
  ) -> KernelWorkGroupSnapshot {
    let ticket = gate.lockInterrupts(mask: mask)
    let snapshot = snapshotCritical()
    gate.unlockInterrupts(ticket, restore: restore)
    return snapshot
  }

  /// Wait for the active population to drain and sleep until the zero
  /// transition wins, fixed waiter storage is full, the monotonic deadline
  /// fires or the scheduler cancels the wait. Timeout or cancellation
  /// retracts only this wait; it never changes the producer-owned activity
  /// count. When the zero transition wins first, the result is `.inactive`
  /// even if the scheduler edge that resumed the caller was timeout.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlocking<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingWorkGroupEnd {
    switch wait(pause: pause, thread: thread, context: context) {
    case .inactive:
      return .inactive
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        // A correctly matched work-group wake means the zero transition had
        // already removed this exact ticket before the scheduler resumed it.
        return .inactive
      case .timeout:
        return cancel(pause: pause, ticket) ? .timeout : .inactive
      case .cancelled:
        return cancel(pause: pause, ticket) ? .cancelled : .inactive
      }
    }
  }

  /// Interrupt-safe admission and cancellation form of `waitBlocking`. The
  /// scheduler park itself remains unmasked thread-context work.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingInterrupts<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWorkGroupEnd {
    switch waitInterrupts(
      pause: pause, thread: thread, context: context,
      mask: mask, restore: restore)
    {
    case .inactive:
      return .inactive
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        return .inactive
      case .timeout:
        return cancelInterrupts(pause: pause, ticket, mask: mask, restore: restore)
          ? .timeout : .inactive
      case .cancelled:
        return cancelInterrupts(pause: pause, ticket, mask: mask, restore: restore)
          ? .cancelled : .inactive
      }
    }
  }

  /// Complete one blocking drain wait and run `body` once only when no work
  /// was active or the zero transition won. Timeout, cancellation,
  /// fixed-storage exhaustion and invalid admission run no body. A throwing
  /// body escapes without changing producer-owned activity or reinserting a
  /// synthetic waiter: the wait was already resolved exactly once, and
  /// compensation would reorder unrelated FIFO demand or fabricate work
  /// completion.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkGroupWaitResult<R> {
    switch waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine)
    {
    case .inactive: return .inactive(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitBlocking`. Admission and cancellation
  /// retain the primitive's masked edges; the scheduler park and caller body
  /// are never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkGroupWaitResult<R> {
    switch waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .inactive: return .inactive(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete work and forward every exact waiter release to the scheduler
  /// when this batch drains the active count to zero.
  @_semantics("tarwin.context.any")
  public borrowing func doneBlocking<M: WaitQueueBlockingMachine>(
    count: UInt32 = 1,
    pause: () -> Void = {},
    machine: inout M
  ) -> WorkGroupDoneResult {
    done(pause: pause, count: count, release: { machine.wakeWait($0) })
  }

  /// Interrupt-safe work completion and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func doneBlockingInterrupts<M: WaitQueueBlockingMachine>(
    count: UInt32 = 1,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> WorkGroupDoneResult {
    doneInterrupts(
      pause: pause,
      count: count,
      mask: mask, restore: restore,
      release: { machine.wakeWait($0) })
  }

  /// Run `body` as the execution of `count` work items already counted by a
  /// producer, then publish exactly that batch of completions before the
  /// result or error escapes, including when the body throws. A zero count is
  /// invalid input known before the body starts, so it is refused upfront and
  /// runs no body. Active-count underflow cannot be exact upfront because the
  /// count is live shared state; when the completion edge reports it, the
  /// body result is preserved as work-performed refusal evidence and no
  /// partial completion occurs. An invalid answer after the nonzero upfront
  /// proof is primitive corruption rather than body evidence and traps.
  ///
  /// This is intentionally different from `withActiveWorkBlocking`: no item
  /// is admitted here. It is the worker-side completion scope for units whose
  /// producer already increased the active count before queueing or otherwise
  /// transferring the work. When the deferred completion drains the group,
  /// every exact FIFO waiter release reaches the scheduler machine inside the
  /// completion edge.
  @_semantics("tarwin.context.any")
  public borrowing func withDoneBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32 = 1,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkDoneResult<R> {
    guard count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = doneBlocking(count: count, pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true
    switch doneBlocking(count: count, pause: pause, machine: &machine) {
    case .active(let remaining):
      return .active(value, remaining: remaining)
    case .inactive(let releases):
      return .inactive(value, releases: releases)
    case .underflow:
      return .underflow(value)
    case .invalid:
      preconditionFailure("scoped work completion invalidated a nonzero count")
    }
  }

  /// Interrupt-safe form of `withDoneBlocking`. One mask/restore pair covers
  /// the deferred activity-gate completion and its bounded FIFO release
  /// forwarding; the arbitrary worker body is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withDoneBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32 = 1,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkDoneResult<R> {
    guard count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = doneBlockingInterrupts(
          count: count, pause: pause, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true
    switch doneBlockingInterrupts(
      count: count, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .active(let remaining):
      return .active(value, remaining: remaining)
    case .inactive(let releases):
      return .inactive(value, releases: releases)
    case .underflow:
      return .underflow(value)
    case .invalid:
      preconditionFailure("scoped work completion invalidated a nonzero count")
    }
  }

  /// Run `body` as exactly one active work item and complete that item
  /// before returning, including when the body throws. Admission never
  /// parks: `.atMaximum` and `.invalid` are the exact non-scoped admission
  /// evidence and mean the body did not run and no work item is active.
  ///
  /// A work item carries no owner identity, so unlike scoped sleeping-lock
  /// ownership the completion edge cannot validate the finisher; the
  /// exact-completion guarantee is instead structural in this composition,
  /// which never completes the admitted item through any other path. When
  /// the deferred completion drains the active count to zero, the exact
  /// FIFO release batch is forwarded to the same machine before the result
  /// or error escapes. `.underflow` or `.invalid` of that completion after
  /// a proven admission is accounting corruption rather than body evidence
  /// — the admitted item itself proves one unit of the active count — and
  /// traps.
  @_semantics("tarwin.context.any")
  public borrowing func withActiveWorkBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkResult<R> {
    switch add(pause: pause) {
    case .added:
      defer {
        switch doneBlocking(count: 1, pause: pause, machine: &machine) {
        case .active, .inactive:
          break
        case .underflow, .invalid:
          preconditionFailure("scoped work completion contradicted proven admission")
        }
      }
      return .completed(try body())
    case .atMaximum:
      return .atMaximum
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withActiveWorkBlocking`. The mask/restore pair
  /// wraps only the activity-gate sections of admission and the deferred
  /// completion, exactly as in the underlying interrupt forms. The caller
  /// body is never part of that architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withActiveWorkBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkResult<R> {
    switch addInterrupts(pause: pause, mask: mask, restore: restore) {
    case .added:
      defer {
        switch doneBlockingInterrupts(
          count: 1, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .active, .inactive:
          break
        case .underflow, .invalid:
          preconditionFailure("scoped work completion contradicted proven admission")
        }
      }
      return .completed(try body())
    case .atMaximum:
      return .atMaximum
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` as exactly `count` active work items admitted in one
  /// all-or-nothing batch and complete exactly that batch before returning,
  /// including when the body throws. A zero count or a batch that would
  /// exceed maximum capacity is refused before the body runs. Admission never
  /// parks, and the deferred completion forwards any exact FIFO drain release
  /// batch to the same machine before the result or error escapes.
  ///
  /// As in the single-item scope, the admitted units carry no owner identity;
  /// the exact-completion guarantee is structural because this composition
  /// never completes them through another path. Underflow or invalid evidence
  /// after proven batch admission is accounting corruption and traps.
  @_semantics("tarwin.context.any")
  public borrowing func withActiveWorkBatchBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkBatchResult<R> {
    switch add(pause: pause, count: count) {
    case .added:
      defer {
        switch doneBlocking(count: count, pause: pause, machine: &machine) {
        case .active, .inactive:
          break
        case .underflow, .invalid:
          preconditionFailure("scoped work batch completion contradicted proven admission")
        }
      }
      return .completed(try body())
    case .atMaximum:
      return .atMaximum
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withActiveWorkBatchBlocking`. Admission and the
  /// deferred batch completion each use the primitive's masked activity-gate
  /// edge; the arbitrary caller body remains outside the architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func withActiveWorkBatchBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWorkBatchResult<R> {
    switch addInterrupts(pause: pause, count: count, mask: mask, restore: restore) {
    case .added:
      defer {
        switch doneBlockingInterrupts(
          count: count, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .active, .inactive:
          break
        case .underflow, .invalid:
          preconditionFailure("scoped work batch completion contradicted proven admission")
        }
      }
      return .completed(try body())
    case .atMaximum:
      return .atMaximum
    case .invalid:
      return .invalid
    }
  }
}
