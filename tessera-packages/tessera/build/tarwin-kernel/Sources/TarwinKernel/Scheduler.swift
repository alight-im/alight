import KCore
import TarwinBoot
import TarwinBootstrap
import TarwinImage
import TarwinMM
import TarwinPanic
import TarwinPanicEntry
import TarwinSched
import TarwinSchedKernel
import TarwinTime
import TarwinTrace
import TarwinWatchdogEntry

// The scheduler stage of the bootstrap (Tarwin §6.7, §12, §17.2).
//
// The memory stage leaves the boot processor on one thread with interrupts
// masked. This stage composes the machine-wide scheduler of
// `TarwinSchedKernel` — one run queue, timer queue and one-shot timer per
// processor, the placement coordinator and the scheduler lock — in memory
// the memory stage carved, gives the boot processor its clock and its
// local timer, and turns that first thread into the processor's idle
// context:
//
//   clock      the architecture's counter and its stated rate. A machine
//              that does not state the rate is refused: nothing may guess
//              how long a slice is.
//   timer      the processor's own comparator, programmed by the scheduler
//              for the earlier of the run queue's next event and the timer
//              queue's next wake, and disarmed while neither needs it:
//              there is no periodic tick (§12.7 rule 2, §17.2 rule 3).
//   threads    each kernel thread is a slot of the machine-wide table
//              below: the scheduler's record, a guarded stack in the
//              randomized kernel-stacks range and a machine context on
//              frames from the page allocator. Thread zero never names a
//              kernel thread, so it is free to be each processor's idle
//              context, as the scheduler contract asks.
//   preemption the timer interrupt runs on the processor's exception stack,
//              where nothing may switch threads; it asks for thread work,
//              which the trap exit runs on the interrupted thread's own
//              stack, and the switch happens there (§12.9).
//
// The scheduler itself — run queues, placement, migration, balancing,
// deadline admission and the preemption windows of section 12.9 — is
// `TarwinSchedKernel`'s; this file is what the machine boundary and the
// platform boundary stand on in this kernel (SchedulerComposition.swift),
// the threads the kernel itself runs, and the boot sequence that brings
// the scheduler up.

/// Kernel threads the machine-wide table holds. Kernel threads are few —
/// the startup thread, the heap quarantine thread and the probe threads of
/// the conformance builds — but the table is the scheduler's whole thread
/// namespace until process threads are composed, so it is sized for the
/// boot work of every build, probes included, with room for what the
/// device and driver stages add before processes exist.
let kernelThreadTableLimit = 64

/// Threads one processor's run queue may host. Every kernel thread may
/// land on every processor, so the run queue's capacity is the table's.
private let schedulerThreadsPerCPU = kernelThreadTableLimit

/// Sleeping threads one processor's timer queue holds at once.
private let schedulerTimerSlots = 16

/// One kernel thread of the machine-wide table.
struct KernelThreadSlot {
  /// The scheduler's record, in place for the life of the thread.
  var record = KernelSchedulerThread()
  /// Machine context storage, through the direct map; zero while the slot
  /// is free.
  var context: UInt64 = 0
  /// Kernel stack top published at a switch to the thread.
  var stackTop: UInt64 = 0
  /// The slot holds a thread the scheduler was told of.
  var live = false

  init() {}
}

/// The machine's scheduling state, in memory the memory stage carved.
struct CompositionSchedulerState: ~Copyable {
  /// The counter's rate, for the clock as the scheduler sees it.
  let frequency: UInt64
  /// One per enumerated processor, by processor index.
  let processors: UnsafeMutablePointer<ProcessorScheduler>
  let count: Int
  /// The machine-wide kernel thread table, `kernelThreadTableLimit` slots.
  let threads: UnsafeMutablePointer<KernelThreadSlot>
  /// The clock, in the carve; the scheduler is composed over it.
  var clockStorage: UInt64 = 0
  /// The composed `KernelScheduler` value, in the carve; zero until the
  /// stage composes it.
  var composed: UInt64 = 0
  /// The heap quarantine thread, once the startup thread creates it.
  var quarantineThread: UInt64 = 0
  /// Nonzero while a thread is asking every processor to run a routine
  /// (RemoteCalls.swift): one such request is in flight at a time.
  let remoteSender = KernelAtomicUInt32(0)
  /// Probe threads of the conformance builds, machine-wide counters.
  var probeProgress: (UInt64, UInt64) = (0, 0)
  var probeObserved: (UInt64, UInt64) = (0, 0)

