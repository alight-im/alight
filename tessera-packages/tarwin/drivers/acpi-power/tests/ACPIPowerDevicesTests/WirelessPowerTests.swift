import ACPIPowerDevices
import TarwinDeviceKit
import XCTest

/// Wireless Power Calibration devices over scripted firmware: `_WPC`/`_WPP`
/// stay exact runtime evidence and Notify values become exact action-family
/// events rather than guessed radio operations.
final class WirelessPowerTests: XCTestCase {
  private func start(
    _ controls: [String: Result<ACPIObject, DriverError>] = [:]
  ) async throws -> (
    device: ACPIWirelessPowerCalibration, firmware: Scripted, environment: Environment,
    manager: Manager, driver: ACPIWirelessPowerCalibrationDriver
  ) {
    var objects: [String: Result<ACPIObject, DriverError>] = [
      "_WPC": .success(.integer(1)), "_WPP": .success(.integer(25)),
    ]
    for (method, object) in controls { objects[method] = object }
    let firmware = Scripted(objects)
    let environment = Environment()
    let manager = Manager(id: 800, properties: ["acpi.hid": .string("ACPI0014")])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIWirelessPowerCalibrationDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    firmware.calls.removeAll()
    return (try XCTUnwrap(driver.unit), firmware, environment, manager, driver)
  }

  private func calls(_ firmware: Scripted, _ method: String) -> [[UInt64]] {
    firmware.calls.filter { $0.method == method }.map(\.arguments)
  }

  func testControlStateAndPollingAreExact() async throws {
    let (device, firmware, _, _, _) = try await start()
    let reading = try device.refresh().get().reading
    XCTAssertEqual(reading.controlState, .interferenceMitigationControl)
    XCTAssertEqual(reading.pollingTenthsSeconds, 25)
    XCTAssertNil(reading.lastEvent)
    XCTAssertEqual(reading.eventSequence, 0)
    XCTAssertEqual(calls(firmware, "_WPC"), [[]])
    XCTAssertEqual(calls(firmware, "_WPP"), [[]])

    firmware.objects["_WPC"] = .success(.integer(2))
    firmware.objects["_WPP"] = .success(.integer(UInt64(UInt32.max)))
    let exact = try device.refresh().get().reading
    XCTAssertEqual(exact.controlState, .operationalBandChangeControl)
    XCTAssertEqual(exact.pollingTenthsSeconds, UInt32.max)
  }

  func testAbsentPollingObjectMeansNoPolling() async throws {
    let (device, firmware, _, _, _) = try await start(["_WPC": .success(.integer(0))])
    XCTAssertEqual(try device.reading().get().reading.controlState, .directProximityPowerControl)
    XCTAssertEqual(try device.reading().get().reading.pollingTenthsSeconds, 0)
    XCTAssertEqual(calls(firmware, "_WPP"), [])
  }

  func testMissingOrReservedControlStateFailsClosed() async throws {
    let firmware = Scripted([:])
    let environment = Environment()
    let manager = Manager(id: 801, properties: ["acpi.hid": .string("ACPI0014")])
    environment.methods[manager.slotHandle] = firmware
    let missing = ACPIWirelessPowerCalibrationDriver(environment: environment)
    let missingResult = await missing.start(context: DriverContext(backend: manager), restart: nil)
    XCTAssertThrowsError(try missingResult.get())
    XCTAssertNil(missing.unit)

    for control in [UInt64(0xff), 0x1_0000_0000] {
      let malformedFirmware = Scripted(["_WPC": .success(.integer(control))])
      let malformedEnvironment = Environment()
      let malformedManager = Manager(id: 802, properties: ["acpi.hid": .string("ACPI0014")])
      malformedEnvironment.methods[malformedManager.slotHandle] = malformedFirmware
      let malformed = ACPIWirelessPowerCalibrationDriver(environment: malformedEnvironment)
      let result = await malformed.start(
        context: DriverContext(backend: malformedManager), restart: nil)
      XCTAssertThrowsError(try result.get())
      XCTAssertNil(malformed.unit)
    }

    let (device, scripted, _, _, _) = try await start()
    scripted.objects["_WPC"] = .success(.integer(0xff))
    XCTAssertThrowsError(try device.refresh().get())
    XCTAssertEqual(scripted.calls.filter { $0.method == "_WPC" }.count, 1)
  }

  func testNotificationsCarryExactFamiliesAndSequenceEvenWhenMethodsAreUnchanged() async throws {
    let (device, _, environment, manager, _) = try await start()
    var signalled = environment.changes[manager.slotHandle] ?? 0
    let expected: [UInt64: WirelessPowerEventKind] = [
      0x80: .proximityPowerCalibration,
      0x81: .wifiBluetoothInterferenceMitigation,
      0x86: .wifiCellularInterferenceMitigation,
      0x91: .bluetoothCellularInterferenceMitigation,
    ]
    var sequence: UInt64 = 0
    for value in [UInt64(0x80), 0x81, 0x86, 0x91, 0x91] {
      device.notified(value)
      sequence += 1
      signalled += 1
      let reading = try device.reading().get().reading
      XCTAssertEqual(reading.lastEvent, expected[value])
      XCTAssertEqual(reading.eventSequence, sequence)
      XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    }

    for reserved in [UInt64(0x82), 0x85, 0x87, 0x90, 0x92, 0x95, 0x7f] {
      device.notified(reserved)
    }
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    XCTAssertEqual(try device.reading().get().reading.eventSequence, sequence)
  }

  func testNotificationWhileSuspendedIsReportedAfterResume() async throws {
    let (device, _, environment, manager, driver) = try await start()
    let signalled = environment.changes[manager.slotHandle] ?? 0
    try await driver.suspend(target: .standby).get()
    device.notified(0x86)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    try await driver.resume().get()
    let reading = try device.reading().get().reading
    XCTAssertEqual(reading.lastEvent, .wifiCellularInterferenceMitigation)
    XCTAssertEqual(reading.eventSequence, 1)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled + 1)
  }

  func testStoppedDeviceReadsNothing() async throws {
    let (device, firmware, _, _, driver) = try await start()
    try await driver.stop(reason: .removed).get()
    XCTAssertThrowsError(try device.refresh().get()) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }
    device.notified(0x80)
    XCTAssertTrue(firmware.calls.isEmpty)
  }
}
