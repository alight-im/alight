import TarwinDeviceKit
import XCTest

private func candidate(
  _ package: String, keys: [(String, MatchForm)], score: UInt16 = 500, month: UInt16 = 11
) -> MatchCandidate {
  MatchCandidate(
    package: package, driver: package, dictionary: MatchDictionary(forms: keys, score: score)!,
    driverAPI: DriverAPIVersion(year: 26, month: month)!)
}

final class OverrideTests: XCTestCase {
  private let vendor = candidate(
    "vendor", keys: [("pci.vendor", .scalar(.u64(1))), ("pci.device", .scalar(.u64(2)))],
    score: 800)
  private let generic = candidate(
    "generic", keys: [("pci.class", .scalar(.u64(3)))], score: 100)

  func testExcludePinAndPreferGeneric() {
    // Exclusion removes exactly the named driver.
    let excluded = applyOverrides(
      [vendor, generic], overrides: [.exclude(package: "vendor", driver: "vendor")])
    XCTAssertEqual(excluded.map(\.package), ["generic"])
    // A pin selects exactly the pinned driver even when it ranks lower.
    let pinned = applyOverrides(
      [vendor, generic], overrides: [.pin(package: "generic", driver: "generic")])
    XCTAssertEqual(pinned.map(\.package), ["generic"])
    // A pin of an uninstalled or excluded driver leaves no fallback: the
    // policy bound the node to that driver, it did not merely prefer it.
    let missing = applyOverrides(
      [vendor], overrides: [.pin(package: "ghost", driver: "ghost")])
    XCTAssertEqual(missing.map(\.package), [])
    // Prefer-generic reverses the vendor advantage, keeping each group's
    // internal ranked order.
    let ranked = rankedCandidates(
      for: ["pci.vendor": .u64(1), "pci.device": .u64(2), "pci.class": .u64(3)],
      among: [generic, vendor], windowEnd: DriverAPIVersion(year: 26, month: 11)!)
    XCTAssertEqual(ranked.map(\.package), ["vendor", "generic"])
    let flipped = applyOverrides(ranked, overrides: [.preferGeneric])
    XCTAssertEqual(flipped.map(\.package), ["generic", "vendor"])
  }
}

final class HealthPolicyTests: XCTestCase {
  func testIntervalsAndHungDetection() {
    XCTAssertEqual(HealthPolicy(families: ["Display"]).intervalMilliseconds, 500)
    XCTAssertEqual(HealthPolicy(families: ["Audio"]).intervalMilliseconds, 500)
    XCTAssertEqual(HealthPolicy(families: ["Input"]).intervalMilliseconds, 500)
    XCTAssertEqual(HealthPolicy(families: ["Block"]).intervalMilliseconds, 2_000)
    XCTAssertEqual(HealthPolicy(families: []).intervalMilliseconds, 2_000)
    // A node offering several families uses the fastest one's interval.
    XCTAssertEqual(HealthPolicy(families: ["Block", "Audio"]).intervalMilliseconds, 500)
  }
}

final class NodeSupervisorTests: XCTestCase {
  private let first = candidate(
    "first", keys: [("pci.vendor", .scalar(.u64(1))), ("pci.device", .scalar(.u64(2)))])
  private let second = candidate("second", keys: [("pci.class", .scalar(.u64(3)))])

