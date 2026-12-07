import TarwinSched
import TarwinSchedEnergy

/// Static topology facts firmware publishes for one logical CPU, alongside
/// its `PerformanceCPUInput` frequency-cluster and state-range facts. CPU
/// order is the kernel's CPU order. `core` is the physical-core identity used
/// by core scheduling; `vulnerableToSiblingLeak` is machine hardening
/// evidence, not something the scheduler infers from the mere existence of
/// sibling hardware threads.
public struct KernelSchedulerFirmwareTopology: Equatable, Sendable {
  public let features: UInt64
  public let efficiency: Bool
  public let core: UInt32
  public let vulnerableToSiblingLeak: Bool

  @_semantics("tarwin.context.any")
  public init(
    features: UInt64, efficiency: Bool, core: UInt32, vulnerableToSiblingLeak: Bool
  ) {
    self.features = features
    self.efficiency = efficiency
    self.core = core
    self.vulnerableToSiblingLeak = vulnerableToSiblingLeak
  }
}

/// Why firmware-derived scheduler machine composition refused its input.
/// The boot machine is rejected whole: partial normalized tables are never a
/// scheduler machine merely because a prefix converted successfully.
public enum KernelSchedulerFirmwareCompositionFailure: Equatable, Sendable {
  case malformedStorage
  case noncompactCluster(cpu: Int, cluster: UInt32)
  case invalidStateRange(cpu: Int)
  case overlappingStateRange(cpu: Int, firstCPU: Int)
  case unusedFirmwareState(index: Int)
  case coordination(PerformanceCoordinationFailure)
  case accounting(SchedulerEnergyAccountingFailure)
  case invalidStaticModel(cpu: Int)
  case energyCompositionRefused
  case energyAccountingModelRefused
}

/// Result of one fail-closed firmware-machine build.
public enum KernelSchedulerFirmwareCompositionBuild {
  case built(KernelSchedulerFirmwareComposition)
  case refused(KernelSchedulerFirmwareCompositionFailure)
}

/// The scheduler kernel's complete firmware-derived placement and energy
/// machine.
///
/// This is the boot bridge that the earlier pieces deliberately did not
/// invent: decoded ACPI CPPC/processor-table or device-tree operating-point
/// facts enter as `PerformanceCPUInput`, `CPUFirmwareCapacity`,
/// `CPUFirmwarePowerState` and `KernelSchedulerFirmwareTopology`; the build
/// normalizes capacities and states, forms exact coordinated frequency
/// domains, derives static placement energy, constructs matching scheduler
/// and energy CPU descriptions, and finally proves exact energy-placement
/// classes through `KernelEnergyBootComposition`. Its `schedulerCPUs` are
/// therefore ready for `KernelScheduler.compose` and its `tables` are ready
/// for a `KernelEnergyAwareSchedulerPlatform`.
///
/// The object owns no memory. Every input and output buffer is caller-pinned
/// boot memory. `capacityModels`, `staticEnergyModels`, `clusterHeads` and
/// `nextCPU` remain pinned output evidence after success; classification key
/// and state-use scratch need not be inspected. On refusal the whole output
/// generation is initialization scratch and the boot composition must be
/// discarded rather than partially adopted.
@safe
public struct KernelSchedulerFirmwareComposition: @unchecked Sendable {
  /// The classified scheduler topology and platform energy hooks.
  public let energy: KernelEnergyBootComposition
  /// Exact per-frequency power evidence for section 26.5 process CPU-energy
  /// accounting, copied densely per CPU from the same normalized firmware
  /// states rather than interpolated or shared across owners.
  public let cpuEnergyAccounting: SchedulerCPUEnergyAccountingModel
  /// Flattened frequency/power points written for process energy accounting.
  public let energyAccountingPointCount: Int
  /// Clusters formed by performance-state coordination.
  public let clusterCount: Int
  /// Flattened normalized states written.
  public let normalizedStateCount: Int
  /// Flattened coordinated frequency points written.
  public let frequencyPointCount: Int
  /// Machine-normalized capacity evidence, in kernel CPU order.
  public let capacityModels: UnsafeBufferPointer<CPUCapacityModel>
  /// Static least-energy placement summaries, in kernel CPU order.
  public let staticEnergyModels: UnsafeBufferPointer<CPUStaticEnergyModel>
  /// First CPU of each compact cluster. This is the persistent chain storage
  /// produced by the coordination build.
  public let clusterHeads: UnsafeBufferPointer<UInt16>
  /// Next CPU of each processor's cluster chain, or `UInt16.max` at its end.
  public let nextCPU: UnsafeBufferPointer<UInt16>

