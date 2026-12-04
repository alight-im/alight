import KCore
import TarwinBoot
import TarwinBootstrap
import TarwinImage
import TarwinMM
import TarwinPanic
import TarwinPanicEntry
import TarwinSched
import TarwinTime
import TarwinTrace
import TarwinWatchdogEntry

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
//
// Every processor has its own run queue, timer, idle thread and threads
// (`ProcessorScheduler`), touched only by that processor with its
// interrupts masked. A thread stays on the processor whose queue holds it.
// Two things cross processors: the boot processor creates every thread
// (stacks, contexts and mappings come from the memory authorities, which
// its threads alone use) before the owning processor is told of it, and any
// processor may wake another's thread, by a bit in that processor's
// `pendingWake` and a reschedule interrupt (§18.3). The clock is the
// machine's, read by all and written by none after the stage starts.

/// Kernel threads each processor has storage for, its idle thread included.
let kernelThreadLimit = 8

/// The machine's scheduling state, in memory the memory stage carved.
struct KernelScheduler: ~Copyable {
  var clock: SystemClocks
  /// The counter's rate, for the run queues started after the first.
  let frequency: UInt64
  /// One per enumerated processor, by processor index.
  let processors: UnsafeMutablePointer<ProcessorScheduler>
  let count: Int
  /// Nonzero while a thread is asking every processor to run a routine
  /// (RemoteCalls.swift): one such request is in flight at a time.
  let remoteSender = KernelAtomicUInt32(0)

  init(
    clock: SystemClocks, frequency: UInt64, processors: UnsafeMutablePointer<ProcessorScheduler>,
    count: Int
  ) {
    self.clock = clock
    self.frequency = frequency
    self.processors = processors
    self.count = count
  }
}

/// One processor's scheduling state.
struct ProcessorScheduler: ~Copyable {
  /// The run queue. Thread 0 is the idle thread.
  let queue: UnsafeMutablePointer<BootCPU>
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
  /// Threads of this processor another processor wants made ready, one bit
  /// per run-queue identifier. Set by any processor, taken by this one.
  let pendingWake = KernelAtomicUInt64(0)
  /// Nonzero once a thread the run queue chose has run on this processor;
  /// with the preemption probe, 2 once its probe has finished. Written by
  /// this processor, read by the boot processor.
  let reported = KernelAtomicUInt64(0)
  /// Nonzero once this processor has published its own feature words in
  /// `KernelProcessorTable`. The release/acquire pair orders those words.
  let featureEvidence = KernelAtomicUInt64(0)
  /// Nonzero once memory tagging is enabled on this processor. Written by
  /// the processor itself in the remote activation call.
  let memoryTaggingEnabled = KernelAtomicUInt64(0)
  /// The routines other processors asked this one to run (§18.3), drained
  /// by its remote-call interrupt.
  let remoteCalls = KernelRemoteCallQueue()
  /// The request the one sender in flight posts to this processor.
  var outgoing = KernelRemoteCall()
  /// Nonzero once this processor takes the remote-call interrupt. Written
  /// by this processor, once, with its interrupts masked.
  let answersRemoteCalls = KernelAtomicUInt32(0)
  /// This processor is idle with its tick stopped and the lockup detector
  /// has been told (§30.2, PN-015): a processor that neither schedules nor
  /// takes interrupts by design is not a stalled one. Written only by this
  /// processor, with its interrupts masked.
  var idleNotified = false
  /// Shootdown-probe build only: the address the processor's first thread
  /// is to read, and what it read there with bit 8 set.
  let probeAddress = KernelAtomicUInt64(0)
  let probeSeen = KernelAtomicUInt64(0)

  init(queue: UnsafeMutablePointer<BootCPU>) { self.queue = queue }
}

