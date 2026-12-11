import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import TarwinTime
import XCTest

private func kernelEnergyState(
  _ performance: UInt32, _ hz: UInt64, _ capacity: UInt32, _ energy: UInt32, _ power: UInt32
) -> CPUPerformanceState {
  CPUPerformanceState(
    performance: performance, frequencyHz: hz, domainCapacityPpb: capacity,
    machineCapacityPpb: capacity, energyMicrowattsPerReferenceCPU: energy,
    powerMicrowatts: power)
}

private func kernelEnergyCPU(cluster: UInt32 = 0) -> EnergyPlacementCPU {
  EnergyPlacementCPU(
    offer: CpuOffer(
      online: true, features: 0, capacity: 500_000_000, energy: 20, load: 0,
      efficiency: false, idle: true, thermalHeadroom: true,
      runningSiblingJob: 0, isolatedSiblings: false),
    cluster: cluster, states: PerformanceStateRange(offset: 0, count: 2),
    thermalCeilingHz: .max)
}

final class KernelEnergyTablesTests: XCTestCase {
  func testBootTablesAnswerFrequencyAndWakeHooksFromExactSlices() {
    let states = [
      kernelEnergyState(200, 1_000_000_000, 200_000_000, 10, 20_000),
      kernelEnergyState(700, 3_000_000_000, 700_000_000, 8, 70_000),
    ]
    let cpus = [kernelEnergyCPU()]
    var domain = ClusterFrequencyDomain()
    domain.cluster = 0
    domain.cpuCount = 1
    domain.pointOffset = 0
    domain.pointCount = 2
    domain.maximumFrequencyHz = 3_000_000_000
    domain.maximumMachineCapacityPpb = 500_000_000
    let domains = [domain]
    let points = [
      FrequencyPoint(hz: 1_000_000_000, capacity: 200_000_000, energy: 10),
      FrequencyPoint(hz: 3_000_000_000, capacity: 700_000_000, energy: 8),
    ]
    let boost = FrequencyBoostPolicy(
      background: 1, utility: 2, normal: 3, initiated: 4, interactive: 5, deadline: 6)!

    let result = cpus.withUnsafeBufferPointer { cpuBuffer in
      states.withUnsafeBufferPointer { stateBuffer in
        domains.withUnsafeBufferPointer { domainBuffer in
          points.withUnsafeBufferPointer { pointBuffer -> (
            frequency: [FrequencyPoint]?, boost: FrequencyBoostPolicy?,
            cool: SchedulerWakeEnergyEvaluation?, hot: SchedulerWakeEnergyEvaluation?,
            missingCluster: Bool, missingCPU: Bool
          )? in
            guard let tables = unsafe KernelEnergyTables(
              cpus: cpuBuffer, states: stateBuffer, domains: domainBuffer,
              points: pointBuffer, boost: boost)
            else { return nil }
            let frequency = tables.frequencyDomain(cluster: 0)
            let cool = tables.wakeEvaluation(cpu: 0, demandPpb: 500_000_000) { cluster in
              XCTAssertEqual(cluster, 0)
              return .max
            }
            let hot = tables.wakeEvaluation(cpu: 0, demandPpb: 500_000_000) { _ in
              1_000_000_000
            }
            return (
              frequency.map { Array(unsafe $0.points) }, frequency?.boost,
              cool, hot,
              tables.frequencyDomain(cluster: 3) == nil,
              tables.wakeEvaluation(cpu: 1, demandPpb: 1) { _ in .max } == nil
            )
          }
        }
      }
    }

    let unwrapped = try! XCTUnwrap(result)
    XCTAssertEqual(unwrapped.frequency?.map(\.hz), points.map(\.hz))
    XCTAssertEqual(unwrapped.frequency?.map(\.capacity), points.map(\.capacity))
    XCTAssertEqual(unwrapped.frequency?.map(\.energy), points.map(\.energy))
    XCTAssertEqual(unwrapped.boost, boost)
    XCTAssertEqual(unwrapped.cool?.meetsDemand, true)
    XCTAssertEqual(unwrapped.cool?.machineCapacityPpb, 700_000_000)
    XCTAssertEqual(unwrapped.cool?.energyCost, 8)
    XCTAssertEqual(unwrapped.hot?.meetsDemand, false)
    XCTAssertEqual(unwrapped.hot?.machineCapacityPpb, 200_000_000)
    XCTAssertTrue(unwrapped.missingCluster)
    XCTAssertTrue(unwrapped.missingCPU)
  }


