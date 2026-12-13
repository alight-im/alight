import KCore
import TarwinSched
import TarwinTime

// What threads ask of the scheduler. Each operation is called from a thread
// (or a processor's idle context), in any interrupt state, with no scheduler
// lock held; it takes the lock with `enter` and gives it back with `leave`.
//
// For every `unsafe` in this file: the storage is what `compose`
// laid out for `cpuCount` processors; a processor index comes from the
// platform, a run queue or a thread's record and is below `cpuCount`; a
// thread's record is the one the platform keeps in the thread, in place
// while the run queues hold the thread, and it is read and written under the
// scheduler lock, which every operation here holds from `enter` to `leave`.

/// The exact result of attempting to remove one armed sleep timer. Only
/// `ownershipRefused` leaves the queue entry live; the other cases mean the
/// key no longer names a timer the record must keep.
enum SleepTimerCancellation: Equatable {
  case cancelled
  case absent
  case ownershipRefused
}

extension KernelScheduler {
  /// Positive platform ownership evidence for changing `cpu`'s sleep-timer
  /// queue. The scheduler lock serializes the mutation with publication;
  /// this hook additionally proves that the queue being changed is the exact
  /// construction identity the deadline-center registration names. A false
  /// answer is pre-mutation refusal: the queue is left untouched even when
  /// the caller holds the correct processor index.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func sleepTimerQueueMutationOwned(on cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    return unsafe Platform.sleepTimerQueueMutationOwned(
      on: cpu, queue: timers(cpu).pointee)
  }

  /// Whether a deadline mutation outcome means scheduler state committed.
  /// The platform commits the matching job reservation only for these cases.
  @_semantics("tarwin.context.any")
  func deadlineMutationCommitted(_ outcome: SchedulerDeadlineMutationOutcome) -> Bool {
    switch outcome {
    case .admitted, .reclassified, .removed: return true
    case .rejected: return false
    }
  }

  /// Run `mutation` inside the platform's exact job-reservation transaction.
  /// `refusal` is the scheduler outcome when the job side refuses before the
  /// mutation; the mutation and commit ordering themselves belong to the
  /// platform hook documented on `KernelSchedulerPlatform`.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func transactDeadlineMutation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    refusal: SchedulerDeadlineRejection,
    mutation: () -> SchedulerDeadlineMutationOutcome
  ) -> SchedulerDeadlineMutationOutcome {
    guard let outcome = Platform.transactDeadlineReservation(
      thread: thread, oldPpb: oldPpb, newPpb: newPpb,
      mutation: {
        let outcome = mutation()
        return KernelDeadlineReservationMutationResult(
          outcome: outcome, commit: deadlineMutationCommitted(outcome))
      })
    else { return .rejected(refusal) }
    return outcome
  }

  /// The reservation currently charged in the resident run queue, zero for
  /// a live non-deadline thread and nil when the thread is not there.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func realtimeReservationPpb(thread: UInt64, resident: Int) -> UInt64? {
    guard resident >= 0, resident < cpuCount else { return nil }
    return unsafe heart(resident).pointee.realtimeReservationPpb(of: thread)
  }

  /// Put a new thread in the caller's processor's run queue, asleep. The
  /// owner prepares its first register frame and then calls `wake`. False
  /// when the thread has no record or the run queue refuses it.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func create(
    thread: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000
  ) -> Bool {
    let mask = enter()
    defer { leave(mask) }
    let cpu = Platform.currentCPU()
    guard let record = unsafe Platform.record(of: thread) else { return false }
    guard unsafe heart(cpu).pointee.create(id: thread, qos: qos, priority: priority, slice: slice)
    else { return false }
    unsafe record.pointee = KernelSchedulerThread()
    unsafe record.pointee.resident = cpu
    return true
  }

  /// Put a new deadline thread in the caller's processor's run queue,
  /// asleep, when its cluster admits the reservation (section 12.3).
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func createDeadline(
    thread: UInt64, budget: UInt64, period: UInt64, deadline: UInt64,
    priority: Int = 0, slice: UInt64 = 3_000_000
  ) -> SchedulerDeadlineMutationOutcome {
    let mask = enter()
    defer { leave(mask) }
    let cpu = Platform.currentCPU()
    guard let record = unsafe Platform.record(of: thread) else {
      return .rejected(.unknownThread)
    }
    let facts = Platform.placement(of: thread)
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else { return .rejected(.invalidRequest) }
    let outcome = transactDeadlineMutation(
      thread: thread, oldPpb: 0, newPpb: request, refusal: .admissionRejected
    ) {
      unsafe coordinator.pointee.createDeadline(
        thread: thread, cpu: cpu, budget: budget, period: period, deadline: deadline,
        priority: priority, slice: slice, jobUsedPpb: facts.jobUsedPpb,
        jobLimitPpb: facts.jobLimitPpb, entitled: facts.entitled, ledger: &ledger.pointee)
    }
    if case .admitted(let at) = outcome {
      unsafe record.pointee = KernelSchedulerThread()
      unsafe record.pointee.resident = at
    }
    return outcome
  }

  /// Wake a sleeping thread. False when it does not exist or is not
  /// waiting.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func wake(_ thread: UInt64) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let woke = wakeLocked(thread, now: monotonic(), from: cpu)
    settle(cpu)
    leave(mask)
    return woke
  }

  /// Give the processor to another runnable thread of the caller's class,
  /// if the run queue has one.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func yield() {
    let mask = enter()
    let cpu = Platform.currentCPU()
    _ = unsafe heart(cpu).pointee.dispatch(now: monotonic(), yield: true)
    settle(cpu)
    leave(mask)
  }

  /// Sleep until another thread wakes the caller. False when the caller is
  /// not a thread the run queue can block, and so did not sleep.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func park() -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let blocked = unsafe heart(cpu).pointee.blockRunning(now: monotonic()) != nil
    if blocked { settle(cpu) }
    leave(mask)
    return blocked
  }

  /// Sleep until a Monotonic deadline, or until another thread wakes the
  /// caller. The timer may fire up to `tolerance` late so that wakes
  /// coalesce (section 17.2 rule 2).
  @_semantics("tarwin.context.any")
  public func sleep(until deadline: UInt64, tolerance: TimerTolerance) -> KernelSleepEnd {
    let mask = enter()
    let end = sleepLocked(until: deadline, tolerance: tolerance)
    leave(mask)
    return end
  }

  /// Sleep until a Monotonic deadline with the slack of the caller's
  /// scheduling class as it stands now, inheritance included (section 17.2
  /// rule 2: timer slack defaults by QoS class).
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func sleep(until deadline: UInt64) -> KernelSleepEnd {
    let mask = enter()
    let cpu = Platform.currentCPU()
    guard let qos = unsafe heart(cpu).pointee.runningEffectiveClass(now: monotonic()) else {
      leave(mask)
      return .refused
    }
    let end = sleepLocked(until: deadline, tolerance: timerTolerance(forSchedulingClass: qos))
    leave(mask)
    return end
  }

  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  func sleepLocked(until deadline: UInt64, tolerance: TimerTolerance) -> KernelSleepEnd {
    var cpu = Platform.currentCPU()
    var counter = Platform.counterTicks()
    var now = time(at: counter)
    let thread = unsafe heart(cpu).pointee.running
    guard thread != 0, let record = unsafe Platform.record(of: thread) else { return .refused }
    if deadline <= now.monotonic { return .deadline }
    // Correct sleep lifecycle leaves no old key here. One can remain after
    // ownership evidence was withdrawn from an earlier cancellation; never
    // overwrite that exact evidence with a new timer. If ownership is valid
    // again, remove the old entry first so one thread still owns at most one
    // armed sleep deadline. That cancellation can settle its processor and
    // therefore switch this thread away; when it resumes, both the processor
    // and the time used for the new arm belong after the switch.
    if let old = unsafe record.pointee.sleepTimer {
      let oldCPU = unsafe record.pointee.sleepCPU
      let cancellation = cancelArmedSleepTimer(old, on: oldCPU, from: cpu)
      guard cancellation != .ownershipRefused else { return .refused }
      unsafe record.pointee.sleepTimer = nil
      unsafe record.pointee.sleepDeadline = .max
      cpu = Platform.currentCPU()
      counter = Platform.counterTicks()
      now = time(at: counter)
      if deadline <= now.monotonic { return .deadline }
    }
    guard let key = Platform.armSleepTimerAndRepair(
      on: cpu, queue: &timers(cpu).pointee,
      deadline: deadline, tolerance: tolerance, slack: nil, cookie: thread,
      clock: clocks.pointee, counter: counter)
    else { return .refused }
    guard unsafe heart(cpu).pointee.blockRunning(now: now.monotonic) != nil else {
      _ = Platform.cancelSleepTimerAndRemoteNeed(
        on: cpu, queue: &timers(cpu).pointee, key,
        clock: clocks.pointee, counter: Platform.counterTicks())
      return .refused
    }
    unsafe record.pointee.sleepTimer = key
    unsafe record.pointee.sleepDeadline = deadline
    unsafe record.pointee.sleepCPU = cpu
    settle(cpu)
    // Running again, perhaps on another processor. The timer is still armed
    // exactly when something else woke the thread.
    guard let armed = unsafe record.pointee.sleepTimer else { return .deadline }
    let armedOn = unsafe record.pointee.sleepCPU
    let cancellation = cancelArmedSleepTimer(armed, on: armedOn, from: Platform.currentCPU())
    if cancellation != .ownershipRefused {
      unsafe record.pointee.sleepTimer = nil
      unsafe record.pointee.sleepDeadline = .max
    }
    return .woken
  }

  /// Cancel an armed sleep or direct-wait timer and make the processor
  /// whose queue held it replan its tickless comparator. A cancellation on
  /// the caller's processor is settled here; a foreign deep cancellation
  /// carries exact center evidence and interrupts that processor only when
  /// its comparator need says the owner must consume the change, while the
  /// direct composition keeps the conservative interrupt. Without needed
  /// owner repair the old
  /// deadline would remain in the comparator and wake an idle processor for
  /// a timer that no longer exists, breaking the tickless idle rule of
  /// section 12.7 rule 2. `absent` means the timer was already gone or
  /// delivered, so no reprogramming is owed. `ownershipRefused` means no
  /// queue mutation was attempted; callers must keep the record's key,
  /// deadline and processor as the exact evidence of the live timer rather
  /// than clearing them and letting a later expiration act on stale state.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func cancelArmedSleepTimer(_ key: TimerKey, on cpu: Int, from here: Int) -> SleepTimerCancellation {
    guard cpu >= 0, cpu < cpuCount,
      let cancellation = Platform.cancelSleepTimerAndRemoteNeed(
        on: cpu, queue: &timers(cpu).pointee, key,
        clock: clocks.pointee, counter: Platform.counterTicks())
    else {
      return .ownershipRefused
    }
    guard cancellation.mutation else { return .absent }
    if cpu == here {
      settle(cpu)
    } else if cancellation.need?.requiresKick ?? true {
      notify(cpu, from: here)
    }
    return .cancelled
  }

  /// Take a thread off the run queue where it stands, as if it slept, and
  /// wait until its processor has let go of it. Any wake ends it; a thread
  /// that blocks itself returns when it is woken. False
  /// when the thread does not exist or its run queue refuses.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func block(_ thread: UInt64) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    guard let record = unsafe Platform.record(of: thread) else {
      leave(mask)
      return false
    }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount,
      unsafe heart(resident).pointee.block(thread, now: monotonic()) != nil
    else {
      leave(mask)
      return false
    }
    // A thread that blocks itself is off its processor once it switches.
    let own = unsafe processor(cpu).pointee.onProcessor == thread
    notify(resident, from: cpu)
    settle(cpu)
    leave(mask)
    if !own { waitUntilOffProcessor(thread, resident) }
    return true
  }

  /// Install or clear a thread's job-freeze user-return veto. The mutation
  /// is made on the run queue that owns the thread; when that is another
  /// processor its reschedule interrupt performs the machine switch there,
  /// while a mutation on this processor is settled before normal execution
  /// resumes. The result is whether the thread exists in the scheduler, not
  /// whether the bit changed: freeze and thaw are idempotent because the
  /// job controller retries them after an unrelated failure.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  private func stateUserReturnStopLocked(
    _ thread: UInt64, stopped: Bool, now: UInt64
  ) -> (applied: Bool, changed: Bool, resident: Int) {
    guard let record = unsafe Platform.record(of: thread) else { return (false, false, -1) }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount else { return (false, false, -1) }
    guard let before = unsafe heart(resident).pointee.isStoppedAtUserReturn(thread),
      unsafe heart(resident).pointee.stateUserReturnStop(thread, stopped: stopped, now: now)
    else { return (false, false, -1) }
    return (true, before != stopped, resident)
  }

  /// Mark a thread stopped at its user-return boundary. The job/first-entry
  /// composer calls this only after its own freeze gate has committed the
  /// stop. A running thread on another processor is taken off that processor
  /// by its reschedule interrupt; a mutation on this processor is reflected
  /// in dispatch before normal execution resumes. False only when the
  /// scheduler does not hold the thread.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func stopAtUserReturn(_ thread: UInt64) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let now = monotonic()
    let result = stateUserReturnStopLocked(thread, stopped: true, now: now)
    if result.changed {
      notify(result.resident, from: cpu)
      settle(cpu)
    }
    leave(mask)
    return result.applied
  }

  /// Release a thread's job-freeze user-return veto after the whole job
  /// ancestry has thawed. Releasing never clears a genuine wait state; it
  /// only removes the independent scheduler veto. False only when the
  /// scheduler does not hold the thread.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func releaseFromUserReturnStop(_ thread: UInt64) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let now = monotonic()
    let result = stateUserReturnStopLocked(thread, stopped: false, now: now)
    if result.changed {
      notify(result.resident, from: cpu)
      settle(cpu)
    }
    leave(mask)
    return result.applied
  }

  /// Whether the scheduler vetoes the thread's return to user for a job
  /// freeze, or nil when the scheduler does not hold it.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public func isStoppedAtUserReturn(_ thread: UInt64) -> Bool? {
    let mask = enter()
    guard let record = unsafe Platform.record(of: thread) else {
      leave(mask)
      return nil
    }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount else {
      leave(mask)
      return nil
    }
    let stopped = unsafe heart(resident).pointee.isStoppedAtUserReturn(thread)
    leave(mask)
    return stopped
  }

  /// Take a thread out of the scheduler for good, releasing its reservation
  /// and its sleep timer, ending the wait it was in on another thread's
  /// work, and wait until its processor has let go of it. Removal is
  /// rejected before any of those mutations when positive ownership evidence
  /// for an armed sleep timer is absent, because the record embedded in the
  /// thread may not outlive removal. A thread that removes itself does not
  /// return. Waits other threads have on the
  /// removed thread's work stay with their owners (the channel, the mutex),
  /// which name the next thread doing that work or end them.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func remove(_ thread: UInt64) -> SchedulerDeadlineMutationOutcome {
    let mask = enter()
    let cpu = Platform.currentCPU()
    guard let record = unsafe Platform.record(of: thread) else {
      leave(mask)
      return .rejected(.unknownThread)
    }
    let resident = unsafe record.pointee.resident
    guard let reservation = realtimeReservationPpb(thread: thread, resident: resident) else {
      leave(mask)
      return .rejected(.unknownThread)
    }
    // Removal is the point after which the owning object may release the
    // record. It therefore cannot proceed while a live sleep timer cannot
    // positively be taken back: ownership can be withdrawn only outside this
    // same serialized scheduler operation, so proving it here is what makes
    // the cancellation below exact rather than a dangling record left for a
    // later expiration.
    if unsafe record.pointee.sleepTimer != nil {
      let timerCPU = unsafe record.pointee.sleepCPU
      guard sleepTimerQueueMutationOwned(on: timerCPU) else {
        leave(mask)
        return .rejected(.removalRejected)
      }
    }
    let now = monotonic()
    let outcome: SchedulerDeadlineMutationOutcome
    if reservation == 0 {
      outcome = unsafe coordinator.pointee.removeThread(
        thread, resident: resident, now: now, ledger: &ledger.pointee)
    } else {
      outcome = transactDeadlineMutation(
        thread: thread, oldPpb: reservation, newPpb: 0, refusal: .ledgerRejected
      ) {
        unsafe coordinator.pointee.removeThread(
          thread, resident: resident, now: now, ledger: &ledger.pointee)
      }
    }
    guard case .removed(let from, _) = outcome else {
      leave(mask)
      return outcome
    }
    // Removal withdraws the thread's future utilization and owner-resident
    // interval input from the source cluster. That input change belongs to
    // removal even when the thread was queued or sleeping and no processor
    // will select because of it; the ordinary bounded pass observes it.
    noteFrequencyEvidence(on: from, now: now, from: cpu)
    // The thread cannot leave a work interval later: the object space takes
    // it out now, under the same scheduler lock (section 12.4).
    Platform.workIntervalThreadExited(thread)
    if let armed = unsafe record.pointee.sleepTimer {
      let cancellation = cancelArmedSleepTimer(
        armed, on: unsafe record.pointee.sleepCPU, from: cpu)
      // The pre-removal proof above is serialized with scheduler-owner
      // withdrawal; losing it inside the same operation is a composition
      // violation, and continuing removal would leave a live timer pointing
      // at a record its object may free.
      if cancellation == .ownershipRefused { Platform.fault(.machineCompositionInvalid) }
      unsafe record.pointee.sleepTimer = nil
      unsafe record.pointee.sleepDeadline = .max
    }
    // A wait the thread was still in lends nothing from now on (section
    // 12.2 rule 3: the class is lent while the wait lasts).
    if let owner = unsafe propagation.pointee.end(waiter: thread) {
      waitsChanged(from: owner, here: cpu)
    }
    // The queue accepted removal. Even while the owning object and its
    // embedded record remain alive during the off-processor wait, scheduler
    // residency must no longer name a queue the thread has left.
    unsafe record.pointee.resident = -1
    let own = unsafe processor(cpu).pointee.onProcessor == thread
    notify(from, from: cpu)
    settle(cpu)
    if own { Platform.fault(.removedThreadResumed) }
    leave(mask)
    waitUntilOffProcessor(thread, from)
    return outcome
  }

  // Reads one word another processor writes with the lock held; the wait
  // ends once that processor has switched away.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  func waitUntilOffProcessor(_ thread: UInt64, _ cpu: Int) {
    var spins = UInt32(0)
    while true {
      let mask = lock()
      let on = unsafe processor(cpu).pointee.onProcessor == thread
      leave(mask)
      if !on { return }
      Platform.spinWait(on: cpu, spins: spins)
      spins = spins == .max ? .max : spins + 1
    }
  }

  /// Finish a queue-state reclassification. The resident processor is the
  /// only one whose heart may switch machine state: a local mutation dispatches
  /// here, while a remote one is left for that processor's reschedule interrupt.
  // Invariant: as this file's header; `at` came from the coordinator and is a
  // valid processor, and the scheduler lock is held on processor `here`.
  @_semantics("tarwin.context.any")
  func settleReclassification(at cpu: Int, from here: Int, now: UInt64) {
    if cpu == here {
      _ = unsafe heart(cpu).pointee.dispatch(now: now)
    }
    notify(cpu, from: here)
  }

  /// Move a thread to another QoS class (section 12.2), releasing a
  /// deadline reservation it held.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func reclassify(_ thread: UInt64, qos: UInt8) -> SchedulerDeadlineMutationOutcome {
    let mask = enter()
    let cpu = Platform.currentCPU()
    guard let record = unsafe Platform.record(of: thread) else {
      leave(mask)
      return .rejected(.unknownThread)
    }
    let resident = unsafe record.pointee.resident
    guard let reservation = realtimeReservationPpb(thread: thread, resident: resident) else {
      leave(mask)
      return .rejected(.unknownThread)
    }
    let now = monotonic()
    let effectiveBefore = unsafe heart(resident).pointee.effectiveClass(of: thread, now: now)
    let outcome: SchedulerDeadlineMutationOutcome
    if reservation == 0 {
      outcome = unsafe coordinator.pointee.reclassify(
        thread: thread, resident: resident, qos: qos, now: now,
        ledger: &ledger.pointee)
    } else {
      outcome = transactDeadlineMutation(
        thread: thread, oldPpb: reservation, newPpb: 0, refusal: .ledgerRejected
      ) {
        unsafe coordinator.pointee.reclassify(
          thread: thread, resident: resident, qos: qos, now: now,
          ledger: &ledger.pointee)
      }
    }
    if case .reclassified(let at) = outcome {
      // Base class is a frequency input only through the effective class of
      // the thread the governor observes running. A reclassification hidden
      // by stronger donation or boost state is exact queue state but does not
      // owe a frequency pass; neither does one of a queued or sleeping thread,
      // whose runnable-load or dispatch edge is the evidence for that phase.
      if effectiveBefore != (unsafe heart(at).pointee.effectiveClass(of: thread, now: now)),
        unsafe heart(at).pointee.running == thread
      {
        noteFrequencyEvidence(on: at, now: now, from: cpu)
      }
      settleReclassification(at: at, from: cpu, now: now)
      classChanged(thread, here: cpu)
    }
    settle(cpu)
    leave(mask)
    return outcome
  }

  /// Change a thread's relative priority and requested slice within its QoS
  /// class (section 12.2). Consumed virtual service is closed under the old
  /// weight exactly, then the new weight and slice form the next request.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func setPriorityAndSlice(
    _ thread: UInt64, priority: Int, slice: UInt64
  ) -> SchedulerDeadlineMutationOutcome {
    let mask = enter()
    let cpu = Platform.currentCPU()
    guard let record = unsafe Platform.record(of: thread) else {
      leave(mask)
      return .rejected(.unknownThread)
    }
    let now = monotonic()
    let outcome = unsafe coordinator.pointee.setPriorityAndSlice(
      thread: thread, resident: record.pointee.resident, priority: priority, slice: slice,
      now: now)
    if case .reclassified(let at) = outcome { settleReclassification(at: at, from: cpu, now: now) }
    settle(cpu)
    leave(mask)
    return outcome
  }

  /// Move a thread into the deadline class, or change its reservation, when
  /// its cluster admits it (section 12.3).
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func reclassifyDeadline(
    _ thread: UInt64, budget: UInt64, period: UInt64, deadline: UInt64
  ) -> SchedulerDeadlineMutationOutcome {
    let mask = enter()
    let cpu = Platform.currentCPU()
    guard let record = unsafe Platform.record(of: thread) else {
      leave(mask)
      return .rejected(.unknownThread)
    }
    let resident = unsafe record.pointee.resident
    guard let old = realtimeReservationPpb(thread: thread, resident: resident) else {
      leave(mask)
      return .rejected(.unknownThread)
    }
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else {
      leave(mask)
      return .rejected(.invalidRequest)
    }
    let facts = Platform.placement(of: thread)
    let now = monotonic()
    let effectiveBefore = unsafe heart(resident).pointee.effectiveClass(of: thread, now: now)
    let outcome = transactDeadlineMutation(
      thread: thread, oldPpb: old, newPpb: request, refusal: .admissionRejected
    ) {
      unsafe coordinator.pointee.reclassifyDeadline(
        thread: thread, resident: resident, budget: budget, period: period,
        deadline: deadline, now: now, jobUsedPpb: facts.jobUsedPpb,
        jobLimitPpb: facts.jobLimitPpb, entitled: facts.entitled, ledger: &ledger.pointee)
    }
    if case .reclassified(let at) = outcome {
      // Entering deadline class, or changing the budget state its effective
      // class depends on, is the same no-switch frequency input edge as an
      // ordinary reclassification.
      if effectiveBefore != (unsafe heart(at).pointee.effectiveClass(of: thread, now: now)),
        unsafe heart(at).pointee.running == thread
      {
        noteFrequencyEvidence(on: at, now: now, from: cpu)
      }
      settleReclassification(at: at, from: cpu, now: now)
      classChanged(thread, here: cpu)
    }
    settle(cpu)
    leave(mask)
    return outcome
  }

  /// The processor time a thread has had, in nanoseconds.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func serviceTime(_ thread: UInt64) -> UInt64? {
    let mask = enter()
    defer { leave(mask) }
    guard let record = unsafe Platform.record(of: thread) else { return nil }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount else { return nil }
    return unsafe heart(resident).pointee.serviceTime(thread, now: monotonic())
  }

  /// The processor whose run queue holds a thread, nil before admission or
  /// after the owner record itself is gone. Residency is scheduler-queue
  /// truth, not merely the presence of the embedded owner record.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func resident(of thread: UInt64) -> Int? {
    let mask = enter()
    defer { leave(mask) }
    guard let record = unsafe Platform.record(of: thread) else { return nil }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount else { return nil }
    return resident
  }

  /// Take a processor out of placement, or put it back. Threads already in
  /// its run queue stay until balancing or their next wake moves them.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func setOnline(_ cpu: Int, _ online: Bool) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let mask = enter()
    let old = unsafe environments[cpu]
    unsafe environments[cpu] = SchedulerCPUEnvironment(
      online: online, thermalHeadroom: old.thermalHeadroom,
      runningSiblingJob: old.runningSiblingJob)
    unsafe coordinator.pointee.setOnline(cpu: cpu, online)
    leave(mask)
    return true
  }

  /// The processor's current placement environment. The thermal-headroom
  /// bit is derived state: positive only when the platform's independent
  /// thermal evidence and the cluster's frequency-enforcement evidence both
  /// hold at the latest publication boundary.
  // Invariant: The storage and indices are as this file's header states,
  // read under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func processorEnvironment(_ cpu: Int) -> SchedulerCPUEnvironment? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let mask = enter()
    defer { leave(mask) }
    return unsafe environments[cpu]
  }

  /// Record the platform's independent thermal evidence for a processor;
  /// a processor is nominally unconstrained until the platform says
  /// otherwise here. The placement environment is republished as the
  /// conjunction of that
  /// evidence and the cluster's exact frequency-enforcement evidence; this
  /// call cannot manufacture headroom while a frequency request is pending,
  /// a ceiling constrains the operating range or a class runtime cap is
  /// active (sections 12.6 and 26.4).
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  public func setThermalHeadroom(_ cpu: Int, _ headroom: Bool) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let mask = enter()
    unsafe processor(cpu).pointee.platformThermalHeadroom = headroom
    let cluster = unsafe clusterRecord(of: cpu)
    let id = unsafe cluster.pointee.id
    let now = monotonic()
    if let domain = Platform.frequencyDomain(cluster: id) {
      unsafe publishThermalHeadroom(
        cluster, points: domain.points, now: now,
        ceiling: Platform.thermalCeilingHz(cluster: id))
    } else {
      unsafe publishThermalHeadroom(cluster, points: nil, now: now, ceiling: 0)
    }
    leave(mask)
    return true
  }

  /// One round of periodic balancing in a cluster (section 12.8). True when
  /// a thread moved.
  // Invariant: The storage, the processor indices and the thread's record
  // are as this file's header states, used under the scheduler lock.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func balance(cluster: UInt32) -> Bool {
    let mask = enter()
    let cpu = Platform.currentCPU()
    var moved = false
    let outcome = unsafe coordinator.pointee.balanceCluster(
      cluster, now: monotonic(), environments: environmentBuffer, ledger: &ledger.pointee,
      placement: { thread, _ in Platform.placement(of: thread) },
      migrateMachineFrame: { thread, from, to in frameMayMove(thread, from, to) })
    if case .migrated(let thread, let from, let to, _) = outcome {
      setResident(thread, to)
      notify(from, from: cpu)
      notify(to, from: cpu)
      moved = true
    }
    settle(cpu)
    leave(mask)
    return moved
  }
}
