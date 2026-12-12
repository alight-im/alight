import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import TarwinTime
import TarwinTimeDeep

// The hosted machine as a processor boundary of the kernel scheduler
// (Tarwin.md sections 12 and 17.2). The scheduler core is generic over
// exactly this boundary; putting the conformance here makes the hosted
// machine's real interrupt mask, deadline comparators, inter-processor
// interrupt, context switch, frequency clusters and idle states the ones a
// composed `KernelScheduler` uses, rather than another host-only model.

/// The hosted machine's frequency and idle descriptions as pinned scheduler
/// tables. `KernelFrequencyDomain` and the idle-governor boundary borrow
/// buffer pointers, so boot cannot hand them the storage of a temporary Swift
/// array. This value copies the machine's tables once into storage that stays
/// at one address for the scheduler's lifetime.
///
/// Frequency capacities are normalized to parts per billion of each cluster's
/// fastest point, as the cluster governor measures demand, while energy is
/// power per machine-reference CPU of throughput so heterogeneous clusters are
/// comparable. Idle power is not a fact the hosted machine acts on, so the
/// power composer passes one value per state of each CPU, exactly as it does
/// from firmware on hardware.
public final class HostedKernelSchedulerTables: @unchecked Sendable {
  private struct CopiedTables {
    var frequency: [UnsafeMutableBufferPointer<FrequencyPoint>] = []
    var idle: [UnsafeMutableBufferPointer<IdleState>] = []
    var idleTimerStops: [UnsafeMutableBufferPointer<Bool>] = []
    var capacities: [CPUCapacityModel] = []
    var staticEnergy: [CPUStaticEnergyModel] = []
    var wakeStates: [CPUPerformanceState] = []
    var wakeStateRanges: [PerformanceStateRange] = []
    var clusters: [UInt32] = []
    var cores: [UInt32] = []
    var vulnerableToSiblingLeak: [Bool] = []
  }

  private let frequencyPointStorage: [UnsafeMutableBufferPointer<FrequencyPoint>]
  private let idleStateStorage: [UnsafeMutableBufferPointer<IdleState>]
  private let idleTimerStopStorage: [UnsafeMutableBufferPointer<Bool>]
  /// Machine-wide normalized capacity of every CPU, empty when the hosted
  /// machine has no frequency model from which capacity can be derived.
  public let capacityModels: [CPUCapacityModel]
  /// Each CPU's best operating point measured per machine-reference CPU.
  public let staticEnergyModels: [CPUStaticEnergyModel]
  private let cpuClusters: [UInt32]
  private let cpuCores: [UInt32]
  private let cpuVulnerableToSiblingLeak: [Bool]
  private let wakeCPUStorage: UnsafeMutableBufferPointer<EnergyPlacementCPU>
  private let wakeStateStorage: UnsafeMutableBufferPointer<CPUPerformanceState>
  /// Exact normalized wake-placement evaluation over the pinned hosted
  /// operating-point tables. Nil only when the generated table is internally
  /// unrepresentable; callers then use the owner hook or static summaries.
  public let wakeEvaluationTable: EnergyWakeEvaluationTable?

  /// QoS boosts used in every frequency domain this machine has.
  public let frequencyBoost: FrequencyBoostPolicy
  /// Wake-up latency each scheduling class tolerates of an idle processor.
  public let idleLatencyPolicy: IdleLatencyPolicy

  /// Copies the machine's tables. Nil when `idlePower` does not have one row
  /// per CPU, when a row does not have one value per idle state, or when a
  /// cluster the machine installed has no valid frequency table.
  public init?(
    machine: HostedMachine, frequencyBoost: FrequencyBoostPolicy,
    idlePower: [[UInt32]], idleLatencyPolicy: IdleLatencyPolicy
  ) {
    self.frequencyBoost = frequencyBoost
    self.idleLatencyPolicy = idleLatencyPolicy
    guard let copied = Self.copyTables(machine: machine, idlePower: idlePower) else {
      frequencyPointStorage = []
      idleStateStorage = []
      idleTimerStopStorage = []
      capacityModels = []
      staticEnergyModels = []
      cpuClusters = []
      cpuCores = []
      cpuVulnerableToSiblingLeak = []
      wakeCPUStorage = Self.pinCopy([])
      wakeStateStorage = Self.pinCopy([])
      wakeEvaluationTable = nil
      return nil
    }
    frequencyPointStorage = copied.frequency
    idleStateStorage = copied.idle
    idleTimerStopStorage = copied.idleTimerStops
    capacityModels = copied.capacities
    staticEnergyModels = copied.staticEnergy
    cpuClusters = copied.clusters
    cpuCores = copied.cores
    cpuVulnerableToSiblingLeak = copied.vulnerableToSiblingLeak
    wakeStateStorage = Self.pinCopy(copied.wakeStates)
    var wakeCPUs: [EnergyPlacementCPU] = []
    wakeCPUs.reserveCapacity(copied.capacities.count)
    for cpu in 0..<copied.capacities.count {
      wakeCPUs.append(EnergyPlacementCPU(
        offer: CpuOffer(
          online: true, features: 0, capacity: copied.capacities[cpu].capacityPpb,
          energy: copied.staticEnergy[cpu].energyMicrowattsPerReferenceCPU,
          load: 0, efficiency: false, idle: true, thermalHeadroom: true,
          runningSiblingJob: 0, isolatedSiblings: copied.vulnerableToSiblingLeak[cpu]),
        cluster: copied.clusters[cpu], states: copied.wakeStateRanges[cpu],
        thermalCeilingHz: .max))
    }
    wakeCPUStorage = Self.pinCopy(wakeCPUs)
    wakeEvaluationTable = EnergyWakeEvaluationTable(
      cpus: UnsafeBufferPointer(wakeCPUStorage),
      states: UnsafeBufferPointer(wakeStateStorage))
  }

  private static func pinCopy<Element>(_ values: [Element]) -> UnsafeMutableBufferPointer<Element> {
    let buffer = UnsafeMutableBufferPointer<Element>.allocate(capacity: values.count)
    for index in values.indices {
      buffer.baseAddress!.advanced(by: index).initialize(to: values[index])
    }
    return buffer
  }

