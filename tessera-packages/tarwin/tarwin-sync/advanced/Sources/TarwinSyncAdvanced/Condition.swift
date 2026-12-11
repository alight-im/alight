import TarwinSync

/// Admission evidence for the first half of a condition-variable wait.
/// `.queued` means the waiter was inserted while the caller still owned the
/// associated mutex; the caller must release that mutex before it parks.
public enum ConditionPrepareResult: Equatable, Sendable {
  case queued(WaitTicket)
  case full
  case invalid
}

/// How one condition wait was resolved before mutex reacquisition.
/// `.alreadySatisfied` is used only by the predicate-looping form when the
/// condition was already true with the mutex held.
public enum ConditionWaitOutcome: Equatable, Sendable {
  case alreadySatisfied
  case signalled
  case timeout
  case cancelled
}

/// Completion of the full condition-variable wait edge.
///
/// `.complete` always means the caller owns the associated mutex again.
/// `.reacquireFailed` is deliberately explicit: the wait itself has been
/// resolved exactly once, but the mutex reacquisition did not produce
/// ownership. The carried acquisition result is never `.acquired`; if the
/// acquisition race was won, the adapter returns `.complete` instead.
/// `.full` and `.invalid` happen before the mutex is released, so ownership
/// and condition state are unchanged by the wait attempt.
public enum ConditionWaitEnd: Equatable, Sendable {
  case complete(ConditionWaitOutcome)
  case reacquireFailed(ConditionWaitOutcome, BlockingAcquireEnd)
  case full
  case invalid
}

/// Result of a mutex-validated signal or broadcast. The count is the number
/// of waiters whose exact wake evidence was published in FIFO order.
public enum ConditionSignalResult: Equatable, Sendable {
  case woken(UInt32)
  case invalid
}

/// Scheduler boundary for a blocking condition variable. It is the union of
/// the mutex and wait-queue machine contracts rather than a third scheduler
/// primitive: mutex ownership handoff, wait readiness, parking and priority
/// inheritance retain the exact positions and exactly-once rules documented
/// by `MutexBlockingMachine` and `WaitQueueBlockingMachine`.
public protocol ConditionBlockingMachine: MutexBlockingMachine, WaitQueueBlockingMachine {}

/// Condition-variable composition over `KernelWaitQueue` and a caller-owned
/// `KernelMutex` (Tarwin §15.1's blocking-until-a-condition primitive).
///
/// The crucial edge is queue-before-release. While the caller owns the
/// mutex, a producer using the same mutex cannot publish the condition and
/// signal past it. `prepareForWait` validates that ownership and inserts the
/// waiter first; only then does the blocking adapter release the mutex and
/// park. A signal issued under the mutex therefore either happens before the
/// predicate sample that caused the wait or is guaranteed to see the queued
/// waiter. The primitive does not run user predicate code inside any gate:
/// predicates execute only in thread context while the caller owns the
/// mutex, before queue insertion or after reacquisition.
///
/// Waiter storage is entirely the fixed storage of the underlying wait
/// queue. The condition itself adds no allocation and no additional waiter
/// nodes. Wake and cancellation remain exactly-once operations of
/// `KernelWaitQueue`; mutex reacquisition remains the FIFO, donation and
/// handoff protocol of `KernelMutex`. The queue gate's architecture relaxation
/// hint is deliberately independent of the mutex reacquisition hint: both are
/// bounded non-sleeping machine hints, but one shapes contention on condition
/// queue mutation while the other shapes adaptive ownership admission. Neither
/// is condition waiting and neither can alter FIFO order. A condition can be
/// used with a different mutex only when the composition proves there is no overlapping
/// wait, because the primitive deliberately does not pay for a global
/// mutex-association table.
public struct KernelCondition: ~Copyable {
  private let queue: KernelWaitQueue

  /// Adopt the fixed-storage wait queue used by this condition. The queue
  /// must be empty and must not be used independently afterwards.
  @_semantics("tarwin.context.any")
  public init(queue: consuming KernelWaitQueue) {
    self.queue = consume queue
  }

  // The owner word is one atomic read and therefore needs no mask even in
  // the interrupt forms; unlike the inherited-context pair it is not a
  // multiword gate-protected snapshot.
  @_semantics("tarwin.context.any")
  private borrowing func validWaiter(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64
  ) -> Bool {
    thread != 0 && thread <= UInt64(UInt32.max) && context != 0
      && mutex.currentOwner() == thread
  }

