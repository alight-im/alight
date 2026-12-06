import TarwinSched

/// A pinned machine-wide table behind the scheduler kernel's wake-energy
/// evaluation hook. The table owns nothing: boot code keeps the per-CPU
/// placement descriptions and flattened normalized performance states pinned
/// for the kernel's lifetime, while thermal pressure remains dynamic and is
/// supplied at every evaluation. This keeps the scheduler hot path a bounded
/// table slice plus the exact operating-state scan of one placement class;
/// it never scans flattened firmware storage belonging to another CPU.
///
/// The table is the evaluation half of energy-aware placement. Boot code must
/// still classify CPUs with `buildEnergyPlacementClassesComparingStates` or an
/// equally exact machine-specific proof and publish each CPU's class in
/// `KernelSchedulerCPU.energyPlacementClass` (or the corresponding platform
/// reference), so the scheduler's representative CPU really is equivalent to
/// every member of its class. In the kernel composition layer that proof is
/// `KernelEnergyPlacementClasses`, normally built together with this table by
/// `KernelEnergyBootComposition`; this lower-level package deliberately keeps
/// both operations available for machine-specific boot proofs.
@safe
public struct EnergyWakeEvaluationTable: @unchecked Sendable {
  private let cpus: UnsafeBufferPointer<EnergyPlacementCPU>
  private let states: UnsafeBufferPointer<CPUPerformanceState>

  /// Validate and pin the machine table. Every non-empty state range must lie
  /// wholly inside `states`; an empty range is the explicit unmodelled-CPU
  /// representation and evaluates from the CPU's published static summary.
  /// Nil is a malformed boot table rather than permission to invent energy
  /// evidence.
  // Invariant: The caller keeps both buffers valid and pinned for the
  // scheduler's lifetime. Validation checks every range before the table is
  // constructed; later evaluation reads only the checked range of the asked
  // CPU.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    cpus: UnsafeBufferPointer<EnergyPlacementCPU>,
    states: UnsafeBufferPointer<CPUPerformanceState>
  ) {
    guard !cpus.isEmpty, cpus.count <= 4_096 else { return nil }
    for index in cpus.indices {
      let cpu = unsafe cpus[index]
      guard UInt64(cpu.states.offset) <= UInt64(states.count),
        UInt64(cpu.states.count) <= UInt64(states.count),
        UInt64(cpu.states.offset) + UInt64(cpu.states.count) <= UInt64(states.count)
      else { return nil }
      if cpu.states.count == 0 {
        guard cpu.offer.capacity != 0 else { return nil }
      }
    }
    unsafe self.cpus = unsafe cpus
    unsafe self.states = unsafe states
  }

  /// Evaluate `cpu` for `demandPpb` under `thermalCeilingHz`. The returned
  /// value is exactly the scheduler hook's evidence: whether the selected
  /// state meets demand, invariant machine capacity and exact model cost.
  /// Nil means either no such CPU or malformed input; the scheduler treats
  /// modelled-table corruption as fail-closed placement evidence.
  // Invariant: `cpu` is checked against the validated table before its
  // description is read. Range validity was proved at construction and the
  // evaluation helper checks it again before slicing.
  @_semantics("tarwin.context.any")
  public borrowing func wakeEvaluation(
    cpu: Int, demandPpb: UInt32, thermalCeilingHz: UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    let cpuCount = unsafe cpus.count
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let description = unsafe cpus[cpu]
    let candidate = EnergyPlacementCPU(
      offer: description.offer, cluster: description.cluster, states: description.states,
      thermalCeilingHz: thermalCeilingHz)
    guard let choice = unsafe evaluateEnergyPlacementCPU(
      candidate, states: states, demandPpb: demandPpb)
    else { return nil }
    return SchedulerWakeEnergyEvaluation(
      meetsDemand: choice.meetsDemand,
      machineCapacityPpb: choice.machineCapacityPpb,
      energyCost: choice.energyCost)
  }

  /// Evaluate through the machine's current cluster ceiling. This is the
  /// normal scheduler-kernel form: thermal pressure changes the ceiling
  /// without mutating the boot-pinned performance tables.
  // Invariant: Passes the validated CPU index and demand to
  // `wakeEvaluation(cpu:demandPpb:thermalCeilingHz:)`; the ceiling closure is
  // called only after the CPU index is known valid.
  @_semantics("tarwin.context.any")
  public borrowing func wakeEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    let cpuCount = unsafe cpus.count
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let cluster = unsafe cpus[cpu].cluster
    return wakeEvaluation(
      cpu: cpu, demandPpb: demandPpb,
      thermalCeilingHz: thermalCeilingHzForCluster(cluster))
  }
}
