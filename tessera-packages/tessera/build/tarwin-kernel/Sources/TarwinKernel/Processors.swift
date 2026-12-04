import TarwinBoot
import TarwinImage
import TarwinMM

// The processors stage (Tarwin §6.7): the processors firmware describes,
// and the start of every one but the boot processor.
//
//   enumeration   at the memory stage, before anything is sized per
//                 processor: the architecture reads firmware's inventory
//                 into `KernelProcessorTable`. Index 0 is the boot
//                 processor.
//   start         before the heap stage, one processor at a time, so every
//                 online processor has published the machine-wide feature
//                 evidence memory tagging needs: a guarded idle stack
//                 and exception stack in the kernel-stacks range,
//                 a control block in the processor's slot of the
//                 per-CPU range and a start page, then the architecture's
//                 firmware call (PSCI `CPU_ON` on aarch64, SBI HSM
//                 `hart_start` on rv64). The processor installs its security
//                 features and the machine's translation regime before it
//                 runs any other kernel code, takes its traps and interrupt
//                 controller state, reports itself online and becomes the
//                 idle thread of its own run queue; its first thread wakes
//                 the startup thread across processors (IM-041).
//
// An architecture whose start is not composed enumerates the boot processor
// alone, and the stage is then reached with one processor online.

/// Processors the composition's tables hold. A machine that describes more
/// runs on its boot processor (IM-039).
let composedProcessorLimit = 64

/// The machine's processors as firmware names them.
struct KernelProcessorTable {
  /// Processors enumerated; the per-processor structures are sized for it.
  var count = 1
  /// Firmware's identifier of each: the MPIDR affinity fields on aarch64,
  /// the hart identifier on rv64.
  var hardwareIDs = InlineArray<64, UInt64>(repeating: 0)
  /// Nonzero once the processor has reported itself online. Written by that
  /// processor alone, once; the boot processor's is set by the stage.
  var online = InlineArray<64, UInt64>(repeating: 0)
  /// The interrupt controller's per-processor frames, kept by the boot
  /// processor's timer start for the processors started after it.
  var controllerFrames: UInt64 = 0
  var controllerFrameBytes: UInt64 = 0
  /// Each started processor's start page, through the direct map: where
  /// the architecture leaves what the processor reads once it runs in the
  /// kernel's address space.
  /// rv64: each processor's supervisor interrupt file (IMSIC), mapped.
  var interruptFiles = InlineArray<64, UInt64>(repeating: 0)
  /// aarch64: nonzero when the interrupt controller takes range selectors
  /// in a software-generated interrupt's target (GICD_TYPER.RSS).
  var rangeSelectors: UInt64 = 0
  var startPages = InlineArray<64, UInt64>(repeating: 0)
  #if arch(x86_64)
    /// The x64 start mechanism's frames, reserved at the memory stage
    /// before the allocator saw the map: the real-mode trampoline frame
    /// below 1 MiB and the secondary root frame below 4 GiB. Zero where no
    /// suitable memory exists, which degrades the machine to its boot
    /// processor (IM-051).
    var x64TrampolinePhysical: UInt64 = 0
    var x64SecondaryRootPhysical: UInt64 = 0
    /// The frames of the secondary root's identity chain (PDPT, PD, PT),
    /// allocated once while processors start and never handed back.
    var x64IdentityTables = InlineArray<3, UInt64>(repeating: 0)
    /// Each started processor's idle-thread ordinary stack top, exception
    /// stack top and shadow token, by index: the trampoline hands the entry
    /// only the processor's APIC identifier, so the start placement is kept
    /// here for the processor to find itself.
    var x64ThreadStackTops = InlineArray<64, UInt64>(repeating: 0)
    var x64ExceptionStackTops = InlineArray<64, UInt64>(repeating: 0)
    var x64ShadowTokens = InlineArray<64, UInt64>(repeating: 0)
    /// Physical address of the machine's validated ACPI multiprocessor
    /// wakeup mailbox, zero when the MADT publishes none the kernel may
    /// use or its page is not ACPI NVS memory in the handed-off map.
    var x64WakeupMailboxPhysical: UInt64 = 0
    /// The boot processor's feature snapshot, taken before processors
    /// start; a started processor whose own differs never comes online.
    var x64BootFeatures = InlineArray<36, UInt64>(repeating: 0)
  #endif
  #if arch(riscv64)
    /// The hart's own validated discovery evidence, written by that hart
    /// before it publishes `featureEvidence`: the raw optional-feature set
    /// and architectural vector-register byte count. Machine-wide answers
    /// are intersections and uniformity checks of these words.
    var rvOptionalFeatures = InlineArray<64, UInt64>(repeating: 0)
    var rvVectorLengths = InlineArray<64, UInt64>(repeating: 0)
  #endif
  #if arch(arm64)
    /// The processor's own decoded evidence, written by that processor before
    /// it publishes `featureEvidence` in its scheduling state. Optional
    /// features are the architecture package's raw bit set; the widths are
    /// its decoded bit counts. Machine-wide answers are intersections and
    /// minima of these words, never the boot processor's alone.
    var armOptionalFeatures = InlineArray<64, UInt64>(repeating: 0)
    var armASIDBits = InlineArray<64, UInt64>(repeating: 0)
    var armPhysicalAddressBits = InlineArray<64, UInt64>(repeating: 0)
  #endif
}

