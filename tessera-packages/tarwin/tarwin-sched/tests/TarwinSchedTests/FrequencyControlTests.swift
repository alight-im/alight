import TarwinSched
import XCTest

/// Frequency hardware that records what it was asked and applies a request
/// one transition latency later, or refuses.
private struct RecordingHardware: SchedulerFrequencyHardware {
  var latency: UInt64 = 0
  var refuses = false
  var requests: [(cluster: UInt32, hz: UInt64, now: UInt64)] = []

  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    guard !refuses else { return nil }
    requests.append((cluster, hz, now))
    return now + latency
  }
}

final class FrequencyControlTests: XCTestCase {
  private let points = [
    FrequencyPoint(hz: 100, capacity: 300_000_000, energy: 1),
    FrequencyPoint(hz: 200, capacity: 600_000_000, energy: 2),
    FrequencyPoint(hz: 300, capacity: 1_000_000_000, energy: 3),
  ]

  private func noBoost() throws -> FrequencyBoostPolicy {
    try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
  }

  /// Two CPUs of one cluster, each with a thread that can run.
  private func fixture() -> SMPFixture {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10), SMPTopology(cluster: 0, energy: 10),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.normal))
    return fixture
  }

  private func pass(
    _ fixture: SMPFixture, now: UInt64, samples: inout [SchedulerCPUUtilizationSample?],
    ceiling: UInt64 = .max, table: [FrequencyPoint]? = nil,
    control: inout ClusterFrequencyControl, hardware: inout RecordingHardware
  ) throws -> ClusterFrequencyStep {
    let policy = try noBoost()
    return samples.withUnsafeMutableBufferPointer { samples in
      (table ?? points).withUnsafeBufferPointer { points in
        fixture.withCoordinator { coordinator in
          coordinator.runClusterFrequencyPass(
            cluster: 0, now: now, utilizationSamples: samples, workIntervalPpb: 0,
            points: points, thermalCeilingHz: ceiling, boostPolicy: policy,
            control: &control, hardware: &hardware)
        }
      }
    }
  }

  func testABusyClusterIsAskedForMoreAndAnIdleOneForLess() throws {
    let fixture = fixture()
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
    var control = ClusterFrequencyControl()
    var hardware = RecordingHardware(latency: 7)
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))

    // Both CPUs ran the whole window: the cluster needs its full capacity.
    let busy = try pass(fixture, now: 1_000, samples: &samples, control: &control, hardware: &hardware)
    XCTAssertEqual(busy.outcome, .requested(effectiveAt: 1_007))
    XCTAssertEqual(busy.point, 2)
    XCTAssertTrue(busy.selected)
    XCTAssertFalse(busy.ceilingUnmet)
    XCTAssertEqual(hardware.requests.count, 1)
    XCTAssertEqual(hardware.requests[0].cluster, 0)
    XCTAssertEqual(hardware.requests[0].hz, 300)
    XCTAssertEqual(hardware.requests[0].now, 1_000)
    XCTAssertEqual(control.requestedPoint, 2)
    XCTAssertEqual(control.effectiveAt, 1_007)

    // Still busy: the selection is the one already asked for, and the
    // hardware is left alone.
    let still = try pass(fixture, now: 2_000, samples: &samples, control: &control, hardware: &hardware)
    XCTAssertEqual(still.outcome, .held)
    XCTAssertEqual(still.point, 2)
    XCTAssertEqual(hardware.requests.count, 1)

    // Idle from here on: utilization decays and the cluster is brought
    // down to its slowest point, never asked twice for the same point.
    XCTAssertEqual(fixture.heart(0).pointee.blockRunning(now: 2_000), .enteredIdle(from: 1))
    XCTAssertEqual(fixture.heart(1).pointee.blockRunning(now: 2_000), .enteredIdle(from: 2))
    var now: UInt64 = 2_000
    for _ in 0..<64 where control.requestedPoint != 0 {
      now += 1_000
      _ = try pass(fixture, now: now, samples: &samples, control: &control, hardware: &hardware)
    }
    XCTAssertEqual(control.requestedPoint, 0)
    XCTAssertEqual(hardware.requests.last?.hz, 100)
    for index in 1..<hardware.requests.count {
      XCTAssertNotEqual(hardware.requests[index].hz, hardware.requests[index - 1].hz)
      XCTAssertLessThan(hardware.requests[index].hz, hardware.requests[index - 1].hz)
    }
    XCTAssertEqual(control.acceptedRequests, UInt64(hardware.requests.count))
    XCTAssertEqual(control.refusedRequests, 0)
  }

  func testARefusedRequestIsAskedAgain() throws {
    let fixture = fixture()
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
    var control = ClusterFrequencyControl()
    var hardware = RecordingHardware(refuses: true)
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))

    let refused = try pass(fixture, now: 1_000, samples: &samples, control: &control, hardware: &hardware)
    XCTAssertEqual(refused.outcome, .refused)
    XCTAssertEqual(refused.point, 2)
    XCTAssertNil(control.requestedPoint)
    XCTAssertEqual(control.refusedRequests, 1)
    // The governor kept its selection all the same.
    XCTAssertEqual(control.governor.selectedPoint, 2)

    hardware.refuses = false
    let again = try pass(fixture, now: 2_000, samples: &samples, control: &control, hardware: &hardware)
    XCTAssertEqual(again.outcome, .requested(effectiveAt: 2_000))
    XCTAssertEqual(control.requestedPoint, 2)
    XCTAssertEqual(hardware.requests.count, 1)
    XCTAssertEqual(hardware.requests[0].hz, 300)
  }

  func testTheThermalCeilingCapsTheRequest() throws {
    let fixture = fixture()
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
    var control = ClusterFrequencyControl()
    var hardware = RecordingHardware()
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(
      try pass(fixture, now: 1_000, samples: &samples, control: &control, hardware: &hardware).point, 2)

    // The same load under a ceiling between two points.
    let capped = try pass(
      fixture, now: 2_000, samples: &samples, ceiling: 250, control: &control, hardware: &hardware)
    XCTAssertEqual(capped.outcome, .requested(effectiveAt: 2_000))
    XCTAssertEqual(capped.point, 1)
    XCTAssertTrue(capped.selected)
    XCTAssertEqual(hardware.requests.last?.hz, 200)

    // The ceiling lifted: the load is served in full again.
    XCTAssertEqual(
      try pass(fixture, now: 3_000, samples: &samples, control: &control, hardware: &hardware).point, 2)
    XCTAssertEqual(hardware.requests.last?.hz, 300)
  }

  func testTheCeilingHoldsWhenTheGovernorHasNoSelection() throws {
    let fixture = fixture()
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
    var control = ClusterFrequencyControl()
    var hardware = RecordingHardware()
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(
      try pass(fixture, now: 1_000, samples: &samples, control: &control, hardware: &hardware).point, 2)
    let history = control.governor

    // A sample buffer of the wrong size is refused evidence: the governor
    // selects nothing. Under the ceiling the cluster simply stays.
    var wrong = [SchedulerCPUUtilizationSample?](repeating: nil, count: 1)
    let stays = try pass(fixture, now: 2_000, samples: &wrong, control: &control, hardware: &hardware)
    XCTAssertEqual(stays.outcome, .held)
    XCTAssertEqual(stays.point, 2)
    XCTAssertFalse(stays.selected)
    XCTAssertEqual(hardware.requests.count, 1)

    // With the ceiling now below what the cluster runs at, it is brought
    // under the ceiling even though nothing could be measured.
    let lowered = try pass(
      fixture, now: 3_000, samples: &wrong, ceiling: 250, control: &control, hardware: &hardware)
    XCTAssertEqual(lowered.outcome, .requested(effectiveAt: 3_000))
    XCTAssertEqual(lowered.point, 1)
    XCTAssertFalse(lowered.selected)
    XCTAssertFalse(lowered.ceilingUnmet)
    XCTAssertEqual(hardware.requests.last?.hz, 200)
    XCTAssertEqual(control.governor, history, "a refused window leaves the load history alone")

    // A ceiling under every point: the slowest point is all the hardware
    // can do, and the pass says the cap is not met.
    let floor = try pass(
      fixture, now: 4_000, samples: &samples, ceiling: 50, control: &control, hardware: &hardware)
    XCTAssertEqual(floor.outcome, .requested(effectiveAt: 4_000))
    XCTAssertEqual(floor.point, 0)
    XCTAssertFalse(floor.selected)
    XCTAssertTrue(floor.ceilingUnmet)
    XCTAssertEqual(hardware.requests.last?.hz, 100)
    let held = try pass(
      fixture, now: 5_000, samples: &samples, ceiling: 50, control: &control, hardware: &hardware)
    XCTAssertEqual(held.outcome, .held)
    XCTAssertTrue(held.ceilingUnmet)
    XCTAssertEqual(hardware.requests.count, 3)
  }

  func testATableWithNoUsablePointAsksForNothing() throws {
    let fixture = fixture()
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
    var control = ClusterFrequencyControl()
    var hardware = RecordingHardware()
    for table in [[], [FrequencyPoint(hz: 0, capacity: 1, energy: 1)], [FrequencyPoint(hz: 9, capacity: 0, energy: 1)]] {
      let step = try pass(
        fixture, now: 1_000, samples: &samples, table: table, control: &control, hardware: &hardware)
      XCTAssertEqual(step.outcome, .noPoint)
      XCTAssertNil(step.point)
    }
    XCTAssertTrue(hardware.requests.isEmpty)
    XCTAssertNil(control.requestedPoint)
  }

  /// Mean cost of one frequency pass over a four-CPU cluster whose load
  /// alternates, so every pass measures, selects and asks the hardware.
  private func passCost(cpus cpuCount: Int) throws -> Double {
    let fixture = SMPFixture((0..<cpuCount).map { SMPTopology(cluster: UInt32($0 / 4), energy: 1) })
    let policy = try noBoost()
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: cpuCount)
    var control = ClusterFrequencyControl()
    var hardware = CountingHardware()
    let rounds = 200
    var best = Double.infinity
    for cpu in 0..<4 {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(cpu + 1), qos: SchedClass.normal))
    }
    var now: UInt64 = 0
    samples.withUnsafeMutableBufferPointer { samples in
      points.withUnsafeBufferPointer { points in
        fixture.withCoordinator { coordinator in
          for _ in 0..<30 {
            let clock = ContinuousClock()
            var spent = Duration.zero
            for round in 0..<rounds {
              // Outside the timed part: run or block the cluster's threads.
              for cpu in 0..<4 {
                if round % 16 < 8 {
                  _ = fixture.heart(cpu).pointee.wake(UInt64(cpu + 1), now: now)
                } else if fixture.heart(cpu).pointee.running != 0 {
                  _ = fixture.heart(cpu).pointee.blockRunning(now: now)
                }
              }
              now += 1_000_000
              let start = clock.now
              let step = coordinator.runClusterFrequencyPass(
                cluster: 0, now: now, utilizationSamples: samples, workIntervalPpb: 0,
                points: points, thermalCeilingHz: .max, boostPolicy: policy,
                control: &control, hardware: &hardware)
              spent += clock.now - start
              XCTAssertTrue(step.selected)
            }
            best = min(
              best,
              (Double(spent.components.seconds) * 1e9 + Double(spent.components.attoseconds) / 1e9)
                / Double(rounds))
          }
        }
      }
    }
    XCTAssertGreaterThan(hardware.requests, 0, "the load changed, so the hardware was asked")
    return best
  }

  func testPassCostIsIndependentOfCPUCount() throws {
    let small = try passCost(cpus: 16)
    let large = try passCost(cpus: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs)
    print("frequency pass of a 4-CPU cluster: \(small) ns at 16 CPUs, \(large) ns at 4096")
    XCTAssertLessThan(large, small * 4 + 1_000)
  }
}

private struct CountingHardware: SchedulerFrequencyHardware {
  var requests = 0
  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    requests += 1
    return now
  }
}
