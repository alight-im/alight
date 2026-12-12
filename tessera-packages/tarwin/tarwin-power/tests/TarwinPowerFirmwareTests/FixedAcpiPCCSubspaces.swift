import KCore
import TarwinPowerFirmware
import XCTest

private func pccPut16(_ bytes: inout [UInt8], at offset: Int, _ value: UInt16) {
  bytes[offset] = UInt8(truncatingIfNeeded: value)
  bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
}

private func pccPut32(_ bytes: inout [UInt8], at offset: Int, _ value: UInt32) {
  for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

private func pccPut64(_ bytes: inout [UInt8], at offset: Int, _ value: UInt64) {
  for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

private func pccPutGAS(
  _ bytes: inout [UInt8], at offset: Int, space: UInt8 = 0, bitWidth: UInt8 = 32,
  bitOffset: UInt8 = 0, accessSize: UInt8 = 3, address: UInt64
) {
  bytes[offset] = space
  bytes[offset + 1] = bitWidth
  bytes[offset + 2] = bitOffset
  bytes[offset + 3] = accessSize
  pccPut64(&bytes, at: offset + 4, address)
}

private func pccRepair(_ bytes: [UInt8]) -> TreeBlob {
  var bytes = bytes
  bytes[9] = 0
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return TreeBlob(bytes: bytes)
}

private func pccHeader(_ bytes: inout [UInt8], interruptCapable: Bool) {
  bytes.replaceSubrange(0..<4, with: Array("PCCT".utf8))
  pccPut32(&bytes, at: 4, UInt32(bytes.count))
  bytes[8] = 2
  pccPut32(&bytes, at: 36, interruptCapable ? 1 : 0)
}

/// Append a generic (type 0) subspace entry: 62 canonical bytes.
private func pccAppendType0(
  _ bytes: inout [UInt8], base: UInt64 = 0x2000_0000, length: UInt64 = 0x100,
  doorbell: UInt64 = 0xfe00_0100
) {
  let at = bytes.count
  bytes += [UInt8](repeating: 0, count: 62)
  bytes[at] = 0
  bytes[at + 1] = 62
  pccPut64(&bytes, at: at + 8, base)
  pccPut64(&bytes, at: at + 16, length)
  pccPutGAS(&bytes, at: at + 24, address: doorbell)
  pccPut64(&bytes, at: at + 36, 0xffff_ffff_0000_0000)
  pccPut64(&bytes, at: at + 44, 1)
  pccPut32(&bytes, at: at + 52, 500)
  pccPut32(&bytes, at: at + 56, 1000)
  pccPut16(&bytes, at: at + 60, 250)
}

/// Append a hardware-reduced type 2 entry: 90 canonical bytes.
private func pccAppendType2(
  _ bytes: inout [UInt8], interrupt: UInt32 = 44, base: UInt64 = 0x2100_0000
) {
  let at = bytes.count
  bytes += [UInt8](repeating: 0, count: 90)
  bytes[at] = 2
  bytes[at + 1] = 90
  pccPut32(&bytes, at: at + 2, interrupt)
  bytes[at + 6] = 0x1  // active low
  pccPut64(&bytes, at: at + 8, base)
  pccPut64(&bytes, at: at + 16, 0x200)
  pccPutGAS(&bytes, at: at + 24, space: 1, address: 0x800)
  pccPut64(&bytes, at: at + 36, 0xff00)
  pccPut64(&bytes, at: at + 44, 2)
  pccPut32(&bytes, at: at + 52, 300)
  pccPut32(&bytes, at: at + 56, 600)
  pccPut16(&bytes, at: at + 60, 150)
  pccPutGAS(&bytes, at: at + 62, address: 0xfe00_0200)
  pccPut64(&bytes, at: at + 74, 0xffff_0000)
  pccPut64(&bytes, at: at + 82, 4)
}

/// Append an extended master (type 3) or slave (type 4) entry: 164 canonical
/// bytes with distinct field values.
private func pccAppendExtended(
  _ bytes: inout [UInt8], type: UInt8, interrupt: UInt32 = 45, base: UInt64 = 0x2200_0000
) {
  let at = bytes.count
  bytes += [UInt8](repeating: 0, count: 164)
  bytes[at] = type
  bytes[at + 1] = 164
  pccPut32(&bytes, at: at + 2, interrupt)
  bytes[at + 6] = 0x2  // edge
  pccPut64(&bytes, at: at + 8, base)
  pccPut32(&bytes, at: at + 16, 0x400)
  pccPutGAS(&bytes, at: at + 20, address: 0xfe00_0300)
  pccPut64(&bytes, at: at + 32, 0xffff)
  pccPut64(&bytes, at: at + 40, 8)
  pccPut32(&bytes, at: at + 48, 700)
  pccPut32(&bytes, at: at + 52, 1400)
  pccPut32(&bytes, at: at + 56, 350)
  pccPutGAS(&bytes, at: at + 60, address: 0xfe00_0400)
  pccPut64(&bytes, at: at + 72, 0xf0f0)
  pccPut64(&bytes, at: at + 80, 0x10)
  // reserved2 at +88 (eight zero bytes)
  pccPutGAS(&bytes, at: at + 96, address: 0xfe00_0500)
  pccPut64(&bytes, at: at + 108, 0x3)
  pccPutGAS(&bytes, at: at + 116, address: 0xfe00_0600)
  pccPut64(&bytes, at: at + 128, 0xaa)
  pccPut64(&bytes, at: at + 136, 0x55)
  pccPutGAS(&bytes, at: at + 144, address: 0xfe00_0700)
  pccPut64(&bytes, at: at + 156, 0x8000_0000)
}

/// Append a hardware-register (type 5) entry: 96 canonical bytes. The
/// command-complete and error registers precede the timing fields.
private func pccAppendType5(
  _ bytes: inout [UInt8], version: UInt16 = 1, base: UInt64 = 0x2300_0000
) {
  let at = bytes.count
  bytes += [UInt8](repeating: 0, count: 96)
  bytes[at] = 5
  bytes[at + 1] = 96
  pccPut16(&bytes, at: at + 2, version)
  pccPut64(&bytes, at: at + 4, base)
  pccPut64(&bytes, at: at + 12, 0x80)
  pccPutGAS(&bytes, at: at + 20, address: 0xfe00_0800)
  pccPut64(&bytes, at: at + 32, 0xff)
  pccPut64(&bytes, at: at + 40, 0x80)
  pccPutGAS(&bytes, at: at + 48, address: 0xfe00_0900)
  pccPut64(&bytes, at: at + 60, 0x1)
  pccPutGAS(&bytes, at: at + 68, address: 0xfe00_0a00)
  pccPut64(&bytes, at: at + 80, 0xffff_0000)
  pccPut32(&bytes, at: at + 88, 900)
  pccPut32(&bytes, at: at + 92, 450)
}

private func pccTable(
  interruptCapable: Bool = true, build: (inout [UInt8]) -> Void
) -> TreeBlob {
  var bytes = [UInt8](repeating: 0, count: 48)
  build(&bytes)
  pccHeader(&bytes, interruptCapable: interruptCapable)
  return pccRepair(bytes)
}

private func pccDecode(
  _ table: TreeBlob, capacity: Int = 8
) -> Result<(FixedAcpiPCCEvidence, [FixedAcpiPCCSubspace]), FixedAcpiPCCFailure> {
  var storage = [FixedAcpiPCCSubspace](
    repeating: FixedAcpiPCCSubspace(
      type: 0, entryLength: 0, platformInterrupt: nil, interruptFlags: 0, baseAddress: 0,
      byteLength: 0,
      doorbellRegister: FixedAcpiGenericAddress(
        space: 0, bitWidth: 0, bitOffset: 0, accessSize: 0, address: 0),
      doorbellPreserve: 0, doorbellWrite: 0, nominalLatency: 0, maximumAccessRate: 0,
      minimumTurnaroundTime: 0, platformAckRegister: nil, ackPreserve: 0, ackWrite: 0,
      commandCompleteRegister: nil, commandCompleteMask: 0, commandUpdateRegister: nil,
      commandUpdatePreserve: 0, commandUpdateSet: 0, errorStatusRegister: nil,
      errorStatusMask: 0, hwregVersion: nil),
    count: capacity)
  return storage.withUnsafeMutableBufferPointer { buffer in
    fixedAcpiPCCSubspaces(table, into: buffer).map { evidence in
      (evidence, Array(buffer.prefix(evidence.count)))
    }
  }
}


private func pccFailure(_ table: TreeBlob, capacity: Int = 8) -> FixedAcpiPCCFailure? {
  if case .failure(let failure) = pccDecode(table, capacity: capacity) { return failure }
  return nil
}

final class FixedAcpiPCCSubspaceTests: XCTestCase {
  func testGenericSubspaceIsDecodedExactly() throws {
    let table = pccTable { pccAppendType0(&$0) }
    let (evidence, rows) = try pccDecode(table).get()
    XCTAssertEqual(evidence.count, 1)
    XCTAssertTrue(evidence.platformInterruptCapable)
    let row = rows[0]
    XCTAssertEqual(row.type, 0)
    XCTAssertEqual(row.entryLength, 62)
    XCTAssertNil(row.platformInterrupt)
    XCTAssertEqual(row.interruptFlags, 0)
    XCTAssertEqual(row.baseAddress, 0x2000_0000)
    XCTAssertEqual(row.byteLength, 0x100)
    XCTAssertEqual(row.doorbellRegister.address, 0xfe00_0100)
    XCTAssertEqual(row.doorbellRegister.bitWidth, 32)
    XCTAssertEqual(row.doorbellPreserve, 0xffff_ffff_0000_0000)
    XCTAssertEqual(row.doorbellWrite, 1)
    XCTAssertEqual(row.nominalLatency, 500)
    XCTAssertEqual(row.maximumAccessRate, 1000)
    XCTAssertEqual(row.minimumTurnaroundTime, 250)
    XCTAssertNil(row.platformAckRegister)
    XCTAssertNil(row.commandCompleteRegister)
    XCTAssertNil(row.commandUpdateRegister)
    XCTAssertNil(row.errorStatusRegister)
    XCTAssertNil(row.hwregVersion)
  }

  func testHardwareReducedType2CarriesInterruptAndAcknowledgement() throws {
    let table = pccTable { pccAppendType2(&$0) }
    let (_, rows) = try pccDecode(table).get()
    let row = rows[0]
    XCTAssertEqual(row.type, 2)
    XCTAssertEqual(row.platformInterrupt, 44)
    XCTAssertEqual(row.interruptFlags, 0x1)
    XCTAssertEqual(row.doorbellRegister.space, 1)
    XCTAssertEqual(row.doorbellRegister.address, 0x800)
    let ack = try XCTUnwrap(row.platformAckRegister)
    XCTAssertEqual(ack.address, 0xfe00_0200)
    XCTAssertEqual(row.ackPreserve, 0xffff_0000)
    XCTAssertEqual(row.ackWrite, 4)
    XCTAssertEqual(row.minimumTurnaroundTime, 150)
    XCTAssertNil(row.commandCompleteRegister)
  }

  func testExtendedMasterCarriesCompleteUpdateAndErrorRegisters() throws {
    let table = pccTable { pccAppendExtended(&$0, type: 3) }
    let (_, rows) = try pccDecode(table).get()
    let row = rows[0]
    XCTAssertEqual(row.type, 3)
    XCTAssertEqual(row.byteLength, 0x400)
    XCTAssertEqual(row.minimumTurnaroundTime, 350)
    XCTAssertEqual(row.ackWrite, 0x10)
    let complete = try XCTUnwrap(row.commandCompleteRegister)
    XCTAssertEqual(complete.address, 0xfe00_0500)
    XCTAssertEqual(row.commandCompleteMask, 0x3)
    let update = try XCTUnwrap(row.commandUpdateRegister)
    XCTAssertEqual(update.address, 0xfe00_0600)
    XCTAssertEqual(row.commandUpdatePreserve, 0xaa)
    XCTAssertEqual(row.commandUpdateSet, 0x55)
    let error = try XCTUnwrap(row.errorStatusRegister)
    XCTAssertEqual(error.address, 0xfe00_0700)
    XCTAssertEqual(row.errorStatusMask, 0x8000_0000)
    XCTAssertNil(row.hwregVersion)
  }

  func testHardwareRegisterFormReadsTimingAfterErrorStatus() throws {
    let table = pccTable { pccAppendType5(&$0) }
    let (_, rows) = try pccDecode(table).get()
    let row = rows[0]
    XCTAssertEqual(row.type, 5)
    XCTAssertEqual(row.hwregVersion, 1)
    XCTAssertNil(row.platformInterrupt)
    XCTAssertEqual(row.baseAddress, 0x2300_0000)
    XCTAssertEqual(row.byteLength, 0x80)
    let complete = try XCTUnwrap(row.commandCompleteRegister)
    XCTAssertEqual(complete.address, 0xfe00_0900)
    XCTAssertEqual(row.commandCompleteMask, 0x1)
    let error = try XCTUnwrap(row.errorStatusRegister)
    XCTAssertEqual(error.address, 0xfe00_0a00)
    XCTAssertEqual(row.errorStatusMask, 0xffff_0000)
    // These values prove field order: the latency and turnaround follow the
    // error mask in the type 5 layout rather than preceding it.
    XCTAssertEqual(row.nominalLatency, 900)
    XCTAssertEqual(row.minimumTurnaroundTime, 450)
    XCTAssertEqual(row.maximumAccessRate, 0)
    XCTAssertNil(row.platformAckRegister)
    XCTAssertNil(row.commandUpdateRegister)
  }

  func testSeveralSubspacesKeepTableOrder() throws {
    let table = pccTable {
      pccAppendType0(&$0)
      pccAppendType2(&$0)
      pccAppendType5(&$0)
    }
    let (evidence, rows) = try pccDecode(table).get()
    XCTAssertEqual(evidence.count, 3)
    XCTAssertEqual(rows.map(\.type), [0, 2, 5])
  }

  func testSlaveSubspaceRequiresThePlatformInterruptFlag() {
    let table = pccTable(interruptCapable: false) { pccAppendExtended(&$0, type: 4) }
    XCTAssertEqual(pccFailure(table), .malformedEntry)
    let capable = pccTable(interruptCapable: true) { pccAppendExtended(&$0, type: 4) }
    XCTAssertEqual(try? pccDecode(capable).get().0.count, 1)
  }

  func testMalformedHeaderIsRefused() {
    var bytes = pccTable { pccAppendType0(&$0) }.bytes
    bytes[0] = UInt8(ascii: "X")
    XCTAssertEqual(pccFailure(TreeBlob(bytes: bytes)), .malformed)
    var damaged = pccTable { pccAppendType0(&$0) }.bytes
    damaged[40] = 1
    XCTAssertEqual(pccFailure(pccRepair(damaged)), .malformed)
    var sum = pccTable { pccAppendType0(&$0) }.bytes
    sum[50] ^= 0xff
    XCTAssertEqual(pccFailure(TreeBlob(bytes: sum)), .malformed)
  }

  func testTruncatedAndOverrunningEntriesAreRefused() {
    let truncated = pccTable {
      $0 += [UInt8](repeating: 0, count: 10)
      let at = 48
      $0[at] = 0
      $0[at + 1] = 62
    }
    XCTAssertEqual(pccFailure(truncated), .malformedEntry)
    let zeroLength = pccTable {
      $0 += [UInt8](repeating: 0, count: 62)
      $0[48] = 0
      $0[49] = 0
    }
    XCTAssertEqual(pccFailure(zeroLength), .malformedEntry)
  }

  func testReservedTypeIsRefused() {
    let table = pccTable {
      pccAppendType0(&$0)
      $0[48] = 6
    }
    XCTAssertEqual(pccFailure(table), .malformedEntry)
  }

  func testZeroSharedMemoryIsRefused() {
    let zeroBase = pccTable {
      pccAppendType0(&$0, base: 0)
    }
    XCTAssertEqual(pccFailure(zeroBase), .malformedEntry)
    let zeroLength = pccTable {
      pccAppendType0(&$0, length: 0)
    }
    XCTAssertEqual(pccFailure(zeroLength), .malformedEntry)
  }

  func testMalformedDoorbellRegisterIsRefused() {
    let pciSpace = pccTable {
      pccAppendType0(&$0)
      $0[48 + 24] = 2
    }
    XCTAssertEqual(pccFailure(pciSpace), .malformedEntry)
    let noAddress = pccTable {
      pccAppendType0(&$0, doorbell: 0)
    }
    XCTAssertEqual(pccFailure(noAddress), .malformedEntry)
    let oddWidth = pccTable {
      pccAppendType0(&$0)
      $0[48 + 25] = 7
    }
    XCTAssertEqual(pccFailure(oddWidth), .malformedEntry)
  }

  func testReservedInterruptFlagBitsAreRefused() {
    let table = pccTable {
      pccAppendType2(&$0)
      $0[48 + 6] = 0x4
    }
    XCTAssertEqual(pccFailure(table), .malformedEntry)
  }

  func testGenericReservedBytesAreRefusedWhenNonzero() {
    let table = pccTable {
      pccAppendType0(&$0)
      $0[48 + 3] = 1
    }
    XCTAssertEqual(pccFailure(table), .malformedEntry)
  }

  func testCapacityRefusalPublishesNothing() {
    let table = pccTable {
      pccAppendType0(&$0)
      pccAppendType0(&$0, base: 0x2400_0000)
    }
    XCTAssertEqual(pccFailure(table, capacity: 1), .capacity)
  }

  func testEmptyTableIsRefused() {
    XCTAssertEqual(pccFailure(pccTable { _ in }), .malformed)
  }

  func testLongerEntryKeepsItsStatedLength() throws {
    let table = pccTable {
      pccAppendType0(&$0)
      // Grow the entry by two trailing bytes beyond its canonical form.
      $0.insert(contentsOf: [0, 0], at: $0.count)
      $0[48 + 1] = 64
    }
    let (evidence, rows) = try pccDecode(table).get()
    XCTAssertEqual(evidence.count, 1)
    XCTAssertEqual(rows[0].entryLength, 64)
    XCTAssertEqual(rows[0].baseAddress, 0x2000_0000)
  }

  func testSharedMemoryMinimumLengthsAreEnforced() {
    let shortGeneric = pccTable {
      pccAppendType0(&$0, length: 8)
    }
    XCTAssertEqual(pccFailure(shortGeneric), .malformedEntry)
    let shortestGeneric = pccTable {
      pccAppendType0(&$0, length: 9)
    }
    XCTAssertEqual(try? pccDecode(shortestGeneric).get().0.count, 1)

    let shortExtended = pccTable {
      pccAppendExtended(&$0, type: 3)
      for byte in 0..<4 { $0[48 + 16 + byte] = 0 }
      $0[48 + 16] = 15
    }
    XCTAssertEqual(pccFailure(shortExtended), .malformedEntry)
  }

  func testTypeFiveMemorylessAndVersionForms() {
    let memoryless = pccTable {
      pccAppendType5(&$0)
      for byte in 0..<8 { $0[48 + 12 + byte] = 0 }
    }
    XCTAssertEqual(try? pccDecode(memoryless).get().0.count, 1)

    let shortMemory = pccTable {
      pccAppendType5(&$0)
      for byte in 0..<8 { $0[48 + 12 + byte] = 0 }
      $0[48 + 12] = 3
    }
    XCTAssertEqual(pccFailure(shortMemory), .malformedEntry)

    let wrongVersion = pccTable {
      pccAppendType5(&$0, version: 0)
    }
    XCTAssertEqual(pccFailure(wrongVersion), .malformedEntry)
  }

  func testHardwareReducedDoorbellMayUseFunctionalFixedHardware() throws {
    let table = pccTable {
      pccAppendType0(&$0)
      $0[48] = 1
      pccPut32(&$0, at: 48 + 2, 44)
      $0[48 + 6] = 0x2
      $0[48 + 24] = 0x7f
    }
    let rows = try pccDecode(table).get().1
    XCTAssertEqual(rows[0].doorbellRegister.space, 0x7f)

    let generic = pccTable {
      pccAppendType0(&$0)
      $0[48 + 24] = 0x7f
    }
    XCTAssertEqual(pccFailure(generic), .malformedEntry)
  }

  func testTypeOneLevelInterruptIsMalformed() {
    let level = pccTable {
      pccAppendType0(&$0)
      $0[48] = 1
      pccPut32(&$0, at: 48 + 2, 44)
      $0[48 + 6] = 0
    }
    XCTAssertEqual(pccFailure(level), .malformedEntry)
    let edge = pccTable {
      pccAppendType0(&$0)
      $0[48] = 1
      pccPut32(&$0, at: 48 + 2, 44)
      $0[48 + 6] = 2
    }
    XCTAssertEqual(try? pccDecode(edge).get().0.count, 1)
  }

  func testExtendedAcknowledgementPresenceFollowsInterruptMode() throws {
    let edge = pccTable {
      pccAppendExtended(&$0, type: 3)
      for byte in 0..<12 { $0[48 + 60 + byte] = 0 }
    }
    let row = try pccDecode(edge).get().1[0]
    XCTAssertNil(row.platformAckRegister)

    let level = pccTable {
      pccAppendExtended(&$0, type: 3)
      $0[48 + 6] = 0
      for byte in 0..<12 { $0[48 + 60 + byte] = 0 }
    }
    XCTAssertEqual(pccFailure(level), .malformedEntry)
  }

  func testResponderMayOmitDoorbellButNotErrorRegister() throws {
    let doorbellOnly = pccTable {
      pccAppendExtended(&$0, type: 4)
      for byte in 0..<12 { $0[48 + 20 + byte] = 0 }
    }
    let row = try pccDecode(doorbellOnly).get().1[0]
    XCTAssertEqual(row.doorbellRegister.address, 0)
    XCTAssertNotNil(row.errorStatusRegister)

    let table = pccTable {
      pccAppendExtended(&$0, type: 4)
      for byte in 0..<12 { $0[48 + 20 + byte] = 0 }
      for byte in 0..<12 { $0[48 + 144 + byte] = 0 }
    }
    XCTAssertEqual(pccFailure(table), .malformedEntry)
  }

  func testGlobalFlagReservedBitsAreRefused() {
    let table = pccTable { pccAppendType0(&$0) }
    var bytes: [UInt8] = []
    for index in 0..<table.byteCount() { bytes.append(table.byteAt(index)) }
    bytes[36] = 3
    XCTAssertEqual(pccFailure(pccRepair(bytes)), .malformed)
  }

  func testInterruptCapabilityControlsOnlyExtendedAcknowledgementNeed() throws {
    var typeOneAt = 0
    let typeOneIncapable = pccTable(interruptCapable: false) { bytes in
      typeOneAt = bytes.count
      pccAppendType0(&bytes)
      bytes[typeOneAt] = 1
      pccPut32(&bytes, at: typeOneAt + 2, 77)
      bytes[typeOneAt + 6] = 0  // level trigger, but no interrupt capability is global
    }
    XCTAssertEqual(pccFailure(typeOneIncapable), .malformedEntry)

    let typeOneCapable = pccTable(interruptCapable: true) { bytes in
      let at = bytes.count
      pccAppendType0(&bytes)
      bytes[at] = 1
      pccPut32(&bytes, at: at + 2, 77)
      bytes[at + 6] = 0
    }
    XCTAssertEqual(pccFailure(typeOneCapable), .malformedEntry)

    let typeThreeIncapable = pccTable(interruptCapable: false) { bytes in
      let at = bytes.count
      pccAppendExtended(&bytes, type: 3)
      bytes[at + 6] = 0
      for index in at + 60..<at + 72 { bytes[index] = 0 }
    }
    XCTAssertNotNil(try? pccDecode(typeThreeIncapable).get())
  }

  func testExtendedCommandCompleteMaskMustNameCompletionEvidence() {
    let table = pccTable {
      pccAppendExtended(&$0, type: 3)
      pccPut64(&$0, at: 48 + 108, 0)
    }
    XCTAssertEqual(pccFailure(table), .malformedEntry)
  }

  func testMoreThan256SubspacesAreMalformed() {
    let table = pccTable { bytes in
      for _ in 0..<257 { pccAppendType0(&bytes) }
    }
    XCTAssertEqual(pccFailure(table, capacity: 300), .malformed)
  }

}