  /// The finished scheduler topology in kernel CPU order.
  // Invariant: `energy` was constructed only after its final exact class
  // comparison; its buffer is pinned by the caller for the kernel lifetime.
  @_semantics("tarwin.context.any")
  public var schedulerCPUs: UnsafeBufferPointer<KernelSchedulerCPU> {
    unsafe energy.schedulerCPUs
  }

  // Invariant: all buffers were validated and initialized by the build that
  // constructed this value, and the caller keeps them pinned and immutable.
  @_semantics("tarwin.context.any")
  private init(
    energy: KernelEnergyBootComposition,
    cpuEnergyAccounting: SchedulerCPUEnergyAccountingModel,
    energyAccountingPointCount: Int, clusterCount: Int,
    normalizedStateCount: Int, frequencyPointCount: Int,
    capacityModels: UnsafeBufferPointer<CPUCapacityModel>,
    staticEnergyModels: UnsafeBufferPointer<CPUStaticEnergyModel>,
    clusterHeads: UnsafeBufferPointer<UInt16>,
    nextCPU: UnsafeBufferPointer<UInt16>
  ) {
    self.energy = energy
    self.cpuEnergyAccounting = cpuEnergyAccounting
    self.energyAccountingPointCount = energyAccountingPointCount
    self.clusterCount = clusterCount
    self.normalizedStateCount = normalizedStateCount
    self.frequencyPointCount = frequencyPointCount
    unsafe self.capacityModels = capacityModels
    unsafe self.staticEnergyModels = staticEnergyModels
    unsafe self.clusterHeads = clusterHeads
    unsafe self.nextCPU = nextCPU
  }

  // Invariant: `stateOwners.count` is checked against the flattened state
  // count; owner indexes are written only for indexes proved below that count
  // and always come from a CPU count bounded by UInt16's sentinel-free range.
  @_semantics("tarwin.context.any")
  private static func validateStateRanges(
    cpus: UnsafeBufferPointer<PerformanceCPUInput>,
    capacities: UnsafeBufferPointer<CPUFirmwareCapacity>, stateCount: Int,
    stateOwners: UnsafeMutableBufferPointer<UInt16>
  ) -> KernelSchedulerFirmwareCompositionFailure? {
    guard stateOwners.count >= stateCount else { return .malformedStorage }
    for index in 0..<stateCount { unsafe stateOwners[index] = UInt16.max }
    var used = 0
    for cpu in cpus.indices {
      let input = unsafe cpus[cpu]
      let count = Int(input.states.count)
      let start = Int(input.states.offset)
      guard count != 0, start >= 0, start <= stateCount, count <= stateCount - start
      else { return .invalidStateRange(cpu: cpu) }
      for index in start..<start + count {
        let owner = unsafe stateOwners[index]
        if owner == UInt16.max {
          unsafe stateOwners[index] = UInt16(cpu)
          used += 1
          continue
        }
        let first = Int(owner)
        let sameRange = unsafe cpus[first].states == input.states
        let sameCapacity = unsafe capacities[first] == capacities[cpu]
        guard sameRange, sameCapacity else {
          return .overlappingStateRange(cpu: cpu, firstCPU: first)
        }
        // One exactly shared firmware table may occupy one normalized
        // position when the capacity conversion is also identical: both CPUs
        // would write byte-identical records there. The position was already
        // counted for the first owner, and the first owner remains the proof
        // anchor for any later sharer because equality is transitive here.
      }
    }
    guard used == stateCount else {
      for index in 0..<stateCount {
        if unsafe stateOwners[index] == UInt16.max { return .unusedFirmwareState(index: index) }
      }
      return .malformedStorage
    }
    return nil
  }

