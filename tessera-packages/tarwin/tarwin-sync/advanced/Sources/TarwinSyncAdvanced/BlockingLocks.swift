import TarwinSync

/// How one scheduler-owned park completed.
///
/// The machine implementations behind the blocking adapters must report only
/// the outcome of the exact ticket they were given. In particular `.woken` is
/// not a bare nonblocking unpark token: the implementation must have matched
/// the corresponding handoff or wake evidence to this waiting thread before
/// answering it. Token carry-over is useful inside a primitive such as
/// `ThreadParker`, but a sleeping-lock acquisition cannot treat an older token
/// as ownership of the lock.
public enum BlockingParkEnd: Equatable, Sendable {
  /// The primitive granted or completed this exact wait before cancellation
  /// or timeout won. For a sleeping lock, ownership was already transferred.
  case woken
  /// The monotonic deadline fired before the primitive's grant edge. The
  /// parking machine has not removed the primitive ticket; the blocking
  /// adapter performs that cancellation and resolves the race exactly.
  case timeout
  /// Scheduler or thread cancellation fired before the primitive's grant
  /// edge, with the same unresolved-ticket contract as `.timeout`.
  case cancelled
}

/// Completion of a blocking sleeping-lock acquisition.
public enum BlockingAcquireEnd: Equatable, Sendable {
  /// The caller owns the lock. This includes the race in which cancellation
  /// or timeout resumed the caller but the lock's handoff had already won:
  /// ownership cannot be refused after it was transferred.
  case acquired
  /// The deadline won before ownership transfer and removed the exact ticket.
  case timeout
  /// Cancellation won before ownership transfer and removed the exact ticket.
  case cancelled
  /// The primitive's fixed waiter storage had no slot.
  case full
  /// The caller or ticket was not valid for the operation.
  case invalid
}

/// Result of a scoped sleeping-lock critical section. `.completed` means
/// acquisition won, the body ran exactly once and the same ownership was
/// released before the result returned, including when the body threw. Every
/// other case is the exact blocking-admission evidence and means the body did
/// not run and no ownership exists.
public enum BlockingScopedLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped nonblocking mutex acquisition. `.completed` means the
/// try edge won, the body ran exactly once and the same ownership was
/// released through the scheduler-boundary adapter before the result
/// returned, including when the body threw. `.contended` and `.invalid` are
/// the exact try-admission evidence and run no body. Fixed waiter storage is
/// not a failure case because a try acquisition never consumes a waiter.
public enum BlockingScopedMutexTryLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case invalid
}

/// Result of a scoped nonblocking reader-writer acquisition. `.completed`
/// means the try edge won, the body ran exactly once and the same shared or
/// exclusive ownership was released through the scheduler-boundary adapter
/// before the result returned, including when the body threw. The other
/// cases are the exact try-admission evidence and run no body: `.contended`
/// includes writer-preference exclusion, `.full` is fixed shared-owner
/// storage exhaustion and `.invalid` is malformed or recursive ownership.
public enum BlockingScopedRwTryLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case full
  case invalid
}

/// Result of a scoped semaphore-permit critical section. `.completed` means
/// one permit was acquired, the body ran exactly once while holding it and
/// exactly one permit was published back before the result returned,
/// including when the body threw. Every other case is the exact
/// blocking-admission evidence and means the body did not run and no permit
/// is held. A semaphore permit carries no owner identity, so unlike scoped
/// sleeping-lock ownership the release edge cannot validate the holder; the
/// exact-publication guarantee is instead structural in this composition,
/// which never publishes the acquired permit through any other path.
public enum BlockingScopedPermitResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped semaphore-permit consumption section. `.acquired`
/// means exactly one permit was acquired exactly once and the body ran once
/// as the consumer of that unit. Every other case is exact blocking-admission
/// evidence and runs no body. Unlike the permit critical section, this form
/// deliberately does not publish the unit back: it is for compositions in
/// which the semaphore count itself is the consumed work or resource supply.
public enum BlockingScopedSemaphoreWaitResult<R: ~Copyable>: ~Copyable {
  case acquired(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped nonblocking semaphore-permit critical section.
/// `.completed` means one immediately available permit was consumed by the
/// try edge, the body ran exactly once while holding it and exactly one
/// permit was published back through the scheduler-forwarding adapter before
/// the result returned, including when the body threw. `.unavailable` means
/// no free permit existed; the scope ran no body, queued nothing and mutated
/// no counting or waiter state. Timeout, cancellation, fixed waiter storage
/// and thread identity are not outcomes because this admission never waits.
public enum BlockingScopedSemaphoreTryPermitResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case unavailable
}

/// Result of a scoped semaphore permit publication section. The body is the
/// work whose completion publishes `count` permits; it runs exactly once for
/// every nonzero count. On normal return the body result is paired with the
/// exact deferred publication evidence: `.signaled` preserves the direct
/// FIFO grant count and the exact free count after transfer, while
/// `.atMaximum` means the complete batch would have exceeded maximum
/// capacity, so nothing was granted and the free count did not change — the
/// work happened even though its publication was refused, exactly as a full
/// bounded-queue publication carries its body result. `.invalid` is upfront
/// refusal of a zero count that runs no body, because batch validity does
/// not depend on the body. When the body throws, the same complete-batch
/// publication attempt still runs before the error escapes, but no result
/// exists to carry its evidence.
///
/// This is completion assistance rather than admission: semaphore signals
/// are anonymous publication edges, and capacity refusal is exact evidence
/// rather than hidden retry. A composition whose failed body must not
/// release waiters publishes a different explicit state instead of using
/// this scope.
public enum BlockingScopedSemaphoreSignalResult<R: ~Copyable>: ~Copyable {
  case signaled(R, grants: UInt32, freePermits: UInt64)
  case atMaximum(R)
  case invalid
}

/// Result of a scoped read-to-write ownership-transition critical section.
/// `.completed` means shared acquisition won, conversion to exclusive
/// ownership won, the body ran exactly once as writer and the write ownership
/// was released before the result returned, including when the body threw.
/// The `read` cases are the exact shared-admission evidence and mean no
/// ownership ever existed. The `upgrade` cases are the exact conversion
/// evidence and mean the body did not run and the intermediate read ownership
/// was released before the result returned: conversion timeout or
/// cancellation retracts only the conversion ticket in the primitive, so the
/// scoped form still owes the caller's read ownership a matching release.
/// `.invalid` is shared-admission evidence only. A conversion contradiction
/// after proven read ownership is primitive ownership corruption rather than
/// body evidence and traps, exactly like a release contradiction.
public enum BlockingScopedUpgradeResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case readTimeout
  case readCancelled
  case readFull
  case invalid
  case upgradeTimeout
  case upgradeCancelled
  case upgradeFull
  case upgradeContended
}

/// Result of a scoped nonblocking continuous write-to-read ownership
/// transition. `.completed` means exclusive try admission won, continuous
/// ownership was atomically downgraded before the body, the body ran once as
/// reader and exactly that shared ownership was released before return.
/// `.contended` and `.invalid` are the exact exclusive try-admission evidence
/// and run no body. There is no `.full` case because exclusive admission
/// consumes no fixed shared-owner or waiter storage.
public enum BlockingScopedRwTryDowngradeResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case invalid
}

/// Result of a scoped nonblocking read-to-write ownership-transition
/// critical section. `.completed` means shared try admission won, the
/// continuous conversion to exclusive ownership won because this thread was
/// the sole active reader, the body ran exactly once as writer and the write
/// ownership was released before the result returned, including when the body
/// threw. `.readContended`, `.readFull` and `.invalid` are the exact shared
/// try-admission evidence and mean no ownership ever existed. `.upgradeContended`
/// means the shared try edge won but the nonblocking conversion found another
/// active reader or a competing conversion; the scope released that intermediate
/// read ownership before returning and ran no body. No timeout, cancellation or
/// waiter-storage case exists because neither admission nor conversion queues.
public enum BlockingScopedRwTryUpgradeResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case readContended
  case readFull
  case invalid
  case upgradeContended
}

/// Completion of a blocking read-to-write conversion.
///
/// Unlike an acquisition timeout, conversion timeout or cancellation is not
/// loss of the caller's original ownership: when either case is returned the
/// exact conversion ticket was retracted and the caller still owns the lock
/// as a reader. `.acquired` means conversion won — immediately, through wake
/// evidence, or through a cancellation race the primitive had already won —
/// and the caller now owns the writer side.
public enum BlockingUpgradeEnd: Equatable, Sendable {
  case acquired
  case timeout
  case cancelled
  /// The primitive's fixed waiter storage had no slot for the conversion.
  case full
  /// Another active reader already had a conversion queued. Queueing this one
  /// too would create the two-reader upgrade deadlock; no state changed.
  case upgradeContended
  /// The caller was not an active reader or repeated its own conversion.
  case invalid
}

