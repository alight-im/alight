import XCTest
@testable import TarwinDeviceKit

final class DeviceKitLoggingTests: XCTestCase {
  private let stable = StableNodeID(high: 0x1111, low: 7)

  private func candidate(_ name: String) -> MatchCandidate {
    MatchCandidate(
      package: name, driver: name,
      dictionary: MatchDictionary(
        forms: [("pci.vendor", .scalar(.u64(1)))], score: 100)!,
      driverAPI: DriverAPIVersion(year: 26, month: 11)!)
  }

  func testSubsystemAndCategoryNamesAreTheNormativeSet() {
    XCTAssertEqual(DeviceKitLogEvent.subsystem, "tessera.devicekit")
    XCTAssertEqual(
      [
        DeviceKitLogCategory.registry, .match, .launch, .lifecycle, .restart,
        .power, .firmware, .security, .update,
      ].map(\.name),
      [
        "registry", "match", "launch", "lifecycle", "restart", "power", "firmware",
        "security", "update",
      ])
    XCTAssertEqual(DeviceKitLogCategory.family("Block").name, "family.Block")
  }

  func testRegistryLogsOnlyCommittedLifecycleStateChanges() {
    var events: [DeviceKitLogEvent] = []
    var registry = DeviceKitRegistry(reportLog: { events.append($0) })!
    XCTAssertNil(
      registry.insert(
        id: 7, stableID: stable, name: "disk", provider: 0,
        properties: ["pci.vendor": .u64(1)]))
    XCTAssertEqual(registry.transition(7, to: .matching), nil)
    XCTAssertEqual(registry.transition(7, to: .running), .illegalTransition)
    registry.removeSubtree(root: 7)

    XCTAssertEqual(events.count, 3)
    XCTAssertEqual(events[0].category, .lifecycle)
    XCTAssertEqual(events[0].level, .info)
    XCTAssertEqual(events[0].node, 7)
    XCTAssertEqual(events[0].stableID, stable)
    XCTAssertEqual(events[0].payload, .stateChange(from: nil, to: .discovered))
    XCTAssertEqual(events[1].payload, .stateChange(from: .discovered, to: .matching))
    XCTAssertEqual(events[2].payload, .stateChange(from: .matching, to: .removed))
  }

  func testEmptyCandidateSetAndProbeFailureAreMatchDiagnostics() {
    var unmatched = NodeSupervisor(node: 7, stableID: stable, candidates: [])
    XCTAssertEqual(
      unmatched.drainLogEvents().map(\.payload),
      [.matchFailure(.noDriver)])
    XCTAssertTrue(unmatched.drainLogEvents().isEmpty)

    var supervisor = NodeSupervisor(node: 7, stableID: stable, candidates: [candidate("first")])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeDeclined(.declined(reason: "not this revision"))
    let events = supervisor.drainLogEvents()
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].category, .match)
    XCTAssertEqual(events[0].level, .notice)
    XCTAssertEqual(
      events[0].payload,
      .matchFailure(
        .probeFailed(
          package: "first", driver: "first", failure: .declined(reason: "not this revision"))))
    if case .matchFailure(let failure) = events[0].payload {
      XCTAssertEqual(failure.diagnostic, .driverDeclined)
    } else {
      XCTFail("expected match failure")
    }
  }

  func testRestartLogCarriesCauseDurationAndOrdinalAndBudgetDiagnostic() {
    var supervisor = NodeSupervisor(node: 7, stableID: stable, candidates: [candidate("first")])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.started()
    _ = supervisor.driverFailed(at: 1_000, cause: .hung)
    XCTAssertEqual(supervisor.restartDue(), [.start(restartOrdinal: 1)])
    _ = supervisor.restartSucceeded(at: 1_375)
    let events = supervisor.drainLogEvents()
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].category, .restart)
    XCTAssertEqual(events[0].level, .info)
    XCTAssertEqual(
      events[0].payload, .restart(cause: .hung, durationMilliseconds: 375, ordinal: 1))

    for index in 0..<5 {
      _ = supervisor.driverFailed(at: 2_000 + UInt64(index), cause: .crash)
      if supervisor.state == .failed { break }
      _ = supervisor.restartDue()
      _ = supervisor.restartSucceeded(at: 2_100 + UInt64(index))
      _ = supervisor.drainLogEvents()
    }
    let final = supervisor.drainLogEvents()
    XCTAssertTrue(
      final.contains { event in
        event.payload == .restartBudgetExhausted(cause: .crash, failures: 5)
          && event.category == .restart && event.level == .error
      })
  }

  func testProbeReasonIsBoundedBeforeBuffering() {
    var supervisor = NodeSupervisor(node: 7, stableID: stable, candidates: [candidate("first")])
    _ = supervisor.candidateAvailable()
    let long = String(repeating: "x", count: 300)
    _ = supervisor.probeDeclined(.declined(reason: long))
    guard case .matchFailure(.probeFailed(_, _, .declined(let reason))) =
      supervisor.drainLogEvents().first?.payload
    else {
      XCTFail("expected bounded decline")
      return
    }
    XCTAssertEqual(reason?.count, 256)
  }

  func testStartFailureUsesLaunchCategoryAndStartDiagnostic() {
    var supervisor = NodeSupervisor(node: 7, stableID: stable, candidates: [candidate("first")])
    _ = supervisor.candidateAvailable()
    _ = supervisor.probeAccepted()
    _ = supervisor.startFailed()
    let events = supervisor.drainLogEvents()
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].category, .launch)
    XCTAssertEqual(events[0].level, .error)
    guard case .matchFailure(let failure) = events[0].payload else {
      XCTFail("expected match failure")
      return
    }
    XCTAssertEqual(failure, .startFailed(package: "first", driver: "first"))
    XCTAssertEqual(failure.diagnostic, .driverStartFailed)
  }
}