  init(
    frequency: UInt64, processors: UnsafeMutablePointer<ProcessorScheduler>, count: Int,
    threads: UnsafeMutablePointer<KernelThreadSlot>
  ) {
    self.frequency = frequency
    self.processors = processors
    self.count = count
    self.threads = threads
  }
}

/// One processor's scheduling-composition state. Touched only by that
/// processor with its interrupts masked except where a field says
/// otherwise; the run queue and everything the scheduler decides are
/// `TarwinSchedKernel`'s, not here.
struct ProcessorScheduler: ~Copyable {
  /// Machine context storage of the processor's idle context, through the
  /// direct map; zero until the stage places it.
  var idleContext: UInt64 = 0
  /// Timer interrupts the processor has taken.
  var timerInterrupts: UInt64 = 0
  /// Nonzero once memory tagging is enabled on this processor. Written by
  /// the processor itself in the remote activation call.
  let memoryTaggingEnabled = KernelAtomicUInt64(0)
  /// Nonzero once this processor has published its own feature words in
  /// `KernelProcessorTable`. The release/acquire pair orders those words.
  let featureEvidence = KernelAtomicUInt64(0)
  /// Nonzero once this processor takes the remote-call interrupt. Written
  /// by this processor, once, with its interrupts masked.
  let answersRemoteCalls = KernelAtomicUInt32(0)
  /// The routines other processors asked this one to run (§18.3), drained
  /// by its remote-call interrupt.
  let remoteCalls = KernelRemoteCallQueue()
  /// The request the one sender in flight posts to this processor.
  var outgoing = KernelRemoteCall()
  /// Nonzero once this processor has entered the scheduler's idle loop.
  /// Written by this processor, read by the boot processor.
  let reported = KernelAtomicUInt64(0)
  /// This processor is idle with its tick stopped and the lockup detector
  /// has been told (§30.2, PN-015): a processor that neither schedules nor
  /// takes interrupts by design is not a stalled one. Written only by this
  /// processor, with its interrupts masked.
  var idleNotified = false
  /// Shootdown-probe build only: the address the processor's first thread
  /// is to read, and what it read there with bit 8 set.
  let probeAddress = KernelAtomicUInt64(0)
  let probeSeen = KernelAtomicUInt64(0)

  init() {}
}

private func aligned(_ value: UInt64, to alignment: Int) -> UInt64 {
  (value + UInt64(alignment) - 1) & ~(UInt64(alignment) - 1)
}

/// Storage the scheduler stage needs for `processors`, for the metadata
/// carve: the machine's state, then each processor's, then the thread
/// table, the clock, the composed scheduler value and the memory the
/// scheduler is composed in.
func schedulerStorageBytes(processors: Int) -> UInt64 {
  let count = UInt64(max(processors, 1))
  var bytes = UInt64(MemoryLayout<CompositionSchedulerState>.stride)
  bytes = aligned(bytes, to: MemoryLayout<ProcessorScheduler>.alignment)
    + count * UInt64(MemoryLayout<ProcessorScheduler>.stride)
  bytes = aligned(bytes, to: MemoryLayout<KernelThreadSlot>.alignment)
    + UInt64(kernelThreadTableLimit) * UInt64(MemoryLayout<KernelThreadSlot>.stride)
  bytes = aligned(bytes, to: MemoryLayout<SystemClocks>.alignment)
    + UInt64(MemoryLayout<SystemClocks>.stride)
  bytes = aligned(
    bytes, to: MemoryLayout<KernelScheduler<CompositionSchedulerPlatform>>.alignment)
    + UInt64(MemoryLayout<KernelScheduler<CompositionSchedulerPlatform>>.stride)
  let composed = KernelScheduler<CompositionSchedulerPlatform>.storageBytes(
    cpus: max(processors, 1), threadsPerCPU: schedulerThreadsPerCPU,
    timerSlots: schedulerTimerSlots) ?? 0
  bytes = aligned(bytes, to: 64) + UInt64(composed)
  return bytes + 128
}

