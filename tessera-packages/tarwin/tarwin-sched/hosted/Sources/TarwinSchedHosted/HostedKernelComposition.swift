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

  /// Compose the hosted machine's scheduler. Nil when the machine and its
  /// scheduler tables disagree, the feature and efficiency vectors do not
  /// have exactly one entry per CPU, the owner's clocks cannot read the
  /// machine's present counter, or the scheduler refuses the geometry.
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
    guard let scheduler = composed else { return nil }
    self.scheduler = scheduler
    self.threadsPerCPU = threadsPerCPU
    self.timerSlotsPerCPU = timerSlotsPerCPU
    self.waitEdges = waitEdges
    self.storage = storage
  }

  /// Start one virtual CPU entering the scheduler's idle context. The CPU
  /// starts with interrupts masked, exactly as the hosted machine's section
  /// 6.6 entry state requires. The returned thread handle is evidence that
  /// the CPU is already online; its body never returns while the kernel is
  /// running. The closure intentionally retains the pinned storage, so it
  /// cannot be released under a running CPU.
  @discardableResult
  public func startCPU(_ cpu: Int) -> HostedCPUThread? {
    guard cpu >= 0, cpu < scheduler.cpuCount else { return nil }
    let scheduler = self.scheduler
    let storage = self.storage
    return Owner.machine.start(cpu: cpu) {
      _ = storage
      scheduler.idle()
    }
  }

  /// Start every secondary processor. The boot processor is not started
  /// here because it is already the kernel entry context; it composes boot
  /// state and then enters `scheduler.idle()` itself. An empty result is
  /// success on a uniprocessor. Nil is a boot-fatal CPU-start failure; a
  /// CPU already started by the same boot attempt remains in the scheduler
  /// idle loop and the machine owner treats the failed boot as terminal.
  @discardableResult
  public func startSecondaryCPUs() -> [HostedCPUThread]? {
    var started: [HostedCPUThread] = []
    started.reserveCapacity(max(scheduler.cpuCount - 1, 0))
    guard scheduler.cpuCount > 1 else { return started }
    for cpu in 1..<scheduler.cpuCount {
      guard let thread = startCPU(cpu) else { return nil }
      started.append(thread)
    }
    return started
  }
}
