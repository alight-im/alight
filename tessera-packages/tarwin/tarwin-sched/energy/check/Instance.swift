import TarwinSched
import TarwinSchedEnergy

// `SchedulerEnergyCoordinator`'s frequency and thermal operations are generic
// over the scheduler machine and frequency hardware, so compiling the module
// alone proves nothing about the code a kernel gets. This file instantiates
// those operations over boundaries with empty machine work, which
// `check-embedded.sh` compiles with heap allocation disabled. It is not
// linked or run.

public struct CheckMachine: SchedulerMachine {
  public init() {}
  public mutating func save(thread: UInt64) {}
  public mutating func restore(thread: UInt64) {}
  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  public mutating func enterIdle() {}
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

public struct CheckFrequencyHardware: SchedulerFrequencyHardware {
  public init() {}
  public mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    now
  }
}

// Invariant: The caller passes uninitialized storage valid for `cpuCount`
// hearts, references and samples, board cells valid for
// `SchedulerPlacementBoard.cellCount(cpus:)`, uninitialized storage for one
// coordinator, `clusterCount` energy states and domains, `pointCount` points,
// `clusterCount` chain heads and `cpuCount` chain links. All storage is
// pinned for the composed values, exactly as in a kernel composition.
public func checkEnergyCoordinatorInstance(
  cpuCount: Int,
  hearts: UnsafeMutablePointer<SchedulerHeart<CheckMachine>>,
  references: UnsafeMutablePointer<SchedulerCPUReference<CheckMachine>>,
  cells: UnsafeMutablePointer<SchedulerPlacementCell>,
  coordinatorStorage: UnsafeMutablePointer<SchedulerSMPCoordinator<CheckMachine>>,
  energyStates: UnsafeMutablePointer<EnergyClusterState>,
  domains: UnsafePointer<ClusterFrequencyDomain>, clusterCount: Int,
  points: UnsafePointer<FrequencyPoint>, pointCount: Int,
  utilizationSamples: UnsafeMutablePointer<SchedulerCPUUtilizationSample?>,
  clusterHeads: UnsafePointer<UInt16>, nextCPU: UnsafePointer<UInt16>
) -> UInt64 {
  guard cpuCount > 0, cpuCount <= SchedulerSMPCoordinator<CheckMachine>.maximumCPUs,
    clusterCount > 0, clusterCount <= cpuCount, pointCount > 0,
    let cellCount = SchedulerPlacementBoard.cellCount(cpus: cpuCount)
  else { return 0 }
  for cpu in 0..<cpuCount {
    unsafe hearts.advanced(by: cpu).initialize(
      to: SchedulerHeart(now: 0, identity: UInt64(cpu) + 1, machine: CheckMachine()))
    unsafe references.advanced(by: cpu).initialize(
      to: SchedulerCPUReference(
        heart: hearts.advanced(by: cpu), cluster: UInt32(cpu % clusterCount), features: .max,
        capacity: 1_000_000_000, energy: 1, efficiency: false, isolatedSiblings: false))
    unsafe utilizationSamples.advanced(by: cpu).initialize(to: nil)
  }
  for cluster in 0..<clusterCount {
    unsafe energyStates.advanced(by: cluster).initialize(to: EnergyClusterState())
  }

  let cellBuffer = unsafe UnsafeMutableBufferPointer(start: cells, count: cellCount)
  guard let board = unsafe SchedulerPlacementBoard(storage: cellBuffer, cpus: cpuCount),
    let ladder = ThermalResponseLadder(
      nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
      fair: ThermalResponseStep(
        frequencyCeilingPpb: 800_000_000, backgroundCapPpb: 500_000_000),
      serious: ThermalResponseStep(
        frequencyCeilingPpb: 500_000_000, backgroundCapPpb: 250_000_000,
        utilityCapPpb: 500_000_000),
      critical: ThermalResponseStep(
        frequencyCeilingPpb: 250_000_000, backgroundCapPpb: 100_000_000,
        utilityCapPpb: 250_000_000, initiatedCapPpb: 500_000_000)),
    let boost = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)
  else { return 0 }

  let referenceBuffer = unsafe UnsafeBufferPointer(start: references, count: cpuCount)
  guard
    unsafe SchedulerSMPCoordinator<CheckMachine>.compose(
      at: coordinatorStorage, cpus: referenceBuffer, board: board)
  else { return 0 }
  let stateBuffer = unsafe UnsafeMutableBufferPointer(start: energyStates, count: clusterCount)
  let domainBuffer = unsafe UnsafeBufferPointer(start: domains, count: clusterCount)
  let pointBuffer = unsafe UnsafeBufferPointer(start: points, count: pointCount)
  guard
    let energy = unsafe SchedulerEnergyCoordinator(
      states: stateBuffer, domains: domainBuffer, points: pointBuffer,
      ladder: ladder, throttleWindowNS: 100_000_000)
  else { return 0 }

  var seen = UInt64(0)
  if energy.reaction(cluster: 0) != nil { seen &+= 1 }
  if energy.thermalHeadroom(cluster: 0) { seen &+= 1 }
  let environment = energy.placementEnvironment(cluster: 0, online: true, runningSiblingJob: 0)
  if environment.online { seen &+= 1 }

  let sampleBuffer = unsafe UnsafeMutableBufferPointer(start: utilizationSamples, count: cpuCount)
  let headBuffer = unsafe UnsafeBufferPointer(start: clusterHeads, count: clusterCount)
  let nextBuffer = unsafe UnsafeBufferPointer(start: nextCPU, count: cpuCount)
  var hardware = CheckFrequencyHardware()
  if let step = unsafe energy.runFrequencyPassAfterThermalRefresh(
    scheduler: coordinatorStorage.pointee, cluster: 0, now: 1_000,
    utilizationSamples: sampleBuffer, workIntervalPpb: 0, boostPolicy: boost,
    hardware: &hardware, reschedule: { _ in })
  {
    seen &+= UInt64(step.point ?? 0) + 1
  }
  if let step = unsafe energy.runCapacityWeightedFrequencyPassAfterThermalRefresh(
    scheduler: coordinatorStorage.pointee, cpus: referenceBuffer, cluster: 0, now: 2_000,
    utilizationSamples: sampleBuffer, clusterHeads: headBuffer, nextCPU: nextBuffer,
    workIntervalPpb: 0, boostPolicy: boost, hardware: &hardware,
    reschedule: { _ in })
  {
    seen &+= UInt64(step.point ?? 0) + 1
  }
  if let outcome = unsafe energy.applyThermalPressure(
    scheduler: coordinatorStorage.pointee, cluster: 0, pressure: .fair, now: 3_000,
    utilizationSamples: sampleBuffer, workIntervalPpb: 0, boostPolicy: boost,
    hardware: &hardware, reschedule: { _ in })
  {
    seen &+= outcome.reaction.frequencyCeilingHz == 0 ? 0 : 1
  }
  if let refresh = unsafe energy.refreshThermalPressureEnforcement(
    scheduler: coordinatorStorage.pointee, cluster: 0, now: 3_500,
    reschedule: { _ in })
  {
    switch refresh {
    case .unescalated(let reaction), .awaitingFrequencyEvidence(let reaction):
      seen &+= reaction.frequencyEnforced ? 1 : 0
    case .lifted(let reaction, let throttle):
      seen &+= reaction.frequencyEnforced ? UInt64(throttle.applied) : 0
    }
  }
  if let outcome = unsafe energy.applyCapacityWeightedThermalPressure(
    scheduler: coordinatorStorage.pointee, cpus: referenceBuffer, cluster: 0,
    pressure: .serious, now: 4_000, utilizationSamples: sampleBuffer,
    clusterHeads: headBuffer, nextCPU: nextBuffer, workIntervalPpb: 0,
    boostPolicy: boost, hardware: &hardware, reschedule: { _ in })
  {
    seen &+= outcome.reaction.frequencyCeilingHz == 0 ? 0 : 1
  }
  if let measured = unsafe measureCapacityWeightedClusterUtilizationPpb(
    cpus: referenceBuffer, cluster: 0, now: 5_000, samples: sampleBuffer,
    clusterHeads: headBuffer, nextCPU: nextBuffer)
  {
    seen &+= UInt64(measured)
  }
  return seen
}

