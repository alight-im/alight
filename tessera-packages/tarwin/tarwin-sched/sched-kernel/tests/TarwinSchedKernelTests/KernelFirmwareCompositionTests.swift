import Foundation
import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import XCTest

private func firmwareBoost() -> FrequencyBoostPolicy {
  FrequencyBoostPolicy(
    background: 20_000_000, utility: 60_000_000, normal: 120_000_000,
    initiated: 240_000_000, interactive: 480_000_000, deadline: 900_000_000)!
}

private func firmwareState(
  _ performance: UInt32, _ hz: UInt64, _ power: UInt32
) -> CPUFirmwarePowerState {
  CPUFirmwarePowerState(performance: performance, frequencyHz: hz, powerMicrowatts: power)!
}

private func fixtureCPU(
  cluster: UInt32, states: PerformanceStateRange, efficiency: Bool, core: UInt32
) -> (PerformanceCPUInput, KernelSchedulerFirmwareTopology) {
  (
    PerformanceCPUInput(cluster: cluster, states: states),
    KernelSchedulerFirmwareTopology(
      features: efficiency ? 0x1f : 0x3f, efficiency: efficiency, core: core,
      vulnerableToSiblingLeak: false)
  )
}

private func allocatedBuffer<T>(_ count: Int, repeating value: T) -> UnsafeMutableBufferPointer<T> {
  let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
  buffer.initialize(repeating: value)
  return buffer
}

private func releaseBuffer<T>(_ buffer: UnsafeMutableBufferPointer<T>) {
  buffer.deinitialize()
  buffer.deallocate()
}

private func emptySchedulerCPU() -> KernelSchedulerCPU {
  KernelSchedulerCPU(
    cluster: 0, features: 0, capacity: 1, energy: 1, efficiency: false)
}

private func emptyEnergyCPU() -> EnergyPlacementCPU {
  EnergyPlacementCPU(
    offer: CpuOffer(
      online: true, features: 0, capacity: 1, energy: 1, load: 0, efficiency: false,
      idle: true, thermalHeadroom: true, runningSiblingJob: 0, isolatedSiblings: false),
    cluster: 0, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max)
}

private func emptyClassKey() -> EnergyPlacementClassKey {
  EnergyPlacementClassKey(
    features: 0, capacity: 0, energy: 0, efficiency: false, isolatedSiblings: false,
    cluster: 0, stateOffset: 0, stateCount: 0)
}

