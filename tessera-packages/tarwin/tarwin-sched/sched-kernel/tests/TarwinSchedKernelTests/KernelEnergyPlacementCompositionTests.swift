import Foundation
import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import XCTest

private func placementState(
  _ performance: UInt32, _ hz: UInt64, _ capacity: UInt32, _ energy: UInt32, _ power: UInt32
) -> CPUPerformanceState {
  CPUPerformanceState(
    performance: performance, frequencyHz: hz, domainCapacityPpb: capacity,
    machineCapacityPpb: capacity, energyMicrowattsPerReferenceCPU: energy,
    powerMicrowatts: power)
}

private func placementOffer(
  features: UInt64 = 0x1f, capacity: UInt32 = 500_000_000, energy: UInt32 = 20,
  efficiency: Bool = false, isolatedSiblings: Bool = false
) -> CpuOffer {
  CpuOffer(
    online: true, features: features, capacity: capacity, energy: energy, load: 0,
    efficiency: efficiency, idle: true, thermalHeadroom: true,
    runningSiblingJob: 0, isolatedSiblings: isolatedSiblings)
}

private func placementEnergyCPU(
  cluster: UInt32, range: PerformanceStateRange,
  features: UInt64 = 0x1f, capacity: UInt32 = 500_000_000, energy: UInt32 = 20,
  efficiency: Bool = false, isolatedSiblings: Bool = false
) -> EnergyPlacementCPU {
  EnergyPlacementCPU(
    offer: placementOffer(
      features: features, capacity: capacity, energy: energy,
      efficiency: efficiency, isolatedSiblings: isolatedSiblings),
    cluster: cluster, states: range, thermalCeilingHz: .max)
}

private func schedulerCPU(
  cluster: UInt32, features: UInt64 = 0x1f, capacity: UInt32 = 500_000_000,
  energy: UInt32 = 20, efficiency: Bool = false, core: UInt32 = 0,
  vulnerableToSiblingLeak: Bool = false, energyPlacementClass: UInt16 = 0
) -> KernelSchedulerCPU {
  KernelSchedulerCPU(
    cluster: cluster, features: features, capacity: capacity, energy: energy,
    efficiency: efficiency, core: core,
    vulnerableToSiblingLeak: vulnerableToSiblingLeak,
    energyPlacementClass: energyPlacementClass)
}

