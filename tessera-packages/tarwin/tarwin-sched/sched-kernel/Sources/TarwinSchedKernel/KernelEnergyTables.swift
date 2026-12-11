import TarwinSched
import TarwinSchedEnergy

/// The boot-validated scheduler-energy tables a kernel platform publishes
/// through `KernelSchedulerPlatform`. This is the composition glue between
/// the energy package's exact firmware-derived models and the kernel's
/// static platform hooks: it validates and pins the flattened tables once,
/// then answers each hook by slicing only the cluster or CPU the scheduler
/// asked about.
///
/// The object owns nothing. Boot code keeps the CPU placement descriptions,
/// normalized performance states, coordinated domains and coordinated
/// frequency points pinned for the kernel's lifetime. Thermal ceilings and
/// hardware writes remain platform operations: pressure changes dynamically,
/// while these tables are static firmware evidence.
@safe
public struct KernelEnergyTables: @unchecked Sendable {
  private let wakeTable: EnergyWakeEvaluationTable
  private let domains: UnsafeBufferPointer<ClusterFrequencyDomain>
  private let points: UnsafeBufferPointer<FrequencyPoint>
  private let boost: FrequencyBoostPolicy

  /// Validate and pin one machine's energy tables. `domains` must be in
  /// compact cluster order and every domain's point slice must be sorted
  /// ascending, nonzero and end at the domain's maximum frequency, exactly
  /// as `buildPerformanceStateCoordination` writes it. A malformed table is
  /// rejected whole rather than letting the kernel schedule from partially
  /// trusted energy evidence.
  // Invariant: The caller keeps every buffer valid, immutable and pinned for
  // the kernel's lifetime. Validation checks each range before it is stored;
  // later slicing uses `coordinatedFrequencyPoints`, which checks the range
  // again before forming the sub-buffer.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    cpus: UnsafeBufferPointer<EnergyPlacementCPU>,
    states: UnsafeBufferPointer<CPUPerformanceState>,
    domains: UnsafeBufferPointer<ClusterFrequencyDomain>,
    points: UnsafeBufferPointer<FrequencyPoint>,
    boost: FrequencyBoostPolicy
  ) {
    let domainCount = domains.count
    guard let wakeTable = unsafe EnergyWakeEvaluationTable(cpus: cpus, states: states),
      domainCount != 0, domainCount <= 4_096
    else { return nil }
    for index in domains.indices {
      let domain = unsafe domains[index]
      guard domain.cluster == UInt32(index), domain.cpuCount != 0,
        domain.maximumFrequencyHz != 0,
        let slice = unsafe coordinatedFrequencyPoints(domain, in: points),
        slice.count != 0
      else { return nil }
      var previous = UInt64(0)
      let pointCount = slice.count
      for pointIndex in 0..<pointCount {
        let point = unsafe slice[pointIndex]
        guard point.hz > previous, point.capacity != 0 else { return nil }
        previous = point.hz
      }
      guard previous == domain.maximumFrequencyHz else { return nil }
    }
    self.wakeTable = wakeTable
    unsafe self.domains = unsafe domains
    unsafe self.points = unsafe points
    self.boost = boost
  }

  /// The kernel platform's exact frequency-domain answer for one cluster.
  /// Nil means the kernel does not drive frequency there. The returned point
  /// slice is a rebinding of the pinned coordinated table, never a copy or
  /// allocation.
  // Invariant: `cluster` is checked against the validated domain count.
  // `coordinatedFrequencyPoints` proves the output slice lies wholly inside
  // the pinned flattened table.
  @_semantics("tarwin.context.any")
  public func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? {
    guard cluster < UInt32(unsafe domains.count) else { return nil }
    let domain = unsafe domains[Int(cluster)]
    guard let slice = unsafe coordinatedFrequencyPoints(domain, in: points) else { return nil }
    return unsafe KernelFrequencyDomain(points: slice, boost: boost)
  }

  /// Evaluate one CPU for a wake or balancing demand. `thermalCeilingHz` is
  /// supplied by the platform at the instant of evaluation, normally by
  /// forwarding `KernelSchedulerPlatform.thermalCeilingHz(cluster:)`; the
  /// static boot table itself never caches pressure.
  // Invariant: `wakeTable` was validated at initialization and itself checks
  // the CPU index and its pinned slice before reading state evidence.
  @_semantics("tarwin.context.any")
  public func wakeEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHz: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    wakeTable.wakeEvaluation(
      cpu: cpu, demandPpb: demandPpb, thermalCeilingHzForCluster: thermalCeilingHz)
  }
}

/// A kernel scheduler platform whose frequency-domain and wake-energy hooks
/// come from the same boot-validated energy tables. The conforming platform
/// still implements the dynamic operations itself: the thermal ceiling,
/// work-interval demand and hardware frequency write are policy and device
/// state, not static table evidence.
///
/// The table property must be cheap to read and must refer to pinned storage;
/// normally it is a `let` or immutable static initialized before the
/// scheduler starts. These extension methods are allocation-free and bounded:
/// one domain slice, plus the one CPU evaluation performed by the energy
/// table.
public protocol KernelEnergyAwareSchedulerPlatform: KernelSchedulerPlatform {
  /// The machine's boot-validated scheduler-energy evidence.
  @_semantics("tarwin.context.any")
  static var energyTables: KernelEnergyTables { get }
}

extension KernelEnergyAwareSchedulerPlatform {
  @_semantics("tarwin.context.any")
  public static func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? {
    energyTables.frequencyDomain(cluster: cluster)
  }

  @_semantics("tarwin.context.any")
  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32
  ) -> SchedulerWakeEnergyEvaluation? {
    energyTables.wakeEvaluation(cpu: cpu, demandPpb: demandPpb) { cluster in
      thermalCeilingHz(cluster: cluster)
    }
  }

  /// The scheduler-pressure-aware form. The supplied ceiling is already the
  /// intersection of the platform ceiling and the persistent scheduler
  /// reaction, so the pinned table evaluates exactly the machine state the
  /// frequency pass enforces.
  @_semantics("tarwin.context.any")
  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    energyTables.wakeEvaluation(
      cpu: cpu, demandPpb: demandPpb,
      thermalCeilingHz: thermalCeilingHzForCluster)
  }
}