/// Invoke `body` while every boot input and caller-pinned output backing is
/// alive. This mirrors fixed boot memory: the composition never copies or
/// owns those buffers, so the test's result is inspected only inside `body`.
private func withFirmwareComposition<R>(
  performance: [PerformanceCPUInput], capacities: [CPUFirmwareCapacity],
  topology: [KernelSchedulerFirmwareTopology], states: [CPUFirmwarePowerState],
  accountingPointCapacity: Int? = nil,
  _ body: (KernelSchedulerFirmwareCompositionBuild) -> R
) -> R {
  let cpuCount = performance.count
  let stateCount = states.count
  let normalized = allocatedBuffer(
    stateCount,
    repeating: CPUPerformanceState(
      performance: 0, frequencyHz: 0, domainCapacityPpb: 0, machineCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0, powerMicrowatts: 0))
  let points = allocatedBuffer(stateCount, repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0))
  let requiredAccountingPoints = performance.reduce(0) { $0 + Int($1.states.count) }
  let accountingPoints = allocatedBuffer(
    accountingPointCapacity ?? requiredAccountingPoints,
    repeating: SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)!)
  let accountingRanges = allocatedBuffer(
    cpuCount, repeating: SchedulerCPUEnergyRange(offset: 0, count: 0))
  let capacityModels = allocatedBuffer(cpuCount, repeating: CPUCapacityModel())
  let staticEnergy = allocatedBuffer(cpuCount, repeating: CPUStaticEnergyModel(
      capacityPpb: 0, efficientCapacityPpb: 0, energyMicrowattsPerReferenceCPU: 0))
  let domains = allocatedBuffer(cpuCount, repeating: ClusterFrequencyDomain())
  let heads = allocatedBuffer(cpuCount, repeating: UInt16.max)
  let next = allocatedBuffer(cpuCount, repeating: UInt16.max)
  let base = allocatedBuffer(cpuCount, repeating: emptySchedulerCPU())
  let energy = allocatedBuffer(cpuCount, repeating: emptyEnergyCPU())
  let output = allocatedBuffer(cpuCount, repeating: emptySchedulerCPU())
  let keys = allocatedBuffer(cpuCount, repeating: emptyClassKey())
  let classOf = allocatedBuffer(cpuCount, repeating: UInt16(0))
  let members = allocatedBuffer(cpuCount, repeating: UInt16(0))
  let offsets = allocatedBuffer(cpuCount, repeating: UInt32(0))
  let counts = allocatedBuffer(cpuCount, repeating: UInt32(0))
  let representatives = allocatedBuffer(cpuCount, repeating: UInt16(0))
  let stateOwners = allocatedBuffer(stateCount, repeating: UInt16.max)
  defer {
    releaseBuffer(normalized)
    releaseBuffer(points)
    releaseBuffer(accountingPoints)
    releaseBuffer(accountingRanges)
    releaseBuffer(capacityModels)
    releaseBuffer(staticEnergy)
    releaseBuffer(domains)
    releaseBuffer(heads)
    releaseBuffer(next)
    releaseBuffer(base)
    releaseBuffer(energy)
    releaseBuffer(output)
    releaseBuffer(keys)
    releaseBuffer(classOf)
    releaseBuffer(members)
    releaseBuffer(offsets)
    releaseBuffer(counts)
    releaseBuffer(representatives)
    releaseBuffer(stateOwners)
  }

  return performance.withUnsafeBufferPointer { performanceBuffer in
    capacities.withUnsafeBufferPointer { capacityBuffer in
      topology.withUnsafeBufferPointer { topologyBuffer in
        states.withUnsafeBufferPointer { stateBuffer in
          body(
            unsafe KernelSchedulerFirmwareComposition.build(
              performanceCPUs: performanceBuffer, capacities: capacityBuffer,
              topology: topologyBuffer, firmwareStates: stateBuffer,
              normalizedStates: normalized, clusterPoints: points,
              energyAccountingPoints: accountingPoints, energyAccountingRanges: accountingRanges,
              capacityModels: capacityModels, staticEnergyModels: staticEnergy,
              clusterDomains: domains, clusterHeads: heads, nextCPU: next,
              baseSchedulerCPUs: base, energyCPUs: energy,
              schedulerCPUStorage: output, classificationKeys: keys,
              classOfCPU: classOf, members: members, memberOffsets: offsets,
              memberCounts: counts, representativeOfClass: representatives,
              stateOwners: stateOwners, boost: firmwareBoost()))
        }
      }
    }
  }
}


