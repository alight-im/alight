import PlatformServices
import SCMISimulation
import XCTest

/// The platform-sensor family: discovery evidence is preserved in wire
/// units, readings have the protocol's exact shape, and resource indexes are
/// translated to sparse platform identifiers only at the channel boundary.
final class SensorTests: XCTestCase {
  private func sensorBoard(_ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in })
    -> SimulatedSCMIConfiguration
  {
    var configuration = board()
    var scalar = SimulatedSCMISensor(
      identifier: 7, name: "soc-temperature", type: .celsius, scale: -2,
      values: [2537], timestamps: [0x1234_5678_9abc_def0])
    scalar.tripPointCount = 2
    scalar.supportsAsynchronousReads = true
    scalar.supportsContinuousUpdateNotifications = true
    scalar.timestampExponent = -9
    scalar.updateIntervals = .discrete([
      PlatformSensorUpdateInterval(seconds: 1, exponent: 0),
      PlatformSensorUpdateInterval(seconds: 5, exponent: 0),
    ])
    scalar.powerMicrowatts = 70
    scalar.resolution = PlatformSensorResolution(value: 25, exponent: -3)
    scalar.range = PlatformSensorValueRange(minimum: -4000, maximum: 12_500)
    scalar.enabled = true
    scalar.timestamped = true
    scalar.configuredInterval = PlatformSensorUpdateInterval(seconds: 5, exponent: 0)

    var multi = SimulatedSCMISensor(
      identifier: 42, name: "power-rails-with-a-very-long-platform-name", type: .watts,
      scale: -3, values: [1500, -12], timestamps: [10, 20])
    multi.axes = [
      SimulatedSCMISensorAxis(
        identifier: 0x101, type: .watts, scale: -3, name: "vdd-core-axis-name-is-long",
        resolution: PlatformSensorResolution(value: 1, exponent: -3),
        range: PlatformSensorValueRange(minimum: -1000, maximum: 2500)),
      SimulatedSCMISensorAxis(identifier: 0x102, type: .watts, scale: -3, name: "vdd-io"),
    ]
    multi.enabled = true
    multi.supportsAsynchronousReads = true
    configuration.hasEventChannel = true
    configuration.sensors = [scalar, multi]
    configure(&configuration)
    return configuration
  }

  private func started(_ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in })
    async throws -> Bench
  {
    let bench = Bench(sensorBoard(configure))
    try await bench.start().get()
    return bench
  }

  func testDiscoveryPreservesExactSensorAndAxisEvidence() async throws {
    let bench = try await started { $0.entriesPerAnswer = 1 }
    let sensors = try bench.sensors
    XCTAssertEqual(sensors.sensorCount, 2)

    let scalar = try sensors.describe(sensor: 0).get()
    XCTAssertEqual(scalar.identifier, 7)
    XCTAssertEqual(scalar.name, "soc-temperature")
    XCTAssertEqual(scalar.type, .celsius)
    XCTAssertEqual(scalar.scale, -2)
    XCTAssertEqual(scalar.tripPointCount, 2)
    XCTAssertTrue(scalar.supportsAsynchronousReads)
    XCTAssertTrue(scalar.supportsContinuousUpdateNotifications)
    XCTAssertEqual(scalar.timestampExponent, -9)
    XCTAssertEqual(
      scalar.updateIntervals,
      .discrete([
        PlatformSensorUpdateInterval(seconds: 1, exponent: 0),
        PlatformSensorUpdateInterval(seconds: 5, exponent: 0),
      ]))
    XCTAssertEqual(scalar.powerMicrowatts, 70)
    XCTAssertEqual(scalar.resolution, PlatformSensorResolution(value: 25, exponent: -3))
    XCTAssertEqual(scalar.range, PlatformSensorValueRange(minimum: -4000, maximum: 12_500))

    let multi = try sensors.describe(sensor: 1).get()
    XCTAssertEqual(multi.identifier, 42)
    XCTAssertEqual(multi.name, "power-rails-with-a-very-long-platform-name")
    XCTAssertEqual(multi.axes.count, 2)
    XCTAssertEqual(multi.axes[0].identifier, 0x101)
    XCTAssertEqual(multi.axes[0].name, "vdd-core-axis-name-is-long")
    XCTAssertEqual(multi.axes[0].resolution, PlatformSensorResolution(value: 1, exponent: -3))
    XCTAssertEqual(multi.axes[0].range, PlatformSensorValueRange(minimum: -1000, maximum: 2500))
    XCTAssertEqual(multi.axes[1].name, "vdd-io")
    XCTAssertNil(multi.axes[1].resolution)
    XCTAssertEqual(bench.model.findings, [])

    // Immutable discovery is cached: repeating the two descriptions costs no
    // further wire traffic even though their first discovery was paginated.
    let (_, repeatedCommands) = bench.commands {
      _ = try? sensors.describe(sensor: 0).get()
      _ = try? sensors.describe(sensor: 1).get()
    }
    XCTAssertEqual(repeatedCommands, 0)
  }

  func testReadingsKeepScalarVectorValuesAndTimestampsExact() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(
      try sensors.read(sensor: 1).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 1500, timestamp: 10),
        PlatformSensorSample(value: -12, timestamp: 20),
      ]))
    XCTAssertEqual(bench.model.delayedResponses, 2)
    XCTAssertEqual(bench.model.eventInterrupts, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousReadsFallBackToSynchronousWithoutAnEventLane() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    let sensors = try bench.sensors
    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.eventInterrupts, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousReadsFallBackWhenTheEventKeyIsNotDistinct() async throws {
    let bench = Bench(sensorBoard(), eventKey: 71)
    try await bench.start().get()
    let sensors = try bench.sensors
    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousReadsFallBackWhenTheEventAreaCannotCarryTheReading() async throws {
    let bench = try await started { $0.eventAreaBytes = 48 }
    let sensors = try bench.sensors
    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testMalformedDelayedResponsesAreEvidenceAndDoNotJamTheEventLane() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    _ = try sensors.read(sensor: 0).get()

    bench.model.inject(.delayedOtherToken)
    XCTAssertTrue(isHardware(sensors.read(sensor: 0)))
    bench.model.inject(.delayedShort)
    XCTAssertTrue(isHardware(sensors.read(sensor: 0)))
    bench.model.inject(.delayedStatus(-2))
    XCTAssertTrue(isInvalid(sensors.read(sensor: 0)))

    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(bench.model.delayedResponses, 5)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testLateDelayedResponseIsDrainedInsteadOfPoisoningTheNextRead() async throws {
    let bench = Bench(sensorBoard())
    bench.environment.responseMicroseconds = 50
    try await bench.start().get()
    let sensors = try bench.sensors

    bench.model.inject(.delayedLate(nanoseconds: 55_000))
    switch sensors.read(sensor: 0) {
    case .failure(.deviceNotResponding): break
    default: XCTFail("a delayed response past the bounded wait must time out")
    }

    // The late answer is due five microseconds into this command's wait,
    // before the command's own ten-microsecond response. It is transport
    // evidence for the timed-out command, not corruption of this token.
    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(bench.model.delayedResponses, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testConfigurationAndTripPointUseSparseWireIdentifier() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    XCTAssertEqual(
      try sensors.configuration(sensor: 0).get(),
      PlatformSensorConfiguration(
        enabled: true, timestamped: true,
        updateInterval: PlatformSensorUpdateInterval(seconds: 5, exponent: 0),
        rounding: .automatic))
    try sensors.setConfiguration(
      sensor: 0,
      PlatformSensorConfiguration(
        enabled: true, timestamped: false,
        updateInterval: PlatformSensorUpdateInterval(seconds: 1, exponent: 0), rounding: .up)
    ).get()
    XCTAssertTrue(bench.model.sensors[0].enabled)
    XCTAssertFalse(bench.model.sensors[0].timestamped)
    XCTAssertEqual(
      bench.model.sensors[0].configuredInterval,
      PlatformSensorUpdateInterval(seconds: 1, exponent: 0))
    XCTAssertEqual(bench.model.sensors[0].rounding, .up)

    try sensors.setTripPoint(sensor: 0, point: 1, value: -0x0102_0304_0506_0708, direction: .both)
      .get()
    XCTAssertEqual(bench.model.sensors[0].history.last, "trip 1 -72623859790382856 direction 3")
    XCTAssertTrue(isInvalid(sensors.setTripPoint(sensor: 0, point: 2, value: 0, direction: .both)))
    XCTAssertTrue(isInvalid(sensors.describe(sensor: 2)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testDisabledOrUnsupportedOperationsAreExactRefusals() async throws {
    let bench = try await started {
      $0.sensors[0].enabled = false
      $0.sensors[0].configuredInterval = nil
    }
    let sensors = try bench.sensors
    XCTAssertTrue(isInvalid(sensors.read(sensor: 0)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testVersionTwoSensorReadsScalarAndAttributesInterval() async throws {
    let bench = try await started {
      $0.sensorVersion = 0x2_0000
      $0.sensors[0].updateIntervals = .discrete([
        PlatformSensorUpdateInterval(seconds: 2, exponent: 0)
      ])
      $0.sensors.removeLast()
    }
    let sensors = try bench.sensors
    let description = try sensors.describe(sensor: 0).get()
    XCTAssertEqual(
      description.updateIntervals,
      .discrete([PlatformSensorUpdateInterval(seconds: 2, exponent: 0)]))
    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [PlatformSensorSample(value: 2537)]))
    XCTAssertTrue(isUnsupported(sensors.configuration(sensor: 0)))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testMalformedSensorInventoryIsHardwareEvidence() async throws {
    let bench = try await started()
    bench.model.inject(.endlessList)
    switch try bench.sensors.describe(sensor: 0) {
    case .failure(.hardware): break
    default: XCTFail("an endless sensor inventory must become hardware evidence")
    }
  }

  func testSensorInventoryDoesNotScaleCommandCostWithResourceCount() async throws {
    let bench = try await started { configuration in
      for index in 0..<24 {
        var sensor = SimulatedSCMISensor(
          identifier: UInt32(100 + index), name: "extra-\(index)", type: .volts, scale: -6,
          values: [Int64(index)])
        sensor.enabled = true
        configuration.sensors.append(sensor)
      }
    }
    let sensors = try bench.sensors
    XCTAssertEqual(sensors.sensorCount, 26)
    XCTAssertEqual(try sensors.describe(sensor: 25).get().identifier, 123)
    XCTAssertEqual(
      try sensors.read(sensor: 25).get(),
      PlatformSensorReading(samples: [PlatformSensorSample(value: 23)]))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testNotificationSubscriptionsUseSparseIdentifiersAndExactWireControl() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    try sensors.setTripPointNotifications(sensor: 0, enabled: true).get()
    try sensors.setContinuousUpdateNotifications(sensor: 0, enabled: true).get()
    XCTAssertTrue(bench.model.sensors[0].tripPointNotifications)
    XCTAssertTrue(bench.model.sensors[0].continuousUpdateNotifications)
    XCTAssertEqual(
      bench.model.sensors[0].history.suffix(2),
      ["trip notifications 1", "update notifications 1"])

    try sensors.setTripPointNotifications(sensor: 0, enabled: false).get()
    try sensors.setContinuousUpdateNotifications(sensor: 0, enabled: false).get()
    XCTAssertFalse(bench.model.sensors[0].tripPointNotifications)
    XCTAssertFalse(bench.model.sensors[0].continuousUpdateNotifications)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testTripNotificationArrivingDuringDelayedReadIsQueuedBeforeAnswer() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    try sensors.setTripPointNotifications(sensor: 0, enabled: true).get()

    bench.model.emitSensorTripPoint(identifier: 7, point: 1, positive: true, agent: 9)
    XCTAssertEqual(
      try sensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(
      try sensors.takeEvents().get(),
      PlatformSensorEventDrain(
        events: [.tripPoint(sensor: 0, agent: 9, point: 1, crossing: .positive)], dropped: 0))
    XCTAssertEqual(try sensors.takeEvents().get(), PlatformSensorEventDrain(events: [], dropped: 0))
    XCTAssertEqual(bench.model.sensorNotifications, 1)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testContinuousUpdateNotificationIsServicedFromEventInterrupt() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    try sensors.setContinuousUpdateNotifications(sensor: 0, enabled: true).get()

    bench.model.emitSensorUpdate(identifier: 7, agent: 3)
    XCTAssertTrue(bench.model.eventInterruptAsserted)
    bench.driver.eventInterruptDelivered()
    XCTAssertFalse(bench.model.eventInterruptAsserted)
    XCTAssertEqual(bench.environment.eventLine.completions, 1)
    XCTAssertEqual(
      try sensors.takeEvents().get(),
      PlatformSensorEventDrain(
        events: [
          .continuousUpdate(
            sensor: 0, agent: 3,
            reading: PlatformSensorReading(samples: [
              PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
            ]))
        ], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testUnsubscribedNotificationIsUnexpectedRatherThanQueued() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    bench.model.emitSensorTripPoint(identifier: 7, point: 0, positive: false)
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(try sensors.takeEvents().get(), PlatformSensorEventDrain(events: [], dropped: 0))
    XCTAssertEqual(bench.driver.counters.unexpectedEvents, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testMalformedSubscribedNotificationIsHardwareEvidence() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    try sensors.setTripPointNotifications(sensor: 0, enabled: true).get()
    bench.model.emitSensorNotification(message: 0, payload: [0, 7])
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(try sensors.takeEvents().get(), PlatformSensorEventDrain(events: [], dropped: 0))
    XCTAssertTrue(bench.manager.journal.lines.contains { $0.contains("platform event not serviced") })
    XCTAssertEqual(bench.model.findings, [])

    bench.model.emitSensorNotification(message: 0, payload: [0, 7, 1 << 17])
    bench.driver.eventInterruptDelivered()
    XCTAssertEqual(try sensors.takeEvents().get(), PlatformSensorEventDrain(events: [], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testNotificationQueueIsBoundedAndReportsWholeDroppedEvents() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    try sensors.setTripPointNotifications(sensor: 0, enabled: true).get()
    for _ in 0..<65 {
      bench.model.emitSensorTripPoint(identifier: 7, point: 0, positive: false)
    }
    for _ in 0..<65 { bench.driver.eventInterruptDelivered() }
    let drain = try sensors.takeEvents().get()
    XCTAssertEqual(drain.events.count, 64)
    XCTAssertEqual(drain.dropped, 1)
    XCTAssertEqual(bench.model.sensorNotifications, 65)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSuspendedInterfaceDrainsEventLaneButFamilyWaitsForResume() async throws {
    let bench = try await started()
    let sensors = try bench.sensors
    try sensors.setTripPointNotifications(sensor: 0, enabled: true).get()
    try await bench.driver.suspend(target: .standby).get()

    bench.model.emitSensorTripPoint(identifier: 7, point: 1, positive: false)
    bench.driver.eventInterruptDelivered()
    XCTAssertTrue(isInvalid(sensors.takeEvents()))
    try await bench.driver.resume().get()
    XCTAssertEqual(
      try sensors.takeEvents().get(),
      PlatformSensorEventDrain(
        events: [.tripPoint(sensor: 0, agent: 0, point: 1, crossing: .negative)], dropped: 0))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testNotificationSubscriptionsRequireTheirCapabilitiesAndLane() async throws {
    let bench = try await started { configuration in
      configuration.sensors[0].supportsContinuousUpdateNotifications = false
    }
    let sensors = try bench.sensors
    try sensors.setTripPointNotifications(sensor: 0, enabled: true).get()
    XCTAssertTrue(isUnsupported(sensors.setContinuousUpdateNotifications(sensor: 0, enabled: true)))

    let synchronous = try await started { $0.hasEventChannel = false }
    let synchronousSensors = try synchronous.sensors
    XCTAssertTrue(
      isUnsupported(synchronousSensors.setTripPointNotifications(sensor: 0, enabled: true)))
    XCTAssertTrue(
      isUnsupported(synchronousSensors.setContinuousUpdateNotifications(sensor: 0, enabled: true)))

    // Two payload words can hold neither notification shape. The lane still
    // exists for discovery and synchronous fallback, but subscription is not
    // claimed when the platform could never deliver the event.
    let narrow = try await started { $0.eventAreaBytes = 36 }
    let narrowSensors = try narrow.sensors
    XCTAssertTrue(isUnsupported(narrowSensors.setTripPointNotifications(sensor: 0, enabled: true)))
    XCTAssertTrue(
      isUnsupported(narrowSensors.setContinuousUpdateNotifications(sensor: 0, enabled: true)))
    XCTAssertEqual(
      try narrowSensors.read(sensor: 0).get(),
      PlatformSensorReading(samples: [
        PlatformSensorSample(value: 2537, timestamp: 0x1234_5678_9abc_def0)
      ]))
    XCTAssertEqual(narrow.model.delayedResponses, 0)
  }

}
