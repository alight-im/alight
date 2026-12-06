import TarwinSched
import TarwinSchedEnergy

/// The exact energy-placement classes of one kernel machine, derived once at
/// boot and pinned for the kernel's lifetime.
///
/// `KernelSchedulerCPU.energyPlacementClass` is not an arbitrary partition:
/// zero means that no normalized performance-state evidence is composed,
/// while every nonzero identifier promises that the CPUs carrying it are
/// interchangeable for the exact wake-energy evaluation. This object is the
/// allocation-free boot proof behind that promise. It compares normalized
/// state tables by content, not by their positions in flattened storage, so
/// two CPUs that publish the same firmware table share one class while a
/// one-record difference splits them. Feature bits, capacity, static energy,
/// efficiency, isolation and frequency-cluster identity are deliberately
/// conservative inputs as well: they may split a class further than the bare
/// evaluation needs, and the SMP coordinator's independent static comparison
/// keeps those hard placement facts authoritative.
///
/// The builder writes compact class identifiers in first-appearance order
/// and then shifts them by one. Zero is therefore always available as the
/// unrefined value documented by `KernelSchedulerCPU`, while identifiers
/// `1...classCount` are exact energy evidence. The grouped member arrays are
/// retained as audit and composition evidence; the scheduler's own placement
/// board performs the dynamic bounded member selection.
@safe
public struct KernelEnergyPlacementClasses: @unchecked Sendable {
  /// Processors classified. This is the kernel's CPU order.
  public let cpuCount: Int
  /// Distinct exact energy-placement classes. Public class identifiers are
  /// `1...classCount`.
  public let classCount: Int

  private let classOfCPU: UnsafeBufferPointer<UInt16>
  private let members: UnsafeBufferPointer<UInt16>
  private let memberOffsets: UnsafeBufferPointer<UInt32>
  private let memberCounts: UnsafeBufferPointer<UInt32>
  private let representativeOfClass: UnsafeBufferPointer<UInt16>

