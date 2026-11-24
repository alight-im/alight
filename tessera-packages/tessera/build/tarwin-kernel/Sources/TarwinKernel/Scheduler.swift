import TarwinBoot
import TarwinBootstrap
import TarwinImage
import TarwinMM
import TarwinPanic
import TarwinPanicEntry
import TarwinSched
import TarwinTime
import TarwinTrace

// The scheduler stage of the bootstrap (Tarwin §6.7, §12.9, §17).
//
// The memory stage leaves the boot processor on one thread with interrupts
// masked. This stage gives the processor its run queue (`BootCPU`), its
// clock and its local timer, and turns that first thread into the
// processor's idle thread:
//
//   clock      the architecture's counter and its stated rate. A machine
//              that does not state the rate is refused: nothing may guess
//              how long a slice is.
//   timer      the processor's own comparator, programmed in counter units
//              from the run queue's decision and disarmed while only the
//              idle thread is left (§12.7).
//   threads    each kernel thread has a guarded stack in the randomized
//              kernel-stacks range and a machine context on frames from the
//              page allocator.
//   preemption the timer interrupt runs on the processor's exception stack,
//              where nothing may switch threads; it asks for thread work,
//              which the trap exit runs on the interrupted thread's own
//              stack, and the switch happens there (§12.9).
//
// The run queue and everything here belong to the boot processor and are
// touched only with its interrupts masked.

/// Kernel threads this stage has storage for, the idle thread included.
let kernelThreadLimit = 8

/// The boot processor's scheduling state, in memory the memory stage carved.
struct KernelScheduler {
  /// The run queue. Thread 0 is the idle thread.
  let queue: UnsafeMutablePointer<BootCPU>
  var clock: SystemClocks
  /// Machine context and kernel stack top of each thread, by run-queue
  /// identifier; zero where no thread exists.
  var contexts = InlineArray<8, UInt64>(repeating: 0)
  var stackTops = InlineArray<8, UInt64>(repeating: 0)
  /// Thread switches and timer interrupts since the stage began.
  /// The thread the processor is running, by run-queue identifier.
  var current = 0
  /// Boot-clock time at which each sleeping thread is made ready again;
  /// zero where the thread has no timed sleep. `sleepers` counts the nonzero
  /// ones, so a reschedule with none of them reads no clock.
  var wakeAt = InlineArray<8, UInt64>(repeating: 0)
  var sleepers = 0
  var switches: UInt64 = 0
  var timerInterrupts: UInt64 = 0
  /// Loop counts of the two threads of the preemption probe.
  var progress: (UInt64, UInt64) = (0, 0)
  var observed: (UInt64, UInt64) = (0, 0)
}

/// The boot processor's run queue. The queue is some 20 KiB and a kernel
/// stack is 24 or 32 (§8.3), so it must be built where it lives (TS-107).
/// A global's initializer is given the global's own address to fill;
/// `pointer.initialize(to: BootCPU())` builds the value in the caller's
/// frame and copies it out.
nonisolated(unsafe) private var bootQueue = BootCPU()

/// Storage the scheduler stage needs, for the metadata carve.
func schedulerStorageBytes() -> UInt64 {
  UInt64(MemoryLayout<KernelScheduler>.stride + MemoryLayout<KernelScheduler>.alignment)
}

func bootRecord() -> UnsafeMutablePointer<BootRecord>? {
  UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record))
}

private func kernelScheduler() -> UnsafeMutablePointer<KernelScheduler>? {
  guard let record = bootRecord() else { return nil }
  return UnsafeMutablePointer<KernelScheduler>(bitPattern: UInt(record.pointee.scheduler))
}

/// Monotonic now, for the log and trace sites (§28.1, §28.2); zero before
/// the scheduler stage has its clock.
func schedulerMonotonicNow() -> UInt64 {
  guard let scheduler = kernelScheduler() else { return 0 }
  return scheduler.pointee.clock.read(counter: archCounter())?.monotonic ?? 0
}