/// Invoke `body` with a classification whose output backing remains pinned
/// for the whole call. This mirrors kernel boot memory while keeping the
/// host fixture compact; callers must not let the object escape the closure.
private func withPlacementClasses<R>(
  machine machineInput: [KernelSchedulerCPU],
  energy energyInput: [EnergyPlacementCPU],
  states stateInput: [CPUPerformanceState],
  _ body: (KernelEnergyPlacementClasses, [UInt16], [UInt16], [UInt32], [UInt32], [UInt16]) -> R
) -> R? {
  var machine = machineInput
  var energy = energyInput
  var states = stateInput
  var keys = [EnergyPlacementClassKey](
    repeating: EnergyPlacementClassKey(
      features: 0, capacity: 0, energy: 0, efficiency: false,
      isolatedSiblings: false, cluster: 0, stateOffset: 0, stateCount: 0),
    count: machineInput.count)
  var classOf = [UInt16](repeating: 0, count: machineInput.count)
  var members = [UInt16](repeating: 0, count: machineInput.count)
  var offsets = [UInt32](repeating: 0, count: machineInput.count)
  var counts = [UInt32](repeating: 0, count: machineInput.count)
  var representatives = [UInt16](repeating: 0, count: machineInput.count)

  return machine.withUnsafeBufferPointer { machineBuffer in
    energy.withUnsafeBufferPointer { energyBuffer in
      states.withUnsafeBufferPointer { stateBuffer in
        keys.withUnsafeMutableBufferPointer { keyBuffer in
          classOf.withUnsafeMutableBufferPointer { classOfBuffer in
            members.withUnsafeMutableBufferPointer { memberBuffer in
              offsets.withUnsafeMutableBufferPointer { offsetBuffer in
                counts.withUnsafeMutableBufferPointer { countBuffer in
                  representatives.withUnsafeMutableBufferPointer { representativeBuffer in
                    guard let classes = unsafe KernelEnergyPlacementClasses(
                      machineCPUs: machineBuffer, energyCPUs: energyBuffer,
                      states: stateBuffer, keys: keyBuffer,
                      classOfCPU: classOfBuffer, members: memberBuffer,
                      memberOffsets: offsetBuffer, memberCounts: countBuffer,
                      representativeOfClass: representativeBuffer)
                    else { return nil }
                    return body(
                      classes, Array(classOfBuffer), Array(memberBuffer),
                      Array(offsetBuffer), Array(countBuffer), Array(representativeBuffer))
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

/// Invoke `body` with a complete boot composition and its pinned backing.
/// As in the kernel, nothing in the composition copies or owns the backing;
/// the host fixture merely makes that lifetime explicit.
private func withBootComposition<R>(
  machine machineInput: [KernelSchedulerCPU],
  energy energyInput: [EnergyPlacementCPU],
  states stateInput: [CPUPerformanceState],
  domains domainInput: [ClusterFrequencyDomain],
  points pointInput: [FrequencyPoint],
  boost: FrequencyBoostPolicy,
  _ body: (KernelEnergyBootComposition, [KernelSchedulerCPU]) -> R
) -> R? {
  var machine = machineInput
  var energy = energyInput
  var states = stateInput
  var domains = domainInput
  var points = pointInput
  var output = machineInput
  var keys = [EnergyPlacementClassKey](
    repeating: EnergyPlacementClassKey(
      features: 0, capacity: 0, energy: 0, efficiency: false,
      isolatedSiblings: false, cluster: 0, stateOffset: 0, stateCount: 0),
    count: machineInput.count)
  var classOf = [UInt16](repeating: 0, count: machineInput.count)
  var members = [UInt16](repeating: 0, count: machineInput.count)
  var offsets = [UInt32](repeating: 0, count: machineInput.count)
  var counts = [UInt32](repeating: 0, count: machineInput.count)
  var representatives = [UInt16](repeating: 0, count: machineInput.count)

  return machine.withUnsafeBufferPointer { machineBuffer in
    energy.withUnsafeBufferPointer { energyBuffer in
      states.withUnsafeBufferPointer { stateBuffer in
        domains.withUnsafeBufferPointer { domainBuffer in
          points.withUnsafeBufferPointer { pointBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
              keys.withUnsafeMutableBufferPointer { keyBuffer in
                classOf.withUnsafeMutableBufferPointer { classOfBuffer in
                  members.withUnsafeMutableBufferPointer { memberBuffer in
                    offsets.withUnsafeMutableBufferPointer { offsetBuffer in
                      counts.withUnsafeMutableBufferPointer { countBuffer in
                        representatives.withUnsafeMutableBufferPointer { representativeBuffer in
                          guard let composition = unsafe KernelEnergyBootComposition(
                            machineCPUs: machineBuffer, energyCPUs: energyBuffer,
                            states: stateBuffer, domains: domainBuffer,
                            points: pointBuffer, boost: boost,
                            schedulerCPUStorage: outputBuffer,
                            classificationKeys: keyBuffer, classOfCPU: classOfBuffer,
                            members: memberBuffer, memberOffsets: offsetBuffer,
                            memberCounts: countBuffer,
                            representativeOfClass: representativeBuffer)
                          else { return nil }
                          return body(composition, Array(outputBuffer))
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
    }
  }
}

final class KernelEnergyPlacementCompositionTests: XCTestCase {
  /// Exact normalized state content, not flattened storage position, is the
  /// classification evidence. Identical tables copied to two offsets share a
  /// nonzero class; different content, a different frequency cluster and a
  /// different isolation fact each make a conservative split.
  func testBootClassificationUsesStateContentAndPublishesNonzeroClasses() {
    let states = [
      placementState(200, 1_000_000_000, 250_000_000, 30, 30_000),
      placementState(700, 2_000_000_000, 500_000_000, 24, 80_000),
      // CPU 1: byte-identical content at another flattened position.
      placementState(200, 1_000_000_000, 250_000_000, 30, 30_000),
      placementState(700, 2_000_000_000, 500_000_000, 24, 80_000),
      // CPU 2: one record differs.
      placementState(200, 1_000_000_000, 250_000_000, 31, 31_000),
      placementState(700, 2_000_000_000, 500_000_000, 24, 80_000),
      // CPU 3: the same content as CPU 0, but another frequency cluster.
      placementState(200, 1_000_000_000, 250_000_000, 30, 30_000),
      placementState(700, 2_000_000_000, 500_000_000, 24, 80_000),
    ]
    let machine = [
      schedulerCPU(cluster: 0),
      schedulerCPU(cluster: 0),
      schedulerCPU(cluster: 0),
      schedulerCPU(cluster: 1),
    ]
    let energy = [
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 0, count: 2)),
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 2, count: 2)),
      placementEnergyCPU(
        cluster: 0, range: PerformanceStateRange(offset: 4, count: 2)),
      placementEnergyCPU(cluster: 1, range: PerformanceStateRange(offset: 6, count: 2)),
    ]

    let seen = withPlacementClasses(machine: machine, energy: energy, states: states) {
      classes, classOf, members, offsets, counts, representatives in
      let small = classes.placementClass(ofCPU: 0)
      let twin = classes.placementClass(ofCPU: 1)
      let differentTable = classes.placementClass(ofCPU: 2)
      let differentCluster = classes.placementClass(ofCPU: 3)
      let finished = machine.indices.map { cpu in
        classes.schedulerCPU(machine[cpu], at: cpu)
      }
      func memberList(_ classID: UInt16?) -> [UInt16]? {
        guard let classID, let slice = classes.members(ofClass: classID) else { return nil }
        return unsafe Array(slice)
      }
      return (
        cpuCount: classes.cpuCount, classCount: classes.classCount,
        small: small, twin: twin, differentTable: differentTable,
        differentCluster: differentCluster,
        smallRepresentative: small.flatMap { classes.representative(ofClass: $0) },
        differentTableRepresentative: differentTable.flatMap { classes.representative(ofClass: $0) },
        smallMembers: memberList(small), differentClusterMembers: memberList(differentCluster),
        copied: finished.allSatisfy { $0 != nil },
        matchesFinished: finished.compactMap { $0 }.withUnsafeBufferPointer {
          classes.matchesSchedulerCPUs($0)
        },
        matchesBase: machine.withUnsafeBufferPointer {
          classes.matchesSchedulerCPUs($0)
        },
        classOf: classOf, members: members,
        outOfRange: classes.placementClass(ofCPU: machine.count)
      )
    }

    let result = try! XCTUnwrap(seen)
    XCTAssertEqual(result.cpuCount, 4)
    XCTAssertEqual(result.classCount, 3)
    XCTAssertNotEqual(result.small, 0)
    XCTAssertEqual(result.small, result.twin)
    XCTAssertNotEqual(result.small, result.differentTable)
    XCTAssertNotEqual(result.small, result.differentCluster)
    XCTAssertNotEqual(result.differentTable, result.differentCluster)
    XCTAssertEqual(result.smallRepresentative, 0)
    XCTAssertEqual(result.differentTableRepresentative, 2)
    XCTAssertEqual(result.smallMembers, [0, 1])
    XCTAssertEqual(result.differentClusterMembers, [3])
    XCTAssertTrue(result.copied)
    XCTAssertTrue(result.matchesFinished)
    XCTAssertFalse(result.matchesBase)
    XCTAssertEqual(result.classOf.filter { $0 != 0 }.count, 4)
    XCTAssertEqual(Set(result.members).count, 4, "grouped membership must remain a permutation")
    XCTAssertNil(result.outOfRange)
  }

  /// The complete boot composition publishes scheduler CPUs and platform
  /// hooks from one validated machine: identical copied tables share a class,
  /// the finished topology carries that proof, and frequency/wake hooks read
  /// the same pinned state evidence.
  func testBootCompositionPublishesClassifiedCPUsAndCoherentHooks() {
    let states = [
      placementState(200, 1_000_000_000, 250_000_000, 30, 30_000),
      placementState(700, 2_000_000_000, 500_000_000, 24, 80_000),
      placementState(200, 1_000_000_000, 250_000_000, 30, 30_000),
      placementState(700, 2_000_000_000, 500_000_000, 24, 80_000),
    ]
    let machine = [schedulerCPU(cluster: 0), schedulerCPU(cluster: 0, core: 0)]
    let energy = [
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 0, count: 2)),
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 2, count: 2)),
    ]
    var domain = ClusterFrequencyDomain()
    domain.cluster = 0
    domain.cpuCount = 2
    domain.pointOffset = 0
    domain.pointCount = 2
    domain.maximumFrequencyHz = 2_000_000_000
    domain.maximumMachineCapacityPpb = 500_000_000
    let points = [
      FrequencyPoint(hz: 1_000_000_000, capacity: 250_000_000, energy: 30),
      FrequencyPoint(hz: 2_000_000_000, capacity: 500_000_000, energy: 24),
    ]
    let boost = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)!

    let seen = withBootComposition(
      machine: machine, energy: energy, states: states,
      domains: [domain], points: points, boost: boost
    ) { composition, output in
      let published = unsafe Array(composition.schedulerCPUs)
      let firstClass = composition.placementClasses.placementClass(ofCPU: 0)
      let frequency = composition.tables.frequencyDomain(cluster: 0)
      let wake = composition.tables.wakeEvaluation(cpu: 0, demandPpb: 500_000_000) { _ in .max }
      return (
        published.map(\.energyPlacementClass), output.map(\.energyPlacementClass),
        firstClass, frequency.map { unsafe $0.points.map(\.hz) },
        wake?.meetsDemand, wake?.machineCapacityPpb, wake?.energyCost,
        composition.placementClasses.matchesSchedulerCPUs(
          unsafe UnsafeBufferPointer(start: composition.schedulerCPUs.baseAddress, count: published.count))
      )
    }

    let result = try! XCTUnwrap(seen)
    XCTAssertEqual(result.0.count, 2)
    XCTAssertEqual(result.0[0], result.0[1])
    XCTAssertNotEqual(result.0[0], 0)
    XCTAssertEqual(result.0, result.1)
    XCTAssertEqual(result.0[0], result.2)
    XCTAssertEqual(result.3, [1_000_000_000, 2_000_000_000])
    XCTAssertEqual(result.4, true)
    XCTAssertEqual(result.5, 500_000_000)
    XCTAssertEqual(result.6, 24)
    XCTAssertTrue(result.7)
  }

  /// Rejecting the boot composition must not publish a partially classified
  /// scheduler topology. The output storage is initialized with unrefined
  /// classes and remains that way when machine and energy evidence disagree.
  func testRejectedBootCompositionDoesNotPublishPartialSchedulerCPUs() {
    let states = [placementState(1, 1_000_000_000, 1_000_000_000, 9, 9)]
    let machine = [schedulerCPU(cluster: 0, features: 3)]
    let energy = [
      placementEnergyCPU(
        cluster: 0, range: PerformanceStateRange(offset: 0, count: 1), features: 7)
    ]
    var domain = ClusterFrequencyDomain()
    domain.cluster = 0
    domain.cpuCount = 1
    domain.pointCount = 1
    domain.maximumFrequencyHz = 1_000_000_000
    domain.maximumMachineCapacityPpb = 1_000_000_000
    let boost = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)!
    let built = withBootComposition(
      machine: machine, energy: energy, states: states, domains: [domain],
      points: [FrequencyPoint(hz: 1_000_000_000, capacity: 1_000_000_000, energy: 9)],
      boost: boost
    ) { _, output in output.map(\.energyPlacementClass) }
    XCTAssertNil(built)
  }

  /// A boot classifier must not unite a machine description with energy
  /// evidence for a different machine. Refusal happens before a public class
  /// value is published.
  func testContradictoryMachineAndEnergyDescriptionsAreRejected() {
    let states = [placementState(1, 1_000_000_000, 1_000_000_000, 9, 9)]
    let machine = [schedulerCPU(cluster: 0, features: 3)]
    let wrongFeatures = [
      placementEnergyCPU(
        cluster: 0, range: PerformanceStateRange(offset: 0, count: 1), features: 7)
    ]
    let built = withPlacementClasses(machine: machine, energy: wrongFeatures, states: states) {
      _, _, _, _, _, _ in true
    }
    XCTAssertNil(built)

    let preassigned = [
      schedulerCPU(cluster: 0, features: 3, energyPlacementClass: 1)
    ]
    let matching = [
      placementEnergyCPU(
        cluster: 0, range: PerformanceStateRange(offset: 0, count: 1), features: 3)
    ]
    let overwritten = withPlacementClasses(machine: preassigned, energy: matching, states: states) {
      _, _, _, _, _, _ in true
    }
    XCTAssertNil(overwritten)

    let emptyMachine = withPlacementClasses(machine: [], energy: [], states: states) {
      _, _, _, _, _, _ in true
    }
    XCTAssertNil(emptyMachine)
  }

  /// Malformed flattened state ranges reject the machine whole; an empty
  /// range remains a valid unmodelled CPU and can share the unmodelled class
  /// at different nominal offsets.
  func testStateRangeEvidenceIsValidatedAndEmptyTablesRemainUnmodelled() {
    let states = [placementState(1, 1_000_000_000, 1_000_000_000, 9, 9)]
    let machine = [
      schedulerCPU(cluster: 0), schedulerCPU(cluster: 0), schedulerCPU(cluster: 0),
    ]
    let invalid = [
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 1, count: 1)),
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 0, count: 1)),
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 0, count: 1)),
    ]
    XCTAssertNil(withPlacementClasses(machine: machine, energy: invalid, states: states) {
      _, _, _, _, _, _ in true
    })

    let unmodelled = [
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 0, count: 0)),
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 1, count: 0)),
      placementEnergyCPU(cluster: 0, range: PerformanceStateRange(offset: 0, count: 1)),
    ]
    let classesSeen = withPlacementClasses(machine: machine, energy: unmodelled, states: states) {
      classes, _, _, _, _, _ in
      (
        classes.placementClass(ofCPU: 0), classes.placementClass(ofCPU: 1),
        classes.placementClass(ofCPU: 2), classes.classCount
      )
    }
    let result = try! XCTUnwrap(classesSeen)
    XCTAssertEqual(result.0, result.1)
    XCTAssertNotEqual(result.0, 0)
    XCTAssertNotEqual(result.0, result.2)
    XCTAssertEqual(result.3, 2)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Measure one boot classification at a fixed number of distinct classes.
  /// The assertions below compare scaling behavior; the printed number is
  /// diagnostic evidence rather than a constant behavioral contract.
  private func measureClassification(cpus: Int, classes distinctClasses: Int) -> Double {
    var machine: [KernelSchedulerCPU] = []
    var energy: [EnergyPlacementCPU] = []
    var states: [CPUPerformanceState] = []
    machine.reserveCapacity(cpus)
    energy.reserveCapacity(cpus)
    states.reserveCapacity(cpus)
    for cpu in 0..<cpus {
      let energyCost = UInt32(10 + cpu % distinctClasses)
      machine.append(schedulerCPU(cluster: 0, energy: energyCost))
      energy.append(placementEnergyCPU(
        cluster: 0, range: PerformanceStateRange(offset: UInt32(cpu), count: 1),
        energy: energyCost))
      states.append(placementState(
        UInt32(100 + cpu % distinctClasses), UInt64(1_000_000_000 + cpu % distinctClasses),
        500_000_000, energyCost, 100_000))
    }
    var keys = [EnergyPlacementClassKey](
      repeating: EnergyPlacementClassKey(
        features: 0, capacity: 0, energy: 0, efficiency: false,
        isolatedSiblings: false, cluster: 0, stateOffset: 0, stateCount: 0),
      count: cpus)
    var classOf = [UInt16](repeating: 0, count: cpus)
    var members = [UInt16](repeating: 0, count: cpus)
    var offsets = [UInt32](repeating: 0, count: cpus)
    var counts = [UInt32](repeating: 0, count: cpus)
    var representatives = [UInt16](repeating: 0, count: cpus)

    var best = UInt64.max
    for _ in 0..<7 {
      let start = Self.nanoseconds()
      let built = machine.withUnsafeBufferPointer { machineBuffer in
        energy.withUnsafeBufferPointer { energyBuffer in
          states.withUnsafeBufferPointer { stateBuffer in
            keys.withUnsafeMutableBufferPointer { keyBuffer in
              classOf.withUnsafeMutableBufferPointer { classOfBuffer in
                members.withUnsafeMutableBufferPointer { memberBuffer in
                  offsets.withUnsafeMutableBufferPointer { offsetBuffer in
                    counts.withUnsafeMutableBufferPointer { countBuffer in
                      representatives.withUnsafeMutableBufferPointer { representativeBuffer in
                        unsafe KernelEnergyPlacementClasses(
                          machineCPUs: machineBuffer, energyCPUs: energyBuffer,
                          states: stateBuffer, keys: keyBuffer,
                          classOfCPU: classOfBuffer, members: memberBuffer,
                          memberOffsets: offsetBuffer, memberCounts: countBuffer,
                          representativeOfClass: representativeBuffer) != nil
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
      XCTAssertTrue(built)
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(Set(classOf).count, distinctClasses)
    XCTAssertEqual(Set(members).count, cpus)
    print("energy placement classification: cpus \(cpus), \(best) ns")
    return Double(best)
  }

  /// Classification is boot work linear in the CPUs and their table content
  /// when the number of classes is fixed. Quadrupling the machine may cost
  /// four times the work plus cache noise, never quadratic growth.
  func testBootClassificationScalesLinearlyAtFixedClassCount() {
    let small = measureClassification(cpus: 256, classes: 8)
    let large = measureClassification(cpus: 1_024, classes: 8)
    XCTAssertLessThan(large, small * 8 + 1_000_000)
  }
}