/// Where a started processor runs.
struct ProcessorPlacement {
  let index: Int
  let hardwareID: UInt64
  /// Its idle stack: the stack it waits for interrupts on.
  let threadStackTop: UInt64
  let exceptionStackTop: UInt64
  let controlBlock: UInt64
  /// One zeroed frame the architecture's start protocol owns, through the
  /// direct map and as firmware is told of it.
  let startPage: UInt64
  let startPagePhysical: UInt64
}

/// The index of the processor running this code: its control block's slot
/// in the per-CPU range. Zero before the processor has a block there.
@_semantics("tarwin.context.any")
func currentProcessorIndex() -> Int {
  guard let record = bootRecord(), let layout = record.pointee.layout else { return 0 }
  let block = archControlBlock()
  let base = layout.perCPUBase
  guard block >= base, block - base < layout.perCPUBytes else { return 0 }
  let index = Int((block - base) / perCPUSlotBytes)
  return index < composedProcessorLimit ? index : 0
}

/// Whether processor `index` runs kernel code.
func processorIsOnline(_ index: Int) -> Bool {
  if index == 0 { return true }
  guard index > 0, index < composedProcessorLimit, let record = bootRecord(),
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
  else { return false }
  return memory.pointee.processors.online[index] != 0
}

#if arch(arm64) || arch(riscv64) || arch(x86_64)
  /// Stack-table owner of processor `index`'s idle stack: owner 1 is the
  /// bootstrap's first thread, owners 2 through 65 the idle stacks, and the
  /// machine-wide kernel thread table's slots follow (Scheduler.swift).
  private func idleStackOwner(_ index: Int) -> KernelStackOwner {
    .thread(2 + UInt64(index))
  }

  /// Stacks, control block and start page of processor `index`. Called with
  /// interrupts masked, as every use of the memory authorities is.
  private func placeProcessor(
    _ record: UnsafeMutablePointer<BootRecord>, memory: UnsafeMutablePointer<KernelMemory>,
    layout: KernelStartupLayout, index: Int
  ) -> ProcessorPlacement? {
    let page = layout.architecture.pageBytes
    let base = memory.pointee.nextStackBase
    let limit = layout.base(.kernelStacks) + layout.bytes(.kernelStacks)
    guard base < limit,
      let thread = memory.pointee.stacks.install(
        owner: idleStackOwner(index), base: base, shadowBytes: page),
      thread.totalBytes <= limit - base,
      let exception = memory.pointee.stacks.install(
        owner: .exception(cpu: index), base: thread.end, shadowBytes: page),
      exception.totalBytes <= limit - thread.end
    else { return nil }
    memory.pointee.nextStackBase = exception.end
    let block = layout.base(.perCPU) + UInt64(index) * perCPUSlotBytes
    let root = record.pointee.root
    let mapped = withKernelTables(record, layout: layout) { tables in
      mapFreshFrames(
        memory, tables: &tables, root: root, layout: layout, virtual: thread.dataBase,
        bytes: thread.dataBytes)
        && mapFreshFrames(
          memory, tables: &tables, root: root, layout: layout, virtual: exception.dataBase,
          bytes: exception.dataBytes)
        && mapFreshFrames(
          memory, tables: &tables, root: root, layout: layout, virtual: block,
          bytes: perCPUBlockPages * page)
    }
    let frame = memory.pointee.frames.allocate(cpu: 0, order: 0)
    guard mapped == true,
      mapFreshShadowFrames(
        record, memory: memory, layout: layout, virtual: thread.shadowBase,
        bytes: thread.shadowBytes),
      frame.ok, let alias = layout.directMapAddress(physical: frame.address),
      let zero = UnsafeMutableRawPointer(bitPattern: UInt(alias))
    else { return nil }
    zero.initializeMemory(as: UInt8.self, repeating: 0, count: Int(page))
    // Its run queue's idle thread is the code that arrives on this stack,
    // and its first thread waits on the queue (Scheduler.swift).
    guard
      prepareProcessorScheduler(
        index: index, idleStackTop: thread.shadowBase, idleShadowBase: thread.shadowBase,
        idleShadowEnd: thread.shadowBase + thread.shadowBytes)
    else { return nil }
    memory.pointee.processors.startPages[index] = alias
    return ProcessorPlacement(
      index: index, hardwareID: memory.pointee.processors.hardwareIDs[index],
      threadStackTop: thread.shadowBase, exceptionStackTop: exception.shadowBase,
      controlBlock: block, startPage: alias, startPagePhysical: frame.address)
  }

  /// How long a processor firmware accepted has to report itself online,
  /// and then to run the first thread of its run queue.
  let processorStartNanoseconds: UInt64 = 10_000_000_000

  /// Start every enumerated processor but this one and wait for each to
  /// report itself online and then to schedule: the startup thread sleeps
  /// until the processor's first thread wakes it across processors
  /// (IM-041). False refuses the boot: a processor firmware accepted that
  /// never arrives is running, or about to run, kernel code in a state
  /// nothing knows (IM-039).
  func startSecondaryProcessors(_ record: UnsafeMutablePointer<BootRecord>) -> Bool {
    guard let layout = record.pointee.layout,
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
    else { return false }
    memory.pointee.processors.online[0] = 1
    let count = memory.pointee.processors.count
    guard count > 1 else { return true }
    guard archBeginProcessorStart(record, layout: layout) else { return false }
    var index = 1
    while index < count {
      let token = archMaskInterrupts()
      let placement = placeProcessor(record, memory: memory, layout: layout, index: index)
      archRestoreInterrupts(token)
      guard let placement, archStartProcessor(record, layout: layout, placement) else {
        return false
      }
      let started = schedulerMonotonicNow()
      while memory.pointee.processors.online[index] == 0 {
        guard schedulerMonotonicNow() &- started < processorStartNanoseconds else { return false }
        relaxProcessor()
      }
      let scheduling = index
      guard
        startupThreadWaits(
          nanoseconds: processorStartNanoseconds, until: { processorIsScheduling(scheduling) })
      else { return false }
      index += 1
    }
    guard archEndProcessorStart(record, layout: layout) else { return false }
    kernelLog(.sched, .info, "every processor is online and scheduling")
    return true
  }

  /// A started processor reports itself online; it is the last thing its
  /// bring-up does before it starts its run queue.
  func reportProcessorOnline(_ index: Int) -> Bool {
    guard index > 0, index < composedProcessorLimit, let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
    else { return false }
    memory.pointee.processors.online[index] = 1
    return true
  }
#endif