  /// Run the kernel's exact boot classifier over host material copied into
  /// arrays, then copy the nonzero class identifiers out before that temporary
  /// backing ends. The hosted adapter may allocate, but it deliberately uses
  /// the same content-comparing proof a kernel boot uses rather than a second,
  /// weaker host-only classification.
  private static func exactEnergyPlacementClasses(
    machineCPUs: [KernelSchedulerCPU], energyCPUs: [EnergyPlacementCPU],
    states: UnsafeBufferPointer<CPUPerformanceState>
  ) -> [UInt16]? {
    var keys = [EnergyPlacementClassKey](
      repeating: EnergyPlacementClassKey(
        features: 0, capacity: 0, energy: 0, efficiency: false,
        isolatedSiblings: false, cluster: 0, stateOffset: 0, stateCount: 0),
      count: machineCPUs.count)
    var classOf = [UInt16](repeating: 0, count: machineCPUs.count)
    var members = [UInt16](repeating: 0, count: machineCPUs.count)
    var offsets = [UInt32](repeating: 0, count: machineCPUs.count)
    var counts = [UInt32](repeating: 0, count: machineCPUs.count)
    var representatives = [UInt16](repeating: 0, count: machineCPUs.count)
    let energy = energyCPUs

    return machineCPUs.withUnsafeBufferPointer { machineBuffer in
      energy.withUnsafeBufferPointer { energyBuffer in
        keys.withUnsafeMutableBufferPointer { keyBuffer in
          classOf.withUnsafeMutableBufferPointer { classOfBuffer in
            members.withUnsafeMutableBufferPointer { memberBuffer in
              offsets.withUnsafeMutableBufferPointer { offsetBuffer in
                counts.withUnsafeMutableBufferPointer { countBuffer in
                  representatives.withUnsafeMutableBufferPointer { representativeBuffer in
                    guard let classes = unsafe KernelEnergyPlacementClasses(
                      machineCPUs: machineBuffer, energyCPUs: energyBuffer,
                      states: states, keys: keyBuffer,
                      classOfCPU: classOfBuffer, members: memberBuffer,
                      memberOffsets: offsetBuffer, memberCounts: countBuffer,
                      representativeOfClass: representativeBuffer)
                    else { return nil }
                    return machineCPUs.indices.map { cpu in
                      classes.placementClass(ofCPU: cpu) ?? 0
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  private static func copyTables(
    machine: HostedMachine, idlePower: [[UInt32]]
  ) -> CopiedTables? {
    guard idlePower.count == machine.cpuCount else { return nil }
    var copied = CopiedTables()
    var frequencyBuffers: [UnsafeMutableBufferPointer<FrequencyPoint>] = []
    var idleBuffers: [UnsafeMutableBufferPointer<IdleState>] = []
    var idleTimerStopBuffers: [UnsafeMutableBufferPointer<Bool>] = []
    var complete = false
    defer {
      if !complete {
        for buffer in frequencyBuffers {
          buffer.deinitialize()
          buffer.deallocate()
        }
        for buffer in idleBuffers {
          buffer.deinitialize()
          buffer.deallocate()
        }
        for buffer in idleTimerStopBuffers {
          buffer.deinitialize()
          buffer.deallocate()
        }
      }
    }

    func copy<Elem>(_ values: [Elem]) -> UnsafeMutableBufferPointer<Elem> {
      let buffer = UnsafeMutableBufferPointer<Elem>.allocate(capacity: values.count)
      for index in values.indices {
        buffer.baseAddress!.advanced(by: index).initialize(to: values[index])
      }
      return buffer
    }

    if machine.clusterCount == 0 {
      // A hosted machine with no frequency model exposes no performance or
      // energy differentiation: every virtual CPU is the machine-reference
      // CPU, and uniform zero energy is the exact absence of a controllable
      // operating cost rather than a claim about host power consumption.
      guard let capacities = hostedSchedulerHomogeneousCapacityModels(cpuCount: machine.cpuCount)
      else { return nil }
      copied.capacities = capacities
      copied.staticEnergy = capacities.map {
        CPUStaticEnergyModel(
          capacityPpb: $0.capacityPpb, efficientCapacityPpb: $0.capacityPpb,
          energyMicrowattsPerReferenceCPU: 0)
      }
    } else {
      guard let capacities = hostedSchedulerCapacityModels(machine: machine) else { return nil }
      copied.capacities = capacities
      copied.staticEnergy = [CPUStaticEnergyModel](
        repeating: CPUStaticEnergyModel(
          capacityPpb: 0, efficientCapacityPpb: 0, energyMicrowattsPerReferenceCPU: 0),
        count: machine.cpuCount)
    }
    copied.wakeStateRanges = [PerformanceStateRange](
      repeating: PerformanceStateRange(offset: 0, count: 0), count: machine.cpuCount)
    copied.clusters.reserveCapacity(machine.cpuCount)
    copied.cores.reserveCapacity(machine.cpuCount)
    copied.vulnerableToSiblingLeak.reserveCapacity(machine.cpuCount)
    for cpu in 0..<machine.cpuCount {
      guard let core = machine.core(ofCPU: cpu), let coreID = UInt32(exactly: core)
      else { return nil }
      if machine.clusterCount == 0 {
        copied.clusters.append(0)
      } else {
        guard let cluster = machine.cluster(ofCPU: cpu),
          let clusterID = UInt32(exactly: cluster)
        else { return nil }
        copied.clusters.append(clusterID)
      }
      copied.cores.append(coreID)
      copied.vulnerableToSiblingLeak.append(machine.vulnerableToSiblingLeak(cpu: cpu))
    }

    frequencyBuffers.reserveCapacity(machine.clusterCount)
    for cluster in 0..<machine.clusterCount {
      guard let cpus = machine.clusterCPUs(cluster), let representative = cpus.first,
        representative >= 0, representative < copied.capacities.count,
        let conversion = hostedSchedulerFrequencyConversion(
          machine: machine, cluster: cluster,
          cpuCapacityPpb: copied.capacities[representative].capacityPpb),
        !conversion.points.isEmpty
      else { return nil }
      frequencyBuffers.append(copy(conversion.points))
      guard copied.wakeStates.count <= Int(UInt32.max),
        conversion.states.count <= Int(UInt32.max) - copied.wakeStates.count
      else { return nil }
      let stateRange = PerformanceStateRange(
        offset: UInt32(copied.wakeStates.count), count: UInt32(conversion.states.count))
      copied.wakeStates.append(contentsOf: conversion.states)
      for cpu in cpus {
        copied.staticEnergy[cpu] = conversion.staticEnergy
        copied.wakeStateRanges[cpu] = stateRange
      }
    }
    idleBuffers.reserveCapacity(machine.cpuCount)
    idleTimerStopBuffers.reserveCapacity(machine.cpuCount)
    for cpu in 0..<machine.cpuCount {
      guard let states = machine.schedulerIdleStates(cpu: cpu, power: idlePower[cpu]),
        !states.isEmpty
      else { return nil }
      var timerStops: [Bool] = []
      timerStops.reserveCapacity(states.count)
      for index in states.indices {
        guard let state = machine.idleState(cpu: cpu, index: index) else { return nil }
        timerStops.append(state.localTimerStops)
      }
      idleBuffers.append(copy(states))
      idleTimerStopBuffers.append(copy(timerStops))
    }
    complete = true
    copied.frequency = frequencyBuffers
    copied.idle = idleBuffers
    copied.idleTimerStops = idleTimerStopBuffers
    return copied
  }

  deinit {
    for buffer in frequencyPointStorage {
      buffer.deinitialize()
      buffer.deallocate()
    }
    for buffer in idleStateStorage {
      buffer.deinitialize()
      buffer.deallocate()
    }
    for buffer in idleTimerStopStorage {
      buffer.deinitialize()
      buffer.deallocate()
    }
    wakeCPUStorage.deinitialize()
    wakeCPUStorage.deallocate()
    wakeStateStorage.deinitialize()
    wakeStateStorage.deallocate()
  }

  /// CPUs described by the pinned hosted scheduler tables.
  public var cpuCount: Int { capacityModels.count }

  /// Flattened normalized performance states the same tables contribute to
  /// process-energy accounting. CPUs of one hosted cluster may share input
  /// state storage here; the accounting builder still writes one compact
  /// output table per CPU so later per-CPU corrections cannot rewrite another
  /// CPU's certified evidence.
  public var energyAccountingPointCount: Int {
    var count = 0
    for cpu in 0..<wakeCPUStorage.count {
      count += Int(wakeCPUStorage[cpu].states.count)
    }
    return count
  }

  /// Build the exact section 26.5 accounting form of the pinned normalized
  /// performance-state tables. The input is the same hosted operating-point
  /// evidence already validated for frequency and wake placement, not a second
  /// machine description that could drift from it. Output storage is caller
  /// pinned and follows the fail-closed contract of
  /// `buildSchedulerCPUEnergyAccountingModel`.
  // Invariant: `wakeCPUStorage` and `wakeStateStorage` are pinned for the
  // lifetime of this object. The temporary CPU-input array is boot-time
  // indexing only; the state bytes read by the builder remain the pinned
  // table storage.
  @_semantics("tarwin.context.any")
  public func buildEnergyAccountingModel(
    points: UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>,
    ranges: UnsafeMutableBufferPointer<SchedulerCPUEnergyRange>
  ) -> SchedulerEnergyAccountingBuild {
    var cpus: [PerformanceCPUInput] = []
    cpus.reserveCapacity(wakeCPUStorage.count)
    for cpu in 0..<wakeCPUStorage.count {
      cpus.append(PerformanceCPUInput(
        cluster: cpuClusters[cpu], states: wakeCPUStorage[cpu].states))
    }
    return cpus.withUnsafeBufferPointer { inputs in
      buildSchedulerCPUEnergyAccountingModel(
        cpus: inputs, normalizedStates: UnsafeBufferPointer(wakeStateStorage),
        points: points, ranges: ranges)
    }
  }

  /// One cluster's pinned operating points and this composition's boost
  /// policy, or nil for a cluster the machine does not have.
  public func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? {
    guard let index = Int(exactly: cluster), index >= 0, index < frequencyPointStorage.count
    else { return nil }
    return KernelFrequencyDomain(
      points: UnsafeBufferPointer(frequencyPointStorage[index]), boost: frequencyBoost)
  }

  /// One CPU's pinned idle states. An invalid CPU is an empty table, the same
  /// answer a uniprocessor machine with only its architectural wait gives.
  public func idleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> {
    guard cpu >= 0, cpu < idleStateStorage.count else {
      return UnsafeBufferPointer(start: nil, count: 0)
    }
    return UnsafeBufferPointer(idleStateStorage[cpu])
  }

  /// Whether the machine's evidence for one pinned idle row says the CPU's
  /// own timer stops. This is parallel boot evidence, not a second table
  /// lookup in the idle loop: nil means the CPU or row is outside the
  /// composed machine.
  public func idleStateStopsLocalTimer(on cpu: Int, state: Int) -> Bool? {
    guard cpu >= 0, cpu < idleTimerStopStorage.count else { return nil }
    let states = idleTimerStopStorage[cpu]
    guard state >= 0, state < states.count else { return nil }
    return states[state]
  }

  /// One CPU's machine-wide topology capacity, the same unit placement and
  /// WorkInterval accounting use. Nil for a CPU outside the composed machine
  /// or a capacity the boot model could not represent.
  public func topologyCapacity(ofCPU cpu: Int) -> UInt32? {
    guard cpu >= 0, cpu < capacityModels.count else { return nil }
    let capacity = capacityModels[cpu].capacityPpb
    return capacity == 0 ? nil : capacity
  }

  /// Processor descriptions for `KernelScheduler.compose` from the copied
  /// machine facts. Instruction-feature and efficiency-class bits are not
  /// facts the hosted frequency or core model carries, so the kernel supplies
  /// both explicitly, one value per CPU. Nil when the counts differ or the
  /// machine had no exact capacity model.
  public func kernelSchedulerCPUs(features: [UInt64], efficiency: [Bool]) -> [KernelSchedulerCPU]? {
    let count = capacityModels.count
    guard count != 0, count == staticEnergyModels.count, count == cpuClusters.count,
      count == cpuCores.count, count == cpuVulnerableToSiblingLeak.count,
      features.count == count, efficiency.count == count,
      wakeCPUStorage.count == count
    else { return nil }

    var unclassified: [KernelSchedulerCPU] = []
    var classificationEnergy: [EnergyPlacementCPU] = []
    unclassified.reserveCapacity(count)
    classificationEnergy.reserveCapacity(count)
    for cpu in 0..<count {
      let capacity = capacityModels[cpu].capacityPpb
      let energy = staticEnergyModels[cpu].energyMicrowattsPerReferenceCPU
      unclassified.append(KernelSchedulerCPU(
        cluster: cpuClusters[cpu], features: features[cpu], capacity: capacity,
        energy: energy, efficiency: efficiency[cpu], core: cpuCores[cpu],
        vulnerableToSiblingLeak: cpuVulnerableToSiblingLeak[cpu],
        energyPlacementClass: 0))
      let wakeCPU = wakeCPUStorage[cpu]
      classificationEnergy.append(EnergyPlacementCPU(
        offer: CpuOffer(
          online: true, features: features[cpu], capacity: capacity,
          energy: energy, load: 0, efficiency: efficiency[cpu], idle: true,
          thermalHeadroom: true, runningSiblingJob: 0,
          isolatedSiblings: cpuVulnerableToSiblingLeak[cpu]),
        cluster: cpuClusters[cpu], states: wakeCPU.states,
        thermalCeilingHz: .max))
    }
    guard let classes = Self.exactEnergyPlacementClasses(
      machineCPUs: unclassified, energyCPUs: classificationEnergy,
      states: UnsafeBufferPointer(wakeStateStorage))
    else { return nil }

    return unclassified.indices.map { cpu in
      let base = unclassified[cpu]
      return KernelSchedulerCPU(
        cluster: base.cluster, features: base.features, capacity: base.capacity,
        energy: base.energy, efficiency: base.efficiency, core: base.core,
        vulnerableToSiblingLeak: base.vulnerableToSiblingLeak,
        energyPlacementClass: classes[cpu])
    }
  }
}

/// The thread/object-owner half a kernel supplies under the hosted scheduler
/// platform. The platform owns everything the machine can act on; the owner
/// owns thread identity, placement facts, CPU-time objects, timer objects,
/// tracing and direct-wait policy. Its operations are called with the same
/// masking and locking rules as the corresponding `KernelSchedulerPlatform`
/// operations.
public protocol HostedKernelSchedulerOwner {
  /// The machine the kernel is running on.
  static var machine: HostedMachine { get }
  /// The pinned frequency and idle tables boot made from that machine.
  static var schedulerTables: HostedKernelSchedulerTables { get }
  /// The owner of the machine's low-power wake alarm for timer-stopping
  /// idle states, or nil when boot did not assign that hardware resource to
  /// scheduler idle composition. Supplying the object lets the platform use
  /// those states without losing the deadline that bounded the governor's
  /// prediction, provided `deepTimerClocks` proves the counter epoch needed
  /// to program the alarm; nil keeps the fail-closed architectural wait.
  static var idleWakeAlarm: HostedKernelIdleWakeAlarm? { get }

  /// The scheduler's record in a thread, or nil for one that does not exist.
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>?
  /// What placement must know of a thread.
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement
  /// Run one scheduler deadline mutation inside the owner's job-reservation
  /// transaction, with exactly the contract of
  /// `KernelSchedulerPlatform.transactDeadlineReservation`. The owner is the
  /// job object graph, so it owns the serialization that makes validation,
  /// scheduler mutation and commit atomic.
  static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome?
  /// Exact energy evidence for one CPU and demand, or nil where the CPU is
  /// unmodelled. Calls under the scheduler lock are proportional to examined
  /// placement classes, never to CPU count.
  static func wakeEnergyEvaluation(cpu: Int, demandPpb: UInt32) -> SchedulerWakeEnergyEvaluation?
  /// The same evaluation with the complete effective ceiling of every
  /// cluster supplied by the scheduler, including a persistent pressure
  /// reaction. Owners with machine-specific normalized evidence override
  /// this form; the default adapts the older hook exactly as the scheduler
  /// platform boundary does.
  static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation?

  /// The frequency thermal policy allows a cluster now.
  static func thermalCeilingHz(cluster: UInt32) -> UInt64
  /// What the work intervals with threads on a cluster demand of it now.
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32
  /// One exactly paired execution slice of a WorkInterval worker. The hook
  /// runs inside the scheduler's machine switch serialization; the owner
  /// converts the invariant-counter endpoints to Monotonic time, splits them
  /// at interval epochs and charges its objects without re-entering the
  /// scheduler. `thread` is the executing worker even when synchronous-IPC
  /// donation charges the CPU clock to another subject.
  static func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32)
  /// A thread left the scheduler for good.
  static func workIntervalThreadExited(_ thread: UInt64)
  /// Open the caller-owned ThreadCpu/ProcessCpu run of an accounting
  /// subject at an execution boundary. `thread` is the charged scheduling
  /// subject, not necessarily the architectural thread executing it during
  /// synchronous-IPC donation. Nil is an accounting failure, never permission
  /// for the scheduler to drop the time.
  static func beginCPUAccountingRun(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun?
  /// Close exactly the run `beginCPUAccountingRun` opened. False is an
  /// accounting failure and is latched by the machine boundary.
  static func endCPUAccountingRun(_ run: CPUTimeRun, counter: UInt64) -> Bool
  /// The machine-wide scheduler-native run book process-energy accounting
  /// uses, or nil when the kernel does not compose section 26.5 on that
  /// processor. The book's pinned memory is owned by the kernel object graph,
  /// never by this adapter.
  static func energyRunBook(on cpu: Int) -> SchedulerEnergyRunBook?
  /// The machine-wide validated scheduler-native CPU energy model, pinned
  /// for the kernel's lifetime. Nil together with a nil run book means no
  /// energy adapter. The value is a read-only handle; the storage behind it
  /// remains the owner's boot-composition memory.
  static func energyModels() -> SchedulerCPUEnergyAccountingModel?
  /// The open scheduler-native process-energy account of a scheduling
  /// subject. Nil means a kernel thread or other execution charged to no
  /// process.
  static func energyAccount(thread: UInt64) -> SchedulerEnergyAccount?
  /// The frequency the processor runs at for energy attribution. Zero means
  /// unknown or unmodelled; the hosted default is the machine's delivered
  /// frequency evidence.
  static func energyFrequencyHz(on cpu: Int) -> UInt64
  /// Publish a cluster frequency decision through the owner's frequency
  /// actuator. The default uses the hosted machine's simple cluster model;
  /// a kernel that composes coordinated performance-request hardware must
  /// override this together with `applyPendingFrequency(on:report:)` so the
  /// exact accepted-write evidence reaches process-energy accounting.
  /// `HostedKernelFrequencyActuator` is the hosted composition of that pair:
  /// it stages the local request evidence this hook cannot report and drains
  /// it on the owning CPU's serialized pass.
  static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64?
  /// Apply pending coordinated-frequency work on the owning CPU and report
  /// every certified control-point boundary newly crossed, in hardware order.
  /// The owner normally forwards this to `HostedKernelFrequencyActuator`. It
  /// is bounded, allocation-free and non-sleeping, and must not re-enter the
  /// scheduler; the default means the simple hosted frequency model has no
  /// pending per-CPU write boundary to observe.
  static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void)
  /// The CPU's own performance-request register was destroyed with the rest
  /// of its hardware context, normally by a deep idle state or a CPU reset.
  /// Coordinated frequency composition invalidates its record of that
  /// register here so the next CPU pass writes the cluster's request again.
  /// A register shared by the cluster is not the CPU's to lose in the hosted
  /// machine, so that composition leaves its accepted and observed state
  /// intact. The default is for the simple hosted frequency model, whose
  /// requests are cluster state rather than a per-CPU register the scheduler
  /// owns.
  static func frequencyRegisterContextLost(on cpu: Int)
  /// A non-preemptible window ended.
  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int)
  /// The earliest instant a timer object needs a processor at.
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan
  /// Fire a bounded batch of a processor's due timer objects.
  static func fireTimerObjects(on cpu: Int, at now: SystemTime)
  /// The processor's pinned deep-timer lane when the kernel composes section
  /// 17.2 through a deadline center rather than folding every wake into the
  /// scheduler's own comparator call.
  static func deepTimerLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>?
  /// The scheduler's registration in that lane's deadline center. The live
  /// registration must be Monotonic and carry `kernelSchedulerDeepDeadlineToken(on:)`;
  /// the platform proves that key/token identity before publishing, programming
  /// or routing an interrupt through it.
  static func deepTimerSchedulerSource(on cpu: Int) -> DeepDeadlineKey?
  /// The exact sleep-queue projection registration in the same lane. Its
  /// live registration must be Monotonic and carry the processor sleep
  /// queue's nonzero construction identity as its token.
  static func deepTimerSleepTimerSource(on cpu: Int) -> DeepDeadlineKey?
  /// The kernel clock object of the same counter epoch as the hosted machine.
  static func deepTimerClocks() -> UnsafePointer<SystemClocks>?
  /// Withdraw an evacuated processor's scheduler registration on that
  /// processor and repair its comparator in the same serialized operation.
  /// Nil means the owner composed no lane or the stored key no longer proves
  /// the scheduler identity.
  static func withdrawEvacuatedDeepTimerSchedulerOnOwner(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation, clock: SystemClocks
  ) -> DeepTimerReplanResult<Bool>?
  /// Foreign-CPU form of evacuated scheduler withdrawal, carrying the exact
  /// owner-kick evidence sampled with the removal.
  static func withdrawEvacuatedDeepTimerSchedulerFromRemote(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>?
  /// Restore a processor's scheduler registration after the CPU-offline
  /// transition that withdrew it, discarding any comparator belief hardware
  /// may have lost while off.
  static func restoreDeepTimerScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineBinding?
  /// The processor's section 12.11 target meter, when it has one.
  /// `HostedKernelTargetMeterOwner` is the standard pinned composition that
  /// answers this hook; a custom owner still answers exactly the storage its
  /// machine boundary writes.
  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter?
  /// Whether two threads share one address space for the target meter's
  /// within-process and between-process switch costs.
  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool
  /// A direct wait's deadline passed; the wait owner ends it through `queue`.
  static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>
  )
  /// Stop the kernel on a broken scheduler invariant.
  static func fault(_ fault: KernelSchedulerFault) -> Never
}

extension HostedKernelSchedulerOwner {
  /// A composition that does not own the machine wake alarm keeps deep
  /// timer-stopping states unavailable whenever the scheduler carries a
  /// deadline in the stopped local comparator.
  public static var idleWakeAlarm: HostedKernelIdleWakeAlarm? { nil }

  /// As at the scheduler-platform boundary, an owner that has not implemented
  /// its job-side transaction cannot admit realtime work.
  public static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? { nil }

  /// A composition with no normalized wake tables keeps the placement
  /// summary published in its CPU descriptions.
  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32
  ) -> SchedulerWakeEnergyEvaluation? { nil }

  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    wakeEnergyEvaluation(cpu: cpu, demandPpb: demandPpb)
  }

  /// A composition without deep timer lanes keeps the legacy direct-comparator
  /// programming of `KernelSchedulerPlatform`.
  public static func deepTimerLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? { nil }
  public static func deepTimerSchedulerSource(on cpu: Int) -> DeepDeadlineKey? { nil }
  public static func deepTimerSleepTimerSource(on cpu: Int) -> DeepDeadlineKey? { nil }
  public static func deepTimerClocks() -> UnsafePointer<SystemClocks>? { nil }
  public static func withdrawEvacuatedDeepTimerSchedulerOnOwner(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation, clock: SystemClocks
  ) -> DeepTimerReplanResult<Bool>? { nil }
  public static func withdrawEvacuatedDeepTimerSchedulerFromRemote(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? { nil }
  public static func restoreDeepTimerScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineBinding? {
    nil
  }

  /// A composition with no process-energy objects keeps the exact scheduling
  /// boundary without charging energy. Supplying a run book and model together
  /// installs the scheduler-native `SchedulerEnergyAccountingMachine` instead.
  public static func energyRunBook(on cpu: Int) -> SchedulerEnergyRunBook? { nil }
  public static func energyModels() -> SchedulerCPUEnergyAccountingModel? { nil }
  public static func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? { nil }
  public static func energyFrequencyHz(on cpu: Int) -> UInt64 {
    Self.machine.frequency(ofCPU: cpu) ?? 0
  }

  /// The machine-only fallback publishes the request but has no per-CPU
  /// register evidence from which exact write boundaries can be reconstructed.
  public static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    guard let index = Int(exactly: cluster),
      case .accepted(let effectiveAt) = Self.machine.requestFrequency(cluster: index, hz: hz)
    else { return nil }
    return effectiveAt
  }

  public static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void) {}

  /// No per-CPU frequency register exists in the fallback machine model.
  @_semantics("tarwin.context.any")
  public static func frequencyRegisterContextLost(on cpu: Int) {}
}

/// A hosted scheduler owner whose frequency boundary is the coordinated
/// performance-request actuator composition. Supplying the pinned actuator
/// once installs both sides of the scheduler hook pair with exact accepted
/// write evidence; owners with a different frequency controller still
/// implement the underlying hooks themselves.
public protocol HostedKernelFrequencyOwner: HostedKernelSchedulerOwner {
  /// The machine lifetime's coordinated frequency actuator. The object owns
  /// its tables and fixed boundary evidence; this requirement does not copy
  /// or transfer that ownership.
  static var frequencyActuator: HostedKernelFrequencyActuator { get }
}

extension HostedKernelFrequencyOwner {
  /// Energy attribution uses the same accepted-control-point evidence as the
  /// scheduler boundary. In particular it never substitutes the machine's
  /// delivered-frequency re-read, which can describe transition ramping rather
  /// than the certified point whose accounting interval the boundary closed.
  @_semantics("tarwin.context.any")
  public static func energyFrequencyHz(on cpu: Int) -> UInt64 {
    frequencyActuator.certifiedFrequencyHz(on: cpu)
  }

  @_semantics("tarwin.context.any")
  public static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    frequencyActuator.requestFrequency(cluster: cluster, hz: hz, now: now)
  }

  @_semantics("tarwin.context.any")
  public static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void) {
    _ = frequencyActuator.applyPendingFrequency(on: cpu, report: report)
  }

  /// Forget the CPU's register after firmware/reset context loss. This is a
  /// machine-composition operation, not a scheduler pass: the owner calls it
  /// from the same hotplug or reset serialization that established the loss.
  @_semantics("tarwin.context.any")
  public static func invalidateFrequencyRegister(on cpu: Int) {
    frequencyActuator.invalidate(cpu: cpu)
  }

  @_semantics("tarwin.context.any")
  public static func frequencyRegisterContextLost(on cpu: Int) {
    invalidateFrequencyRegister(on: cpu)
  }
}

/// The hosted machine's invariant counter as the CPU-accounting counter.
/// It is the same counter the scheduler machine and clock composition use,
/// so a run's length is directly comparable with Monotonic scheduler time.
public struct HostedKernelSchedulerCounter<Owner: HostedKernelSchedulerOwner>:
  SchedulerCounterSource
{
  public init() {}

  @_semantics("tarwin.context.any")
  public mutating func sample() -> UInt64 { Owner.machine.counter() }
}

/// The owner boundary as a `CPUAccountingMachine` binding. The object graph
/// resolves the charged subject to its pinned ThreadCpu and ProcessCpu
/// objects; this value carries no table or policy of its own, so the same
/// binding can be installed independently on every processor.
public struct HostedKernelSchedulerCPUAccountingBinding<Owner: HostedKernelSchedulerOwner>:
  SchedulerCPUAccountingBinding
{
  public init() {}

  @_semantics("tarwin.context.any")
  public mutating func begin(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    Owner.beginCPUAccountingRun(thread: thread, cpu: cpu, counter: counter)
  }

  @_semantics("tarwin.context.any")
  public mutating func end(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    Owner.endCPUAccountingRun(run, counter: counter)
  }
}

/// The owner boundary as the destination of exact WorkInterval execution
/// slices. The value carries no policy: conversion, epoch splitting and the
/// interval object lock stay with the kernel object owner, while this adapter
/// preserves the executing thread and per-CPU capacity evidence exactly.
public struct HostedKernelSchedulerWorkIntervalSink<Owner: HostedKernelSchedulerOwner>:
  SchedulerWorkIntervalSink
{
  public init() {}

  @_semantics("tarwin.context.any")
  public mutating func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {
    Owner.workIntervalSlice(
      thread: thread, fromCounter: fromCounter, toCounter: toCounter,
      cpu: cpu, capacity: capacity)
  }
}

/// The section 12.11 clock of one hosted scheduler machine. Time comes from
/// the machine's own invariant counter, so the measurement uses the same
/// Monotonic clock as the scheduler; process identity remains the owner's
/// thread fact.
public struct HostedKernelSchedulerTargetClock<Owner: HostedKernelSchedulerOwner>:
  SchedulerTargetClock
{
  public init() {}

  public mutating func monotonicNow() -> UInt64 { Owner.machine.counter() }

  public mutating func sharesProcess(_ from: UInt64, _ to: UInt64) -> Bool {
    Owner.targetSharesProcess(from, to)
  }
}

/// The owner boundary as the scheduler-native dispatch-energy binding. The
/// hosted invariant counter is nanoseconds, so it is both the scheduler's
/// Monotonic time and the energy book's clock on this machine.
public struct HostedKernelSchedulerEnergyBinding<Owner: HostedKernelSchedulerOwner>:
  SchedulerEnergyDispatchBinding
{
  public init() {}

  @_semantics("tarwin.context.any")
  public mutating func monotonicNow() -> UInt64 { Owner.machine.counter() }

  @_semantics("tarwin.context.any")
  public mutating func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? {
    Owner.energyAccount(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func frequencyHz(cpu: Int) -> UInt64 {
    Owner.energyFrequencyHz(on: cpu)
  }
}

/// The hosted register machine with process-energy accounting installed when
/// the owner supplies both fixed objects it needs. `HostedSchedulerMachine`
/// is itself a copyable handle to the one machine boundary, so the optional
/// adapter and the direct fallback may each hold a handle copy without
/// duplicating frame state. When both objects are absent this wrapper is only
/// a forwarder and pays no energy-book work on the switch path; supplying only
/// one is a machine-composition fault.
public struct HostedKernelSchedulerEnergyMachine<Owner: HostedKernelSchedulerOwner>:
  SchedulerMachine, ~Copyable
{
  public var machine: HostedSchedulerMachine
  private var energy: SchedulerEnergyAccountingMachine<
    HostedSchedulerMachine, HostedKernelSchedulerEnergyBinding<Owner>
  >?
  public let cpu: Int

  public init(machine: HostedSchedulerMachine, cpu: Int) {
    self.machine = machine
    self.cpu = cpu
    switch (Owner.energyRunBook(on: cpu), Owner.energyModels()) {
    case (let runs?, let models?):
      energy = SchedulerEnergyAccountingMachine(
        machine: machine, binding: HostedKernelSchedulerEnergyBinding<Owner>(),
        runs: runs, model: models, cpu: cpu)
    case (nil, nil):
      break
    default:
      Owner.fault(.machineCompositionInvalid)
    }
  }

  /// Whether the composed energy adapter rejected an exact boundary. False
  /// both before the first boundary and when no energy adapter is installed.
  public var energyAccountingFailed: Bool {
    // Optional chaining into the noncopyable adapter is an in-place access;
    // the projection itself does not change the machine.
    mutating get { energy?.energyAccountingFailed ?? false }
  }

  public mutating func save(thread: UInt64) {
    if energy != nil { energy?.save(thread: thread) } else { machine.save(thread: thread) }
  }

  public mutating func restore(thread: UInt64) {
    if energy != nil { energy?.restore(thread: thread) } else { machine.restore(thread: thread) }
  }

  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    if energy != nil {
      energy?.saveUserFPForKernel(thread: thread, depth: depth)
    } else {
      machine.saveUserFPForKernel(thread: thread, depth: depth)
    }
  }

  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    if energy != nil {
      energy?.restoreUserFPForKernel(thread: thread, depth: depth)
    } else {
      machine.restoreUserFPForKernel(thread: thread, depth: depth)
    }
  }

  public mutating func enterIdle() {
    if energy != nil { energy?.enterIdle() } else { machine.enterIdle() }
  }

  public mutating func enterIdle(state: Int?) {
    if energy != nil { energy?.enterIdle(state: state) } else { machine.enterIdle(state: state) }
  }

  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    if energy != nil {
      energy?.saveExtendedVectors(thread: thread, mask: mask)
    } else {
      machine.saveExtendedVectors(thread: thread, mask: mask)
    }
  }

  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    if energy != nil {
      energy?.restoreExtendedVectors(thread: thread, mask: mask)
    } else {
      machine.restoreExtendedVectors(thread: thread, mask: mask)
    }
  }

  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    if energy != nil {
      energy?.enableExtendedVector(unit, thread: thread, mask: mask) ?? false
    } else {
      machine.enableExtendedVector(unit, thread: thread, mask: mask)
    }
  }

