import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func smartBatteryDevice(
  _ name: String, configuration: UInt32?, method: Bool = false
) -> [UInt8] {
  var body = wakeName("_HID", wakeString("ACPI0002"))
  if let configuration {
    if method {
      body += wakeMethod0("_SBS", returning: wakeInteger(configuration))
    } else {
      body += wakeName("_SBS", wakeInteger(configuration))
    }
  }
  return wakeDevice(name, body)
}

private func smbusHostControllerDevice(
  _ name: String, hardwareID: String = "ACPI0001", control: UInt32?, method: Bool = false
) -> [UInt8] {
  var body = wakeName("_HID", wakeString(hardwareID))
  if let control {
    if method {
      body += wakeMethod0("_EC", returning: wakeInteger(control))
    } else {
      body += wakeName("_EC", wakeInteger(control))
    }
  }
  return wakeDevice(name, body)
}

private func smartBatteryTable(_ devices: [UInt8]) -> [UInt8] {
  wakeDefinitionBlock(devices)
}

final class AcpiSmartBatteryTests: XCTestCase {
  private func decode(
    _ acpi: inout Firmware, capacity: Int = 8
  ) -> Result<[AcpiSmartBatterySubsystem], AcpiSmartBatteryFailure> {
    let rows = UnsafeMutableBufferPointer<AcpiSmartBatterySubsystem>.allocate(capacity: capacity)
    defer { rows.deallocate() }
    return acpiSmartBatterySubsystems(&acpi, subsystems: rows).map {
      Array(rows[0..<$0])
    }
  }

  private func decodeControllers(
    _ acpi: inout Firmware, capacity: Int = 8
  ) -> Result<[AcpiSmbusHostController], AcpiSmbusHostControllerFailure> {
    let rows = UnsafeMutableBufferPointer<AcpiSmbusHostController>.allocate(capacity: capacity)
    defer { rows.deallocate() }
    return acpiSmbusHostControllers(&acpi, controllers: rows).map {
      Array(rows[0..<$0])
    }
  }

  func testScanPreservesNamespaceOrderAndExactConfigurationMeaning() throws {
    var acpi = loaded(
      smartBatteryTable(
        smartBatteryDevice("SBS0", configuration: 0)
          + smartBatteryDevice("SBS1", configuration: 3)
          + smartBatteryDevice("SBS2", configuration: 4, method: true)
          + wakeDevice("XDEV", [])))
    let rows = try decode(&acpi).get()
    XCTAssertEqual(rows.count, 3)
    XCTAssertEqual(rows.map(\.configuration), [
      .maximumOneWithoutManager, .maximumThreeWithManager, .maximumFourWithManager,
    ])
    XCTAssertEqual(rows[0].node, try XCTUnwrap(acpi.lookup(Array("\\_SB.SBS0".utf8))))
    XCTAssertEqual(rows[1].node, try XCTUnwrap(acpi.lookup(Array("\\_SB.SBS1".utf8))))
    XCTAssertEqual(rows[2].node, try XCTUnwrap(acpi.lookup(Array("\\_SB.SBS2".utf8))))
    XCTAssertEqual(rows[0].configuration.maximumBatteries, 1)
    XCTAssertFalse(rows[0].configuration.hasSystemManagerOrSelector)
    XCTAssertEqual(rows[1].configuration.maximumBatteries, 3)
    XCTAssertTrue(rows[1].configuration.hasSystemManagerOrSelector)
    XCTAssertEqual(rows[2].configuration.maximumBatteries, 4)
    XCTAssertTrue(rows[2].configuration.hasSystemManagerOrSelector)
  }

  func testMissingOrReservedConfigurationFailsClosed() throws {
    var missing = loaded(smartBatteryTable(smartBatteryDevice("SBS0", configuration: nil)))
    XCTAssertEqual(decode(&missing).failure, .malformedSmartBattery)

    var reserved = loaded(smartBatteryTable(smartBatteryDevice("SBS0", configuration: 5)))
    XCTAssertEqual(decode(&reserved).failure, .malformedSmartBattery)

    let wrongType = wakeDevice(
      "SBS0",
      wakeName("_HID", wakeString("ACPI0002")) + wakeName("_SBS", wakeString("bad")))
    var malformed = loaded(smartBatteryTable(wrongType))
    XCTAssertEqual(decode(&malformed).failure, .malformedSmartBattery)
  }

  func testSmbusHostControllersPreserveExactEcBytesAndNamespaceOrder() throws {
    var acpi = loaded(
      smartBatteryTable(
        smbusHostControllerDevice("SMB0", control: 0x2030)
          + smartBatteryDevice("SBS0", configuration: 1)
          + smbusHostControllerDevice(
            "SMB1", hardwareID: "ACPI0005", control: 0x8031, method: true)))
    let rows = try decodeControllers(&acpi).get()
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(rows.map(\.version), [.smbus1, .smbus2])
    XCTAssertEqual(rows[0].embeddedControllerOffset, 0x20)
    XCTAssertEqual(rows[0].queryValue, 0x30)
    XCTAssertEqual(rows[1].embeddedControllerOffset, 0x80)
    XCTAssertEqual(rows[1].queryValue, 0x31)
    XCTAssertEqual(rows[0].node, try XCTUnwrap(acpi.lookup(Array("\\_SB.SMB0".utf8))))
    XCTAssertEqual(rows[1].node, try XCTUnwrap(acpi.lookup(Array("\\_SB.SMB1".utf8))))
  }

  func testMalformedOrMissingEcFailsClosedAndCapacityPublishesNothing() throws {
    var missing = loaded(smartBatteryTable(smbusHostControllerDevice("SMB0", control: nil)))
    XCTAssertEqual(decodeControllers(&missing).failure, .malformedHostController)

    var wide = loaded(smartBatteryTable(smbusHostControllerDevice("SMB0", control: 0x1_0000)))
    XCTAssertEqual(decodeControllers(&wide).failure, .malformedHostController)

    let wrongType = wakeDevice(
      "SMB0",
      wakeName("_HID", wakeString("ACPI0001")) + wakeName("_EC", wakeString("bad")))
    var malformed = loaded(smartBatteryTable(wrongType))
    XCTAssertEqual(decodeControllers(&malformed).failure, .malformedHostController)

    var acpi = loaded(smartBatteryTable(smbusHostControllerDevice("SMB0", control: 0x2030)))
    XCTAssertEqual(decodeControllers(&acpi, capacity: 0).failure, .capacity)
  }

  func testOrdinaryDevicesAndCapacityFailurePublishNothing() throws {
    var ordinary = loaded(smartBatteryTable(wakeDevice("XDEV", [])))
    XCTAssertEqual(try decode(&ordinary).get(), [])

    var acpi = loaded(smartBatteryTable(smartBatteryDevice("SBS0", configuration: 1)))
    XCTAssertEqual(decode(&acpi, capacity: 0).failure, .capacity)
  }
}
