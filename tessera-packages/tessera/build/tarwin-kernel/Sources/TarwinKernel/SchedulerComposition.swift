import KCore
import TarwinSched
import TarwinSchedKernel
import TarwinTime
import TarwinWatchdogEntry

// The composition of `TarwinSchedKernel`'s `KernelScheduler` into the
// kernel image (Tarwin §12, §17.2): the machine boundary of every run
// queue and the platform boundary under the whole scheduler, over the
// architecture primitives of `Arch*.swift`.
//
// Two boundaries, as the scheduler package states them:
//
//   machine   one per run queue. The registers themselves are switched by
//             the platform's `switchThread` once a scheduler operation has
//             chosen the thread, through `archSwitch`: the machine's
//             `save`/`restore` are the ordering of the heart's accounting
//             and event hooks, not a second copy of the frame. Kernel
//             threads execute no user code, so no lazy unit exists for
//             them: the default refusals of the vector hooks are the
//             correct composition until user threads arrive with the
//             process work. What the machine must do here is forward the
//             events to the trace ring (§28.2) and open and close the
//             thread's processor-time run.
//   platform  the machine's counter, interrupt mask, one-shot timers, the
//             register switch, the reschedule interrupt, the scheduler
//             record of every thread and what placement must know of it.
//
// Threads are kernel threads of the machine-wide table in Scheduler.swift.
// A thread's identifier is its slot in that table; zero never names a
// kernel thread, so it is free to be the processor's idle context, as the
// scheduler contract asks. The idle context is not in the table: each
// processor's own idle context storage is what thread zero switches
// through.

// MARK: The run queue's machine boundary

/// One run queue's machine: the ordering contract of the heart, the events
/// forwarded to the processor's trace ring (§28.2) and the processor-time
/// runs of kernel threads. The register switch itself is the platform's,
/// performed by `archSwitch` in `switchThread` once the scheduler operation
/// is complete; `save` and `restore` here track which thread the processor
/// is expected to run so a composition mistake is a named kernel fault
/// instead of a frame restored twice. Kernel threads own their own
/// scheduling context, so `executing` and `charging` never differ in this
/// composition until donated IPC contexts arrive with the channel work.
struct CompositionSchedulerMachine: SchedulerMachine {
  /// The thread `restore` last named and `save` has not closed; zero for
  /// the idle context or no live frame. Written only on this processor.
  var live: UInt64 = 0
  /// Set when the ordering contract is broken; the platform switch turns
  /// it into the kernel fault.
  var consistent = true

  @_semantics("tarwin.context.any")
  init() {}

  @_semantics("tarwin.context.any")
  mutating func save(thread: UInt64) {
    if live != thread { consistent = false }
    live = 0
  }

  @_semantics("tarwin.context.any")
  mutating func restore(thread: UInt64) {
    if live != 0 { consistent = false }
    live = thread
  }

  // Kernel threads execute no user code, so there is no user floating-point
  // or vector state to save for a kernel floating-point bracket. A kernel
  // floating-point user carries its own lane frames when such a user is
  // composed; until then reaching these is a composition mistake, marked
  // inconsistent so the next switch faults rather than continuing on state
  // saved nowhere.
  @_semantics("tarwin.context.any")
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) { consistent = false }

  @_semantics("tarwin.context.any")
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) { consistent = false }

  @_semantics("tarwin.context.any")
  mutating func enterIdle() {
    if live != 0 { consistent = false }
  }

  // Processor-time accounting of kernel threads: every kernel thread owns
  // its scheduling context, so the run that closes is the executing
  // thread's and the run that opens is the incoming thread's. Per-thread
  // kernel CPU-time readout arrives with the object space's thread objects;
  // the runs are the exact boundary at which it will open and close, which
  // is what this ordering records. A mismatch of the executing/charging
  // pair is a composition mistake: kernel threads never donate.
  @_semantics("tarwin.context.any")
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    if executing != charging { consistent = false }
  }

  @_semantics("tarwin.context.any")
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    if executing != charging { consistent = false }
  }

  // Section 28.2 scheduler events, into the processor's trace ring. The
  // ring is per-processor and written in place; the events arrive on the
  // owning processor under the run-queue serialization, which is exactly
  // the ring's writer exclusion. A context switch is also the lockup
  // detector's heartbeat (§30.2 item 2): the decision it completes is the
  // scheduling pass the detector watches for.
  @_semantics("tarwin.context.any")
  mutating func schedulerEvent(_ event: SchedulerEvent) {
    switch event {
    case .contextSwitch(_, let from, _, let to, _, _):
      traceContextSwitch(previous: from, next: to)
      tarwinWatchdogNoteScheduled(UInt32(currentProcessorIndex()), schedulerMonotonicNow())
    case .wakeUp(_, let thread, _):
      // The waker is not part of the scheduler's event; the ring entry
      // names no waker rather than a wrong one.
      traceWakeUp(thread: thread, waker: 0)
    case .migration:
      // No trace event of section 28.2 names a migration; the wake and the
      // switch that carry the thread are already events of their own.
      break
    }
  }
}

