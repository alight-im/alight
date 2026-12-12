import KCore
import TarwinPowerFirmware
import XCTest

private func put16(_ bytes: inout [UInt8], at offset: Int, _ value: UInt16) {
  bytes[offset] = UInt8(truncatingIfNeeded: value)
  bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
}

private func put32(_ bytes: inout [UInt8], at offset: Int, _ value: UInt32) {
  for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

private func put64(_ bytes: inout [UInt8], at offset: Int, _ value: UInt64) {
  for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

private func putGAS(
  _ bytes: inout [UInt8], at offset: Int, space: UInt8, bitWidth: UInt8 = 8,
  bitOffset: UInt8 = 0, accessSize: UInt8 = 1, address: UInt64
) {
  bytes[offset] = space
  bytes[offset + 1] = bitWidth
  bytes[offset + 2] = bitOffset
  bytes[offset + 3] = accessSize
  put64(&bytes, at: offset + 4, address)
}

private func repairChecksum(_ table: TreeBlob) -> TreeBlob {
  var bytes = table.bytes
  bytes[9] = 0
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return TreeBlob(bytes: bytes)
}

private func powerFadt(
  length: Int = 276, hardwareReduced: Bool = false, resetSupported: Bool = true
) -> TreeBlob {
  var bytes = [UInt8](repeating: 0, count: length)
  bytes.replaceSubrange(0..<4, with: Array("FACP".utf8))
  put32(&bytes, at: 4, UInt32(length))
  bytes[8] = 6
  var flags = resetSupported ? UInt32(1 << 10) : 0
  if hardwareReduced {
    flags |= 1 << 20
    if length >= 256 {
      putGAS(&bytes, at: 244, space: 0, address: 0x8000_0000_1000)
    }
    if length >= 268 {
      putGAS(&bytes, at: 256, space: 0, address: 0x8000_0000_2000)
    }
  } else {
    put32(&bytes, at: 64, 0x1004)
    put32(&bytes, at: 68, 0x1008)
    bytes[89] = 4
  }
  if length >= 129 {
    putGAS(&bytes, at: 116, space: 1, address: 0xcf9)
    bytes[128] = 6
  }
  put32(&bytes, at: 112, flags)
  return repairChecksum(TreeBlob(bytes: bytes))
}

final class FixedAcpiSystemPowerTests: XCTestCase {
  func testLegacyPowerControlAndResetEvidenceIsDecoded() throws {
    let evidence = try fixedAcpiSystemPower(powerFadt()).get()
    XCTAssertFalse(evidence.hardwareReduced)
    XCTAssertEqual(evidence.revision, 6)
    XCTAssertEqual(evidence.resetValue, 6)
    let reset = try XCTUnwrap(evidence.resetRegister)
    XCTAssertEqual(reset.space, 1)
    XCTAssertEqual(reset.bitWidth, 8)
    XCTAssertEqual(reset.bitOffset, 0)
    XCTAssertEqual(reset.address, 0xcf9)
    let pm1a = try XCTUnwrap(evidence.pm1aControl)
    XCTAssertEqual(pm1a.legacyPort, 0x1004)
    XCTAssertNil(pm1a.extended)
    XCTAssertEqual(pm1a.byteLength, 4)
    XCTAssertEqual(evidence.pm1bControl?.legacyPort, 0x1008)
    XCTAssertNil(evidence.sleepControlRegister)
  }

  func testExtendedPowerControlBlocksArePreservedBesideLegacyForms() throws {
    var bytes = powerFadt().bytes
    putGAS(&bytes, at: 172, space: 1, bitWidth: 32, accessSize: 0, address: 0x2004)
    putGAS(&bytes, at: 184, space: 1, bitWidth: 32, accessSize: 0, address: 0x2008)
    let evidence = try fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: bytes))).get()
    let pm1a = try XCTUnwrap(evidence.pm1aControl)
    XCTAssertEqual(pm1a.legacyPort, 0x1004)
    XCTAssertEqual(pm1a.extended?.address, 0x2004)
    XCTAssertEqual(pm1a.extended?.bitWidth, 32)
    XCTAssertEqual(evidence.pm1bControl?.extended?.address, 0x2008)
  }

  func testMemoryMappedExtendedPowerControlIsPreserved() throws {
    var bytes = powerFadt().bytes
    putGAS(
      &bytes, at: 172, space: 0, bitWidth: 32, accessSize: 1, address: 0xfed0_0000)
    let evidence = try fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: bytes))).get()
    XCTAssertEqual(evidence.pm1aControl?.extended?.space, 0)
    XCTAssertEqual(evidence.pm1aControl?.extended?.address, 0xfed0_0000)
    XCTAssertEqual(evidence.pm1aControl?.extended?.accessSize, 1)
  }

  func testHardwareReducedEvidenceIgnoresLegacyPowerControlFields() throws {
    var bytes = powerFadt(hardwareReduced: true).bytes
    put32(&bytes, at: 64, 0xffff)
    put32(&bytes, at: 68, 0xffff)
    bytes[89] = 1
    let evidence = try fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: bytes))).get()
    XCTAssertTrue(evidence.hardwareReduced)
    XCTAssertNil(evidence.pm1aControl)
    XCTAssertNil(evidence.pm1bControl)
    let sleep = try XCTUnwrap(evidence.sleepControlRegister)
    XCTAssertEqual(sleep.space, 0)
    XCTAssertEqual(sleep.address, 0x8000_0000_1000)
    let status = try XCTUnwrap(evidence.sleepStatusRegister)
    XCTAssertEqual(status.space, 0)
    XCTAssertEqual(status.bitWidth, 8)
    XCTAssertEqual(status.address, 0x8000_0000_2000)
  }

  func testHardwareReducedSleepRegistersAreOnePair() throws {
    // Both present is the complete interface: neither legacy PM1 evidence
    // nor any legacy fixed-event register exists on this machine.
    let complete = try fixedAcpiSystemPower(powerFadt(hardwareReduced: true)).get()
    XCTAssertNotNil(complete.sleepControlRegister)
    XCTAssertNotNil(complete.sleepStatusRegister)
    // Neither present is a hardware-reduced machine without sleeping-state
    // hardware: valid evidence, simply no sleep register pair.
    var neitherBytes = powerFadt(hardwareReduced: true).bytes
    for index in 0..<12 {
      neitherBytes[244 + index] = 0
      neitherBytes[256 + index] = 0
    }
    let neither = try fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: neitherBytes))).get()
    XCTAssertNil(neither.sleepControlRegister)
    XCTAssertNil(neither.sleepStatusRegister)
    // Exactly one present is inconsistent firmware, not half an interface.
    var controlOnly = powerFadt(hardwareReduced: true).bytes
    for index in 0..<12 { controlOnly[256 + index] = 0 }
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: controlOnly))),
      .failure(.malformedSleepStatusRegister))
    var statusOnly = powerFadt(hardwareReduced: true).bytes
    for index in 0..<12 { statusOnly[244 + index] = 0 }
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: statusOnly))),
      .failure(.malformedSleepStatusRegister))
    // The status register answers the same width and space contract.
    var wide = powerFadt(hardwareReduced: true).bytes
    wide[257] = 16
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: wide))),
      .failure(.malformedSleepStatusRegister))
    var badSpace = powerFadt(hardwareReduced: true).bytes
    badSpace[256] = 4
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: badSpace))),
      .failure(.malformedSleepStatusRegister))
    var zeroAddress = powerFadt(hardwareReduced: true).bytes
    put64(&zeroAddress, at: 260, 0)
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: zeroAddress))),
      .failure(.malformedSleepStatusRegister))
  }

  func testAnAcpiOneTableCanUseLegacyPowerControl() throws {
    let evidence = try fixedAcpiSystemPower(powerFadt(length: 116, resetSupported: false)).get()
    XCTAssertNil(evidence.resetRegister)
    XCTAssertNil(evidence.resetValue)
    XCTAssertEqual(evidence.pm1aControl?.legacyPort, 0x1004)
    XCTAssertEqual(evidence.pm1bControl?.legacyPort, 0x1008)
  }

  func testMalformedTableFactsAreRefused() {
    var renamed = powerFadt().bytes
    renamed[0] = UInt8(ascii: "X")
    XCTAssertEqual(fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: renamed))), .failure(.malformed))

    var reserved = powerFadt().bytes
    reserved[111] = 1
    XCTAssertEqual(fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: reserved))), .failure(.malformed))

    var lengthOne = powerFadt().bytes
    lengthOne[89] = 1
    XCTAssertEqual(fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: lengthOne))), .failure(.malformed))

    var noPM1a = powerFadt().bytes
    put32(&noPM1a, at: 64, 0)
    XCTAssertEqual(fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: noPM1a))), .failure(.malformed))

    var oldHardwareReduced = powerFadt(hardwareReduced: true).bytes
    oldHardwareReduced[8] = 4
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: oldHardwareReduced))), .failure(.malformed))

    var extendedOnlyPM1a = powerFadt().bytes
    put32(&extendedOnlyPM1a, at: 64, 0)
    putGAS(&extendedOnlyPM1a, at: 172, space: 1, bitWidth: 16, address: 0x2000)
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: extendedOnlyPM1a))), .failure(.malformed))

    var damaged = powerFadt().bytes
    damaged[45] ^= 1
    XCTAssertEqual(fixedAcpiSystemPower(TreeBlob(bytes: damaged)), .failure(.malformed))
  }

  func testBusZeroPciConfigurationResetEvidenceIsPreserved() throws {
    var bytes = powerFadt().bytes
    putGAS(&bytes, at: 116, space: 2, address: 0x0000_0007_0002_0023)
    let evidence = try fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: bytes))).get()
    let reset = try XCTUnwrap(evidence.resetRegister)
    XCTAssertEqual(reset.space, 2)
    XCTAssertEqual(reset.address, 0x0000_0007_0002_0023)

    var maximum = powerFadt().bytes
    putGAS(&maximum, at: 116, space: 2, address: 0x0000_001f_0007_00ff)
    XCTAssertEqual(
      try fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: maximum))).get().resetRegister?.address,
      0x0000_001f_0007_00ff)
  }

  func testMalformedResetAndSleepRegistersAreRefused() {
    for mutate in [
      { (bytes: inout [UInt8]) in bytes[116] = 3 },
      { (bytes: inout [UInt8]) in bytes[117] = 16 },
      { (bytes: inout [UInt8]) in bytes[118] = 1 },
    ] {
      var bytes = powerFadt().bytes
      mutate(&bytes)
      XCTAssertEqual(
        fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: bytes))),
        .failure(.malformedResetRegister))
    }

    var pciReserved = powerFadt().bytes
    putGAS(&pciReserved, at: 116, space: 2, address: 0x0001_0000_0000_0023)
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: pciReserved))),
      .failure(.malformedResetRegister))

    for invalidAddress in [UInt64(0x0000_0020_0002_0023), UInt64(0x0000_0007_0008_0023)] {
      var invalidNumber = powerFadt().bytes
      putGAS(&invalidNumber, at: 116, space: 2, address: invalidAddress)
      XCTAssertEqual(
        fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: invalidNumber))),
        .failure(.malformedResetRegister))
    }

    var resetZero = powerFadt().bytes
    put64(&resetZero, at: 120, 0)
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: resetZero))),
      .failure(.malformedResetRegister))

    var sleepWidth = powerFadt(hardwareReduced: true).bytes
    sleepWidth[245] = 16
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: sleepWidth))),
      .failure(.malformedSleepControlRegister))

    var sleepSpace = powerFadt(hardwareReduced: true).bytes
    sleepSpace[244] = 4
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: sleepSpace))),
      .failure(.malformedSleepControlRegister))

    XCTAssertEqual(
      fixedAcpiSystemPower(powerFadt(length: 116)), .failure(.malformedResetRegister))
  }

  func testMalformedPowerControlEvidenceIsRefused() {
    var bytes = powerFadt().bytes
    bytes[172] = 1
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: bytes))),
      .failure(.malformedPowerControl))

    var pci = powerFadt().bytes
    putGAS(&pci, at: 172, space: 2, bitWidth: 16, address: 0x0000_0007_0002_0023)
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: pci))),
      .failure(.malformedPowerControl))

    var misaligned = powerFadt().bytes
    put32(&misaligned, at: 68, 0x1006)
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: misaligned))),
      .failure(.malformedPowerControl))

    var wide = powerFadt().bytes
    putGAS(&wide, at: 172, space: 1, bitWidth: 16, accessSize: 3, address: 0x2000)
    XCTAssertEqual(
      fixedAcpiSystemPower(repairChecksum(TreeBlob(bytes: wide))),
      .failure(.malformedPowerControl))
  }
}
