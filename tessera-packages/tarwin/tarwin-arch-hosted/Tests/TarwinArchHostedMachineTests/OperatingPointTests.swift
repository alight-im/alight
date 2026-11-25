import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `FrequencyPoint` in tarwin-sched and `CPUEnergyPoint` in
/// tarwin-power that a composition fills from an operating point, restated
/// so the port proves the shape without importing them.
protocol FrequencyPointShape {
  var hz: UInt64 { get }
  var capacity: UInt32 { get }
}
protocol EnergyPointShape {
  var powerMicrowatts: UInt32 { get }
}

extension HostedOperatingPoint: FrequencyPointShape, EnergyPointShape {}

private let start: UInt64 = 1_000_000

final class OperatingPointTests: XCTestCase {
  private func points(_ values: [(UInt64, UInt32)]) throws -> [HostedOperatingPoint] {
    try values.map { try XCTUnwrap(HostedOperatingPoint(hz: $0.0, capacity: $0.1, powerMicrowatts: $0.1 * 3)) }
  }

  /// Four efficiency CPUs and four performance CPUs.
  private func machine(latency: UInt64 = 500, limitLine: Int? = nil) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 8, lineCount: 2, counter: .manual(start: start)))
    let little = try points([(600, 100), (1_200, 200), (1_800, 300)])
    let big = try points([(800, 300), (1_600, 600), (2_400, 900), (3_200, 1_024)])
    XCTAssertTrue(machine.installClusters(
      [
        HostedClusterDescription(cpus: 0..<4, points: little, transitionLatency: latency),
        HostedClusterDescription(cpus: 4..<8, points: big, transitionLatency: latency, bootPoint: 1),
      ], limitLine: limitLine))
    return machine
  }

  func testClustersAreDescribedOnceAndOnlyWhenWellFormed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, lineCount: 1))
    XCTAssertEqual(machine.clusterCount, 0)
    XCTAssertNil(machine.cluster(ofCPU: 0))
    XCTAssertNil(machine.frequency(ofCPU: 0))
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1), .refused(.noSuchCluster))
    XCTAssertNil(HostedOperatingPoint(hz: 0, capacity: 1, powerMicrowatts: 1))
    XCTAssertNil(HostedOperatingPoint(hz: 1, capacity: 0, powerMicrowatts: 1))

    let good = try points([(1_000, 10), (2_000, 20)])
    func refused(_ clusters: [HostedClusterDescription], limitLine: Int? = nil, _ why: String) {
      XCTAssertFalse(machine.installClusters(clusters, limitLine: limitLine), why)
      XCTAssertEqual(machine.clusterCount, 0, why)
    }
    refused([], "no clusters")
    refused([HostedClusterDescription(cpus: 0..<0, points: good)], "no CPU")
    refused([HostedClusterDescription(cpus: 2..<5, points: good)], "CPU outside the machine")
    refused([HostedClusterDescription(cpus: 0..<4, points: [])], "no points")
    refused([HostedClusterDescription(cpus: 0..<4, points: good.reversed())], "descending")
    refused([HostedClusterDescription(cpus: 0..<4, points: [good[0], good[0]])], "repeated frequency")
    refused(
      [HostedClusterDescription(cpus: 0..<4, points: try points([(1_000, 20), (2_000, 10)]))],
      "faster with less capacity")
    refused([HostedClusterDescription(cpus: 0..<4, points: good, bootPoint: 2)], "boot point")
    refused(
      [
        HostedClusterDescription(cpus: 0..<3, points: good),
        HostedClusterDescription(cpus: 2..<4, points: good),
      ], "a CPU in two clusters")
    refused([HostedClusterDescription(cpus: 0..<4, points: good)], limitLine: 1, "no such line")
    let many = try points((1...HostedMachine.maximumOperatingPointCount + 1).map { (UInt64($0), UInt32($0)) })
    refused([HostedClusterDescription(cpus: 0..<4, points: many)], "too many points")

    // CPU 3 is left in no cluster.
    XCTAssertTrue(machine.installClusters([HostedClusterDescription(cpus: 0..<3, points: good, bootPoint: 1)]))
    XCTAssertEqual(machine.clusterCount, 1)
    XCTAssertEqual(machine.cluster(ofCPU: 2), 0)
    XCTAssertNil(machine.cluster(ofCPU: 3))
    XCTAssertNil(machine.frequency(ofCPU: 3))
    XCTAssertEqual(machine.frequency(ofCPU: 0), good[1].hz)
    XCTAssertEqual(machine.clusterCPUs(0), 0..<3)
    XCTAssertEqual(machine.operatingPoints(cluster: 0), good)
    XCTAssertFalse(machine.installClusters([HostedClusterDescription(cpus: 0..<4, points: good)]), "only once")
    XCTAssertEqual(machine.clusterCPUs(0), 0..<3)
  }

  func testARequestTakesEffectOneTransitionLatencyLater() throws {
    let machine = try machine()
    XCTAssertEqual(machine.frequency(ofCPU: 5), 1_600)
    XCTAssertEqual(machine.requestFrequency(cluster: 1, hz: 3_200), .accepted(effectiveAt: start + 500))
    machine.advanceCounter(by: 499)
    var now = try XCTUnwrap(machine.clusterFrequency(1))
    XCTAssertEqual(now.deliveredHz, 1_600, "still at the old point")
    XCTAssertEqual(now.requestedHz, 3_200)
    XCTAssertEqual(now.changeCompletesAt, start + 500)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 1), 0)
    machine.advanceCounter(by: 1)
    now = try XCTUnwrap(machine.clusterFrequency(1))
    XCTAssertEqual(now.deliveredHz, 3_200)
    XCTAssertNil(now.changeCompletesAt)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 1), 1)
    for cpu in 4..<8 { XCTAssertEqual(machine.frequency(ofCPU: cpu), 3_200, "the whole cluster") }
    for cpu in 0..<4 { XCTAssertEqual(machine.frequency(ofCPU: cpu), 600, "and no other") }
  }

  func testOnlyTheClustersOwnPointsCanBeAskedFor() throws {
    let machine = try machine()
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_600), .refused(.noSuchPoint), "the other cluster's")
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_500), .refused(.noSuchPoint))
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 0), .refused(.noSuchPoint))
    XCTAssertEqual(machine.requestFrequency(cluster: 2, hz: 600), .refused(.noSuchCluster))
    XCTAssertEqual(machine.requestFrequency(cluster: -1, hz: 600), .refused(.noSuchCluster))
    XCTAssertEqual(machine.clusterFrequency(0)?.requestedHz, 600)
    XCTAssertNil(machine.clusterFrequency(0)?.changeCompletesAt)
  }

  func testALaterRequestReplacesOneUnderWay() throws {
    let machine = try machine()
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_800), .accepted(effectiveAt: start + 500))
    machine.advanceCounter(by: 300)
    // Asking again for the same point does not start the change over.
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_800), .accepted(effectiveAt: start + 500))
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_200), .accepted(effectiveAt: start + 800))
    machine.advanceCounter(by: 300)
    XCTAssertEqual(machine.frequency(ofCPU: 0), 600, "the replaced change never happened")
    machine.advanceCounter(by: 200)
    XCTAssertEqual(machine.frequency(ofCPU: 0), 1_200)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 0), 1)
    // Going back to the point the cluster is at, while a change is under
    // way, ends with no change at all.
    machine.requestFrequency(cluster: 0, hz: 600)
    machine.requestFrequency(cluster: 0, hz: 1_200)
    machine.advanceCounter(by: 1_000)
    XCTAssertEqual(machine.frequency(ofCPU: 0), 1_200)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 0), 1)
    // A request for the point the cluster is at is in effect already.
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_200), .accepted(effectiveAt: machine.counter()))
  }

  func testAClusterWithNoLatencyChangesAtOnce() throws {
    let machine = try machine(latency: 0)
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_800), .accepted(effectiveAt: start))
    XCTAssertEqual(machine.frequency(ofCPU: 3), 1_800)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 0), 1)
  }

  func testResidencyIsChargedToThePointTheClusterRanAt() throws {
    let machine = try machine()
    machine.advanceCounter(by: 1_000)
    machine.requestFrequency(cluster: 1, hz: 800)
    // Not read until long after the change completed: the old point is
    // charged up to the change, the new one after it.
    machine.advanceCounter(by: 2_500)
    XCTAssertEqual(machine.operatingPointResidency(cluster: 1), [2_000, 1_500, 0, 0])
    XCTAssertEqual(machine.operatingPointResidency(cluster: 1, point: 0), 2_000)
    XCTAssertNil(machine.operatingPointResidency(cluster: 1, point: 4))
    XCTAssertEqual(machine.operatingPointResidency(cluster: 0), [3_500, 0, 0], "the other cluster stayed put")
    let total = try XCTUnwrap(machine.operatingPointResidency(cluster: 1)).reduce(0, +)
    XCTAssertEqual(total, machine.counter() - start, "every tick is charged to exactly one point")
  }

  func testTheHardwareLimitHoldsTheClusterBelowWhatWasAskedFor() throws {
    let machine = try machine(limitLine: 1)
    let seen = KernelAtomicUInt64(0)
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        _ = seen.wrappingAddAcquire(1)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    XCTAssertTrue(machine.enableLine(1, target: 4))
    machine.requestFrequency(cluster: 1, hz: 3_200)
    machine.advanceCounter(by: 500)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 3_200)

    // Between two points: the cluster drops to the one below, at once.
    XCTAssertTrue(machine.imposeFrequencyLimit(cluster: 1, hz: 2_000))
    var now = try XCTUnwrap(machine.clusterFrequency(1))
    XCTAssertEqual(now.deliveredHz, 1_600)
    XCTAssertEqual(now.requestedHz, 3_200, "the request stands")
    XCTAssertEqual(now.limitHz, 2_000)
    machine.run(cpu: 4) { machine.restoreInterrupts(0); machine.pollInterrupts() }
    XCTAssertEqual(seen.loadAcquire(), 1, "the kernel is told")

    // A request above the limit is accepted and not delivered.
    XCTAssertEqual(machine.requestFrequency(cluster: 1, hz: 2_400), .accepted(effectiveAt: machine.counter() + 500))
    machine.advanceCounter(by: 500)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 1_600)
    // One below it is.
    machine.requestFrequency(cluster: 1, hz: 800)
    machine.advanceCounter(by: 500)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)
    machine.requestFrequency(cluster: 1, hz: 3_200)
    machine.advanceCounter(by: 500)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 1_600)

    // A limit that changes nothing raises nothing.
    XCTAssertTrue(machine.imposeFrequencyLimit(cluster: 1, hz: 1_700))
    machine.run(cpu: 4) { machine.restoreInterrupts(0); machine.pollInterrupts() }
    XCTAssertEqual(seen.loadAcquire(), 1)
    // Below every point the cluster runs at its lowest.
    XCTAssertTrue(machine.imposeFrequencyLimit(cluster: 1, hz: 1))
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)
    machine.run(cpu: 4) { machine.restoreInterrupts(0); machine.pollInterrupts() }
    XCTAssertEqual(seen.loadAcquire(), 2)
    // Lifted, the cluster goes to what was asked for.
    XCTAssertTrue(machine.imposeFrequencyLimit(cluster: 1, hz: nil))
    now = try XCTUnwrap(machine.clusterFrequency(1))
    XCTAssertEqual(now.deliveredHz, 3_200)
    XCTAssertNil(now.limitHz)
    machine.run(cpu: 4) { machine.restoreInterrupts(0); machine.pollInterrupts() }
    XCTAssertEqual(seen.loadAcquire(), 3)
    XCTAssertEqual(machine.frequency(ofCPU: 0), 600, "the other cluster was never limited")
    XCTAssertFalse(machine.imposeFrequencyLimit(cluster: 2, hz: 1))

    // The residency follows what was delivered, not what was asked for.
    let residency = try XCTUnwrap(machine.operatingPointResidency(cluster: 1))
    XCTAssertEqual(residency.reduce(0, +), machine.counter() - start)
    XCTAssertEqual(residency[2], 0, "2400 was asked for and never run at")
  }

  func testAResetMachineChangesNoFrequency() throws {
    let machine = try machine()
    XCTAssertTrue(machine.reset(.cold))
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_200), .refused(.machineReset))
    XCTAssertEqual(machine.clusterFrequency(0)?.requestedHz, 600)
  }

  /// CPUs of one cluster ask at once: each request is whole, and the
  /// cluster ends at one of the points asked for with every tick charged.
  func testConcurrentRequestsLeaveOneCoherentPoint() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let table = try points((1...16).map { (UInt64($0) * 100, UInt32($0)) })
    let began = machine.counter()
    XCTAssertTrue(machine.installClusters([HostedClusterDescription(cpus: 0..<4, points: table)]))
    let threads = (0..<4).compactMap { cpu in
      machine.start(cpu: cpu) {
        for round in 0..<2_000 {
          let hz = UInt64((round + cpu) % 16 + 1) * 100
          guard case .accepted = machine.requestFrequency(cluster: 0, hz: hz) else {
            XCTFail("refused")
            return
          }
        }
      }
    }
    XCTAssertEqual(threads.count, 4)
    for thread in threads { thread.join() }
    let state = try XCTUnwrap(machine.clusterFrequency(0))
    XCTAssertEqual(state.deliveredHz, state.requestedHz)
    XCTAssertNotNil(table.firstIndex { $0.hz == state.deliveredHz })
    let residency = try XCTUnwrap(machine.operatingPointResidency(cluster: 0))
    let ended = machine.counter()
    XCTAssertLessThanOrEqual(residency.reduce(0, +), ended - began)
    XCTAssertGreaterThan(residency.reduce(0, +), 0)
  }
}