// MARK: The platform boundary

/// What the composition's `KernelScheduler` stands on: the architecture's
/// counter, interrupt mask, one-shot timer, register switch and reschedule
/// interrupt, and the machine-wide kernel thread table.
enum CompositionSchedulerPlatform {
  // The clock the scheduler stage established, valid once the scheduler
  // exists. Scheduler operations only happen after that point.
  // Invariant: `clockStorage` is the carve address the stage initialized
  // the clock at; it is written only while every processor is stopped, as
  // the scheduler's compose contract asks, and never freed.
  @_semantics("tarwin.context.any")
  static func clocks() -> UnsafePointer<SystemClocks>? {
    guard let machine = kernelScheduler() else { return nil }
    return unsafe UnsafePointer(
      UnsafeMutablePointer<SystemClocks>(bitPattern: UInt(machine.pointee.clockStorage)))
  }

  /// The scheduler value the stage composed.
  // Invariant: `composed` is the carve address the stage initialized the
  // scheduler value at, which nothing moves or frees while the kernel runs.
  @_semantics("tarwin.context.any")
  static func scheduler() -> KernelScheduler<CompositionSchedulerPlatform>? {
    guard let machine = kernelScheduler(), machine.pointee.composed != 0 else { return nil }
    return unsafe UnsafeMutablePointer<KernelScheduler<CompositionSchedulerPlatform>>(
      bitPattern: UInt(machine.pointee.composed))?.pointee
  }
}

extension CompositionSchedulerPlatform: KernelSchedulerPlatform {
  typealias Machine = CompositionSchedulerMachine

  @_semantics("tarwin.context.any")
  static func counterTicks() -> UInt64 { archCounter() }

  @_semantics("tarwin.context.any")
  static func maskInterrupts() -> UInt64 { archMaskInterrupts() }

  @_semantics("tarwin.context.any")
  static func restoreInterrupts(_ state: UInt64) { archRestoreInterrupts(state) }

  @_semantics("tarwin.context.any")
  static func enableInterrupts() { archUnmaskInterrupts() }

  @_semantics("tarwin.context.any")
  static func currentCPU() -> Int { currentProcessorIndex() }

  /// Program this processor's one-shot timer for a Monotonic time, or turn
  /// it off. The architecture's comparator is in counter units; the clock
  /// converts, and a time it cannot represent refuses the operation rather
  /// than programming a wrong one.
  @_semantics("tarwin.context.any")
  static func setDeadline(_ monotonic: UInt64?) -> Bool {
    guard let monotonic else { return archSetTimer(nil) }
    guard let clock = clocks() else { return false }
    let now = archCounter()
    // Invariant: the clock pointer is the compose contract's, as the
    // accessor's invariant states.
    guard let target = unsafe clock.pointee.compareValue(forMonotonic: monotonic, counter: now)
    else { return false }
    return archSetTimer(target)
  }

  /// Switch this processor's registers, the scheduler lock held across the
  /// switch: the thread that resumes releases it. Thread zero is the
  /// processor's idle context; anything else is a live slot of the thread
  /// table. The run queue's machine must have been told the same thread:
  /// a switch the machine does not expect is a kernel fault, never a frame
  /// restored over a live one.
  // Invariant: the idle context storage and the table slots are placed
  // before the processor first switches and never freed while the kernel
  // runs, so every storage address the switch names is valid memory.
  @_semantics("tarwin.context.any")
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {
    guard let scheduler = scheduler(),
      scheduler.withRunQueue(cpu, { $0.machine.consistent }) == true
    else { schedulerFault(31) }
    guard let save = contextStorageOf(from), let restore = contextStorageOf(to)
    else { schedulerFault(32) }
    if to != 0 {
      // Invariant: the slot is the live table slot of the thread the
      // scheduler named, whose stack top field is written before the
      // thread first runs and never moved.
      guard let slot = kernelThreadSlot(to),
        archPublishThreadStackTop(unsafe slot.pointee.stackTop)
      else { schedulerFault(33) }
    }
    archSwitch(save: save, restore: restore)
  }

