import TarwinDeviceKit
import XCTest

final class DeviceKitHealthTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  private func scheduler(interval: UInt64 = 2_000, startedAt: UInt64 = 1_000)
    -> HealthPingScheduler
  {
    HealthPingScheduler(intervalMilliseconds: interval, startedAt: startedAt)
  }

  private func runningSupervisor(_ node: UInt64) -> NodeSupervisor {
    let match = MatchCandidate(
      package: "driver", driver: "driver",
      dictionary: MatchDictionary(forms: [("pci.class", .scalar(.u64(3)))], score: 100)!,
      driverAPI: DriverAPIVersion(year: 26, month: 11)!)
    var supervisor = NodeSupervisor(
      node: node, stableID: StableNodeID(high: 1, low: node), candidates: [match])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    return supervisor
  }

  func testFirstPingFollowsTheFamilyInterval() {
    var health = scheduler()
    XCTAssertEqual(health.evaluate(at: 2_999), [])
    XCTAssertEqual(health.evaluate(at: 3_000), [.sendPing(generation: 1)])
    XCTAssertEqual(health.outstandingGeneration, 1)
    XCTAssertEqual(health.outstandingDeadline, 5_000)
    XCTAssertEqual(health.evaluate(at: 3_001), [])
  }

  func testTimelyExactGenerationAnswerSatisfiesPing() {
    var health = scheduler()
    XCTAssertEqual(health.evaluate(at: 3_000), [.sendPing(generation: 1)])
    XCTAssertTrue(health.answer(generation: 1, at: 4_999))
    XCTAssertEqual(health.consecutiveMisses, 0)
    XCTAssertNil(health.outstandingGeneration)
    // A duplicate answer is not evidence and does not alter the schedule.
    XCTAssertFalse(health.answer(generation: 1, at: 4_999))
    XCTAssertEqual(health.evaluate(at: 5_000), [.sendPing(generation: 2)])
  }

  func testAnswerAtDeadlineIsLateAndDoesNotCancelExpiry() {
    var health = scheduler()
    XCTAssertEqual(health.evaluate(at: 3_000), [.sendPing(generation: 1)])
    XCTAssertFalse(health.answer(generation: 1, at: 5_000))
    XCTAssertEqual(health.evaluate(at: 5_000), [.sendPing(generation: 2)])
    XCTAssertEqual(health.consecutiveMisses, 1)
    XCTAssertFalse(health.answer(generation: 1, at: 5_001))
    XCTAssertEqual(health.consecutiveMisses, 1)
  }

  func testOneMissThenTimelyAnswerBreaksTheStreak() {
    var health = scheduler()
    XCTAssertEqual(health.evaluate(at: 3_000), [.sendPing(generation: 1)])
    XCTAssertEqual(health.evaluate(at: 5_000), [.sendPing(generation: 2)])
    XCTAssertEqual(health.consecutiveMisses, 1)
    XCTAssertFalse(health.answer(generation: 99, at: 5_100))
    XCTAssertTrue(health.answer(generation: 2, at: 6_999))
    XCTAssertEqual(health.consecutiveMisses, 0)
    XCTAssertEqual(health.evaluate(at: 7_000), [.sendPing(generation: 3)])
  }

  func testTwoConsecutiveExpiredPingsDeclareHungExactlyOnce() {
    var health = scheduler()
    XCTAssertEqual(health.evaluate(at: 3_000), [.sendPing(generation: 1)])
    XCTAssertEqual(health.evaluate(at: 5_000), [.sendPing(generation: 2)])
    XCTAssertEqual(health.evaluate(at: 7_000), [.declareHung])
    XCTAssertTrue(health.hung)
    XCTAssertEqual(health.consecutiveMisses, 2)
    XCTAssertNil(health.outstandingGeneration)
    XCTAssertEqual(health.evaluate(at: 9_000), [])
    XCTAssertFalse(health.answer(generation: 2, at: 9_000))
  }

  func testDelayedManagerTimerCountsOnlyPingsActuallySent() {
    var health = scheduler()
    XCTAssertEqual(health.evaluate(at: 3_000), [.sendPing(generation: 1)])
    // The shell failed to evaluate for several intervals. There was still
    // only one outstanding ping, so this is one miss, not retroactive pings.
    XCTAssertEqual(health.evaluate(at: 20_000), [.sendPing(generation: 2)])
    XCTAssertEqual(health.consecutiveMisses, 1)
    XCTAssertEqual(health.outstandingDeadline, 22_000)
  }

  func testFastFamilyPolicyUsesHalfSecondSchedule() {
    var health = HealthPolicy(families: ["Input"]).scheduler(startedAt: 10_000)
    XCTAssertEqual(health.evaluate(at: 10_499), [])
    XCTAssertEqual(health.evaluate(at: 10_500), [.sendPing(generation: 1)])
  }

  func testHungDetectionEntersTheNodeRestartPath() {
    let match = MatchCandidate(
      package: "driver", driver: "driver",
      dictionary: MatchDictionary(forms: [("pci.class", .scalar(.u64(3)))], score: 100)!,
      driverAPI: DriverAPIVersion(year: 26, month: 11)!)
    var node = NodeSupervisor(
      node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [match])
    _ = node.candidateAvailable()
    _ = node.probeAccepted()
    _ = node.started()
    var health = scheduler()
    var outcome = evaluateDriverHealth(&health, node: &node, at: 3_000)
    XCTAssertEqual(outcome.pingGeneration, 1)
    XCTAssertEqual(outcome.supervisorActions, [])
    outcome = evaluateDriverHealth(&health, node: &node, at: 5_000)
    XCTAssertEqual(outcome.pingGeneration, 2)
    XCTAssertEqual(outcome.supervisorActions, [])
    outcome = evaluateDriverHealth(&health, node: &node, at: 7_000)
    XCTAssertNil(outcome.pingGeneration)
    XCTAssertEqual(node.state, .restarting)
    XCTAssertTrue(outcome.supervisorActions.contains(.killDriver))
    XCTAssertTrue(outcome.supervisorActions.contains(.scheduleRestart(afterMilliseconds: 0)))
  }

  func testSharedProcessHangRestartsEveryMemberInDeterministicOrder() {
    let identity = DriverIdentity(package: "driver", driver: "driver")
    let process = DriverProcessKey.shared(identity)
    var registry = DriverProcessRegistry()
    XCTAssertNotNil(registry.bind(identity, node: 2, model: .shared))
    XCTAssertNotNil(registry.bind(identity, node: 1, model: .shared))
    XCTAssertNotNil(registry.bind(identity, node: 3, model: .shared))
    var supervisors: [UInt64: NodeSupervisor] = [
      1: runningSupervisor(1), 2: runningSupervisor(2), 3: runningSupervisor(3),
    ]
    var health = scheduler()
    var outcome = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 3_000)
    XCTAssertEqual(outcome.pingGeneration, 1)
    XCTAssertEqual(outcome.nodeActions, [])
    outcome = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 5_000)
    XCTAssertEqual(outcome.pingGeneration, 2)
    outcome = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 7_000)
    XCTAssertNil(outcome.pingGeneration)
    XCTAssertEqual(outcome.nodeActions.map(\.node), [1, 2, 3])
    XCTAssertEqual(outcome.missingSupervisors, [])
    for entry in outcome.nodeActions {
      XCTAssertEqual(supervisors[entry.node]?.state, .restarting)
      XCTAssertTrue(entry.actions.contains(.killDriver))
      XCTAssertTrue(entry.actions.contains(.scheduleRestart(afterMilliseconds: 0)))
    }
  }

  func testSharedProcessFanoutReportsMissingSupervisorBookkeeping() {
    let identity = DriverIdentity(package: "driver", driver: "driver")
    let process = DriverProcessKey.shared(identity)
    var registry = DriverProcessRegistry()
    XCTAssertNotNil(registry.bind(identity, node: 1, model: .shared))
    XCTAssertNotNil(registry.bind(identity, node: 2, model: .shared))
    var supervisors: [UInt64: NodeSupervisor] = [1: runningSupervisor(1)]
    var health = scheduler()
    _ = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 3_000)
    _ = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 5_000)
    let outcome = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 7_000)
    XCTAssertEqual(outcome.nodeActions.map(\.node), [1])
    XCTAssertEqual(outcome.missingSupervisors, [2])
  }

  /// Shared-process worst case: one process serves the hardware-scale node
  /// population, so one hang necessarily fans out to every member. The cost
  /// is linear in affected nodes and does not scan unrelated processes.
  func testSharedProcessHangFanoutBenchmarkAtRegistryScale() {
    let identity = DriverIdentity(package: "driver", driver: "driver")
    let process = DriverProcessKey.shared(identity)
    var registry = DriverProcessRegistry()
    var supervisors: [UInt64: NodeSupervisor] = [:]
    for node in UInt64(1)...4_096 {
      XCTAssertNotNil(registry.bind(identity, node: node, model: .shared))
      supervisors[node] = runningSupervisor(node)
    }
    var health = scheduler()
    _ = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 3_000)
    _ = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 5_000)
    let start = Self.nanoseconds()
    let outcome = evaluateDriverProcessHealth(
      &health, process: process, processes: registry, nodes: &supervisors, at: 7_000)
    let elapsed = Self.nanoseconds() - start
    print("shared-process health fanout benchmark: \(elapsed) ns for 4,096 nodes")
    XCTAssertEqual(outcome.nodeActions.count, 4_096)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  /// Registry-scale shape: one scheduler per maximum-scale node. Evaluating
  /// one timer round is linear in live driver instances and constant per
  /// instance; there is no registry scan or allocation growth with history.
  func testHealthEvaluationBenchmarkAtRegistryScale() {
    var schedulers = (0..<4_096).map { _ in
      HealthPingScheduler(intervalMilliseconds: 2_000, startedAt: 1_000)
    }
    var sent = 0
    let start = Self.nanoseconds()
    for index in schedulers.indices {
      sent += schedulers[index].evaluate(at: 3_000).count
    }
    let elapsed = Self.nanoseconds() - start
    print("health scheduler benchmark: \(elapsed) ns for \(schedulers.count) nodes")
    XCTAssertEqual(sent, schedulers.count)
    XCTAssertLessThan(elapsed, 200_000_000)
  }
}
