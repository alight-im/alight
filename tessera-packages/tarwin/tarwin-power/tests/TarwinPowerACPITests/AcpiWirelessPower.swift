import TarwinFirmware
import XCTest

@testable import TarwinPowerACPI

final class AcpiWirelessPowerTests: XCTestCase {
  private func device(control: UInt32 = 1, polling: UInt32? = 5) -> [UInt8] {
    var body = wakeName("_HID", wakeString("ACPI0014"))
    body += wakeMethod0("_WPC", returning: wakeInteger(control))
    if let polling { body += wakeMethod0("_WPP", returning: wakeInteger(polling)) }
    return wakeDevice("WPC0", body)
  }

  func testControlAndPollingEvidenceIsExact() throws {
    var acpi = loaded(wakeDefinitionBlock(device()))
    let node = try XCTUnwrap(acpi.lookup(Array("\\_SB.WPC0".utf8)))
    XCTAssertEqual(
      try acpiWirelessPowerControlState(&acpi, device: node).get(),
      .interferenceMitigationControl)
    XCTAssertEqual(try acpiWirelessPowerPollingTenthsSeconds(&acpi, device: node).get(), 5)
  }

  func testScanFindsOnlyValidAcpi0014DevicesAtomically() throws {
    var acpi = loaded(wakeDefinitionBlock(device()))
    let nodes = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
    defer { nodes.deallocate() }
    XCTAssertEqual(try acpiWirelessPowerDevices(&acpi, devices: nodes).get(), 1)
    XCTAssertEqual(nodes[0], acpi.lookup(Array("\\_SB.WPC0".utf8)))

    var malformed = loaded(wakeDefinitionBlock(device(control: 0xff, polling: nil)))
    XCTAssertEqual(acpiWirelessPowerDevices(&malformed, devices: nodes).failure, .malformedWirelessPower)
  }

  func testAbsentPollingIsTheSpecifiedNoPollEncoding() throws {
    var acpi = loaded(wakeDefinitionBlock(device(polling: nil)))
    let node = try XCTUnwrap(acpi.lookup(Array("\\_SB.WPC0".utf8)))
    XCTAssertEqual(try acpiWirelessPowerPollingTenthsSeconds(&acpi, device: node).get(), 0)
  }

  func testReservedControlAndMissingRequiredObjectFailClosed() throws {
    var reserved = loaded(wakeDefinitionBlock(device(control: 0xff, polling: nil)))
    let reservedNode = try XCTUnwrap(reserved.lookup(Array("\\_SB.WPC0".utf8)))
    XCTAssertEqual(
      acpiWirelessPowerControlState(&reserved, device: reservedNode),
      .failure(.malformedWirelessPower))
    XCTAssertEqual(
      acpiWirelessPowerPollingTenthsSeconds(&reserved, device: reservedNode),
      .failure(.malformedWirelessPower))

    var missing = loaded(wakeDefinitionBlock(wakeDevice("WPC0", wakeMethod0("_WPP", returning: wakeInteger(2)))))
    let missingNode = try XCTUnwrap(missing.lookup(Array("\\_SB.WPC0".utf8)))
    XCTAssertEqual(
      acpiWirelessPowerPollingTenthsSeconds(&missing, device: missingNode), .failure(.absent))
  }

  func testNotificationFamiliesAcceptOnlyDefinedActions() {
    XCTAssertEqual(acpiWirelessPowerEventKind(0x80), .proximityPowerCalibration)
    XCTAssertEqual(acpiWirelessPowerEventKind(0x81), .wifiBluetoothInterferenceMitigation)
    XCTAssertEqual(acpiWirelessPowerEventKind(0x86), .wifiCellularInterferenceMitigation)
    XCTAssertEqual(acpiWirelessPowerEventKind(0x91), .bluetoothCellularInterferenceMitigation)
    for value in [UInt64(0x7f), 0x82, 0x85, 0x87, 0x90, 0x92, 0x95, 0x96, 0xffff_ffff] {
      XCTAssertNil(acpiWirelessPowerEventKind(value))
    }
  }
}