  /// Build the classes from matching machine and energy descriptions.
  ///
  /// `machineCPUs` is the scheduler topology before energy refinement, so
  /// every `energyPlacementClass` in it must still be zero. `energyCPUs` is
  /// the same machine in the same CPU order, with each CPU's normalized
  /// performance-state range in `states`. The initializer rejects mismatched
  /// counts or contradictory per-CPU facts rather than letting boot wire a
  /// table for one machine into placement for another.
  ///
  /// `keys` is caller-pinned scratch. `classOfCPU`, `members`,
  /// `memberOffsets`, `memberCounts` and `representativeOfClass` are
  /// caller-pinned output storage, each with room for at least one element
  /// per CPU. After a successful build the output storage belongs to this
  /// object and must remain immutable. Nil means the input machine or the
  /// storage is malformed; nothing is partially published.
  // Invariant: The caller keeps every input and output buffer valid and
  // pinned. Validation checks counts before writing. CPU and class indexes
  // are derived from buffers whose counts were checked, state ranges are
  // validated by the energy classifier before content is read, and no write
  // reaches outside caller-owned output storage.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    machineCPUs: UnsafeBufferPointer<KernelSchedulerCPU>,
    energyCPUs: UnsafeBufferPointer<EnergyPlacementCPU>,
    states: UnsafeBufferPointer<CPUPerformanceState>,
    keys: UnsafeMutableBufferPointer<EnergyPlacementClassKey>,
    classOfCPU: UnsafeMutableBufferPointer<UInt16>,
    members: UnsafeMutableBufferPointer<UInt16>,
    memberOffsets: UnsafeMutableBufferPointer<UInt32>,
    memberCounts: UnsafeMutableBufferPointer<UInt32>,
    representativeOfClass: UnsafeMutableBufferPointer<UInt16>
  ) {
    let cpuCount = machineCPUs.count
    guard cpuCount != 0, cpuCount <= 4_096, energyCPUs.count == cpuCount,
      keys.count >= cpuCount, classOfCPU.count >= cpuCount,
      members.count >= cpuCount, memberOffsets.count >= cpuCount,
      memberCounts.count >= cpuCount, representativeOfClass.count >= cpuCount
    else { return nil }

    for cpu in machineCPUs.indices {
      let machine = unsafe machineCPUs[cpu]
      let energy = unsafe energyCPUs[cpu]
      // These are the facts copied into the classification key. Rejecting
      // disagreement here prevents a boot composition from accidentally
      // classifying one firmware/machine description while handing another
      // to the scheduler. The dynamic CpuOffer fields (online, load, idle,
      // headroom and sibling job) are deliberately not compared: they are
      // runtime evidence, not boot identity.
      guard machine.energyPlacementClass == 0,
        machine.cluster == energy.cluster,
        machine.features == energy.offer.features,
        machine.capacity == energy.offer.capacity,
        machine.energy == energy.offer.energy,
        machine.efficiency == energy.offer.efficiency,
        machine.capacity != 0
      else { return nil }
      unsafe keys[cpu] = EnergyPlacementClassKey(
        features: machine.features,
        capacity: machine.capacity,
        energy: machine.energy,
        efficiency: machine.efficiency,
        isolatedSiblings: energy.offer.isolatedSiblings,
        cluster: machine.cluster,
        stateOffset: energy.states.offset,
        stateCount: energy.states.count)
    }

    let build = unsafe buildEnergyPlacementClassesComparingStates(
      keys: UnsafeBufferPointer(keys), states: states,
      classOfCPU: classOfCPU, members: members,
      memberOffsets: memberOffsets, memberCounts: memberCounts,
      representativeOfClass: representativeOfClass)
    guard case .built(let classCount) = build, classCount > 0,
      classCount <= Int(UInt16.max)
    else { return nil }

    // The energy package's builder numbers classes from zero for array
    // indexing. `KernelSchedulerCPU` reserves zero for the unrefined
    // composition, so the public kernel identifiers start at one. The member
    // grouping does not depend on this translation: class `id` occupies the
    // arrays at `id - 1`.
    for cpu in 0..<cpuCount {
      unsafe classOfCPU[cpu] = classOfCPU[cpu] &+ 1
    }

    self.cpuCount = cpuCount
    self.classCount = classCount
    unsafe self.classOfCPU = unsafe UnsafeBufferPointer(classOfCPU)
    unsafe self.members = unsafe UnsafeBufferPointer(members)
    unsafe self.memberOffsets = unsafe UnsafeBufferPointer(memberOffsets)
    unsafe self.memberCounts = unsafe UnsafeBufferPointer(memberCounts)
    unsafe self.representativeOfClass = unsafe UnsafeBufferPointer(representativeOfClass)
  }

  /// The nonzero exact energy-placement class of one kernel CPU, or nil for
  /// an index outside the classified machine. This value is ready to publish
  /// in `KernelSchedulerCPU.energyPlacementClass`.
  // Invariant: `cpu` is checked against the count fixed by the validated
  // initializer before the pinned class array is read.
  @_semantics("tarwin.context.any")
  public func placementClass(ofCPU cpu: Int) -> UInt16? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe classOfCPU[cpu]
  }

  /// The first kernel CPU of a public class identifier. The representative
  /// is stable because classes and member lists are both formed in CPU order.
  // Invariant: `classID` is converted to a zero-based class index only after
  // its nonzero public range is checked; the representative array then has
  // one valid entry per class.
  @_semantics("tarwin.context.any")
  public func representative(ofClass classID: UInt16) -> Int? {
    guard classID != 0, Int(classID) <= classCount else { return nil }
    return Int(unsafe representativeOfClass[Int(classID) - 1])
  }

  /// The kernel CPU indexes of one public class in stable machine order.
  /// This is audit and composition evidence; wake selection remains the
  /// scheduler placement board's bounded dynamic operation.
  // Invariant: The class identifier is range-checked before the member
  // slicing helper receives its corresponding zero-based index. The helper
  // validates offset and count against the pinned grouped storage.
  @_semantics("tarwin.context.any")
  public func members(ofClass classID: UInt16) -> UnsafeBufferPointer<UInt16>? {
    guard classID != 0, Int(classID) <= classCount else { return nil }
    return unsafe energyPlacementClassMembers(
      class: Int(classID) - 1, members: members,
      memberOffsets: memberOffsets, memberCounts: memberCounts,
      classCount: classCount)
  }

  /// Whether a finished scheduler topology carries exactly these class
  /// identifiers. Boot uses this immediately before `KernelScheduler.compose`:
  /// a topology that dropped the assignment, double-assigned it or reordered
  /// its CPUs after classification is rejected rather than letting a wake
  /// evaluation representative stand for a non-equivalent CPU.
  // Invariant: The input count is checked before elements are read; class
  // values are compared, not trusted as indexes.
  @_semantics("tarwin.context.any")
  public func matchesSchedulerCPUs(
    _ cpus: UnsafeBufferPointer<KernelSchedulerCPU>
  ) -> Bool {
    guard cpus.count == cpuCount else { return false }
    for cpu in cpus.indices {
      let expected = unsafe classOfCPU[cpu]
      guard unsafe cpus[cpu].energyPlacementClass == expected
      else { return false }
    }
    return true
  }

  /// Copy one base scheduler CPU description with its exact energy class
  /// installed. Nil for an out-of-range CPU or a base description whose other
  /// energy class is already nonzero; boot must not overwrite evidence it
  /// cannot distinguish from a prior assignment.
  // Invariant: `cpu` is checked against the validated machine count before
  // the class table is read. The result is a value copy; no input storage is
  // retained or written.
  @_semantics("tarwin.context.any")
  public func schedulerCPU(
    _ base: KernelSchedulerCPU, at cpu: Int
  ) -> KernelSchedulerCPU? {
    guard cpu >= 0, cpu < cpuCount, base.energyPlacementClass == 0 else { return nil }
    return KernelSchedulerCPU(
      cluster: base.cluster, features: base.features,
      capacity: base.capacity, energy: base.energy,
      efficiency: base.efficiency, core: base.core,
      vulnerableToSiblingLeak: base.vulnerableToSiblingLeak,
      energyPlacementClass: unsafe classOfCPU[cpu])
  }
}