/// Completion of a blocking wait-queue admission.
public enum BlockingWaitEnd: Equatable, Sendable {
  /// The queue's wake edge won. Where admission used an exclusion predicate,
  /// this also means the condition was not already satisfied at insertion.
  case woken
  /// The condition was already satisfied while the queue gate was held, so no
  /// waiter was committed and no block/ready pair was synthesized.
  case excluded
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped wait-queue observation section. `.woken` means the
/// exact wake edge won before timeout or cancellation and the body ran once
/// after that wait completed. Every other case is the exact blocking
/// admission evidence and means no body ran. A throwing body escapes without
/// compensating queue mutation: the wait was already completed exactly once,
/// and reinserting a synthetic waiter would reorder unrelated FIFO demand.
public enum BlockingScopedWaitResult<R: ~Copyable>: ~Copyable {
  case woken(R)
  case excluded
  case timeout
  case cancelled
  case full
  case invalid
}

/// Completion of a blocking permanent-completion wait.
public enum BlockingCompletionEnd: Equatable, Sendable {
  /// Completion had already happened or won the exactly-once wake race.
  case complete
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped permanent-completion publication section. The body is
/// the work whose termination publishes the one-shot completion; it runs
/// exactly once in every case. On normal return the body result is paired
/// with exactly-once publication evidence: `.completed` means this scope
/// performed the permanent edge and forwarded its exact FIFO release batch,
/// while `.alreadyComplete` means completion had already been published and
/// this scope changed no primitive state. When the body throws, the same
/// exactly-once publication attempt still runs before the error escapes, but
/// no result exists to carry its evidence.
///
/// This is completion assistance rather than admission: a completion object
/// has no per-producer capability or backpressure. The scope is appropriate
/// only when success and failure both terminate the represented operation;
/// a composition whose failed body must not complete the object must publish
/// a different state explicitly instead of using this scope.
public enum BlockingScopedCompletionResult<R: ~Copyable>: ~Copyable {
  case completed(R, grants: UInt32)
  case alreadyComplete(R)
}

/// Result of a scoped permanent-completion observation section.
/// `.complete` means completion was already visible or won the exactly-once
/// wake race and the body ran once after that wait completed. Every other
/// case is the exact blocking admission evidence and means no body ran. A
/// throwing body escapes without compensating queue mutation: completion
/// waiting has no ownership to roll back, and reinserting a synthetic waiter
/// after its exact resolution would reorder unrelated FIFO demand.
public enum BlockingScopedCompletionWaitResult<R: ~Copyable>: ~Copyable {
  case complete(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Completion of a blocking countdown-latch wait.
public enum BlockingLatchEnd: Equatable, Sendable {
  /// The latch was already open or its permanent open edge won. This includes
  /// the race in which timeout or cancellation resumed a waiter after the
  /// final count-down had already released it.
  case open
  /// The deadline won before the open edge and removed the exact waiter.
  case timeout
  /// Cancellation won before the open edge and removed the exact waiter.
  case cancelled
  /// Fixed waiter storage had no slot; the wait was not committed.
  case full
  /// The thread identifier was not valid for admission.
  case invalid
}

/// Result of a scoped countdown-latch observation section. `.open` means
/// the latch was already permanently open or its open edge won and the body
/// ran once after that wait completed. Every other case is the exact
/// blocking admission evidence and means no body ran. A throwing body
/// escapes without restoring count-down events or reinserting a synthetic
/// waiter: producers own the fan-in count, the wait was already resolved
/// exactly once, and compensation would reorder unrelated FIFO demand.
public enum BlockingScopedLatchWaitResult<R: ~Copyable>: ~Copyable {
  case open(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped single-event latch count-down section. The body is the
/// work whose completion contributes one already-counted event; it runs
/// exactly once in every case. On normal return the exact deferred count-down
/// evidence is paired with the body result: `.counted` leaves the latch
/// closed, `.opened` is the permanent open edge and `.alreadyOpen` means
/// racing or extra producers had consumed the count before this body's event.
/// When the body throws, the same one-event publication still runs before the
/// error escapes, but no result exists to carry its evidence.
///
/// This is a completion scope, not an admission scope: latch events are
/// anonymous and the initial count is fixed, so there is no individual unit
/// capability to acquire before the body. A composition that needs exact
/// admission/backpressure uses `KernelWorkGroup` or a semaphore instead.
public enum BlockingScopedLatchCountDownResult<R: ~Copyable>: ~Copyable {
  case counted(R, remaining: UInt64)
  case opened(R, releases: UInt32)
  case alreadyOpen(R)
}

/// Result of a scoped serialized-batch latch count-down section. The body is
/// the fixed batch of work whose completion contributes `count` events; it
/// runs exactly once for every nonzero count. Normal return pairs the body
/// result with exact prefix-consumption evidence. `.alreadyOpen` means no
/// event was needed, while `.invalid` means a zero count was refused before
/// the body ran. A throwing body still publishes its complete batch before
/// the error escapes.
public enum BlockingScopedLatchCountDownBatchResult<R: ~Copyable>: ~Copyable {
  case counted(R, consumed: UInt32, remaining: UInt64)
  case opened(R, consumed: UInt32, releases: UInt32)
  case alreadyOpen(R)
  case invalid
}

/// Completion of a blocking kernel-event wait.
public enum BlockingEventEnd: Equatable, Sendable {
  /// The event was already signaled or its signal-transfer edge won. This
  /// includes the race in which timeout or cancellation resumed the waiter
  /// after a set had already released its exact ticket.
  case signaled
  /// The deadline won before signal transfer and removed the exact waiter.
  case timeout
  /// Cancellation won before signal transfer and removed the exact waiter.
  case cancelled
  /// Fixed waiter storage had no slot; the wait was not committed.
  case full
  /// The thread identifier was not valid for admission.
  case invalid
}

/// Result of a scoped kernel-event observation section. `.signaled` means
/// the signal was already visible or its exact transfer edge won and the
/// body ran once after that wait completed. Every other case is the exact
/// blocking admission evidence and means no body ran. A throwing body
/// escapes without republishing or reinserting anything: an auto-reset
/// signal was already consumed or transferred exactly once, a manual signal
/// was already observed, and synthetic compensation would reorder unrelated
/// FIFO demand or manufacture a second token.
public enum BlockingScopedEventWaitResult<R: ~Copyable>: ~Copyable {
  case signaled(R)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Result of a scoped kernel-event signal publication section. The body is
/// the work whose completion publishes one event signal; it runs exactly
/// once in every case. On normal return the exact deferred publication
/// evidence is paired with the body result: `.set` preserves the number of
/// FIFO waiters released and whether unclaimed signal state remained
/// latched, while `.alreadySignaled` means a visible signal already existed
/// and this scope manufactured no second auto-reset token. When the body
/// throws, the same publication still runs before the error escapes, but no
/// result exists to carry its evidence.
///
/// This is a completion scope, not an admission scope: event signals are
/// anonymous publication edges rather than owned units. Compositions that
/// need exact producer admission or backpressure use a semaphore, work
/// group or countdown latch instead.
public enum BlockingScopedEventSignalResult<R: ~Copyable>: ~Copyable {
  case set(R, grants: UInt32, latched: Bool)
  case alreadySignaled(R)
}

/// Result of a scoped wait-queue wake publication section. The body is the
/// work whose completion wakes up to the caller-selected count of waiters
/// in FIFO order; it runs exactly once in every case because the bare wake
/// edge has no admission or refusal surface. `.woken` pairs the body result
/// with the exact count of waiters whose frozen exact-ticket wake evidence
/// reached the scheduler machine inside the publication edge before the
/// result escaped. A zero count is exact evidence — the complete empty
/// publication of a wake that found no waiter, or the primitive's valid
/// wake-nobody spelling for a caller-selected zero count — never a refusal.
/// When the body throws, the same publication still runs before the error
/// escapes, but no result exists to carry its evidence.
public enum BlockingScopedWakeResult<R: ~Copyable>: ~Copyable {
  case woken(R, count: UInt32)
}

/// Result of a scoped edge-wait-queue wake publication section. The body is
/// the work whose completion publishes one FIFO or selector-matched edge
/// wake carrying its exact frozen snapshot; it runs exactly once in every
/// case because the edge wake edge has no admission or refusal surface.
/// `.woken` pairs the body result with the exact count of waiters whose
/// frozen exact-ticket evidence — snapshot included — reached the scheduler
/// machine inside the publication edge before the result escaped. A zero
/// count is exact evidence: the complete empty publication of a wake that
/// found no waiter, a wake-nobody caller-selected zero count, or a matched
/// wake whose bits intersected no queued selector, never a refusal. When
/// the body throws, the same publication still runs before the error
/// escapes, but no result exists to carry its evidence.
public enum BlockingScopedEdgeWakeResult<R: ~Copyable>: ~Copyable {
  case woken(R, count: UInt32)
}

/// Completion of a blocking reusable-barrier arrival.
public enum BlockingBarrierEnd: Equatable, Sendable {
  /// The caller's generation completed. This includes the final arrival,
  /// which never parks, and the race in which a timeout or cancellation
  /// resumed a queued participant after completion had already released it.
  case released
  /// The deadline won before generation completion and retracted the exact
  /// arrival, so it no longer counts toward the generation.
  case timeout
  /// Cancellation won before generation completion and retracted the exact
  /// arrival, so it no longer counts toward the generation.
  case cancelled
  /// Defensive corruption evidence for storage exhaustion in a barrier whose
  /// initialized capacity invariant made that state unreachable. The arrival
  /// was not counted.
  case full
  /// The thread identifier was not valid for admission.
  case invalid
}

/// Result of a scoped reusable-barrier arrival section. The body is the work
/// whose completion constitutes one party's arrival; except for upfront
/// invalid-thread refusal it runs exactly once before the arrival edge. On
/// normal return the body value is paired with the exact blocking-arrival
/// evidence. `.released` means the generation completed and every required
/// scheduler release was forwarded. `.timeout` and `.cancelled` mean the
/// exact arrival was retracted after the body, so the body result exists but
/// no party remains counted. `.full` is defensive corruption evidence for
/// the same impossible-storage case as the primitive adapter. `.invalid` is
/// zero-thread input refused before the body runs and therefore carries no
/// result.
///
/// This is completion assistance rather than party admission: a reusable
/// barrier has no per-party capability, and a throwing body still arrives
/// and resolves its wait before the error escapes so a failed participant
/// cannot silently strand the generation.
public enum BlockingScopedBarrierArrivalResult<R: ~Copyable>: ~Copyable {
  case released(R)
  case timeout(R)
  case cancelled(R)
  case full(R)
  case invalid
}

/// Scheduler boundary a blocking `KernelMutex` composition implements.
///
/// `parkMutex` is called without any mutex gate held and returns when this
/// exact ticket is woken, reaches its monotonic-clock deadline or is
/// cancelled. `deadline == UInt64.max` is the infinite deadline. The machine
/// may use `ThreadParker`, a run queue or another scheduler primitive to
/// sleep, but it must not cancel the mutex ticket itself: the adapter performs
/// that cancellation after the machine resumes, because only the mutex gate
/// can linearize timeout against ownership handoff.
///
/// `wakeMutex` is invoked after ownership transfer, outside the mutex gate.
/// It must ready the named thread without failing; waiter storage and wake
/// storage are scheduler-owned fixed storage. `donateMutex` and
/// `publishMutexInheritance` are the priority-inheritance edges. The latter
/// runs inside the mutex gate, so it must be bounded, non-sleeping,
/// non-faulting and non-allocating and must not re-enter this mutex.
public protocol MutexBlockingMachine: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func parkMutex(_ ticket: MutexTicket, deadline: UInt64) -> BlockingParkEnd
  @_semantics("tarwin.context.any")
  mutating func wakeMutex(_ handoff: MutexHandoff)
  @_semantics("tarwin.context.any")
  mutating func donateMutex(_ donation: MutexDonation)
  @_semantics("tarwin.context.any")
  mutating func publishMutexInheritance(_ state: MutexOwnerState)
}

extension KernelMutex {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: MutexBlockingMachine>(
    _ result: MutexAcquireResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingAcquireEnd {
    switch result {
    case .acquired: return .acquired
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket, donation: let donation):
      if let donation { machine.donateMutex(donation) }
      switch machine.parkMutex(ticket, deadline: deadline) {
      case .woken:
        // Handoff ownership precedes the scheduler wake. A machine that has
        // correctly matched this exact ticket therefore already owns the lock.
        return .acquired
      case .timeout:
        let removed = cancel(pause: pause, ticket) { state in
          machine.publishMutexInheritance(state)
        }
        return removed ? .timeout : .acquired
      case .cancelled:
        let removed = cancel(pause: pause, ticket) { state in
          machine.publishMutexInheritance(state)
        }
        return removed ? .cancelled : .acquired
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: MutexBlockingMachine>(
    _ result: MutexAcquireResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd {
    switch result {
    case .acquired: return .acquired
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket, donation: let donation):
      if let donation { machine.donateMutex(donation) }
      switch machine.parkMutex(ticket, deadline: deadline) {
      case .woken:
        return .acquired
      case .timeout:
        let removed = cancelInterrupts(
          pause: pause,
          ticket,
          publishInheritance: { state in machine.publishMutexInheritance(state) },
          mask: mask, restore: restore)
        return removed ? .timeout : .acquired
      case .cancelled:
        let removed = cancelInterrupts(
          pause: pause,
          ticket,
          publishInheritance: { state in machine.publishMutexInheritance(state) },
          mask: mask, restore: restore)
        return removed ? .cancelled : .acquired
      }
    }
  }

  /// Sleep until this mutex is acquired, its fixed storage is full, the
  /// monotonic `deadline` fires or the scheduler cancels the wait.
  ///
  /// This is the complete sleeping edge of the primitive: queue admission and
  /// donation are performed by `KernelMutex`, the machine performs the actual
  /// thread block, and timeout/cancellation is resolved through `cancel` after
  /// the machine resumes. If handoff won first the result is `.acquired`, even
  /// when the scheduler edge that resumed the thread was its timeout.
  @_semantics("tarwin.context.any")
  public borrowing func lockBlocking<M: MutexBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingAcquireEnd {
    let admission = lock(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause)
    return finishBlockingAdmission(
      admission, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe admission and cancellation form of `lockBlocking`. The
  /// park itself remains a thread-context scheduler operation; `mask` and
  /// `restore` wrap only the mutex gate critical sections.
  @_semantics("tarwin.context.any")
  public borrowing func lockBlockingInterrupts<M: MutexBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd {
    let admission = lockInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      admission, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Blocking acquisition with paravirtual steal-time owner evidence but no
  /// directed-yield interface, preserving `lockParavirtual`'s spin decision.
  @_semantics("tarwin.context.any")
  public borrowing func lockBlockingParavirtual<M: MutexBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe
  ) -> BlockingAcquireEnd {
    let admission = lockParavirtual(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, paravirtualOwner: paravirtualOwner)
    return finishBlockingAdmission(
      admission, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `lockBlockingParavirtual`.
  @_semantics("tarwin.context.any")
  public borrowing func lockBlockingParavirtualInterrupts<M: MutexBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe
  ) -> BlockingAcquireEnd {
    let admission = lockParavirtualInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, mask: mask, restore: restore,
      paravirtualOwner: paravirtualOwner)
    return finishBlockingAdmissionInterrupts(
      admission, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Blocking acquisition with paravirtual steal-time evidence and the
  /// architecture's directed yield. The underlying mutex still performs at
  /// most one bounded yield before ordinary sleeping admission.
  @_semantics("tarwin.context.any")
  public borrowing func lockBlockingParavirtualYield<M: MutexBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield
  ) -> BlockingAcquireEnd {
    let admission = lockParavirtualYield(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, paravirtualOwner: paravirtualOwner,
      yieldToOwner: yieldToOwner)
    return finishBlockingAdmission(
      admission, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `lockBlockingParavirtualYield`.
  @_semantics("tarwin.context.any")
  public borrowing func lockBlockingParavirtualYieldInterrupts<M: MutexBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield
  ) -> BlockingAcquireEnd {
    let admission = lockParavirtualYieldInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, mask: mask, restore: restore,
      paravirtualOwner: paravirtualOwner, yieldToOwner: yieldToOwner)
    return finishBlockingAdmissionInterrupts(
      admission, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Release the mutex and forward a successful handoff to the scheduler.
  /// Ownership transfer happens inside the primitive before `wakeMutex` runs,
  /// so the awakened thread cannot be overtaken by a later acquisition.
  @_semantics("tarwin.context.any")
  public borrowing func unlockBlocking<M: MutexBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M
  ) -> MutexUnlockResult {
    let result = unlock(pause: pause, thread: thread)
    if case .handedOff(let handoff) = result { machine.wakeMutex(handoff) }
    return result
  }

  /// Interrupt-safe release and handoff publication. The scheduler wake is
  /// deliberately delivered after the architecture mask is restored: the
  /// mutex's ownership edge is inside the primitive, while a scheduler ready
  /// transition does not belong in the interrupt-critical section.
  @_semantics("tarwin.context.any")
  public borrowing func unlockBlockingInterrupts<M: MutexBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> MutexUnlockResult {
    let result = unlockInterrupts(
      pause: pause, thread: thread, mask: mask, restore: restore)
    if case .handedOff(let handoff) = result { machine.wakeMutex(handoff) }
    return result
  }

  /// Run `body` inside one blocking mutex acquisition and release exactly
  /// that ownership before returning, including when the body throws. The
  /// admission ticket, if one exists, never escapes the primitive's blocking
  /// composition; `.timeout`, `.cancelled`, `.full` and `.invalid` preserve
  /// the non-scoped acquisition evidence and run no body.
  ///
  /// A handoff wake generated by the deferred release is forwarded to the
  /// same machine before the result or error escapes. Failure of the release
  /// edge after a successful scoped acquisition is primitive ownership
  /// corruption rather than body evidence and traps.
  @_semantics("tarwin.context.any")
  public borrowing func withLockBlocking<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch lockBlocking(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &machine)
    {
    case .acquired:
      defer {
        switch unlockBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withLockBlocking`. The mask/restore pair wraps
  /// only the mutex gate sections in acquisition, timeout or cancellation
  /// resolution and the deferred release, exactly as in the underlying
  /// interrupt forms. Neither scheduler parking nor the caller body is part
  /// of that architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withLockBlockingInterrupts<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch lockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &machine, mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch unlockBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Scoped blocking acquisition with paravirtual owner steal-time evidence.
  /// The probe shapes only acquisition exactly as in the manual form; once
  /// ownership is acquired the body and deferred release have the ordinary
  /// scoped pairing. Refusal cases run no body and need no release.
  @_semantics("tarwin.context.any")
  public borrowing func withLockBlockingParavirtual<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch lockBlockingParavirtual(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &machine, paravirtualOwner: paravirtualOwner)
    {
    case .acquired:
      defer {
        switch unlockBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe scoped acquisition with paravirtual owner steal-time
  /// evidence. Probe, relaxation and any bounded spin behavior remain before
  /// the primitive's masked gate sections exactly as in the manual form.
  @_semantics("tarwin.context.any")
  public borrowing func withLockBlockingParavirtualInterrupts<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch lockBlockingParavirtualInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &machine, mask: mask, restore: restore,
      paravirtualOwner: paravirtualOwner)
    {
    case .acquired:
      defer {
        switch unlockBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Scoped blocking acquisition with steal-time evidence and the bounded
  /// directed-yield hypercall. The scope changes neither the one-yield
  /// paravirtual contract nor owner-word rechecking; it only hides the
  /// pairing of successful ownership with its exact release.
  @_semantics("tarwin.context.any")
  public borrowing func withLockBlockingParavirtualYield<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch lockBlockingParavirtualYield(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &machine, paravirtualOwner: paravirtualOwner,
      yieldToOwner: yieldToOwner)
    {
    case .acquired:
      defer {
        switch unlockBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe scoped acquisition with steal-time evidence and directed
  /// yield. Probe and hypercall behavior remain outside the mask while the
  /// admission, cancellation-resolution and deferred-release gate sections use
  /// exact independent mask/restore intervals.
  @_semantics("tarwin.context.any")
  public borrowing func withLockBlockingParavirtualYieldInterrupts<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch lockBlockingParavirtualYieldInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &machine, mask: mask, restore: restore,
      paravirtualOwner: paravirtualOwner, yieldToOwner: yieldToOwner)
    {
    case .acquired:
      defer {
        switch unlockBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` inside one nonblocking mutex try acquisition and release
  /// exactly that ownership before returning, including when the body throws.
  /// Admission never spins, queues or parks: `.contended` and `.invalid` are
  /// the primitive's exact try evidence and run no body. A successful scope
  /// can still publish a handoff at its deferred release because other threads
  /// may queue behind the ownership while the body runs; that wake is
  /// forwarded to the same machine before the result or error escapes.
  @_semantics("tarwin.context.any")
  public borrowing func withTryLockBlocking<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedMutexTryLockResult<R> {
    switch tryLock(
      pause: pause, thread: thread, context: context, precedence: precedence)
    {
    case .acquired:
      defer {
        switch unlockBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withTryLockBlocking`. The admission and deferred
  /// release use independent exact mask/restore intervals around their state
  /// gates; neither the arbitrary body nor scheduler handoff processing by the
  /// machine's caller is part of those intervals.
  @_semantics("tarwin.context.any")
  public borrowing func withTryLockBlockingInterrupts<M: MutexBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedMutexTryLockResult<R> {
    switch tryLockInterrupts(
      pause: pause, thread: thread, context: context, precedence: precedence,
      mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch unlockBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped mutex try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .invalid:
      return .invalid
    }
  }
}

/// Scheduler boundary a blocking `KernelRwLock` composition implements.
///
/// The same exact-ticket rules apply as for `MutexBlockingMachine`: parking
/// does not cancel the primitive ticket, a `.woken` answer must be matched to
/// this waiter's handoff, and inheritance callbacks are fixed-work scheduler
/// publications. `wakeRw` can be invoked inside the reader-writer state gate
/// because the primitive freezes inheritance evidence there; it therefore has
/// the same bounded non-sleeping contract as `publishRwInheritance`.
///
/// The blocking forms also forward the caller's bounded architecture `pause`
/// to every reader-writer state-gate entry, including timeout or cancellation
/// resolution after the park. This hint shapes only gate compare-exchange or
/// owner-ticket retries; the sleeping ownership wait itself is the machine's
/// park and must never be hidden inside the pause closure.
public protocol RwLockBlockingMachine: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func parkRw(_ ticket: RwTicket, kind: RwWaitKind, deadline: UInt64) -> BlockingParkEnd
  @_semantics("tarwin.context.any")
  mutating func wakeRw(_ wake: RwWake)
  @_semantics("tarwin.context.any")
  mutating func donateRw(_ donation: RwDonation)
  @_semantics("tarwin.context.any")
  mutating func publishRwInheritance(_ state: RwOwnerState)
}

extension KernelRwLock {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: RwLockBlockingMachine>(
    _ result: RwAcquireResult,
    kind: RwWaitKind,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingAcquireEnd {
    switch result {
    case .acquired: return .acquired
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkRw(ticket, kind: kind, deadline: deadline) {
      case .woken:
        return .acquired
      case .timeout:
        let removed = cancel(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) })
        return removed ? .timeout : .acquired
      case .cancelled:
        let removed = cancel(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) })
        return removed ? .cancelled : .acquired
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: RwLockBlockingMachine>(
    _ result: RwAcquireResult,
    kind: RwWaitKind,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd {
    switch result {
    case .acquired: return .acquired
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkRw(ticket, kind: kind, deadline: deadline) {
      case .woken:
        return .acquired
      case .timeout:
        let removed = cancelInterrupts(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) },
          mask: mask, restore: restore)
        return removed ? .timeout : .acquired
      case .cancelled:
        let removed = cancelInterrupts(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) },
          mask: mask, restore: restore)
        return removed ? .cancelled : .acquired
      }
    }
  }

  /// Shared acquisition with the complete sleeping edge. Writer preference,
  /// donation publication and owner activation remain the primitive's;
  /// timeout/cancellation is resolved through the same state gate after the
  /// scheduler resumes the caller.
  @_semantics("tarwin.context.any")
  public borrowing func readLockBlocking<M: RwLockBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingAcquireEnd {
    let admission = readLock(
      pause: pause,
      thread: thread, context: context, precedence: precedence,
      donate: { donation in machine.donateRw(donation) })
    return finishBlockingAdmission(
      admission, kind: .read, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe shared blocking acquisition.
  @_semantics("tarwin.context.any")
  public borrowing func readLockBlockingInterrupts<M: RwLockBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd {
    let admission = readLockInterrupts(
      pause: pause,
      thread: thread, context: context, precedence: precedence,
      donate: { donation in machine.donateRw(donation) },
      mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      admission, kind: .read, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Exclusive acquisition with the complete sleeping edge and the
  /// primitive's writer preference unchanged.
  @_semantics("tarwin.context.any")
  public borrowing func writeLockBlocking<M: RwLockBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingAcquireEnd {
    let admission = writeLock(
      pause: pause,
      thread: thread, context: context, precedence: precedence,
      donate: { donation in machine.donateRw(donation) })
    return finishBlockingAdmission(
      admission, kind: .write, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe exclusive blocking acquisition.
  @_semantics("tarwin.context.any")
  public borrowing func writeLockBlockingInterrupts<M: RwLockBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd {
    let admission = writeLockInterrupts(
      pause: pause,
      thread: thread, context: context, precedence: precedence,
      donate: { donation in machine.donateRw(donation) },
      mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      admission, kind: .write, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingUpgrade<M: RwLockBlockingMachine>(
    _ result: RwUpgradeResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingUpgradeEnd {
    switch result {
    case .upgraded: return .acquired
    case .full: return .full
    case .upgradeContended: return .upgradeContended
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkRw(ticket, kind: .write, deadline: deadline) {
      case .woken:
        return .acquired
      case .timeout:
        let removed = cancel(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) })
        return removed ? .timeout : .acquired
      case .cancelled:
        let removed = cancel(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) })
        return removed ? .cancelled : .acquired
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingUpgradeInterrupts<M: RwLockBlockingMachine>(
    _ result: RwUpgradeResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingUpgradeEnd {
    switch result {
    case .upgraded: return .acquired
    case .full: return .full
    case .upgradeContended: return .upgradeContended
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkRw(ticket, kind: .write, deadline: deadline) {
      case .woken:
        return .acquired
      case .timeout:
        let removed = cancelInterrupts(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) },
          mask: mask, restore: restore)
        return removed ? .timeout : .acquired
      case .cancelled:
        let removed = cancelInterrupts(
          pause: pause,
          ticket,
          wake: { wake in machine.wakeRw(wake) },
          publishInheritance: { state in machine.publishRwInheritance(state) },
          mask: mask, restore: restore)
        return removed ? .cancelled : .acquired
      }
    }
  }

  /// Blocking read-to-write conversion. The caller keeps continuous ownership
  /// throughout: immediate success is already the writer, a queued conversion
  /// is parked as a writer-kind wait while its read ownership remains active,
  /// and a winning timeout or cancellation retracts only the conversion so the
  /// caller is still a reader. A conversion that beats the resuming edge is
  /// reported as `.acquired` and cannot be revoked.
  @_semantics("tarwin.context.any")
  public borrowing func upgradeReadBlocking<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingUpgradeEnd {
    let admission = upgradeRead(
      pause: pause,
      thread: thread,
      donate: { donation in machine.donateRw(donation) },
      publishInheritance: { state in machine.publishRwInheritance(state) })
    return finishBlockingUpgrade(
      admission, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe blocking conversion. The primitive's admission and later
  /// cancellation resolution mask their state-gate sections exactly as in the
  /// unqueued operation; the scheduler park itself remains outside the mask.
  @_semantics("tarwin.context.any")
  public borrowing func upgradeReadBlockingInterrupts<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingUpgradeEnd {
    let admission = upgradeReadInterrupts(
      pause: pause,
      thread: thread,
      donate: { donation in machine.donateRw(donation) },
      publishInheritance: { state in machine.publishRwInheritance(state) },
      mask: mask, restore: restore)
    return finishBlockingUpgradeInterrupts(
      admission, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Release shared ownership and forward every batched writer/reader grant
  /// to the scheduler. Wake evidence carries its exact inherited scheduling
  /// state frozen by the primitive.
  @_semantics("tarwin.context.any")
  public borrowing func unlockReadBlocking<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M
  ) -> RwUnlockResult {
    unlockRead(pause: pause, thread: thread) { wake in machine.wakeRw(wake) }
  }

  /// Interrupt-safe shared release. As in the primitive, grant publication is
  /// inside the masked state-gate section because the wake evidence itself is
  /// created there.
  @_semantics("tarwin.context.any")
  public borrowing func unlockReadBlockingInterrupts<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> RwUnlockResult {
    unlockReadInterrupts(
      pause: pause,
      thread: thread,
      wake: { wake in machine.wakeRw(wake) },
      mask: mask, restore: restore)
  }

  /// Release exclusive ownership and forward the writer-preferred handoff or
  /// atomic reader batch to the scheduler.
  @_semantics("tarwin.context.any")
  public borrowing func unlockWriteBlocking<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M
  ) -> RwUnlockResult {
    unlockWrite(pause: pause, thread: thread) { wake in machine.wakeRw(wake) }
  }

  /// Interrupt-safe exclusive release with the same publication placement as
  /// `unlockWriteInterrupts`.
  @_semantics("tarwin.context.any")
  public borrowing func unlockWriteBlockingInterrupts<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> RwUnlockResult {
    unlockWriteInterrupts(
      pause: pause,
      thread: thread,
      wake: { wake in machine.wakeRw(wake) },
      mask: mask, restore: restore)
  }

  /// Atomically convert exclusive ownership to shared ownership at the
  /// scheduler boundary. The primitive performs the continuous ownership
  /// conversion; this adapter forwards exact post-conversion inheritance
  /// publications and any same-edge reader batch wake evidence to the machine.
  /// No park occurs: the calling thread never loses ownership in a successful
  /// downgrade.
  @_semantics("tarwin.context.any")
  public borrowing func downgradeWriteBlocking<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M
  ) -> RwDowngradeResult {
    downgradeWrite(
      pause: pause,
      thread: thread,
      wake: { wake in machine.wakeRw(wake) },
      publishInheritance: { state in machine.publishRwInheritance(state) })
  }

  /// Interrupt-safe scheduler-boundary downgrade. The architecture mask wraps
  /// exactly the conversion, inheritance publication and batch activation gate
  /// section; the machine callbacks have the same bounded fixed-work contract
  /// as every other reader-writer publication made inside that gate.
  @_semantics("tarwin.context.any")
  public borrowing func downgradeWriteBlockingInterrupts<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> RwDowngradeResult {
    downgradeWriteInterrupts(
      pause: pause,
      thread: thread,
      wake: { wake in machine.wakeRw(wake) },
      publishInheritance: { state in machine.publishRwInheritance(state) },
      mask: mask, restore: restore)
  }

  /// Run `body` inside one blocking shared acquisition and release exactly
  /// that read ownership before returning, including when the body throws.
  /// Timeout, cancellation, fixed-storage exhaustion and invalid admission
  /// preserve the underlying blocking-acquisition evidence and run no body.
  /// Same-edge writer or reader grants produced by the deferred release are
  /// forwarded to the machine before the result or error escapes.
  @_semantics("tarwin.context.any")
  public borrowing func withReadLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch readLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine)
    {
    case .acquired:
      defer {
        switch unlockReadBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped reader ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withReadLockBlocking`. Masking covers exactly
  /// the primitive state-gate sections of admission, post-park resolution and
  /// deferred shared release; the scheduler park and body remain outside it.
  @_semantics("tarwin.context.any")
  public borrowing func withReadLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch readLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch unlockReadBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped reader ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` inside one blocking exclusive acquisition and release
  /// exactly that write ownership before returning, including when the body
  /// throws. Writer preference, donation and handoff publication are the
  /// primitive composition's unchanged; refusal cases run no body.
  @_semantics("tarwin.context.any")
  public borrowing func withWriteLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch writeLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine)
    {
    case .acquired:
      defer {
        switch unlockWriteBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withWriteLockBlocking`. The architecture mask
  /// belongs only to the state-gate mutation and publication sections, never
  /// to scheduler parking or the caller's payload body.
  @_semantics("tarwin.context.any")
  public borrowing func withWriteLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch writeLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch unlockWriteBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` inside one nonblocking shared try acquisition and release
  /// exactly that read ownership before returning, including when the body
  /// throws. Admission never queues or parks: writer preference, active
  /// ownership, reader-storage exhaustion and invalid input preserve the
  /// primitive's exact try evidence and run no body. Other threads can queue
  /// behind this ownership while the body runs, so the deferred release still
  /// uses the scheduler-boundary adapter and forwards every same-edge grant
  /// before the result or error escapes.
  @_semantics("tarwin.context.any")
  public borrowing func withTryReadLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryLockResult<R> {
    switch tryReadLock(
      pause: pause, thread: thread, context: context, precedence: precedence)
    {
    case .acquired:
      defer {
        switch unlockReadBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped reader try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withTryReadLockBlocking`. Admission and the
  /// deferred shared release use independent exact mask/restore intervals
  /// around their state gates; the caller body remains outside them.
  @_semantics("tarwin.context.any")
  public borrowing func withTryReadLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryLockResult<R> {
    switch tryReadLockInterrupts(
      pause: pause, thread: thread, context: context, precedence: precedence,
      mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch unlockReadBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped reader try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` inside one nonblocking exclusive try acquisition and release
  /// exactly that write ownership before returning, including when the body
  /// throws. Admission never queues or parks and consumes no waiter storage;
  /// `.contended` and `.invalid` run no body. The deferred release still uses
  /// the scheduler-boundary adapter because waiters may arrive behind the
  /// scope's ownership and the exact writer-preferred handoff or reader batch
  /// must be published before the result or error escapes.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWriteLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryLockResult<R> {
    switch tryWriteLock(
      pause: pause, thread: thread, context: context, precedence: precedence)
    {
    case .acquired:
      defer {
        switch unlockWriteBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withTryWriteLockBlocking`. Admission and the
  /// deferred exclusive release use independent exact mask/restore intervals
  /// around their state gates; the caller body remains outside them.
  @_semantics("tarwin.context.any")
  public borrowing func withTryWriteLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryLockResult<R> {
    switch tryWriteLockInterrupts(
      pause: pause, thread: thread, context: context, precedence: precedence,
      mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch unlockWriteBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` as writer inside one continuous nonblocking ownership scope
  /// that begins as a shared try acquisition and converts to exclusive
  /// ownership before the body starts. Neither edge spins, queues or parks.
  /// Shared-admission refusal is exact try evidence and leaves no ownership.
  /// Conversion contention means the intermediate read ownership was won but
  /// this thread was not the sole active reader (or a conversion was already
  /// queued); the scope releases exactly that ownership through the
  /// scheduler-forwarding adapter before `.upgradeContended` returns and runs
  /// no body. A successful conversion holds continuous ownership, so the
  /// deferred exclusive release still runs across normal or throwing return
  /// and forwards every same-edge handoff or reader grant to the machine.
  @_semantics("tarwin.context.any")
  public borrowing func withTryUpgradedWriteLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryUpgradeResult<R> {
    switch tryReadLock(
      pause: pause, thread: thread, context: context, precedence: precedence)
    {
    case .acquired:
      break
    case .contended:
      return .readContended
    case .full:
      return .readFull
    case .invalid:
      return .invalid
    }

    switch tryUpgradeRead(
      pause: pause,
      thread: thread,
      publishInheritance: { state in machine.publishRwInheritance(state) })
    {
    case .upgraded:
      defer {
        switch unlockWriteBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      releaseScopedIntermediateRead(thread: thread, pause: pause, machine: &machine)
      return .upgradeContended
    case .invalid:
      preconditionFailure("scoped try conversion contradicted proven reader ownership")
    }
  }

  /// Interrupt-safe form of `withTryUpgradedWriteLockBlocking`. Shared try
  /// admission, conversion and every release use independent exact
  /// mask/restore intervals around their primitive gates; the arbitrary body
  /// is never architecture-masked and no scheduler park exists to mask.
  @_semantics("tarwin.context.any")
  public borrowing func withTryUpgradedWriteLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryUpgradeResult<R> {
    switch tryReadLockInterrupts(
      pause: pause, thread: thread, context: context, precedence: precedence,
      mask: mask, restore: restore)
    {
    case .acquired:
      break
    case .contended:
      return .readContended
    case .full:
      return .readFull
    case .invalid:
      return .invalid
    }

    switch tryUpgradeReadInterrupts(
      pause: pause,
      thread: thread,
      publishInheritance: { state in machine.publishRwInheritance(state) },
      mask: mask, restore: restore)
    {
    case .upgraded:
      defer {
        switch unlockWriteBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer try ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      releaseScopedIntermediateReadInterrupts(
        thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
      return .upgradeContended
    case .invalid:
      preconditionFailure("scoped try conversion contradicted proven reader ownership")
    }
  }

  /// Run `body` as reader inside one continuous nonblocking ownership scope
  /// that begins as an exclusive try acquisition and atomically downgrades
  /// before the body starts. Shared or active ownership makes the initial
  /// try exact `.contended` evidence that runs no body; fixed reader storage
  /// is irrelevant to exclusive admission, so a `.full` admission answer is
  /// impossible after valid input and traps as primitive corruption. Once
  /// exclusive admission wins, downgrade cannot refuse
  /// because that ownership itself is the conversion capability. The body's
  /// deferred shared release runs across normal or throwing return and
  /// forwards every same-edge grant through the machine.
  @_semantics("tarwin.context.any")
  public borrowing func withTryDowngradedReadLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryDowngradeResult<R> {
    switch tryWriteLock(
      pause: pause, thread: thread, context: context, precedence: precedence)
    {
    case .acquired:
      break
    case .contended:
      return .contended
    case .full:
      preconditionFailure("exclusive try admission cannot exhaust shared-owner storage")
    case .invalid:
      return .invalid
    }

    switch downgradeWriteBlocking(thread: thread, pause: pause, machine: &machine) {
    case .downgraded, .downgradedWithGrants:
      break
    case .invalid:
      preconditionFailure("scoped try downgrade contradicted proven writer ownership")
    }
    defer {
      switch unlockReadBlocking(thread: thread, pause: pause, machine: &machine) {
      case .unlocked, .handedOff:
        break
      case .invalid:
        preconditionFailure("scoped reader try ownership changed inside its critical section")
      }
    }
    return .completed(try body())
  }

  /// Interrupt-safe form of `withTryDowngradedReadLockBlocking`. Exclusive
  /// try admission, conversion and the deferred shared release are three
  /// independent exact mask/restore intervals; the arbitrary body is never
  /// architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withTryDowngradedReadLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedRwTryDowngradeResult<R> {
    switch tryWriteLockInterrupts(
      pause: pause, thread: thread, context: context, precedence: precedence,
      mask: mask, restore: restore)
    {
    case .acquired:
      break
    case .contended:
      return .contended
    case .full:
      preconditionFailure("exclusive try admission cannot exhaust shared-owner storage")
    case .invalid:
      return .invalid
    }

    switch downgradeWriteBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .downgraded, .downgradedWithGrants:
      break
    case .invalid:
      preconditionFailure("scoped try downgrade contradicted proven writer ownership")
    }
    defer {
      switch unlockReadBlockingInterrupts(
        thread: thread, pause: pause, machine: &machine,
        mask: mask, restore: restore)
      {
      case .unlocked, .handedOff:
        break
      case .invalid:
        preconditionFailure("scoped reader try ownership changed inside its critical section")
      }
    }
    return .completed(try body())
  }

  /// Run `body` as writer inside one continuous ownership scope that begins
  /// as a blocking shared acquisition and converts to exclusive ownership
  /// before the body starts. Neither the admission ticket nor the conversion
  /// ticket escapes the composition. When conversion is refused — timeout,
  /// cancellation, fixed-storage exhaustion or a competing conversion — the
  /// intermediate read ownership is released through the same
  /// scheduler-forwarding unlock before the exact conversion evidence
  /// returns, and the body does not run. When conversion wins, the deferred
  /// exclusive release runs across normal or throwing return, and its wake
  /// evidence is forwarded before the result or error escapes. Release or
  /// conversion contradictions after proven ownership are primitive ownership
  /// corruption rather than body evidence and trap.
  @_semantics("tarwin.context.any")
  public borrowing func withUpgradedWriteLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedUpgradeResult<R> {
    switch readLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine)
    {
    case .acquired:
      break
    case .timeout:
      return .readTimeout
    case .cancelled:
      return .readCancelled
    case .full:
      return .readFull
    case .invalid:
      return .invalid
    }
    switch upgradeReadBlocking(
      thread: thread, pause: pause, deadline: deadline, machine: &machine)
    {
    case .acquired:
      defer {
        switch unlockWriteBlocking(thread: thread, pause: pause, machine: &machine) {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      releaseScopedIntermediateRead(thread: thread, pause: pause, machine: &machine)
      return .upgradeTimeout
    case .cancelled:
      releaseScopedIntermediateRead(thread: thread, pause: pause, machine: &machine)
      return .upgradeCancelled
    case .full:
      releaseScopedIntermediateRead(thread: thread, pause: pause, machine: &machine)
      return .upgradeFull
    case .upgradeContended:
      releaseScopedIntermediateRead(thread: thread, pause: pause, machine: &machine)
      return .upgradeContended
    case .invalid:
      preconditionFailure("scoped conversion contradicted proven reader ownership")
    }
  }

  /// Interrupt-safe form of `withUpgradedWriteLockBlocking`. The architecture
  /// mask covers exactly the primitive state-gate sections of shared
  /// admission, conversion admission, post-park resolution and every release;
  /// neither the scheduler park nor the body is interrupt-masked because
  /// sleeping-lock ownership is not an interrupt-held section.
  @_semantics("tarwin.context.any")
  public borrowing func withUpgradedWriteLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedUpgradeResult<R> {
    switch readLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .acquired:
      break
    case .timeout:
      return .readTimeout
    case .cancelled:
      return .readCancelled
    case .full:
      return .readFull
    case .invalid:
      return .invalid
    }
    switch upgradeReadBlockingInterrupts(
      thread: thread, pause: pause, deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch unlockWriteBlockingInterrupts(
          thread: thread, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .unlocked, .handedOff:
          break
        case .invalid:
          preconditionFailure("scoped writer ownership changed inside its critical section")
        }
      }
      return .completed(try body())
    case .timeout:
      releaseScopedIntermediateReadInterrupts(
        thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
      return .upgradeTimeout
    case .cancelled:
      releaseScopedIntermediateReadInterrupts(
        thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
      return .upgradeCancelled
    case .full:
      releaseScopedIntermediateReadInterrupts(
        thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
      return .upgradeFull
    case .upgradeContended:
      releaseScopedIntermediateReadInterrupts(
        thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
      return .upgradeContended
    case .invalid:
      preconditionFailure("scoped conversion contradicted proven reader ownership")
    }
  }

  /// Run `body` as reader inside one continuous ownership scope that begins
  /// as a blocking exclusive acquisition and atomically downgrades to shared
  /// ownership before the body starts. The downgrade cannot lose ownership:
  /// a successful exclusive admission is already the continuous ownership the
  /// conversion requires, and already queued readers activated by the
  /// downgrade edge join the scope's ownership rather than racing it. The
  /// deferred shared release runs across normal or throwing return, so the
  /// body's read-mostly section never owes its caller a manual conversion or
  /// release pairing. Refusal cases are the exact exclusive-admission
  /// evidence; no ownership exists and the body does not run.
  @_semantics("tarwin.context.any")
  public borrowing func withDowngradedReadLockBlocking<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch writeLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine)
    {
    case .acquired:
      break
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
    switch downgradeWriteBlocking(thread: thread, pause: pause, machine: &machine) {
    case .downgraded, .downgradedWithGrants:
      break
    case .invalid:
      preconditionFailure("scoped downgrade contradicted proven writer ownership")
    }
    defer {
      switch unlockReadBlocking(thread: thread, pause: pause, machine: &machine) {
      case .unlocked, .handedOff:
        break
      case .invalid:
        preconditionFailure("scoped reader ownership changed inside its critical section")
      }
    }
    return .completed(try body())
  }

  /// Interrupt-safe form of `withDowngradedReadLockBlocking`. Masking covers
  /// exactly the primitive state-gate sections of exclusive admission, the
  /// atomic conversion edge and the deferred shared release; the scheduler
  /// park and the body remain outside the mask.
  @_semantics("tarwin.context.any")
  public borrowing func withDowngradedReadLockBlockingInterrupts<M: RwLockBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLockResult<R> {
    switch writeLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .acquired:
      break
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
    switch downgradeWriteBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
    {
    case .downgraded, .downgradedWithGrants:
      break
    case .invalid:
      preconditionFailure("scoped downgrade contradicted proven writer ownership")
    }
    defer {
      switch unlockReadBlockingInterrupts(
        thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
      {
      case .unlocked, .handedOff:
        break
      case .invalid:
        preconditionFailure("scoped reader ownership changed inside its critical section")
      }
    }
    return .completed(try body())
  }

  /// Release the intermediate shared ownership of a refused scoped
  /// conversion. The read ownership was proven by admission and no body or
  /// caller code has run since, so a contradiction is primitive ownership
  /// corruption rather than evidence and traps.
  @_semantics("tarwin.context.any")
  private borrowing func releaseScopedIntermediateRead<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void,
    machine: inout M
  ) {
    switch unlockReadBlocking(thread: thread, pause: pause, machine: &machine) {
    case .unlocked, .handedOff:
      break
    case .invalid:
      preconditionFailure("scoped conversion refusal contradicted proven reader ownership")
    }
  }

  /// Interrupt-safe form of `releaseScopedIntermediateRead`.
  @_semantics("tarwin.context.any")
  private borrowing func releaseScopedIntermediateReadInterrupts<M: RwLockBlockingMachine>(
    thread: UInt64,
    pause: () -> Void,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) {
    switch unlockReadBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore)
    {
    case .unlocked, .handedOff:
      break
    case .invalid:
      preconditionFailure("scoped conversion refusal contradicted proven reader ownership")
    }
  }
}

/// Scheduler boundary for blocking waits on `KernelWaitQueue`.
///
/// Wake publication carries no ownership, but the same exactly-once rule
/// applies: once the queue removes the waiter for a wake, a timeout that
/// resumes first still reports `.woken` because cancellation cannot remove
/// that ticket. `parkWait` must answer `.woken` only after matching this
/// exact wait's wake evidence.
public protocol WaitQueueBlockingMachine: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd
  @_semantics("tarwin.context.any")
  mutating func wakeWait(_ wake: WaitWake)
}

extension KernelWaitQueue {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: WaitQueueBlockingMachine>(
    _ result: WaitPrepareResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingWaitEnd {
    switch result {
    case .excluded: return .excluded
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket, deadline: deadline) {
      case .woken: return .woken
      case .timeout:
        return cancel(pause: pause, ticket) ? .timeout : .woken
      case .cancelled:
        return cancel(pause: pause, ticket) ? .cancelled : .woken
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: WaitQueueBlockingMachine>(
    _ result: WaitPrepareResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWaitEnd {
    switch result {
    case .excluded: return .excluded
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket, deadline: deadline) {
      case .woken: return .woken
      case .timeout:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .timeout : .woken
      case .cancelled:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .cancelled : .woken
      }
    }
  }

  /// Queue and sleep without an exclusion predicate. The composition must
  /// serialize its condition store with `wake` itself; use
  /// `prepareUnlessBlocking` when the predicate must be sampled atomically
  /// with queue insertion.
  @_semantics("tarwin.context.any")
  public borrowing func prepareBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingWaitEnd {
    let result = prepareUnless(
      pause: pause, thread: thread, context: context, exclude: { false })
    return finishBlockingAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `prepareBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func prepareBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWaitEnd {
    let result = prepareUnlessInterrupts(
      pause: pause, thread: thread, context: context, exclude: { false },
      mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Queue and sleep unless `exclude` is already true while the queue gate is
  /// held. This preserves the exact two-sided race rule of `prepareUnless`:
  /// a producer that stores its predicate before waking cannot both pass the
  /// insertion and leave this thread asleep.
  @_semantics("tarwin.context.any")
  public borrowing func prepareUnlessBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    exclude: () -> Bool
  ) -> BlockingWaitEnd {
    let result = prepareUnless(
      pause: pause, thread: thread, context: context, exclude: exclude)
    return finishBlockingAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `prepareUnlessBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func prepareUnlessBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    exclude: () -> Bool
  ) -> BlockingWaitEnd {
    let result = prepareUnlessInterrupts(
      pause: pause, thread: thread, context: context, exclude: exclude,
      mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Complete one blocking wait without an exclusion predicate and run
  /// `body` once only when the exact wake edge won. The wait completes
  /// before the body because the wake is the work's admission evidence;
  /// timeout, cancellation, fixed-storage exhaustion and invalid admission
  /// run no body. A throwing body escapes without reinserting a synthetic
  /// waiter: the wait was already consumed exactly once, and compensation
  /// would reorder unrelated FIFO demand.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWaitResult<R> {
    switch prepareBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine)
    {
    case .woken: return .woken(try body())
    case .excluded: return .excluded
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitBlocking`. Admission and cancellation
  /// are masked primitive edges; neither the scheduler park nor the caller
  /// body is part of the architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWaitResult<R> {
    switch prepareBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .woken: return .woken(try body())
    case .excluded: return .excluded
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete one blocking wait whose exclusion predicate is sampled
  /// atomically with queue insertion, then run `body` once only when the
  /// exact wake edge won. `.excluded` means the condition was already
  /// satisfied while the queue gate was held, so no waiter, park or body
  /// exists. Every other refusal is the exact blocking evidence and also
  /// runs no body. A throwing body escapes without compensating mutation for
  /// the same exactly-once FIFO reason as `withWaitBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitUnlessBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    exclude: () -> Bool,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWaitResult<R> {
    switch prepareUnlessBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine, exclude: exclude)
    {
    case .woken: return .woken(try body())
    case .excluded: return .excluded
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitUnlessBlocking`. The predicate remains
  /// inside the primitive's masked insertion edge exactly as in the
  /// non-scoped adapter; the scheduler park and caller body are unmasked.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitUnlessBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    exclude: () -> Bool,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWaitResult<R> {
    switch prepareUnlessBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine,
      mask: mask, restore: restore, exclude: exclude)
    {
    case .woken: return .woken(try body())
    case .excluded: return .excluded
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Wake waiters and forward every exact ready edge to the scheduler.
  @_semantics("tarwin.context.any")
  public borrowing func wakeBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    count: UInt32,
    machine: inout M
  ) -> UInt32 {
    wake(pause: pause, count: count) { wake in machine.wakeWait(wake) }
  }

  /// Interrupt-safe wake publication and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func wakeBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    count: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> UInt32 {
    wakeInterrupts(
      pause: pause, count: count,
      ready: { wake in machine.wakeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Run `body` as the work whose completion wakes up to `count` waiters in
  /// FIFO order and perform that publication before returning, including
  /// when the body throws. The bare wait queue's wake edge has no admission
  /// or refusal surface: there is no key, ownership or capacity question to
  /// answer upfront, so the body always runs exactly once outside the queue
  /// gate, after which the scope performs exactly one wake publication
  /// through the blocking adapter. Normal return pairs the body value with
  /// the exact FIFO woken count; a zero count is exact evidence — either
  /// the complete empty publication of a wake that found no waiter, or the
  /// caller-selected zero count, which the primitive treats as waking
  /// nobody rather than invalid input, so the body still runs once and the
  /// empty publication is never reclassified as a refusal. `UInt32.max`
  /// remains the primitive's wake-all spelling. Every woken waiter's frozen
  /// exact-ticket wake evidence reaches the same scheduler machine inside
  /// the publication edge before the result escapes.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    count: UInt32,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWakeResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeBlocking(pause: pause, count: count, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    let woken = wakeBlocking(pause: pause, count: count, machine: &machine)
    return .woken(value, count: woken)
  }

  /// Interrupt-safe form of `withWakeBlocking`. The mask/restore pair wraps
  /// only the queue-gated FIFO drain and its bounded in-gate scheduler
  /// forwarding inside the deferred publication; the arbitrary caller body
  /// is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    count: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWakeResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeBlockingInterrupts(
          pause: pause, count: count, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    let woken = wakeBlockingInterrupts(
      pause: pause, count: count, machine: &machine,
      mask: mask, restore: restore)
    return .woken(value, count: woken)
  }
}

extension KernelCompletion {
  /// Wait for permanent completion, blocking through the scheduler when the
  /// completion is not yet published. A timeout or cancellation that loses
  /// the queue race is `.complete`, because permanent completion had already
  /// removed the ticket before cancellation could.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingCompletionEnd {
    switch wait(pause: pause, thread: thread, context: context) {
    case .alreadyComplete: return .complete
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let completionTicket):
      switch machine.parkWait(completionTicket.ticket, deadline: deadline) {
      case .woken: return .complete
      case .timeout:
        return cancel(pause: pause, completionTicket) ? .timeout : .complete
      case .cancelled:
        return cancel(pause: pause, completionTicket) ? .cancelled : .complete
      }
    }
  }

  /// Interrupt-safe completion wait admission and cancellation. The actual
  /// park remains a thread-context operation as in every blocking adapter.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingCompletionEnd {
    switch waitInterrupts(
      pause: pause, thread: thread, context: context, mask: mask, restore: restore) {
    case .alreadyComplete: return .complete
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let completionTicket):
      switch machine.parkWait(completionTicket.ticket, deadline: deadline) {
      case .woken: return .complete
      case .timeout:
        return cancelInterrupts(
          pause: pause, completionTicket, mask: mask, restore: restore) ? .timeout : .complete
      case .cancelled:
        return cancelInterrupts(
          pause: pause, completionTicket, mask: mask, restore: restore) ? .cancelled : .complete
      }
    }
  }

  /// Complete one blocking completion wait and run `body` once only when
  /// completion was already visible or its exactly-once wake race won.
  /// Timeout, cancellation, fixed-storage exhaustion and invalid admission
  /// run no body. A throwing body escapes without compensating queue
  /// mutation: the wait was already resolved exactly once, and reinserting
  /// a synthetic waiter would reorder unrelated FIFO demand.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedCompletionWaitResult<R> {
    switch waitBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine)
    {
    case .complete: return .complete(try body())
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
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedCompletionWaitResult<R> {
    switch waitBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .complete: return .complete(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete permanently and forward every ready edge to the scheduler.
  @_semantics("tarwin.context.any")
  public borrowing func completeBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M
  ) -> UInt32 {
    complete(pause: pause) { wake in machine.wakeWait(wake) }
  }

  /// Interrupt-safe permanent completion and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func completeBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> UInt32 {
    completeInterrupts(
      pause: pause,
      ready: { wake in machine.wakeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Complete permanently exactly once and forward the winning FIFO release
  /// batch to the scheduler. `.alreadyComplete` performs no queue access and
  /// forwards nothing, because the winning publication owns the complete
  /// batch of already committed waiters and every later admission completes
  /// before sleeping.
  @_semantics("tarwin.context.any")
  public borrowing func completeOnceBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M
  ) -> CompletionPublication {
    completeOnce(pause: pause) { wake in machine.wakeWait(wake) }
  }

  /// Interrupt-safe form of `completeOnceBlocking`. The permanent atomic
  /// publication precedes the mask exactly as in the primitive; the winner's
  /// queue-gate drain and its bounded in-gate wake forwarding use one exact
  /// mask/restore pair, while a losing publication performs no mask pair.
  @_semantics("tarwin.context.any")
  public borrowing func completeOnceBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> CompletionPublication {
    completeOnceInterrupts(
      pause: pause,
      ready: { wake in machine.wakeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Run `body` as the work whose termination publishes this permanent
  /// completion, including when the body throws. The body runs outside every
  /// primitive gate. On normal return its value is paired with exact
  /// exactly-once publication evidence; when this scope wins the edge, every
  /// released waiter's frozen evidence reaches the scheduler machine before
  /// the scoped result escapes.
  ///
  /// The deferred publication is an exactly-once attempt, not a blind repeat:
  /// `.alreadyComplete` means a completion had already been published and no
  /// second drain or synthetic wake batch occurred. A throwing body performs
  /// the same publication attempt before its error escapes because the scope
  /// represents termination of the operation rather than successful output.
  @_semantics("tarwin.context.any")
  public borrowing func withCompletionBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedCompletionResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = completeOnceBlocking(pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch completeOnceBlocking(pause: pause, machine: &machine) {
    case .completed(let grants):
      return .completed(value, grants: grants)
    case .alreadyComplete:
      return .alreadyComplete(value)
    }
  }

  /// Interrupt-safe form of `withCompletionBlocking`. The arbitrary caller
  /// body is never architecture-masked. The permanent atomic publication
  /// itself is one atomic edge outside the mask exactly as in the primitive;
  /// when this scope wins, the queue-gate drain and bounded wake forwarding
  /// keep the primitive's exact mask/restore pairing.
  @_semantics("tarwin.context.any")
  public borrowing func withCompletionBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedCompletionResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = completeOnceBlockingInterrupts(
          pause: pause, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch completeOnceBlockingInterrupts(
      pause: pause, machine: &machine, mask: mask, restore: restore)
    {
    case .completed(let grants):
      return .completed(value, grants: grants)
    case .alreadyComplete:
      return .alreadyComplete(value)
    }
  }
}

/// Completion of a blocking edge-queue wait. `.satisfied` carries the frozen
/// publication snapshot, whether the condition completed before insertion, by
/// an ordinary wake, or by a wake that won before a late timeout/cancellation.
public enum BlockingEdgeWaitEnd: Equatable, Sendable {
  /// The condition completed; the value is the frozen publication snapshot.
  case satisfied(UInt64)
  /// The deadline won before a wake and removed the exact ticket.
  case timeout
  /// Cancellation won before a wake and removed the exact ticket.
  case cancelled
  /// Fixed edge-wait storage had no slot, including storage retained by an
  /// unconsumed completed wake.
  case full
  /// The input was invalid or the machine violated the exact-ticket/
  /// owner-consumption contract so no honest wait result exists.
  case invalid
}

/// Result of a scoped edge-wait observation section. `.satisfied` means the
/// edge wait completed, owner-side consumption already freed its fixed slot,
/// and the body ran once with the frozen publication snapshot it returns
/// beside the body value. Every other case is the exact blocking admission
/// or machine-contract evidence and means no body ran. A throwing body
/// escapes without compensating queue mutation: exactly-once consumption
/// already transferred the snapshot to this scope, and synthetic
/// republication would duplicate it for unrelated waiters.
public enum BlockingScopedEdgeWaitResult<R: ~Copyable>: ~Copyable {
  case satisfied(R, snapshot: UInt64)
  case timeout
  case cancelled
  case full
  case invalid
}

/// Scheduler boundary for `KernelEdgeWaitQueue` blocking composition.
///
/// `parkEdgeWait` follows the same exact-ticket contract as the sleeping-lock
/// machines: `.woken` means the machine matched this ticket's wake evidence,
/// not merely that an unrelated coalesced token exists. The machine must not
/// call `consumeWake` itself. Owner-side consumption is part of the adapter's
/// return edge, because only then does the fixed slot become reusable and the
/// snapshot become the waiter's observed result.
public protocol EdgeWaitBlockingMachine: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func parkEdgeWait(_ ticket: EdgeWaitTicket, deadline: UInt64) -> BlockingParkEnd
  @_semantics("tarwin.context.any")
  mutating func wakeEdgeWait(_ wake: EdgeWake)
}

extension KernelEdgeWaitQueue {
  @_semantics("tarwin.context.any")
  private borrowing func consumeWokenBlockingEdge(
    _ ticket: EdgeWaitTicket,
    pause: () -> Void
  ) -> BlockingEdgeWaitEnd {
    switch consumeWake(pause: pause, ticket) {
    case .consumed(let snapshot): return .satisfied(snapshot)
    // These outcomes cannot occur when the machine honors the exact-ticket
    // contract and leaves owner-side consumption to this adapter. They are
    // evidence of composition misuse rather than a wait result the caller may
    // safely reinterpret.
    case .notWoken, .alreadyConsumed, .stale, .invalid: return .invalid
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func consumeWokenBlockingEdgeInterrupts(
    _ ticket: EdgeWaitTicket,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingEdgeWaitEnd {
    switch consumeWakeInterrupts(pause: pause, ticket, mask: mask, restore: restore) {
    case .consumed(let snapshot): return .satisfied(snapshot)
    case .notWoken, .alreadyConsumed, .stale, .invalid: return .invalid
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingEdgePark<M: EdgeWaitBlockingMachine>(
    _ ticket: EdgeWaitTicket,
    end: BlockingParkEnd,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingEdgeWaitEnd {
    switch end {
    case .woken:
      return consumeWokenBlockingEdge(ticket, pause: pause)
    case .timeout:
      switch finish(pause: pause, ticket, as: .timeout) {
      case .ended: return .timeout
      case .alreadyWoken:
        return consumeWokenBlockingEdge(ticket, pause: pause)
      case .stale, .invalid: return .invalid
      }
    case .cancelled:
      switch finish(pause: pause, ticket, as: .cancelled) {
      case .ended: return .cancelled
      case .alreadyWoken:
        return consumeWokenBlockingEdge(ticket, pause: pause)
      case .stale, .invalid: return .invalid
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingEdgeParkInterrupts<M: EdgeWaitBlockingMachine>(
    _ ticket: EdgeWaitTicket,
    end: BlockingParkEnd,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingEdgeWaitEnd {
    switch end {
    case .woken:
      return consumeWokenBlockingEdgeInterrupts(
        ticket, pause: pause, mask: mask, restore: restore)
    case .timeout:
      switch finishInterrupts(
        pause: pause, ticket, as: .timeout, mask: mask, restore: restore) {
      case .ended: return .timeout
      case .alreadyWoken:
        return consumeWokenBlockingEdgeInterrupts(
          ticket, pause: pause, mask: mask, restore: restore)
      case .stale, .invalid: return .invalid
      }
    case .cancelled:
      switch finishInterrupts(
        pause: pause, ticket, as: .cancelled, mask: mask, restore: restore) {
      case .ended: return .cancelled
      case .alreadyWoken:
        return consumeWokenBlockingEdgeInterrupts(
          ticket, pause: pause, mask: mask, restore: restore)
      case .stale, .invalid: return .invalid
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingEdgeAdmission<M: EdgeWaitBlockingMachine>(
    _ result: EdgeWaitPrepareResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingEdgeWaitEnd {
    switch result {
    case .satisfied(let snapshot): return .satisfied(snapshot)
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      let end = machine.parkEdgeWait(ticket, deadline: deadline)
      return finishBlockingEdgePark(ticket, end: end, machine: &machine, pause: pause)
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingEdgeAdmissionInterrupts<M: EdgeWaitBlockingMachine>(
    _ result: EdgeWaitPrepareResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingEdgeWaitEnd {
    switch result {
    case .satisfied(let snapshot): return .satisfied(snapshot)
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      let end = machine.parkEdgeWait(ticket, deadline: deadline)
      return finishBlockingEdgeParkInterrupts(
        ticket, end: end, machine: &machine, pause: pause, mask: mask, restore: restore)
    }
  }

  /// Two-phase edge admission followed by scheduler parking. A satisfying
  /// sample never parks; once queued, wake, timeout and cancellation are
  /// resolved by the queue gate and a winning wake is consumed before return.
  @_semantics("tarwin.context.any")
  public borrowing func prepareBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64 = .max,
    machine: inout M,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd {
    let result = prepare(
      pause: pause, thread: thread, context: context, selector: selector, sample: sample)
    return finishBlockingEdgeAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe edge admission/cancellation. The scheduler park remains
  /// outside the architecture-masked primitive sections.
  @_semantics("tarwin.context.any")
  public borrowing func prepareBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd {
    let result = prepareInterrupts(
      pause: pause, thread: thread, context: context, selector: selector,
      mask: mask, restore: restore, sample: sample)
    return finishBlockingEdgeAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingTimedEdgeAdmission<M: EdgeWaitBlockingMachine>(
    _ result: EdgeWaitTimedPrepareResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingEdgeWaitEnd {
    switch result {
    case .satisfied(let snapshot): return .satisfied(snapshot)
    case .timeout: return .timeout
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      let end = machine.parkEdgeWait(ticket, deadline: deadline)
      return finishBlockingEdgePark(ticket, end: end, machine: &machine, pause: pause)
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingTimedEdgeAdmissionInterrupts<M: EdgeWaitBlockingMachine>(
    _ result: EdgeWaitTimedPrepareResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingEdgeWaitEnd {
    switch result {
    case .satisfied(let snapshot): return .satisfied(snapshot)
    case .timeout: return .timeout
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      let end = machine.parkEdgeWait(ticket, deadline: deadline)
      return finishBlockingEdgeParkInterrupts(
        ticket, end: end, machine: &machine, pause: pause, mask: mask, restore: restore)
    }
  }

  /// Timed two-phase admission followed by scheduler parking. The primitive
  /// still owns the pre-commit clock edge; after commit the machine owns the
  /// timer and this adapter resolves it through `finish` exactly once.
  @_semantics("tarwin.context.any")
  public borrowing func prepareTimedBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd {
    let result = prepareTimed(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, now: now, sample: sample)
    return finishBlockingTimedEdgeAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe timed edge admission, parking and cancellation.
  @_semantics("tarwin.context.any")
  public borrowing func prepareTimedBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd {
    let result = prepareTimedInterrupts(
      pause: pause, thread: thread, context: context, selector: selector, deadline: deadline,
      mask: mask, restore: restore, now: now, sample: sample)
    return finishBlockingTimedEdgeAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Complete one two-phase edge wait and run `body` once with the frozen
  /// publication snapshot only when satisfaction is exact. Owner-side
  /// consumption is already part of the blocking adapter's return edge, so
  /// the fixed slot is reusable before the body starts. Timeout,
  /// cancellation, fixed-storage exhaustion and invalid input or machine
  /// evidence run no body. A throwing body escapes without synthetic
  /// republication: consumption transferred the snapshot exactly once to
  /// this scope, and republishing it would duplicate the edge for unrelated
  /// waiters.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64 = .max,
    machine: inout M,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedEdgeWaitResult<R> {
    switch prepareBlocking(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &machine, sample: sample)
    {
    case .satisfied(let snapshot):
      return .satisfied(try body(snapshot), snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitBlocking`. Admission, owner-side wake
  /// consumption and cancellation resolution are masked primitive edges;
  /// neither the scheduler park nor the caller body is architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedEdgeWaitResult<R> {
    switch prepareBlockingInterrupts(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &machine,
      mask: mask, restore: restore, sample: sample)
    {
    case .satisfied(let snapshot):
      return .satisfied(try body(snapshot), snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete one timed two-phase edge wait and run `body` once with its
  /// frozen snapshot only when satisfaction is exact. The primitive retains
  /// the pre-commit clock edge and the machine retains the post-commit
  /// monotonic deadline exactly as in `prepareTimedBlocking`; every refusal
  /// runs no body, while a throwing satisfied body performs no compensating
  /// republication of its exactly-once consumed edge.
  @_semantics("tarwin.context.any")
  public borrowing func withTimedWaitBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedEdgeWaitResult<R> {
    switch prepareTimedBlocking(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &machine, now: now, sample: sample)
    {
    case .satisfied(let snapshot):
      return .satisfied(try body(snapshot), snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTimedWaitBlocking`. Timed admission,
  /// owner-side wake consumption and cancellation resolution remain inside
  /// the primitive's masked edges; the post-commit scheduler park and the
  /// caller body remain outside the architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func withTimedWaitBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    selector: UInt64 = 0,
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedEdgeWaitResult<R> {
    switch prepareTimedBlockingInterrupts(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &machine,
      mask: mask, restore: restore, now: now, sample: sample)
    {
    case .satisfied(let snapshot):
      return .satisfied(try body(snapshot), snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Publish a FIFO wake and forward every exact ready edge to the scheduler.
  @_semantics("tarwin.context.any")
  public borrowing func wakeBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    count: UInt32,
    snapshot: UInt64 = 0,
    machine: inout M
  ) -> UInt32 {
    wake(pause: pause, count: count, snapshot: snapshot) { wake in
      machine.wakeEdgeWait(wake)
    }
  }

  /// Interrupt-safe FIFO wake publication and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func wakeBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    count: UInt32,
    snapshot: UInt64 = 0,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> UInt32 {
    wakeInterrupts(
      pause: pause, count: count, snapshot: snapshot, mask: mask, restore: restore,
      ready: { wake in machine.wakeEdgeWait(wake) })
  }

  /// Publish selector-matched wake bits and forward every exact ready edge.
  @_semantics("tarwin.context.any")
  public borrowing func wakeMatchingBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    count: UInt32,
    bits: UInt64,
    snapshot: UInt64,
    machine: inout M
  ) -> UInt32 {
    wakeMatching(pause: pause, count: count, bits: bits, snapshot: snapshot) { wake in
      machine.wakeEdgeWait(wake)
    }
  }

  /// Interrupt-safe selector-matched wake publication and forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func wakeMatchingBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    count: UInt32,
    bits: UInt64,
    snapshot: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> UInt32 {
    wakeMatchingInterrupts(
      pause: pause, count: count, bits: bits, snapshot: snapshot,
      mask: mask, restore: restore,
      ready: { wake in machine.wakeEdgeWait(wake) })
  }

  /// Run `body` as the work whose completion publishes one FIFO edge wake
  /// carrying the exact caller-selected frozen snapshot, and perform that
  /// publication before returning, including when the body throws. The edge
  /// wake edge has no admission or refusal surface: there is no key,
  /// ownership or capacity question to answer upfront, so the body always
  /// runs exactly once outside the queue gate, after which the scope
  /// performs exactly one wake publication through the blocking adapter.
  /// Normal return pairs the body value with the exact FIFO woken count; a
  /// zero count is exact evidence — the complete empty publication of a
  /// wake that found no waiter, or the primitive's valid wake-nobody
  /// spelling for a caller-selected zero count — never a refusal. Every
  /// woken waiter's frozen exact-ticket evidence, including the snapshot
  /// installed in the same gate edge as its release, reaches the same
  /// scheduler machine inside the publication edge before the result
  /// escapes.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    count: UInt32,
    snapshot: UInt64 = 0,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedEdgeWakeResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeBlocking(pause: pause, count: count, snapshot: snapshot, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    let woken = wakeBlocking(pause: pause, count: count, snapshot: snapshot, machine: &machine)
    return .woken(value, count: woken)
  }

  /// Interrupt-safe form of `withWakeBlocking`. The mask/restore pair wraps
  /// only the queue-gated FIFO drain and its bounded in-gate scheduler
  /// forwarding inside the deferred publication; the arbitrary caller body
  /// is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    count: UInt32,
    snapshot: UInt64 = 0,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedEdgeWakeResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeBlockingInterrupts(
          pause: pause, count: count, snapshot: snapshot,
          machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    let woken = wakeBlockingInterrupts(
      pause: pause, count: count, snapshot: snapshot,
      machine: &machine, mask: mask, restore: restore)
    return .woken(value, count: woken)
  }

  /// Run `body` as the work whose completion publishes one selector-matched
  /// edge wake and perform that publication before returning, including when
  /// the body throws. Admission, empty-publication evidence and interrupt
  /// masking are exactly those of `withWakeBlocking`; the publication edge is
  /// the primitive selector-matched wake, so the exact count of woken
  /// waiters is the count of level-matched waiters whose frozen publication
  /// snapshots were installed in the same gate edge as their release, and
  /// unrelated selector bits yielding zero are exact evidence rather than
  /// lost publication.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeMatchingBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    count: UInt32,
    bits: UInt64,
    snapshot: UInt64,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedEdgeWakeResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeMatchingBlocking(
          pause: pause, count: count, bits: bits, snapshot: snapshot, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    let woken = wakeMatchingBlocking(
      pause: pause, count: count, bits: bits, snapshot: snapshot, machine: &machine)
    return .woken(value, count: woken)
  }

  /// Interrupt-safe form of `withWakeMatchingBlocking`. The mask/restore
  /// pair wraps only the queue-gated matched drain and its bounded in-gate
  /// scheduler forwarding inside the deferred publication; the arbitrary
  /// caller body is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeMatchingBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    count: UInt32,
    bits: UInt64,
    snapshot: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedEdgeWakeResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeMatchingBlockingInterrupts(
          pause: pause, count: count, bits: bits, snapshot: snapshot,
          machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    let woken = wakeMatchingBlockingInterrupts(
      pause: pause, count: count, bits: bits, snapshot: snapshot,
      machine: &machine, mask: mask, restore: restore)
    return .woken(value, count: woken)
  }
}

extension KernelSemaphore {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: WaitQueueBlockingMachine>(
    _ result: SemaphoreWaitResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingAcquireEnd {
    switch result {
    case .acquired: return .acquired
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        // A correctly matched semaphore wake means the permit transfer had
        // already removed this ticket before the scheduler made it runnable.
        return .acquired
      case .timeout:
        return cancel(pause: pause, ticket) ? .timeout : .acquired
      case .cancelled:
        return cancel(pause: pause, ticket) ? .cancelled : .acquired
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: WaitQueueBlockingMachine>(
    _ result: SemaphoreWaitResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd {
    switch result {
    case .acquired: return .acquired
    case .full: return .full
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        return .acquired
      case .timeout:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .timeout : .acquired
      case .cancelled:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .cancelled : .acquired
      }
    }
  }

  /// Sleep until one semaphore permit is acquired, fixed waiter storage is
  /// full, the monotonic deadline fires or the scheduler cancels the wait.
  /// As with sleeping-lock ownership, a direct permit grant that precedes a
  /// timeout resume is reported as `.acquired`; cancellation cannot revoke a
  /// permit after its FIFO transfer edge.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlocking<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingAcquireEnd {
    let result = wait(pause: pause, thread: thread, context: context)
    return finishBlockingAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `waitBlocking`. Admission and cancellation are
  /// masked primitive edges; the scheduler park itself remains unmasked.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingInterrupts<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd {
    let result = waitInterrupts(
      pause: pause, thread: thread, context: context, mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Publish permits and forward exact FIFO transfer evidence to the
  /// scheduler. The primitive validates the complete batch before mutation,
  /// so `.atMaximum` reaches no machine callback and grants no partial waiter.
  @_semantics("tarwin.context.any")
  public borrowing func signalBlocking<M: WaitQueueBlockingMachine>(
    count: UInt32 = 1,
    pause: () -> Void = {},
    machine: inout M
  ) -> SemaphoreSignalResult {
    signal(pause: pause, count: count) { wake in machine.wakeWait(wake) }
  }

  /// Interrupt-safe permit publication and scheduler forwarding. Callback
  /// work remains bounded fixed publication inside the masked primitive edge,
  /// exactly as `KernelWaitQueue.wakeBlockingInterrupts` specifies.
  @_semantics("tarwin.context.any")
  public borrowing func signalBlockingInterrupts<M: WaitQueueBlockingMachine>(
    count: UInt32 = 1,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> SemaphoreSignalResult {
    signalInterrupts(
      pause: pause,
      count: count,
      wake: { wake in machine.wakeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Run `body` holding exactly one acquired permit and publish that permit
  /// back before returning, including when the body throws. The admission
  /// ticket, if one exists, never escapes the primitive's blocking
  /// composition; `.timeout`, `.cancelled`, `.full` and `.invalid` preserve
  /// the non-scoped acquisition evidence and run no body.
  ///
  /// Grant or free-permit evidence published by the deferred release is
  /// forwarded to the same machine before the result or error escapes.
  /// `.atMaximum` of that release after a proven acquisition is counting
  /// corruption rather than body evidence — the held permit itself proves
  /// one unit of invariant capacity — and traps.
  @_semantics("tarwin.context.any")
  public borrowing func withPermitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPermitResult<R> {
    switch waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine)
    {
    case .acquired:
      defer {
        switch signalBlocking(count: 1, pause: pause, machine: &machine) {
        case .signaled:
          break
        case .atMaximum, .invalid:
          preconditionFailure("scoped semaphore permit publication contradicted proven acquisition")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withPermitBlocking`. The mask/restore pair
  /// wraps only the count-gate sections in admission, timeout or
  /// cancellation resolution and the deferred publication, exactly as in
  /// the underlying interrupt forms. Neither scheduler parking nor the
  /// caller body is part of that architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withPermitBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPermitResult<R> {
    switch waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .acquired:
      defer {
        switch signalBlockingInterrupts(
          count: 1, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .signaled:
          break
        case .atMaximum, .invalid:
          preconditionFailure("scoped semaphore permit publication contradicted proven acquisition")
        }
      }
      return .completed(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` holding one immediately available permit and publish that
  /// permit back before returning, including when the body throws. The try
  /// edge never queues or parks and carries no thread identity; `.unavailable`
  /// is exact empty-count evidence that runs no body. A successful scope can
  /// still publish a direct FIFO grant at its deferred release because other
  /// threads may queue behind the held permit while the body runs, so release
  /// uses the scheduler-boundary adapter rather than a raw count mutation.
  /// `.atMaximum` or `.invalid` of that release after proven acquisition is
  /// counting corruption rather than body evidence and traps.
  @_semantics("tarwin.context.any")
  public borrowing func withTryPermitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedSemaphoreTryPermitResult<R> {
    guard tryWait(pause: pause) else { return .unavailable }
    defer {
      switch signalBlocking(count: 1, pause: pause, machine: &machine) {
      case .signaled:
        break
      case .atMaximum, .invalid:
        preconditionFailure("scoped semaphore try permit publication contradicted proven acquisition")
      }
    }
    return .completed(try body())
  }

  /// Interrupt-safe form of `withTryPermitBlocking`. The try count gate and
  /// deferred publication gate are independent exact mask/restore intervals;
  /// the arbitrary body is never architecture-masked and no scheduler park
  /// exists to mask.
  @_semantics("tarwin.context.any")
  public borrowing func withTryPermitBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedSemaphoreTryPermitResult<R> {
    guard tryWaitInterrupts(pause: pause, mask: mask, restore: restore) else {
      return .unavailable
    }
    defer {
      switch signalBlockingInterrupts(
        count: 1, pause: pause, machine: &machine,
        mask: mask, restore: restore)
      {
      case .signaled:
        break
      case .atMaximum, .invalid:
        preconditionFailure("scoped semaphore try permit publication contradicted proven acquisition")
      }
    }
    return .completed(try body())
  }

  /// Complete one blocking permit wait and run `body` once only when exact
  /// acquisition wins, without publishing that unit back. This is the
  /// consumption form of a counting semaphore: producer-published units are
  /// work or supply evidence rather than temporary exclusion capacity.
  /// Timeout, cancellation, fixed-storage exhaustion and invalid admission
  /// run no body. A throwing body escapes without compensation publication
  /// because the permit transfer already won exactly once and manufacturing
  /// a replacement unit would inflate the producer's count.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedSemaphoreWaitResult<R> {
    switch waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine)
    {
    case .acquired:
      return .acquired(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitBlocking`. Admission and cancellation
  /// retain the primitive's masked count-gate edges; the scheduler park and
  /// arbitrary consumption body are never architecture-masked.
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
  ) rethrows -> BlockingScopedSemaphoreWaitResult<R> {
    switch waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .acquired:
      return .acquired(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .full:
      return .full
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` as the work whose completion publishes `count` permits and
  /// perform that complete-batch publication before returning, including
  /// when the body throws. A zero count is invalid input known before the
  /// body starts, so it is refused upfront and runs no body. Otherwise the
  /// body runs outside the semaphore state gate, after which the scope
  /// validates and publishes the exact batch through the blocking adapter.
  /// Normal return pairs the body value with exact publication evidence;
  /// every direct FIFO grant's frozen wake evidence reaches the same
  /// scheduler machine inside the publication edge before the result
  /// escapes. `.atMaximum` carries the body result because the work happened
  /// even though the capacity-validated batch was refused without mutation;
  /// the scope adds no sleeping retry that could reorder independent signals.
  @_semantics("tarwin.context.any")
  public borrowing func withSignalBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedSemaphoreSignalResult<R> {
    guard count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = signalBlocking(count: count, pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch signalBlocking(count: count, pause: pause, machine: &machine) {
    case .signaled(let grants, let freePermits):
      return .signaled(value, grants: grants, freePermits: freePermits)
    case .atMaximum:
      return .atMaximum(value)
    case .invalid:
      // The upfront nonzero proof is exact: signal invalidity is precisely
      // the zero-count condition, which immutable entry input cannot acquire.
      preconditionFailure("scoped semaphore signal contradicted proven batch validity")
    }
  }

  /// Interrupt-safe form of `withSignalBlocking`. The mask/restore pair
  /// wraps only the semaphore state-gate publication edge, including direct
  /// FIFO transfer and the bounded in-gate wake forwarding. The arbitrary
  /// caller body is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withSignalBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedSemaphoreSignalResult<R> {
    guard count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = signalBlockingInterrupts(
          count: count, pause: pause, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch signalBlockingInterrupts(
      count: count, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .signaled(let grants, let freePermits):
      return .signaled(value, grants: grants, freePermits: freePermits)
    case .atMaximum:
      return .atMaximum(value)
    case .invalid:
      preconditionFailure("scoped semaphore signal contradicted proven batch validity")
    }
  }
}

extension KernelBarrier {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: WaitQueueBlockingMachine>(
    _ result: BarrierArriveResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingBarrierEnd {
    switch result {
    case .completed:
      return .released
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        // A correctly matched barrier wake means generation completion had
        // already removed this exact ticket before the scheduler resumed it.
        return .released
      case .timeout:
        return cancel(pause: pause, ticket) ? .timeout : .released
      case .cancelled:
        return cancel(pause: pause, ticket) ? .cancelled : .released
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: WaitQueueBlockingMachine>(
    _ result: BarrierArriveResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingBarrierEnd {
    switch result {
    case .completed:
      return .released
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        return .released
      case .timeout:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .timeout : .released
      case .cancelled:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .cancelled : .released
      }
    }
  }

  /// Arrive at the barrier and sleep until the generation completes, fixed
  /// waiter storage is full, the monotonic deadline fires or the scheduler
  /// cancels the wait. The final arrival never parks. When a timeout or
  /// cancellation wins, the primitive retracts the arrival so the generation
  /// does not count a participant that is no longer waiting; when completion
  /// wins first, the result is `.released` even if the scheduler edge that
  /// resumed the caller was its timeout.
  @_semantics("tarwin.context.any")
  public borrowing func arriveBlocking<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingBarrierEnd {
    let result = arrive(
      pause: pause, thread: thread, context: context,
      release: { wake in machine.wakeWait(wake) })
    return finishBlockingAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `arriveBlocking`. Admission, generation
  /// completion and cancellation are masked primitive edges; the scheduler
  /// park itself remains unmasked thread-context work.
  @_semantics("tarwin.context.any")
  public borrowing func arriveBlockingInterrupts<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingBarrierEnd {
    let result = arriveInterrupts(
      pause: pause, thread: thread, context: context,
      mask: mask, restore: restore,
      release: { wake in machine.wakeWait(wake) })
    return finishBlockingAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Run `body` as the work represented by one barrier party and arrive
  /// through the ordinary blocking adapter before returning, including when
  /// the body throws. A zero thread identifier is invalid input and is
  /// refused before the body runs because it can never constitute a party.
  /// Otherwise the body runs outside every primitive gate, after which the
  /// scope arrives, parks as needed and resolves timeout or cancellation
  /// exactly as `arriveBlocking` does.
  ///
  /// Normal return pairs the body value with the exact arrival evidence.
  /// Timeout or cancellation therefore still carries that value: the work
  /// happened, but its arrival was retracted and does not count toward the
  /// generation. On throwing return the same arrival and resolution happen
  /// before the error escapes, so participant failure cannot silently leave
  /// the other parties waiting for an arrival the composition had already
  /// represented as complete.
  @_semantics("tarwin.context.any")
  public borrowing func withArrivalBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedBarrierArrivalResult<R> {
    guard thread != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = arriveBlocking(
          thread: thread, context: context, pause: pause,
          deadline: deadline, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch arriveBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine)
    {
    case .released:
      return .released(value)
    case .timeout:
      return .timeout(value)
    case .cancelled:
      return .cancelled(value)
    case .full:
      return .full(value)
    case .invalid:
      preconditionFailure("scoped barrier arrival validity changed after admission")
    }
  }

  /// Interrupt-safe form of `withArrivalBlocking`. Primitive admission,
  /// generation completion and timeout/cancellation retraction use the exact
  /// mask/restore pairs of the underlying interrupt forms. The caller body
  /// and the host scheduler park are never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withArrivalBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedBarrierArrivalResult<R> {
    guard thread != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = arriveBlockingInterrupts(
          thread: thread, context: context, pause: pause,
          deadline: deadline, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch arriveBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .released:
      return .released(value)
    case .timeout:
      return .timeout(value)
    case .cancelled:
      return .cancelled(value)
    case .full:
      return .full(value)
    case .invalid:
      preconditionFailure("scoped barrier arrival validity changed after admission")
    }
  }
}

extension KernelLatch {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: WaitQueueBlockingMachine>(
    _ result: LatchWaitResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingLatchEnd {
    switch result {
    case .open:
      return .open
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        // A correctly matched latch wake means the permanent open edge had
        // already removed this exact ticket before the scheduler resumed it.
        return .open
      case .timeout:
        return cancel(pause: pause, ticket) ? .timeout : .open
      case .cancelled:
        return cancel(pause: pause, ticket) ? .cancelled : .open
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: WaitQueueBlockingMachine>(
    _ result: LatchWaitResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingLatchEnd {
    switch result {
    case .open:
      return .open
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        return .open
      case .timeout:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .timeout : .open
      case .cancelled:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .cancelled : .open
      }
    }
  }

  /// Wait for the latch and sleep until it opens, fixed waiter storage is
  /// full, the monotonic deadline fires or the scheduler cancels the wait.
  /// Timeout or cancellation retracts only this wait; it never changes the
  /// producer-owned countdown. When the open edge wins first, the result is
  /// `.open` even if the scheduler edge that resumed the caller was timeout.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlocking<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingLatchEnd {
    let result = wait(pause: pause, thread: thread, context: context)
    return finishBlockingAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `waitBlocking`. Admission and cancellation are
  /// masked primitive edges; the scheduler park itself remains unmasked
  /// thread-context work.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingInterrupts<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingLatchEnd {
    let result = waitInterrupts(
      pause: pause, thread: thread, context: context,
      mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Complete one blocking latch wait and run `body` once only when the
  /// latch was already open or its permanent open edge won. Timeout,
  /// cancellation, fixed-storage exhaustion and invalid admission run no
  /// body. A throwing body escapes without restoring count-down events or
  /// reinserting a synthetic waiter: producers own the fan-in count, the
  /// wait was already resolved exactly once, and compensation would reorder
  /// unrelated FIFO demand.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLatchWaitResult<R> {
    switch waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine)
    {
    case .open: return .open(try body())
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
  ) rethrows -> BlockingScopedLatchWaitResult<R> {
    switch waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .open: return .open(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Consume one count-down event and forward every exact waiter release to
  /// the scheduler when this event opens the latch.
  @_semantics("tarwin.context.any")
  public borrowing func countDownBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M
  ) -> LatchCountDownResult {
    return countDown(pause: pause) { wake in machine.wakeWait(wake) }
  }

  /// Interrupt-safe count-down publication and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func countDownBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> LatchCountDownResult {
    return countDownInterrupts(
      pause: pause, mask: mask, restore: restore,
      release: { wake in machine.wakeWait(wake) })
  }

  /// Consume a serialized count-down batch and forward every exact waiter
  /// release to the scheduler when the batch's consumed prefix opens the
  /// latch. Events after the open edge remain unneeded exactly as they do in
  /// the primitive's nonblocking batch form.
  @_semantics("tarwin.context.any")
  public borrowing func countDownBatchBlocking<M: WaitQueueBlockingMachine>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M
  ) -> LatchCountDownBatchResult {
    return countDownBatch(pause: pause, count: count) { wake in
      machine.wakeWait(wake)
    }
  }

  /// Interrupt-safe batch count-down publication and scheduler forwarding.
  /// One architecture mask covers prefix consumption, permanent opening and
  /// the complete FIFO release batch.
  @_semantics("tarwin.context.any")
  public borrowing func countDownBatchBlockingInterrupts<M: WaitQueueBlockingMachine>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> LatchCountDownBatchResult {
    return countDownBatchInterrupts(
      pause: pause, count: count, mask: mask, restore: restore,
      release: { wake in machine.wakeWait(wake) })
  }

  /// Run `body` as the work represented by one already-counted latch event
  /// and consume exactly one count-down before returning, including when the
  /// body throws. The body runs outside every primitive gate. On normal
  /// return its value is paired with the exact evidence of the deferred
  /// publication; on throwing return the publication is still performed
  /// before the same error escapes, so producer failure cannot strand the
  /// fan-in count merely because no caller remembered a manual `defer`.
  ///
  /// This does not reserve one anonymous event before the body: countdown
  /// events have no per-producer capability. `.alreadyOpen` is therefore exact
  /// publication evidence rather than a contradiction, and compositions that
  /// need exclusive unit admission must use a primitive that has one.
  @_semantics("tarwin.context.any")
  public borrowing func withCountDownBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLatchCountDownResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = countDownBlocking(pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch countDownBlocking(pause: pause, machine: &machine) {
    case .counted(let remaining):
      return .counted(value, remaining: remaining)
    case .opened(let releases):
      return .opened(value, releases: releases)
    case .alreadyOpen:
      return .alreadyOpen(value)
    }
  }

  /// Interrupt-safe form of `withCountDownBlocking`. The mask/restore pair
  /// wraps only the latch state-gate publication edge, exactly as in the
  /// underlying count-down form. The caller body is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withCountDownBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLatchCountDownResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = countDownBlockingInterrupts(
          pause: pause, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch countDownBlockingInterrupts(
      pause: pause, machine: &machine, mask: mask, restore: restore)
    {
    case .counted(let remaining):
      return .counted(value, remaining: remaining)
    case .opened(let releases):
      return .opened(value, releases: releases)
    case .alreadyOpen:
      return .alreadyOpen(value)
    }
  }

  /// Run `body` as one fixed batch of countdown work and consume that exact
  /// serialized event batch before returning, including when the body throws.
  /// A zero count is invalid producer input and is refused before the body
  /// runs. Otherwise normal return pairs the body value with exact prefix
  /// evidence: consumption stops at the permanent open edge, events beyond it
  /// are unneeded, and every waiter release is forwarded to the same machine
  /// before the result escapes.
  ///
  /// The throwing path publishes the same complete batch in its defer edge.
  /// As with the single-event form this is completion assistance over
  /// anonymous latch events, not admission or ownership of those events.
  @_semantics("tarwin.context.any")
  public borrowing func withCountDownBatchBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLatchCountDownBatchResult<R> {
    guard count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = countDownBatchBlocking(count: count, pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch countDownBatchBlocking(count: count, pause: pause, machine: &machine) {
    case .counted(let consumed, let remaining):
      return .counted(value, consumed: consumed, remaining: remaining)
    case .opened(let consumed, let releases):
      return .opened(value, consumed: consumed, releases: releases)
    case .alreadyOpen:
      return .alreadyOpen(value)
    case .invalid:
      preconditionFailure("scoped latch batch validity changed after admission")
    }
  }

  /// Interrupt-safe form of `withCountDownBatchBlocking`. One mask/restore
  /// pair covers the complete prefix-consumption/open/release publication
  /// edge. Neither the arbitrary body nor any waiter scheduling transition
  /// outside the primitive's bounded publication callback is masked.
  @_semantics("tarwin.context.any")
  public borrowing func withCountDownBatchBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    count: UInt32,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedLatchCountDownBatchResult<R> {
    guard count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = countDownBatchBlockingInterrupts(
          count: count, pause: pause, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch countDownBatchBlockingInterrupts(
      count: count, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .counted(let consumed, let remaining):
      return .counted(value, consumed: consumed, remaining: remaining)
    case .opened(let consumed, let releases):
      return .opened(value, consumed: consumed, releases: releases)
    case .alreadyOpen:
      return .alreadyOpen(value)
    case .invalid:
      preconditionFailure("scoped latch batch validity changed after admission")
    }
  }
}

extension KernelEvent {
  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmission<M: WaitQueueBlockingMachine>(
    _ result: EventWaitResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void
  ) -> BlockingEventEnd {
    switch result {
    case .signaled:
      return .signaled
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        // A correctly matched event wake means signal transfer had already
        // removed this exact ticket before the scheduler resumed it.
        return .signaled
      case .timeout:
        return cancel(pause: pause, ticket) ? .timeout : .signaled
      case .cancelled:
        return cancel(pause: pause, ticket) ? .cancelled : .signaled
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishBlockingAdmissionInterrupts<M: WaitQueueBlockingMachine>(
    _ result: EventWaitResult,
    deadline: UInt64,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingEventEnd {
    switch result {
    case .signaled:
      return .signaled
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        return .signaled
      case .timeout:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .timeout : .signaled
      case .cancelled:
        return cancelInterrupts(
          pause: pause, ticket, mask: mask, restore: restore) ? .cancelled : .signaled
      }
    }
  }

  /// Wait for the event and sleep until a signal transfer wins, fixed waiter
  /// storage is full, the monotonic deadline fires or the scheduler cancels
  /// the wait. Timeout or cancellation retracts only this wait. When signal
  /// transfer wins first, the result is `.signaled` even if the scheduler
  /// edge that resumed the caller was timeout.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlocking<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingEventEnd {
    let result = wait(pause: pause, thread: thread, context: context)
    return finishBlockingAdmission(
      result, deadline: deadline, machine: &machine, pause: pause)
  }

  /// Interrupt-safe form of `waitBlocking`. Admission and cancellation are
  /// masked primitive edges; the scheduler park itself remains unmasked
  /// thread-context work.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingInterrupts<M: WaitQueueBlockingMachine>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingEventEnd {
    let result = waitInterrupts(
      pause: pause, thread: thread, context: context,
      mask: mask, restore: restore)
    return finishBlockingAdmissionInterrupts(
      result, deadline: deadline, machine: &machine, pause: pause,
      mask: mask, restore: restore)
  }

  /// Complete one blocking event wait and run `body` once only when a
  /// signal was already visible or its exact transfer edge won. Timeout,
  /// cancellation, fixed-storage exhaustion and invalid admission run no
  /// body. A throwing body escapes without republishing or reinserting
  /// anything: an auto-reset signal was already consumed or transferred
  /// exactly once, a manual signal was already observed, and compensation
  /// would reorder unrelated FIFO demand or manufacture a second token.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedEventWaitResult<R> {
    switch waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine)
    {
    case .signaled: return .signaled(try body())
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
  ) rethrows -> BlockingScopedEventWaitResult<R> {
    switch waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .signaled: return .signaled(try body())
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Publish one signal and forward every exact waiter release to the
  /// scheduler. Republishing an already latched signal reaches no machine
  /// callback and manufactures no additional token.
  @_semantics("tarwin.context.any")
  public borrowing func setBlocking<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M
  ) -> EventSetResult {
    set(pause: pause) { wake in machine.wakeWait(wake) }
  }

  /// Interrupt-safe signal publication and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func setBlockingInterrupts<M: WaitQueueBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> EventSetResult {
    setInterrupts(
      pause: pause,
      wake: { wake in machine.wakeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Run `body` as the work whose completion publishes one event signal and
  /// perform that publication before returning, including when the body
  /// throws. The body runs outside every primitive gate. On normal return
  /// its value is paired with the exact evidence of the deferred signal;
  /// every released waiter's frozen evidence reaches the same scheduler
  /// machine before the result escapes.
  ///
  /// This does not reserve a signal before the body: event publication is an
  /// anonymous completion edge. `.alreadySignaled` is therefore exact
  /// evidence rather than corruption, and on an auto-reset event it does not
  /// manufacture an additional token.
  @_semantics("tarwin.context.any")
  public borrowing func withSignalBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedEventSignalResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = setBlocking(pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch setBlocking(pause: pause, machine: &machine) {
    case .set(let grants, let latched):
      return .set(value, grants: grants, latched: latched)
    case .alreadySignaled:
      return .alreadySignaled(value)
    }
  }

  /// Interrupt-safe form of `withSignalBlocking`. The mask/restore pair
  /// wraps only the event state-gate publication edge, including direct
  /// transfer or latch publication and the bounded in-gate wake forwarding.
  /// The arbitrary caller body is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withSignalBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedEventSignalResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = setBlockingInterrupts(
          pause: pause, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch setBlockingInterrupts(
      pause: pause, machine: &machine, mask: mask, restore: restore)
    {
    case .set(let grants, let latched):
      return .set(value, grants: grants, latched: latched)
    case .alreadySignaled:
      return .alreadySignaled(value)
    }
  }
}
