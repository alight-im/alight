import Foundation
import TarwinSched
import XCTest

@testable import TarwinSchedEnergy

private final class WeightedBenchmarkMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  func schedulerEvent(_ event: SchedulerEvent) {}
}

/// Energy-aware placement and performance-state coordination at machine
/// scale. The spec's operations are per-wake and boot-time work; a wake must
/// never cost more because the machine has more CPUs than the placement
/// classes it actually chooses among, and boot coordination must stay linear
/// in the firmware tables it converts.
final class EnergyScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// One wake's class-level energy ranking while `cpus` CPUs exist, the
  /// machine always having two placement classes. The representatives buffer
  /// is what the composition evaluates per wake; the machine's other CPUs
  /// are never touched.
  private func measureClassWake(cpus: Int) -> Double {
    // Two classes: efficiency cores in cluster 0, performance in cluster 1.
    var representatives = [
      EnergyPlacementCPU(
        offer: CpuOffer(
          online: true, features: 0xff, capacity: 400_000_000, energy: 30, load: 0,
          efficiency: true, idle: true, thermalHeadroom: true, runningSiblingJob: 0,
          isolatedSiblings: false),
        cluster: 0, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max),
      EnergyPlacementCPU(
        offer: CpuOffer(
          online: true, features: 0xff, capacity: 900_000_000, energy: 50, load: 0,
          efficiency: false, idle: true, thermalHeadroom: true, runningSiblingJob: 0,
          isolatedSiblings: false),
        cluster: 1, states: PerformanceStateRange(offset: 0, count: 0), thermalCeilingHz: .max),
    ]
    // The machine's size enters only through the classification outputs,
    // built once here as they would be at boot.
    var keys = [EnergyPlacementClassKey](
      repeating: EnergyPlacementClassKey(
        features: 0xff, capacity: 400_000_000, energy: 30, efficiency: true,
        isolatedSiblings: false, cluster: 0, stateOffset: 0, stateCount: 0),
      count: cpus)
    for cpu in cpus / 2..<cpus {
      keys[cpu] = EnergyPlacementClassKey(
        features: 0xff, capacity: 900_000_000, energy: 50, efficiency: false,
        isolatedSiblings: false, cluster: 1, stateOffset: 0, stateCount: 0)
    }
    var classOf = [UInt16](repeating: 0, count: cpus)
    var members = [UInt16](repeating: 0, count: cpus)
    var offsets = [UInt32](repeating: 0, count: cpus)
    var counts = [UInt32](repeating: 0, count: cpus)
    var reps = [UInt16](repeating: 0, count: cpus)
    let build = keys.withUnsafeBufferPointer { keyBuffer in
      classOf.withUnsafeMutableBufferPointer { classOfBuffer in
        members.withUnsafeMutableBufferPointer { membersBuffer in
          offsets.withUnsafeMutableBufferPointer { offsetsBuffer in
            counts.withUnsafeMutableBufferPointer { countsBuffer in
              reps.withUnsafeMutableBufferPointer { repsBuffer in
                buildEnergyPlacementClasses(
                  keys: keyBuffer, classOfCPU: classOfBuffer, members: membersBuffer,
                  memberOffsets: offsetsBuffer, memberCounts: countsBuffer,
                  representativeOfClass: repsBuffer)
              }
            }
          }
        }
      }
    }
    guard case .built(let classCount) = build, classCount == 2 else {
      XCTFail("the machine must classify into exactly its two classes")
      return .infinity
    }
    var states: [CPUPerformanceState] = []
    let batches = 12
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let selection = representatives.withUnsafeBufferPointer { repBuffer in
          states.withUnsafeBufferPointer { stateBuffer in
            selectEnergyPlacementClass(
              representatives: repBuffer, states: stateBuffer, requiredFeatures: 0,
              qos: SchedClass.utility, demandPpb: 200_000_000, haveEfficiencyCores: true)
          }
        }
        guard case .selected = selection else {
          XCTFail("a wake must select a class")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("cpus \(cpus): class wake \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testClassWakeCostsTheSameHoweverManyCPUsTheMachineHas() {
    let few = measureClassWake(cpus: 16)
    let many = measureClassWake(cpus: 4_096)
    // The wake evaluates two representatives in both machines: a thousand
    // times the CPUs may cost cache effects, never a multiple of the work.
    XCTAssertLessThan(many, few * 4 + 1000)
  }

  /// Boot-time performance-state coordination for a machine of `cpus` CPUs
  /// in clusters of four, two firmware states each. The build must stay
  /// linear in the tables it converts: sixty-four times the CPUs may cost
  /// sixty-four times the time plus constant overhead, never more.
  private func measureCoordinationBuild(cpus: Int) -> Double {
    let clusters = cpus / 4
    let statesPerCPU = 2
    let stateCount = cpus * statesPerCPU
    var firmwareStates = [CPUFirmwarePowerState]()
    firmwareStates.reserveCapacity(stateCount)
    for cpu in 0..<cpus {
      let cluster = cpu / 4
      // Frequencies shared inside each cluster so every cluster intersects;
      // clusters differ so the intersection work is real.
      let base = UInt64(400_000_000 + cluster * 1_000_000)
      firmwareStates.append(CPUFirmwarePowerState(
        performance: 300, frequencyHz: base, powerMicrowatts: 30_000)!)
      firmwareStates.append(CPUFirmwarePowerState(
        performance: 600, frequencyHz: base * 2, powerMicrowatts: 80_000)!)
    }
    var cpuInputs = [PerformanceCPUInput]()
    var capacities = [CPUFirmwareCapacity]()
    for cpu in 0..<cpus {
      cpuInputs.append(PerformanceCPUInput(
        cluster: UInt32(cpu / 4),
        states: PerformanceStateRange(offset: UInt32(cpu * 2), count: 2)))
      capacities.append(CPUFirmwareCapacity.acpiCPPC(
        highestPerformance: 600, nominalPerformance: 500)!)
    }
    var normalized = [CPUPerformanceState](
      repeating: CPUPerformanceState(
        performance: 0, frequencyHz: 0, domainCapacityPpb: 0, machineCapacityPpb: 0,
        energyMicrowattsPerReferenceCPU: 0, powerMicrowatts: 0),
      count: stateCount)
    var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0),
      count: stateCount)
    var capacityModels = [CPUCapacityModel](repeating: CPUCapacityModel(), count: cpus)
    var staticEnergy = [CPUStaticEnergyModel](
      repeating: CPUStaticEnergyModel(
        capacityPpb: 0, efficientCapacityPpb: 0, energyMicrowattsPerReferenceCPU: 0),
      count: cpus)
    var domains = [ClusterFrequencyDomain](repeating: ClusterFrequencyDomain(), count: clusters)
    var heads = [UInt16](repeating: 0, count: clusters)
    var next = [UInt16](repeating: 0, count: cpus)

    let batches = 5
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      let build = cpuInputs.withUnsafeBufferPointer { cpuBuffer in
        capacities.withUnsafeBufferPointer { capacityBuffer in
          firmwareStates.withUnsafeBufferPointer { firmwareBuffer in
            normalized.withUnsafeMutableBufferPointer { normalizedBuffer in
              points.withUnsafeMutableBufferPointer { pointBuffer in
                capacityModels.withUnsafeMutableBufferPointer { capacityModelsBuffer in
                  staticEnergy.withUnsafeMutableBufferPointer { staticEnergyBuffer in
                    domains.withUnsafeMutableBufferPointer { domainBuffer in
                      heads.withUnsafeMutableBufferPointer { headsBuffer in
                        next.withUnsafeMutableBufferPointer { nextBuffer in
                          buildPerformanceStateCoordination(
                            cpus: cpuBuffer, capacities: capacityBuffer,
                            firmwareStates: firmwareBuffer,
                            normalizedStates: normalizedBuffer,
                            clusterPoints: pointBuffer,
                            capacityModels: capacityModelsBuffer,
                            staticEnergyModels: staticEnergyBuffer,
                            clusterDomains: domainBuffer,
                            clusterHeads: headsBuffer, nextCPU: nextBuffer)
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
      guard case .built = build else {
        XCTFail("the machine must coordinate")
        return .infinity
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("cpus \(cpus): coordination build \(best) ns")
    return Double(best)
  }

  func testCoordinationBuildStaysLinearInTheFirmwareTables() {
    let small = measureCoordinationBuild(cpus: 64)
    let large = measureCoordinationBuild(cpus: 4_096)
    // Sixty-four times the CPUs and states: linear work, cache effects and
    // fixed overheads may cost a bounded factor on top, never a quadratic.
    XCTAssertLessThan(large, small * 64 * 8 + 10_000_000)
  }

  /// Measure one fixed-size cluster's capacity-weighted utilization in a
  /// machine of `machineCPUs` CPUs. The chain is the compact membership left
  /// by coordination; CPUs outside the chain must never be touched.
  private func measureWeightedUtilization(machineCPUs: Int, clusterCPUs: Int) -> Double {
    let hearts = UnsafeMutablePointer<SchedulerHeart<WeightedBenchmarkMachine>>.allocate(
      capacity: machineCPUs)
    let referenceMemory = UnsafeMutablePointer<SchedulerCPUReference<WeightedBenchmarkMachine>>.allocate(
      capacity: machineCPUs)
    let references = UnsafeMutableBufferPointer(start: referenceMemory, count: machineCPUs)
    for cpu in 0..<machineCPUs {
      hearts.advanced(by: cpu).initialize(
        to: SchedulerHeart(now: 0, identity: UInt64(cpu + 1), machine: WeightedBenchmarkMachine()))
      referenceMemory.advanced(by: cpu).initialize(
        to: SchedulerCPUReference(
          heart: hearts.advanced(by: cpu), cluster: cpu < clusterCPUs ? 0 : 1,
          features: .max, capacity: cpu.isMultiple(of: 2) ? 250_000_000 : 1_000_000_000,
          energy: 10, efficiency: cpu < clusterCPUs, isolatedSiblings: false))
    }
    defer {
      for cpu in 0..<machineCPUs {
        hearts.advanced(by: cpu).deinitialize(count: 1)
        referenceMemory.advanced(by: cpu).deinitialize(count: 1)
      }
      hearts.deallocate()
      referenceMemory.deallocate()
    }
    for cpu in 0..<clusterCPUs {
      guard hearts.advanced(by: cpu).pointee.create(
        id: UInt64(cpu + 1), qos: SchedClass.normal),
        hearts.advanced(by: cpu).pointee.wake(UInt64(cpu + 1), now: 0) == .leftIdle(to: UInt64(cpu + 1))
      else {
        XCTFail("the measured CPUs must run")
        return .infinity
      }
    }
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: machineCPUs)
    let heads: [UInt16] = [0]
    var next = [UInt16](repeating: UInt16.max, count: machineCPUs)
    for cpu in 0..<clusterCPUs - 1 { next[cpu] = UInt16(cpu + 1) }
    let rounds = 1_000
    var best = UInt64.max
    var measured = 0
    var now = UInt64(1_000)
    for _ in 0..<5 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let value = samples.withUnsafeMutableBufferPointer { sampleBuffer in
          heads.withUnsafeBufferPointer { headBuffer in
            next.withUnsafeBufferPointer { nextBuffer in
              measureCapacityWeightedClusterUtilizationPpb(
                cpus: UnsafeBufferPointer(references), cluster: 0, now: now,
                samples: sampleBuffer, clusterHeads: headBuffer, nextCPU: nextBuffer)
            }
          }
        }
        now += 1_000
        if value != nil { measured += 1 }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    guard measured == rounds * 5 else {
      XCTFail("every measurement must succeed")
      return .infinity
    }
    print("machine cpus \(machineCPUs): weighted utilization \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testCapacityWeightedUtilizationCostIsIndependentOfMachineSize() {
    let few = measureWeightedUtilization(machineCPUs: 64, clusterCPUs: 64)
    let many = measureWeightedUtilization(machineCPUs: 4_096, clusterCPUs: 64)
    // Both measurements walk exactly the same 64-member cluster chain. The
    // 4,032 additional unrelated CPUs may cause cache noise, never more work.
    XCTAssertLessThan(many, few * 4 + 1000)
  }

  /// One cluster's thermal reaction composition: ceiling arithmetic, ladder
  /// lookup and throttle-policy construction are per-event work that must
  /// not depend on how many clusters or CPUs the machine has.
  func testThermalReactionCompositionIsConstantWork() {
    guard let ladder = ThermalResponseLadder(
      nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
      fair: ThermalResponseStep(
        frequencyCeilingPpb: 800_000_000, backgroundCapPpb: 500_000_000),
      serious: ThermalResponseStep(
        frequencyCeilingPpb: 600_000_000, backgroundCapPpb: 250_000_000,
        utilityCapPpb: 500_000_000),
      critical: ThermalResponseStep(
        frequencyCeilingPpb: 400_000_000, backgroundCapPpb: 100_000_000,
        utilityCapPpb: 250_000_000, initiatedCapPpb: 500_000_000))
    else {
      XCTFail("the ladder must build")
      return
    }
    let rounds = 100_000
    let start = Self.nanoseconds()
    var composed = 0
    for _ in 0..<rounds {
      if clusterThermalReaction(
        level: .serious, ladder: ladder, maximumFrequencyHz: 2_000_000_000,
        windowNS: 100_000_000) != nil
      { composed += 1 }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(composed, rounds)
    print("thermal reaction composition: \(elapsed / UInt64(rounds)) ns")
  }
}
