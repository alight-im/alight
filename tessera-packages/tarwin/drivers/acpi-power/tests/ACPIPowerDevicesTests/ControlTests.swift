import ACPIPowerDevices
import TarwinDeviceKit
import XCTest

/// The runtime battery control methods over scripted firmware. These are
/// control operations rather than readings, so exact arguments, exact DWORD
/// answers and validation before AML invocation are the behavior under test.
final class ControlTests: XCTestCase {
  private func information() -> ACPIObject {
    .package([
      .integer(0), .integer(0), .integer(50000), .integer(45000), .integer(1),
      .integer(11100), .integer(4500), .integer(2250), .integer(312), .integer(95000),
      .integer(1000), .integer(250), .integer(60000), .integer(1000), .integer(10),
      .integer(10), .text(Array("TEST".utf8)), .text(Array("1".utf8)),
      .text(Array("LIon".utf8)), .text(Array("Tarwin".utf8)),
    ])
  }

  private func start(
    _ controls: [String: Result<ACPIObject, DriverError>]
  ) async throws -> (battery: ACPIBattery, firmware: Scripted, driver: ACPIBatteryDriver) {
    var objects: [String: Result<ACPIObject, DriverError>] = [
      "_STA": .success(.integer(0x1f)),
      "_BIX": .success(information()),
      "_BST": .success(.package([.integer(1), .integer(15000), .integer(22500), .integer(11400)])),
    ]
    for (method, object) in controls { objects[method] = object }
    let firmware = Scripted(objects)
    let environment = Environment()
    let manager = Manager(id: 500, properties: ["acpi.hid": .string("PNP0C0A")])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIBatteryDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    firmware.calls.removeAll()
    return (try XCTUnwrap(driver.unit), firmware, driver)
  }

  private func calls(_ firmware: Scripted, _ method: String) -> [[UInt64]] {
    firmware.calls.filter { $0.method == method }.map(\.arguments)
  }

  private func oscResponse(_ status: UInt32) -> Result<ACPIObject, DriverError> {
    var bytes: [UInt8] = []
    for shift in stride(from: 0, through: 24, by: 8) {
      bytes.append(UInt8(truncatingIfNeeded: status >> UInt32(shift)))
    }
    bytes += [0, 0, 0, 0]
    return .success(.buffer(bytes))
  }

  private let batteryOSCUUID: [UInt8] = [
    0x8b, 0xc7, 0x8f, 0xf1, 0x15, 0x0f, 0x78, 0x49,
    0xb7, 0x93, 0x53, 0xf8, 0x33, 0xa1, 0xd3, 0x5b,
  ]

  func testBatteryCapabilityNegotiationUsesExactOSCQueryAndActivation() async throws {
    let (battery, firmware, _) = try await start(["_OSC": oscResponse(0)])
    let negotiation = battery.capabilityNegotiation()
    XCTAssertTrue(negotiation.methodPresent)
    XCTAssertEqual(negotiation.declaredCapabilities, 5)
    XCTAssertEqual(negotiation.queryStatusBits, 0)
    XCTAssertEqual(negotiation.activationStatusBits, 0)
    XCTAssertTrue(negotiation.declaresRevisedGranularityDefinition)
    XCTAssertTrue(negotiation.declaresPowerDeliveryThresholdNotifications)
    XCTAssertTrue(negotiation.activationAccepted)

    XCTAssertEqual(firmware.objectCalls.count, 2)
    XCTAssertEqual(Array(firmware.sequence.prefix(2)), ["_OSC", "_OSC"])
    XCTAssertTrue((firmware.sequence.firstIndex(of: "_BIX") ?? 0) > 1)
    let query = firmware.objectCalls[0]
    XCTAssertEqual(query.method, "_OSC")
    XCTAssertEqual(
      query.arguments,
      [
        .buffer(batteryOSCUUID), .integer(1), .integer(2),
        .buffer([1, 0, 0, 0, 5, 0, 0, 0]),
      ])
    let activation = firmware.objectCalls[1]
    XCTAssertEqual(
      activation.arguments,
      [
        .buffer(batteryOSCUUID), .integer(1), .integer(2),
        .buffer([0, 0, 0, 0, 5, 0, 0, 0]),
      ])
  }