private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Measure repeated firmware-machine composition in caller-pinned storage.
/// Allocation and input construction happen before timing; the measured
/// operation is validation, normalization, coordination, classification and
/// publication alone.
private func measureFirmwareCompositionBuild(cpus cpuCount: Int) -> Double {
  let statesPerCPU = 1
  let stateCount = cpuCount * statesPerCPU
  var performance: [PerformanceCPUInput] = []
  var capacities: [CPUFirmwareCapacity] = []
  var topology: [KernelSchedulerFirmwareTopology] = []
  var states: [CPUFirmwarePowerState] = []
  performance.reserveCapacity(cpuCount)
  capacities.reserveCapacity(cpuCount)
  topology.reserveCapacity(cpuCount)
  states.reserveCapacity(stateCount)
  for cpu in 0..<cpuCount {
    let cluster = cpu / (cpuCount / 4)
    let efficiency = cluster % 2 == 0
    performance.append(PerformanceCPUInput(
      cluster: UInt32(cluster),
      states: PerformanceStateRange(offset: UInt32(cpu * statesPerCPU), count: 1)))
    capacities.append(CPUFirmwareCapacity.invariantCapacity(efficiency ? 500 : 1_000)!)
    topology.append(KernelSchedulerFirmwareTopology(
      features: efficiency ? 0x1f : 0x3f, efficiency: efficiency, core: UInt32(cpu / 2),
      vulnerableToSiblingLeak: false))
    let base = UInt64(400_000_000 + cluster * 1_000_000)
    states.append(firmwareState(600, base * 2, efficiency ? 80_000 : 160_000))
  }

  let normalized = allocatedBuffer(
    stateCount,
    repeating: CPUPerformanceState(
      performance: 0, frequencyHz: 0, domainCapacityPpb: 0, machineCapacityPpb: 0,
      energyMicrowattsPerReferenceCPU: 0, powerMicrowatts: 0))
  let points = allocatedBuffer(stateCount, repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0))
  let accountingPointCount = performance.reduce(0) { $0 + Int($1.states.count) }
  let accountingPoints = allocatedBuffer(
    accountingPointCount,
    repeating: SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)!)
  let accountingRanges = allocatedBuffer(
    cpuCount, repeating: SchedulerCPUEnergyRange(offset: 0, count: 0))
  let capacityModels = allocatedBuffer(cpuCount, repeating: CPUCapacityModel())
  let staticEnergy = allocatedBuffer(cpuCount, repeating: CPUStaticEnergyModel(
      capacityPpb: 0, efficientCapacityPpb: 0, energyMicrowattsPerReferenceCPU: 0))
  let domains = allocatedBuffer(cpuCount, repeating: ClusterFrequencyDomain())
  let heads = allocatedBuffer(cpuCount, repeating: UInt16.max)
  let next = allocatedBuffer(cpuCount, repeating: UInt16.max)
  let baseCPUs = allocatedBuffer(cpuCount, repeating: emptySchedulerCPU())
  let energy = allocatedBuffer(cpuCount, repeating: emptyEnergyCPU())
  let output = allocatedBuffer(cpuCount, repeating: emptySchedulerCPU())
  let keys = allocatedBuffer(cpuCount, repeating: emptyClassKey())
  let classOf = allocatedBuffer(cpuCount, repeating: UInt16(0))
  let members = allocatedBuffer(cpuCount, repeating: UInt16(0))
  let offsets = allocatedBuffer(cpuCount, repeating: UInt32(0))
  let counts = allocatedBuffer(cpuCount, repeating: UInt32(0))
  let representatives = allocatedBuffer(cpuCount, repeating: UInt16(0))
  let stateOwners = allocatedBuffer(stateCount, repeating: UInt16.max)
  defer {
    releaseBuffer(normalized)
    releaseBuffer(points)
    releaseBuffer(accountingPoints)
    releaseBuffer(accountingRanges)
    releaseBuffer(capacityModels)
    releaseBuffer(staticEnergy)
    releaseBuffer(domains)
    releaseBuffer(heads)
    releaseBuffer(next)
    releaseBuffer(baseCPUs)
    releaseBuffer(energy)
    releaseBuffer(output)
    releaseBuffer(keys)
    releaseBuffer(classOf)
    releaseBuffer(members)
    releaseBuffer(offsets)
    releaseBuffer(counts)
    releaseBuffer(representatives)
    releaseBuffer(stateOwners)
  }

  func buildOnce() -> Bool {
    performance.withUnsafeBufferPointer { performanceBuffer in
      capacities.withUnsafeBufferPointer { capacityBuffer in
        topology.withUnsafeBufferPointer { topologyBuffer in
          states.withUnsafeBufferPointer { stateBuffer in
            guard case .built = unsafe KernelSchedulerFirmwareComposition.build(
              performanceCPUs: performanceBuffer, capacities: capacityBuffer,
              topology: topologyBuffer, firmwareStates: stateBuffer,
              normalizedStates: normalized, clusterPoints: points,
              energyAccountingPoints: accountingPoints, energyAccountingRanges: accountingRanges,
              capacityModels: capacityModels, staticEnergyModels: staticEnergy,
              clusterDomains: domains, clusterHeads: heads, nextCPU: next,
              baseSchedulerCPUs: baseCPUs, energyCPUs: energy,
              schedulerCPUStorage: output, classificationKeys: keys,
              classOfCPU: classOf, members: members, memberOffsets: offsets,
              memberCounts: counts, representativeOfClass: representatives,
              stateOwners: stateOwners, boost: firmwareBoost())
            else { return false }
            return true
          }
        }
      }
    }
  }
  guard buildOnce() else {
    XCTFail("the scale machine must compose")
    return .infinity
  }
  var best = UInt64.max
  for _ in 0..<5 {
    let start = nanoseconds()
    guard buildOnce() else {
      XCTFail("rebuilding the same pinned generation must compose")
      return .infinity
    }
    best = min(best, nanoseconds() - start)
  }
  print("cpus \(cpuCount): firmware composition \(best) ns")
  return Double(best)
}