  /// Insert a waiter while the caller still owns `mutex`. This is the first
  /// half of the condition wait for compositions that need to control the
  /// release/park/reacquire sequence themselves. The caller must release the
  /// mutex before parking and must reacquire it before reporting any wait
  /// outcome through the normal condition-variable contract. `pause` shapes
  /// only a lost retry of the queue gate, never the later scheduler park.
  @_semantics("tarwin.context.any")
  public borrowing func prepareForWait(
    pause: () -> Void = {},
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64
  ) -> ConditionPrepareResult {
    guard validWaiter(mutex: mutex, thread: thread, context: context) else {
      return .invalid
    }
    guard let ticket = queue.prepare(pause: pause, thread: thread, context: context) else {
      return .full
    }
    return .queued(ticket)
  }

  /// Interrupt-safe form of `prepareForWait`. The ownership snapshot is one
  /// atomic read needing no mask; queue insertion keeps its gate section inside
  /// the caller's architecture mask. No scheduler parking is performed here.
  @_semantics("tarwin.context.any")
  public borrowing func prepareForWaitInterrupts(
    pause: () -> Void = {},
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionPrepareResult {
    guard validWaiter(mutex: mutex, thread: thread, context: context)
    else { return .invalid }
    guard let ticket = queue.prepareInterrupts(
      pause: pause, thread: thread, context: context, mask: mask, restore: restore)
    else { return .full }
    return .queued(ticket)
  }

  /// Cancel a queued condition wait. This is primitive evidence for custom
  /// scheduler compositions; the blocking adapter normally performs it after
  /// the machine resumes for timeout or cancellation. `pause` shapes only a
  /// lost retry of the queue gate and cannot revive an already woken ticket.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: WaitTicket
  ) -> Bool {
    queue.cancel(pause: pause, ticket)
  }

