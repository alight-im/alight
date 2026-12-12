import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Powercap change notifications: the exact version-dependent subscription
/// commands, payload shapes and CPL/interval evidence, routed through the
/// same bounded agent-directed lane as delayed responses and sensor events.
final class PowercapNotificationTests: XCTestCase {
  private func notificationBoard(
    version: UInt32 = 0x2_0000,
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    var domain = SimulatedSCMIPowercapDomain(name: "cpu-cluster", cap: 2_000_000)
    domain.asynchronousCapSet = true
    domain.capChangeNotifications = true
    domain.cappingIntervalChangeNotifications = true
    domain.measurementChangeNotifications = true
    domain.measurementIntervalChangeNotifications = version >> 16 >= 3
    domain.power = 900_000
    configuration.powercapVersion = version
    configuration.powercapDomains = [domain]
    configuration.hasEventChannel = true
    configure(&configuration)
    return configuration
  }

  private func started(
    version: UInt32 = 0x2_0000,
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    let bench = Bench(notificationBoard(version: version, configure))
    try await bench.start().get()
    return bench
  }

  private func powercaps(_ bench: Bench) throws -> SCMIPowercaps {
    try XCTUnwrap(bench.driver.powercaps)
  }

  func testVersionTwoDescriptionAndSubscriptionsUseTheExactWire() async throws {
    let bench = try await started()
    let powercaps = try powercaps(bench)
    let description = try powercaps.describe(domain: 0).get()
    XCTAssertTrue(description.supportsCapChangeNotifications)
    XCTAssertTrue(description.supportsCappingIntervalChangeNotifications)
    XCTAssertTrue(description.supportsMeasurementChangeNotifications)
    XCTAssertFalse(description.supportsMeasurementIntervalChangeNotifications)

    try powercaps.setCapNotifications(domain: 0, enabled: true).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1])
    XCTAssertEqual(bench.model.powercapDomains[0].history, ["cap notifications on"])
    XCTAssertTrue(bench.model.powercapDomains[0].capNotificationsEnabled)

    try powercaps.setMeasurementNotifications(
      domain: 0, enabled: true, lowerThreshold: 100_000, upperThreshold: 900_000
    ).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1, 100_000, 900_000])
    XCTAssertEqual(
      bench.model.powercapDomains[0].history,
      ["cap notifications on", "measurement notifications on 100000/900000"])
    XCTAssertEqual(bench.model.powercapDomains[0].measurementLowerThreshold, 100_000)
    XCTAssertEqual(bench.model.powercapDomains[0].measurementUpperThreshold, 900_000)

    try powercaps.setMeasurementNotifications(
      domain: 0, enabled: false, lowerThreshold: 0, upperThreshold: 0
    ).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 0, 0, 0])
    XCTAssertFalse(bench.model.powercapDomains[0].measurementNotificationsEnabled)

    // Every subscription is preceded by the protocol's message-attributes
    // discovery command. The notification command itself follows it directly.
    let commands = bench.model.commands()
    let capAttributes = commands.lastIndex { $0.protocol == SCMIProtocolID.powercap && $0.message == 0x2 }
    XCTAssertNotNil(capAttributes)
    if let capAttributes {
      XCTAssertEqual(commands[capAttributes + 1].message, 0xb)
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testVersionTwoNotificationsKeepTheirExactPayloadShape() async throws {
    let bench = try await started()
    let powercaps = try powercaps(bench)
    try powercaps.setCapNotifications(domain: 0, enabled: true).get()
    try powercaps.setMeasurementNotifications(
      domain: 0, enabled: true, lowerThreshold: 100_000, upperThreshold: 900_000
    ).get()

    bench.model.change {
      $0.powercapDomains[0].cap = 1_200_000
      $0.powercapDomains[0].pai = 200_000
    }
    bench.model.emitPowercapCapChange(domain: 0, agent: 9)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try powercaps.takeEvents().get(),
      PowercapEventDrain(
        events: [
          .capChanged(
            domain: 0, agent: 9, cap: 1_200_000,
            cappingAveragingIntervalMicroseconds: 200_000, limit: 0)
        ], dropped: 0))

    bench.model.change { $0.powercapDomains[0].power = 950_000 }
    bench.model.emitPowercapMeasurementChange(domain: 0)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try powercaps.takeEvents().get(),
      PowercapEventDrain(
        events: [
          .measurementsChanged(
            domain: 0, agent: 0, power: 950_000,
            measurementAveragingIntervalMicroseconds: nil)
        ], dropped: 0))
    XCTAssertEqual(bench.model.powercapNotifications, 2)
    XCTAssertEqual(bench.driver.counters.unexpectedEvents, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testVersionThreeCapNotificationCarriesTheConcurrentLimit() async throws {
    let bench = try await started(version: 0x3_0000) { configuration in
      var long = SimulatedSCMIPowercapLimit(name: "CPL0-long", cap: 2_000_000, cai: 100_000)
      long.minimumCai = 50_000
      long.maximumCai = 500_000
      var short = SimulatedSCMIPowercapLimit(name: "CPL1-short", cap: 700_000, cai: 5_000)
      short.minimumPowerCap = 200_000
      short.maximumPowerCap = 1_000_000
      short.minimumCai = 1_000
      short.maximumCai = 10_000
      configuration.powercapDomains[0].limits = [long, short]
    }
    let powercaps = try powercaps(bench)
    let description = try powercaps.describe(domain: 0).get()
    XCTAssertTrue(description.supportsCapChangeNotifications)
    XCTAssertTrue(description.supportsCappingIntervalChangeNotifications)
    XCTAssertTrue(description.supportsMeasurementIntervalChangeNotifications)

    try powercaps.setCapNotifications(domain: 0, enabled: true).get()
    bench.model.emitPowercapCapChange(domain: 0, limit: 1, agent: 5)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try powercaps.takeEvents().get(),
      PowercapEventDrain(
        events: [
          .capChanged(
            domain: 0, agent: 5, cap: 700_000,
            cappingAveragingIntervalMicroseconds: 5_000, limit: 1)
        ], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testVersionThreeMeasurementNotificationCarriesTheMeasurementInterval() async throws {
    let bench = try await started(version: 0x3_0000)
    let powercaps = try powercaps(bench)
    try powercaps.setMeasurementNotifications(
      domain: 0, enabled: true, lowerThreshold: 100_000, upperThreshold: 900_000
    ).get()
    bench.model.change {
      $0.powercapDomains[0].power = 950_000
      $0.powercapDomains[0].mai = 250_000
    }
    bench.model.emitPowercapMeasurementChange(domain: 0)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(
      try powercaps.takeEvents().get(),
      PowercapEventDrain(
        events: [
          .measurementsChanged(
            domain: 0, agent: 0, power: 950_000,
            measurementAveragingIntervalMicroseconds: 250_000)
        ], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSubscriptionsRequireDomainEvidenceAndAnEventLaneThatFits() async throws {
    let unsupported = try await started { configuration in
      configuration.powercapDomains[0].capChangeNotifications = false
      configuration.powercapDomains[0].cappingIntervalChangeNotifications = false
      configuration.powercapDomains[0].measurementChangeNotifications = false
    }
    let unsupportedPowercaps = try powercaps(unsupported)
    _ = try unsupportedPowercaps.describe(domain: 0).get()
    let before = unsupported.model.commandCount
    XCTAssertTrue(isUnsupported(unsupportedPowercaps.setCapNotifications(domain: 0, enabled: true)))
    XCTAssertTrue(
      isUnsupported(
        unsupportedPowercaps.setMeasurementNotifications(
          domain: 0, enabled: true, lowerThreshold: 0, upperThreshold: 1)))
    XCTAssertEqual(unsupported.model.commandCount, before)

    let synchronous = try await started { $0.hasEventChannel = false }
    let synchronousPowercaps = try powercaps(synchronous)
    XCTAssertTrue(isUnsupported(synchronousPowercaps.setCapNotifications(domain: 0, enabled: true)))
    XCTAssertTrue(
      isUnsupported(
        synchronousPowercaps.setMeasurementNotifications(
          domain: 0, enabled: true, lowerThreshold: 0, upperThreshold: 1)))

    // Thirty-six bytes leave room for only two payload words; even the
    // smaller version-2 measurement notification needs three.
    let narrow = try await started { $0.eventAreaBytes = 36 }
    let narrowPowercaps = try powercaps(narrow)
    XCTAssertTrue(isUnsupported(narrowPowercaps.setCapNotifications(domain: 0, enabled: true)))
    XCTAssertTrue(
      isUnsupported(
        narrowPowercaps.setMeasurementNotifications(
          domain: 0, enabled: true, lowerThreshold: 0, upperThreshold: 1)))
    XCTAssertEqual(narrow.model.findings, [])
  }

  func testUnsubscribedAndMalformedNotificationsAreNotQueued() async throws {
    let bench = try await started()
    let powercaps = try powercaps(bench)

    bench.model.emitPowercapCapChange(domain: 0)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(try powercaps.takeEvents().get(), PowercapEventDrain(events: [], dropped: 0))
    XCTAssertEqual(bench.driver.counters.unexpectedEvents, 1)

    try powercaps.setCapNotifications(domain: 0, enabled: true).get()
    bench.model.emitPowercapNotification(message: 0, payload: [0, 0])
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(try powercaps.takeEvents().get(), PowercapEventDrain(events: [], dropped: 0))
    XCTAssertTrue(bench.manager.journal.lines.contains { $0.contains("platform event not serviced") })
    XCTAssertEqual(bench.model.findings, [])
  }

  func testNotificationQueueIsBoundedAndReportsWholeDroppedEvents() async throws {
    let bench = try await started()
    let powercaps = try powercaps(bench)
    try powercaps.setCapNotifications(domain: 0, enabled: true).get()
    for _ in 0..<65 {
      bench.model.emitPowercapCapChange(domain: 0)
    }
    for _ in 0..<65 { bench.driver.eventInterruptDelivered() }
    let drain = try powercaps.takeEvents().get()
    XCTAssertEqual(drain.events.count, 64)
    XCTAssertEqual(drain.dropped, 1)
    XCTAssertEqual(bench.model.powercapNotifications, 65)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPowercapNotificationArrivingDuringCapWaitIsQueuedBeforeAnswer() async throws {
    let bench = try await started()
    let powercaps = try powercaps(bench)
    try powercaps.setCapNotifications(domain: 0, enabled: true).get()
    bench.model.change {
      $0.powercapDomains[0].cap = 1_500_000
      $0.powercapDomains[0].pai = 150_000
    }
    bench.model.emitPowercapCapChange(domain: 0, agent: 4)

    try powercaps.setCap(domain: 0, cap: 1_000_000).get()
    XCTAssertEqual(
      try powercaps.takeEvents().get(),
      PowercapEventDrain(
        events: [
          .capChanged(
            domain: 0, agent: 4, cap: 1_500_000,
            cappingAveragingIntervalMicroseconds: 150_000, limit: 0)
        ], dropped: 0))
    XCTAssertEqual(bench.model.powercapNotifications, 1)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.powercapDomains[0].history.last, "cap 1000000")
    XCTAssertEqual(bench.model.findings, [])
  }

  func testVersionThreeNotificationWithAnUnknownLimitIsHardwareEvidence() async throws {
    let bench = try await started(version: 0x3_0000)
    let powercaps = try powercaps(bench)
    try powercaps.setCapNotifications(domain: 0, enabled: true).get()
    bench.model.emitPowercapNotification(message: 0, payload: [0, 0, 500_000, 100_000, 7])
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(try powercaps.takeEvents().get(), PowercapEventDrain(events: [], dropped: 0))
    XCTAssertTrue(bench.manager.journal.lines.contains { $0.contains("platform event not serviced") })
    XCTAssertEqual(bench.model.findings, [])
  }
}