final class KernelFirmwareCompositionTests: XCTestCase {
  /// Decoded heterogeneous firmware becomes one coherent scheduler machine:
  /// invariant capacities normalize to the fastest CPU, identical copied
  /// little-core tables share an exact energy-placement class, coordinated
  /// points intersect per cluster, and the finished scheduler topology is
  /// the composition's output rather than a second hand-built machine.
  func testHeterogeneousFirmwareBuildsClassifiedSchedulerMachine() {
    let littleA = fixtureCPU(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 2), efficiency: true, core: 0)
    let littleB = fixtureCPU(
      cluster: 0, states: PerformanceStateRange(offset: 2, count: 2), efficiency: true, core: 1)
    let big = fixtureCPU(
      cluster: 1, states: PerformanceStateRange(offset: 4, count: 2), efficiency: false, core: 2)
    let states = [
      firmwareState(300, 600_000_000, 30_000),
      firmwareState(600, 1_000_000_000, 80_000),
      firmwareState(300, 600_000_000, 30_000),
      firmwareState(600, 1_000_000_000, 80_000),
      firmwareState(500, 1_000_000_000, 100_000),
      firmwareState(1_000, 2_000_000_000, 280_000),
    ]
    let result = withFirmwareComposition(
      performance: [littleA.0, littleB.0, big.0],
      capacities: [
        CPUFirmwareCapacity.invariantCapacity(500)!,
        CPUFirmwareCapacity.invariantCapacity(500)!,
        CPUFirmwareCapacity.invariantCapacity(1_000)!,
      ],
      topology: [littleA.1, littleB.1, big.1], states: states
    ) { build -> (
      clusterCount: Int, pointCount: Int, capacities: [UInt32], classes: [UInt16],
      littleShared: Bool, domainZeroPoints: Int, domainZeroMaximum: UInt64,
      domainOneMaximum: UInt64, wake: Bool, accountingPower: UInt32?,
      accountingPointCount: Int
    )? in
      guard case .built(let machine) = build else { return nil }
      let cpus = unsafe Array(machine.schedulerCPUs)
      let zero = machine.energy.tables.frequencyDomain(cluster: 0)
      let one = machine.energy.tables.frequencyDomain(cluster: 1)
      let wake = machine.energy.tables.wakeEvaluation(
        cpu: 0, demandPpb: 200_000_000) { _ in 1_000_000_000 }
      return (
        clusterCount: machine.clusterCount, pointCount: machine.frequencyPointCount,
        capacities: cpus.map(\.capacity), classes: cpus.map(\.energyPlacementClass),
        littleShared: cpus[0].energyPlacementClass == cpus[1].energyPlacementClass,
        domainZeroPoints: zero?.points.count ?? -1,
        domainZeroMaximum: zero?.points.last?.hz ?? 0,
        domainOneMaximum: one?.points.last?.hz ?? 0,
        wake: wake?.meetsDemand ?? false,
        accountingPower: machine.cpuEnergyAccounting.powerMicrowatts(
          cpu: 2, frequencyHz: 2_000_000_000),
        accountingPointCount: machine.energyAccountingPointCount)
    }