  public mutating func releaseExtendedVectors(thread: UInt64) {
    if energy != nil {
      energy?.releaseExtendedVectors(thread: thread)
    } else {
      machine.releaseExtendedVectors(thread: thread)
    }
  }

  public mutating func schedulerEvent(_ event: SchedulerEvent) {
    if energy != nil { energy?.schedulerEvent(event) } else { machine.schedulerEvent(event) }
  }

  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    if energy != nil { energy?.schedulerMeasure(measure) } else { machine.schedulerMeasure(measure) }
  }

  public mutating func settleEnergy() {
    energy?.settleEnergy()
  }

  public mutating func frequencyChanged() {
    energy?.frequencyChanged()
  }

  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    if energy != nil {
      energy?.frequencyWriteAccepted(cpu: cpu, hz: hz)
    } else {
      machine.frequencyWriteAccepted(cpu: cpu, hz: hz)
    }
  }

  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    if energy != nil {
      energy?.endCPUAccounting(executing: executing, charging: charging)
    } else {
      machine.endCPUAccounting(executing: executing, charging: charging)
    }
  }

  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    if energy != nil {
      energy?.beginCPUAccounting(executing: executing, charging: charging)
    } else {
      machine.beginCPUAccounting(executing: executing, charging: charging)
    }
  }
}

