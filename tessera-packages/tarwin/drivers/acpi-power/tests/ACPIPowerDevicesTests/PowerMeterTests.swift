import ACPIPowerDevices
import TarwinDeviceKit
import XCTest

/// ACPI power-meter runtime behavior over scripted firmware: static `_PMC`
/// evidence is fail-closed, runtime DWORDs remain exact and controls are
/// validated before AML runs.
final class PowerMeterTests: XCTestCase {
  private func capabilitiesPackage(
    supported: UInt64 = 0x0f, unit: UInt64 = 0, type: UInt64 = 1,
    accuracy: UInt64 = 80_000, minimumAveraging: UInt64 = 100,
    maximumAveraging: UInt64 = 1_000, configurable: UInt64 = UInt64(UInt32.max),
    minimumLimit: UInt64 = 1_000, maximumLimit: UInt64 = 100_000
  ) -> ACPIObject {
    .package([
      .integer(supported), .integer(unit), .integer(type), .integer(accuracy),
      .integer(50), .integer(minimumAveraging), .integer(maximumAveraging),
      .integer(250), .integer(configurable), .integer(minimumLimit), .integer(maximumLimit),
      .text(Array("meter-model".utf8)), .text(Array("meter-serial".utf8)),
      .text(Array("meter-oem".utf8)),
    ])
  }

  private func make(
    _ objects: [String: Result<ACPIObject, DriverError>]
  ) -> (driver: ACPIPowerMeterDriver, firmware: Scripted, environment: Environment, manager: Manager) {
    let firmware = Scripted(objects)
    let environment = Environment()
    let manager = Manager(id: 700, properties: ["acpi.hid": .string("ACPI000D")])
    environment.methods[manager.slotHandle] = firmware
    return (ACPIPowerMeterDriver(environment: environment), firmware, environment, manager)
  }

  private func start(
    _ controls: [String: Result<ACPIObject, DriverError>] = [:]
  ) async throws -> (
    meter: ACPIPowerMeter, firmware: Scripted, environment: Environment, manager: Manager,
    driver: ACPIPowerMeterDriver
  ) {
    var objects: [String: Result<ACPIObject, DriverError>] = [
      "_PMC": .success(capabilitiesPackage()),
      "_PMD": .success(.package([.reference("\\_SB"), .reference("\\_SB.PCI0")])),
      "_PMM": .success(.integer(42000)),
      "_GAI": .success(.integer(500)),
      "_GHL": .success(.integer(60000)),
      "_PTP": .success(.integer(1)),
      "_PAI": .success(.integer(2)),
      "_SHL": .success(.integer(3)),
    ]
    for (method, object) in controls { objects[method] = object }
    let (driver, firmware, environment, manager) = make(objects)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    firmware.calls.removeAll()
    return (try XCTUnwrap(driver.unit), firmware, environment, manager, driver)
  }

  private func calls(_ firmware: Scripted, _ method: String) -> [[UInt64]] {
    firmware.calls.filter { $0.method == method }.map(\.arguments)
  }

  func testStaticCapabilitiesAreExact() async throws {
    let (meter, _, _, _, _) = try await start()
    let capabilities = try meter.capabilities().get()
    XCTAssertEqual(capabilities.supportedCapabilityBits, 0x0f)
    XCTAssertEqual(capabilities.measurementType, .output)
    XCTAssertEqual(capabilities.measurementAccuracy, 80_000)
    XCTAssertEqual(capabilities.measurementSamplingMilliseconds, 50)
    XCTAssertEqual(capabilities.minimumAveragingMilliseconds, 100)
    XCTAssertEqual(capabilities.maximumAveragingMilliseconds, 1_000)
    XCTAssertEqual(capabilities.hysteresisMargin, 250)
    XCTAssertTrue(capabilities.hardwareLimitConfigurable)
    XCTAssertEqual(capabilities.minimumHardwareLimit, 1_000)
    XCTAssertEqual(capabilities.maximumHardwareLimit, 100_000)
    XCTAssertEqual(capabilities.model, Array("meter-model".utf8))
    XCTAssertEqual(capabilities.serial, Array("meter-serial".utf8))
    XCTAssertEqual(capabilities.oem, Array("meter-oem".utf8))
    XCTAssertEqual(try meter.meteredDevices().get(), ["\\_SB", "\\_SB.PCI0"])
  }

  func testMalformedCapabilitiesKeepTheDeviceFromBeingOffered() async throws {
    let invalid = [
      capabilitiesPackage(unit: 1),
      capabilitiesPackage(supported: 0x10),
      capabilitiesPackage(type: 2),
      capabilitiesPackage(accuracy: 100_001),
      capabilitiesPackage(minimumAveraging: 1_001),
      capabilitiesPackage(configurable: 1),
      capabilitiesPackage(minimumLimit: 100_001),
      .package([.integer(0)]),
    ]
    for object in invalid {
      let (driver, _, _, manager) = make(["_PMC": .success(object)])
      let result = await driver.start(context: DriverContext(backend: manager), restart: nil)
      XCTAssertThrowsError(try result.get())
      XCTAssertNil(driver.unit)
    }
  }

  func testMalformedMeteredDevicesKeepTheDeviceFromBeingOffered() async throws {
    for object in [ACPIObject.package([]), .package([.integer(1)]), .package([.reference("")])] {
      let (driver, _, _, manager) = make([
        "_PMC": .success(capabilitiesPackage()), "_PMD": .success(object),
      ])
      let result = await driver.start(context: DriverContext(backend: manager), restart: nil)
      XCTAssertThrowsError(try result.get())
      XCTAssertNil(driver.unit)
    }
  }