  /// Interrupt-safe form of `cancel`.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: WaitTicket,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> Bool {
    queue.cancelInterrupts(pause: pause, ticket, mask: mask, restore: restore)
  }

  /// Wake up to `count` queued waiters in FIFO order without validating a
  /// mutex owner. This is the primitive surface for compositions that have
  /// their own proof that condition publication is serialized with waiting;
  /// most callers should use `signalBlocking` or `broadcastBlocking`, which
  /// validate ownership of the associated mutex. `pause` shapes only a lost
  /// retry of the queue gate; the FIFO publication order remains the order
  /// serialized inside that gate.
  @_semantics("tarwin.context.any")
  public borrowing func wake(
    pause: () -> Void = {}, count: UInt32, ready: (WaitWake) -> Void
  ) -> UInt32 {
    queue.wake(pause: pause, count: count, ready: ready)
  }

  /// Interrupt-safe form of `wake`.
  @_semantics("tarwin.context.any")
  public borrowing func wakeInterrupts(
    pause: () -> Void = {},
    count: UInt32,
    ready: (WaitWake) -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> UInt32 {
    queue.wakeInterrupts(
      pause: pause, count: count, ready: ready, mask: mask, restore: restore)
  }

  /// Exact number of waiters currently queued. Like the underlying wait
  /// queue, this is a gate-consistent cardinality rather than a chain scan.
  @_semantics("tarwin.context.any")
  public borrowing func queuedCount() -> Int {
    queue.queuedCount()
  }

  /// Interrupt-safe form of `queuedCount`.
  @_semantics("tarwin.context.any")
  public borrowing func queuedCountInterrupts(
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> Int {
    queue.queuedCountInterrupts(mask: mask, restore: restore)
  }

  @_semantics("tarwin.context.any")
  private borrowing func waitOutcome(
    _ ticket: WaitTicket,
    parkEnd: BlockingParkEnd,
    queuePause: () -> Void
  ) -> ConditionWaitOutcome {
    switch parkEnd {
    case .woken:
      return .signalled
    case .timeout:
      return queue.cancel(pause: queuePause, ticket) ? .timeout : .signalled
    case .cancelled:
      return queue.cancel(pause: queuePause, ticket) ? .cancelled : .signalled
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func waitOutcomeInterrupts(
    _ ticket: WaitTicket,
    parkEnd: BlockingParkEnd,
    queuePause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionWaitOutcome {
    switch parkEnd {
    case .woken:
      return .signalled
    case .timeout:
      return queue.cancelInterrupts(
        pause: queuePause, ticket, mask: mask, restore: restore)
        ? .timeout : .signalled
    case .cancelled:
      return queue.cancelInterrupts(
        pause: queuePause, ticket, mask: mask, restore: restore)
        ? .cancelled : .signalled
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func reacquireEnd(
    _ outcome: ConditionWaitOutcome,
    _ acquisition: BlockingAcquireEnd
  ) -> ConditionWaitEnd {
    acquisition == .acquired
      ? .complete(outcome)
      : .reacquireFailed(outcome, acquisition)
  }

  /// Release `mutex`, sleep on the condition and reacquire `mutex` before
  /// returning. The caller must own the mutex. If fixed waiter storage is
  /// full or the ownership evidence is invalid, the mutex is not released.
  ///
  /// `deadline` bounds the condition wait. `reacquireDeadline` independently
  /// bounds the later mutex acquisition; making it infinite does not make
  /// the condition wait infinite. `pause` is the caller's non-sleeping
  /// architectural relaxation hint for mutex ownership-moving operations: the
  /// release state gate and the later reacquisition's adaptive spin and state
  /// gate. It is not used for the initial condition queue admission or the
  /// scheduler park, and satisfied fast paths never invoke it.
  /// `queuePause` is the independent relaxation hint for contention on the
  /// condition queue gate during admission and timeout/cancellation retraction;
  /// it never represents the condition wait and cannot change FIFO order.
  /// A timeout or cancellation that loses the queue race is a signal, because
  /// the wake edge had already removed the ticket. A mutex acquisition timeout
  /// or cancellation that loses the handoff race is ownership for the same
  /// reason.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlocking<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M
  ) -> ConditionWaitEnd {
    let prepared = prepareForWait(
      pause: queuePause, mutex: mutex, thread: thread, context: context)
    guard case .queued(let ticket) = prepared else {
      return prepared == .full ? .full : .invalid
    }

    switch mutex.unlockBlocking(thread: thread, pause: pause, machine: &machine) {
    case .unlocked, .handedOff:
      break
    case .invalid:
      // The ownership check and release are one logical caller edge, so this
      // is unreachable in a correct composition. Retract the unstarted wait
      // when possible rather than leaving scheduler storage pinned.
      _ = queue.cancel(pause: queuePause, ticket)
      return .invalid
    }

    let outcome = waitOutcome(
      ticket, parkEnd: machine.parkWait(ticket, deadline: deadline), queuePause: queuePause)
    let acquisition = mutex.lockBlocking(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: reacquireDeadline,
      machine: &machine)
    return reacquireEnd(outcome, acquisition)
  }

  /// Interrupt-safe form of `waitBlocking`. Queue admission, cancellation,
  /// mutex state-gate operations and release are individually masked; the
  /// actual scheduler park and any mutex adaptive spin, including every
  /// `pause` invocation, remain outside the architecture mask because they are
  /// thread-context operations. `queuePause` is different: it runs only inside
  /// the masked queue-gate retry when that gate is contended.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingInterrupts<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionWaitEnd {
    let prepared = prepareForWaitInterrupts(
      pause: queuePause, mutex: mutex, thread: thread, context: context,
      mask: mask, restore: restore)
    guard case .queued(let ticket) = prepared else {
      return prepared == .full ? .full : .invalid
    }

    switch mutex.unlockBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore) {
    case .unlocked, .handedOff:
      break
    case .invalid:
      _ = queue.cancelInterrupts(
        pause: queuePause, ticket, mask: mask, restore: restore)
      return .invalid
    }

    let outcome = waitOutcomeInterrupts(
      ticket,
      parkEnd: machine.parkWait(ticket, deadline: deadline),
      queuePause: queuePause,
      mask: mask, restore: restore)
    let acquisition = mutex.lockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: reacquireDeadline,
      machine: &machine, mask: mask, restore: restore)
    return reacquireEnd(outcome, acquisition)
  }

  /// Paravirtual form of `waitBlocking` for reacquisition. Condition admission
  /// and parking have no virtual-CPU spin phase; `paravirtualOwner` is sampled
  /// only when the signalled or finished waiter must reacquire the associated
  /// mutex. Negative evidence keeps the architectural bounded spin and its
  /// `pause` hint, while positive preemption evidence ends useless spinning
  /// before queueing exactly as direct mutex acquisition does.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingParavirtual<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe
  ) -> ConditionWaitEnd {
    let prepared = prepareForWait(
      pause: queuePause, mutex: mutex, thread: thread, context: context)
    guard case .queued(let ticket) = prepared else {
      return prepared == .full ? .full : .invalid
    }

    switch mutex.unlockBlocking(thread: thread, pause: pause, machine: &machine) {
    case .unlocked, .handedOff:
      break
    case .invalid:
      _ = queue.cancel(pause: queuePause, ticket)
      return .invalid
    }

    let outcome = waitOutcome(
      ticket, parkEnd: machine.parkWait(ticket, deadline: deadline), queuePause: queuePause)
    let acquisition = mutex.lockBlockingParavirtual(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: reacquireDeadline,
      machine: &machine, paravirtualOwner: paravirtualOwner)
    return reacquireEnd(outcome, acquisition)
  }

  /// Interrupt-safe form of `waitBlockingParavirtual`. Owner-evidence reads,
  /// relaxation hints and any scheduler park remain outside every mask; only
  /// primitive state edges use the caller's token pair.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingParavirtualInterrupts<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe
  ) -> ConditionWaitEnd {
    let prepared = prepareForWaitInterrupts(
      pause: queuePause, mutex: mutex, thread: thread, context: context,
      mask: mask, restore: restore)
    guard case .queued(let ticket) = prepared else {
      return prepared == .full ? .full : .invalid
    }

    switch mutex.unlockBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore) {
    case .unlocked, .handedOff:
      break
    case .invalid:
      _ = queue.cancelInterrupts(
        pause: queuePause, ticket, mask: mask, restore: restore)
      return .invalid
    }

    let outcome = waitOutcomeInterrupts(
      ticket,
      parkEnd: machine.parkWait(ticket, deadline: deadline),
      queuePause: queuePause,
      mask: mask, restore: restore)
    let acquisition = mutex.lockBlockingParavirtualInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: reacquireDeadline,
      machine: &machine, mask: mask, restore: restore,
      paravirtualOwner: paravirtualOwner)
    return reacquireEnd(outcome, acquisition)
  }

  /// Directed-yield paravirtual form of `waitBlocking`. At most one bounded
  /// hypercall can be issued while reacquiring the mutex; the condition wait
  /// itself remains an exact scheduler park rather than a yield loop.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingParavirtualYield<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield
  ) -> ConditionWaitEnd {
    let prepared = prepareForWait(
      pause: queuePause, mutex: mutex, thread: thread, context: context)
    guard case .queued(let ticket) = prepared else {
      return prepared == .full ? .full : .invalid
    }

    switch mutex.unlockBlocking(thread: thread, pause: pause, machine: &machine) {
    case .unlocked, .handedOff:
      break
    case .invalid:
      _ = queue.cancel(pause: queuePause, ticket)
      return .invalid
    }

    let outcome = waitOutcome(
      ticket, parkEnd: machine.parkWait(ticket, deadline: deadline), queuePause: queuePause)
    let acquisition = mutex.lockBlockingParavirtualYield(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: reacquireDeadline,
      machine: &machine, paravirtualOwner: paravirtualOwner,
      yieldToOwner: yieldToOwner)
    return reacquireEnd(outcome, acquisition)
  }

  /// Interrupt-safe form of `waitBlockingParavirtualYield`. Directed yield and
  /// relaxation remain before the reacquisition gate mask, never inside it.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingParavirtualYieldInterrupts<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield
  ) -> ConditionWaitEnd {
    let prepared = prepareForWaitInterrupts(
      pause: queuePause, mutex: mutex, thread: thread, context: context,
      mask: mask, restore: restore)
    guard case .queued(let ticket) = prepared else {
      return prepared == .full ? .full : .invalid
    }

    switch mutex.unlockBlockingInterrupts(
      thread: thread, pause: pause, machine: &machine, mask: mask, restore: restore) {
    case .unlocked, .handedOff:
      break
    case .invalid:
      _ = queue.cancelInterrupts(
        pause: queuePause, ticket, mask: mask, restore: restore)
      return .invalid
    }

    let outcome = waitOutcomeInterrupts(
      ticket,
      parkEnd: machine.parkWait(ticket, deadline: deadline),
      queuePause: queuePause,
      mask: mask, restore: restore)
    let acquisition = mutex.lockBlockingParavirtualYieldInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: reacquireDeadline,
      machine: &machine, mask: mask, restore: restore,
      paravirtualOwner: paravirtualOwner, yieldToOwner: yieldToOwner)
    return reacquireEnd(outcome, acquisition)
  }

  /// Block until `predicate` is true, evaluating it only while the caller
  /// owns `mutex`. The caller must enter with the mutex owned. A false
  /// predicate performs the complete queue-before-release wait; a signalled
  /// wait reacquires the mutex and samples again, so wakeups that do not
  /// establish the predicate do not become visible outcomes. Timeout and
  /// cancellation remain decisive even if a later predicate would have
  /// become true.
  ///
  /// The predicate is non-escaping thread-context work. In kernel use it
  /// must not sleep, fault, allocate or re-enter the condition's queue.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingUntil<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd {
    guard validWaiter(mutex: mutex, thread: thread, context: context) else {
      return .invalid
    }
    if predicate() { return .complete(.alreadySatisfied) }

    while true {
      let step = waitBlocking(
        mutex: mutex,
        thread: thread,
        context: context,
        precedence: precedence,
        ownerRunning: ownerRunning,
        pause: pause,
        queuePause: queuePause,
        deadline: deadline,
        reacquireDeadline: reacquireDeadline,
        machine: &machine)
      guard case .complete(.signalled) = step else { return step }
      if predicate() { return .complete(.signalled) }
    }
  }

  /// Interrupt-safe form of `waitBlockingUntil`. Predicate evaluation stays
  /// outside every architecture mask because it is user condition code, not
  /// primitive gate surgery.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingUntilInterrupts<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd {
    guard validWaiter(mutex: mutex, thread: thread, context: context)
    else { return .invalid }
    if predicate() { return .complete(.alreadySatisfied) }

    while true {
      let step = waitBlockingInterrupts(
        mutex: mutex,
        thread: thread,
        context: context,
        precedence: precedence,
        ownerRunning: ownerRunning,
        pause: pause,
        queuePause: queuePause,
        deadline: deadline,
        reacquireDeadline: reacquireDeadline,
        machine: &machine,
        mask: mask,
        restore: restore)
      guard case .complete(.signalled) = step else { return step }
      if predicate() { return .complete(.signalled) }
    }
  }

  /// Predicate-wait form of `waitBlockingParavirtual`. Every false sample is
  /// protected by the reacquired mutex, and every reacquisition uses the same
  /// steal-time evidence policy rather than falling back to an architectural
  /// spin after the first loop iteration.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingUntilParavirtual<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd {
    guard validWaiter(mutex: mutex, thread: thread, context: context)
    else { return .invalid }
    if predicate() { return .complete(.alreadySatisfied) }

    while true {
      let step = waitBlockingParavirtual(
        mutex: mutex,
        thread: thread,
        context: context,
        precedence: precedence,
        ownerRunning: ownerRunning,
        pause: pause,
        queuePause: queuePause,
        deadline: deadline,
        reacquireDeadline: reacquireDeadline,
        machine: &machine,
        paravirtualOwner: paravirtualOwner)
      guard case .complete(.signalled) = step else { return step }
      if predicate() { return .complete(.signalled) }
    }
  }

  /// Interrupt-safe predicate-wait form of `waitBlockingParavirtual`.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingUntilParavirtualInterrupts<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd {
    guard validWaiter(mutex: mutex, thread: thread, context: context)
    else { return .invalid }
    if predicate() { return .complete(.alreadySatisfied) }

    while true {
      let step = waitBlockingParavirtualInterrupts(
        mutex: mutex,
        thread: thread,
        context: context,
        precedence: precedence,
        ownerRunning: ownerRunning,
        pause: pause,
        queuePause: queuePause,
        deadline: deadline,
        reacquireDeadline: reacquireDeadline,
        machine: &machine,
        mask: mask,
        restore: restore,
        paravirtualOwner: paravirtualOwner)
      guard case .complete(.signalled) = step else { return step }
      if predicate() { return .complete(.signalled) }
    }
  }

  /// Predicate-wait form of `waitBlockingParavirtualYield`. Directed-yield
  /// behavior is bounded independently at every mutex reacquisition admission;
  /// a false predicate never turns the condition wait itself into a yield loop.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingUntilParavirtualYield<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd {
    guard validWaiter(mutex: mutex, thread: thread, context: context)
    else { return .invalid }
    if predicate() { return .complete(.alreadySatisfied) }

    while true {
      let step = waitBlockingParavirtualYield(
        mutex: mutex,
        thread: thread,
        context: context,
        precedence: precedence,
        ownerRunning: ownerRunning,
        pause: pause,
        queuePause: queuePause,
        deadline: deadline,
        reacquireDeadline: reacquireDeadline,
        machine: &machine,
        paravirtualOwner: paravirtualOwner,
        yieldToOwner: yieldToOwner)
      guard case .complete(.signalled) = step else { return step }
      if predicate() { return .complete(.signalled) }
    }
  }

  /// Interrupt-safe predicate-wait form of `waitBlockingParavirtualYield`.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingUntilParavirtualYieldInterrupts<M: ConditionBlockingMachine>(
    mutex: borrowing KernelMutex,
    thread: UInt64,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd {
    guard validWaiter(mutex: mutex, thread: thread, context: context)
    else { return .invalid }
    if predicate() { return .complete(.alreadySatisfied) }

    while true {
      let step = waitBlockingParavirtualYieldInterrupts(
        mutex: mutex,
        thread: thread,
        context: context,
        precedence: precedence,
        ownerRunning: ownerRunning,
        pause: pause,
        queuePause: queuePause,
        deadline: deadline,
        reacquireDeadline: reacquireDeadline,
        machine: &machine,
        mask: mask,
        restore: restore,
        paravirtualOwner: paravirtualOwner,
        yieldToOwner: yieldToOwner)
      guard case .complete(.signalled) = step else { return step }
      if predicate() { return .complete(.signalled) }
    }
  }

  /// Validate that `thread` owns `mutex` and wake the oldest waiter, if one
  /// is queued. The mutex validation is part of the condition contract: it
  /// proves that condition publication cannot overlap the queue-before-release
  /// edge in a way that loses this signal. `pause` shapes only contention on
  /// the underlying queue gate while this publication enters it.
  @_semantics("tarwin.context.any")
  public borrowing func signalBlocking<M: ConditionBlockingMachine>(
    pause: () -> Void = {},
    mutex: borrowing KernelMutex,
    thread: UInt64,
    machine: inout M
  ) -> ConditionSignalResult {
    guard thread != 0, mutex.currentOwner() == thread else { return .invalid }
    return .woken(queue.wakeBlocking(pause: pause, count: 1, machine: &machine))
  }

  /// Interrupt-safe mutex-validated signal. The scheduler ready operation is
  /// performed through the machine while the queue's own interrupt-safe wake
  /// publishes exact FIFO evidence.
  @_semantics("tarwin.context.any")
  public borrowing func signalBlockingInterrupts<M: ConditionBlockingMachine>(
    pause: () -> Void = {},
    mutex: borrowing KernelMutex,
    thread: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionSignalResult {
    guard thread != 0,
      mutex.currentOwner() == thread
    else { return .invalid }
    return .woken(queue.wakeBlockingInterrupts(
      pause: pause, count: 1, machine: &machine, mask: mask, restore: restore))
  }

  /// Validate mutex ownership and wake every currently queued waiter in FIFO
  /// order. Waiters admitted after the drain are not part of this broadcast
  /// generation, matching the underlying queue's exact edge.
  @_semantics("tarwin.context.any")
  public borrowing func broadcastBlocking<M: ConditionBlockingMachine>(
    pause: () -> Void = {},
    mutex: borrowing KernelMutex,
    thread: UInt64,
    machine: inout M
  ) -> ConditionSignalResult {
    guard thread != 0, mutex.currentOwner() == thread else { return .invalid }
    return .woken(queue.wakeBlocking(
      pause: pause, count: .max, machine: &machine))
  }

  /// Interrupt-safe mutex-validated broadcast.
  @_semantics("tarwin.context.any")
  public borrowing func broadcastBlockingInterrupts<M: ConditionBlockingMachine>(
    pause: () -> Void = {},
    mutex: borrowing KernelMutex,
    thread: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionSignalResult {
    guard thread != 0,
      mutex.currentOwner() == thread
    else { return .invalid }
    return .woken(queue.wakeBlockingInterrupts(
      pause: pause, count: .max, machine: &machine, mask: mask, restore: restore))
  }
}