/// `KernelSchedulerPlatform` over the hosted machine. `Owner` supplies the
/// kernel object graph; this type supplies no policy of its own. Every method
/// acts on the machine's real virtual CPU boundary: a deadline is the CPU's
/// comparator, a reschedule is the machine's inter-processor interrupt, a
/// switch is the context hand-off after the scheduler machine has saved and
/// restored the exact register frames, a frequency request is the cluster
/// actuator and an idle plan enters the selected hosted idle state.
public enum HostedKernelSchedulerPlatform<Owner: HostedKernelSchedulerOwner>: KernelSchedulerPlatform {
  // The target meter is outside the execution-accounting adapter because a
  // switch's section 12.11 cost ends only after the incoming thread's
  // accounting run is open. Nesting them the other way would measure the
  // architecture frame work but silently exclude the accounting half of the
  // switch the target is defined to include.
  public typealias Machine = SchedulerTargetMachine<
    CPUWorkIntervalAccountingMachine<
      HostedKernelSchedulerEnergyMachine<Owner>,
      HostedKernelSchedulerCPUAccountingBinding<Owner>,
      HostedKernelSchedulerCounter<Owner>,
      HostedKernelSchedulerWorkIntervalSink<Owner>
    >,
    HostedKernelSchedulerTargetClock<Owner>
  >

