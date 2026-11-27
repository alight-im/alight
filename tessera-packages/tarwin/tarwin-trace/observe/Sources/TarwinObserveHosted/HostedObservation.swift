import TarwinArchHostedMachine
import TarwinCountersHosted
import TarwinObserve
import TarwinProbe
import TarwinProbeEntries
import TarwinTrace

/// The hosted machine's whole observation composition (Tarwin.md sections
/// 27.2, 27.3 and 28.2): one pinned native-probe dispatcher with a running
/// image slot for every CPU of the machine, the six kernel hook points in
/// fixed hook storage, and the per-CPU trace rings in page-aligned memory a
/// trace service can later be given as Memory objects.
///
/// Hosted code allocates. The allocations are fixed at boot and no report
/// allocates or takes a lock of this object. `registerPoint` is a startup
/// operation: the composition registers every tracepoint, exported function
/// and filter before it publishes the observer to concurrent kernel paths.
///
/// This object does not arm the instruction meter. That remains the kernel's
/// per-CPU boot action through `HostedCounters.armInstructionMeter`, so a CPU
/// with no spare instructions counter reads zero and must not have probes
/// attached (OB-093).
public final class HostedObservation: @unchecked Sendable {
  public let machine: HostedMachine
  public let counters: HostedCounters
  public let ringCapacity: UInt64
  public let additionalPoints: UInt64

  private let dispatcherBacking: UnsafeMutableRawBufferPointer
  private let dispatcherMemory: UnsafeMutablePointer<ProbeDispatcher>
  private let traceStorage: UnsafeMutableRawBufferPointer
  private let hookStorage: UnsafeMutableRawBufferPointer

  /// The kernel's observation points. Keep it as a property access in
  /// statements rather than copying it: `KernelObserver` is noncopyable and
  /// the value borrows this composition's pinned storage.
  public private(set) var observer: KernelObserver<HostedObserverPlatform>

  /// The composition's one pinned dispatcher, for an architecture port's
  /// `tarwin_probe_current_frame` and kernel-trap recovery path.
  public var dispatcher: UnsafePointer<ProbeDispatcher> { UnsafePointer(dispatcherMemory) }

  /// The identifiers of the six kernel-wide hook points.
  public var hooks: KernelHookIdentifiers { observer.hooks }

  /// Build the composition for every CPU of `machine`. `monotonic` is the
  /// composed kernel's published Monotonic clock read, ordinarily
  /// `HostedTimekeeper.now().monotonic`; it is not the raw hosted counter,
  /// which counts through system sleep. `additionalPoints` reserves hook
  /// storage beyond the six kernel-wide points. Nil when the ring geometry
  /// or point count cannot be represented.
  public init?(
    machine: HostedMachine, counters: HostedCounters, ringCapacity: UInt64,
    additionalPoints: UInt64 = 0, shadowStack: Bool = false,
    monotonic: @escaping @Sendable () -> UInt64?
  ) {
    let cpus = UInt64(machine.cpuCount)
    guard machine.cpuCount > 0,
      let dispatcherBytes = ProbeDispatcher.storageBytes(cpus: cpus),
      let traceBytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: ringCapacity),
      let hookBytes = KernelObserver<HostedObserverPlatform>.hookStorageBytes(
        additionalPoints: additionalPoints),
      dispatcherBytes <= UInt64(Int.max), traceBytes <= UInt64(Int.max),
      hookBytes <= UInt64(Int.max)
    else { return nil }

    let dispatcherBacking = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(dispatcherBytes), alignment: 16)
    let dispatcherMemory = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
    let traceStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(traceBytes), alignment: Int(KernelTraceRingLayout.pageBytes))
    let hookStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(hookBytes), alignment: MemoryLayout<ProbeHookPoint>.alignment)

    guard let dispatcher = ProbeDispatcher(
      storage: dispatcherBacking, cpus: cpus, shadowStack: shadowStack)
    else {
      dispatcherBacking.deallocate()
      dispatcherMemory.deallocate()
      traceStorage.deallocate()
      hookStorage.deallocate()
      return nil
    }
    dispatcherMemory.initialize(to: dispatcher)

    let platform = HostedObserverPlatform(
      machine: machine, counters: counters, dispatcher: UnsafePointer(dispatcherMemory),
      monotonic: monotonic)
    guard let observer = KernelObserver(
      platform: platform, cpus: cpus, ringCapacity: ringCapacity,
      traceStorage: traceStorage, hookStorage: hookStorage)
    else {
      dispatcherMemory.deinitialize(count: 1)
      dispatcherBacking.deallocate()
      dispatcherMemory.deallocate()
      traceStorage.deallocate()
      hookStorage.deallocate()
      return nil
    }

    self.machine = machine
    self.counters = counters
    self.ringCapacity = ringCapacity
    self.additionalPoints = additionalPoints
    self.dispatcherBacking = dispatcherBacking
    self.dispatcherMemory = dispatcherMemory
    self.traceStorage = traceStorage
    self.hookStorage = hookStorage
    self.observer = observer
  }

  deinit {
    dispatcherMemory.deinitialize(count: 1)
    dispatcherMemory.deallocate()
    dispatcherBacking.deallocate()
    traceStorage.deallocate()
    hookStorage.deallocate()
  }

  /// Register one more startup hook point.
  public func registerPoint(_ hook: ProbeHook) -> UInt64? {
    observer.registerPoint(hook)
  }

  /// The stable point a hook identifier names.
  public func point(_ identifier: UInt64) -> UnsafePointer<ProbeHookPoint>? {
    observer.point(identifier)
  }

  /// The pages of one CPU's ring, for the Memory object the trace service
  /// maps.
  public func ringRegion(cpu: UInt64) -> UnsafeMutableRawBufferPointer? {
    observer.trace.ringRegion(cpu: cpu)
  }

  /// Say whether a service reads the rings, forwarded to the ring set.
  public func setUnattended(_ unattended: Bool) -> Bool {
    observer.trace.setUnattended(unattended)
  }
}
