import KCore
import TarwinPowerFirmware
import XCTest

private func smartBatteryPut32(_ bytes: inout [UInt8], at offset: Int, _ value: UInt32) {
  for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

private func smartBatteryRepairChecksum(_ table: TreeBlob) -> TreeBlob {
  var bytes = table.bytes
  bytes[9] = 0
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return TreeBlob(bytes: bytes)
}

private func smartBatteryTable(
  warning: UInt32 = 5_200, low: UInt32 = 1_560, critical: UInt32 = 0,
  backingBytes: Int = 48
) -> TreeBlob {
  var bytes = [UInt8](repeating: 0, count: max(48, backingBytes))
  bytes.replaceSubrange(0..<4, with: Array("SBST".utf8))
  smartBatteryPut32(&bytes, at: 4, 48)
  bytes[8] = 1
  smartBatteryPut32(&bytes, at: 36, warning)
  smartBatteryPut32(&bytes, at: 40, low)
  smartBatteryPut32(&bytes, at: 44, critical)
  let table = smartBatteryRepairChecksum(TreeBlob(bytes: bytes))
  if backingBytes >= bytes.count { return table }
  return TreeBlob(bytes: Array(table.bytes.prefix(backingBytes)))
}

final class FixedAcpiSmartBatteryTableTests: XCTestCase {
  func testExactMachineEnergyLevelsAreDecodedWithoutPolicyInterpretation() throws {
    let levels = try fixedAcpiSmartBatteryLevels(
      smartBatteryTable(
        warning: 0x8000_0001, low: 0xffff_fffe, critical: 0x0001_0000,
        backingBytes: 64)).get()
    XCTAssertEqual(levels.revision, 1)
    XCTAssertEqual(levels.warningEnergyMilliwattHours, 0x8000_0001)
    XCTAssertEqual(levels.lowEnergyMilliwattHours, 0xffff_fffe)
    XCTAssertEqual(levels.criticalEnergyMilliwattHours, 0x0001_0000)
  }

  func testUnorderedThresholdsRemainExactEvidence() throws {
    let levels = try fixedAcpiSmartBatteryLevels(
      smartBatteryTable(warning: 10, low: 200, critical: 300)).get()
    XCTAssertEqual(levels.warningEnergyMilliwattHours, 10)
    XCTAssertEqual(levels.lowEnergyMilliwattHours, 200)
    XCTAssertEqual(levels.criticalEnergyMilliwattHours, 300)
  }

  func testFixedHeaderRevisionLengthBackingAndChecksumAreValidated() {
    XCTAssertEqual(
      fixedAcpiSmartBatteryLevels(smartBatteryTable(backingBytes: 47)), .failure(.malformed))

    var renamed = smartBatteryTable().bytes
    renamed[0] = UInt8(ascii: "X")
    XCTAssertEqual(
      fixedAcpiSmartBatteryLevels(smartBatteryRepairChecksum(TreeBlob(bytes: renamed))),
      .failure(.malformed))

    var shortLength = smartBatteryTable().bytes
    smartBatteryPut32(&shortLength, at: 4, 44)
    XCTAssertEqual(
      fixedAcpiSmartBatteryLevels(smartBatteryRepairChecksum(TreeBlob(bytes: shortLength))),
      .failure(.malformed))

    var longLength = smartBatteryTable().bytes
    smartBatteryPut32(&longLength, at: 4, 52)
    XCTAssertEqual(
      fixedAcpiSmartBatteryLevels(smartBatteryRepairChecksum(TreeBlob(bytes: longLength))),
      .failure(.malformed))

    var revision = smartBatteryTable().bytes
    revision[8] = 2
    XCTAssertEqual(
      fixedAcpiSmartBatteryLevels(smartBatteryRepairChecksum(TreeBlob(bytes: revision))),
      .failure(.malformed))

    var damaged = smartBatteryTable().bytes
    damaged[42] ^= 1
    XCTAssertEqual(
      fixedAcpiSmartBatteryLevels(TreeBlob(bytes: damaged)), .failure(.malformed))
  }
}
