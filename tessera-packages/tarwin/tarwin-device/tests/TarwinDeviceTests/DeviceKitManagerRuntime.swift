import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Tests for the manager lifecycle runtime: composition of matching policy,
/// supervision, process membership, health evidence and exact restart-timer
/// ownership across nodes.
final class DeviceKitManagerRuntimeTests: XCTestCase {
  private func candidate(
    _ package: String, _ driver: String, score: UInt16 = 100, vendor: Bool = true
  ) -> MatchCandidate {
    var forms: [(key: String, form: MatchForm)] = [("pci.class", .scalar(.u64(3)))]
    if vendor { forms.append(("pci.vendor", .scalar(.u64(0x1234)))) }
    return MatchCandidate(
      package: package, driver: driver,
      dictionary: MatchDictionary(forms: forms, score: score)!,
      driverAPI: DriverAPICatalog.firstVersion)
  }

  private func stable(_ low: UInt64) -> StableNodeID {
    StableNodeID(high: 0, low: low)
  }

  private func identity(_ package: String = "pkg", _ driver: String = "drv") -> DriverIdentity {
    DriverIdentity(package: package, driver: driver)
  }

  /// Start a node end to end: discovery, probe accepted, start succeeded.
  private func startNode(
    _ runtime: inout DeviceKitManagerRuntime, _ node: UInt64,
    instance: UInt64, model: DriverProcessModel = .perDevice,
    families: [String] = ["Block"], at now: UInt64 = 1_000
  ) {
    _ = runtime.nodeDiscovered(
      node: node, stableID: stable(node), candidates: [candidate("pkg", "drv")],
      overrides: [], at: now)
    _ = runtime.probeAccepted(node, at: now)
    _ = runtime.driverStarted(
      node: node, identity: identity(), model: model, instance: instance,
      families: families, at: now)
  }