/// A run queue as its initializer leaves it. The queue is some 20 KiB and a
/// kernel stack is 24 or 32 (§8.3), so it must be built where it lives
/// (TS-107): a global's initializer is given the global's own address to
/// fill, while `pointer.initialize(to: BootCPU())` builds the value in the
/// caller's frame and copies it out. Each processor's queue is this one's
/// bytes: the kernel profile has no allocation, so a queue that was never
/// started refers to nothing outside itself and its bytes are a new queue.
/// This one is never started.
nonisolated(unsafe) private var pristineQueue = BootCPU()

private func aligned(_ value: UInt64, to alignment: Int) -> UInt64 {
  (value + UInt64(alignment) - 1) & ~(UInt64(alignment) - 1)
}

/// Storage the scheduler stage needs for `processors`, for the metadata
/// carve: the machine's state, then each processor's, then the run queues.
func schedulerStorageBytes(processors: Int) -> UInt64 {
  let count = UInt64(max(processors, 1))
  var bytes = UInt64(MemoryLayout<KernelScheduler>.stride)
  bytes = aligned(bytes, to: MemoryLayout<ProcessorScheduler>.alignment)
    + count * UInt64(MemoryLayout<ProcessorScheduler>.stride)
  bytes = aligned(bytes, to: MemoryLayout<BootCPU>.alignment)
    + count * UInt64(MemoryLayout<BootCPU>.stride)
  return bytes
    + UInt64(
      MemoryLayout<KernelScheduler>.alignment + MemoryLayout<ProcessorScheduler>.alignment
        + MemoryLayout<BootCPU>.alignment)
}

@_semantics("tarwin.context.any")
func bootRecord() -> UnsafeMutablePointer<BootRecord>? {
  UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record))
}

@_semantics("tarwin.context.any")
func kernelScheduler() -> UnsafeMutablePointer<KernelScheduler>? {
  guard let record = bootRecord() else { return nil }
  return UnsafeMutablePointer<KernelScheduler>(bitPattern: UInt(record.pointee.scheduler))
}

/// Monotonic now, for the log and trace sites (§28.1, §28.2); zero before
/// the scheduler stage has its clock.
@_semantics("tarwin.context.any")
func schedulerMonotonicNow() -> UInt64 {
  guard let scheduler = kernelScheduler() else { return 0 }
  return scheduler.pointee.clock.read(counter: archCounter())?.monotonic ?? 0
}

/// The scheduling state of the processor running this code. Called with
/// interrupts masked, so the thread is still on that processor when the
/// state is used.
@_semantics("tarwin.context.any")
func processorScheduler() -> UnsafeMutablePointer<ProcessorScheduler>? {
  guard let scheduler = kernelScheduler() else { return nil }
  let index = currentProcessorIndex()
  guard index < scheduler.pointee.count else { return nil }
  return scheduler.pointee.processors + index
}

/// A scheduling decision that cannot be carried out is a kernel fault.
@_semantics("tarwin.context.any")
@inline(never)
func schedulerFault(_ site: UInt64) -> Never {
  tarwinPanic(.assertion(cpu: UInt32(currentProcessorIndex()), pc: 0, site: site))
  archHalt()
}

/// Stack-table owner of run-queue thread `id` of `processor`. The first
/// thread was placed as owner 1 before it became the boot processor's idle
/// thread, so that processor's owners run one ahead; the idle stacks of the
/// others follow (Processors.swift), and their threads come after those.
private func stackOwner(processor: Int, _ id: Int) -> KernelStackOwner {
  if processor == 0 { return .thread(UInt64(id) + 1) }
  return .thread(
    UInt64(kernelThreadLimit) + 1 + UInt64(composedProcessorLimit)
      + UInt64(processor) * UInt64(kernelThreadLimit) + UInt64(id))
}