// Instantiate the boot-time performance-state, placement-class and member
// selection pipeline over caller-pinned storage. These entry points are not
// generic, but exercising them here keeps their public composition surface in
// the same allocation-free translation unit as the coordinator instance.
// Invariant: Every buffer is passed on under the exact count and lifetime
// contract of the function called; the caller owns all storage.
public func checkEnergyPlacementInstance(
  cpus: UnsafePointer<PerformanceCPUInput>, cpuCount: Int,
  capacities: UnsafePointer<CPUFirmwareCapacity>,
  firmwareStates: UnsafePointer<CPUFirmwarePowerState>, firmwareStateCount: Int,
  normalizedStates: UnsafeMutablePointer<CPUPerformanceState>, normalizedStateCount: Int,
  clusterPoints: UnsafeMutablePointer<FrequencyPoint>, clusterPointCount: Int,
  capacityModels: UnsafeMutablePointer<CPUCapacityModel>,
  staticEnergyModels: UnsafeMutablePointer<CPUStaticEnergyModel>,
  clusterDomains: UnsafeMutablePointer<ClusterFrequencyDomain>, clusterCount: Int,
  clusterHeads: UnsafeMutablePointer<UInt16>,
  nextCPU: UnsafeMutablePointer<UInt16>,
  classKeys: UnsafePointer<EnergyPlacementClassKey>,
  classOfCPU: UnsafeMutableBufferPointer<UInt16>,
  members: UnsafeMutableBufferPointer<UInt16>,
  memberOffsets: UnsafeMutableBufferPointer<UInt32>,
  memberCounts: UnsafeMutableBufferPointer<UInt32>,
  representatives: UnsafeMutableBufferPointer<UInt16>,
  offers: UnsafePointer<CpuOffer>, offerCount: Int,
  board: SchedulerPlacementBoard
) -> UInt64 {
  let build = unsafe buildPerformanceStateCoordination(
    cpus: UnsafeBufferPointer(start: cpus, count: cpuCount),
    capacities: UnsafeBufferPointer(start: capacities, count: cpuCount),
    firmwareStates: UnsafeBufferPointer(start: firmwareStates, count: firmwareStateCount),
    normalizedStates: UnsafeMutableBufferPointer(
      start: normalizedStates, count: normalizedStateCount),
    clusterPoints: UnsafeMutableBufferPointer(start: clusterPoints, count: clusterPointCount),
    capacityModels: UnsafeMutableBufferPointer(start: capacityModels, count: cpuCount),
    staticEnergyModels: UnsafeMutableBufferPointer(start: staticEnergyModels, count: cpuCount),
    clusterDomains: UnsafeMutableBufferPointer(start: clusterDomains, count: clusterCount),
    clusterHeads: UnsafeMutableBufferPointer(start: clusterHeads, count: clusterCount),
    nextCPU: UnsafeMutableBufferPointer(start: nextCPU, count: cpuCount))
  var seen = UInt64(0)
  guard case .built(let builtClusterCount, let stateCount, let pointCount) = build
  else { return 0 }
  seen &+= UInt64(builtClusterCount + stateCount + pointCount)

  let keyBuffer = unsafe UnsafeBufferPointer(start: classKeys, count: cpuCount)
  let stateBuffer = unsafe UnsafeBufferPointer(start: normalizedStates, count: normalizedStateCount)
  guard
    case .built(let classCount) = unsafe buildEnergyPlacementClassesComparingStates(
      keys: keyBuffer, states: stateBuffer, classOfCPU: classOfCPU,
      members: members, memberOffsets: memberOffsets, memberCounts: memberCounts,
      representativeOfClass: representatives),
    let firstMembers = unsafe energyPlacementClassMembers(
      class: 0, members: UnsafeBufferPointer(members), memberOffsets: UnsafeBufferPointer(memberOffsets),
      memberCounts: UnsafeBufferPointer(memberCounts), classCount: classCount)
  else { return seen }

  let representative = unsafe Int(representatives[0])
  guard representative >= 0, representative < cpuCount else { return seen }
  let key = unsafe keyBuffer[representative]
  let offerBuffer = unsafe UnsafeBufferPointer(start: offers, count: offerCount)
  guard representative < offerBuffer.count else { return seen }
  let offer = unsafe offerBuffer[representative]
  let candidate = EnergyPlacementCPU(
    offer: offer, cluster: key.cluster,
    states: PerformanceStateRange(offset: key.stateOffset, count: key.stateCount),
    thermalCeilingHz: .max)
  var representativeBuffer = candidate
  unsafe withUnsafeMutablePointer(to: &representativeBuffer) { pointer in
    let candidates = unsafe UnsafeBufferPointer(start: pointer, count: 1)
    if case .selected(_, let choice) = unsafe selectEnergyPlacementClass(
      representatives: candidates, states: stateBuffer, requiredFeatures: 0,
      qos: SchedClass.normal, demandPpb: 0, haveEfficiencyCores: false)
    {
      seen &+= UInt64(choice.machineCapacityPpb)
    }
  }
  if case .selected(let cpu, _) = unsafe selectEnergyClassMemberOnBoard(
    memberCPUs: firstMembers, boardSlotStart: 0, board: board,
    offers: offerBuffer, requiredFeatures: 0, job: 1, qos: SchedClass.normal,
    demandPpb: 0, haveEfficiencyCores: false,
    unloadedProbeLimit: 1, loadedSampleLimit: 1, probeSalt: 0)
  {
    seen &+= UInt64(cpu) + 1
  }
  return seen
}

