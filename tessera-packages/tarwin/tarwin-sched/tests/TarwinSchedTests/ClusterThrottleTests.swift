import TarwinSched
import XCTest

/// Thermal class caps given to a whole cluster (section 26.4 rule 1): every
/// CPU of the cluster enforces them, no other CPU does.
final class ClusterThrottleTests: XCTestCase {
  /// Two clusters of `perCluster` CPUs, each CPU running one Background
  /// thread. The Background thread of a CPU
  /// is `cpu + 1`.
  private func loaded(perCluster: Int) -> SMPFixture {
    let fixture = SMPFixture(
      (0..<perCluster * 2).map { SMPTopology(cluster: UInt32($0 / perCluster), energy: 1) })
    for cpu in 0..<fixture.count {
      let background = UInt64(cpu + 1)
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: background, qos: SchedClass.background))
      XCTAssertEqual(fixture.heart(cpu).pointee.wake(background, now: 0), .leftIdle(to: background))
    }
    return fixture
  }

  /// States `policy` to `cluster` and has every CPU that was named take its
  /// reschedule interrupt; what each did, by CPU.
  private func throttle(
    _ fixture: SMPFixture, _ coordinator: borrowing SchedulerSMPCoordinator<SMPMachine>,
    cluster: UInt32, policy: ThermalThrottlePolicy?, now: UInt64
  ) -> (step: SchedulerClusterThrottleStep?, did: [Int: SchedulerSwitch]) {
    var named: [Int] = []
    let step = coordinator.applyThermalThrottle(cluster: cluster, policy: policy, now: now) {
      named.append($0)
    }
    var did: [Int: SchedulerSwitch] = [:]
    for cpu in named { did[cpu] = fixture.heart(cpu).pointee.dispatch(now: now) }
    return (step, did)
  }

  func testEveryCPUOfTheClusterStopsItsRestrictedClassAndNoOtherCPUDoes() {
    let fixture = loaded(perCluster: 3)
    let stop = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 0)
    fixture.withCoordinator { coordinator in
      let stopped = throttle(fixture, coordinator, cluster: 1, policy: stop, now: 10)
      XCTAssertEqual(stopped.step, SchedulerClusterThrottleStep(applied: 3, refused: 0))
      XCTAssertEqual(stopped.step?.complete, true)
      XCTAssertEqual(
        stopped.did,
        [3: .enteredIdle(from: 4), 4: .enteredIdle(from: 5), 5: .enteredIdle(from: 6)])
      XCTAssertEqual(coordinator.thermalThrottle(cluster: 1), stop)
      XCTAssertNil(coordinator.thermalThrottle(cluster: 0))
      for cpu in 0..<3 { XCTAssertEqual(fixture.heart(cpu).pointee.running, UInt64(cpu + 1)) }
      for cpu in 3..<6 {
        // The window's renewal does not bring the class back.
        XCTAssertEqual(fixture.heart(cpu).pointee.dispatch(now: 5_000), .remainedIdle)
      }

      // The same caps again name no CPU.
      let again = throttle(fixture, coordinator, cluster: 1, policy: stop, now: 5_010)
      XCTAssertEqual(again.step, SchedulerClusterThrottleStep(applied: 3, refused: 0))
      XCTAssertTrue(again.did.isEmpty)

      // Lifting them runs the class again on every CPU of the cluster.
      let lifted = throttle(fixture, coordinator, cluster: 1, policy: nil, now: 5_020)
      XCTAssertEqual(lifted.step, SchedulerClusterThrottleStep(applied: 3, refused: 0))
      XCTAssertEqual(lifted.did, [3: .leftIdle(to: 4), 4: .leftIdle(to: 5), 5: .leftIdle(to: 6)])
      XCTAssertNil(coordinator.thermalThrottle(cluster: 1))
    }
  }

  func testAnUnprotectedClassBehindARestrictedOneRunsAtOnce() {
    let fixture = loaded(perCluster: 2)
    // A UserInitiated thread runs ahead of Background on CPU 3; capped to
    // nothing, it gives the CPU to the Background thread, which is not.
    XCTAssertTrue(fixture.heart(3).pointee.create(id: 88, qos: SchedClass.initiated))
    XCTAssertEqual(fixture.heart(3).pointee.wake(88, now: 0), .switched(from: 4, to: 88))
    fixture.withCoordinator { coordinator in
      let policy = ThermalThrottlePolicy(windowNS: 1_000, initiatedCapPpb: 0)
      let result = throttle(fixture, coordinator, cluster: 1, policy: policy, now: 10)
      XCTAssertEqual(result.step?.complete, true)
      XCTAssertEqual(result.did, [2: .unchanged(thread: 3), 3: .switched(from: 88, to: 4)])
    }
  }

  func testAnUnknownClusterOrInvalidCapsChangeNothing() {
    let fixture = loaded(perCluster: 2)
    fixture.withCoordinator { coordinator in
      let stop = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 0)
      XCTAssertNil(throttle(fixture, coordinator, cluster: 2, policy: stop, now: 10).step)
      XCTAssertNil(throttle(fixture, coordinator, cluster: .max, policy: stop, now: 10).step)
      for invalid in [
        ThermalThrottlePolicy(windowNS: 0, backgroundCapPpb: 0),
        ThermalThrottlePolicy(windowNS: 1_000, utilityCapPpb: 1_000_000_001),
      ] {
        let result = throttle(fixture, coordinator, cluster: 0, policy: invalid, now: 10)
        XCTAssertNil(result.step)
        XCTAssertTrue(result.did.isEmpty)
      }
      for cpu in 0..<4 {
        XCTAssertEqual(fixture.heart(cpu).pointee.dispatch(now: 20), .unchanged(thread: UInt64(cpu + 1)))
      }
    }
  }

  /// A queue whose time is ahead of the pass refuses and is counted; the
  /// others take the caps, and the next pass completes the cluster.
  func testAQueueAheadOfThePassIsCountedAndTakesTheCapsOnTheNext() {
    let fixture = loaded(perCluster: 2)
    XCTAssertEqual(fixture.heart(1).pointee.dispatch(now: 50), .unchanged(thread: 2))
    let stop = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 0)
    fixture.withCoordinator { coordinator in
      let first = throttle(fixture, coordinator, cluster: 0, policy: stop, now: 10)
      XCTAssertEqual(first.step, SchedulerClusterThrottleStep(applied: 1, refused: 1))
      XCTAssertEqual(first.step?.complete, false)
      XCTAssertEqual(first.did, [0: .enteredIdle(from: 1)])
      XCTAssertEqual(fixture.heart(1).pointee.running, 2)
      let second = throttle(fixture, coordinator, cluster: 0, policy: stop, now: 60)
      XCTAssertEqual(second.step?.complete, true)
      XCTAssertEqual(second.did, [1: .enteredIdle(from: 2)])
    }
  }

  /// A CPU inside a kernel floating-point bracket takes the caps and stops
  /// the class when the bracket ends.
  func testACPUInsideAFloatingPointBracketTakesTheCaps() {
    let fixture = loaded(perCluster: 2)
    XCTAssertTrue(fixture.heart(0).pointee.enterKernelFloatingPoint())
    let stop = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 0)
    fixture.withCoordinator { coordinator in
      let result = throttle(fixture, coordinator, cluster: 0, policy: stop, now: 10)
      XCTAssertEqual(result.step?.complete, true)
      XCTAssertEqual(result.did, [0: .unchanged(thread: 1), 1: .enteredIdle(from: 2)])
    }
    XCTAssertEqual(
      fixture.heart(0).pointee.leaveKernelFloatingPoint(now: 20),
      .completed(.enteredIdle(from: 1)))
  }

  /// Mean cost of stating two alternating sets of caps to one eight-CPU
  /// cluster of a machine of `cpus` CPUs, each CPU of the cluster holding
  /// `threads` ready Background threads.
  private func throttleCost(cpus cpuCount: Int, threads: Int) -> Double {
    let fixture = SMPFixture((0..<cpuCount).map { SMPTopology(cluster: UInt32($0 / 8), energy: 1) })
    let cluster = UInt32((cpuCount - 1) / 8)
    var id: UInt64 = 1
    for cpu in (cpuCount - 8)..<cpuCount {
      for _ in 0..<threads {
        XCTAssertTrue(fixture.heart(cpu).pointee.create(id: id, qos: SchedClass.background))
        XCTAssertNotNil(fixture.heart(cpu).pointee.wake(id, now: 0))
        id += 1
      }
    }
    let policies = [
      ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 0),
      ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 500_000_000),
    ]
    let rounds = 200
    var best = Double.infinity
    fixture.withCoordinator { coordinator in
      var now: UInt64 = 1
      for _ in 0..<30 {
        let clock = ContinuousClock()
        let start = clock.now
        for round in 0..<rounds {
          now += 1
          var named = 0
          guard
            let step = coordinator.applyThermalThrottle(
              cluster: cluster, policy: policies[round & 1], now: now, reschedule: { _ in
                named += 1
              }),
            step.complete, named == 8
          else { return XCTFail("throttle refused") }
        }
        let elapsed = clock.now - start
        best = min(
          best,
          (Double(elapsed.components.seconds) * 1e9
            + Double(elapsed.components.attoseconds) / 1e9) / Double(rounds))
      }
    }
    return best
  }

  func testThrottleCostIsIndependentOfOtherClustersAndOfQueueLength() {
    let small = throttleCost(cpus: 16, threads: 2)
    let large = throttleCost(cpus: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs, threads: 2)
    let long = throttleCost(cpus: 16, threads: 60)
    print(
      "class caps to an 8-CPU cluster: \(small) ns at 16 CPUs, \(large) ns at 4096, "
        + "\(long) ns with 60 threads a queue")
    XCTAssertLessThan(large, small * 4 + 2_000)
    XCTAssertLessThan(long, small * 4 + 2_000)
  }
}