  func testCapabilityNotificationAndResumeRenegotiateBeforeRereading() async throws {
    let (battery, firmware, _) = try await start(["_OSC": oscResponse(0)])
    battery.notified(0x08)
    XCTAssertEqual(firmware.objectCalls.count, 4)
    XCTAssertTrue(calls(firmware, "_BIX").count == 1)

    firmware.objectCalls.removeAll()
    try battery.suspend().get()
    try battery.resume().get()
    XCTAssertEqual(firmware.objectCalls.count, 2)
    let resumed = Array(firmware.sequence.suffix(5))
    XCTAssertEqual(Array(resumed.prefix(3)), ["_OSC", "_OSC", "_STA"])
  }

  func testAbsentOrRefusedBatteryCapabilityNegotiationIsExact() async throws {
    let (battery, firmware, _) = try await start([:])
    XCTAssertEqual(battery.capabilityNegotiation(), .absent)
    XCTAssertTrue(firmware.objectCalls.isEmpty)

    let (refusedBattery, refusedFirmware, _) = try await start(["_OSC": oscResponse(4)])
    let refused = refusedBattery.capabilityNegotiation()
    XCTAssertTrue(refused.methodPresent)
    XCTAssertEqual(refused.queryStatusBits, 4)
    XCTAssertNil(refused.activationStatusBits)
    XCTAssertFalse(refused.activationAccepted)
    XCTAssertEqual(refusedFirmware.objectCalls.count, 1)
  }

  func testMalformedBatteryCapabilityNegotiationPreventsTheBatteryBeingOffered() async throws {
    var objects: [String: Result<ACPIObject, DriverError>] = [
      "_STA": .success(.integer(0x1f)), "_BIX": .success(information()),
      "_BST": .success(.package([.integer(0), .integer(0), .integer(0), .integer(0)])),
      "_OSC": .success(.integer(0)),
    ]
    var firmware = Scripted(objects)
    var environment = Environment()
    var manager = Manager(id: 501, properties: ["acpi.hid": .string("PNP0C0A")])
    environment.methods[manager.slotHandle] = firmware
    var driver = ACPIBatteryDriver(environment: environment)
    refused(await driver.start(context: DriverContext(backend: manager), restart: nil))
    XCTAssertNil(driver.unit)

    objects["_OSC"] = .success(.buffer([0x20, 0, 0, 0, 0, 0, 0, 0]))
    firmware = Scripted(objects)
    environment = Environment()
    manager = Manager(id: 502, properties: ["acpi.hid": .string("PNP0C0A")])
    environment.methods[manager.slotHandle] = firmware
    driver = ACPIBatteryDriver(environment: environment)
    refused(await driver.start(context: DriverContext(backend: manager), restart: nil))
    XCTAssertNil(driver.unit)
  }

  func testExtendedInformationPreservesExactMeasurementAndSwappingFields() throws {
    guard case .package(var elements) = information() else {
      return XCTFail("the information fixture is not a package")
    }
    elements[0] = .integer(1)
    elements.append(.integer(0x10))
    var parsed = try BatteryInformation(extended: elements)
    XCTAssertEqual(parsed.revision, 1)
    XCTAssertEqual(parsed.swappingCapability, 0x10)
    XCTAssertEqual(parsed.capacityGranularity1, 10)
    XCTAssertEqual(parsed.measurementAccuracy, 95000)
    XCTAssertEqual(parsed.maximumSamplingMilliseconds, 1000)
    XCTAssertEqual(parsed.minimumAveragingMilliseconds, 1000)

    // Cycle count is the one battery quantity that may use every DWORD
    // value other than the all-ones unknown marker.
    elements[8] = .integer(0xffff_fffe)
    parsed = try BatteryInformation(extended: elements)
    XCTAssertEqual(parsed.cycleCount, 0xffff_fffe)
    elements[8] = .integer(UInt64(UInt32.max))
    parsed = try BatteryInformation(extended: elements)
    XCTAssertNil(parsed.cycleCount)
  }

