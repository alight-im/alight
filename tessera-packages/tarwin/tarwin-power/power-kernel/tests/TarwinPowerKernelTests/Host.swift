import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinPower
import TarwinPowerKernel
import TarwinPowerPolicy
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinThermal
import TarwinTime
import XCTest

/// A machine made of host threads around the native call context and the
/// power space, as a kernel composes them: its `CallMachine` routes a
/// WakeLock's destruction, last close and information to the power space.
/// The completion ports are real `CompletionPort`s the host owns by koid;
/// the Boot clock is a number the test moves.
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let power: UnsafeMutablePointer<KernelPowerSpace>
  let thermal: UnsafeMutablePointer<KernelThermalSpace>
  let thermalPropagation: UnsafeMutablePointer<ThermalPropagationTable>
  let powerPolicy: UnsafeMutablePointer<KernelPowerPolicySpace>
  let wakeSources: UnsafeMutablePointer<KernelWakeSourceSpace>
  let energy: UnsafeMutablePointer<KernelEnergySpace>
  let shutdownController: UnsafeMutablePointer<SystemShutdown>
  let sleepController: UnsafeMutablePointer<SystemSleep>
  let sleepGate: UnsafeMutablePointer<WakeGate>
  let powerState: UnsafeMutablePointer<SystemPowerStateMachine>
  var maintenanceWake: UInt64 = 0
  /// Two real cluster governors standing where a composition keeps them:
  /// serialized with their dispatches and programmed through the machine.
  let frequencyClusters: UnsafeMutableBufferPointer<ClusterGovernor>
  let page: UnsafeMutableRawBufferPointer
  let powerPageState: UnsafeMutablePointer<KernelPowerPageState>
  let powerPage: UnsafeMutablePointer<KernelPowerPage>

  final class Port {
    let header: UnsafeMutablePointer<ObjectHeader>
    var queue: CompletionPort
    let lock = NSLock()
    var retains = 0
    var wakes = 0
    init(header: UnsafeMutablePointer<ObjectHeader>, queue: consuming CompletionPort) {
      self.header = header
      self.queue = queue
    }
  }

  private let condition = NSCondition()
  private var ports: [UInt64: Port] = [:]
  private var ends: [WaitEnd?]
  private var blockedTickets: [SleepTicket?]
  private var deadlines: [UInt64]
  private var storage: [UnsafeMutableRawPointer] = []
  // What the test reads back.
  var boot: UInt64 = 1_000
  var entitlements: [UInt64: UInt64] = [:]
  var frontMost: Set<UInt64> = []
  var audio: Set<UInt64> = []
  var systemServices: Set<UInt64> = []
  var admitWakeSources = true
  var refuseFrequencyActuator = false
  /// Positive frequency-enforcement evidence the host's synchronous actuator
  /// normally has; a test clears it to model hardware that accepted a write
  /// without evidence that the ceiling is in force.
  var frequencyEnforcementEvidence = true
  var refuseShutdownDevice = -1
  var refusePlatformShutdown = false
  var unresumableDevice = -1
  var refuseSleepDevice = -1
  var unresumableSleepDevice = -1
  var refuseSleepArm = false
  var refuseSleepArmDevice = -1
  var refuseSleepCPUs = false
  var refuseSleepMemory = false
  var refuseSleepDrain = false
  var sleepWakeCause: WakeCause? = .interrupt
  var sleepTimers = SystemSleepTimers()
  private(set) var shutdownLog: [Int] = []
  private(set) var platformShutdowns: [ShutdownKind] = []
  private(set) var sleepLog: [Int] = []
  private(set) var armedWakeSources: [UInt64] = []
  private(set) var disarmedWakeSources: [UInt64] = []
  private(set) var sleepAdmissions: [(SleepMode, UInt64, UInt64)] = []
  private(set) var sleepFinishes: [(SleepExit, UInt64)] = []
  private(set) var powerEvents: [PowerStateEvent] = []
  private(set) var sleepFollowUps: [SleepFollowUp] = []
  private(set) var programmedMaximums: [Int: UInt64] = [:]
  enum ThermalStep: Equatable {
    case program(UInt32)
    case enforce(UInt32)
    case observed
  }
  private(set) var thermalSteps: [ThermalStep] = []
  private(set) var thermalObservations: [
    (evaluation: ThermalZoneEvaluation, at: UInt64, infoPublications: Int)
  ] = []
  private(set) var thermalEnforcements: [UInt32: ThermalPressureDecision] = [:]
  var firmwareTemperatures: [UInt64: Int] = [:]
  var firmwareTemperature: Int?
  private(set) var firmwareSensorReads: [(zone: UInt64, owner: UInt64)] = []
  private(set) var pollingGranted: [(process: UInt64, cpu: UInt32)] = []
  private(set) var pollingRevoked: [(process: UInt64, cpu: UInt32)] = []
  private(set) var audits: [WakeHolder] = []
  private(set) var wakeLockEnds: [(holder: WakeHolder, state: WakeLockState)] = []
  private(set) var resumed: [(process: UInt64, deadline: UInt64)] = []
  private(set) var announced: [UInt64] = []
  private(set) var thermalPollDeadlines: [UInt64] = []
  var powerDeadlineHandler: ((UInt64) -> Void)?
  var thermalPollDeadlineHandler: ((UInt64) -> Void)?
  private(set) var infoPublications = 0
  private(set) var signalChanges = 0
  private(set) var destroyedElsewhere = 0
  var recording = true

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  static let frequencyControlPoints: [UInt64] = [
    500_000_000, 800_000_000, 1_000_000_000, 1_200_000_000, 1_500_000_000, 2_000_000_000,
  ]

  static var frequencyLimits: ClusterThermalLimits {
    ClusterThermalLimits(
      nominalHz: 2_000_000_000, fairHz: 1_500_000_000, seriousHz: 1_000_000_000,
      criticalHz: 500_000_000, windowNs: 1_000_000, utilityBackgroundNs: 200_000,
      userInitiatedNs: 500_000)!
  }

  static let wide = JobLimits(
    processes: 1 << 20, threadsPerProcess: 4096, handlesPerProcess: 1 << 20, footprint: .max,
    cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0,
    killOnClose: false)

  static func policy(cpuDefault: UInt64 = 1_000, cpuMaximum: UInt64 = 10_000) -> WakeLockPolicy {
    WakeLockPolicy(
      cpu: WakeLockKindPolicy(scope: .system, defaultTimeout: cpuDefault, maximumTimeout: cpuMaximum)!,
      display: WakeLockKindPolicy(scope: .device(1), defaultTimeout: 0, maximumTimeout: 0)!,
      audio: WakeLockKindPolicy(scope: .device(2), defaultTimeout: 0, maximumTimeout: 0)!,
      network: WakeLockKindPolicy(scope: .device(3), defaultTimeout: 500, maximumTimeout: 5_000)!)!
  }

  static func sample(percent: UInt32 = 71, updated: UInt64 = 5) -> PowerSample {
    PowerSample(
      percent: percent, state: 1, external: 0, thermal: .nominal, lowPower: false,
      timeToEmpty: 3_600, timeToFull: 0, drawMilliwatts: 4_200, cpuThrottle: 0, gpuThrottle: 0,
      updated: updated)!
  }

  init(
    locks lockLimit: Int = 8, alarms alarmLimit: Int = 8, objects objectPool: Int? = nil,
    threads: Int = 8, cpus: Int = 8, userWords: Int = 64, processes: Int = 8,
    policy: WakeLockPolicy = Host.policy(), zones zoneLimit: Int = 8,
    polls pollLimit: Int? = nil, clusters clusterCount: Int = 2, form: MachineForm = .desktop,
    wakeSources sourceLimit: Int = 8, standby: Bool = false, thermalPressure pressureLimit: Int = 0
  ) {
    ends = Array(repeating: nil, count: threads)
    blockedTickets = Array(repeating: nil, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    wordCount = userWords
    words = .allocate(capacity: userWords)
    words.initialize(repeating: 0, count: userWords)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    power = .allocate(capacity: 1)
    thermal = .allocate(capacity: 1)
    thermalPropagation = .allocate(capacity: 1)
    powerPolicy = .allocate(capacity: 1)
    wakeSources = .allocate(capacity: 1)
    energy = .allocate(capacity: 1)
    shutdownController = .allocate(capacity: 1)
    sleepController = .allocate(capacity: 1)
    sleepGate = .allocate(capacity: 1)
    powerState = .allocate(capacity: 1)
    let clusters: UnsafeMutableBufferPointer<ClusterGovernor> = .allocate(capacity: clusterCount)
    for index in 0..<clusters.count {
      var governor = ClusterGovernor(limits: Host.frequencyLimits, now: 1_000)
      _ = governor.refresh(
        evaluation: ThermalZoneEvaluation(
          band: .nominal, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true),
        programMaximum: { _ in true })
      clusters.initializeElement(at: index, to: governor)
    }
    frequencyClusters = clusters
    page = .allocate(byteCount: 4096, alignment: 4096)
    powerPageState = .allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(powerPageState))
    powerPageState.initialize(to: KernelPowerPageState(page: page)!)
    powerPage = .allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(powerPage))
    powerPage.initialize(to: KernelPowerPage(state: powerPageState))
    let baseline = Host.sample()
    precondition(
      powerPage.pointee.publishService(
        percent: baseline.percent, state: baseline.state, external: baseline.external,
        lowPower: baseline.lowPower, timeToEmpty: baseline.timeToEmpty,
        timeToFull: baseline.timeToFull, drawMilliwatts: baseline.drawMilliwatts,
        gpuThrottle: baseline.gpuThrottle, thermal: baseline.thermal, at: baseline.updated,
        notify: {}))
    powerState.initialize(
      to: SystemPowerStateMachine(
        bootNow: 1_000,
        standby: standby ? StandbyPolicy(maintenanceBudget: 100, spuriousLimit: 2) : nil))
    storage.append(UnsafeMutableRawPointer(powerState))
    storage.append(UnsafeMutableRawPointer(frequencyClusters.baseAddress!))
    let jobs = 4
    let events = 8
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, cpus)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, 16),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
    let nodes = slab(JobNode.self, jobs)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processes)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: Host.wide, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)

    let lockSlots = slab(WakeLockSlot.self, lockLimit)
    lockSlots.initialize(repeating: WakeLockSlot())
    var bucketCount = 1
    while bucketCount < lockLimit { bucketCount *= 2 }
    let buckets = slab(Int.self, bucketCount)
    buckets.initialize(repeating: -1)
    let alarmSlots = slab(WakeAlarmSlot.self, alarmLimit)
    alarmSlots.initialize(repeating: WakeAlarmSlot())
    var powerAlarms = WakeAlarms(slots: alarmSlots)!
    if standby {
      maintenanceWake = powerAlarms.schedulePeriodic(
        process: 1, port: 1, key: 0, deadline: 1_500, tolerance: 0, period: 1_000)
    }
    let state = UnsafeMutablePointer<KernelPowerState>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(state))
    state.initialize(
      to: KernelPowerState(
        locks: WakeLocks(slots: lockSlots, deviceBuckets: buckets)!,
        alarms: powerAlarms))
    let pool = objectPool ?? lockLimit * 2
    var indexCount = 2
    while indexCount < pool * 2 { indexCount *= 2 }
    power.initialize(
      to: KernelPowerSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        state: state, policy: policy, page: UnsafeRawBufferPointer(page),
        lockRecords: slab(WakeLockRecord.self, pool), lockHeaders: slab(ObjectHeader.self, pool),
        lockIndex: slab(Int.self, indexCount), objectOfLock: slab(Int.self, lockLimit),
        alarmPorts: slab(WakeAlarmPort.self, alarmLimit))!)

    let zoneSlots = slab(ThermalZoneSlot.self, zoneLimit)
    zoneSlots.initialize(repeating: ThermalZoneSlot())
    var ownerCount = 1
    while ownerCount < zoneLimit { ownerCount *= 2 }
    let owners = slab(Int.self, ownerCount)
    owners.initialize(repeating: -1)
    let firmwarePollLimit = pollLimit ?? zoneLimit
    let pollSlots = slab(ThermalPollSlot.self, firmwarePollLimit)
    pollSlots.initialize(repeating: ThermalPollSlot())
    var pollBucketCount = 1
    while pollBucketCount < firmwarePollLimit { pollBucketCount *= 2 }
    let pollZoneBuckets = slab(Int.self, pollBucketCount)
    pollZoneBuckets.initialize(repeating: -1)
    let pollOwnerBuckets = slab(Int.self, pollBucketCount)
    pollOwnerBuckets.initialize(repeating: -1)
    let zones = UnsafeMutablePointer<KernelThermalState>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(zones))
    zones.initialize(
      to: KernelThermalState(
        zones: ThermalZones(slots: zoneSlots, ownerBuckets: owners)!,
        polls: ThermalPoll(
          slots: pollSlots, zoneBuckets: pollZoneBuckets, ownerBuckets: pollOwnerBuckets)!))
    let propagationSlots = slab(ThermalPropagationSlot.self, clusterCount)
    propagationSlots.initialize(repeating: ThermalPropagationSlot())
    guard var propagation = ThermalPropagationTable(slots: propagationSlots) else {
      preconditionFailure("fresh propagation slots were rejected")
    }
    for cluster in 0..<clusterCount {
      precondition(
        propagation.register(cluster: UInt32(cluster), limits: Host.frequencyLimits),
        "a compact test cluster was rejected")
    }
    storage.append(UnsafeMutableRawPointer(thermalPropagation))
    thermalPropagation.initialize(to: propagation)
    var pressurePointer: UnsafeMutablePointer<ThermalPressureBroadcaster>?
    if pressureLimit > 0 {
      let subscriberSlots = slab(ThermalSubscriberSlot.self, pressureLimit)
      subscriberSlots.initialize(repeating: ThermalSubscriberSlot())
      var pressureBucketCount = 1
      while pressureBucketCount < pressureLimit { pressureBucketCount *= 2 }
      let pressureOwners = slab(Int.self, pressureBucketCount)
      pressureOwners.initialize(repeating: -1)
      let pressureSubscribers = slab(Int.self, pressureBucketCount)
      pressureSubscribers.initialize(repeating: -1)
      guard
        let broadcaster = ThermalPressureBroadcaster(
          slots: subscriberSlots, ownerBuckets: pressureOwners,
          subscriberBuckets: pressureSubscribers)
      else { preconditionFailure("fresh thermal pressure slots were rejected") }
      let pressure = UnsafeMutablePointer<ThermalPressureBroadcaster>.allocate(capacity: 1)
      pressure.initialize(to: broadcaster)
      storage.append(UnsafeMutableRawPointer(pressure))
      pressurePointer = pressure
    }
    thermal.initialize(
      to: KernelThermalSpace(
        state: zones, form: form, propagation: thermalPropagation, pressure: pressurePointer,
        powerPage: UnsafePointer(powerPage)))

    let allowanceSlots = slab(PollingAllowanceSlot.self, cpus)
    allowanceSlots.initialize(repeating: PollingAllowanceSlot())
    var cpuBuckets = 1
    while cpuBuckets < cpus { cpuBuckets *= 2 }
    let allowanceBuckets = slab(Int32.self, cpuBuckets)
    let policyState = UnsafeMutablePointer<KernelPowerPolicyState>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(policyState))
    policyState.initialize(
      to: KernelPowerPolicyState(
        policy: PowerResourcePolicy(slots: allowanceSlots, buckets: allowanceBuckets)!))
    powerPolicy.initialize(to: KernelPowerPolicySpace(state: policyState))

    let sourceSlots = slab(WakeSourceSlot.self, sourceLimit)
    sourceSlots.initialize(repeating: WakeSourceSlot())
    var ownerBuckets = 1
    while ownerBuckets < sourceLimit { ownerBuckets *= 2 }
    let sourceOwners = slab(Int.self, ownerBuckets)
    sourceOwners.initialize(repeating: -1)
    var deviceBuckets = 1
    while deviceBuckets < sourceLimit { deviceBuckets *= 2 }
    let sourceDevices = slab(Int.self, deviceBuckets)
    sourceDevices.initialize(repeating: -1)
    let sourceScratch = slab(UInt64.self, sourceLimit)
    sourceScratch.initialize(repeating: 0)
    let sourceState = UnsafeMutablePointer<KernelWakeSourceState>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(sourceState))
    sourceState.initialize(
      to: KernelWakeSourceState(
        registry: WakeSourceRegistry(
          slots: sourceSlots, ownerBuckets: sourceOwners, deviceBuckets: sourceDevices)!,
        scratch: sourceScratch))
    wakeSources.initialize(to: KernelWakeSourceSpace(state: sourceState))

    let accountSlots = slab(EnergyAccountSlot.self, processes)
    accountSlots.initialize(repeating: EnergyAccountSlot())
    let cpuSlots = slab(EnergyCPUSlot.self, cpus)
    cpuSlots.initialize(repeating: EnergyCPUSlot())
    let counterSlots = slab(EnergyCounterSlot.self, 8)
    counterSlots.initialize(repeating: EnergyCounterSlot())
    let energyKoids = slab(UInt64.self, processes)
    energyKoids.initialize(repeating: 0)
    let energyState = UnsafeMutablePointer<KernelEnergyState>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(energyState))
    guard
      let exactEnergyState = KernelEnergyState(
        ledger: EnergyLedger(
          id: 7, accounts: accountSlots, cpus: cpuSlots, counters: counterSlots)!,
        koids: energyKoids)
    else { preconditionFailure("exactly sized energy attribution storage was rejected") }
    energyState.initialize(to: exactEnergyState)
    energy.initialize(to: KernelEnergySpace(state: energyState))

    let shutdownEdges = slab(PowerEdge.self, 2)
    shutdownEdges.initializeElement(at: 0, to: PowerEdge(dependent: 0, provider: 1))
    shutdownEdges.initializeElement(at: 1, to: PowerEdge(dependent: 1, provider: 2))
    let shutdownScratch = slab(Int.self, suspendScratchCount(nodes: 3, edges: 2)!)
    shutdownScratch.initialize(repeating: 0)
    let shutdownOrder = slab(Int.self, 3)
    shutdownOrder.initialize(repeating: 0)
    storage.append(UnsafeMutableRawPointer(shutdownController))
    shutdownController.initialize(
      to: SystemShutdown(
        nodes: 3, dependencies: UnsafeBufferPointer(shutdownEdges),
        scratch: shutdownScratch, order: shutdownOrder)!)

    sleepGate.initialize(to: WakeGate())
    storage.append(UnsafeMutableRawPointer(sleepGate))
    let sleepEdges = slab(PowerEdge.self, 2)
    sleepEdges.initializeElement(at: 0, to: PowerEdge(dependent: 0, provider: 1))
    sleepEdges.initializeElement(at: 1, to: PowerEdge(dependent: 1, provider: 2))
    let sleepScratch = slab(Int.self, suspendScratchCount(nodes: 3, edges: 2)!)
    sleepScratch.initialize(repeating: 0)
    let sleepOrder = slab(Int.self, 3)
    sleepOrder.initialize(repeating: 0)
    storage.append(UnsafeMutableRawPointer(sleepController))
    sleepController.initialize(
      to: SystemSleep(
        nodes: 3, dependencies: UnsafeBufferPointer(sleepEdges),
        scratch: sleepScratch, order: sleepOrder, gate: UnsafePointer(sleepGate),
        connectedStandbySupported: standby)!)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
    page.deallocate()
  }

  var machine: Machine { Machine(host: self, threadSlot: 0, cpuSlot: 0, objectWait: false) }

  /// A completion port with room for `packets` packets; the caller installs
  /// a handle to it.
  func port(packets: Int) -> Port {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.write)!)
    storage.append(UnsafeMutableRawPointer(header))
    let slots = slab(PortSlot.self, packets)
    slots.initialize(repeating: PortSlot())
    let port = Port(header: header, queue: CompletionPort(storage: slots)!)
    record { $0.ports[header.pointee.koid] = port }
    return port
  }
  /// Any object that is not a port.
  func other() -> UnsafePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated)!)
    storage.append(UnsafeMutableRawPointer(header))
    return UnsafePointer(header)
  }
  func take(_ port: Port) -> PortPacket? {
    port.lock.lock()
    defer { port.lock.unlock() }
    return port.queue.take()
  }
  /// `Port.cancel(key)`: the port marks the operations and the kernel routes
  /// each to the provider that owns its source, outside the port's lock.
  func cancel(_ port: Port, key: UInt64) -> Int {
    var routed: [(UInt64, PortOperation)] = []
    port.lock.lock()
    let count = port.queue.cancelWithSource(key: key) { routed.append(($0, $1)) }
    port.lock.unlock()
    for (source, operation) in routed
    where power.pointee.ownsWake(source: source, operation: operation) {
      power.pointee.cancelWake(port: port.header.pointee.koid, operation: operation, machine: machine)
    }
    return count
  }
  func retains(_ port: Port) -> Int {
    condition.lock()
    defer { condition.unlock() }
    return port.retains
  }

  func process(handles: Int, entitlements: UInt64 = TarwinEntitlement.powerWake | TarwinEntitlement.powerWakeLock)
    -> UnsafeMutablePointer<ProcessCallState>
  {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    let process = tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: machine)!
    record { $0.entitlements[process.pointee.koid] = entitlements }
    return process
  }

  func context(_ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0, objectWait: Bool = false)
    -> KernelCallContext<Machine>
  {
    KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(host: self, threadSlot: thread, cpuSlot: thread, objectWait: objectWait))
  }

  func isBlocked(_ thread: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return blockedTickets[thread] != nil
  }
  func read<T>(_ body: (Host) -> T) -> T {
    condition.lock()
    defer { condition.unlock() }
    return body(self)
  }
  fileprivate func record(_ body: (Host) -> Void) {
    condition.lock()
    body(self)
    condition.unlock()
  }

  func setBytes(_ bytes: [UInt8], at address: UInt64) {
    for (index, byte) in bytes.enumerated() {
      UnsafeMutableRawPointer(words).storeBytes(
        of: byte, toByteOffset: Int(address - Host.userBase) + index, as: UInt8.self)
    }
  }
  func bytes(at address: UInt64, count: Int) -> [UInt8] {
    (0..<count).map {
      UnsafeRawPointer(words).load(fromByteOffset: Int(address - Host.userBase) + $0, as: UInt8.self)
    }
  }

  fileprivate func schedule(_ event: AddressChange, deadline: UInt64) {
    condition.lock()
    switch event {
    case .block(let ticket, _, _):
      blockedTickets[ticket.slot] = ticket
      deadlines[ticket.slot] = deadline
      ends[ticket.slot] = nil
    case .ready(let ticket, _, _, let reason):
      ends[ticket.slot] = reason
      condition.broadcast()
    case .move: break
    }
    condition.unlock()
  }

  fileprivate func park(_ ticket: SleepTicket, queue: UnsafePointer<AddressQueue>) -> WaitEnd {
    condition.lock()
    while ends[ticket.slot] == nil {
      let deadline = deadlines[ticket.slot]
      let now = DispatchTime.now().uptimeNanoseconds
      if deadline == .max {
        condition.wait()
      } else if now < deadline {
        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
      } else {
        condition.unlock()
        _ = queue.pointee.finish(
          ticket, reason: .timeout, change: { self.schedule($0, deadline: .max) })
        condition.lock()
      }
    }
    let end = ends[ticket.slot]!
    ends[ticket.slot] = nil
    blockedTickets[ticket.slot] = nil
    condition.unlock()
    return end
  }

  struct Copy: UserCopyPrimitive {
    let host: Host
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      guard address >= Host.userBase, address - Host.userBase + bytes <= UInt64(host.wordCount * 8)
      else { return nil }
      return Int(address - Host.userBase)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      index(address, 1).map { UnsafeRawPointer(host.words).load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      index(address, 8).map {
        UnsafeRawPointer(host.words).loadUnaligned(fromByteOffset: $0, as: UInt64.self)
      }
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard let at = index(address, 8) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt64.self)
      return true
    }
  }

  struct Word: PinnedWaitWord {
    let copy: Copy
    let address: UInt64
    let width: UInt32
    var physical: WaitAddress {
      WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
    }
    func load() -> UInt64? {
      var value: UInt64 = 0
      for index in 0..<UInt64(width) {
        guard let byte = copy.loadUserByte(from: address + index) else { return nil }
        value |= UInt64(byte) << (index * 8)
      }
      return value
    }
  }

  /// The kernel's owner of ports: a port is found by koid, never by handle.
  struct Ports: IoPorts {
    let host: Host
    private func find(_ koid: UInt64) -> Port? { host.read { $0.ports[koid] } }
    mutating func retainPort(_ port: UInt64) -> Bool {
      guard let found = find(port) else { return false }
      host.record { _ in found.retains += 1 }
      return true
    }
    mutating func withLockedPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {
      guard let found = find(port) else { return }
      found.lock.lock()
      visit(&found.queue)
      found.lock.unlock()
    }
    mutating func wakePort(_ port: UInt64, count: Int) {
      guard let found = find(port) else { return }
      host.record { _ in found.wakes += count }
    }
    mutating func releasePort(_ port: UInt64) {
      guard let found = find(port) else { return }
      host.record { _ in
        XCTAssertGreaterThan(found.retains, 0, "a port was released more often than retained")
        found.retains -= 1
      }
    }
  }

  struct Machine: PowerCallMachine {
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    let objectWait: Bool
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
      let word = Word(copy: copy, address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      host.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd {
      host.park(
        ticket,
        queue: objectWait ? host.space.pointee.objectWaits : host.space.pointee.addressWaits)
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      guard object.pointee.kind == TarwinKind.wakeLock else { return .unsupported }
      return host.power.pointee.info(
        object, version: version, address: address, bytesAvailable: bytesAvailable, machine: self)
    }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.power.pointee.destroy(header) { return }
      host.record { $0.destroyedElsewhere += 1 }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {
      if kind == TarwinKind.wakeLock { host.power.pointee.lastHandleClosed(koid: koid) }
    }
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
      host.record { $0.signalChanges += 1 }
    }
    // The power half.
    func withPowerPorts<R>(_ body: (inout Ports) -> R) -> R {
      var ports = Ports(host: host)
      return body(&ports)
    }
    func bootTime() -> UInt64 { host.read { $0.boot } }
    func holdsPowerEntitlement(
      _ entitlement: UInt64, process: UnsafeMutablePointer<ProcessCallState>
    ) -> Bool {
      let koid = process.pointee.koid
      return host.read { ($0.entitlements[koid] ?? 0) & entitlement != 0 }
    }
    func isFrontMost(process: UInt64) -> Bool { host.read { $0.frontMost.contains(process) } }
    func hasAudioOutput(process: UInt64) -> Bool { host.read { $0.audio.contains(process) } }
    func auditWakeLock(_ holder: WakeHolder) {
      host.record { if $0.recording { $0.audits.append(holder) } }
    }
    func powerWakeLockEnded(_ holder: WakeHolder, state: WakeLockState) {
      host.record { if $0.recording { $0.wakeLockEnds.append((holder, state)) } }
    }
    func resumeForWake(process: UInt64, deadline: UInt64) {
      host.record { if $0.recording { $0.resumed.append((process, deadline)) } }
    }
    func powerDeadlineChanged(_ deadline: UInt64) {
      host.record { if $0.recording { $0.announced.append(deadline) } }
      host.powerDeadlineHandler?(deadline)
    }
    func powerInfoPublished() {
      host.record { if $0.recording { $0.infoPublications += 1 } }
    }
    func powerSystemService(process: UInt64) -> Bool {
      host.read { $0.systemServices.contains(process) }
    }
    func powerRegisterWakeSource(
      owner: UInt64, device: UInt64, kind: WakeSourceKind,
      register: () -> PowerWakeSourceRegistration
    ) -> PowerWakeSourceRegistration {
      host.read { $0.admitWakeSources } ? register() : .inadmissible
    }
    func powerPollingGranted(process: UInt64, cpu: UInt32) {
      host.record { if $0.recording { $0.pollingGranted.append((process, cpu)) } }
    }
    func powerPollingRevoked(process: UInt64, cpu: UInt32) {
      host.record { if $0.recording { $0.pollingRevoked.append((process, cpu)) } }
    }
    func powerFrequencyCeiling(
      cluster: UInt32, hertz: UInt64,
      apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
    ) -> PowerFrequencyCeilingApplication {
      guard Int(cluster) < host.frequencyClusters.count else { return .noSuchCluster }
      let effective: UInt64
      if hertz == 0 {
        effective = 0
      } else if let point = Host.frequencyControlPoints.last(where: { $0 <= hertz }) {
        effective = point
      } else {
        return .unsatisfiable
      }
      let index = Int(cluster)
      let applied = apply(&host.frequencyClusters[index], effective) { hz in
        guard !host.read({ $0.refuseFrequencyActuator }) else { return false }
        host.record { $0.programmedMaximums[index] = hz }
        return true
      }
      return applied ? .applied : .actuatorRefused
    }
    func powerThermalProgramFrequency(
      cluster: UInt32, evaluation: ThermalZoneEvaluation,
      apply: (inout ClusterGovernor, (UInt64) -> Bool) -> ThermalFrequencyApplication
    ) -> ThermalFrequencyApplication? {
      guard Int(cluster) < host.frequencyClusters.count else { return nil }
      let index = Int(cluster)
      return apply(&host.frequencyClusters[index]) { hz in
        host.record {
          if $0.recording {
            $0.thermalSteps.append(.program(cluster))
            $0.programmedMaximums[index] = hz
          }
        }
        return !host.read { $0.refuseFrequencyActuator }
      }
    }
    func powerThermalFrequencyKept(
      cluster: UInt32, application: ThermalFrequencyApplication
    ) -> Bool {
      application.actuatorAccepted && host.read { $0.frequencyEnforcementEvidence }
    }
    func powerThermalEnforce(cluster: UInt32, decision: ThermalPressureDecision) {
      host.record {
        if $0.recording {
          $0.thermalSteps.append(.enforce(cluster))
          $0.thermalEnforcements[cluster] = decision
        }
      }
    }
    func powerThermalCPUThrottle(
      round: ThermalPropagationRound, decisions: UnsafePointer<ThermalPropagationTable>
    ) -> UInt32 {
      var throttle: UInt32 = 0
      unsafe decisions.pointee.forEachTarget { target in
        if let decision = target.latest { throttle = max(throttle, decision.cpuThrottlePercent) }
      }
      return throttle
    }
    func powerThermalEvaluationApplied(_ evaluation: ThermalZoneEvaluation, at now: UInt64) {
      host.record {
        if $0.recording {
          $0.thermalSteps.append(.observed)
          $0.thermalObservations.append(
            (evaluation: evaluation, at: now, infoPublications: $0.infoPublications))
        }
      }
    }
    func powerReadThermalSensor(zone: UInt64, owner: UInt64) -> Int? {
      host.record {
        if $0.recording { $0.firmwareSensorReads.append((zone: zone, owner: owner)) }
      }
      return host.read { $0.firmwareTemperatures[zone] ?? $0.firmwareTemperature }
    }
    func powerThermalPollDeadlineChanged(_ deadline: UInt64) {
      host.record { if $0.recording { $0.thermalPollDeadlines.append(deadline) } }
      host.thermalPollDeadlineHandler?(deadline)
    }

    /// The test plane: device 0 depends on 1 depends on 2, so a shutdown
    /// quiesces 0, 1, 2 and a rollback restores 2, 1, 0. The log records a
    /// sleep of `index` as `index`, a resume as 100 + `index` and the
    /// platform primitive as 200, so a test sees the exact ordering.
    func powerShutdown(
      kind: ShutdownKind,
      run: (inout SystemShutdown, (Int) -> Bool, (ShutdownKind) -> Bool, (Int) -> Bool)
        -> ShutdownResult
    ) -> ShutdownResult {
      run(&host.shutdownController.pointee, { index in
        host.record { $0.shutdownLog.append(index) }
        return host.read { $0.refuseShutdownDevice != index }
      }, { shutdownKind in
        host.record {
          $0.shutdownLog.append(200)
          $0.platformShutdowns.append(shutdownKind)
        }
        return host.read { !$0.refusePlatformShutdown }
      }, { index in
        host.record { $0.shutdownLog.append(100 + index) }
        return host.read { $0.unresumableDevice != index }
      })
    }
    func powerShutdownAccepted(_ kind: ShutdownKind, at now: UInt64) {
      guard let event = host.powerState.pointee.powerOff(at: now) else {
        XCTFail("the power state machine refused an accepted shutdown")
        return
      }
      host.record { $0.powerEvents.append(event) }
    }
    func powerShutdownRecovery(
      run: (inout SystemShutdown, (Int) -> Bool) -> ShutdownResult
    ) -> ShutdownResult {
      run(&host.shutdownController.pointee) { index in
        host.record { $0.shutdownLog.append(100 + index) }
        return host.read { $0.unresumableDevice != index }
      }
    }

    /// The test sleep plane uses the same dependency chain as shutdown. The
    /// log records arming as 200, suspending `index` as `index`, CPU/memory
    /// stages as 400...800 and resuming `index` as 100 + `index`, so a test
    /// sees dependency order and rollback order exactly.
    func withPowerSleepController<R>(_ body: (inout SystemSleep) -> R) -> R? {
      body(&host.sleepController.pointee)
    }
    func powerSleepTimersOwed() -> SystemSleepTimers? { host.read { $0.sleepTimers } }
    func powerSleepMaintenanceWake(for mode: SleepMode) -> UInt64? {
      mode == .connectedStandby ? host.maintenanceWake : nil
    }
    func powerSleepArmWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
      host.record { $0.sleepLog.append(200) }
      guard host.read({ !$0.refuseSleepArm }) else { return false }
      return host.wakeSources.pointee.armForSleep(
        token: token,
        arm: { source, _ in
          guard host.read({ Int(source.device) != $0.refuseSleepArmDevice }) else { return false }
          host.record { $0.armedWakeSources.append(source.id) }
          return true
        },
        disarm: { source, _ in
          host.record { $0.disarmedWakeSources.append(source.id) }
        })
    }
    func powerSleepSuspendDevice(_ node: Int) -> Bool {
      host.record { $0.sleepLog.append(node) }
      return host.read { $0.refuseSleepDevice != node }
    }
    func powerSleepResumeDevice(_ node: Int) -> Bool {
      host.record { $0.sleepLog.append(100 + node) }
      return host.read { $0.unresumableSleepDevice != node }
    }
    func powerSleepDisarmAndDrain(token: UInt64) -> Bool {
      host.record { $0.sleepLog.append(300) }
      let disarmed = host.wakeSources.pointee.disarmForSleep(token: token) { source, _ in
        host.record { $0.disarmedWakeSources.append(source.id) }
        return host.read { !$0.refuseSleepDrain }
      }
      return disarmed && host.read { !$0.refuseSleepDrain }
    }
    func powerSleepParkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
      host.record { $0.sleepLog.append(400) }
      return host.read { !$0.refuseSleepCPUs }
    }
    func powerSleepPrepareMemorySelfRefresh() -> Bool {
      host.record { $0.sleepLog.append(500) }
      return host.read { !$0.refuseSleepMemory }
    }
    func powerSleepParkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {
      host.record { $0.sleepLog.append(600) }
      if let cause = host.read({ $0.sleepWakeCause }) {
        _ = host.sleepGate.pointee.signal(token, cause: cause, kick: {})
      }
    }
    func powerSleepFinishMemorySelfRefresh() { host.record { $0.sleepLog.append(700) } }
    func powerSleepResumeSecondaryCPUs() { host.record { $0.sleepLog.append(800) } }
    func powerSleepAdmitted(_ mode: SleepMode, token: UInt64, at now: UInt64) {
      guard let event = host.powerState.pointee.beginSleep(mode, at: now) else {
        XCTFail("the power state machine refused an admitted sleep")
        return
      }
      host.record {
        $0.sleepAdmissions.append((mode, token, now))
        $0.powerEvents.append(event)
      }
    }
    func powerSleepFinished(_ exit: SleepExit, at now: UInt64) {
      guard let finished = host.powerState.pointee.finishSleep(exit, at: now) else {
        XCTFail("the power state machine refused a finished sleep")
        return
      }
      host.record {
        $0.sleepFinishes.append((exit, now))
        $0.powerEvents.append(finished.event)
        $0.sleepFollowUps.append(finished.followUp)
      }
    }

    // The task half: these tests run no thread calls.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) { XCTFail("a power call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation {
      XCTFail("a power call created a thread")
      return .outOfMemory
    }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }
  }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