  /// Build the whole firmware-derived scheduler machine. `performanceCPUs`,
  /// `capacities` and `topology` are parallel arrays in kernel CPU order;
  /// `firmwareStates` is the flattened state storage their ranges name. Every
  /// output buffer is caller-pinned. `normalizedStates` and `clusterPoints`
  /// need room for every flattened input state; the per-CPU outputs need room
  /// for every CPU; `energyAccountingRanges` needs one element per CPU and
  /// `energyAccountingPoints` needs one element for every per-CPU state
  /// reference, including one copy for each CPU sharing firmware rows;
  /// `clusterDomains` and `clusterHeads` need room for the maximum possible
  /// compact cluster count, one per CPU; `stateOwners` needs one UInt16
  /// element per flattened input state. Every output buffer's required extent
  /// is validated before that buffer is written. Input and output storage
  /// must be disjoint, and output roles must be disjoint from one another; as
  /// in the rest of the
  /// fixed-memory kernel composition layer, overlapping backing is a boot
  /// contract violation rather than something hot-path code pays to detect.
  ///
  /// Ranges must cover `firmwareStates` exactly and must not overlap except
  /// in the one case that is byte-identical after conversion: two CPUs naming
  /// exactly the same range with exactly equal capacity evidence. That case
  /// is genuine firmware table sharing, and both CPUs may use one normalized
  /// position because their table content, per-table maxima and capacity
  /// conversion are the same. Every other overlap is refused; the
  /// coordination output is position-correlated and a shared position must
  /// never become whichever normalization happened to be written last.
  // Invariant: Every buffer count is checked before writes. CPU indexes come
  // from the checked input count. State indexes are checked by
  // `validateStateRanges` and the coordination builder. The final object is
  // returned only after `KernelEnergyBootComposition` validates and classifies
  // the complete machine.
  @_semantics("tarwin.context.any")
  @unsafe public static func build(
    performanceCPUs: UnsafeBufferPointer<PerformanceCPUInput>,
    capacities: UnsafeBufferPointer<CPUFirmwareCapacity>,
    topology: UnsafeBufferPointer<KernelSchedulerFirmwareTopology>,
    firmwareStates: UnsafeBufferPointer<CPUFirmwarePowerState>,
    normalizedStates: UnsafeMutableBufferPointer<CPUPerformanceState>,
    clusterPoints: UnsafeMutableBufferPointer<FrequencyPoint>,
    energyAccountingPoints: UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>,
    energyAccountingRanges: UnsafeMutableBufferPointer<SchedulerCPUEnergyRange>,
    capacityModels: UnsafeMutableBufferPointer<CPUCapacityModel>,
    staticEnergyModels: UnsafeMutableBufferPointer<CPUStaticEnergyModel>,
    clusterDomains: UnsafeMutableBufferPointer<ClusterFrequencyDomain>,
    clusterHeads: UnsafeMutableBufferPointer<UInt16>,
    nextCPU: UnsafeMutableBufferPointer<UInt16>,
    baseSchedulerCPUs: UnsafeMutableBufferPointer<KernelSchedulerCPU>,
    energyCPUs: UnsafeMutableBufferPointer<EnergyPlacementCPU>,
    schedulerCPUStorage: UnsafeMutableBufferPointer<KernelSchedulerCPU>,
    classificationKeys: UnsafeMutableBufferPointer<EnergyPlacementClassKey>,
    classOfCPU: UnsafeMutableBufferPointer<UInt16>,
    members: UnsafeMutableBufferPointer<UInt16>,
    memberOffsets: UnsafeMutableBufferPointer<UInt32>,
    memberCounts: UnsafeMutableBufferPointer<UInt32>,
    representativeOfClass: UnsafeMutableBufferPointer<UInt16>,
    stateOwners: UnsafeMutableBufferPointer<UInt16>,
    boost: FrequencyBoostPolicy
  ) -> KernelSchedulerFirmwareCompositionBuild {
    let cpuCount = performanceCPUs.count
    guard cpuCount != 0, cpuCount <= 4_096,
      capacities.count == cpuCount, topology.count == cpuCount,
      firmwareStates.count <= Int.max - 63,
      capacityModels.count >= cpuCount, staticEnergyModels.count >= cpuCount,
      nextCPU.count >= cpuCount, baseSchedulerCPUs.count >= cpuCount,
      energyCPUs.count >= cpuCount, schedulerCPUStorage.count >= cpuCount,
      classificationKeys.count >= cpuCount, classOfCPU.count >= cpuCount,
      members.count >= cpuCount, memberOffsets.count >= cpuCount,
      memberCounts.count >= cpuCount, representativeOfClass.count >= cpuCount,
      energyAccountingRanges.count >= cpuCount,
      normalizedStates.count >= firmwareStates.count,
      clusterPoints.count >= firmwareStates.count,
      clusterDomains.count >= cpuCount, clusterHeads.count >= cpuCount,
      stateOwners.count >= firmwareStates.count
    else { return .refused(.malformedStorage) }

    // Compactness is validated before the coordination builder writes
    // normalized output. Clusters are identifiers, not discovery order, so a
    // hole would leave an unrepresented cluster number later indexed as a
    // record.
    var clusterSeen = InlineArray<64, UInt64>(repeating: 0)
    var clusterCount = 0
    var highestCluster = -1
    for cpu in performanceCPUs.indices {
      let cluster = unsafe performanceCPUs[cpu].cluster
      guard cluster < UInt32(cpuCount) else {
        return .refused(.noncompactCluster(cpu: cpu, cluster: cluster))
      }
      let word = Int(cluster) / 64
      let bit = UInt64(1) << UInt64(Int(cluster) % 64)
      if clusterSeen[word] & bit == 0 {
        clusterSeen[word] |= bit
        clusterCount += 1
      }
      highestCluster = max(highestCluster, Int(cluster))
    }
    guard clusterCount == highestCluster + 1 else {
      var noncompactCPU = 0
      for cpu in performanceCPUs.indices {
        if unsafe performanceCPUs[cpu].cluster >= UInt32(clusterCount) {
          noncompactCPU = cpu
          break
        }
      }
      return .refused(
        .noncompactCluster(
          cpu: noncompactCPU, cluster: unsafe performanceCPUs[noncompactCPU].cluster))
    }

    if let failure = unsafe validateStateRanges(
      cpus: performanceCPUs, capacities: capacities,
      stateCount: firmwareStates.count, stateOwners: stateOwners)
    { return .refused(failure) }

    let coordination = unsafe buildPerformanceStateCoordination(
      cpus: performanceCPUs, capacities: capacities, firmwareStates: firmwareStates,
      normalizedStates: normalizedStates, clusterPoints: clusterPoints,
      capacityModels: capacityModels, staticEnergyModels: staticEnergyModels,
      clusterDomains: clusterDomains, clusterHeads: clusterHeads, nextCPU: nextCPU)
    guard case .built(let formedClusters, let normalizedCount, let pointCount) = coordination,
      formedClusters == clusterCount
    else {
      if case .refused(let failure) = coordination {
        return .refused(.coordination(failure))
      }
      return .refused(.coordination(.unrepresentableClusterModel(cluster: 0)))
    }

    let accounting = unsafe buildSchedulerCPUEnergyAccountingModel(
      cpus: performanceCPUs, normalizedStates: UnsafeBufferPointer(normalizedStates),
      points: energyAccountingPoints, ranges: energyAccountingRanges)
    guard case .built(let accountingCPUs, let accountingPointCount) = accounting,
      accountingCPUs == cpuCount
    else {
      if case .refused(let failure) = accounting {
        return .refused(.accounting(failure))
      }
      return .refused(.accounting(.malformedStorage))
    }
    let allAccountingPoints = UnsafeBufferPointer(energyAccountingPoints)
    let allAccountingRanges = UnsafeBufferPointer(energyAccountingRanges)
    guard let accountingPointBase = allAccountingPoints.baseAddress,
      let accountingRangeBase = allAccountingRanges.baseAddress
    else { return .refused(.malformedStorage) }
    let accountingPointSlice = unsafe UnsafeBufferPointer(
      start: accountingPointBase, count: accountingPointCount)
    let accountingRangeSlice = unsafe UnsafeBufferPointer(
      start: accountingRangeBase, count: cpuCount)
    guard let accountingModel = unsafe SchedulerCPUEnergyAccountingModel(
      points: accountingPointSlice, ranges: accountingRangeSlice)
    else { return .refused(.energyAccountingModelRefused) }

    for cpu in performanceCPUs.indices {
      let input = unsafe performanceCPUs[cpu]
      let facts = unsafe topology[cpu]
      let staticEnergy = unsafe staticEnergyModels[cpu]
      guard staticEnergy.capacityPpb != 0, staticEnergy.efficientCapacityPpb != 0,
        staticEnergy.energyMicrowattsPerReferenceCPU != 0
      else { return .refused(.invalidStaticModel(cpu: cpu)) }
      let schedulerCPU = KernelSchedulerCPU(
        cluster: input.cluster, features: facts.features,
        capacity: staticEnergy.capacityPpb,
        energy: staticEnergy.energyMicrowattsPerReferenceCPU,
        efficiency: facts.efficiency, core: facts.core,
        vulnerableToSiblingLeak: facts.vulnerableToSiblingLeak,
        energyPlacementClass: 0)
      unsafe baseSchedulerCPUs[cpu] = schedulerCPU
      let offer = CpuOffer(
        online: true, features: facts.features, capacity: staticEnergy.capacityPpb,
        energy: staticEnergy.energyMicrowattsPerReferenceCPU, load: 0,
        efficiency: facts.efficiency, idle: true, thermalHeadroom: true,
        runningSiblingJob: 0, isolatedSiblings: facts.vulnerableToSiblingLeak)
      unsafe energyCPUs[cpu] = EnergyPlacementCPU(
        offer: offer, cluster: input.cluster, states: input.states,
        thermalCeilingHz: .max)
    }

    guard let domainBase = clusterDomains.baseAddress else {
      return .refused(.malformedStorage)
    }
    let formedDomains = unsafe UnsafeBufferPointer(
      start: domainBase, count: formedClusters)
    guard let composition = unsafe KernelEnergyBootComposition(
      machineCPUs: UnsafeBufferPointer(baseSchedulerCPUs),
      energyCPUs: UnsafeBufferPointer(energyCPUs),
      states: UnsafeBufferPointer(normalizedStates),
      domains: formedDomains,
      points: UnsafeBufferPointer(clusterPoints),
      boost: boost,
      schedulerCPUStorage: schedulerCPUStorage,
      classificationKeys: classificationKeys,
      classOfCPU: classOfCPU,
      members: members,
      memberOffsets: memberOffsets,
      memberCounts: memberCounts,
      representativeOfClass: representativeOfClass)
    else { return .refused(.energyCompositionRefused) }

    let allCapacityModels = UnsafeBufferPointer(capacityModels)
    let allStaticEnergyModels = UnsafeBufferPointer(staticEnergyModels)
    let allClusterHeads = UnsafeBufferPointer(clusterHeads)
    let allNextCPU = UnsafeBufferPointer(nextCPU)
    guard let capacityBase = allCapacityModels.baseAddress,
      let staticEnergyBase = allStaticEnergyModels.baseAddress,
      let clusterHeadBase = allClusterHeads.baseAddress,
      let nextBase = allNextCPU.baseAddress
    else { return .refused(.malformedStorage) }
    return unsafe .built(
      KernelSchedulerFirmwareComposition(
        energy: composition, cpuEnergyAccounting: accountingModel,
        energyAccountingPointCount: accountingPointCount, clusterCount: formedClusters,
        normalizedStateCount: normalizedCount, frequencyPointCount: pointCount,
        capacityModels: unsafe UnsafeBufferPointer(start: capacityBase, count: cpuCount),
        staticEnergyModels: unsafe UnsafeBufferPointer(start: staticEnergyBase, count: cpuCount),
        clusterHeads: unsafe UnsafeBufferPointer(start: clusterHeadBase, count: formedClusters),
        nextCPU: unsafe UnsafeBufferPointer(start: nextBase, count: cpuCount)))
  }
}