  func testExtendedInformationRejectsContradictoryMeasurementEvidence() throws {
    guard case .package(var elements) = information() else {
      return XCTFail("the information fixture is not a package")
    }
    elements[0] = .integer(2)
    XCTAssertThrowsError(try BatteryInformation(extended: elements))
    elements[0] = .integer(1)
    XCTAssertThrowsError(try BatteryInformation(extended: elements))
    elements[0] = .integer(0)
    XCTAssertThrowsError(try BatteryInformation(extended: elements + [.integer(0)]))
    elements[0] = .integer(1)
    elements.append(.integer(0x10))
    elements[20] = .integer(2)
    XCTAssertThrowsError(try BatteryInformation(extended: elements))
    elements.removeLast()
    elements[0] = .integer(0)

    elements[9] = .integer(100001)
    XCTAssertThrowsError(try BatteryInformation(extended: elements))
    elements[9] = .integer(95000)

    elements[10] = .integer(250)
    elements[11] = .integer(1000)
    XCTAssertThrowsError(try BatteryInformation(extended: elements))
    elements[10] = .integer(1000)
    elements[11] = .integer(250)

    elements[12] = .integer(999)
    elements[13] = .integer(1000)
    XCTAssertThrowsError(try BatteryInformation(extended: elements))
    elements[12] = .integer(60000)
    elements[13] = .integer(1000)

    elements[4] = .integer(2)
    XCTAssertThrowsError(try BatteryInformation(extended: elements))
  }

  func testExactQueryMethodsReturnExactDWORDsAndArguments() async throws {
    let (battery, firmware, _) = try await start([
      "_BCT": .success(.integer(3600)),
      "_BMA": .success(.integer(2)),
      "_BMS": .success(.integer(1)),
      "_BTM": .success(.integer(UInt64(UInt32.max))),
    ])

    XCTAssertEqual(try battery.chargeTime(toPercent: 96).get(), 3600)
    XCTAssertEqual(try battery.setMeasurementAveragingInterval(milliseconds: 250).get(), 2)
    XCTAssertEqual(try battery.setMeasurementSamplingTime(milliseconds: 1000).get(), 1)
    XCTAssertEqual(try battery.estimatedRuntime(atRate: 0).get(), UInt32.max)
    XCTAssertEqual(calls(firmware, "_BCT"), [[96]])
    XCTAssertEqual(calls(firmware, "_BMA"), [[250]])
    XCTAssertEqual(calls(firmware, "_BMS"), [[1000]])
    XCTAssertEqual(calls(firmware, "_BTM"), [[0]])
  }

  func testInputDomainsAreValidatedBeforeFirmwareIsInvoked() async throws {
    let (battery, firmware, _) = try await start([
      "_BCT": .success(.integer(1)), "_BMA": .success(.integer(0)),
      "_BMS": .success(.integer(0)), "_BMC": .success(.none),
      "_BTH": .success(.none), "_BTM": .success(.integer(1)), "_BTP": .success(.none),
    ])

    XCTAssertThrowsError(try battery.chargeTime(toPercent: 0).get())
    XCTAssertThrowsError(try battery.chargeTime(toPercent: 101).get())
    XCTAssertThrowsError(try battery.setMeasurementAveragingInterval(milliseconds: 0).get())
    XCTAssertThrowsError(try battery.setMeasurementSamplingTime(milliseconds: 0).get())
    XCTAssertThrowsError(try battery.setMaintenanceControl(0x10).get())
    XCTAssertThrowsError(try battery.setThermalThrottleLimit(percent: 101).get())
    XCTAssertThrowsError(try battery.estimatedRuntime(atRate: 0x8000_0000).get())
    XCTAssertThrowsError(try battery.setTripPoint(0x8000_0000).get())
    XCTAssertTrue(firmware.calls.isEmpty)
  }

  func testVoidMethodsMustReturnNothing() async throws {
    let (battery, firmware, _) = try await start([
      "_BMC": .success(.none), "_BTH": .success(.none), "_BTP": .success(.none),
    ])

    try battery.setMaintenanceControl(0x0f).get()
    try battery.setThermalThrottleLimit(percent: 100).get()
    try battery.setTripPoint(0x7fff_ffff).get()
    XCTAssertEqual(calls(firmware, "_BMC"), [[0x0f]])
    XCTAssertEqual(calls(firmware, "_BTH"), [[100]])
    XCTAssertEqual(calls(firmware, "_BTP"), [[0x7fff_ffff]])

    firmware.objects["_BMC"] = .success(.integer(0))
    firmware.objects["_BTH"] = .success(.integer(0))
    firmware.objects["_BTP"] = .success(.integer(0))
    XCTAssertThrowsError(try battery.setMaintenanceControl(0).get())
    XCTAssertThrowsError(try battery.setThermalThrottleLimit(percent: 0).get())
    XCTAssertThrowsError(try battery.setTripPoint(0).get())
  }

