import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Reset completion and notification evidence: autonomous resets use the
/// asynchronous form when the domain advertises it and the lane can carry
/// RESET_COMPLETE, while RESET_ISSUED preserves the exact reset-state
/// layout independently of which agent caused the reset.
final class ResetAsyncNotificationTests: XCTestCase {
  private func resetBoard(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    configuration.hasEventChannel = true
    configuration.resets[0].asynchronous = true
    configuration.resets[0].notifications = true
    configure(&configuration)
    return configuration
  }

  private func started(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    let bench = Bench(resetBoard(configure))
    try await bench.start().get()
    return bench
  }

  private func concreteResets(_ bench: Bench) throws -> SCMIResets {
    try XCTUnwrap(bench.manager.registered[ResetFamily.familyName] as? SCMIResets)
  }

  func testAsynchronousAutonomousResetUsesTheExactCompletionWire() async throws {
    let bench = try await started()
    let resets = try concreteResets(bench)
    try resets.setNotifications(reset: 0, enabled: true).get()

    try resets.pulse(reset: 0).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 5, 0])
    guard let command = bench.model.commands().last else { return XCTFail("no commands") }
    XCTAssertEqual(command.protocol, SCMIProtocolID.reset)
    XCTAssertEqual(command.message, 0x4)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.resets[0].pulses, 1)
    XCTAssertEqual(bench.model.resets[0].history, ["notifications on", "pulse"])

    // The reset notification is queued behind RESET_COMPLETE on the same
    // lane, so it remains delivery evidence after the command completes.
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try resets.takeEvents().get(),
      SCMIResetEventDrain(events: [SCMIResetEvent(reset: 0, agent: 0, state: .cold)], dropped: 0))
    XCTAssertEqual(bench.model.resetNotifications, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousResetFallsBackWithoutCapabilityLaneOrRoom() async throws {
    let incapable = try await started { $0.resets[0].asynchronous = false }
    try incapable.resets.pulse(reset: 0).get()
    XCTAssertEqual(incapable.model.commandParameters().last, [0, 1, 0])
    XCTAssertEqual(incapable.model.delayedResponses, 0)

    let noLane = try await started { $0.hasEventChannel = false }
    try noLane.resets.pulse(reset: 0).get()
    XCTAssertEqual(noLane.model.commandParameters().last, [0, 1, 0])
    XCTAssertEqual(noLane.model.delayedResponses, 0)

    let smallLane = try await started { $0.eventAreaBytes = 32 }
    try smallLane.resets.pulse(reset: 0).get()
    XCTAssertEqual(smallLane.model.commandParameters().last, [0, 1, 0])
    XCTAssertEqual(smallLane.model.delayedResponses, 0)
  }

  func testFailedResetCompletionIsTheCommandsErrorAndNoPulse() async throws {
    let bench = try await started()
    bench.model.inject(.delayedStatus(-3))
    let resets = try concreteResets(bench)
    XCTAssertTrue(isInvalid(resets.pulse(reset: 0)))
    XCTAssertEqual(bench.model.resets[0].pulses, 0)
    XCTAssertEqual(bench.model.resets[0].history, [])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testResetSubscriptionsAndImplementationStatesUseTheExactWire() async throws {
    let bench = try await started()
    let resets = try concreteResets(bench)
    try resets.setNotifications(reset: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertTrue(bench.model.resets[0].notificationsEnabled)

    bench.model.emitResetIssued(reset: 0, state: 0x8000_0007, agent: 13)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try resets.takeEvents().get(),
      SCMIResetEventDrain(
        events: [
          SCMIResetEvent(reset: 0, agent: 13, state: .implementationDefined(identifier: 7))
        ], dropped: 0))

    try resets.setNotifications(reset: 0, enabled: false).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 0])
    XCTAssertFalse(bench.model.resets[0].notificationsEnabled)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testExplicitAssertionNotifiesButReleaseDoesNot() async throws {
    let bench = try await started()
    let resets = try concreteResets(bench)
    try resets.setNotifications(reset: 0, enabled: true).get()

    try resets.setAsserted(reset: 0, true).get()
    bench.driver.eventInterruptDelivered()
    try resets.setAsserted(reset: 0, false).get()
    bench.driver.eventInterruptDelivered()

    XCTAssertEqual(
      try resets.takeEvents().get(),
      SCMIResetEventDrain(events: [SCMIResetEvent(reset: 0, agent: 0, state: .cold)], dropped: 0))
    XCTAssertEqual(bench.model.resets[0].history, ["notifications on", "assert", "release"])
    XCTAssertEqual(bench.model.resetNotifications, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testResetNotificationsRejectMalformedAndUnsupportedEvidence() async throws {
    let bench = try await started()
    let resets = try concreteResets(bench)
    try resets.setNotifications(reset: 0, enabled: true).get()

    // Architectural reset identifiers above zero are reserved; only the
    // implementation-defined bit makes opaque identifiers valid.
    bench.model.emitResetNotification(payload: [1, 0, 1])
    bench.driver.eventInterruptDelivered()
    XCTAssertTrue(
      bench.manager.journal.lines.contains {
        $0.contains("platform event not serviced") && $0.contains("reset state is reserved")
      })
    XCTAssertEqual(try resets.takeEvents().get(), SCMIResetEventDrain(events: [], dropped: 0))

    let incapable = try await started { $0.resets[0].notifications = false }
    XCTAssertTrue(isUnsupported(try concreteResets(incapable).setNotifications(reset: 0, enabled: true)))
    let noLane = try await started { $0.hasEventChannel = false }
    XCTAssertTrue(isUnsupported(try concreteResets(noLane).setNotifications(reset: 0, enabled: true)))
  }
}