/// A scheduling decision that cannot be carried out is a kernel fault.
@inline(never)
func schedulerFault(_ site: UInt64) -> Never {
  tarwinPanic(.assertion(cpu: 0, pc: 0, site: site))
  archHalt()
}

/// Stack-table owner of run-queue thread `id`. The first thread was placed
/// as owner 1 before it became the idle thread, so owners run one ahead.
private func stackOwner(_ id: Int) -> KernelStackOwner { .thread(UInt64(id) + 1) }

/// The kernel's translation tables after the bootstrap: the image's pool as
/// the bootstrap left it, continuing in frames from the page allocator.
func withKernelTables<R>(
  _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout,
  _ body: (inout KernelBootTables<ArchTables>) -> R
) -> R? {
  let storage = bootStorage()
  let info = record.pointee.info
  let toPhysical = info.kernelPhysical &- info.kernelVirtual
  guard let pool = UnsafeMutableRawPointer(bitPattern: UInt(storage.tables)),
    var tables = KernelBootTables(
      encoding: ArchTables(),
      adopting: UnsafeMutableRawBufferPointer(
        start: pool, count: Int(storage.tablesEnd - storage.tables)),
      physical: storage.tables &+ toPhysical, usedPages: record.pointee.usedTablePages),
    tables.reachFrames(
      directMapBase: layout.directMapBase, physicalBytes: layout.directMapBytes)
  else { return nil }
  let result = body(&tables)
  record.pointee.usedTablePages = tables.usedPages
  return result
}

/// Zeroed, page-aligned storage for one machine context, through the direct
/// map, on frames the page allocator never gets back while the thread lives.
private func contextStorage(
  _ memory: UnsafeMutablePointer<KernelMemory>, layout: KernelStartupLayout
) -> UInt64? {
  let page = layout.architecture.pageBytes
  guard let bytes = archContextBytes(), bytes != 0, archContextAlignment <= page else { return nil }
  var order: UInt8 = 0
  while page << UInt64(order) < bytes {
    order += 1
    guard order < 10 else { return nil }
  }
  let frames = memory.pointee.frames.allocate(cpu: 0, order: order)
  guard frames.ok, let alias = layout.directMapAddress(physical: frames.address),
    let zero = UnsafeMutableRawPointer(bitPattern: UInt(alias))
  else { return nil }
  zero.initializeMemory(as: UInt8.self, repeating: 0, count: Int(page << UInt64(order)))
  return alias
}

/// Create kernel thread `id`: a guarded stack with its shadow-stack storage
/// in the kernel-stacks range and a machine context that starts at `entry`
/// with interrupts masked. The thread exists but is not runnable until the
/// run queue is told of it. Interrupts are masked by the caller.
func createKernelThread(id: Int, entry: UInt64, argument: UInt64) -> Bool {
  guard let record = bootRecord(), let layout = record.pointee.layout,
    let scheduler = kernelScheduler(),
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    id > 0, id < kernelThreadLimit, scheduler.pointee.contexts[id] == 0, entry != 0
  else { return false }
  let page = layout.architecture.pageBytes
  let base = memory.pointee.nextStackBase
  let limit = layout.base(.kernelStacks) + layout.bytes(.kernelStacks)
  guard
    let extent = memory.pointee.stacks.install(owner: stackOwner(id), base: base, shadowBytes: page),
    extent.totalBytes <= limit - base
  else { return false }
  memory.pointee.nextStackBase = base + extent.totalBytes
  let mapped = withKernelTables(record, layout: layout) { tables in
    mapFreshFrames(
      memory, tables: &tables, root: record.pointee.root, layout: layout,
      virtual: extent.dataBase, bytes: extent.dataBytes)
      && mapFreshFrames(
        memory, tables: &tables, root: record.pointee.root, layout: layout,
        virtual: extent.shadowBase, bytes: extent.shadowBytes)
  }
  guard mapped == true, let context = contextStorage(memory, layout: layout),
    archInitializeContext(
      context, stackTop: extent.shadowBase, entry: entry, argument: argument,
      shadowBase: extent.shadowBase, shadowEnd: extent.shadowBase + extent.shadowBytes)
  else { return false }
  scheduler.pointee.contexts[id] = context
  scheduler.pointee.stackTops[id] = extent.shadowBase
  return true
}

