import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func consoleButtonDevice(_ name: String, _ hardwareID: String) -> [UInt8] {
  wakeDevice(name, wakeName("_HID", wakeString(hardwareID)))
}

final class AcpiConsoleButtonTests: XCTestCase {
  private func decode(
    _ acpi: inout Firmware, capacity: Int = 4
  ) -> Result<[AcpiConsoleButton], AcpiConsoleButtonFailure> {
    let rows = UnsafeMutableBufferPointer<AcpiConsoleButton>.allocate(capacity: capacity)
    defer { rows.deallocate() }
    return acpiConsoleButtons(&acpi, buttons: rows).map { Array(rows[0..<$0]) }
  }

  func testScanPreservesKindsAndNamespaceOrder() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        consoleButtonDevice("SLPB", "PNP0C0E")
          + wakeDevice("XDEV", [])
          + consoleButtonDevice("PWRB", "PNP0C0C")))
    let rows = try decode(&acpi).get()
    XCTAssertEqual(rows.map(\.kind), [.sleep, .power])
    XCTAssertEqual(rows[0].node, try XCTUnwrap(acpi.lookup(Array("\\_SB.SLPB".utf8))))
    XCTAssertEqual(rows[1].node, try XCTUnwrap(acpi.lookup(Array("\\_SB.PWRB".utf8))))
    XCTAssertEqual(decode(&acpi, capacity: 1).failure, .capacity)
  }

  func testFadtFlagAndNamespacePresenceSelectExactProgrammingModel() {
    XCTAssertEqual(
      acpiConsoleButtonSupport(flagSet: false, devicePresent: false), .fixedHardware)
    XCTAssertEqual(
      acpiConsoleButtonSupport(flagSet: true, devicePresent: true), .controlMethod)
    XCTAssertEqual(
      acpiConsoleButtonSupport(flagSet: false, devicePresent: true), .controlMethod)
    XCTAssertEqual(acpiConsoleButtonSupport(flagSet: true, devicePresent: false), .absent)
  }

  func testNotifyValuesAreExactAndKindPreserving() {
    XCTAssertEqual(
      acpiConsoleButtonNotify(kind: .power, value: 0x80), .workingStateRequest(.power))
    XCTAssertEqual(acpiConsoleButtonNotify(kind: .sleep, value: 2), .wake(.sleep))
    XCTAssertEqual(acpiConsoleButtonNotify(kind: .power, value: 0x81), .unsupported(0x81))
  }
}