  func testDiscoveryProbesBestCandidateWithOverridesApplied() {
    var runtime = DeviceKitManagerRuntime()
    let generic = candidate("gen", "classdrv", score: 900, vendor: false)
    let vendorCandidate = candidate("ven", "vendordrv", score: 100, vendor: true)
    // Ranked with the vendor driver first; prefer-generic reverses the
    // vendor advantage within the same specificity (section 6.5).
    let decision = runtime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [vendorCandidate, generic],
      overrides: [.preferGeneric], at: 100)
    XCTAssertEqual(
      decision.nodeActions.map(\.action),
      [.probe(package: "gen", driver: "classdrv")])
    XCTAssertEqual(runtime.state(of: 1), .matching)
    // An exclusion removes the candidate entirely; a pin selects exactly
    // the pinned driver.
    var second = DeviceKitManagerRuntime()
    let pinned = second.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [vendorCandidate, generic],
      overrides: [.pin(package: "ven", driver: "vendordrv")], at: 100)
    XCTAssertEqual(
      pinned.nodeActions.map(\.action), [.probe(package: "ven", driver: "vendordrv")])
  }

  func testRepeatedDiscoveryIsInert() {
    var runtime = DeviceKitManagerRuntime()
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [candidate("pkg", "drv")], overrides: [], at: 1)
    let decision = runtime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [candidate("other", "drv")], overrides: [], at: 2)
    XCTAssertTrue(decision.isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .matching)
  }

  func testStartBindsProcessAndBeginsHealthEvidence() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    XCTAssertEqual(runtime.state(of: 1), .running)
    XCTAssertEqual(
      runtime.process(for: 1), .perDevice(identity(), node: 1))
    // The first ping is due one family interval after the start (2,000 ms
    // for a block driver), not at launch.
    let early = runtime.evaluateHealth(.perDevice(identity(), node: 1), at: 1_000 + 1_999)
    XCTAssertTrue(early.isEmpty)
    let due = runtime.evaluateHealth(.perDevice(identity(), node: 1), at: 1_000 + 2_000)
    XCTAssertEqual(due.pings.count, 1)
    XCTAssertEqual(due.pings.first?.generation, 1)
  }

  func testHealthAnswerMustMatchExactGeneration() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    // A wrong generation is not health evidence: the ping still expires.
    runtime.healthAnswered(process, generation: 99, at: 3_100)
    let expired = runtime.evaluateHealth(process, at: 3_000 + 2_000)
    XCTAssertTrue(expired.pings.contains { $0.generation == 2 })
    // The exact generation in time is evidence and clears the streak.
    runtime.healthAnswered(process, generation: 2, at: 5_100)
    let after = runtime.evaluateHealth(process, at: 5_100 + 2_000)
    XCTAssertFalse(after.nodeActions.contains { $0.action == .killDriver })
  }

  func testTwoMissedPingsDeclareHungAndArmExactRestartTimer() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)  // ping 1 at 3000, expires 5000
    let second = runtime.evaluateHealth(process, at: 5_000)  // miss 1, ping 2
    XCTAssertTrue(second.nodeActions.isEmpty)
    let hung = runtime.evaluateHealth(process, at: 7_000)  // miss 2: hung
    XCTAssertEqual(runtime.state(of: 1), .restarting)
    XCTAssertEqual(
      hung.nodeActions.map(\.action),
      [.killDriver, .scheduleRestart(afterMilliseconds: 0)])
    XCTAssertEqual(hung.restartTimers.count, 1)
    XCTAssertEqual(hung.restartTimers.first?.dueAt, 7_000)
    // The dead instance receives no further pings.
    XCTAssertTrue(runtime.evaluateHealth(process, at: 9_000).isEmpty)
  }

  func testStaleRestartTimerGenerationIsInert() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    _ = runtime.evaluateHealth(process, at: 5_000)
    let hung = runtime.evaluateHealth(process, at: 7_000)
    let generation = try! XCTUnwrap(hung.restartTimers.first?.generation)
    // A fire with the wrong generation launches nothing.
    XCTAssertTrue(runtime.restartTimerFired(1, generation: generation + 1, at: 7_000).isEmpty)
    XCTAssertTrue(runtime.restartTimerFired(1, generation: 0, at: 7_000).isEmpty)
    // The exact fire starts the replacement exactly once.
    let fired = runtime.restartTimerFired(1, generation: generation, at: 7_000)
    XCTAssertEqual(fired.nodeActions.map(\.action), [.start(restartOrdinal: 1)])
    XCTAssertTrue(runtime.restartTimerFired(1, generation: generation, at: 7_001).isEmpty)
  }

  func testRearmRetiresOlderTimerGeneration() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    _ = runtime.evaluateHealth(process, at: 5_000)
    let hung = runtime.evaluateHealth(process, at: 7_000)
    let first = try! XCTUnwrap(hung.restartTimers.first?.generation)
    // The replacement start fails: a newer backoff is armed on the same
    // budget, retiring the older generation.
    _ = runtime.restartTimerFired(1, generation: first, at: 7_000)
    let failed = runtime.restartStartFailed(1, at: 7_100)
    XCTAssertEqual(failed.restartTimers.count, 1)
    XCTAssertEqual(failed.restartTimers.first?.dueAt, 7_100 + 100)
    XCTAssertEqual(runtime.state(of: 1), .restarting)
  }

  func testOrderedKillExitIsNotASecondFailure() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    _ = runtime.evaluateHealth(process, at: 5_000)
    _ = runtime.evaluateHealth(process, at: 7_000)  // hung, kill ordered
    // The exit of the killed instance is the consequence of the order, not
    // another failure consuming the budget.
    let exit = runtime.processExited(process, instance: 7, cause: .crash, at: 7_050)
    XCTAssertTrue(exit.isEmpty)
    XCTAssertNil(runtime.process(for: 1))
    // The restart timer survives the exit and still launches the replacement.
    XCTAssertNotNil(runtime.pendingRestartTimer(for: 1))
  }

  func testCrashExitFansOutToExactlyTheBoundMembers() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    startNode(&runtime, 2, instance: 8)
    let process1 = DriverProcessKey.perDevice(identity(), node: 1)
    let crash = runtime.processExited(process1, instance: 7, cause: .crash, at: 2_000)
    XCTAssertEqual(crash.nodeActions.map(\.node), [1])
    XCTAssertEqual(runtime.state(of: 1), .restarting)
    XCTAssertEqual(runtime.state(of: 2), .running)
    // The surviving node's health evidence continues undisturbed.
    XCTAssertNotNil(runtime.pendingRestartTimer(for: 1))
    XCTAssertNil(runtime.process(for: 1))
    XCTAssertNotNil(runtime.process(for: 2))
  }

  func testSharedProcessCrashRestartsAllMembersInOrder() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 2, instance: 7, model: .shared)
    startNode(&runtime, 1, instance: 7, model: .shared)
    let shared = DriverProcessKey.shared(identity())
    XCTAssertEqual(runtime.members(of: shared), [1, 2])
    let crash = runtime.processExited(shared, instance: 7, cause: .crash, at: 2_000)
    // Fan-out is in ascending node order and covers exactly both members.
    XCTAssertEqual(crash.nodeActions.map(\.node), [1, 1, 2, 2])
    XCTAssertEqual(runtime.state(of: 1), .restarting)
    XCTAssertEqual(runtime.state(of: 2), .restarting)
    XCTAssertEqual(runtime.members(of: shared), [])
  }

  func testOldInstanceExitDoesNotDisturbReplacement() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    _ = runtime.evaluateHealth(process, at: 5_000)
    let hung = runtime.evaluateHealth(process, at: 7_000)
    let generation = try! XCTUnwrap(hung.restartTimers.first?.generation)
    // The kernel admits the replacement before the old instance's exit
    // lands: the exit of instance 7 must not unbind instance 9.
    _ = runtime.restartTimerFired(1, generation: generation, at: 7_000)
    _ = runtime.restartStarted(
      node: 1, identity: identity(), model: .perDevice, instance: 9,
      families: ["Block"], at: 7_100)
    XCTAssertEqual(runtime.state(of: 1), .running)
    let stale = runtime.processExited(process, instance: 7, cause: .crash, at: 7_200)
    XCTAssertTrue(stale.isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .running)
    XCTAssertNotNil(runtime.process(for: 1))
    // The replacement has its own health evidence: a ping comes due one
    // interval after its own start.
    let ping = runtime.evaluateHealth(process, at: 7_100 + 2_000)
    XCTAssertEqual(ping.pings.count, 1)
  }

  func testReplacementBindsFreshInstance() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    _ = runtime.evaluateHealth(process, at: 5_000)
    let hung = runtime.evaluateHealth(process, at: 7_000)
    let generation = try! XCTUnwrap(hung.restartTimers.first?.generation)
    _ = runtime.processExited(process, instance: 7, cause: .crash, at: 7_010)
    _ = runtime.restartTimerFired(1, generation: generation, at: 7_020)
    let started = runtime.restartStarted(
      node: 1, identity: identity(), model: .perDevice, instance: 9,
      families: ["Block"], at: 7_100)
    XCTAssertTrue(started.nodeActions.isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .running)
    XCTAssertEqual(runtime.process(for: 1), process)
    // A successful restart emits the DK-duration log record.
    XCTAssertTrue(runtime.drainLogs().contains {
      if case .restart = $0.payload { return true }
      return false
    })
  }

  func testRemovalRetiresTimerAndForgetsTheNode() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    _ = runtime.evaluateHealth(process, at: 5_000)
    _ = runtime.evaluateHealth(process, at: 7_000)
    XCTAssertNotNil(runtime.pendingRestartTimer(for: 1))
    let removed = runtime.nodeRemoved(1, at: 8_000)
    XCTAssertEqual(removed.nodeActions.map(\.action), [.stopDriver])
    XCTAssertNil(runtime.pendingRestartTimer(for: 1))
    XCTAssertNil(runtime.state(of: 1))
    XCTAssertNil(runtime.process(for: 1))
    // Everything after removal is inert: the timer fire, the ordered stop's
    // exit and any further health evaluation.
    XCTAssertTrue(runtime.restartTimerFired(1, generation: 1, at: 8_001).isEmpty)
    XCTAssertTrue(runtime.processExited(process, instance: 7, cause: .terminated, at: 8_100).isEmpty)
  }

  func testSharedProcessSurvivesSingleNodeRemoval() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7, model: .shared)
    startNode(&runtime, 2, instance: 7, model: .shared)
    let shared = DriverProcessKey.shared(identity())
    _ = runtime.nodeRemoved(1, at: 5_000)
    // The process keeps running for node 2: its health evidence continues.
    let ping = runtime.evaluateHealth(shared, at: 1_000 + 2_000)
    XCTAssertEqual(ping.pings.count, 1)
    XCTAssertEqual(runtime.state(of: 2), .running)
    XCTAssertEqual(runtime.members(of: shared), [2])
    // Removing the last member ends the instance's evidence.
    _ = runtime.nodeRemoved(2, at: 6_000)
    XCTAssertTrue(runtime.evaluateHealth(shared, at: 9_000).isEmpty)
  }

  func testBudgetExhaustionMarksUnavailableAndAdvancesCandidate() {
    var runtime = DeviceKitManagerRuntime()
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stable(1),
      candidates: [candidate("pkg", "drv"), candidate("alt", "altdrv")],
      overrides: [], at: 100)
    _ = runtime.probeAccepted(1, at: 100)
    _ = runtime.driverStarted(
      node: 1, identity: identity(), model: .perDevice, instance: 7,
      families: ["Block"], at: 100)
    let process = DriverProcessKey.perDevice(identity(), node: 1)
    // Five failures inside ten minutes exhaust the section 8.5.4 budget.
    var instance: UInt64 = 7
    var now: UInt64 = 200
    for round in 0..<5 {
      let failure = runtime.processExited(process, instance: instance, cause: .crash, at: now)
      if round < 4 {
        XCTAssertEqual(runtime.state(of: 1), .restarting)
        let timer = try! XCTUnwrap(failure.restartTimers.first)
        now = timer.dueAt
        _ = runtime.restartTimerFired(1, generation: timer.generation, at: now)
        instance &+= 1
        now &+= 10
        _ = runtime.restartStarted(
          node: 1, identity: identity(), model: .perDevice, instance: instance,
          families: ["Block"], at: now)
        XCTAssertEqual(runtime.state(of: 1), .running)
        now &+= 10
      }
    }
    XCTAssertEqual(runtime.state(of: 1), .failed)
    // The next candidate is tried after exhaustion (section 8.5.4).
    let advanced = runtime.advanceFailedNode(1, at: now)
    XCTAssertEqual(
      advanced.nodeActions.map(\.action), [.probe(package: "alt", driver: "altdrv")])
    XCTAssertEqual(runtime.state(of: 1), .matching)
  }

  func testSuspendResumeSerialization() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let suspend = runtime.requestSuspend(1, target: .standby, at: 2_000)
    XCTAssertEqual(suspend.nodeActions.map(\.action), [.suspendDriver(.standby)])
    // A second power mutation cannot overlap the first.
    XCTAssertTrue(runtime.requestSuspend(1, target: .standby, at: 2_001).isEmpty)
    _ = runtime.suspendSucceeded(1, at: 2_100)
    XCTAssertEqual(runtime.state(of: 1), .suspended)
    let resume = runtime.requestResume(1, at: 3_000)
    XCTAssertEqual(resume.nodeActions.map(\.action), [.resumeDriver])
    _ = runtime.resumeSucceeded(1, at: 3_100)
    XCTAssertEqual(runtime.state(of: 1), .running)
  }

  func testProbeDeclineFallsBackToNextCandidate() {
    var runtime = DeviceKitManagerRuntime()
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stable(1),
      candidates: [candidate("pkg", "drv"), candidate("alt", "altdrv")],
      overrides: [], at: 100)
    let declined = runtime.probeDeclined(1, failure: .declined(reason: "not mine"), at: 200)
    XCTAssertEqual(
      declined.nodeActions.map(\.action),
      [.stopDriver, .probe(package: "alt", driver: "altdrv")])
    // Driver-supplied text is bounded before it reaches the log transport.
    var longRuntime = DeviceKitManagerRuntime()
    _ = longRuntime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [candidate("pkg", "drv")], overrides: [], at: 1)
    _ = longRuntime.probeDeclined(
      1, failure: .declined(reason: String(repeating: "x", count: 1_000)), at: 2)
    let logs = longRuntime.drainLogs()
    XCTAssertTrue(logs.contains {
      if case .matchFailure(.probeFailed(_, _, .declined(let reason))) = $0.payload {
        return (reason ?? "").count <= 256
      }
      return false
    })
  }

  func testLogDrainIsBounded() {
    var runtime = DeviceKitManagerRuntime()
    // Overflow is explicit rather than unbounded: discovery of many
    // unmatchable nodes cannot grow the pending buffer without limit.
    for node: UInt64 in 1...400 {
      _ = runtime.nodeDiscovered(
        node: node, stableID: stable(node), candidates: [], overrides: [], at: 1)
    }
    XCTAssertLessThanOrEqual(runtime.drainLogs().count, DeviceKitManagerRuntime.pendingLogLimit)
  }

  func testEventsForUnknownNodesAndProcessesAreInert() {
    var runtime = DeviceKitManagerRuntime()
    XCTAssertTrue(runtime.probeAccepted(99, at: 1).isEmpty)
    XCTAssertTrue(runtime.probeDeclined(99, at: 1).isEmpty)
    XCTAssertTrue(runtime.startFailed(99, at: 1).isEmpty)
    XCTAssertTrue(runtime.restartStartFailed(99, at: 1).isEmpty)
    XCTAssertTrue(runtime.restartTimerFired(99, generation: 1, at: 1).isEmpty)
    XCTAssertTrue(runtime.nodeRemoved(99, at: 1).isEmpty)
    XCTAssertTrue(
      runtime.processExited(
        .perDevice(identity(), node: 99), instance: 1, cause: .crash, at: 1).isEmpty)
    XCTAssertTrue(runtime.evaluateHealth(.shared(identity()), at: 1).isEmpty)
  }

  func testUnmatchedNodeIsReportedOnce() {
    var runtime = DeviceKitManagerRuntime()
    let decision = runtime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [], overrides: [], at: 100)
    XCTAssertTrue(decision.nodeActions.isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .discovered)
    XCTAssertTrue(runtime.drainLogs().contains {
      if case .matchFailure(.noDriver) = $0.payload { return true }
      return false
    })
  }
}