/// Give the run queue `event`, make every thread whose timed sleep has
/// ended ready, program the timer with the decision and the earliest sleep
/// still pending, and switch to the thread selected. Interrupts are masked
/// by the caller and stay masked across the switch; the call returns when
/// this thread next runs. False when the run queue refuses the event:
/// nothing was switched.
func reschedule(_ event: BootCPU.Event) -> Bool {
  guard let scheduler = kernelScheduler() else { return false }
  let counter = archCounter()
  // The event first: `sleepRunning` is about the thread that is running
  // now, which a wake below may replace in the run queue's own view.
  guard var decision = scheduler.pointee.queue.pointee.service(event, counter: counter)
  else { return false }
  var timers = TimerWakePlan.none
  if scheduler.pointee.sleepers != 0 {
    guard let now = scheduler.pointee.clock.read(counter: counter) else { schedulerFault(10) }
    for id in 1..<kernelThreadLimit {
      let due = scheduler.pointee.wakeAt[id]
      guard due != 0 else { continue }
      guard due <= now.boot else {
        timers = timers.including(.atBoot(due))
        continue
      }
      scheduler.pointee.wakeAt[id] = 0
      scheduler.pointee.sleepers -= 1
      guard
        let woken = scheduler.pointee.queue.pointee.service(
          .wake(context: UInt64(id)), counter: counter)
      else { schedulerFault(11) }
      decision = woken
    }
  }
  guard
    decision.programDeadline(
      timers: timers, clock: scheduler.pointee.clock, counter: decision.counter,
      set: { archSetTimer($0) })
  else { schedulerFault(1) }
  // The thread to leave is the one the processor runs, whatever the run
  // queue selected between the event and the last wake.
  let previous = scheduler.pointee.current
  guard decision.next < UInt64(kernelThreadLimit) else { schedulerFault(2) }
  let next = Int(decision.next)
  guard next != previous else { return true }
  let from = scheduler.pointee.contexts[previous]
  let to = scheduler.pointee.contexts[next]
  guard from != 0, to != 0, archPublishThreadStackTop(scheduler.pointee.stackTops[next])
  else { schedulerFault(3) }
  scheduler.pointee.current = next
  scheduler.pointee.switches &+= 1
  traceContextSwitch(previous: decision.previous, next: decision.next)
  archSwitch(save: from, restore: to)
  return true
}

/// Sleep the running thread for at least `nanoseconds` of the boot clock.
/// Called with interrupts masked; returns, still masked, once the thread
/// runs again.
func sleepRunningThread(nanoseconds: UInt64) {
  guard let scheduler = kernelScheduler() else { schedulerFault(12) }
  let id = scheduler.pointee.current
  guard id > 0, scheduler.pointee.wakeAt[id] == 0,
    let now = scheduler.pointee.clock.read(counter: archCounter()),
    now.boot < UInt64.max - nanoseconds
  else { schedulerFault(13) }
  // Never zero: zero means the thread has no timed sleep.
  scheduler.pointee.wakeAt[id] = max(now.boot + nanoseconds, 1)
  scheduler.pointee.sleepers += 1
  guard reschedule(.sleepRunning) else { schedulerFault(14) }
}

/// Sleep the running thread until `wakeKernelThread` names it. Called with
/// interrupts masked; returns, still masked, once the thread runs again.
func sleepRunningThread() {
  guard reschedule(.sleepRunning) else { schedulerFault(15) }
}

/// Make thread `id`, asleep without a deadline, ready. Called with
/// interrupts masked; the woken thread may run before the call returns.
func wakeKernelThread(_ id: Int) {
  guard reschedule(.wake(context: UInt64(id))) else { schedulerFault(16) }
}

