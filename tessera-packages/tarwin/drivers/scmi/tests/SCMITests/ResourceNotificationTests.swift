import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Power-domain and performance notifications: exact optional-command
/// discovery, per-domain evidence, indexed-wire translation and bounded
/// queues on the same agent-directed lane as every other SCMI event.
final class ResourceNotificationTests: XCTestCase {
  private func notificationBoard(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    configuration.hasEventChannel = true
    configuration.domains[0].stateChangeNotifications = true
    configuration.domains[0].stateChangeRequestedNotifications = true
    configuration.performanceDomains[0].limitsChangeNotifications = true
    configuration.performanceDomains[0].levelChangeNotifications = true
    configure(&configuration)
    return configuration
  }

  private func started(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    try await Bench.started(notificationBoard(configure))
  }

  private func domains(_ bench: Bench) throws -> SCMIPowerDomains {
    try XCTUnwrap(
      bench.manager.registered[PowerDomainFamily.familyName] as? SCMIPowerDomains)
  }

  private func performance(_ bench: Bench) throws -> SCMIPerformance {
    try XCTUnwrap(
      bench.manager.registered[PerformanceFamily.familyName] as? SCMIPerformance)
  }

  func testPowerDomainSubscriptionsUseTheExactWire() async throws {
    let bench = try await started()
    let domains = try domains(bench)

    try domains.setStateNotifications(domain: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertTrue(bench.model.domains[0].stateNotificationsEnabled)
    XCTAssertEqual(bench.model.domains[0].history, ["state notifications on"])

    try domains.setStateRequestNotifications(domain: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertTrue(bench.model.domains[0].stateRequestNotificationsEnabled)
    XCTAssertEqual(
      bench.model.domains[0].history,
      ["state notifications on", "request notifications on"])

    try domains.setStateNotifications(domain: 0, enabled: false).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 0])
    XCTAssertFalse(bench.model.domains[0].stateNotificationsEnabled)

    // Every subscription follows the protocol's message-attributes
    // discovery command directly.
    let commands = bench.model.commands()
    let attributes = commands.lastIndex {
      $0.protocol == SCMIProtocolID.powerDomain && $0.message == 0x2
    }
    XCTAssertNotNil(attributes)
    if let attributes { XCTAssertEqual(commands[attributes + 1].message, 0x6) }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPowerDomainEventsPreserveCompletedAndRequestedStates() async throws {
    let bench = try await started()
    let domains = try domains(bench)
    try domains.setStateNotifications(domain: 0, enabled: true).get()
    try domains.setStateRequestNotifications(domain: 0, enabled: true).get()

    bench.model.emitPowerDomainStateChange(domain: 0, agent: 7)
    bench.driver.eventInterruptDelivered()
    bench.model.emitPowerDomainStateChangeRequest(domain: 0, requestedState: 0, agent: 8)
    bench.driver.eventInterruptDelivered()

    XCTAssertEqual(
      try domains.takeEvents().get(),
      SCMIPowerDomainEventDrain(
        events: [
          .stateChanged(domain: 0, agent: 7, state: .off),
          .stateChangeRequested(domain: 0, agent: 8, requestedState: .on),
        ], dropped: 0))
    XCTAssertEqual(bench.model.powerDomainNotifications, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPowerDomainNotificationsRequireEvidenceAndRejectMalformedStates() async throws {
    let noLane = try await Bench.started(notificationBoard { $0.hasEventChannel = false })
    XCTAssertTrue(
      isUnsupported(try domains(noLane).setStateNotifications(domain: 0, enabled: true)))

    let incapable = try await Bench.started(
      notificationBoard { $0.domains[0].stateChangeNotifications = false })
    XCTAssertTrue(
      isUnsupported(try domains(incapable).setStateNotifications(domain: 0, enabled: true)))

    let bench = try await started()
    let domains = try domains(bench)
    try domains.setStateNotifications(domain: 0, enabled: true).get()
    // Bit 31 and bits 29...28 are reserved in the power-state layout.
    bench.model.emitPowerDomainNotification(message: 0, payload: [3, 0, 0x8000_0000])
    bench.driver.eventInterruptDelivered()
    XCTAssertTrue(
      bench.manager.journal.lines.contains {
        $0.contains("platform event not serviced") && $0.contains("reserved bits")
      })
    XCTAssertEqual(try domains.takeEvents().get(), SCMIPowerDomainEventDrain(events: [], dropped: 0))
  }

  func testPerformanceSubscriptionsAndEventsUseTheExactWire() async throws {
    let bench = try await started()
    let performance = try performance(bench)

    try performance.setLimitsNotifications(domain: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertTrue(bench.model.performanceDomains[0].limitsNotificationsEnabled)
    try performance.setLevelNotifications(domain: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertTrue(bench.model.performanceDomains[0].levelNotificationsEnabled)

    bench.model.change {
      $0.performanceDomains[0].upperLimit = 400
      $0.performanceDomains[0].lowerLimit = 100
      $0.performanceDomains[0].currentLevel = 200
    }
    bench.model.emitPerformanceLimitsChange(domain: 0, agent: 4)
    bench.driver.eventInterruptDelivered()
    bench.model.emitPerformanceLevelChange(domain: 0, agent: 5)
    bench.driver.eventInterruptDelivered()

    XCTAssertEqual(
      try performance.takeEvents().get(),
      SCMIPerformanceEventDrain(
        events: [
          .limitsChanged(
            domain: 0, agent: 4, limits: PerformanceLimits(lower: 100, upper: 400)),
          .levelChanged(domain: 0, agent: 5, level: 200),
        ], dropped: 0))
    XCTAssertEqual(bench.model.performanceNotifications, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testIndexedPerformanceNotificationsTranslateWirePositions() async throws {
    let bench = try await started {
      $0.performanceVersion = 0x4_0000
      $0.performanceDomains[0].indexing = true
      $0.performanceDomains[0].levels[0].index = 7
      $0.performanceDomains[0].levels[1].index = 3
      $0.performanceDomains[0].levels[2].index = 9
    }
    let performance = try performance(bench)
    try performance.setLimitsNotifications(domain: 0, enabled: true).get()
    try performance.setLevelNotifications(domain: 0, enabled: true).get()

    bench.model.change {
      $0.performanceDomains[0].upperLimit = 200
      $0.performanceDomains[0].lowerLimit = 100
      $0.performanceDomains[0].currentLevel = 400
    }
    bench.model.emitPerformanceLimitsChange(domain: 0, agent: 6)
    bench.driver.eventInterruptDelivered()
    bench.model.emitPerformanceLevelChange(domain: 0, agent: 6)
    bench.driver.eventInterruptDelivered()

    XCTAssertEqual(
      try performance.takeEvents().get(),
      SCMIPerformanceEventDrain(
        events: [
          .limitsChanged(
            domain: 0, agent: 6, limits: PerformanceLimits(lower: 100, upper: 200)),
          .levelChanged(domain: 0, agent: 6, level: 400),
        ], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPerformanceNotificationsRejectInvertedAndUnknownLevels() async throws {
    let bench = try await started()
    let performance = try performance(bench)
    try performance.setLimitsNotifications(domain: 0, enabled: true).get()
    try performance.setLevelNotifications(domain: 0, enabled: true).get()

    bench.model.emitPerformanceNotification(message: 0, payload: [1, 0, 100, 400])
    bench.driver.eventInterruptDelivered()
    bench.model.emitPerformanceNotification(message: 1, payload: [1, 0, 300])
    bench.driver.eventInterruptDelivered()

    XCTAssertEqual(
      bench.manager.journal.lines.filter { $0.contains("platform event not serviced") }.count, 2)
    XCTAssertEqual(try performance.takeEvents().get(), SCMIPerformanceEventDrain(events: [], dropped: 0))
  }

  func testUnsubscribedNotificationsAreCountedNotQueuedAndQueuesAreBounded() async throws {
    let bench = try await started()
    let performance = try performance(bench)

    bench.model.emitPerformanceLevelChange(domain: 0)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(try performance.takeEvents().get(), SCMIPerformanceEventDrain(events: [], dropped: 0))
    XCTAssertEqual(bench.model.performanceNotifications, 1)

    try performance.setLevelNotifications(domain: 0, enabled: true).get()
    for _ in 0..<66 {
      bench.model.emitPerformanceNotification(message: 1, payload: [0, 0, 100])
      bench.driver.eventInterruptDelivered()
    }
    let drain = try performance.takeEvents().get()
    XCTAssertEqual(drain.events.count, 64)
    XCTAssertEqual(drain.dropped, 2)
    XCTAssertEqual(drain.events.first, .levelChanged(domain: 0, agent: 0, level: 100))
  }
}
