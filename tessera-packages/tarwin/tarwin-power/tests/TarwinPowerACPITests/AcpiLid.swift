import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func decodeLids(
  _ acpi: inout Firmware, capacity: Int = 4
) -> Result<[AcpiLidDevice], AcpiLidFailure> {
  let rows = UnsafeMutableBufferPointer<AcpiLidDevice>.allocate(capacity: capacity)
  defer { rows.deallocate() }
  return acpiLidDevices(&acpi, lids: rows).map { Array(rows[0..<$0]) }
}

private func lidDevice(
  _ name: String, state: UInt32 = 1, includeMethod: Bool = true
) -> [UInt8] {
  var body = wakeName("_HID", wakeString("PNP0C0D"))
  if includeMethod { body += wakeMethod0("_LID", returning: wakeInteger(state)) }
  return wakeDevice(name, body)
}

final class AcpiLidTests: XCTestCase {
  private func lookup(_ acpi: inout Firmware, _ path: String) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array(path.utf8)))
  }

  func testScanPreservesNamespaceOrderAndMethodPresence() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        lidDevice("LID1", includeMethod: false)
          + wakeDevice("XDEV", wakeName("_HID", wakeString("PNP0C0C")))
          + lidDevice("LID0")))
    let rows = try decodeLids(&acpi).get()
    XCTAssertEqual(rows.count, 2)
    XCTAssertFalse(rows[0].hasStatusMethod)
    XCTAssertTrue(rows[1].hasStatusMethod)
    XCTAssertEqual(rows[0].node, try lookup(&acpi, "\\_SB.LID1"))
    XCTAssertEqual(rows[1].node, try lookup(&acpi, "\\_SB.LID0"))
    XCTAssertEqual(decodeLids(&acpi, capacity: 1).failure, .capacity)
  }

  func testLidStateIsExactVocabulary() throws {
    var open = loaded(wakeDefinitionBlock(lidDevice("LID0", state: 1)))
    let openNode = try lookup(&open, "\\_SB.LID0")
    XCTAssertEqual(try acpiLidState(&open, lid: openNode).get(), .open)

    var nonzero = loaded(wakeDefinitionBlock(lidDevice("LID0", state: 0xa5)))
    let nonzeroNode = try lookup(&nonzero, "\\_SB.LID0")
    XCTAssertEqual(try acpiLidState(&nonzero, lid: nonzeroNode).get(), .open)

    var closed = loaded(wakeDefinitionBlock(lidDevice("LID0", state: 0)))
    let closedNode = try lookup(&closed, "\\_SB.LID0")
    XCTAssertEqual(try acpiLidState(&closed, lid: closedNode).get(), .closed)
  }

  func testLidStateRefusesMalformedAndAbsent() throws {
    var absent = loaded(wakeDefinitionBlock(lidDevice("LID0", includeMethod: false)))
    let absentNode = try lookup(&absent, "\\_SB.LID0")
    XCTAssertEqual(acpiLidState(&absent, lid: absentNode).failure, .absent)

    var wrongShape = loaded(
      wakeDefinitionBlock(
        wakeDevice(
          "LID0",
          wakeName("_HID", wakeString("PNP0C0D"))
            + wakeMethod("_LID", argumentCount: 1, body: wakeReturn(wakeInteger(1))))))
    let wrongNode = try lookup(&wrongShape, "\\_SB.LID0")
    XCTAssertEqual(acpiLidState(&wrongShape, lid: wrongNode).failure, .malformedLid)

    var nonInteger = loaded(
      wakeDefinitionBlock(
        wakeDevice(
          "LID0",
          wakeName("_HID", wakeString("PNP0C0D"))
            + wakeMethod0("_LID", returning: wakeString("open")))))
    let nonIntegerNode = try lookup(&nonInteger, "\\_SB.LID0")
    XCTAssertEqual(acpiLidState(&nonInteger, lid: nonIntegerNode).failure, .malformedLid)
  }

  func testNotifyArithmeticIsExact() {
    XCTAssertEqual(acpiLidNotify(value: 0x80), .statusChanged)
    XCTAssertEqual(acpiLidNotify(value: 0x81), .unsupported(0x81))
    XCTAssertEqual(acpiLidNotify(value: 2), .unsupported(2))
  }
}