/// The local timer fired (on the exception stack, interrupts masked). The
/// comparator is silenced and the decision is left to thread work, which
/// runs on the interrupted thread's stack where a switch is allowed.
/// `number` is the interrupt as the architecture numbers it.
func timerInterrupt(number: UInt64) {
  traceInterrupt(number: number, .entry)
  guard let scheduler = kernelScheduler(), archSetTimer(nil) else { schedulerFault(4) }
  scheduler.pointee.timerInterrupts &+= 1
  archRequestThreadWork()
  traceInterrupt(number: number, .exit)
}

/// Thread work the trap exit runs on the interrupted thread's own stack
/// with interrupts masked: the reschedule an interrupt made due.
func runThreadWork() {
  guard archTakeThreadWork() else { return }
  guard kernelScheduler() != nil else { return }
  guard reschedule(.poll) else { schedulerFault(5) }
}

private typealias ThreadEntry = @convention(c) (UInt64) -> Void

private func address(_ entry: ThreadEntry) -> UInt64 {
  UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
}

/// Run-queue identifiers of the threads this stage creates.
private let startupThreadID = 1
let heapQuarantineThreadID = 2
private let probeThreadID = 3

/// The one entry every kernel thread of this stage is created with; the
/// argument says which thread it is. One entry, so the stack-depth check
/// (stack-depth-<arch>.annotations) charges every thread's deepest path
/// whichever build variant made the image.
private let threadEntry: ThreadEntry = { thread in
  #if TARWIN_KERNEL_PREEMPT_PROBE
    if thread == UInt64(probeThreadID) {
      archUnmaskInterrupts()
      preemptionProbe(slot: 1)
      sleepForever()
    }
  #endif
  if thread == UInt64(heapQuarantineThreadID) { heapQuarantineThread() }
  kernelStartupThread()
}

/// A thread with nothing left to do leaves the run queue's ready set.
private func sleepForever() -> Never {
  while true {
    let token = archMaskInterrupts()
    guard reschedule(.sleepRunning) else { schedulerFault(6) }
    archRestoreInterrupts(token)
  }
}

/// Establish the boot processor's clock, timer and run queue, start the
/// startup thread and become the idle thread. Called by the first thread
/// with interrupts masked. Returns only to refuse the boot.
func startScheduler(_ record: UnsafeMutablePointer<BootRecord>) {
  guard let layout = record.pointee.layout,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    let scheduler = UnsafeMutablePointer<KernelScheduler>(
      bitPattern: UInt(memory.pointee.schedulerState))
  else { return }
  let frequency = archCounterFrequency(info: record.pointee.info, layout: layout)
  let started = archCounter()
  guard frequency != 0, let clock = SystemClocks(frequency: frequency, counter: started) else {
    return
  }
  // The one place that names the global: its initializer runs here, and
  // every later use goes through this address, which a global keeps.
  let queue = withUnsafeMutablePointer(to: &bootQueue) { $0 }
  scheduler.initialize(to: KernelScheduler(queue: queue, clock: clock))
  record.pointee.scheduler = UInt64(UInt(bitPattern: scheduler))
  // The log and trace rings (Observation.swift): their timestamps are this
  // clock's, so they start here.
  guard startObservation(record, memory: memory, layout: layout) else { return }
  kernelLog(.boot, .info, "log and trace rings established")

  // The idle thread is this one. Its context is filled in by the first
  // switch away from it; the storage is made a context of this machine so
  // the switch accepts it.
  guard let idle = contextStorage(memory, layout: layout),
    archInitializeContext(
      idle, stackTop: memory.pointee.firstStackTop, entry: address(threadEntry), argument: 0,
      shadowBase: memory.pointee.firstShadowBase, shadowEnd: memory.pointee.firstShadowEnd)
  else { return }
  scheduler.pointee.contexts[0] = idle
  scheduler.pointee.stackTops[0] = memory.pointee.firstStackTop

  guard archStartTimer(info: record.pointee.info, layout: layout),
    createKernelThread(
      id: startupThreadID, entry: address(threadEntry), argument: UInt64(startupThreadID)),
    queue.pointee.start(
      counter: started, frequency: frequency, initialContext: UInt64(startupThreadID))
  else { return }
  guard reschedule(.poll) else { return }
  kernelLog(.sched, .info, "boot processor idle thread")
  // The idle thread (§12.7): every wake-up is an interrupt, and an
  // interrupt that makes a thread ready switches to it at the trap exit,
  // before this loop runs again.
  archUnmaskInterrupts()
  while true { archWaitForInterrupt() }
}