  private static var machine: HostedMachine { Owner.machine }

  /// The per-CPU scheduler machine `KernelScheduler.compose` installs. The
  /// hosted register machine first gains process-energy accounting when the
  /// owner pins the scheduler-native objects, then exact ThreadCpu/ProcessCpu and
  /// WorkInterval execution accounting, then the section 12.11 target meter,
  /// all over the machine's one invariant counter. That nesting makes the
  /// meter's switch endpoint the completion of every incoming accounting
  /// open rather than the register restore alone.
  public static func machine(on cpu: Int) -> Machine {
    guard let capacity = Owner.schedulerTables.topologyCapacity(ofCPU: cpu) else {
      Owner.fault(.machineCompositionInvalid)
    }
    return Machine(
      machine: CPUWorkIntervalAccountingMachine(
        machine: HostedKernelSchedulerEnergyMachine(
          machine: HostedSchedulerMachine(machine: Owner.machine), cpu: cpu),
        binding: HostedKernelSchedulerCPUAccountingBinding<Owner>(),
        counter: HostedKernelSchedulerCounter<Owner>(),
        sink: HostedKernelSchedulerWorkIntervalSink<Owner>(), cpu: cpu, capacity: capacity),
      clock: HostedKernelSchedulerTargetClock<Owner>(), meter: Owner.targetMeter(on: cpu))
  }