@_semantics("tarwin.context.any")
func bootRecord() -> UnsafeMutablePointer<BootRecord>? {
  UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record))
}

@_semantics("tarwin.context.any")
func kernelScheduler() -> UnsafeMutablePointer<CompositionSchedulerState>? {
  guard let record = bootRecord() else { return nil }
  return UnsafeMutablePointer<CompositionSchedulerState>(
    bitPattern: UInt(record.pointee.scheduler))
}

/// The composed scheduler, valid once the scheduler stage has composed it.
/// The value is a set of pointers into the memory `compose` laid out;
/// copying it names the same scheduler.
// Invariant: `composed` is the carve address the stage initialized the
// scheduler value at, which nothing moves or frees while the kernel runs.
@_semantics("tarwin.context.any")
func compositionScheduler() -> KernelScheduler<CompositionSchedulerPlatform>? {
  guard let machine = kernelScheduler(), machine.pointee.composed != 0 else { return nil }
  return unsafe UnsafeMutablePointer<KernelScheduler<CompositionSchedulerPlatform>>(
    bitPattern: UInt(machine.pointee.composed))?.pointee
}

/// The slot of kernel thread `thread`, nil for zero, a slot outside the
/// table or a slot no thread occupies.
// Invariant: the table is the scheduler stage's, never moved or freed, and
// a live slot stays live exactly while the run queues may hold the thread.
@_semantics("tarwin.context.any")
func kernelThreadSlot(_ thread: UInt64) -> UnsafeMutablePointer<KernelThreadSlot>? {
  guard thread != 0, thread <= UInt64(Int.max), let machine = kernelScheduler() else { return nil }
  guard Int(thread) <= kernelThreadTableLimit else { return nil }
  // Invariant: as the function header states; `thread - 1` is below the
  // table's limit by the check above.
  let slot = unsafe machine.pointee.threads + Int(thread) - 1
  guard unsafe slot.pointee.live else { return nil }
  return slot
}

/// Monotonic now, for the log and trace sites (§28.1, §28.2); zero before
/// the scheduler stage has its clock.
@_semantics("tarwin.context.any")
func schedulerMonotonicNow() -> UInt64 {
  guard let machine = kernelScheduler(), machine.pointee.clockStorage != 0,
    let clock = UnsafePointer<SystemClocks>(
      bitPattern: UInt(machine.pointee.clockStorage))
  else { return 0 }
  // Invariant: `clockStorage` is the carve address the stage initialized
  // the clock at, written once before any reader can see it.
  return unsafe clock.pointee.read(counter: archCounter())?.monotonic ?? 0
}

/// The scheduling state of the processor running this code. Called with
/// interrupts masked, so the thread is still on that processor when the
/// state is used.
@_semantics("tarwin.context.any")
func processorScheduler() -> UnsafeMutablePointer<ProcessorScheduler>? {
  guard let scheduler = kernelScheduler() else { return nil }
  let index = currentProcessorIndex()
  guard index < scheduler.pointee.count else { return nil }
  // Invariant: `processors` is the carve's array of `count` and `index` is
  // below it.
  return unsafe scheduler.pointee.processors + index
}