/// What the kernel starts once it can schedule: the kernel heap and the
/// thread that owns its quarantine (HeapStage.swift). Nothing beyond the
/// heap is composed yet, so the thread then publishes the stage and sleeps.
private func kernelStartupThread() -> Never {
  archUnmaskInterrupts()
  guard let record = bootRecord() else { schedulerFault(7) }
  publishBootStage(record, .scheduled)
  kernelLog(.sched, .info, "startup thread scheduled")
  // A kernel that cannot establish its heap, or whose heap does not behave
  // as section 14 states, does not go on.
  let token = archMaskInterrupts()
  guard establishKernelHeap(record),
    createKernelThread(
      id: heapQuarantineThreadID, entry: address(threadEntry),
      argument: UInt64(heapQuarantineThreadID)),
    reschedule(.add(context: UInt64(heapQuarantineThreadID), qos: SchedClass.normal))
  else { schedulerFault(17) }
  archRestoreInterrupts(token)
  guard kernelHeapBehaves() else { schedulerFault(18) }
  publishBootStage(record, .heap)
  #if TARWIN_KERNEL_PREEMPT_PROBE
    // Conformance build only (boot-check.sh preempt): two threads that
    // never yield. Each can observe the other's progress only if the timer
    // takes the processor away from it.
    let probeToken = archMaskInterrupts()
    guard createKernelThread(
        id: probeThreadID, entry: address(threadEntry), argument: UInt64(probeThreadID)),
      reschedule(.add(context: UInt64(probeThreadID), qos: SchedClass.normal))
    else { schedulerFault(8) }
    archRestoreInterrupts(probeToken)
    preemptionProbe(slot: 0)
    publishBootStage(record, .preempted)
    kernelLog(.sched, .info, "preemption probe finished")
    #if TARWIN_KERNEL_OBSERVE_PROBE
      // Conformance build only (boot-check.sh observe): with the log and
      // both trace classes written by the probe above, fault as the
      // fault-probe build does, unless the previous kernel left a panic
      // record. The boot after the reset reads that record's tails.
      if !previousPanicRecorded(),
        let guardPage = UnsafeMutablePointer<UInt8>(
          bitPattern: UInt(record.pointee.panic.stacks.4 - 1))
      {
        guardPage.pointee = 1
      }
    #endif
  #endif
  sleepForever()
}

/// Times each probe thread must find the other one's count moved.
private let probeRounds: UInt64 = 8

/// Count without yielding until the other probe thread's count has been
/// seen to move `probeRounds` times, and it has seen the same of this one.
@inline(never)
private func preemptionProbe(slot: Int) {
  guard let scheduler = kernelScheduler() else { schedulerFault(9) }
  var last: UInt64 = 0
  while true {
    // The counter read is a call the optimizer cannot see through, so the
    // other thread's stores are read again on every turn.
    _ = archCounter()
    let mine = slot == 0 ? scheduler.pointee.observed.0 : scheduler.pointee.observed.1
    let theirs = slot == 0 ? scheduler.pointee.observed.1 : scheduler.pointee.observed.0
    if mine >= probeRounds && theirs >= probeRounds && scheduler.pointee.timerInterrupts != 0 {
      return
    }
    let other = slot == 0 ? scheduler.pointee.progress.1 : scheduler.pointee.progress.0
    if slot == 0 {
      scheduler.pointee.progress.0 &+= 1
      if other != last { scheduler.pointee.observed.0 &+= 1 }
    } else {
      scheduler.pointee.progress.1 &+= 1
      if other != last { scheduler.pointee.observed.1 &+= 1 }
    }
    last = other
  }
}