  public static func counterTicks() -> UInt64 { machine.counter() }

  public static func maskInterrupts() -> UInt64 { machine.maskInterrupts() }

  public static func restoreInterrupts(_ state: UInt64) {
    machine.restoreInterrupts(state)
  }

  public static func enableInterrupts() {
    machine.restoreInterrupts(0)
  }

  public static func currentCPU() -> Int {
    guard let cpu = machine.currentCPU else { Owner.fault(.processorMissing) }
    return cpu
  }

  public static func setDeadline(_ monotonic: UInt64?) -> Bool {
    if let monotonic { return machine.armDeadline(monotonic) }
    return machine.disarmDeadline()
  }

  /// Owner-local deep-comparator quiescence. In a lane composition the lane
  /// must retire its programmed-word belief in the same operation as the
  /// hardware disarm; in the direct-comparator fallback `setDeadline(nil)` is
  /// already the complete machine state. The hook is exact owner evidence, so
  /// executing it for another CPU is composition corruption, never a positive
  /// quiescence answer.
  public static func quiesceDeepTimerComparatorOnOwner(_ cpu: Int) {
    guard currentCPU() == cpu else { Owner.fault(.machineCompositionInvalid) }
    if let lane = Owner.deepTimerLane(on: cpu) {
      var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
      _ = lane.pointee.disarmComparator(hardware: &hardware)
      return
    }
    guard setDeadline(nil) else { Owner.fault(.timerRefused) }
  }

  public static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {
    guard machine.completeSwitch() else { Owner.fault(.contextSwitchRefused) }
  }

  public static func sendReschedule(to cpu: Int) -> Bool {
    machine.sendReschedule(to: cpu)
  }

  public static func spinHint() { hostedSpinPause() }

  /// Consume the hosted hypervisor's exact preemption evidence while the
  /// scheduler waits on another virtual CPU. Only a positive `.preempted`
  /// answer yields; a missing steal facility, a CPU without an enabled record,
  /// unknown evidence or a refused directed hint all remain the ordinary
  /// architectural pause, so bare-metal behavior is unchanged.
  public static func spinWait(on cpu: Int, spins: UInt32) {
    if machine.isPreempted(cpu: cpu) == true, machine.yieldToHypervisor(toward: cpu) {
      return
    }
    hostedSpinPause()
  }

  public static func waitForInterrupt() { machine.waitForInterrupt() }

  public static func idleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> {
    Owner.schedulerTables.idleStates(on: cpu)
  }

  public static var idleLatencyPolicy: IdleLatencyPolicy {
    Owner.schedulerTables.idleLatencyPolicy
  }

  public static func waitForInterrupt(plan: IdleGovernorPlan) {
    guard let state = plan.state else {
      machine.waitForInterrupt()
      return
    }
    let cpu = currentCPU()
    let result: HostedIdleResult
    if let wakeAt = plan.wakeAt,
      Owner.schedulerTables.idleStateStopsLocalTimer(on: cpu, state: state) != false
    {
      // The composed wake is held by this CPU's comparator. A state that
      // stops that timer may be entered only after the same Monotonic
      // deadline has been converted into the hosted counter epoch and moved
      // to the owner-proved independent wake alarm. Without either exact
      // piece the architectural wait remains the deepest correct state
      // rather than an excuse to discard or mistime the deadline.
      guard let alarm = Owner.idleWakeAlarm,
        let clocks = Owner.deepTimerClocks(),
        let alarmDeadline = clocks.pointee.compareValue(
          forMonotonic: wakeAt, counter: machine.counter()),
        alarm.enteringIdle(on: cpu, wakeAt: alarmDeadline)
      else {
        machine.waitForInterrupt()
        return
      }
      result = machine.enterIdleState(state)
      alarm.leftIdle(on: cpu)
    } else {
      result = machine.enterIdleState(state)
    }
    switch result {
    case .stayed(let stay):
      if stay.contextLost { Owner.frequencyRegisterContextLost(on: cpu) }
    case .refused:
      // The governor's table names this state, so a refusal is the machine's
      // own entry constraint rather than a bad index. The architectural wait
      // is always a shallower correct state.
      machine.waitForInterrupt()
    }
  }

  public static func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? {
    Owner.schedulerTables.frequencyDomain(cluster: cluster)
  }

  public static func thermalCeilingHz(cluster: UInt32) -> UInt64 {
    Owner.thermalCeilingHz(cluster: cluster)
  }

  public static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 {
    Owner.workIntervalDemandPpb(cluster: cluster, at: now)
  }