  func testMaintenanceDataIsExactAndFailsClosed() async throws {
    let (battery, firmware, _) = try await start([
      "_BMD": .success(
        .package([
          .integer(0x10), .integer(0x3f), .integer(20), .integer(30),
          .integer(UInt64(UInt32.max)),
        ]))
    ])

    let data = try battery.maintenanceData().get()
    XCTAssertEqual(data.statusBits, 0x10)
    XCTAssertEqual(data.capabilityBits, 0x3f)
    XCTAssertEqual(data.recalibrateCount, 20)
    XCTAssertEqual(data.quickRecalibrateSeconds, 30)
    XCTAssertEqual(data.slowRecalibrateSeconds, UInt32.max)
    XCTAssertEqual(calls(firmware, "_BMD"), [[]])

    firmware.objects["_BMD"] = .success(
      .package([.integer(0x80), .integer(0), .integer(0), .integer(0), .integer(0)]))
    XCTAssertThrowsError(try battery.maintenanceData().get())
    firmware.objects["_BMD"] = .success(
      .package([.integer(0), .integer(0x40), .integer(0), .integer(0), .integer(0)]))
    XCTAssertThrowsError(try battery.maintenanceData().get())
    firmware.objects["_BMD"] = .success(
      .package([.integer(0x3), .integer(0), .integer(0), .integer(0), .integer(0)]))
    XCTAssertThrowsError(try battery.maintenanceData().get())
    firmware.objects["_BMD"] = .success(
      .package([.integer(0x5), .integer(0), .integer(0), .integer(0), .integer(0)]))
    XCTAssertThrowsError(try battery.maintenanceData().get())
  }

  func testPowerCharacteristicsAndStateAreExactAndValidated() async throws {
    let (battery, _, _) = try await start([
      "_BPC": .success(.package([.integer(1), .integer(3), .integer(1000), .integer(2000)])),
      "_BPS": .success(
        .package([.integer(1), .integer(9000), .integer(10), .integer(5000), .integer(1000)])),
    ])

    let characteristics = try battery.powerCharacteristics().get()
    XCTAssertEqual(characteristics.thresholdSupportBits, 3)
    XCTAssertEqual(characteristics.maximumInstantaneousPeakPowerThreshold, 1000)
    XCTAssertEqual(characteristics.maximumSustainablePeakPowerThreshold, 2000)
    let state = try battery.powerState().get()
    XCTAssertEqual(state.instantaneousPeakPowerLevel, 9000)
    XCTAssertEqual(state.instantaneousPeakPowerMilliseconds, 10)
    XCTAssertEqual(state.sustainablePeakPowerLevel, 5000)
    XCTAssertEqual(state.sustainablePeakPowerMilliseconds, 1000)
  }

  func testPowerPackagesFailClosedOnRevisionAndReservedEvidence() async throws {
    let (battery, firmware, _) = try await start([
      "_BPC": .success(.package([.integer(2), .integer(3), .integer(1000), .integer(2000)])),
      "_BPS": .success(.package([.integer(2), .integer(0), .integer(0), .integer(0), .integer(0)])),
    ])
    XCTAssertThrowsError(try battery.powerCharacteristics().get())
    XCTAssertThrowsError(try battery.powerState().get())

    firmware.objects["_BPC"] = .success(
      .package([.integer(1), .integer(4), .integer(1000), .integer(2000)]))
    XCTAssertThrowsError(try battery.powerCharacteristics().get())
  }

