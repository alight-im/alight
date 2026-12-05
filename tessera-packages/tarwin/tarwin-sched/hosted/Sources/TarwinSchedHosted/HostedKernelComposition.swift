import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedKernel
import TarwinTime

/// The pinned bytes of one composed scheduler. This non-generic owner is
/// what an idle CPU closure retains: the composition's generic owner type is
/// only static kernel wiring and need not cross the CPU boundary.
private final class PinnedKernelSchedulerStorage: @unchecked Sendable {
  let bytes: UnsafeMutableRawBufferPointer

  init(byteCount: Int) {
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 64)
  }

  deinit {
    bytes.deallocate()
  }
}

/// The owner fault endpoint as a sendable object a CPU-entry closure can
/// carry. The endpoint itself remains the owner's exact kernel fault path.
private final class HostedKernelEntryFaultHandler<Owner: HostedKernelSchedulerOwner>:
  @unchecked Sendable
{
  func fault(_ fault: KernelSchedulerFault) -> Never { Owner.fault(fault) }
}

/// A hosted kernel scheduler composed in memory the composition itself pins.
///
/// Boot otherwise had to repeat the same fragile sequence by hand: derive
/// exactly one processor description per hosted CPU, size
/// `KernelScheduler.storageBytes` with the same thread, timer and wait-edge
/// geometry, pin the bytes for the scheduler's lifetime, and compose the
/// machine boundary whose frequency, idle, accounting and deep-timer hooks
/// come from the owner. This type makes that sequence one validated boot
/// operation. The scheduler value it publishes may be copied because every
/// copy names the same pinned storage; the composition object must stay
/// alive for the kernel's lifetime.
///
/// The owner remains the kernel object graph: thread records, placement
/// facts, clock objects, timer lanes, accounting objects and fault policy
/// are not duplicated here. Construction is deliberately allocation-based
/// hosted boot composition; target kernels reserve their scheduler memory
/// from their own boot allocator and call `KernelScheduler.compose`
/// directly with the same geometry.
public final class HostedKernelSchedulerComposition<Owner: HostedKernelSchedulerOwner>:
  @unchecked Sendable
{
  public typealias Platform = HostedKernelSchedulerPlatform<Owner>
  public typealias Scheduler = KernelScheduler<Platform>

  /// The composed scheduler. Copies name this same scheduler.
  public let scheduler: Scheduler
  public let threadsPerCPU: Int
  public let timerSlotsPerCPU: Int
  public let waitEdges: Int

  /// The pinned storage `scheduler` was composed in. It is never exposed:
  /// exposing it would let a caller invalidate the composition's lifetime
  /// rule while virtual CPUs are running.
  private let storage: PinnedKernelSchedulerStorage

  /// The entry address secondary CPUs are started at. It names the
  /// composition's pinned kernel memory, as the trampoline's physical
  /// address names kernel memory on hardware: the value only has to be
  /// aligned, unique and stable for the kernel's lifetime, which the
  /// pinned storage's base is.
  public let secondaryEntryAddress: UInt64

  /// The rendezvous arriving secondaries write themselves into.
  private let rendezvous: SecondaryBootRendezvous

  /// Every CPU's pinned block, replicated in one layout.
  private let perCPUBlocks: HostedKernelPerCPUBlocks
  /// The machine-entropy key source every CPU draws its pointer keys from
  /// at its entry.
  private let entryKeys: HostedKernelEntryKeySource

  /// Compose the hosted machine's scheduler. Nil when the machine and its
  /// scheduler tables disagree, the feature and efficiency vectors do not
  /// have exactly one entry per CPU, the owner's clocks cannot read the
  /// machine's present counter, the machine lacks the mandatory entropy
  /// source of section 5.2, or the scheduler refuses the geometry.
  ///
  /// `features` and `efficiency` are boot's processor facts because the
  /// hosted frequency and core tables do not carry instruction requirements
  /// or the section 12.6 efficiency class. The clock pointer must remain
  /// pinned and owned by the kernel for the scheduler's lifetime.
  public init?(
    threadsPerCPU: Int, timerSlotsPerCPU: Int, waitEdges: Int = 0,
    features: [UInt64], efficiency: [Bool], clocks: UnsafePointer<SystemClocks>,
    policy: KernelSchedulerPolicy = KernelSchedulerPolicy()
  ) {
    let machine = Owner.machine
    let counter = machine.counter()
    guard machine.cpuCount > 0,
      let cpus = Owner.schedulerTables.kernelSchedulerCPUs(
        features: features, efficiency: efficiency),
      cpus.count == machine.cpuCount,
      let bytes = Scheduler.storageBytes(
        cpus: machine.cpuCount, threadsPerCPU: threadsPerCPU,
        timerSlots: timerSlotsPerCPU, waitEdges: waitEdges),
      let time = clocks.pointee.read(counter: counter)
    else { return nil }

    let storage = PinnedKernelSchedulerStorage(byteCount: bytes)
    let composed = cpus.withUnsafeBufferPointer { cpus in
      Scheduler.compose(
        in: storage.bytes, cpus: cpus, clocks: clocks,
        threadsPerCPU: threadsPerCPU, timerSlots: timerSlotsPerCPU,
        waitEdges: waitEdges, now: time.monotonic, policy: policy,
        machine: { cpu in Platform.machine(on: cpu) })
    }
    guard let scheduler = composed,
      let perCPUBlocks = HostedKernelPerCPUBlocks(cpuCount: machine.cpuCount),
      let entryKeys = HostedKernelEntryKeySource(machine: machine)
    else { return nil }

    // Declare the kernel entry firmware sends started CPUs to before any
    // start can be requested, exactly as the trampoline is in place before
    // the first `CPU_ON` on hardware. The entry's first kernel code installs
    // the CPU's pointer keys and execution controls (section 6.7), then its
    // per-CPU base (section 8.4); the CPU's rendezvous write records that
    // established state, and only then does the CPU become the scheduler's
    // idle context. The closure intentionally retains the pinned storage and
    // entry objects, so they cannot be released under a running CPU, and it
    // does not retain the composition: the machine's entry table keeps it
    // for the machine's lifetime either way.
    guard let base = storage.bytes.baseAddress else { return nil }
    let entry = UInt64(UInt(bitPattern: base))
    let rendezvous = SecondaryBootRendezvous(cpuCount: machine.cpuCount)
    let faultHandler = HostedKernelEntryFaultHandler<Owner>()
    guard machine.declareSecondaryEntry(at: entry, { context in
      _ = storage
      let cpu = Int(truncatingIfNeeded: context)
      let record = Self.performKernelEntry(
        forCPU: cpu, machine: machine, blocks: perCPUBlocks, keys: entryKeys,
        fault: { fault in faultHandler.fault(fault) })
      rendezvous.arrive(cpu: cpu, entry: record)
      scheduler.idle()
    })
    else { return nil }

    self.scheduler = scheduler
    self.threadsPerCPU = threadsPerCPU
    self.timerSlotsPerCPU = timerSlotsPerCPU
    self.waitEdges = waitEdges
    self.storage = storage
    self.secondaryEntryAddress = entry
    self.rendezvous = rendezvous
    self.perCPUBlocks = perCPUBlocks
    self.entryKeys = entryKeys
  }

  /// The kernel-entry sequence every CPU runs before it may execute any
  /// other kernel code: fresh pointer keys from the machine's entropy
  /// instruction, every execution control the hardware provides, then the
  /// CPU's fixed per-CPU base. Any failure is a broken or unsupported
  /// machine composition and is the kernel owner's fault, never a silently
  /// weakened CPU.
  static func performKernelEntry(
    forCPU cpu: Int, machine: HostedMachine, blocks: HostedKernelPerCPUBlocks,
    keys entryKeys: HostedKernelEntryKeySource,
    fault: (KernelSchedulerFault) -> Never
  ) -> HostedKernelEntryRecord {
    guard cpu >= 0, cpu < machine.cpuCount, machine.currentCPU == cpu,
      let pointerKeys = entryKeys.keys(),
      machine.installPointerKeys(pointerKeys),
      machine.setExecutionControls(.all),
      let perCPUBase = blocks.base(forCPU: cpu),
      machine.installPerCPUBase(perCPUBase)
    else { fault(.machineCompositionInvalid) }
    return HostedKernelEntryRecord(
      cpu: cpu, perCPUBase: UInt64(perCPUBase), executionControls: .all,
      pointerKeysInstalled: true)
  }

  /// Run the boot CPU's entry sequence without entering idle. This is the
  /// operation `enterBootCPU` composes; hosted validation uses it to inspect
  /// the established state before the point of no return.
  func performBootKernelEntry() -> HostedKernelEntryRecord {
    Self.performKernelEntry(
      forCPU: 0, machine: Owner.machine, blocks: perCPUBlocks, keys: entryKeys,
      fault: { fault in Owner.fault(fault) })
  }

  /// Enter the boot processor into the same kernel CPU sequence a firmware
  /// started secondary runs, then make it the scheduler's boot idle context.
  /// This is where boot ends after it has composed the kernel and started
  /// the secondaries: the boot CPU is never started through firmware because
  /// it is already executing the kernel.
  public func enterBootCPU() -> Never {
    guard Owner.machine.currentCPU == 0 else { Owner.fault(.processorMissing) }
    _ = performBootKernelEntry()
    scheduler.idle()
  }

  /// The logical processor number in one CPU's pinned block.
  func perCPUProcessorNumber(forCPU cpu: Int) -> UInt64? {
    perCPUBlocks.processorNumber(forCPU: cpu)
  }

  /// Start every secondary processor through the machine's start firmware
  /// (Tarwin.md section 6.7). Each start is one asynchronous firmware call:
  /// it returns once firmware has accepted it, and the CPU arrives at the
  /// entry some time later, in parallel with the others and with the boot
  /// CPU. Nothing here waits for an arrival — boot learns of arrivals from
  /// the rendezvous through `awaitSecondaryArrivals`, never from the start
  /// calls, exactly as on hardware. The boot processor is not started here
  /// because it is already the kernel entry context; it composes boot state
  /// and then enters `scheduler.idle()` itself.
  ///
  /// Must run on a CPU of the machine, as the firmware call must; a caller
  /// executing for no CPU reads firmware's own refusal in the answers
  /// rather than a composed one. The answers are exact per-CPU evidence in
  /// CPU order: a CPU firmware refused or failed is boot's evidence for
  /// continuing without it, and the others are started regardless.
  @discardableResult
  public func startSecondaryCPUs() -> [SecondaryCPUStart] {
    var starts: [SecondaryCPUStart] = []
    guard scheduler.cpuCount > 1 else { return starts }
    starts.reserveCapacity(scheduler.cpuCount - 1)
    for cpu in 1..<scheduler.cpuCount {
      let status = Owner.machine.startCPU(cpu, entry: secondaryEntryAddress, context: UInt64(cpu))
      if status == .success { rendezvous.expect(cpu: cpu) }
      starts.append(SecondaryCPUStart(cpu: cpu, status: status))
    }
    return starts
  }

  /// Wait until every CPU firmware accepted a start for has recorded its
  /// own arrival at the kernel entry, or until the machine counter passes
  /// `deadline` ticks. This is boot's rendezvous read: the evidence is what
  /// the arriving CPUs wrote, in the order they wrote it, and a CPU missing
  /// past the deadline is one boot continues without. Firmware's `success`
  /// answer is never arrival evidence, and neither is the CPU's power
  /// state: the entry write is the only exact fact, as on hardware.
  public func awaitSecondaryArrivals(deadline: UInt64) -> SecondaryArrivalEvidence {
    rendezvous.waitForArrivals(deadline: deadline, counter: { Owner.machine.counter() })
  }
}