/// A scheduling decision that cannot be carried out is a kernel fault.
@_semantics("tarwin.context.any")
@inline(never)
func schedulerFault(_ site: UInt64) -> Never {
  tarwinPanic(.assertion(cpu: UInt32(currentProcessorIndex()), pc: 0, site: site))
  archHalt()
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

/// Create a kernel thread: a slot of the machine-wide table, a guarded
/// stack with its shadow-stack storage in the kernel-stacks range and a
/// machine context that starts at `entry` with interrupts masked. The
/// thread exists in the table but is not a scheduler thread yet; the
/// caller gives it to the scheduler with `create` and `wake`. The thread's
/// table identifier, zero when it cannot be made. Called on the boot
/// processor with interrupts masked: stacks, contexts and mappings come
/// from the memory authorities, which its threads alone use.
func createKernelThread(entry: UInt64, argument: UInt64) -> UInt64 {
  guard let record = bootRecord(), let layout = record.pointee.layout,
    let machine = kernelScheduler(), currentProcessorIndex() == 0,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    entry != 0
  else { return 0 }
  // A free slot of the machine-wide table.
  var slot: UnsafeMutablePointer<KernelThreadSlot>?
  var id: UInt64 = 0
  for index in 0..<kernelThreadTableLimit {
    // Invariant: `threads` is the carve's table of `kernelThreadTableLimit`
    // slots, which nothing moves or frees.
    let candidate = unsafe machine.pointee.threads + index
    if unsafe !candidate.pointee.live {
      slot = candidate
      id = UInt64(index) + 1
      break
    }
  }
  guard let slot, id != 0 else { return 0 }
  let page = layout.architecture.pageBytes
  let base = memory.pointee.nextStackBase
  let limit = layout.base(.kernelStacks) + layout.bytes(.kernelStacks)
  // Stack-table owner: one per table slot, after owner 1 of the bootstrap's
  // first thread and owners 2..65 of the processors' idle stacks
  // (Processors.swift).
  let owner = KernelStackOwner.thread(UInt64(composedProcessorLimit) + 1 + id)
  guard
    let extent = memory.pointee.stacks.install(
      owner: owner, base: base, shadowBytes: page),
    extent.totalBytes <= limit - base
  else { return 0 }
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
  else { return 0 }
  // Invariant: `slot` is the live table slot chosen above, written here
  // alone because no thread of it exists yet.
  unsafe slot.pointee.context = context
  unsafe slot.pointee.stackTop = extent.shadowBase
  unsafe slot.pointee.live = true
  return id
}

// MARK: Interrupts

/// The local timer fired (on the exception stack, interrupts masked). The
/// comparator is silenced — the scheduler programs it again when the thread
/// work settles — and the decision is left to thread work, which runs on
/// the interrupted thread's stack where a switch is allowed. `number` is
/// the interrupt as the architecture numbers it.
func timerInterrupt(number: UInt64) {
  traceInterrupt(number: number, .entry)
  guard let scheduler = processorScheduler(), archSetTimer(nil) else { schedulerFault(4) }
  scheduler.pointee.timerInterrupts &+= 1
  compositionScheduler()?.timerInterrupt()
  archRequestThreadWork()
  traceInterrupt(number: number, .exit)
}

/// Another processor asked this one to look at its run queue (on the
/// exception stack, interrupts masked): thread work does, at the trap exit.
func rescheduleInterrupt(number: UInt64) {
  traceInterrupt(number: number, .entry)
  compositionScheduler()?.rescheduleInterrupt()
  archRequestThreadWork()
  traceInterrupt(number: number, .exit)
}

/// Thread work the trap exit runs on the interrupted thread's own stack
/// with interrupts masked: the reschedule an interrupt made due.
func runThreadWork() {
  guard archTakeThreadWork() else { return }
  guard let scheduler = compositionScheduler() else { return }
  scheduler.interruptThreadWork()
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

// MARK: What kernel threads ask of the scheduler

/// Sleep the running thread for at least `nanoseconds` of the Monotonic
/// clock. Called with interrupts masked; returns, still masked, once the
/// thread runs again.
func sleepRunningThread(nanoseconds: UInt64) {
  guard let scheduler = compositionScheduler() else { schedulerFault(12) }
  let now = scheduler.monotonic()
  let deadline = nanoseconds >= UInt64.max - now ? UInt64.max : now + nanoseconds
  _ = scheduler.sleep(until: deadline)
}

/// Sleep the running thread until `wakeKernelThread` names it. Called with
/// interrupts masked; returns, still masked, once the thread runs again.
func sleepRunningThread() {
  guard let scheduler = compositionScheduler() else { schedulerFault(15) }
  _ = scheduler.park()
}

/// Make kernel thread `thread`, asleep without a deadline or with one,
/// ready. The caller has already made true what the thread waits for.
/// Called with interrupts masked, on any processor: the scheduler places
/// the thread and tells the processor it placed it on (§12.8, §18.3).
func wakeKernelThread(_ thread: UInt64) {
  guard let scheduler = compositionScheduler() else { schedulerFault(16) }
  _ = scheduler.wake(thread)
}

/// A thread with nothing left to do leaves the run queue's ready set.
func sleepForever() -> Never {
  while true {
    let token = archMaskInterrupts()
    guard let scheduler = compositionScheduler() else { schedulerFault(6) }
    _ = scheduler.park()
    archRestoreInterrupts(token)
  }
}

private typealias ThreadEntry = @convention(c) (UInt64) -> Void

private func address(_ entry: ThreadEntry) -> UInt64 {
  UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
}

/// Table identifiers of the threads this stage creates are assigned at
/// creation; the argument every thread is created with is its own
/// identifier, so the one entry can tell them apart.
private let heapQuarantineArgument = UInt64(1) << 63

/// The one entry every kernel thread of this stage is created with; the
/// argument says which thread it is. One entry, so the stack-depth check
/// (stack-depth-<arch>.annotations) charges every thread's deepest path
/// whichever build variant made the image. A thread starts holding the
/// scheduler lock its first switch was made under, with interrupts masked
/// (TarwinSchedKernel): giving both back is the first thing it does.
private let threadEntry: ThreadEntry = { thread in
  guard let scheduler = compositionScheduler() else { schedulerFault(30) }
  scheduler.threadStarted()
  #if TARWIN_KERNEL_PREEMPT_PROBE
    if thread & probeThreadArgument != 0 {
      preemptionProbe(slot: Int(thread & 1))
      sleepForever()
    }
  #endif
  if thread == heapQuarantineArgument { heapQuarantineThread() }
  kernelStartupThread()
}

/// The probe-thread argument bit, so one entry tells a probe thread from
/// the boot threads. The slot in the low bit names which half of the probe
/// pair the thread is.
private let probeThreadArgument = UInt64(1) << 62

/// Establish the machine-wide scheduler, the boot processor's clock, timer
/// and idle context, create the startup thread and become the idle
/// context. Called by the first thread with interrupts masked. Never
/// returns: the idle loop is where this context stays.
func startScheduler(_ record: UnsafeMutablePointer<BootRecord>) {
  guard let layout = record.pointee.layout,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    let machine = UnsafeMutablePointer<CompositionSchedulerState>(
      bitPattern: UInt(memory.pointee.schedulerState))
  else { return }
  let frequency = archCounterFrequency(info: record.pointee.info, layout: layout)
  let started = archCounter()
  guard frequency != 0, let clock = SystemClocks(frequency: frequency, counter: started)
  else { return }

  // The carve (`schedulerStorageBytes`): the machine's state, each
  // processor's composition state, the thread table, the clock, the
  // composed scheduler value and the memory the scheduler is composed in.
  let count = max(memory.pointee.processorCount, 1)
  let base = UInt64(UInt(bitPattern: machine))
  let statesAt = aligned(
    base + UInt64(MemoryLayout<CompositionSchedulerState>.stride),
    to: MemoryLayout<ProcessorScheduler>.alignment)
  let threadsAt = aligned(
    statesAt + UInt64(count) * UInt64(MemoryLayout<ProcessorScheduler>.stride),
    to: MemoryLayout<KernelThreadSlot>.alignment)
  let clockAt = aligned(
    threadsAt + UInt64(kernelThreadTableLimit) * UInt64(MemoryLayout<KernelThreadSlot>.stride),
    to: MemoryLayout<SystemClocks>.alignment)
  let valueAt = aligned(
    clockAt + UInt64(MemoryLayout<SystemClocks>.stride),
    to: MemoryLayout<KernelScheduler<CompositionSchedulerPlatform>>.alignment)
  let composedAt = aligned(
    valueAt + UInt64(MemoryLayout<KernelScheduler<CompositionSchedulerPlatform>>.stride), to: 64)
  guard let states = UnsafeMutablePointer<ProcessorScheduler>(bitPattern: UInt(statesAt)),
    let threads = UnsafeMutablePointer<KernelThreadSlot>(bitPattern: UInt(threadsAt)),
    let clockStorage = UnsafeMutablePointer<SystemClocks>(bitPattern: UInt(clockAt)),
    let value = UnsafeMutablePointer<KernelScheduler<CompositionSchedulerPlatform>>(
      bitPattern: UInt(valueAt)),
    let composedMemory = UnsafeMutableRawPointer(bitPattern: UInt(composedAt))
  else { return }
  // Invariant: each pointer is the carve address computed above, inside
  // the carve `schedulerStorageBytes` sized for exactly these reservations,
  // and nothing has initialized it yet.
  for index in 0..<count {
    unsafe (states + index).initialize(to: ProcessorScheduler())
  }
  for index in 0..<kernelThreadTableLimit {
    unsafe (threads + index).initialize(to: KernelThreadSlot())
  }
  unsafe clockStorage.initialize(to: clock)
  machine.initialize(
    to: CompositionSchedulerState(
      frequency: frequency, processors: states, count: count, threads: threads))
  machine.pointee.clockStorage = clockAt
  record.pointee.scheduler = UInt64(UInt(bitPattern: machine))

  // The scheduler itself: one cluster of uniform processors until the
  // firmware model's topology is composed; every processor online, no
  // feature a placement compares yet.
  let needed = KernelScheduler<CompositionSchedulerPlatform>.storageBytes(
    cpus: count, threadsPerCPU: schedulerThreadsPerCPU, timerSlots: schedulerTimerSlots) ?? 0
  var described = InlineArray<64, KernelSchedulerCPU>(
    repeating: KernelSchedulerCPU(
      cluster: 0, features: 0, capacity: 1_000, energy: 1, efficiency: false,
      isolatedSiblings: false))
  // Invariant: an InlineArray's elements are contiguous, and `described`
  // outlives the compose call, which copies what it keeps of them.
  let composed: KernelScheduler<CompositionSchedulerPlatform>? = withUnsafeBytes(
    of: &described
  ) { bytes in
    guard let first = bytes.baseAddress else { return nil }
    return KernelScheduler<CompositionSchedulerPlatform>.compose(
      in: UnsafeMutableRawBufferPointer(start: composedMemory, count: needed),
      cpus: UnsafeBufferPointer(
        start: unsafe first.assumingMemoryBound(to: KernelSchedulerCPU.self), count: count),
      clocks: UnsafePointer(clockStorage),
      threadsPerCPU: schedulerThreadsPerCPU, timerSlots: schedulerTimerSlots,
      now: 0, machine: { _ in CompositionSchedulerMachine() })
  }
  guard let composed else { return }
  // Invariant: `value` is the carve address computed above for the
  // scheduler value, inside the carve and not yet initialized.
  unsafe value.initialize(to: composed)
  machine.pointee.composed = valueAt

  // The log and trace rings (Observation.swift): their timestamps are this
  // clock's, so they start here.
  guard startObservation(record, memory: memory, layout: layout) else { return }
  kernelLog(.boot, .info, "log and trace rings established")

  // The idle context is this one. Its storage is the memory-stage
  // transition context: every resumable field is filled in by the first
  // switch away from it, and no initialization writes into the shadow
  // stack already in use.
  guard record.pointee.firstThreadContext != 0 else { return }
  states.pointee.idleContext = record.pointee.firstThreadContext

  guard archStartTimer(info: record.pointee.info, layout: layout),
    case let startup = createKernelThread(
      entry: address(threadEntry), argument: 0),
    startup != 0,
    composed.create(thread: startup, qos: SchedClass.normal)
  else { return }
  // The interrupt interface is ready and nothing of the heap's large range
  // exists yet for this processor to have cached.
  states.pointee.answersRemoteCalls.storeRelease(1)
  tarwinWatchdogCPUOnline(0, schedulerMonotonicNow())
  // Wake the startup thread. It wins the only run queue's selection, so
  // this is where the boot processor first leaves its idle context; the
  // idle loop below is what it continues with whenever nothing runs.
  guard composed.wake(startup) else { return }
  states.pointee.reported.storeRelease(1)
  composed.idle()
}

/// Give processor `index`, not yet started, its idle context storage. The
/// processor starts executing directly on its idle stack; the storage is
/// what the first switch away from the idle context saves into. Called on
/// the boot processor with interrupts masked.
func prepareProcessorScheduler(
  index: Int, idleStackTop: UInt64, idleShadowBase: UInt64, idleShadowEnd: UInt64
) -> Bool {
  guard let record = bootRecord(), let layout = record.pointee.layout,
    let machine = kernelScheduler(), index > 0, index < machine.pointee.count,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    let idle = contextStorage(memory, layout: layout)
  else { return false }
  // The initialized content never executes — the idle context is only ever
  // restored after it was saved — but the storage is a machine context
  // from the start, so a composition mistake reads a frame, not zeroes.
  guard
    archInitializeContext(
      idle, stackTop: idleStackTop, entry: address(threadEntry), argument: 0,
      shadowBase: idleShadowBase, shadowEnd: idleShadowEnd)
  else { return false }
  // Invariant: `processors` is the carve's array of `count` and `index`
  // is checked below it above.
  unsafe (machine.pointee.processors + index).pointee.idleContext = idle
  return true
}

/// A started processor, on its idle stack with interrupts masked, its
/// traps, interrupt interface and timer ready: report and become the idle
/// context of its own run queue.
func runProcessorScheduler() {
  guard let machine = kernelScheduler(), let scheduler = processorScheduler(),
    let composed = compositionScheduler(),
    currentProcessorIndex() != 0, scheduler.pointee.idleContext != 0
  else { return }
  // From here every change of the kernel's tables that needs this
  // processor reaches it (RemoteCalls.swift). It has touched nothing of
  // the heap's large range, so it holds no translation an earlier change
  // would have had to remove.
  scheduler.pointee.answersRemoteCalls.storeRelease(1)
  tarwinWatchdogCPUOnline(UInt32(currentProcessorIndex()), schedulerMonotonicNow())
  scheduler.pointee.reported.storeRelease(1)
  _ = machine
  #if TARWIN_KERNEL_LOCKUP_PROBE
    // Conformance build only (boot-check.sh lockup): once the machine is
    // up, processor 1 masks its interrupts and never takes one again. It
    // is not idle, so the lockup detector keeps watching it, and within
    // the hard-lockup interval a healthy neighbour's timer interrupt finds
    // that it has taken no interrupts and panics the kernel (§30.2
    // item 2). The boot after the reset finds the record and wedges
    // nothing.
    if currentProcessorIndex() == 1, !previousPanicRecorded() {
      while true {
        let up = bootRecord().map {
          $0.pointee.stage.rawValue >= BootStage.processors.rawValue
        } ?? false
        if up { break }
        _ = archCounter()
      }
      _ = archMaskInterrupts()
      while true { _ = archCounter() }
    }
  #endif
  composed.idle()
}

/// Whether processor `index` has reached the scheduler's idle loop.
func processorIsScheduling(_ index: Int) -> Bool {
  guard let machine = kernelScheduler(), index >= 0, index < machine.pointee.count else {
    return false
  }
  // Invariant: `processors` is the carve's array of `count` and `index`
  // is checked below it above.
  return unsafe (machine.pointee.processors + index).pointee.reported.loadAcquire() != 0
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

/// What the kernel starts once it can schedule: the other processors, the
/// machine-wide optional-feature evidence they bring, memory tagging where
/// that evidence admits it, the kernel heap and the thread that owns its
/// quarantine (HeapStage.swift). Nothing beyond the heap is composed yet,
/// so the thread then publishes the stages and sleeps.
private func kernelStartupThread() -> Never {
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
  guard let machine = kernelScheduler() else { schedulerFault(7) }
  let quarantine = createKernelThread(entry: address(threadEntry), argument: heapQuarantineArgument)
  guard quarantine != 0, let composed = compositionScheduler(),
    composed.create(thread: quarantine, qos: SchedClass.normal)
  else { schedulerFault(17) }
  machine.pointee.quarantineThread = quarantine
  let token = archMaskInterrupts()
  guard establishKernelHeap(record) else { schedulerFault(17) }
  archRestoreInterrupts(token)
  _ = composed.wake(quarantine)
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
    // takes a processor away from it. Placement is the coordinator's
    // (§12.8); wherever the pair lands, a processor that runs both must
    // preempt one for the other.
    let probeB = createKernelThread(
      entry: address(threadEntry), argument: probeThreadArgument | 1)
    guard probeB != 0,
      composed.create(thread: probeB, qos: SchedClass.normal)
    else { schedulerFault(8) }
    _ = composed.wake(probeB)
    preemptionProbe(slot: 0)
    // Every online processor reached the idle loop.
    guard
      startupThreadWaits(
        nanoseconds: 30_000_000_000,
        until: {
          guard let machine = kernelScheduler() else { return false }
          for index in 1..<machine.pointee.count
          where processorIsOnline(index) && !processorIsScheduling(index)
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
  let token = archMaskInterrupts()
  let found = kernelScheduler()
  archRestoreInterrupts(token)
  guard let machine = found else { schedulerFault(9) }
  var last: UInt64 = 0
  while true {
    // The counter read is a call the optimizer cannot see through, so the
    // other thread's stores are read again on every turn.
    _ = archCounter()
    let mine = slot == 0 ? machine.pointee.probeObserved.0 : machine.pointee.probeObserved.1
    let theirs = slot == 0 ? machine.pointee.probeObserved.1 : machine.pointee.probeObserved.0
    // Timer interrupts anywhere on the machine: the pair shares a processor
    // only where placement puts one, so the probe's evidence is the
    // machine's preemption, not one processor's.
    var interrupts: UInt64 = 0
    // Invariant: `processors` is the carve's array of `count`; the read
    // races nothing it may not: each word is written only by its own
    // processor and read here as a moment-old count.
    for index in 0..<machine.pointee.count {
      interrupts &+= unsafe (machine.pointee.processors + index).pointee.timerInterrupts
    }
    if mine >= probeRounds && theirs >= probeRounds && interrupts != 0 {
      return
    }
    let other = slot == 0 ? machine.pointee.probeProgress.1 : machine.pointee.probeProgress.0
    if slot == 0 {
      machine.pointee.probeProgress.0 &+= 1
      if other != last { machine.pointee.probeObserved.0 &+= 1 }
    } else {
      machine.pointee.probeProgress.1 &+= 1
      if other != last { machine.pointee.probeObserved.1 &+= 1 }
    }
    last = other
  }
}