// Instantiate section 26.5 accounting-model construction, validation and
// exact lookup in the same allocation-free profile. The caller pins separate
// dense output storage even when input performance-state ranges are shared.
// Invariant: Every pointer is valid for its count for the duration of the
// call. `points` and `ranges` need not be initialized before the build; the
// model is formed only over the prefix the successful build initialized.
public func checkEnergyAccountingModelInstance(
  cpus: UnsafePointer<PerformanceCPUInput>, cpuCount: Int,
  normalizedStates: UnsafePointer<CPUPerformanceState>, normalizedStateCount: Int,
  points: UnsafeMutablePointer<SchedulerCPUEnergyPoint>, pointCapacity: Int,
  ranges: UnsafeMutablePointer<SchedulerCPUEnergyRange>, rangeCapacity: Int
) -> UInt64 {
  let build = unsafe buildSchedulerCPUEnergyAccountingModel(
    cpus: UnsafeBufferPointer(start: cpus, count: cpuCount),
    normalizedStates: UnsafeBufferPointer(
      start: normalizedStates, count: normalizedStateCount),
    points: UnsafeMutableBufferPointer(start: points, count: pointCapacity),
    ranges: UnsafeMutableBufferPointer(start: ranges, count: rangeCapacity))
  guard case .built(let builtCPUCount, let pointCount) = build else { return 0 }
  var seen = UInt64(builtCPUCount + pointCount)
  guard let model = unsafe SchedulerCPUEnergyAccountingModel(
    points: UnsafeBufferPointer(start: points, count: pointCount),
    ranges: UnsafeBufferPointer(start: ranges, count: builtCPUCount))
  else { return 0 }
  if let table = unsafe model.frequencyPoints(cpu: 0) {
    seen &+= UInt64(table.count)
    if let first = table.baseAddress?.pointee {
      if let power = model.powerMicrowatts(cpu: 0, frequencyHz: first.frequencyHz) {
        seen &+= UInt64(power)
      }
    }
  }
  if model.powerMicrowatts(cpu: builtCPUCount, frequencyHz: 1) == nil { seen &+= 1 }
  return seen
}