  func testProbeFallbackToNextCandidate() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first, second])
    XCTAssertEqual(supervisor.candidateAvailable(), [.probe(package: "first", driver: "first")])
    XCTAssertEqual(supervisor.state, .matching)
    // A decline tries the next candidate without leaving Matching.
    let actions = supervisor.probeDeclined()
    XCTAssertTrue(actions.contains(.stopDriver))
    XCTAssertTrue(actions.contains(.probe(package: "second", driver: "second")))
    XCTAssertEqual(supervisor.state, .matching)
    // The last candidate's decline returns the node to Discovered and
    // reports once at Notice.
    let final = supervisor.probeDeclined()
    XCTAssertTrue(final.contains(.reportUnmatched))
    XCTAssertEqual(supervisor.state, .discovered)
  }

  func testStartFailureEndsInFailedWithoutCandidates() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    XCTAssertEqual(supervisor.state, .starting)
    let actions = supervisor.startFailed()
    XCTAssertTrue(actions.contains(.markUnavailable))
    XCTAssertEqual(supervisor.state, .failed)
  }

  func testRestartPathAndBudgetExhaustion() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    XCTAssertEqual(supervisor.state, .running)
    // First failure: immediate restart scheduled.
    var actions = supervisor.driverFailed(at: 1_000, cause: .crash)
    XCTAssertEqual(supervisor.state, .restarting)
    XCTAssertTrue(actions.contains(.killDriver))
    XCTAssertTrue(actions.contains(.scheduleRestart(afterMilliseconds: 0)))
    // Timer fires: the replacement starts and resumes Running.
    XCTAssertEqual(supervisor.restartDue(), [.start(restartOrdinal: 1)])
    _ = supervisor.restartSucceeded(at: 1_500)
    XCTAssertEqual(supervisor.state, .running)
    // Backoff grows across failures.
    _ = supervisor.driverFailed(at: 2_000, cause: .crash)
    _ = supervisor.restartDue()
    _ = supervisor.restartSucceeded(at: 2_100)
    _ = supervisor.driverFailed(at: 3_000, cause: .crash)
    _ = supervisor.restartDue()
    _ = supervisor.restartSucceeded(at: 3_100)
    _ = supervisor.driverFailed(at: 4_000, cause: .crash)
    actions = supervisor.driverFailed(at: 5_000, cause: .crash)
    // The fifth failure inside ten minutes exhausts the budget.
    XCTAssertTrue(actions.contains(.markUnavailable))
    XCTAssertEqual(supervisor.state, .failed)
    // The manager then tries the next matching driver (section 8.5.4);
    // with only one candidate the node stays Failed.
    XCTAssertEqual(supervisor.tryNextCandidateAfterFailure(), [])
  }

  func testReplacementStartFailureConsumesTheSameRestartBudget() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()

    // The original crash schedules the first replacement immediately with
    // RestartInfo count one.
    XCTAssertEqual(
      supervisor.driverFailed(at: 1_000, cause: .crash),
      [.killDriver, .scheduleRestart(afterMilliseconds: 0)])
    XCTAssertEqual(supervisor.restartDue(), [.start(restartOrdinal: 1)])

    // A failed replacement start is not success, does not return to matching
    // and does not reset the outage clock. It is the second failure in the
    // same candidate's budget, so the next attempt uses the 100 ms rung and
    // the next replacement hears count two.
    XCTAssertEqual(
      supervisor.restartStartFailed(at: 1_020),
      [.stopDriver, .scheduleRestart(afterMilliseconds: 100)])
    XCTAssertEqual(supervisor.state, .restarting)
    XCTAssertEqual(supervisor.budget.count, 2)
    XCTAssertEqual(supervisor.restartDue(), [.start(restartOrdinal: 2)])

    _ = supervisor.restartSucceeded(at: 1_300)
    XCTAssertEqual(supervisor.state, .running)
    let events = supervisor.drainLogEvents()
    guard let restart = events.last,
      case .restart(let cause, let duration, let ordinal) = restart.payload
    else { return XCTFail() }
    // The logged cause remains the original crash while the duration is the
    // full failure-to-resumed-service interval required by section 8.5.
    XCTAssertEqual(cause, .crash)
    XCTAssertEqual(duration, 300)
    XCTAssertEqual(ordinal, 2)
  }

  func testReplacementStartFailuresCanExhaustBudget() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()

    _ = supervisor.driverFailed(at: 1_000, cause: .hung)
    var actions: [SupervisorAction] = []
    for offset: UInt64 in [20, 140, 1_160] {
      _ = supervisor.restartDue()
      actions = supervisor.restartStartFailed(at: 1_000 + offset)
      XCTAssertEqual(supervisor.state, .restarting)
      XCTAssertTrue(actions.contains(.stopDriver))
    }
    _ = supervisor.restartDue()
    actions = supervisor.restartStartFailed(at: 12_000)
    XCTAssertEqual(supervisor.state, .failed)
    XCTAssertEqual(actions, [.stopDriver, .markUnavailable])
    XCTAssertEqual(supervisor.budget.count, RestartBudget.maximumFailures)
  }

  func testNextCandidateAfterExhaustion() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first, second])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    for i: UInt64 in 0..<4 {
      _ = supervisor.driverFailed(at: 1_000 + i * 500, cause: .crash)
      _ = supervisor.restartDue()
      if i < 3 { _ = supervisor.restartSucceeded(at: 1_050 + i * 500) }
    }
    _ = supervisor.driverFailed(at: 4_000, cause: .crash)
    XCTAssertEqual(supervisor.state, .failed)
    let actions = supervisor.tryNextCandidateAfterFailure()
    XCTAssertTrue(actions.contains(.probe(package: "second", driver: "second")))
    XCTAssertEqual(supervisor.state, .matching)
    // The transition is a legal registry edge.
    XCTAssertTrue(DeviceKitRegistry.permits(.failed, .matching))
    // The new candidate starts with a fresh budget.
    XCTAssertEqual(supervisor.budget.count, 0)
    XCTAssertEqual(supervisor.restartOrdinal, 0)
  }

  func testSuspendResumeCallsAreSerializedAndOnlySuccessTransitions() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()

    // On is the operational state, not a suspend target. Once a power call is
    // outstanding, neither another suspend nor a resume may overlap it.
    XCTAssertEqual(supervisor.requestSuspend(target: .on), [])
    XCTAssertEqual(supervisor.requestSuspend(target: .standby), [.suspendDriver(.standby)])
    XCTAssertEqual(supervisor.state, .running)
    XCTAssertEqual(supervisor.requestSuspend(target: .idle), [])
    XCTAssertEqual(supervisor.requestResume(), [])

    // Failure leaves the registry state unchanged but completes the call, so
    // power policy can make a fresh decision later instead of wedging the node.
    supervisor.suspendFailed()
    XCTAssertEqual(supervisor.state, .running)
    XCTAssertEqual(supervisor.requestSuspend(target: .idle), [.suspendDriver(.idle)])
    XCTAssertEqual(supervisor.suspendSucceeded(), [])
    XCTAssertEqual(supervisor.state, .suspended)

    // Resume is serialized in the same way; failure leaves the node suspended
    // rather than guessing which parts of the device resume sequence ran.
    XCTAssertEqual(supervisor.requestResume(), [.resumeDriver])
    XCTAssertEqual(supervisor.requestResume(), [])
    supervisor.resumeFailed()
    XCTAssertEqual(supervisor.state, .suspended)
    XCTAssertEqual(supervisor.requestResume(), [.resumeDriver])
    XCTAssertEqual(supervisor.resumeSucceeded(), [])
    XCTAssertEqual(supervisor.state, .running)
  }

  func testRestartInvalidatesAnOutstandingPowerAnswer() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    XCTAssertEqual(supervisor.requestSuspend(target: .standby), [.suspendDriver(.standby)])

    _ = supervisor.driverFailed(at: 1_000, cause: .hung)
    XCTAssertEqual(supervisor.state, .restarting)
    // A late answer from the killed instance is not evidence for the
    // replacement, either during teardown or after the new instance starts.
    XCTAssertEqual(supervisor.suspendSucceeded(), [])
    XCTAssertEqual(supervisor.state, .restarting)
    _ = supervisor.restartDue()
    _ = supervisor.restartSucceeded(at: 1_100)
    XCTAssertEqual(supervisor.suspendSucceeded(), [])
    XCTAssertEqual(supervisor.state, .running)
  }

  func testRemovalInAnyState() {
    var supervisor = NodeSupervisor(node: 7, stableID: StableNodeID(high: 1, low: 7), candidates: [first])
    _ = supervisor.candidateAvailable()
    XCTAssertEqual(supervisor.removed(), [.stopDriver])
    XCTAssertEqual(supervisor.state, .removed)
    // A removed node never supervises again.
    XCTAssertEqual(supervisor.candidateAvailable(), [])
    XCTAssertEqual(supervisor.driverFailed(at: 9_000, cause: .crash), [])
  }

  func testSuspendedDriverRestart() {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(registry.insert(
      id: 1, stableID: StableNodeID(high: 0, low: 1), name: "n", provider: 0, properties: [:]))
    XCTAssertNil(registry.transition(1, to: .matching))
    XCTAssertNil(registry.transition(1, to: .starting))
    XCTAssertNil(registry.transition(1, to: .running))
    XCTAssertNil(registry.transition(1, to: .suspended))
    // A crash in Suspended goes to Restarting (section 8.3).
    XCTAssertNil(registry.transition(1, to: .restarting))
    XCTAssertEqual(registry.node(1)?.state, .restarting)
  }
}
