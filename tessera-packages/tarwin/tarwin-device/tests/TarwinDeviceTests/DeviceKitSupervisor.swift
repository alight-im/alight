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
    // A pin of an uninstalled or excluded driver selects nothing beyond
    // what remains.
    let missing = applyOverrides(
      [vendor], overrides: [.pin(package: "ghost", driver: "ghost")])
    XCTAssertEqual(missing.map(\.package), ["vendor"])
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
    var track = HealthPolicy.Track()
    XCTAssertFalse(track.missed())
    // The second consecutive miss declares the hang.
    XCTAssertTrue(track.missed())
    // An answer resets the streak.
    track.answered()
    XCTAssertFalse(track.missed())
    XCTAssertTrue(track.missed())
  }
}

final class NodeSupervisorTests: XCTestCase {
  private let first = candidate(
    "first", keys: [("pci.vendor", .scalar(.u64(1))), ("pci.device", .scalar(.u64(2)))])
  private let second = candidate("second", keys: [("pci.class", .scalar(.u64(3)))])

  func testProbeFallbackToNextCandidate() {
    var supervisor = NodeSupervisor(candidates: [first, second])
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
    var supervisor = NodeSupervisor(candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    XCTAssertEqual(supervisor.state, .starting)
    let actions = supervisor.startFailed()
    XCTAssertTrue(actions.contains(.markUnavailable))
    XCTAssertEqual(supervisor.state, .failed)
  }

  func testRestartPathAndBudgetExhaustion() {
    var supervisor = NodeSupervisor(candidates: [first])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    XCTAssertEqual(supervisor.state, .running)
    // First failure: immediate restart scheduled.
    var actions = supervisor.driverFailed(at: 1_000)
    XCTAssertEqual(supervisor.state, .restarting)
    XCTAssertTrue(actions.contains(.killDriver))
    XCTAssertTrue(actions.contains(.scheduleRestart(afterMilliseconds: 0)))
    // Timer fires: the replacement starts and resumes Running.
    XCTAssertEqual(supervisor.restartDue(), [.start(restartOrdinal: 1)])
    _ = supervisor.restartSucceeded()
    XCTAssertEqual(supervisor.state, .running)
    // Backoff grows across failures.
    _ = supervisor.driverFailed(at: 2_000)
    _ = supervisor.restartDue()
    _ = supervisor.restartSucceeded()
    _ = supervisor.driverFailed(at: 3_000)
    _ = supervisor.restartDue()
    _ = supervisor.restartSucceeded()
    _ = supervisor.driverFailed(at: 4_000)
    actions = supervisor.driverFailed(at: 5_000)
    // The fifth failure inside ten minutes exhausts the budget.
    XCTAssertTrue(actions.contains(.markUnavailable))
    XCTAssertEqual(supervisor.state, .failed)
    // The manager then tries the next matching driver (section 8.5.4);
    // with only one candidate the node stays Failed.
    XCTAssertEqual(supervisor.tryNextCandidateAfterFailure(), [])
  }

  func testNextCandidateAfterExhaustion() {
    var supervisor = NodeSupervisor(candidates: [first, second])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    for i: UInt64 in 0..<4 {
      _ = supervisor.driverFailed(at: 1_000 + i * 500)
      _ = supervisor.restartDue()
      if i < 3 { _ = supervisor.restartSucceeded() }
    }
    _ = supervisor.driverFailed(at: 4_000)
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

  func testRemovalInAnyState() {
    var supervisor = NodeSupervisor(candidates: [first])
    _ = supervisor.candidateAvailable()
    XCTAssertEqual(supervisor.removed(), [.stopDriver])
    XCTAssertEqual(supervisor.state, .removed)
    // A removed node never supervises again.
    XCTAssertEqual(supervisor.candidateAvailable(), [])
    XCTAssertEqual(supervisor.driverFailed(at: 9_000), [])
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