public struct CheckEnergyBinding: SchedulerEnergyDispatchBinding {
  public var now: UInt64 = 0
  public var frequency: UInt64 = 0
  public var account: SchedulerEnergyAccount?

  public init() {}

  public mutating func monotonicNow() -> UInt64 { now }
  public mutating func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? {
    thread == 1 ? account : nil
  }
  public mutating func frequencyHz(cpu: Int) -> UInt64 { frequency }
}

// Instantiate the fixed-memory dispatch-energy ledger and scheduler machine
// adapter. The caller supplies aligned raw memory and a pinned validated
// model; this function performs no allocation and returns evidence only so
// the compiler cannot eliminate the generic boundary bodies.
// Invariant: `memory` is valid for `byteCount`, 64-byte aligned, exclusive
// and pinned for the duration of the composition it represents. `model` is
// valid for the same duration.
public func checkEnergyAccountingMachineInstance(
  memory: UnsafeMutablePointer<UInt64>, wordCount: Int,
  model: SchedulerCPUEnergyAccountingModel
) -> UInt64 {
  guard wordCount <= Int.max / 8 else { return 0 }
  let memoryBytes = wordCount * 8
  let raw = unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(memory), count: memoryBytes)
  guard let bytes = SchedulerEnergyRunBook.byteCount(accountCount: 2, cpuCount: 1),
    memoryBytes >= bytes,
    let book = unsafe SchedulerEnergyRunBook(
      id: 1, memory: raw, accountCount: 2, cpuCount: 1),
    let account = book.openAccount(slot: 1, generation: 1)
  else { return 0 }

  var binding = CheckEnergyBinding()
  binding.account = account
  binding.frequency = 1
  binding.now = 10
  var machine = SchedulerEnergyAccountingMachine(
    machine: CheckMachine(), binding: binding, runs: book, model: model, cpu: 0)
  machine.beginCPUAccounting(executing: 1, charging: 1)
  machine.binding.now = 20
  machine.frequencyWriteAccepted(cpu: 0, hz: 1)
  machine.binding.now = 30
  machine.endCPUAccounting(executing: 1, charging: 1)
  guard let delta = book.drainAccount(slot: 1) else { return 0 }
  return delta.runtimeNs &+ delta.unmodelledNs &+ delta.microjoules &+ delta.femtojoules
}