  func testPowerThresholdIsCheckedAgainstBPCAndReturnsExactStatus() async throws {
    let (battery, firmware, _) = try await start([
      "_BPC": .success(.package([.integer(1), .integer(3), .integer(1000), .integer(2000)])),
      "_BPT": .success(.integer(4)),
    ])

    XCTAssertEqual(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .instantaneousPeakPower, value: 500)).get(),
      4)
    XCTAssertEqual(calls(firmware, "_BPT"), [[1, 1, 500]])
    XCTAssertThrowsError(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .instantaneousPeakPower, value: 1001)).get())
    XCTAssertThrowsError(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .sustainablePeakPower, value: 2001)).get())
    XCTAssertEqual(calls(firmware, "_BPT"), [[1, 1, 500]])

    XCTAssertEqual(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .clearAll, value: 0)).get(), 4)
    XCTAssertEqual(calls(firmware, "_BPT"), [[1, 1, 500], [1, 0, 0]])
    XCTAssertThrowsError(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .clearAll, value: 1)).get())
    XCTAssertEqual(calls(firmware, "_BPT"), [[1, 1, 500], [1, 0, 0]])
  }

  func testMaintenanceAndPowerStateNotificationsWakeClientsEvenWhenBSTIsUnchanged() async throws {
    let firmware = Scripted([
      "_STA": .success(.integer(0x1f)),
      "_BIX": .success(information()),
      "_BST": .success(.package([.integer(1), .integer(15000), .integer(22500), .integer(11400)])),
    ])
    let environment = Environment()
    let manager = Manager(id: 501, properties: ["acpi.hid": .string("PNP0C0A")])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIBatteryDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let battery = try XCTUnwrap(driver.unit)
    let signalled = environment.changes[manager.slotHandle] ?? 0
    firmware.calls = []

    battery.notified(0x80)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    let evaluationsBeforeEvents = firmware.calls.count
    battery.notified(0x82)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled + 1)
    battery.notified(0x83)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled + 2)
    XCTAssertTrue(calls(firmware, "_BIX").isEmpty)
    XCTAssertTrue(firmware.calls.count > evaluationsBeforeEvents)

    // Undefined device-specific values are not firmware evidence and are
    // ignored; 0x81 alone asks for static battery information again.
    let evaluationsBeforeUndefined = firmware.calls.count
    battery.notified(0x84)
    XCTAssertEqual(firmware.calls.count, evaluationsBeforeUndefined)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled + 2)
    battery.notified(0x81)
    XCTAssertEqual(calls(firmware, "_BIX").count, 1)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled + 2)
  }

  func testRuntimeNotificationWhileSuspendedWakesClientsOnResume() async throws {
    let firmware = Scripted([
      "_STA": .success(.integer(0x1f)),
      "_BIX": .success(information()),
      "_BST": .success(.package([.integer(1), .integer(15000), .integer(22500), .integer(11400)])),
    ])
    let environment = Environment()
    let manager = Manager(id: 502, properties: ["acpi.hid": .string("PNP0C0A")])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIBatteryDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let battery = try XCTUnwrap(driver.unit)
    let signalled = environment.changes[manager.slotHandle] ?? 0

    try await driver.suspend(target: .standby).get()
    battery.notified(0x82)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    try await driver.resume().get()
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled + 1)
  }

  func testUnsupportedPowerThresholdKindsAreNotProgrammed() async throws {
    let (battery, firmware, _) = try await start([
      "_BPC": .success(.package([.integer(1), .integer(1), .integer(1000), .integer(2000)])),
      "_BPT": .success(.integer(0)),
    ])

    XCTAssertThrowsError(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .sustainablePeakPower, value: 500)).get())
    XCTAssertTrue(calls(firmware, "_BPT").isEmpty)
    XCTAssertEqual(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .instantaneousPeakPower, value: 500)).get(),
      0)
    XCTAssertEqual(calls(firmware, "_BPT"), [[1, 1, 500]])
    XCTAssertEqual(
      try battery.setPowerThreshold(BatteryPowerThreshold(kind: .clearAll, value: 0)).get(), 0)
    XCTAssertEqual(calls(firmware, "_BPT"), [[1, 1, 500], [1, 0, 0]])
  }

  func testUnsupportedMethodsAreNotInventedAndControlsStopWithTheDriver() async throws {
    let (battery, firmware, driver) = try await start([:])
    XCTAssertThrowsError(try battery.chargeTime(toPercent: 50).get())
    XCTAssertThrowsError(try battery.maintenanceData().get())
    XCTAssertThrowsError(try battery.powerState().get())
    XCTAssertTrue(firmware.calls.isEmpty)

    try await driver.stop(reason: .removed).get()
    XCTAssertThrowsError(try battery.estimatedRuntime(atRate: 0).get()) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }
  }
}