  func testMeasurementAndRuntimeQueriesPreserveExactDWORDs() async throws {
    let (meter, firmware, _, _, _) = try await start([
      "_PMM": .success(.integer(UInt64(UInt32.max))),
      "_GAI": .success(.integer(UInt64(UInt32.max))),
      "_GHL": .success(.integer(UInt64(UInt32.max))),
    ])
    let reading = try meter.refresh().get()
    XCTAssertEqual(reading.reading.measurementMilliwatts, UInt32.max)
    XCTAssertTrue(reading.reading.measurementIsUnavailable)
    XCTAssertEqual(try meter.averagingInterval().get(), UInt32.max)
    XCTAssertEqual(try meter.hardwareLimit().get(), UInt32.max)
    XCTAssertEqual(calls(firmware, "_PMM"), [[]])
    XCTAssertEqual(calls(firmware, "_GAI"), [[]])
    XCTAssertEqual(calls(firmware, "_GHL"), [[]])
  }

  func testControlsPassExactArgumentsAndReturnExactStatusDWORDs() async throws {
    let (meter, firmware, _, _, _) = try await start()
    XCTAssertEqual(try meter.setTripPoints(upper: 50_000, lower: 40_000).get(), 1)
    XCTAssertEqual(try meter.setAveragingInterval(milliseconds: 500).get(), 2)
    XCTAssertEqual(try meter.setHardwareLimit(60_000).get(), 3)
    XCTAssertEqual(calls(firmware, "_PTP"), [[50_000, 40_000]])
    XCTAssertEqual(calls(firmware, "_PAI"), [[500]])
    XCTAssertEqual(calls(firmware, "_SHL"), [[60_000]])
  }

  func testControlInputsAndCapabilitiesAreValidatedBeforeFirmwareIsInvoked() async throws {
    let (meter, firmware, _, _, _) = try await start()
    XCTAssertThrowsError(try meter.setTripPoints(upper: 39_999, lower: 40_000).get())
    XCTAssertThrowsError(try meter.setAveragingInterval(milliseconds: 99).get())
    XCTAssertThrowsError(try meter.setAveragingInterval(milliseconds: 1_001).get())
    XCTAssertThrowsError(try meter.setHardwareLimit(999).get())
    XCTAssertThrowsError(try meter.setHardwareLimit(100_001).get())
    XCTAssertTrue(firmware.calls.isEmpty)

    // A read-only hardware limit cannot be programmed locally even when
    // `_SHL` happens to exist in firmware.
    firmware.objects["_PMC"] = .success(capabilitiesPackage(configurable: 0))
    meter.notified(0x80)
    firmware.calls.removeAll()
    XCTAssertThrowsError(try meter.setHardwareLimit(60_000).get())
    XCTAssertTrue(firmware.calls.isEmpty)
  }

  func testUnsupportedRuntimeFeaturesAreNotInvented() async throws {
    let (meter, firmware, _, _, _) = try await start([
      "_PMC": .success(capabilitiesPackage(supported: 0)),
      "_PMM": .failure(.unsupported("missing")),
      "_GHL": .success(.integer(0)),
      "_PTP": .success(.integer(0)),
      "_SHL": .success(.integer(0)),
    ])
    XCTAssertNil(try meter.reading().get().reading.measurementMilliwatts)
    XCTAssertThrowsError(try meter.hardwareLimit().get())
    XCTAssertThrowsError(try meter.setTripPoints(upper: 1, lower: 1).get())
    XCTAssertThrowsError(try meter.setHardwareLimit(1_000).get())
    XCTAssertTrue(firmware.calls.isEmpty)
  }

  func testRuntimeNotificationsWakeClientsEvenWhenMeasurementIsUnchanged() async throws {
    let (meter, _, environment, manager, driver) = try await start()
    var signalled = environment.changes[manager.slotHandle] ?? 0
    let expected: [UInt64: PowerMeterEventKind] = [
      0x81: .measurementOutsideTripPoints,
      0x82: .hardwareLimitChanged,
      0x83: .hardwareLimitEnforced,
      0x84: .averagingIntervalChanged,
    ]
    var sequence: UInt64 = 0
    for value in [UInt64(0x81), 0x82, 0x83, 0x84, 0x84] {
      meter.notified(value)
      sequence += 1
      signalled += 1
      let reading = try meter.reading().get().reading
      XCTAssertEqual(reading.lastEvent, expected[value])
      XCTAssertEqual(reading.eventSequence, sequence)
      XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    }
    meter.notified(0x7f)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    XCTAssertEqual(try meter.reading().get().reading.eventSequence, sequence)

    try await driver.suspend(target: .standby).get()
    meter.notified(0x81)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    try await driver.resume().get()
    signalled += 1
    let resumed = try meter.reading().get().reading
    XCTAssertEqual(resumed.lastEvent, .measurementOutsideTripPoints)
    XCTAssertEqual(resumed.eventSequence, sequence + 1)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
  }

  func testCapabilitiesNotificationRevalidatesPMCAndFailsClosed() async throws {
    let (meter, firmware, _, _, _) = try await start()
    firmware.objects["_PMC"] = .success(capabilitiesPackage(unit: 1))
    meter.notified(0x80)
    XCTAssertThrowsError(try meter.refresh().get())
    XCTAssertThrowsError(try meter.setAveragingInterval(milliseconds: 500).get())
  }

  func testStoppedMeterControlsAnswerNothing() async throws {
    let (meter, firmware, _, _, driver) = try await start()
    try await driver.stop(reason: .removed).get()
    XCTAssertThrowsError(try meter.averagingInterval().get()) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }
    XCTAssertThrowsError(try meter.setAveragingInterval(milliseconds: 500).get())
    XCTAssertTrue(firmware.calls.isEmpty)
  }
}
