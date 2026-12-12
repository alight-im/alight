import XCTest

@testable import TarwinPowerACPI

private func wakeBuffer(_ bytes: [UInt8]) -> [UInt8] {
  [0x11] + wakePackageLength(wakeInteger(UInt32(bytes.count)) + bytes)
}

private func oscDwordBytes(_ first: UInt32, _ second: UInt32) -> [UInt8] {
  [first, second].flatMap { value in
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }
}

final class AcpiBatteryControlTests: XCTestCase {
  private func objectInteger(_ acpi: inout Firmware, _ path: String) -> UInt64? {
    guard let node = acpi.lookup(Array(path.utf8)),
      case .success(.integer(let value)) = acpi.evaluate(node)
    else { return nil }
    return value
  }

  private func objectBuffer(_ acpi: inout Firmware, _ path: String) -> [UInt8]? {
    guard let node = acpi.lookup(Array(path.utf8)),
      case .success(.buffer(let value)) = acpi.evaluate(node)
    else { return nil }
    return value.bytes
  }

  private func batteryDevice(
    maintenanceStatus: UInt32 = 0x39, maintenanceCapabilities: UInt32 = 0x3f,
    powerCapabilities: UInt32 = 3, malformedMaintenance: Bool = false,
    oscStatus: UInt32 = 0, oscReturnedCapabilities: UInt32 = 0xa5a5_5a5a,
    malformedOscAnswer: Bool = false
  ) -> [UInt8] {
    var body = wakeMethod0("_BST", returning: wakePackage([
      wakeInteger(2), wakeInteger(100), wakeInteger(4_000), wakeInteger(12_000),
    ]))
    body += wakeName("BMAV", wakeInteger(0xaaaa_0001))
    body += wakeMethod(
      "_BMA", argumentCount: 1,
      body: wakeStoreArgument(0, to: "BMAV") + wakeReturn(wakeInteger(2)))
    body += wakeName("BMSV", wakeInteger(0xaaaa_0002))
    body += wakeMethod(
      "_BMS", argumentCount: 1,
      body: wakeStoreArgument(0, to: "BMSV") + wakeReturn(wakeInteger(1)))
    body += wakeMethod0(
      "_BMD",
      returning: wakePackage([
        wakeInteger(malformedMaintenance ? 0x2b : maintenanceStatus),
        wakeInteger(maintenanceCapabilities), wakeInteger(7), wakeInteger(3_600),
        wakeInteger(21_600),
      ]))
    body += wakeName("BMCV", wakeInteger(0xaaaa_0003))
    body += wakeMethod(
      "_BMC", argumentCount: 1, body: wakeStoreArgument(0, to: "BMCV"))
    body += wakeMethod0(
      "_BPC",
      returning: wakePackage([
        wakeInteger(1), wakeInteger(powerCapabilities), wakeInteger(55_000), wakeInteger(35_000),
      ]))
    body += wakeMethod0(
      "_BPS",
      returning: wakePackage([
        wakeInteger(1), wakeInteger(50_000), wakeInteger(10), wakeInteger(30_000),
        wakeInteger(30),
      ]))
    body += wakeName("BTRV", wakeInteger(0xaaaa_0004))
    body += wakeName("BTTY", wakeInteger(0xaaaa_0005))
    body += wakeName("BTVA", wakeInteger(0xaaaa_0006))
    body += wakeMethod(
      "_BPT", argumentCount: 3,
      body: wakeStoreArgument(0, to: "BTRV") + wakeStoreArgument(1, to: "BTTY")
        + wakeStoreArgument(2, to: "BTVA") + wakeReturn(wakeInteger(3)))
    body += wakeName("BTHV", wakeInteger(0xaaaa_0007))
    body += wakeMethod(
      "_BTH", argumentCount: 1, body: wakeStoreArgument(0, to: "BTHV"))
    body += wakeMethod(
      "_BCT", argumentCount: 1,
      body: wakeReturn(wakeInteger(0xffff_fffe)))
    body += wakeMethod(
      "_BTM", argumentCount: 1,
      body: wakeReturn(wakeInteger(0xffff_ffff)))
    body += wakeName("BTPV", wakeInteger(0xaaaa_0008))
    body += wakeMethod(
      "_BTP", argumentCount: 1, body: wakeStoreArgument(0, to: "BTPV"))
    body += wakeName("OUID", wakeBuffer([UInt8](repeating: 0, count: 16)))
    body += wakeName("OREV", wakeInteger(0xaaaa_0009))
    body += wakeName("OCNT", wakeInteger(0xaaaa_000a))
    body += wakeName("OCAP", wakeBuffer([UInt8](repeating: 0, count: 8)))
    let oscAnswer = malformedOscAnswer
      ? wakeInteger(1) : wakeBuffer(oscDwordBytes(oscStatus, oscReturnedCapabilities))
    body += wakeMethod(
      "_OSC", argumentCount: 4,
      body: wakeStoreArgument(0, to: "OUID") + wakeStoreArgument(1, to: "OREV")
        + wakeStoreArgument(2, to: "OCNT") + wakeStoreArgument(3, to: "OCAP")
        + wakeReturn(oscAnswer))
    return wakeDevice("BAT0", body)
  }