/// One fail-closed boot composition of the scheduler kernel's energy machine.
///
/// This is the narrow bridge between three artifacts that must describe the
/// same boot machine: the scheduler's CPU descriptions, the pinned normalized
/// performance-state table used for wake evaluation and frequency control,
/// and the exact energy-placement classes. It builds both pinned table forms
/// first, derives the classes from matching machine and energy descriptions,
/// and only then writes finished `KernelSchedulerCPU` values into
/// caller-pinned scheduler storage. Every finished CPU carries a nonzero
/// exact class; zero remains reserved for platforms that intentionally have
/// no energy evaluation at all.
///
/// The composition owns no memory. Boot pins the firmware-derived input
/// storage, classification output storage and finished scheduler CPU storage
/// for the kernel lifetime. `keys` is initialization scratch and need not be
/// inspected afterwards; all other output buffers are live evidence retained
/// through `placementClasses`, `tables` or `schedulerCPUs`.
@safe
public struct KernelEnergyBootComposition: @unchecked Sendable {
  /// The frequency-domain and wake-evaluation hooks composed from the same
  /// normalized machine evidence.
  public let tables: KernelEnergyTables
  /// The exact class proof used to fill the scheduler topology.
  public let placementClasses: KernelEnergyPlacementClasses

  private let schedulerCPUBuffer: UnsafeBufferPointer<KernelSchedulerCPU>

  /// The finished scheduler topology in kernel CPU order. Boot passes this
  /// buffer to `KernelScheduler.compose`; it must not edit it afterwards.
  // Invariant: The buffer was count-checked and fully initialized before the
  // composition was constructed, and its owner keeps it pinned.
  @_semantics("tarwin.context.any")
  public var schedulerCPUs: UnsafeBufferPointer<KernelSchedulerCPU> {
    unsafe schedulerCPUBuffer
  }

  /// Build the complete energy-aware boot machine.
  ///
  /// `machineCPUs`, `energyCPUs` and `states` have the same meaning as in
  /// `KernelEnergyPlacementClasses`. `domains`, `points` and `boost` have the
  /// same meaning as in `KernelEnergyTables`. `schedulerCPUStorage` is output
  /// storage with exactly one element per CPU. The remaining classification
  /// buffers have the meanings documented on `KernelEnergyPlacementClasses`.
  /// Output storage must not overlap input storage. Nil means any table,
  /// range, correspondence or storage fact is malformed; because scheduler
  /// CPUs are written only after both pinned objects validate, failure never
  /// publishes half of a machine.
  // Invariant: The caller keeps every input and output buffer valid and
  // pinned. Counts are checked before output writes. Every output scheduler
  // CPU index is below the checked count, and the composition is constructed
  // only after a final exact comparison of every written class.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    machineCPUs: UnsafeBufferPointer<KernelSchedulerCPU>,
    energyCPUs: UnsafeBufferPointer<EnergyPlacementCPU>,
    states: UnsafeBufferPointer<CPUPerformanceState>,
    domains: UnsafeBufferPointer<ClusterFrequencyDomain>,
    points: UnsafeBufferPointer<FrequencyPoint>,
    boost: FrequencyBoostPolicy,
    schedulerCPUStorage: UnsafeMutableBufferPointer<KernelSchedulerCPU>,
    classificationKeys: UnsafeMutableBufferPointer<EnergyPlacementClassKey>,
    classOfCPU: UnsafeMutableBufferPointer<UInt16>,
    members: UnsafeMutableBufferPointer<UInt16>,
    memberOffsets: UnsafeMutableBufferPointer<UInt32>,
    memberCounts: UnsafeMutableBufferPointer<UInt32>,
    representativeOfClass: UnsafeMutableBufferPointer<UInt16>
  ) {
    guard schedulerCPUStorage.count == machineCPUs.count else { return nil }
    guard let tables = unsafe KernelEnergyTables(
      cpus: energyCPUs, states: states, domains: domains,
      points: points, boost: boost),
      let placementClasses = unsafe KernelEnergyPlacementClasses(
        machineCPUs: machineCPUs, energyCPUs: energyCPUs, states: states,
        keys: classificationKeys, classOfCPU: classOfCPU, members: members,
        memberOffsets: memberOffsets, memberCounts: memberCounts,
        representativeOfClass: representativeOfClass)
    else { return nil }

    for cpu in machineCPUs.indices {
      let machine = unsafe machineCPUs[cpu]
      guard let classified = placementClasses.schedulerCPU(machine, at: cpu)
      else { return nil }
      unsafe schedulerCPUStorage[cpu] = classified
    }
    guard placementClasses.matchesSchedulerCPUs(
      unsafe UnsafeBufferPointer(schedulerCPUStorage))
    else { return nil }

    self.tables = tables
    self.placementClasses = placementClasses
    unsafe self.schedulerCPUBuffer = unsafe UnsafeBufferPointer(schedulerCPUStorage)
  }
}