  func testAClusterBeyondZeroRebindsExactlyItsOwnPointSlice() {
    let states = [
      kernelEnergyState(200, 1_000_000_000, 200_000_000, 10, 20_000),
      kernelEnergyState(700, 3_000_000_000, 700_000_000, 8, 70_000),
    ]
    let cpus = [kernelEnergyCPU(cluster: 1)]
    var little = ClusterFrequencyDomain()
    little.cluster = 0
    little.cpuCount = 4
    little.pointCount = 1
    little.maximumFrequencyHz = 800_000_000
    var big = ClusterFrequencyDomain()
    big.cluster = 1
    big.cpuCount = 1
    big.pointOffset = 1
    big.pointCount = 2
    big.maximumFrequencyHz = 3_000_000_000
    let domains = [little, big]
    let points = [
      FrequencyPoint(hz: 800_000_000, capacity: 1_000_000_000, energy: 30),
      FrequencyPoint(hz: 1_000_000_000, capacity: 200_000_000, energy: 10),
      FrequencyPoint(hz: 3_000_000_000, capacity: 700_000_000, energy: 8),
    ]
    let boost = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)!
    let observed = cpus.withUnsafeBufferPointer { cpuBuffer in
      states.withUnsafeBufferPointer { stateBuffer in
        domains.withUnsafeBufferPointer { domainBuffer in
          points.withUnsafeBufferPointer { pointBuffer -> ([UInt64]?, UInt32?)? in
            guard let tables = unsafe KernelEnergyTables(
              cpus: cpuBuffer, states: stateBuffer, domains: domainBuffer,
              points: pointBuffer, boost: boost)
            else { return nil }
            let slice = tables.frequencyDomain(cluster: 1)
            var ceilingCluster = UInt32.max
            let evaluation = tables.wakeEvaluation(cpu: 0, demandPpb: 500_000_000) { cluster in
              ceilingCluster = cluster
              return .max
            }
            return (
              slice.map { unsafe $0.points.map(\.hz) },
              evaluation?.machineCapacityPpb == 700_000_000 ? ceilingCluster : nil
            )
          }
        }
      }
    }
    let unwrapped = try! XCTUnwrap(observed)
    XCTAssertEqual(unwrapped.0, [1_000_000_000, 3_000_000_000])
    XCTAssertEqual(unwrapped.1, 1)
  }

  func testMalformedFrequencyDomainFailsTheWholeBootTable() {
    let states = [
      kernelEnergyState(1, 1_000_000_000, 500_000_000, 1, 1),
      kernelEnergyState(2, 2_000_000_000, 1_000_000_000, 1, 1),
    ]
    let cpus = [kernelEnergyCPU()]
    var domain = ClusterFrequencyDomain()
    domain.cluster = 0
    domain.cpuCount = 1
    domain.pointOffset = 0
    domain.pointCount = 2
    domain.maximumFrequencyHz = 3_000_000_000
    let domains = [domain]
    // Descending frequencies are not the validated output of coordination:
    // a composition must not silently reinterpret them.
    let points = [
      FrequencyPoint(hz: 3_000_000_000, capacity: 2, energy: 1),
      FrequencyPoint(hz: 1_000_000_000, capacity: 1, energy: 1),
    ]
    let boost = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)!
    let built = cpus.withUnsafeBufferPointer { cpuBuffer in
      states.withUnsafeBufferPointer { stateBuffer in
        domains.withUnsafeBufferPointer { domainBuffer in
          points.withUnsafeBufferPointer { pointBuffer in
            unsafe KernelEnergyTables(
              cpus: cpuBuffer, states: stateBuffer, domains: domainBuffer,
              points: pointBuffer, boost: boost) != nil
          }
        }
      }
    }
    XCTAssertFalse(built)
  }
  func testRefinedPlatformWitnessUsesTheSameTablesForBothHooks() {
    let domain = EnergyPlatformWitness.frequencyDomain(cluster: 0)
    XCTAssertEqual(domain.map { unsafe $0.points.count }, 2)
    let evaluation = EnergyPlatformWitness.wakeEnergyEvaluation(cpu: 0, demandPpb: 500_000_000)
    XCTAssertEqual(evaluation?.meetsDemand, true)
    XCTAssertEqual(evaluation?.machineCapacityPpb, 700_000_000)
    XCTAssertEqual(evaluation?.energyCost, 8)

    // The pressure-aware hook must consume the scheduler's effective ceiling
    // rather than rediscovering only the platform ceiling. At 1 GHz this same
    // demand no longer fits and the selected machine capacity is the lower
    // state's exact 200 parts per billion.
    let capped = EnergyPlatformWitness.wakeEnergyEvaluation(
      cpu: 0, demandPpb: 500_000_000,
      thermalCeilingHzForCluster: { _ in 1_000_000_000 })
    XCTAssertEqual(capped?.meetsDemand, false)
    XCTAssertEqual(capped?.machineCapacityPpb, 200_000_000)
    XCTAssertEqual(capped?.energyCost, 10)
  }

}