/// One process as its threads see the kernel: the power calls and the
/// generic handle and object calls over one call context.
struct Client {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var calls: KernelCallContext<Host.Machine>
  var powerCalls: PowerCalls<KernelPowerContext<Host.Machine>>
  var handles: HandleCalls<KernelCallContext<Host.Machine>>
  var properties: ObjectPropertyCalls<KernelCallContext<Host.Machine>>
  var koid: UInt64 { process.pointee.koid }

  init(
    _ host: Host, handles count: Int = 32,
    entitlements: UInt64 = TarwinEntitlement.powerWake | TarwinEntitlement.powerWakeLock
  ) {
    self.host = host
    process = host.process(handles: count, entitlements: entitlements)
    calls = host.context(process)
    powerCalls = PowerCalls(
      context: KernelPowerContext(calls: calls, space: UnsafePointer(host.power)))
    handles = HandleCalls(context: calls)
    properties = ObjectPropertyCalls(context: calls)
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }
  mutating func install(_ port: Host.Port, rights: UInt64 = TarwinRights.write | TarwinRights.read)
    -> UInt64
  {
    install(UnsafePointer(port.header), rights: rights)
  }
  /// `WakeLock.acquire`; the reason is placed in user memory first.
  mutating func acquire(
    kind: UInt64 = 0, reason: String = "sync", timeout: UInt64 = 0, port: UInt64, key: UInt64 = 7
  ) -> UInt64 {
    let bytes = Array(reason.utf8)
    host.setBytes(bytes, at: Host.userBase)
    return powerCalls.call(
      TarwinCall.wakeLockAcquire, [kind, Host.userBase, UInt64(bytes.count), timeout, port, key]
    ).status
  }
  mutating func schedule(deadline: UInt64, tolerance: UInt64 = 0, port: UInt64, key: UInt64 = 9)
    -> UInt64
  {
    powerCalls.call(TarwinCall.powerScheduleWake, [deadline, tolerance, port, key]).status
  }
  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(handles.call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
    host.power.pointee.settle(machine: host.machine)
  }
  /// `Object.info` of a WakeLock into user memory; the bytes on success.
  mutating func info(_ name: UInt64, bytes: UInt64 = 96) -> (status: UInt64, record: [UInt8]) {
    let address = Host.userBase + 128
    let result = properties.call(
      TarwinCall.objectInfo, [name, UInt64(TarwinKind.wakeLock), 1, address, bytes])
    return (result.status, result.status == 0 ? host.bytes(at: address, count: Int(result.first)) : [])
  }
  mutating func signals(_ name: UInt64) -> UInt32 {
    if case .value(let signals) = calls.withObject(named: name, need: 0, { $0.pointee.signals }) {
      return signals
    }
    return .max
  }
}

func word(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> UInt64 {
  (0..<count).reduce(0) { $0 | UInt64(bytes[offset + $1]) << UInt64($1 * 8) }
}
func status(_ code: UInt64) -> UInt64 { code == 0 ? 0 : code | 1 << 32 }