  func testControlMethodsPassArgumentsAndPreserveExactResults() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryDevice()))
    let battery = try XCTUnwrap(acpi.lookup(Array("\\_SB.BAT0".utf8)))

    XCTAssertEqual(
      try acpiBatteryChargeTime(&acpi, battery: battery, chargeLevelPercent: 87).get(),
      0xffff_fffe)
    XCTAssertEqual(
      try acpiBatterySetMeasurementAveraging(&acpi, battery: battery, intervalMilliseconds: 20)
        .get(), 2)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BMAV"), 20)
    XCTAssertEqual(
      try acpiBatterySetMeasurementSampling(&acpi, battery: battery, samplingMilliseconds: 40)
        .get(), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BMSV"), 40)

    let maintenance = try acpiBatteryMaintenanceData(&acpi, battery: battery).get()
    XCTAssertEqual(maintenance.statusBits, 0x39)
    XCTAssertTrue(maintenance.calibrationRunning)
    XCTAssertTrue(maintenance.recalibrationRequested)
    XCTAssertTrue(maintenance.standbySpeedsCalibration)
    XCTAssertEqual(maintenance.recalibrateCount, 7)
    XCTAssertEqual(maintenance.quickRecalibrateSeconds, 3_600)
    XCTAssertEqual(maintenance.slowRecalibrateSeconds, 21_600)

    try acpiBatteryMaintenanceControl(&acpi, battery: battery, controlBits: 6).get()
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BMCV"), 6)

    let characteristics = try acpiBatteryPowerCharacteristics(&acpi, battery: battery).get()
    XCTAssertEqual(characteristics.maximumInstantaneousPeakPowerThreshold, 55_000)
    XCTAssertEqual(characteristics.maximumSustainablePeakPowerThreshold, 35_000)
    XCTAssertTrue(characteristics.supportsInstantaneousPeakThreshold)
    XCTAssertTrue(characteristics.supportsSustainablePeakThreshold)

    let state = try acpiBatteryPowerState(&acpi, battery: battery).get()
    XCTAssertEqual(state.instantaneousPeakPowerLevel, 50_000)
    XCTAssertEqual(state.instantaneousPeakPowerMilliseconds, 10)
    XCTAssertEqual(state.sustainablePeakPowerLevel, 30_000)
    XCTAssertEqual(state.sustainablePeakPowerMilliseconds, 30)

    XCTAssertEqual(
      try acpiBatterySetPowerThreshold(
        &acpi, battery: battery, threshold: .instantaneousPeakPower, value: 44_000,
        maximum: characteristics.maximumInstantaneousPeakPowerThreshold
      ).get(), 3)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTRV"), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTTY"), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTVA"), 44_000)

    try acpiBatterySetThrottleLimit(&acpi, battery: battery, percent: 70).get()
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTHV"), 70)
    XCTAssertEqual(
      try acpiBatteryTime(&acpi, battery: battery, dischargeRate: 0).get(), 0xffff_ffff)
    try acpiBatterySetTripPoint(&acpi, battery: battery, capacity: 1_234).get()
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTPV"), 1_234)
  }

  func testBatteryOscSendsExactUuidRevisionCountCapabilitiesAndPreservesReturn() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryDevice()))
    let battery = try XCTUnwrap(acpi.lookup(Array("\\_SB.BAT0".utf8)))
    let support = AcpiBatteryOscSupport(
      revisedGranularity: true, wakeOnLowBatteryUserPreference: true,
      powerDeliveryCapabilityThresholdNotifications: true)
    XCTAssertEqual(support.capabilityBits, 7)

    let result = try acpiBatteryOscCapabilities(
      &acpi, battery: battery, query: true, support: support).get()
    XCTAssertEqual(result.statusBits, 0)
    XCTAssertFalse(result.oscFailed)
    XCTAssertFalse(result.unrecognizedUUID)
    XCTAssertFalse(result.unrecognizedRevision)
    XCTAssertFalse(result.capabilitiesMasked)
    XCTAssertEqual(result.returnedCapabilityBits, 0xa5a5_5a5a)

    XCTAssertEqual(
      objectBuffer(&acpi, "\\_SB.BAT0.OUID"),
      [0x8b, 0xc7, 0x8f, 0xf1, 0x15, 0x0f, 0x78, 0x49,
        0xb7, 0x93, 0x53, 0xf8, 0x33, 0xa1, 0xd3, 0x5b])
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.OREV"), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.OCNT"), 2)
    XCTAssertEqual(objectBuffer(&acpi, "\\_SB.BAT0.OCAP"), [1, 0, 0, 0, 7, 0, 0, 0])

    _ = try acpiBatteryOscCapabilities(
      &acpi, battery: battery, query: false,
      support: AcpiBatteryOscSupport(
        revisedGranularity: true, wakeOnLowBatteryUserPreference: false,
        powerDeliveryCapabilityThresholdNotifications: false)).get()
    XCTAssertEqual(objectBuffer(&acpi, "\\_SB.BAT0.OCAP"), [0, 0, 0, 0, 1, 0, 0, 0])
  }

  func testBatteryOscErrorBitsAreExactAndMalformedAnswersAreRefused() throws {
    for (status, failed, unknownUUID, unknownRevision, masked) in [
      (UInt32(2), true, false, false, false),
      (UInt32(4), false, true, false, false),
      (UInt32(8), false, false, true, false),
      (UInt32(0x10), false, false, false, true),
    ] {
      var acpi = loaded(wakeDefinitionBlock(batteryDevice(oscStatus: status)))
      let battery = try XCTUnwrap(acpi.lookup(Array("\\_SB.BAT0".utf8)))
      let result = try acpiBatteryOscCapabilities(
        &acpi, battery: battery, query: false,
        support: AcpiBatteryOscSupport(
          revisedGranularity: false, wakeOnLowBatteryUserPreference: false,
          powerDeliveryCapabilityThresholdNotifications: false)).get()
      XCTAssertEqual(result.statusBits, status)
      XCTAssertEqual(result.oscFailed, failed)
      XCTAssertEqual(result.unrecognizedUUID, unknownUUID)
      XCTAssertEqual(result.unrecognizedRevision, unknownRevision)
      XCTAssertEqual(result.capabilitiesMasked, masked)
    }

    var reserved = loaded(wakeDefinitionBlock(batteryDevice(oscStatus: 1)))
    let reservedBattery = try XCTUnwrap(reserved.lookup(Array("\\_SB.BAT0".utf8)))
    XCTAssertEqual(
      acpiBatteryOscCapabilities(
        &reserved, battery: reservedBattery, query: false,
        support: AcpiBatteryOscSupport(
          revisedGranularity: false, wakeOnLowBatteryUserPreference: false,
          powerDeliveryCapabilityThresholdNotifications: false)),
      .failure(.malformedBattery))

    var wrongType = loaded(wakeDefinitionBlock(batteryDevice(malformedOscAnswer: true)))
    let wrongTypeBattery = try XCTUnwrap(wrongType.lookup(Array("\\_SB.BAT0".utf8)))
    XCTAssertEqual(
      acpiBatteryOscCapabilities(
        &wrongType, battery: wrongTypeBattery, query: false,
        support: AcpiBatteryOscSupport(
          revisedGranularity: false, wakeOnLowBatteryUserPreference: false,
          powerDeliveryCapabilityThresholdNotifications: false)),
      .failure(.malformedBattery))
  }

  func testInvalidInputsFailClosedBeforeFirmwareMutation() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryDevice()))
    let battery = try XCTUnwrap(acpi.lookup(Array("\\_SB.BAT0".utf8)))

    XCTAssertEqual(
      acpiBatteryChargeTime(&acpi, battery: battery, chargeLevelPercent: 0), .failure(.invalidInput))
    XCTAssertEqual(
      acpiBatterySetMeasurementAveraging(&acpi, battery: battery, intervalMilliseconds: 0),
      .failure(.invalidInput))
    XCTAssertEqual(
      acpiBatteryMaintenanceControl(&acpi, battery: battery, controlBits: 0x10).failure,
      .invalidInput)
    XCTAssertEqual(
      acpiBatterySetPowerThreshold(
        &acpi, battery: battery, threshold: .instantaneousPeakPower, value: 56_000,
        maximum: 55_000), .failure(.invalidInput))
    XCTAssertEqual(
      acpiBatterySetPowerThreshold(
        &acpi, battery: battery, threshold: .clearAll, value: 1, maximum: nil),
      .failure(.invalidInput))
    XCTAssertEqual(
      acpiBatterySetThrottleLimit(&acpi, battery: battery, percent: 101).failure, .invalidInput)
    XCTAssertEqual(
      acpiBatteryTime(&acpi, battery: battery, dischargeRate: 0x8000_0000),
      .failure(.invalidInput))
    XCTAssertEqual(
      acpiBatterySetTripPoint(&acpi, battery: battery, capacity: 0x8000_0000).failure,
      .invalidInput)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BMAV"), 0xaaaa_0001)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BMCV"), 0xaaaa_0003)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTVA"), 0xaaaa_0006)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTHV"), 0xaaaa_0007)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.BAT0.BTPV"), 0xaaaa_0008)
  }

  func testMalformedMaintenanceEvidenceIsRejected() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryDevice(malformedMaintenance: true)))
    let battery = try XCTUnwrap(acpi.lookup(Array("\\_SB.BAT0".utf8)))
    XCTAssertEqual(
      acpiBatteryMaintenanceData(&acpi, battery: battery), .failure(.malformedBattery))
  }

  func testMissingControlIsAbsent() throws {
    var acpi = loaded(wakeDefinitionBlock(wakeDevice("BAT0", [])))
    let battery = try XCTUnwrap(acpi.lookup(Array("\\_SB.BAT0".utf8)))
    XCTAssertEqual(
      acpiBatteryChargeTime(&acpi, battery: battery, chargeLevelPercent: 80), .failure(.absent))
    XCTAssertEqual(
      acpiBatteryPowerCharacteristics(&acpi, battery: battery), .failure(.absent))
  }
}