/// Compile-time witness that the refined protocol supplies the platform's
/// frequency-domain and wake-energy implementations. The dynamic platform
/// operations remain explicit; this type is never executed.
private enum EnergyPlatformWitness: KernelEnergyAwareSchedulerPlatform {
  typealias Machine = HostMachine

  // Boot-pinned storage, deliberately never deallocated exactly as kernel
  // composition memory is not. The static initializer is the witness's boot.
  static let energyTables: KernelEnergyTables = {
    let cpuMemory = UnsafeMutablePointer<EnergyPlacementCPU>.allocate(capacity: 1)
    cpuMemory.initialize(to: kernelEnergyCPU())
    let stateMemory = UnsafeMutablePointer<CPUPerformanceState>.allocate(capacity: 2)
    stateMemory.initialize(to: kernelEnergyState(200, 1_000_000_000, 200_000_000, 10, 20_000))
    stateMemory.advanced(by: 1).initialize(
      to: kernelEnergyState(700, 3_000_000_000, 700_000_000, 8, 70_000))
    var domain = ClusterFrequencyDomain()
    domain.cluster = 0
    domain.cpuCount = 1
    domain.pointCount = 2
    domain.maximumFrequencyHz = 3_000_000_000
    domain.maximumMachineCapacityPpb = 500_000_000
    let domainMemory = UnsafeMutablePointer<ClusterFrequencyDomain>.allocate(capacity: 1)
    domainMemory.initialize(to: domain)
    let pointMemory = UnsafeMutablePointer<FrequencyPoint>.allocate(capacity: 2)
    pointMemory.initialize(to: FrequencyPoint(hz: 1_000_000_000, capacity: 200_000_000, energy: 10))
    pointMemory.advanced(by: 1).initialize(
      to: FrequencyPoint(hz: 3_000_000_000, capacity: 700_000_000, energy: 8))
    let boost = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)!
    guard let tables = unsafe KernelEnergyTables(
      cpus: UnsafeBufferPointer(start: cpuMemory, count: 1),
      states: UnsafeBufferPointer(start: stateMemory, count: 2),
      domains: UnsafeBufferPointer(start: domainMemory, count: 1),
      points: UnsafeBufferPointer(start: pointMemory, count: 2),
      boost: boost)
    else { fatalError("witness boot table malformed") }
    return tables
  }()
  static func counterTicks() -> UInt64 { 0 }
  static func maskInterrupts() -> UInt64 { 1 }
  static func restoreInterrupts(_ state: UInt64) {}
  static func enableInterrupts() {}
  static func currentCPU() -> Int { 0 }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { true }
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {}
  static func sendReschedule(to cpu: Int) -> Bool { true }
  static func spinHint() {}
  static func waitForInterrupt() {}
  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? { nil }
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 0, requiredFeatures: 0, demand: 0, jobUsedPpb: 0, jobLimitPpb: 0,
      entitled: false)
  }
  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("witness fault")
  }
}