/// The cost of the runtime's hot events must not grow with the number of
/// unrelated supervised devices: health evaluation and process exit touch
/// only the one process's membership.
final class DeviceKitManagerRuntimeBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func candidate() -> MatchCandidate {
    MatchCandidate(
      package: "pkg", driver: "drv",
      dictionary: MatchDictionary(forms: [("pci.class", .scalar(.u64(3)))], score: 100)!,
      driverAPI: DriverAPICatalog.firstVersion)
  }

  private func populatedRuntime(_ count: UInt64) -> DeviceKitManagerRuntime {
    var runtime = DeviceKitManagerRuntime()
    for node: UInt64 in 1...count {
      _ = runtime.nodeDiscovered(
        node: node, stableID: StableNodeID(high: 0, low: node),
        candidates: [candidate()], overrides: [], at: 1)
      _ = runtime.probeAccepted(node, at: 1)
      _ = runtime.driverStarted(
        node: node, identity: DriverIdentity(package: "pkg", driver: "drv"),
        model: .perDevice, instance: node, families: ["Block"], at: 1)
    }
    _ = runtime.drainLogs()
    return runtime
  }

  private func measureHealthEvaluation(population: UInt64, iterations: Int) -> UInt64 {
    var runtime = populatedRuntime(population)
    let process = DriverProcessKey.perDevice(
      DriverIdentity(package: "pkg", driver: "drv"), node: 1)
    var sink = 0
    let start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let decision = runtime.evaluateHealth(process, at: UInt64(iteration) &* 100)
      sink &+= decision.pings.count &+ decision.nodeActions.count
    }
    let elapsed = Self.nanoseconds() &- start
    XCTAssertEqual(sink >= 0, true)
    return elapsed
  }

  func testHealthEvaluationCostDoesNotGrowWithUnrelatedDevices() {
    let iterations = 200
    // Warm up both populations before measuring either.
    _ = measureHealthEvaluation(population: 16, iterations: 20)
    _ = measureHealthEvaluation(population: 4_096, iterations: 20)
    let small = measureHealthEvaluation(population: 16, iterations: iterations)
    let large = measureHealthEvaluation(population: 4_096, iterations: iterations)
    // 256x the devices must not cost meaningfully more per event. The
    // allowance absorbs shared-machine noise while still catching a scan.
    XCTAssertLessThan(large, small &* 4 &+ 2_000_000)
  }
}