/// The kernel's translation tables after the bootstrap, with a caller's
/// leaf encoding: the image's pool as the bootstrap left it, continuing in
/// frames from the page allocator. Different encodings may write through
/// the same walk because table entries and the interpretation of a child
/// are the architecture's ordinary ones; only the leaf a mapping installs
/// differs (device registers, shadow-stack memory, tagged heap backing).
func withKernelTableEncoding<Encoding: KernelTableEncoding, R>(
  _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout,
  encoding: Encoding,
  _ body: (inout KernelBootTables<Encoding>) -> R
) -> R? {
  let storage = bootStorage()
  let info = record.pointee.info
  let toPhysical = info.kernelPhysical &- info.kernelVirtual
  guard let pool = UnsafeMutableRawPointer(bitPattern: UInt(storage.tables)),
    var tables = KernelBootTables(
      encoding: encoding,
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

/// The kernel's translation tables after the bootstrap: the image's pool as
/// the bootstrap left it, continuing in frames from the page allocator.
func withKernelTables<R>(
  _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout,
  tagHeapData: Bool = false,
  _ body: (inout KernelBootTables<ArchTables>) -> R
) -> R? {
  #if arch(arm64)
    let encoding = ArchTables(tagHeapData: tagHeapData)
  #else
    let encoding = ArchTables()
  #endif
  return withKernelTableEncoding(record, layout: layout, encoding: encoding, body)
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

/// Create kernel thread `id` of `processor`: a guarded stack with its
/// shadow-stack storage in the kernel-stacks range and a machine context
/// that starts at `entry` with interrupts masked. The thread exists but is
/// not runnable until that processor's run queue is told of it. Called on
/// the boot processor with interrupts masked; when `processor` is another,
/// it has not been started or does not know the identifier yet.
func createKernelThread(processor: Int = 0, id: Int, entry: UInt64, argument: UInt64) -> Bool {
  guard let record = bootRecord(), let layout = record.pointee.layout,
    let machine = kernelScheduler(), currentProcessorIndex() == 0,
    processor >= 0, processor < machine.pointee.count,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    id > 0, id < kernelThreadLimit, entry != 0
  else { return false }
  let scheduler = machine.pointee.processors + processor
  guard scheduler.pointee.contexts[id] == 0 else { return false }
  let page = layout.architecture.pageBytes
  let base = memory.pointee.nextStackBase
  let limit = layout.base(.kernelStacks) + layout.bytes(.kernelStacks)
  guard
    let extent = memory.pointee.stacks.install(
      owner: stackOwner(processor: processor, id), base: base, shadowBytes: page),
    extent.totalBytes <= limit - base
  else { return false }
  memory.pointee.nextStackBase = base + extent.totalBytes
  let mapped = withKernelTables(record, layout: layout) { tables in
    mapFreshFrames(
      memory, tables: &tables, root: record.pointee.root, layout: layout,
      virtual: extent.dataBase, bytes: extent.dataBytes)
  }
  guard mapped == true,
    mapFreshShadowFrames(
      record, memory: memory, layout: layout, virtual: extent.shadowBase,
      bytes: extent.shadowBytes),
    let context = contextStorage(memory, layout: layout),
    archInitializeContext(
      context, stackTop: extent.shadowBase, entry: entry, argument: argument,
      shadowBase: extent.shadowBase, shadowEnd: extent.shadowBase + extent.shadowBytes)
  else { return false }
  scheduler.pointee.contexts[id] = context
  scheduler.pointee.stackTops[id] = extent.shadowBase
  return true
}

/// Give this processor's run queue `event`, make ready every thread whose
/// timed sleep has ended or that another processor woke, program the timer
/// with the decision and the earliest sleep still pending, and switch to
/// the thread selected. Interrupts are masked by the caller and stay masked
/// across the switch; the call returns when this thread next runs. False
/// when the run queue refuses the event: nothing was switched.
func reschedule(_ event: BootCPU.Event) -> Bool {
  guard let machine = kernelScheduler(), let scheduler = processorScheduler() else { return false }
  let counter = archCounter()
  // The event first: `sleepRunning` is about the thread that is running
  // now, which a wake below may replace in the run queue's own view.
  guard var decision = scheduler.pointee.queue.pointee.service(event, counter: counter)
  else { return false }
  if case .wake(let wokenDirectly) = event {
    // A wake the run queue accepted made the thread runnable; the waker is
    // the running thread, the only caller a same-processor wake has.
    traceWakeUp(thread: wokenDirectly, waker: UInt64(scheduler.pointee.current))
  }
  // Threads another processor woke. One that is not asleep is refused by
  // the run queue and needs nothing: whoever wakes a thread first makes
  // true what the thread waits for, and the thread looks at it with
  // interrupts masked before it sleeps, so it saw it. A woken thread's
  // timed sleep is over.
  var woken = scheduler.pointee.pendingWake.exchangeSeqCst(0)
  var wokenID = 1
  woken >>= 1
  while woken != 0 {
    if woken & 1 != 0, wokenID < kernelThreadLimit,
      let ready = scheduler.pointee.queue.pointee.service(
        .wake(context: UInt64(wokenID)), counter: counter)
    {
      decision = ready
      // Another processor asked for this wake; which thread there did is
      // not recorded, so the event names no waker.
      traceWakeUp(thread: UInt64(wokenID), waker: 0)
      if scheduler.pointee.wakeAt[wokenID] != 0 {
        scheduler.pointee.wakeAt[wokenID] = 0
        scheduler.pointee.sleepers -= 1
      }
    }
    woken >>= 1
    wokenID += 1
  }
  var timers = TimerWakePlan.none
  if scheduler.pointee.sleepers != 0 {
    guard let now = machine.pointee.clock.read(counter: counter) else { schedulerFault(10) }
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
      // A timer woke the thread; no thread is the waker.
      traceWakeUp(thread: UInt64(id), waker: 0)
    }
  }
  guard
    decision.programDeadline(
      timers: timers, clock: machine.pointee.clock, counter: decision.counter,
      set: { archSetTimer($0) })
  else { schedulerFault(1) }
  // The thread to leave is the one the processor runs, whatever the run
  // queue selected between the event and the last wake.
  let previous = scheduler.pointee.current
  guard decision.next < UInt64(kernelThreadLimit) else { schedulerFault(2) }
  let next = Int(decision.next)
  // A completed decision is the scheduler's heartbeat, switch or no switch.
  var tickStopped = decision.sliceCounter == nil
  if case .none = timers {} else { tickStopped = false }
  noteSchedulingDecision(scheduler, next: next, disarmed: tickStopped)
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

/// The lockup detector's view of one scheduling pass (§30.2 item 2): the
/// decision is a heartbeat, and whether the processor is left idle with its
/// tick stopped starts and ends the exemption of a processor that neither
/// schedules nor takes interrupts by design. Called from `reschedule` with
/// interrupts masked, after the decision is known; `disarmed` is whether
/// the pass left the local timer silent.
@_semantics("tarwin.context.any")
func noteSchedulingDecision(
  _ scheduler: UnsafeMutablePointer<ProcessorScheduler>, next: Int, disarmed: Bool
) {
  let cpu = UInt32(currentProcessorIndex())
  let now = schedulerMonotonicNow()
  tarwinWatchdogNoteScheduled(cpu, now)
  if next == 0 && disarmed {
    if !scheduler.pointee.idleNotified {
      tarwinWatchdogCPUEnterIdle(cpu)
      scheduler.pointee.idleNotified = true
    }
  } else if scheduler.pointee.idleNotified {
    tarwinWatchdogCPUExitIdle(cpu, now)
    scheduler.pointee.idleNotified = false
  }
}

/// The timer interrupt's watchdog duty (§30.2 item 2, PN-029): stamp the
/// interrupt heartbeat, check this processor's scheduling and its
/// neighbour's interrupts, with the interrupted frame for a lockup panic's
/// capture. Called from the architecture's timer-interrupt dispatch on the
/// exception stack, interrupts masked.
@_semantics("tarwin.context.any")
func watchdogTimerDuty(frame: UnsafeRawPointer) {
  tarwinWatchdogTimerInterrupt(UInt32(currentProcessorIndex()), schedulerMonotonicNow(), frame)
}

/// Sleep the running thread for at least `nanoseconds` of the boot clock.
/// Called with interrupts masked; returns, still masked, once the thread
/// runs again.
func sleepRunningThread(nanoseconds: UInt64) {
  guard let machine = kernelScheduler(), let scheduler = processorScheduler() else {
    schedulerFault(12)
  }
  let id = scheduler.pointee.current
  guard id > 0, scheduler.pointee.wakeAt[id] == 0,
    let now = machine.pointee.clock.read(counter: archCounter()),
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

/// Make thread `id` of this processor, asleep without a deadline, ready.
/// Called with interrupts masked; the woken thread may run before the call
/// returns.
func wakeKernelThread(_ id: Int) {
  guard reschedule(.wake(context: UInt64(id))) else { schedulerFault(16) }
}

/// Make thread `id` of `processor` ready if it sleeps, whatever it sleeps
/// for; a thread that does not sleep is left as it is. The caller has
/// already made true what the thread waits for. Called with interrupts
/// masked, on any processor: for another one the request is left in its
/// `pendingWake` and a reschedule interrupt (§18.3) makes it look.
func wakeKernelThread(processor: Int, _ id: Int) {
  guard let machine = kernelScheduler(), processor >= 0, processor < machine.pointee.count,
    id > 0, id < kernelThreadLimit
  else { schedulerFault(23) }
  _ = (machine.pointee.processors + processor).pointee.pendingWake.bitwiseOrAcqRel(
    UInt64(1) << UInt64(id))
  if processor == currentProcessorIndex() {
    guard reschedule(.poll) else { schedulerFault(24) }
  } else {
    guard archRequestReschedule(processor) else { schedulerFault(25) }
  }
}

/// Another processor asked this one to look at its run queue (on the
/// exception stack, interrupts masked): thread work does, at the trap exit.
func rescheduleInterrupt(number: UInt64) {
  traceInterrupt(number: number, .entry)
  archRequestThreadWork()
  traceInterrupt(number: number, .exit)
}

/// The local timer fired (on the exception stack, interrupts masked). The
/// comparator is silenced and the decision is left to thread work, which
/// runs on the interrupted thread's stack where a switch is allowed.
/// `number` is the interrupt as the architecture numbers it.
func timerInterrupt(number: UInt64) {
  traceInterrupt(number: number, .entry)
  guard let scheduler = processorScheduler(), archSetTimer(nil) else { schedulerFault(4) }
  scheduler.pointee.timerInterrupts &+= 1
  archRequestThreadWork()
  traceInterrupt(number: number, .exit)
}

/// Thread work the trap exit runs on the interrupted thread's own stack
/// with interrupts masked: the reschedule an interrupt made due.
func runThreadWork() {
  guard archTakeThreadWork() else { return }
  guard processorScheduler() != nil else { return }
  guard reschedule(.poll) else { schedulerFault(5) }
}

private typealias ThreadEntry = @convention(c) (UInt64) -> Void

private func address(_ entry: ThreadEntry) -> UInt64 {
  UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
}

/// Run-queue identifiers of the threads this stage creates. Thread 1 is
/// the startup thread on the boot processor and the processor thread on
/// every other; the quarantine's thread is the boot processor's.
let startupThreadID = 1
let processorThreadID = 1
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
  // Which processor a thread is on never changes, so it may ask unmasked.
  if currentProcessorIndex() != 0 { processorThread() }
  if thread == UInt64(heapQuarantineThreadID) { heapQuarantineThread() }
  kernelStartupThread()
}

/// A thread with nothing left to do leaves the run queue's ready set.
func sleepForever() -> Never {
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
    let machine = UnsafeMutablePointer<KernelScheduler>(
      bitPattern: UInt(memory.pointee.schedulerState))
  else { return }
  let frequency = archCounterFrequency(info: record.pointee.info, layout: layout)
  let started = archCounter()
  guard frequency != 0, let clock = SystemClocks(frequency: frequency, counter: started) else {
    return
  }
  // The carve (`schedulerStorageBytes`): the machine's state, each
  // processor's, then the run queues, each a copy of the pristine one. This
  // is the one place that names that global, so its initializer runs here.
  let count = max(memory.pointee.processorCount, 1)
  let statesAt = aligned(
    UInt64(UInt(bitPattern: machine)) + UInt64(MemoryLayout<KernelScheduler>.stride),
    to: MemoryLayout<ProcessorScheduler>.alignment)
  let queuesAt = aligned(
    statesAt + UInt64(count) * UInt64(MemoryLayout<ProcessorScheduler>.stride),
    to: MemoryLayout<BootCPU>.alignment)
  guard let states = UnsafeMutablePointer<ProcessorScheduler>(bitPattern: UInt(statesAt)),
    let queues = UnsafeMutablePointer<BootCPU>(bitPattern: UInt(queuesAt))
  else { return }
  withUnsafeMutablePointer(to: &pristineQueue) { pristine in
    for index in 0..<count {
      UnsafeMutableRawPointer(queues + index).copyMemory(
        from: UnsafeRawPointer(pristine), byteCount: MemoryLayout<BootCPU>.size)
      (states + index).initialize(to: ProcessorScheduler(queue: queues + index))
    }
  }
  machine.initialize(
    to: KernelScheduler(clock: clock, frequency: frequency, processors: states, count: count))
  record.pointee.scheduler = UInt64(UInt(bitPattern: machine))
  let queue = queues
  let scheduler = states
  // The log and trace rings (Observation.swift): their timestamps are this
  // clock's, so they start here.
  guard startObservation(record, memory: memory, layout: layout) else { return }
  kernelLog(.boot, .info, "log and trace rings established")

  // The idle thread is this one. Its context is the memory-stage transition
  // context: every resumable field is filled in by the first switch away from
  // it, and no initialization writes into the shadow stack already in use.
  guard record.pointee.firstThreadContext != 0 else { return }
  let idle = record.pointee.firstThreadContext
  scheduler.pointee.contexts[0] = idle
  scheduler.pointee.stackTops[0] = memory.pointee.firstStackTop

  guard archStartTimer(info: record.pointee.info, layout: layout),
    createKernelThread(
      id: startupThreadID, entry: address(threadEntry), argument: UInt64(startupThreadID)),
    queue.pointee.start(
      counter: started, frequency: frequency, initialContext: UInt64(startupThreadID))
  else { return }
  // The interrupt interface is ready and nothing of the heap's large range
  // exists yet for this processor to have cached.
  scheduler.pointee.answersRemoteCalls.storeRelease(1)
  tarwinWatchdogCPUOnline(0, schedulerMonotonicNow())
  guard reschedule(.poll) else { return }
  kernelLog(.sched, .info, "boot processor idle thread")
  // The idle thread (§12.7): every wake-up is an interrupt, and an
  // interrupt that makes a thread ready switches to it at the trap exit,
  // before this loop runs again.
  archUnmaskInterrupts()
  while true { archWaitForInterrupt() }
}

/// Give processor `index`, not yet started, its idle thread's context (on
/// the idle stack the processors stage placed) and its processor thread.
/// Called on the boot processor with interrupts masked.
func prepareProcessorScheduler(
  index: Int, idleStackTop: UInt64, idleShadowBase: UInt64, idleShadowEnd: UInt64
) -> Bool {
  guard let record = bootRecord(), let layout = record.pointee.layout,
    let machine = kernelScheduler(), index > 0, index < machine.pointee.count,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    let idle = contextStorage(memory, layout: layout),
    archInitializeContext(
      idle, stackTop: idleStackTop, entry: address(threadEntry), argument: 0,
      shadowBase: idleShadowBase, shadowEnd: idleShadowEnd)
  else { return false }
  let scheduler = machine.pointee.processors + index
  scheduler.pointee.contexts[0] = idle
  scheduler.pointee.stackTops[0] = idleStackTop
  guard
    createKernelThread(
      processor: index, id: processorThreadID, entry: address(threadEntry),
      argument: UInt64(processorThreadID))
  else { return false }
  #if TARWIN_KERNEL_PREEMPT_PROBE
    guard
      createKernelThread(
        processor: index, id: probeThreadID, entry: address(threadEntry),
        argument: UInt64(probeThreadID))
    else { return false }
  #endif
  return true
}

/// A started processor, on its idle stack with interrupts masked, its
/// traps, interrupt interface and timer ready: start its run queue with the
/// processor thread and become its idle thread. Returns only when the
/// queue cannot be started; the processor then never reports.
func runProcessorScheduler() {
  guard let machine = kernelScheduler(), let scheduler = processorScheduler(),
    currentProcessorIndex() != 0, scheduler.pointee.contexts[0] != 0,
    scheduler.pointee.contexts[processorThreadID] != 0
  else { return }
  // From here every change of the kernel's tables that needs this
  // processor reaches it (RemoteCalls.swift). It has touched nothing of
  // the heap's large range, so it holds no translation an earlier change
  // would have had to remove.
  scheduler.pointee.answersRemoteCalls.storeRelease(1)
  guard
    scheduler.pointee.queue.pointee.start(
      counter: archCounter(), frequency: machine.pointee.frequency,
      initialContext: UInt64(processorThreadID))
  else { return }
  tarwinWatchdogCPUOnline(UInt32(currentProcessorIndex()), schedulerMonotonicNow())
  guard reschedule(.poll) else { return }
  archUnmaskInterrupts()
  while true { archWaitForInterrupt() }
}

/// Whether processor `index` has run a thread its run queue chose.
func processorIsScheduling(_ index: Int) -> Bool {
  guard let machine = kernelScheduler(), index >= 0, index < machine.pointee.count else {
    return false
  }
  return (machine.pointee.processors + index).pointee.reported.loadAcquire() != 0
}

/// Sleep the startup thread until `done` holds or `nanoseconds` have gone
/// by; whoever makes `done` true wakes it. False when the time ran out.
func startupThreadWaits(nanoseconds: UInt64, until done: () -> Bool) -> Bool {
  let started = schedulerMonotonicNow()
  while true {
    let token = archMaskInterrupts()
    if done() {
      archRestoreInterrupts(token)
      return true
    }
    let elapsed = schedulerMonotonicNow() &- started
    guard elapsed < nanoseconds else {
      archRestoreInterrupts(token)
      return false
    }
    sleepRunningThread(nanoseconds: nanoseconds - elapsed)
    archRestoreInterrupts(token)
  }
}

/// The first thread of every processor but the boot processor: the run
/// queue chose it, so the processor schedules. It says so to the startup
/// thread, which waits for it on the boot processor, and has nothing else
/// to do until work is placed on this processor.
private func processorThread() -> Never {
  guard let scheduler = processorScheduler() else { schedulerFault(26) }
  scheduler.pointee.reported.storeRelease(1)
  wakeKernelThread(processor: 0, startupThreadID)
  #if TARWIN_KERNEL_LOCKUP_PROBE
    // Conformance build only (boot-check.sh lockup): once the machine is
    // up, processor 1 masks its interrupts and never runs one again. It is
    // not idle, so the lockup detector keeps watching it, and within the
    // hard-lockup interval a healthy neighbour's timer interrupt finds
    // that it has taken no interrupts and panics the kernel
    // (§30.2 item 2). The boot after the reset finds the record and wedges
    // nothing.
    if currentProcessorIndex() == 1, !previousPanicRecorded() {
      while true {
        let token = archMaskInterrupts()
        let up = bootRecord().map {
          $0.pointee.stage.rawValue >= BootStage.processors.rawValue
        } ?? false
        archRestoreInterrupts(token)
        if up { break }
        _ = archCounter()
      }
      _ = archMaskInterrupts()
      while true { _ = archCounter() }
    }
  #endif
  #if TARWIN_KERNEL_PREEMPT_PROBE
    // Conformance build only (boot-check.sh preempt): this processor's own
    // pair of threads that never yield.
    guard reschedule(.add(context: UInt64(probeThreadID), qos: SchedClass.normal)) else {
      schedulerFault(27)
    }
    archUnmaskInterrupts()
    preemptionProbe(slot: 0)
    let token = archMaskInterrupts()
    scheduler.pointee.reported.storeRelease(2)
    wakeKernelThread(processor: 0, startupThreadID)
    archRestoreInterrupts(token)
  #endif
  #if TARWIN_KERNEL_SHOOTDOWN_PROBE
    shootdownProbeReader(scheduler)
  #endif
  sleepForever()
}

/// What the kernel starts once it can schedule: the other processors, the
/// machine-wide optional-feature evidence they bring, memory tagging where
/// that evidence admits it, the kernel heap and the thread that owns its
/// quarantine (HeapStage.swift). Nothing beyond the heap is composed yet,
/// so the thread then publishes the stages and sleeps.
private func kernelStartupThread() -> Never {
  archUnmaskInterrupts()
  guard let record = bootRecord() else { schedulerFault(7) }
  publishBootStage(record, .scheduled)
  kernelLog(.sched, .info, "startup thread scheduled")
  // Machine-wide optional-feature evidence exists only once every online
  // processor has decoded its own registers. The heap is established after
  // that point so memory tagging, when every processor has it, is on before
  // the first tagged allocation exists (§14.3).
  guard archPublishProcessorEvidence(0),
    startSecondaryProcessors(record),
    archPrepareMemoryTagging()
  else { schedulerFault(22) }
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
  #if TARWIN_KERNEL_GUARD_PROBE
    // Conformance build only (boot-check.sh guard): unless the previous
    // kernel left a panic record, write the last byte of an allocation
    // above 64 KiB and then the byte after it. The first is the kernel's
    // own memory; the second is in the allocation's guard page, a kernel
    // fault no fixup covers. A kernel that survives it reaches the heap
    // stage without a record, which the check refuses.
    if !previousPanicRecorded() { writePastLargeAllocation() }
  #endif
  publishBootStage(record, .heap)
  publishBootStage(record, .processors)
  #if TARWIN_KERNEL_SHOOTDOWN_PROBE
    // Conformance build only (boot-check.sh shootdown): memory of the
    // heap's large range read on every processor, then freed, then read
    // again where it must no longer be reachable.
    guard shootdownProbe(record) else { schedulerFault(29) }
  #endif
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
    // Every other processor ran the same probe on its own run queue.
    guard
      startupThreadWaits(
        nanoseconds: 30_000_000_000,
        until: {
          guard let machine = kernelScheduler() else { return false }
          for index in 1..<machine.pointee.count
          where processorIsOnline(index)
            && (machine.pointee.processors + index).pointee.reported.loadAcquire() != 2
          { return false }
          return true
        })
    else { schedulerFault(28) }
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
  #if TARWIN_KERNEL_LOCKUP_PROBE
    // Conformance build only (boot-check.sh lockup): the boot processor's
    // timer keeps firing once a second. Every other healthy processor is
    // idle with its tick stopped, so without these wake-ups no timer
    // interrupt would ever run the hard-lockup check that finds
    // processor 1.
    while true {
      let lockupToken = archMaskInterrupts()
      sleepRunningThread(nanoseconds: 1_000_000_000)
      archRestoreInterrupts(lockupToken)
    }
  #endif
  sleepForever()
}

/// Times each probe thread must find the other one's count moved.
private let probeRounds: UInt64 = 8

/// Count without yielding until the other probe thread's count has been
/// seen to move `probeRounds` times, and it has seen the same of this one.
@inline(never)
private func preemptionProbe(slot: Int) {
  // Asked once: the thread stays on its processor.
  let token = archMaskInterrupts()
  let found = processorScheduler()
  archRestoreInterrupts(token)
  guard let scheduler = found else { schedulerFault(9) }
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