  // Invariant: thread zero names the processor's own idle context storage,
  // which the processors stage placed before the processor started; any
  // other thread is a live slot whose context the table holds, both never
  // freed while the kernel runs.
  @_semantics("tarwin.context.any")
  private static func contextStorageOf(_ thread: UInt64) -> UInt64? {
    if thread == 0 {
      guard let scheduler = processorScheduler() else { return nil }
      // Invariant: the processor's own scheduling state is the carve's,
      // read on that processor.
      let context = unsafe scheduler.pointee.idleContext
      return context == 0 ? nil : context
    }
    guard let slot = kernelThreadSlot(thread) else { return nil }
    // Invariant: as the function header states.
    let context = unsafe slot.pointee.context
    return context == 0 ? nil : context
  }

  @_semantics("tarwin.context.any")
  static func sendReschedule(to cpu: Int) -> Bool { archRequestReschedule(cpu) }

  @_semantics("tarwin.context.any")
  static func spinHint() { archSpinHint() }

  /// The idle wait, with the lockup detector told (§30.2, PN-015): a
  /// processor whose timer is off neither schedules nor takes interrupts
  /// by design, which is the exemption the detector is given, not a stall.
  /// The wait itself is the architecture's shallowest state until the
  /// firmware model's idle states are composed.
  @_semantics("tarwin.context.any")
  static func waitForInterrupt() {
    guard let state = processorScheduler() else {
      archWaitForInterrupt()
      return
    }
    let cpu = currentProcessorIndex()
    let disarmed = scheduler()?.processorCounts(cpu)?.programmedDeadline == nil
    // Invariant: the processor's scheduling state is written only by
    // this processor, and this wait runs on it.
    let notified = unsafe state.pointee.idleNotified
    if disarmed && !notified {
      tarwinWatchdogCPUEnterIdle(UInt32(cpu))
      unsafe state.pointee.idleNotified = true
    }
    archWaitForInterrupt()
    if unsafe state.pointee.idleNotified {
      tarwinWatchdogCPUExitIdle(UInt32(cpu), schedulerMonotonicNow())
      unsafe state.pointee.idleNotified = false
    }
  }

  /// Thread work is how this processor leaves a thread its run queue no
  /// longer has running: the architecture's own request, which the trap
  /// exit takes on the interrupted thread's stack, rather than a
  /// reschedule interrupt the processor would have to be interruptible
  /// for.
  @_semantics("tarwin.context.any")
  static func requestThreadWork() { archRequestThreadWork() }

  // Invariant: the table is the scheduler stage's, never moved or freed,
  // and a thread's slot is live exactly while the run queues may hold the
  // thread.
  @_semantics("tarwin.context.any")
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard let slot = kernelThreadSlot(thread) else { return nil }
    // Invariant: the record is in place in the live slot for the thread's
    // whole life in the run queues, as the platform contract asks.
    return unsafe UnsafeMutablePointer(&slot.pointee.record)
  }

  /// What placement knows of a kernel thread: one job for the whole
  /// kernel, capped at every processor the machine has, so no kernel
  /// thread is ever admission-refused or kept off a processor for a
  /// reservation; no feature a thread requires beyond the machine-wide
  /// ones, and no energy demand a kernel thread answers for. Kernel work
  /// is entitled: it is what the machine exists to run.
  @_semantics("tarwin.context.any")
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    // Invariant: the machine state is the carve's, never moved or freed.
    let cpus = kernelScheduler().map { unsafe $0.pointee.count } ?? 1
    return SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: UInt64(cpus) &* 1_000_000_000, entitled: true)
  }

  @_semantics("tarwin.context.any")
  static func fault(_ fault: KernelSchedulerFault) -> Never {
    schedulerFault(0x40 &+ UInt64(fault.rawValue))
  }
}