// Instantiate the serialized object-owner surface in the same allocation-free
// profile: generationed process accounts, live-list scanning and paging, and
// trusted per-context GPU/display/radio counter accounting. This proves the
// owner does not secretly depend on heap bookkeeping outside the dispatch
// run book.
// Invariant: `memory` is valid, aligned, exclusive and pinned as in
// `SchedulerEnergyRunBook`; `accounts` and `counters` are valid for their
// counts and zero-state owner storage. The function is compile evidence and
// is not linked or run.
public func checkEnergyAccountOwnerInstance(
  memory: UnsafeMutablePointer<UInt64>, wordCount: Int,
  accounts: UnsafeMutablePointer<SchedulerEnergyOwnerAccountSlot>, accountCount: Int,
  counters: UnsafeMutablePointer<SchedulerEnergyCounterSlot>, counterCount: Int
) -> UInt64 {
  guard wordCount <= Int.max / 8 else { return 0 }
  let memoryBytes = wordCount * 8
  let raw = unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(memory), count: memoryBytes)
  guard let bytes = SchedulerEnergyRunBook.byteCount(
    accountCount: accountCount, cpuCount: 1),
    memoryBytes >= bytes,
    let book = unsafe SchedulerEnergyRunBook(
      id: 2, memory: raw, accountCount: accountCount, cpuCount: 1)
  else { return 0 }
  let accountBuffer = unsafe UnsafeMutableBufferPointer(start: accounts, count: accountCount)
  let counterBuffer = unsafe UnsafeMutableBufferPointer(start: counters, count: counterCount)
  guard var owner = unsafe SchedulerEnergyAccountOwner(
    id: 2, accounts: accountBuffer, counters: counterBuffer, runs: book),
    let account = owner.openProcess(at: 0),
    let counter = owner.bindCounter(
      at: 0, for: account, source: .gpu, baseline: 10)
  else { return 0 }

  var seen = UInt64(owner.activeAccountCount)
  if owner.report(counter, sequence: 1, cumulativeMicrojoules: 20) { seen &+= 1 }
  if owner.finish(counter, sequence: 2, cumulativeMicrojoules: 30) { seen &+= 1 }
  if let usage = owner.sample(account) {
    seen &+= usage.microjoules &+ usage.runtimeNs &+ usage.unmodelledNs
  }
  if let sample = owner.sample(account, at: 30) {
    seen &+= sample.usage.microjoules &+ (sample.unavailable ? 1 : 0)
  }
  var scanned = UInt64(0)
  let scan = owner.sampleActiveAccounts { report in
    scanned &+= UInt64(report.processSlot) &+ report.usage.microjoules
  }
  seen &+= UInt64(scan.activeAccounts + scan.sampledAccounts) &+ scanned
  let instantScan = owner.sampleActiveAccounts(at: 30) { report in
    scanned &+= report.usage.runtimeNs &+ (report.unavailable ? 1 : 0)
  }
  seen &+= UInt64(instantScan.unavailableAccounts) &+ scanned
  var paged = UInt64(0)
  if let cursor = owner.accounts(after: 0, limit: 1, yield: { report in
    paged &+= UInt64(report.processSlot) &+ report.usage.microjoules
  }) {
    seen &+= cursor &+ paged
  }
  if let cursor = owner.accounts(after: 0, limit: 1, at: 30, yield: { report in
    paged &+= report.usage.runtimeNs &+ (report.unavailable ? 1 : 0)
  }) {
    seen &+= cursor &+ paged
  }
  if let final = owner.close(account) {
    seen &+= final.microjoules
  }
  return seen
}
