import KCore
import TarwinSched
import TarwinTime

// Scheduling contexts lent across a synchronous call (Tarwin.md sections
// 12.5 and 16.4) and classes lent across a wait (section 12.2 rule 3), as a
// kernel runs them.
//
// The owner of a wait (a channel, a mutex, a port) holds its own lock when
// it asks the scheduler for either, so the order is always: the owner's
// lock, then the scheduler lock. Neither operation here calls the owner
// with the scheduler lock held, except `deliver`, which the owner passes in
// under its own lock.
//
// For every `unsafe` in this file: the storage is what `compose` laid out
// for `cpuCount` processors; a processor index comes from the platform, a
// run queue or a thread's record and is below `cpuCount`; a thread's record
// is the one the platform keeps in the thread, in place while the run
// queues hold the thread, and it is read and written under the scheduler
// lock; a processor's own record is written by that processor with
// interrupts masked.

/// The run queue of one processor inside a direct operation: the thread
/// states of a synchronous call (section 16.4). Each operation takes the
/// scheduler lock for itself and reads the time under it; the `now` an
/// operation is given is not used, because another processor may have used
/// this run queue at a later instant since the caller read it.
///
/// `waitForService`, `call` and `reply` act on the thread the processor is
/// on, and are refused once the run queue no longer has that thread running
/// (it parked, lent its context, or another processor blocked it). The
/// shapes are those of the IPC boundary (`DirectSwitchCPU`), so a kernel
/// states the conformance and nothing else.
@safe
public struct KernelDirectCPU<Platform: KernelSchedulerPlatform> {
  public typealias Receiver = BootstrapCPU.Receiver
  public typealias Donation = BootstrapCPU.Donation

  let scheduler: KernelScheduler<Platform>
  /// The processor, which is the caller's.
  public let cpu: Int

  /// The thread the run queue has running: the server thread during a
  /// donation.
  // Invariant: as this file's header states.
  public var running: UInt64 {
    @_semantics("tarwin.context.any")
    mutating get {
      let scheduler = self.scheduler
      let cpu = self.cpu
      return scheduler.held { _ in unsafe scheduler.heart(cpu).pointee.running }
    }
  }

  /// Park the thread the processor is on as a receiver of `service`. The
  /// run queue goes on to its next thread; the processor follows when the
  /// direct operation ends.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public mutating func waitForService(_ service: UInt64, now: UInt64) -> Receiver? {
    let scheduler = self.scheduler
    let cpu = self.cpu
    return scheduler.held { now in
      guard scheduler.runsItsThread(cpu) else { return nil }
      return unsafe scheduler.heart(cpu).pointee.waitForService(service, now: now)?.receiver
    }
  }

  /// Make a parked receiver runnable again. It resumes with `.resumed`.
  @_semantics("tarwin.context.any")
  public mutating func withdraw(_ wait: Receiver, now: UInt64) -> Bool {
    withdraw(wait, now: now, end: .resumed)
  }

  /// Make a parked receiver runnable again; its direct operation returns
  /// `end`. The processor selects when the direct operation or the timer
  /// work this is called from ends, and otherwise at the thread work
  /// `Platform.requestThreadWork` asks for.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public mutating func withdraw(_ wait: Receiver, now: UInt64, end: KernelDirectEnd) -> Bool {
    let scheduler = self.scheduler
    let cpu = self.cpu
    return scheduler.held { now in
      guard unsafe scheduler.heart(cpu).pointee.makeReceiverReady(wait, now: now) else {
        return false
      }
      if let record = unsafe Platform.record(of: wait.thread) {
        unsafe record.pointee.directEnd = end
      }
      scheduler.selectLater(cpu)
      return true
    }
  }

  /// Lend the scheduling context of the thread the processor is on to a
  /// parked receiver and have the run queue run that receiver on it
  /// (section 12.5). `deliver` runs under the scheduler lock.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public mutating func call(
    _ service: UInt64, waiting: Receiver, now: UInt64, deliver: () -> Bool
  ) -> Donation? {
    let scheduler = self.scheduler
    let cpu = self.cpu
    return scheduler.held { now in
      guard scheduler.runsItsThread(cpu) else { return nil }
      return unsafe scheduler.heart(cpu).pointee.call(
        service, waiting: waiting, now: now, deliver: deliver)
    }
  }

  /// Give a lent scheduling context back with a reply: the run queue runs
  /// the caller again and the server thread is runnable on its own.
  /// `deliver` runs under the scheduler lock.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public mutating func reply(_ loan: Donation, now: UInt64, deliver: () -> Bool) -> Bool {
    let scheduler = self.scheduler
    let cpu = self.cpu
    return scheduler.held { now in
      guard scheduler.runsItsThread(cpu) else { return false }
      return unsafe scheduler.heart(cpu).pointee.reply(loan, now: now, deliver: deliver)
    }
  }

  /// `reply`, with the server thread left parked as a receiver of the
  /// service it served instead of runnable (the server replied and asked
  /// for its next request in one system call): the next call for that
  /// service on this processor finds it waiting without it having run in
  /// between. The server thread's direct operation returns when a call
  /// runs it again or its wait is withdrawn, as after `waitForService`.
  /// `deliver` runs under the scheduler lock.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public mutating func replyAndWait(
    _ loan: Donation, now: UInt64, deliver: () -> Bool
  ) -> BootstrapCPU.ReplyWait {
    let scheduler = self.scheduler
    let cpu = self.cpu
    return scheduler.held { now in
      guard scheduler.runsItsThread(cpu) else { return .failed }
      return unsafe scheduler.heart(cpu).pointee.replyAndWait(loan, now: now, deliver: deliver)
    }
  }

  /// Take a lent scheduling context back without a reply. The caller
  /// resumes with `.resumed`.
  @_semantics("tarwin.context.any")
  public mutating func revoke(_ loan: Donation, now: UInt64) -> Bool {
    revoke(loan, now: now, end: .resumed)
  }

  /// Take a lent scheduling context back without a reply; the caller's
  /// direct operation returns `end`.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public mutating func revoke(_ loan: Donation, now: UInt64, end: KernelDirectEnd) -> Bool {
    let scheduler = self.scheduler
    let cpu = self.cpu
    return scheduler.held { now in
      guard unsafe scheduler.heart(cpu).pointee.revoke(loan, now: now) else { return false }
      if let record = unsafe Platform.record(of: loan.caller) {
        unsafe record.pointee.directEnd = end
      }
      scheduler.selectLater(cpu)
      return true
    }
  }
}

