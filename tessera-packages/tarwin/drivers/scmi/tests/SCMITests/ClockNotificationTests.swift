import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Clock rate notifications: version-2 capability evidence, exact optional
/// subscription commands, 64-bit rate payloads and the distinction between
/// completed rates and unaccepted coordination requests.
final class ClockNotificationTests: XCTestCase {
  private func notificationBoard(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    configuration.hasEventChannel = true
    configuration.clocks[0].rateChangeNotifications = true
    configuration.clocks[0].rateChangeRequestedNotifications = true
    configure(&configuration)
    return configuration
  }

  private func started(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    try await Bench.started(notificationBoard(configure))
  }

  private func clocks(_ bench: Bench) throws -> SCMIClocks {
    try XCTUnwrap(bench.manager.registered[ClockFamily.familyName] as? SCMIClocks)
  }

  func testClockSubscriptionsUseTheExactWire() async throws {
    let bench = try await started()
    let clocks = try clocks(bench)

    try clocks.setRateNotifications(clock: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertTrue(bench.model.clocks[0].rateNotificationsEnabled)
    XCTAssertEqual(bench.model.clocks[0].history, ["rate notifications on"])

    try clocks.setRateRequestNotifications(clock: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertTrue(bench.model.clocks[0].rateRequestNotificationsEnabled)
    XCTAssertEqual(
      bench.model.clocks[0].history,
      ["rate notifications on", "request notifications on"])

    try clocks.setRateNotifications(clock: 0, enabled: false).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 0])
    XCTAssertFalse(bench.model.clocks[0].rateNotificationsEnabled)

    let commands = bench.model.commands()
    let attributes = commands.lastIndex {
      $0.protocol == SCMIProtocolID.clock && $0.message == 0x2
    }
    XCTAssertNotNil(attributes)
    if let attributes { XCTAssertEqual(commands[attributes + 1].message, 0x9) }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClockEventsPreserveCompletedAndRequestedRates() async throws {
    let bench = try await started {
      $0.clocks[0].rates = .discrete([1_843_200, 5_000_000_000])
      $0.clocks[0].hertz = 5_000_000_000
    }
    let clocks = try clocks(bench)
    try clocks.setRateNotifications(clock: 0, enabled: true).get()
    try clocks.setRateRequestNotifications(clock: 0, enabled: true).get()

    bench.model.emitClockRateChange(clock: 0, agent: 11)
    bench.driver.eventInterruptDelivered()
    bench.model.emitClockRateChangeRequest(clock: 0, hertz: 4_999_999_999, agent: 12)
    bench.driver.eventInterruptDelivered()

    XCTAssertEqual(
      try clocks.takeEvents().get(),
      SCMIClockEventDrain(
        events: [
          .rateChanged(clock: 0, agent: 11, hertz: 5_000_000_000),
          .rateChangeRequested(clock: 0, agent: 12, requestedHertz: 4_999_999_999),
        ], dropped: 0))
    XCTAssertEqual(bench.model.clockNotifications, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClockNotificationsRequireVersionCapabilityAndLane() async throws {
    let old = try await started {
      $0.clockVersion = 0x1_0000
      // A version-1 platform has no notification bits even if the model's
      // resource is configured with them; they are not part of that wire.
    }
    XCTAssertTrue(isUnsupported(try clocks(old).setRateNotifications(clock: 0, enabled: true)))

    let noLane = try await started { $0.hasEventChannel = false }
    XCTAssertTrue(isUnsupported(try clocks(noLane).setRateNotifications(clock: 0, enabled: true)))

    let incapable = try await started { $0.clocks[0].rateChangeNotifications = false }
    XCTAssertTrue(isUnsupported(try clocks(incapable).setRateNotifications(clock: 0, enabled: true)))
  }

  func testCompletedRateMustBeOneTheClockDescribesButARequestNeedNot() async throws {
    let bench = try await started()
    let clocks = try clocks(bench)
    try clocks.setRateNotifications(clock: 0, enabled: true).get()
    try clocks.setRateRequestNotifications(clock: 0, enabled: true).get()

    bench.model.emitClockNotification(message: 0, payload: [2, 0, 1_000_000, 0])
    bench.driver.eventInterruptDelivered()
    XCTAssertTrue(
      bench.manager.journal.lines.contains {
        $0.contains("platform event not serviced") && $0.contains("not one it describes")
      })

    bench.model.emitClockRateChangeRequest(clock: 0, hertz: 1_000_000, agent: 2)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try clocks.takeEvents().get(),
      SCMIClockEventDrain(
        events: [.rateChangeRequested(clock: 0, agent: 2, requestedHertz: 1_000_000)],
        dropped: 0))
  }

  func testClockEventsDrainFromTheirOwnBoundedQueue() async throws {
    let bench = try await started()
    let clocks = try clocks(bench)
    try clocks.setRateNotifications(clock: 0, enabled: true).get()

    for _ in 0..<65 {
      bench.model.emitClockRateChange(clock: 0)
      bench.driver.eventInterruptDelivered()
    }
    let drain = try clocks.takeEvents().get()
    XCTAssertEqual(drain.events.count, 64)
    XCTAssertEqual(drain.dropped, 1)
    XCTAssertEqual(drain.events.first, .rateChanged(clock: 0, agent: 0, hertz: 1_843_200))
    XCTAssertEqual(try clocks.takeEvents().get(), SCMIClockEventDrain(events: [], dropped: 0))
  }
}