    let machine = try! XCTUnwrap(result)
    XCTAssertEqual(machine.clusterCount, 2)
    XCTAssertEqual(machine.pointCount, 4)
    XCTAssertEqual(machine.capacities, [500_000_000, 500_000_000, 1_000_000_000])
    XCTAssertEqual(machine.classes.count, 3)
    XCTAssertTrue(machine.classes.allSatisfy { $0 != 0 })
    XCTAssertTrue(machine.littleShared)
    XCTAssertNotEqual(machine.classes[0], machine.classes[2])
    XCTAssertEqual(machine.domainZeroPoints, 2)
    XCTAssertEqual(machine.domainZeroMaximum, 1_000_000_000)
    XCTAssertEqual(machine.domainOneMaximum, 2_000_000_000)
    XCTAssertTrue(machine.wake)
    XCTAssertEqual(machine.accountingPower, 280_000)
    XCTAssertEqual(machine.accountingPointCount, 6)
  }

  /// Position-correlated normalized storage cannot represent one shared
  /// firmware table when the CPUs would normalize it through different
  /// capacity evidence. Refusal is exact and happens before the shared
  /// position can be overwritten with the second CPU's normalization.
  func testOverlappingFlattenedStateRangesRefuseTheWholeMachine() {
    let first = fixtureCPU(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 1), efficiency: true, core: 0)
    let second = fixtureCPU(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 1), efficiency: true, core: 1)
    let failure = withFirmwareComposition(
      performance: [first.0, second.0],
      capacities: [
        CPUFirmwareCapacity.invariantCapacity(500)!,
        CPUFirmwareCapacity.invariantCapacity(1_000)!,
      ],
      topology: [first.1, second.1], states: [firmwareState(100, 500_000_000, 20_000)]
    ) { build -> KernelSchedulerFirmwareCompositionFailure? in
      guard case .refused(let failure) = build else { return nil }
      return failure
    }

    XCTAssertEqual(failure, .overlappingStateRange(cpu: 1, firstCPU: 0))
  }

  /// Exactly shared firmware rows are valid when both capacity conversion
  /// and therefore every normalized output byte are identical. The CPUs share
  /// one flattened position, the machine needs no duplicate copy, and content
  /// classification still places them in one exact energy class.
  func testExactlySharedFirmwareTableComposesOneNormalizedCopy() {
    let range = PerformanceStateRange(offset: 0, count: 2)
    let first = fixtureCPU(cluster: 0, states: range, efficiency: true, core: 0)
    let second = fixtureCPU(cluster: 0, states: range, efficiency: true, core: 1)
    let result = withFirmwareComposition(
      performance: [first.0, second.0],
      capacities: [
        CPUFirmwareCapacity.invariantCapacity(500)!,
        CPUFirmwareCapacity.invariantCapacity(500)!,
      ],
      topology: [first.1, second.1],
      states: [
        firmwareState(100, 500_000_000, 20_000),
        firmwareState(200, 1_000_000_000, 50_000),
      ]
    ) { build -> (normalizedCount: Int, sharedClass: Bool, accountingPointCount: Int)? in
      guard case .built(let machine) = build else { return nil }
      let cpus = unsafe Array(machine.schedulerCPUs)
      return (
        normalizedCount: machine.normalizedStateCount,
        sharedClass: cpus[0].energyPlacementClass == cpus[1].energyPlacementClass,
        accountingPointCount: machine.energyAccountingPointCount)
    }

    let machine = try! XCTUnwrap(result)
    XCTAssertEqual(machine.normalizedCount, 2)
    XCTAssertTrue(machine.sharedClass)
    XCTAssertEqual(machine.accountingPointCount, 4)
  }

  /// A flattened row no CPU owns cannot be normalized positionally. Leaving
  /// it in the table would make storage length differ from used firmware
  /// evidence, so composition rejects it exactly instead of treating an
  /// initialization accident as an extra operating state.
  func testUnusedFlattenedFirmwareStateRefusesTheWholeMachine() {
    let cpu = fixtureCPU(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 1), efficiency: true, core: 0)
    let failure = withFirmwareComposition(
      performance: [cpu.0], capacities: [CPUFirmwareCapacity.invariantCapacity(500)!],
      topology: [cpu.1],
      states: [
        firmwareState(100, 500_000_000, 20_000),
        firmwareState(200, 1_000_000_000, 40_000),
      ]
    ) { build -> KernelSchedulerFirmwareCompositionFailure? in
      guard case .refused(let failure) = build else { return nil }
      return failure
    }

    XCTAssertEqual(failure, .unusedFirmwareState(index: 1))
  }

  /// Process-energy accounting receives one dense copy per CPU even when
  /// normalized placement rows are shared. If the caller pins too little of
  /// that copy storage the build refuses through the accounting failure
  /// rather than truncating certified frequency evidence.
  func testUndersizedEnergyAccountingStorageRefusesTheWholeMachine() {
    let cpu = fixtureCPU(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 1), efficiency: true, core: 0)
    let failure = withFirmwareComposition(
      performance: [cpu.0], capacities: [CPUFirmwareCapacity.invariantCapacity(500)!],
      topology: [cpu.1], states: [firmwareState(100, 500_000_000, 20_000)],
      accountingPointCapacity: 0
    ) { build -> KernelSchedulerFirmwareCompositionFailure? in
      guard case .refused(let failure) = build else { return nil }
      return failure
    }

    XCTAssertEqual(failure, .accounting(.outputStorageTooSmall))
  }

  /// A hole in compact cluster identifiers would leave later tables indexed
  /// by a cluster that was never formed. The composition rejects the machine
  /// rather than renumbering firmware evidence behind the scheduler's back.
  func testNoncompactFirmwareClustersRefuseTheWholeMachine() {
    let first = fixtureCPU(
      cluster: 0, states: PerformanceStateRange(offset: 0, count: 1), efficiency: true, core: 0)
    let second = fixtureCPU(
      cluster: 2, states: PerformanceStateRange(offset: 1, count: 1), efficiency: false, core: 1)
    let failure = withFirmwareComposition(
      performance: [first.0, second.0],
      capacities: [
        CPUFirmwareCapacity.invariantCapacity(500)!,
        CPUFirmwareCapacity.invariantCapacity(1_000)!,
      ],
      topology: [first.1, second.1],
      states: [
        firmwareState(100, 500_000_000, 20_000),
        firmwareState(100, 1_000_000_000, 40_000),
      ]
    ) { build -> KernelSchedulerFirmwareCompositionFailure? in
      guard case .refused(let failure) = build else { return nil }
      return failure
    }

    XCTAssertEqual(failure, .noncompactCluster(cpu: 1, cluster: 2))
  }
  /// The composed boot operation is linear in the firmware tables it
  /// converts when the machine has a fixed number of processor classes.
  /// Underlying coordination and content-aware classification each have their
  /// own scale proofs; this benchmark proves the composition adds validation
  /// and copying proportional to the machine rather than a second scan over
  /// every CPU pair.
  func testFirmwareCompositionBuildStaysLinearInTheMachineTables() {
    let small = measureFirmwareCompositionBuild(cpus: 256)
    let large = measureFirmwareCompositionBuild(cpus: 1_024)
    XCTAssertLessThan(large, small * 4 * 8 + 10_000_000)
  }

}