  public static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    Owner.requestFrequency(cluster: cluster, hz: hz, now: now)
  }

  /// Forward coordinated catch-up exactly once per CPU pass. The owner owns
  /// the actuator's register state; the scheduler owns the serialized point
  /// at which this CPU may close its old-rate process-energy interval.
  public static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void) {
    Owner.applyPendingFrequency(on: cpu, report: report)
  }

  /// Program through the processor's deep deadline center when the owner
  /// composed one. The scheduler publishes only its own source; timer-object
  /// and accounting sources already in the center participate in the one
  /// architectural compare. Without a lane this preserves the legacy direct
  /// comparator composition exactly.
  public static func programWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    if let lane = Owner.deepTimerLane(on: cpu),
      let clocks = Owner.deepTimerClocks()
    {
      guard let executionKey = Owner.deepTimerSchedulerSource(on: cpu),
        let sleepKey = Owner.deepTimerSleepTimerSource(on: cpu),
        let sources = KernelSchedulerDeepDeadlineSources(
          cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
          lane: lane.pointee)
      else { return .refused }
      var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
      return programKernelSchedulerWakeSources(
        lane: &lane.pointee, sources: sources, schedulerWake: schedulerWake,
        clock: clocks.pointee, hardware: &hardware)
    }

    let objectWake = monotonicWakeProgramming(timerObjectsWake(on: cpu, at: now), at: now)
    let combinedWake = schedulerWake.combined
    var schedulerDeadline: UInt64?
    var objectDeadline: UInt64?
    if case .atMonotonic(let deadline) = combinedWake { schedulerDeadline = deadline }
    if case .atMonotonic(let deadline) = objectWake { objectDeadline = deadline }
    if combinedWake == .unavailable || objectWake == .unavailable { return .unavailable }
    let programmed: UInt64?
    switch (schedulerDeadline, objectDeadline) {
    case (nil, nil): programmed = nil
    case (let a?, nil): programmed = a
    case (nil, let b?): programmed = b
    case (let a?, let b?): programmed = min(a, b)
    }
    guard setDeadline(programmed) else { return .refused }
    return .programmed(programmed)
  }

  /// The split-interrupt form of wake publication. In a deadline-center
  /// composition this publishes only the scheduler source and computes the
  /// center's idle evidence; the comparator write is reserved for
  /// `finishDeepTimerInterrupt`, so scheduler thread work cannot multiply
  /// architectural timer writes inside one bounded interrupt window. A
  /// composition without a lane has no split pass and keeps the direct
  /// programming behavior.
  public static func publishWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    if let lane = Owner.deepTimerLane(on: cpu),
      let clocks = Owner.deepTimerClocks()
    {
      guard let executionKey = Owner.deepTimerSchedulerSource(on: cpu),
        let sleepKey = Owner.deepTimerSleepTimerSource(on: cpu),
        let sources = KernelSchedulerDeepDeadlineSources(
          cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
          lane: lane.pointee)
      else { return .refused }
      return publishKernelSchedulerWakeSourcesResult(
        lane: &lane.pointee, sources: sources, schedulerWake: schedulerWake,
        clock: clocks.pointee, counter: counterTicks()) ?? .refused
    }
    return programWake(on: cpu, schedulerWake: schedulerWake, at: now)
  }

  /// Begin service of the deep comparator interrupt on `cpu`, draining one
  /// bounded batch into caller-owned fixed output. The pre-drain center root
  /// in the result is the routing evidence the kernel uses to decide whether
  /// `KernelScheduler.interruptThreadWork` is part of this interrupt pass.
  public static func beginDeepTimerInterrupt(
    on cpu: Int, into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
  ) -> KernelSchedulerComparatorInterruptBegin? {
    guard let lane = Owner.deepTimerLane(on: cpu),
      let executionKey = Owner.deepTimerSchedulerSource(on: cpu),
      let sleepKey = Owner.deepTimerSleepTimerSource(on: cpu),
      let clocks = Owner.deepTimerClocks(),
      let sources = KernelSchedulerDeepDeadlineSources(
        cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
        lane: lane.pointee)
    else { return nil }
    var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
    return beginKernelSchedulerComparatorInterrupt(
      lane: &lane.pointee, sources: sources, clock: clocks.pointee,
      hardware: &hardware, into: output)
  }

  /// Finish one split deep comparator interrupt after every implicated owner
  /// has drained or republished. The single architectural compare written
  /// here represents the final center state, not each owner's intermediate
  /// mutation.
  public static func finishDeepTimerInterrupt(
    on cpu: Int
  ) -> KernelSchedulerComparatorInterruptEnd? {
    guard let lane = Owner.deepTimerLane(on: cpu),
      let clocks = Owner.deepTimerClocks()
    else { return nil }
    var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
    return finishKernelSchedulerComparatorInterrupt(
      lane: &lane.pointee, clock: clocks.pointee, hardware: &hardware)
  }

  /// Prove that a sleep-queue mutation is being made to the exact queue the
  /// processor's live scheduler registration represents. A hosted owner
  /// without deep lanes is the direct-comparator composition and proves the
  /// exact processor construction identity; with a lane, wrong identity or
  /// a dead registration refuses before the queue changes.
  public static func sleepTimerQueueMutationOwned(
    on cpu: Int, queue: borrowing OneShotTimers
  ) -> Bool {
    guard let lane = Owner.deepTimerLane(on: cpu),
      let executionKey = Owner.deepTimerSchedulerSource(on: cpu),
      let sleepKey = Owner.deepTimerSleepTimerSource(on: cpu)
    else {
      guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu) else { return false }
      return queue.queueIdentity == identity && queue.timerDomain == .monotonic
        && !queue.acceptsWakeSources
    }
    guard let sources = KernelSchedulerDeepDeadlineSources(
      cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
      lane: lane.pointee)
    else { return false }
    return sources.ownsSleepQueue(queue, in: lane.pointee)
  }

  /// Arm through the exact system-clock mutation boundary when the lane is
  /// composed. Queue mutation, center projection and the owning CPU's
  /// comparator repair are one serialized operation; the scheduler's later
  /// settle then folds this already exact queue evidence with execution
  /// evidence without needing a second queue mutation.
  public static func armSleepTimerAndRepair(
    on cpu: Int, queue: inout OneShotTimers,
    deadline: UInt64, tolerance: TimerTolerance, slack: UInt64?, cookie: UInt64,
    clock: SystemClocks, counter: UInt64
  ) -> TimerKey? {
    guard let lane = Owner.deepTimerLane(on: cpu),
      let key = Owner.deepTimerSleepTimerSource(on: cpu),
      let binding = kernelSchedulerSleepTimerDeadlineBinding(
        cpu: cpu, key: key, lane: lane.pointee),
      machine.currentCPU == cpu,
      queue.queueIdentity == binding.queueIdentity,
      queue.timerDomain == .monotonic
    else {
      guard Owner.deepTimerLane(on: cpu) == nil else { return nil }
      guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu),
        queue.queueIdentity == identity,
        queue.timerDomain == .monotonic,
        !queue.acceptsWakeSources,
        let now = clock.read(counter: counter)
      else { return nil }
      return queue.arm(
        deadline: deadline, at: now, tolerance: tolerance, slack: slack, cookie: cookie)
    }
    var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
    let armed = binding.armAndReplan(
      queue: &queue, into: &lane.pointee,
      deadline: deadline, clock: clock, counter: counter, hardware: &hardware,
      tolerance: tolerance, slack: slack, cookie: cookie)
    return armed.mutation
  }

  /// Cancel through the owner-local or foreign system-clock mutation
  /// boundary. Owner-local cancellation repairs the hosted comparator in the
  /// same operation; foreign cancellation returns the exact center kick
  /// evidence and never writes another processor's compare register.
  public static func cancelSleepTimerAndRemoteNeed(
    on cpu: Int, queue: inout OneShotTimers, _ key: TimerKey,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? {
    guard let lane = Owner.deepTimerLane(on: cpu),
      let source = Owner.deepTimerSleepTimerSource(on: cpu),
      let binding = kernelSchedulerSleepTimerDeadlineBinding(
        cpu: cpu, key: source, lane: lane.pointee),
      queue.queueIdentity == binding.queueIdentity,
      queue.timerDomain == .monotonic
    else {
      guard Owner.deepTimerLane(on: cpu) == nil else { return nil }
      guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu),
        queue.queueIdentity == identity,
        queue.timerDomain == .monotonic,
        !queue.acceptsWakeSources
      else { return nil }
      return DeepTimerRemoteResult(mutation: queue.cancel(key), need: nil)
    }
    if machine.currentCPU == cpu {
      var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
      let cancelled = binding.cancelAndReplan(
        queue: &queue, into: &lane.pointee, key,
        clock: clock, counter: counter, hardware: &hardware)
      return DeepTimerRemoteResult(mutation: cancelled.mutation, need: nil)
    }
    return binding.cancelAndRemoteNeed(
      queue: &queue, into: &lane.pointee, key, clock: clock, counter: counter)
  }

  /// Drain exact expirations through the split system-clock boundary. The
  /// operation republishes after a nonzero drain but deliberately does not
  /// write the comparator: split service uses the lane finish pass, and
  /// unsplit service reaches the scheduler's normal settle.
  public static func drainSleepTimerExpirationsAndPublish(
    on cpu: Int, queue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard let lane = Owner.deepTimerLane(on: cpu),
      let key = Owner.deepTimerSleepTimerSource(on: cpu),
      let binding = kernelSchedulerSleepTimerDeadlineBinding(
        cpu: cpu, key: key, lane: lane.pointee),
      machine.currentCPU == cpu,
      queue.queueIdentity == binding.queueIdentity,
      queue.timerDomain == .monotonic
    else {
      guard Owner.deepTimerLane(on: cpu) == nil else { return nil }
      guard let identity = kernelSchedulerSleepQueueIdentity(on: cpu),
        queue.queueIdentity == identity,
        queue.timerDomain == .monotonic,
        !queue.acceptsWakeSources
      else { return nil }
      guard let now = clock.read(counter: counter) else { return 0 }
      return unsafe queue.takeExpirationBatch(at: now, into: output)
    }
    return unsafe binding.takeExpirationBatchAndPublish(
      queue: &queue, into: &lane.pointee,
      clock: clock, counter: counter, output: output)
  }

  /// Migrate exact sleep-timer ownership through the typed system-clock
  /// adapter when both processors have deadline-center lanes. The adapter
  /// validates both live key/queue identity pairs before export and publishes
  /// both exact queue projections before returning owner-kick evidence. The
  /// scheduler's own execution sources are deliberately not part of the plan:
  /// they carry no sleep evidence in the split composition. Without lanes the
  /// direct-comparator transfer remains exactly the same queue operation.
  public static func migrateSleepTimerQueueBatch(
    from sourceCPU: Int, to destinationCPU: Int,
    sourceQueue: inout OneShotTimers, destinationQueue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockMigrationRemote {
    let maybeSourceLane = Owner.deepTimerLane(on: sourceCPU)
    let maybeDestinationLane = Owner.deepTimerLane(on: destinationCPU)
    if maybeSourceLane == nil && maybeDestinationLane == nil {
      return migrateKernelSchedulerSleepTimerQueueBatchDirect(
        from: sourceCPU, to: destinationCPU,
        sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
        output: output)
    }
    guard let sourceLane = maybeSourceLane,
      let destinationLane = maybeDestinationLane
    else {
      return DeepSystemClockMigrationRemote(
        batch: DeepTimerMigrationBatch(
          moved: 0, remaining: sourceQueue.count, refused: true),
        sourceNeed: nil, destinationNeed: nil)
    }

    // On the destination owner migration, destructive export, projection
    // publication and the architectural comparator repair are one serialized
    // operation through the destination-owner system-clock form. The repair
    // happens even when validation refuses destructive export, exactly as
    // that form requires; foreign destinations instead consume the remote
    // need below because one CPU never writes another CPU's comparator.
    guard let sourceKey = Owner.deepTimerSleepTimerSource(on: sourceCPU),
      let destinationKey = Owner.deepTimerSleepTimerSource(on: destinationCPU),
      let sourceIdentity = kernelSchedulerSleepQueueIdentity(on: sourceCPU),
      let destinationIdentity = kernelSchedulerSleepQueueIdentity(on: destinationCPU),
      let plan = DeepSystemClockMigrationPlan(
        domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
        sourceQueueIdentity: sourceIdentity, destinationQueueIdentity: destinationIdentity)
    else {
      if machine.currentCPU == destinationCPU {
        var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
        _ = unsafe destinationLane.pointee.replanComparator(clock: clock, hardware: &hardware)
      }
      return DeepSystemClockMigrationRemote(
        batch: DeepTimerMigrationBatch(
          moved: 0, remaining: sourceQueue.count, refused: true),
        sourceNeed: nil, destinationNeed: nil)
    }
    if machine.currentCPU == destinationCPU {
      var hardware = HostedKernelDeadlineHardware<Owner>(machine: machine)
      let replanned = unsafe plan.migrateAndReplan(
        sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
        sourceLane: &sourceLane.pointee, destinationLane: &destinationLane.pointee,
        clock: clock, counter: counter, hardware: &hardware, output: output)
      let batch = replanned.mutation
      guard batch.moved != 0 else {
        return DeepSystemClockMigrationRemote(
          batch: batch, sourceNeed: nil, destinationNeed: nil)
      }
      // The destination lane's hardware was repaired in the same serialized
      // operation, so its exact post-repair evidence is ordinarily quiet:
      // the scheduler must not pay a self-interrupt for a comparator that is
      // already exact. When the repair itself was refused or lost the lane
      // records that uncertainty and the evidence below is a real kick, so
      // the owner's next settle closes the hole rather than hiding it. The
      // source CPU's hardware is never touched here; its need remains the
      // foreign evidence the scheduler owes that owner.
      return DeepSystemClockMigrationRemote(
        batch: batch,
        sourceNeed: deepRemoteComparatorNeed(
          clock: clock, lane: sourceLane.pointee, counter: counter),
        destinationNeed: deepRemoteComparatorNeed(
          clock: clock, lane: destinationLane.pointee, counter: counter))
    }
    return unsafe plan.migrateAndRemoteNeed(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane.pointee, destinationLane: &destinationLane.pointee,
      clock: clock, counter: counter, output: output)
  }

  /// The hosted owner carries the pinned lanes and stable scheduler keys; the
  /// scheduler supplies the serialization and chooses owner-local versus
  /// foreign withdrawal before these hooks run.
  public static func withdrawEvacuatedDeepTimerSchedulerOnOwner(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation, clock: SystemClocks
  ) -> DeepTimerReplanResult<Bool>? {
    Owner.withdrawEvacuatedDeepTimerSchedulerOnOwner(
      cpu, evacuation: evacuation, clock: clock)
  }

  public static func withdrawEvacuatedDeepTimerSchedulerFromRemote(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? {
    Owner.withdrawEvacuatedDeepTimerSchedulerFromRemote(
      cpu, evacuation: evacuation, clock: clock, counter: counter)
  }

  public static func restoreDeepTimerScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineBinding? {
    Owner.restoreDeepTimerScheduler(on: cpu)
  }

  public static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    Owner.record(of: thread)
  }

  public static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    Owner.placement(of: thread)
  }

  public static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? {
    Owner.transactDeadlineReservation(
      thread: thread, oldPpb: oldPpb, newPpb: newPpb, mutation: mutation)
  }

  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32
  ) -> SchedulerWakeEnergyEvaluation? {
    if let table = Owner.schedulerTables.wakeEvaluationTable,
      let exact = table.wakeEvaluation(
        cpu: cpu, demandPpb: demandPpb,
        thermalCeilingHzForCluster: { cluster in Owner.thermalCeilingHz(cluster: cluster) })
    {
      return exact
    }
    return Owner.wakeEnergyEvaluation(cpu: cpu, demandPpb: demandPpb)
  }

  /// The hosted normalized tables consume the complete effective ceiling the
  /// scheduler supplies, including its persistent pressure reaction. The
  /// owner fallback receives the same ceiling; only an owner that implements
  /// neither form keeps the older platform-ceiling-only contract.
  public static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    if let table = Owner.schedulerTables.wakeEvaluationTable,
      let exact = table.wakeEvaluation(
        cpu: cpu, demandPpb: demandPpb,
        thermalCeilingHzForCluster: thermalCeilingHzForCluster)
    {
      return exact
    }
    return Owner.wakeEnergyEvaluation(
      cpu: cpu, demandPpb: demandPpb,
      thermalCeilingHzForCluster: thermalCeilingHzForCluster)
  }

  public static func workIntervalThreadExited(_ thread: UInt64) {
    Owner.workIntervalThreadExited(thread)
  }

  public static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {
    Owner.preemptionWindowClosed(window, on: cpu)
  }

  public static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan {
    Owner.timerObjectsWake(on: cpu, at: now)
  }

  public static func fireTimerObjects(on cpu: Int, at now: SystemTime) {
    Owner.fireTimerObjects(on: cpu, at: now)
  }

  public static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    Owner.targetMeter(on: cpu)
  }

  public static func directWaitExpired(_ thread: UInt64, on queue: inout KernelDirectCPU<Self>) {
    Owner.directWaitExpired(thread, on: &queue)
  }

  /// Defer preemption work exactly as the hosted exception stack does on
  /// hardware: a handler on the per-CPU stack only marks the work, and the
  /// outermost exit runs it on the interrupted thread's stack. A machine
  /// without exception stacks cannot provide that ordering, so it is a
  /// composition fault rather than a request that may be dropped.
  public static func requestThreadWork() {
    guard machine.requestThreadWork() else { Owner.fault(.threadWorkRefused) }
  }

  public static func fault(_ fault: KernelSchedulerFault) -> Never {
    Owner.fault(fault)
  }
}