extension KernelScheduler {
  /// Run `body` under the scheduler lock with the Monotonic time read under
  /// it, taking the lock unless this processor already holds it for an
  /// operation of this file. Called in any interrupt state; no thread is
  /// switched.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  func held<R>(_ body: (UInt64) -> R) -> R {
    let mask = Platform.maskInterrupts()
    let cpu = Platform.currentCPU()
    if unsafe processor(cpu).pointee.holdsLock {
      let result = body(monotonic())
      Platform.restoreInterrupts(mask)
      return result
    }
    _ = lock()
    unsafe processor(cpu).pointee.holdsLock = true
    let result = body(monotonic())
    unsafe processor(cpu).pointee.holdsLock = false
    unlock()
    Platform.restoreInterrupts(mask)
    return result
  }

  /// The run queue of `cpu`, the caller's processor, changed outside a
  /// direct operation and the timer work, which both select when they end:
  /// have the processor select as soon as it can be interrupted.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func selectLater(_ cpu: Int) {
    if unsafe !processor(cpu).pointee.inDirect { Platform.requestThreadWork() }
  }

  /// Whether the run queue of `cpu` still has running the thread the
  /// processor is on.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func runsItsThread(_ cpu: Int) -> Bool {
    let on = unsafe processor(cpu).pointee.onProcessor
    return unsafe on != 0 && on == heart(cpu).pointee.running
  }

  /// Run `body` on the caller's processor with preemption off and the
  /// processor's run queue, for the thread states of a synchronous call
  /// (sections 12.5 and 16.4): parking as a receiver, lending the caller's
  /// scheduling context to a parked receiver, giving it back. The scheduler
  /// lock is not held while `body` runs, so `body` may take the locks of
  /// the objects it works on. When `body` left the run queue running
  /// another thread, the processor switches to it before preemption comes
  /// back, without a selection when the queue names one; otherwise the run
  /// queue selects, since entering here is a preemption point. Returns once
  /// the calling thread runs again, with why.
  ///
  /// With a `deadline` (Monotonic), a caller still off its processor when
  /// it passes is reported to `Platform.directWaitExpired` on the processor
  /// it left; the timer may fire `tolerance` late, by default the slack of
  /// the caller's class (section 17.2 rule 2).
  ///
  /// Nil, with `body` not run, when the caller is already inside a direct
  /// operation, a deadline is given from a processor's idle context, or the
  /// processor's timer queue is full. A processor's idle context may call
  /// it without a deadline, for work an interrupt brought.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public func direct<R>(
    deadline: UInt64? = nil, tolerance: TimerTolerance? = nil,
    _ body: (inout KernelDirectCPU<Platform>) -> R
  ) -> (R, KernelDirectEnd)? {
    let mask = enter()
    var cpu = Platform.currentCPU()
    let thread = unsafe processor(cpu).pointee.onProcessor
    let record = unsafe Platform.record(of: thread)
    let nested = unsafe processor(cpu).pointee.inDirect
    let known = unsafe record != nil
    guard !nested, thread == 0 || known, thread != 0 || deadline == nil else {
      leave(mask)
      return nil
    }
    var expired = false
    if let deadline, let record = unsafe record {
      var counter = Platform.counterTicks()
      var now = time(at: counter)
      if deadline <= now.monotonic {
        expired = true
      } else {
        // A key can survive here only when an earlier cancellation was
        // refused for absent owner evidence. Remove it once evidence is
        // valid again; never overwrite the exact evidence of a live entry.
        // That cancellation can settle its processor and switch this thread
        // away, so the direct operation starts from the processor and time
        // current when it resumes.
        if let old = unsafe record.pointee.sleepTimer {
          let oldCPU = unsafe record.pointee.sleepCPU
          let cancellation = cancelArmedSleepTimer(old, on: oldCPU, from: cpu)
          guard cancellation != .ownershipRefused else {
            leave(mask)
            return nil
          }
          unsafe record.pointee.sleepTimer = nil
          unsafe record.pointee.sleepDeadline = .max
          cpu = Platform.currentCPU()
          counter = Platform.counterTicks()
          now = time(at: counter)
        }
        if deadline <= now.monotonic {
          expired = true
        } else {
          var slack = tolerance
          if slack == nil,
            let qos = unsafe heart(cpu).pointee.runningEffectiveClass(now: now.monotonic)
          {
            slack = timerTolerance(forSchedulingClass: qos)
          }
          guard let key = Platform.armSleepTimerAndRepair(
            on: cpu, queue: &timers(cpu).pointee,
            deadline: deadline, tolerance: slack ?? .strict, slack: nil, cookie: thread,
            clock: clocks.pointee, counter: counter)
          else {
            leave(mask)
            return nil
          }
          unsafe record.pointee.sleepTimer = key
          unsafe record.pointee.sleepCPU = cpu
          unsafe record.pointee.directWait = true
        }
      }
    }
    if let record = unsafe record { unsafe record.pointee.directEnd = .resumed }
    unsafe processor(cpu).pointee.inDirect = true
    // The body runs with interrupts masked while the scheduler lock is
    // released. That is one continuous per-CPU critical section with the
    // lock windows around it; opening the bracket here keeps the temporary
    // release from ending the section 12.9 measurement.
    guard unsafe processor(cpu).pointee.budget.enter(.perCPU, at: monotonic()) else {
      Platform.fault(.preemptionWindow)
    }
    unlock()
    // Interrupts stay masked: the processor stays on this thread, and only
    // this processor makes its run queue run another.
    var queue = KernelDirectCPU(scheduler: self, cpu: cpu)
    let result = body(&queue)
    if expired, queue.running != thread { Platform.directWaitExpired(thread, on: &queue) }
    _ = lock()
    guard case .stillDisabled = unsafe processor(cpu).pointee.budget.exit(.perCPU, at: monotonic())
    else { Platform.fault(.preemptionWindow) }
    unsafe processor(cpu).pointee.inDirect = false
    // A run queue that names another thread to run was told which by a
    // call or a reply: that is the direct switch, with no selection. One
    // that still runs the caller, or runs none (the caller parked, and a
    // wait may have ended meanwhile), selects.
    let named = unsafe heart(cpu).pointee.running
    if named == thread || named == 0 {
      _ = unsafe heart(cpu).pointee.dispatch(now: monotonic())
    }
    settle(cpu)
    // Running again, perhaps on another processor and much later.
    var end = KernelDirectEnd.resumed
    if let record = unsafe record {
      end = unsafe record.pointee.directEnd
      unsafe record.pointee.directEnd = .resumed
      unsafe record.pointee.directWait = false
      if let armed = unsafe record.pointee.sleepTimer {
        let armedOn = unsafe record.pointee.sleepCPU
        let cancellation = cancelArmedSleepTimer(armed, on: armedOn, from: Platform.currentCPU())
        if cancellation != .ownershipRefused {
          unsafe record.pointee.sleepTimer = nil
        }
      }
    }
    leave(mask)
    return (result, end)
  }

  /// The class a thread was given, as wait propagation counts it: a
  /// deadline thread stands as UserInteractive, the highest class a wait
  /// can lend, because nothing a wait lends can raise it.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func ownClassLocked(_ thread: UInt64) -> UInt8? {
    guard let record = unsafe Platform.record(of: thread) else { return nil }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount,
      let own = unsafe heart(resident).pointee.ownClass(of: thread)
    else { return nil }
    return min(own, SchedClass.interactive)
  }

  /// Have `thread` run at `propagated`, the higher of its own class and
  /// what its waiters lend it, in the run queue that holds it. Another
  /// processor is told; the caller's own is reported through `changedHere`.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func inheritLocked(
    _ thread: UInt64, _ propagated: UInt8, now: UInt64, here cpu: Int, changedHere: inout Bool
  ) -> Bool {
    guard let record = unsafe Platform.record(of: thread) else { return false }
    let resident = unsafe record.pointee.resident
    guard resident >= 0, resident < cpuCount,
      let own = unsafe heart(resident).pointee.ownClass(of: thread)
    else { return false }
    let inheritance = unsafe heart(resident).pointee.inheritClassReportingEffectiveChange(
      thread, propagated > own ? propagated : nil, now: now)
    guard inheritance.applied else { return false }
    // A lent class is one of the frequency governor's inputs only while the
    // lent thread is running. The mutation can leave that thread selected (a
    // propagation owner holds its own lock and cannot switch here), so the
    // effective-class edge itself arms the ordinary bounded pass. A queued or
    // sleeping thread owes none: runnable load or the dispatch that later
    // selects it is the evidence for that phase. Inherited state hidden below
    // the thread's own class is not frequency input either.
    if inheritance.effectiveChanged, unsafe heart(resident).pointee.running == thread {
      noteFrequencyEvidence(on: resident, now: now, from: cpu)
    }
    if resident == cpu { changedHere = true } else { notify(resident, from: cpu) }
    return true
  }

  /// Run `body` on the propagation graph under the scheduler lock (section
  /// 12.2 rule 3), with the scheduler's reading of a thread's own class and
  /// its way to make a thread run at the class its waiters lend it. The
  /// owner of a wait calls `begin` when a thread starts waiting on work
  /// another thread does and `end` when the wait ends, and after either
  /// `forEachPropagationUpdate` from the wait's owner with the two closures.
  ///
  /// Called in any interrupt state, under the owner's lock and inside
  /// `direct`'s body. No thread is switched here: a processor whose run
  /// queue changed selects at its reschedule interrupt, the caller's own at
  /// the end of its direct operation or, outside one, at the thread work
  /// `Platform.requestThreadWork` asks for.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R {
    let mask = Platform.maskInterrupts()
    let cpu = Platform.currentCPU()
    var changedHere = false
    let result = held { now in
      unsafe body(
        &propagation.pointee, { ownClassLocked($0) },
        { inheritLocked($0, $1, now: now, here: cpu, changedHere: &changedHere) })
    }
    if unsafe changedHere && !processor(cpu).pointee.inDirect { Platform.requestThreadWork() }
    Platform.restoreInterrupts(mask)
    return result
  }

  /// A thread's own class changed: the wait it is in carries the new class,
  /// and it and the threads its wait reaches run at what they are now lent.
  /// The caller holds the scheduler lock on `cpu` and settles afterwards.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func classChanged(_ thread: UInt64, here cpu: Int) {
    guard let own = ownClassLocked(thread) else { return }
    unsafe propagation.pointee.reclassify(waiter: thread, to: own)
    waitsChanged(from: thread, here: cpu)
  }

  /// What `thread` is lent changed: it and the threads its wait reaches run
  /// at what they are lent now. The caller holds the scheduler lock on `cpu`
  /// and settles afterwards.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func waitsChanged(from thread: UInt64, here cpu: Int) {
    let now = monotonic()
    var changedHere = false
    unsafe propagation.pointee.forEachPropagationUpdate(
      from: thread, baseClass: { ownClassLocked($0) },
      body: { inheritLocked($0, $1, now: now, here: cpu, changedHere: &changedHere) })
  }
}
