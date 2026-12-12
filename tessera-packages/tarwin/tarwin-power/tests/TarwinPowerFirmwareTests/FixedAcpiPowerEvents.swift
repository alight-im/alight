import KCore
import TarwinPowerFirmware
import XCTest

private func eventPut32(_ bytes: inout [UInt8], at offset: Int, _ value: UInt32) {
  for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

private func eventPut64(_ bytes: inout [UInt8], at offset: Int, _ value: UInt64) {
  for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
}

private func eventPutGAS(
  _ bytes: inout [UInt8], at offset: Int, space: UInt8, bitWidth: UInt8 = 32,
  bitOffset: UInt8 = 0, accessSize: UInt8 = 2, address: UInt64
) {
  bytes[offset] = space
  bytes[offset + 1] = bitWidth
  bytes[offset + 2] = bitOffset
  bytes[offset + 3] = accessSize
  eventPut64(&bytes, at: offset + 4, address)
}

private func eventRepairChecksum(_ table: TreeBlob) -> TreeBlob {
  var bytes = table.bytes
  bytes[9] = 0
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return TreeBlob(bytes: bytes)
}

private func eventFadt(
  length: Int = 276, flags: UInt32 = 0, hardwareReduced: Bool = false
) -> TreeBlob {
  var bytes = [UInt8](repeating: 0, count: length)
  bytes.replaceSubrange(0..<4, with: Array("FACP".utf8))
  eventPut32(&bytes, at: 4, UInt32(length))
  bytes[8] = 6
  var fixedFlags = flags
  if hardwareReduced { fixedFlags |= 1 << 20 }
  eventPut32(&bytes, at: 112, fixedFlags)
  if !hardwareReduced {
    eventPut32(&bytes, at: 56, 0x2000)
    eventPut32(&bytes, at: 60, 0x2004)
    bytes[88] = 4
  }
  return eventRepairChecksum(TreeBlob(bytes: bytes))
}

final class FixedAcpiPowerEventTests: XCTestCase {
  func testLegacyEventBlocksAndPositiveFeatureEvidenceAreDecoded() throws {
    let evidence = try fixedAcpiPowerEvents(eventFadt(flags: (1 << 7) | (1 << 14) | (1 << 16))).get()
    XCTAssertFalse(evidence.hardwareReduced)
    XCTAssertEqual(evidence.revision, 6)
    XCTAssertTrue(evidence.powerButtonFixedHardware)
    XCTAssertTrue(evidence.sleepButtonFixedHardware)
    XCTAssertTrue(evidence.rtcWakeFixedStatus)
    XCTAssertTrue(evidence.rtcWakeFromS4)
    XCTAssertTrue(evidence.pciExpressWake)
    XCTAssertTrue(evidence.rtcS4StatusValid)
    let pm1a = try XCTUnwrap(evidence.pm1aEvent)
    XCTAssertEqual(pm1a.legacyPort, 0x2000)
    XCTAssertNil(pm1a.extended)
    XCTAssertEqual(pm1a.byteLength, 4)
    XCTAssertEqual(pm1a.halfByteLength, 2)
    XCTAssertEqual(pm1a.enableByteOffset, 2)
    XCTAssertEqual(evidence.pm1bEvent?.legacyPort, 0x2004)
  }

  func testExtendedEventBlocksArePreservedBesideLegacyForms() throws {
    var bytes = eventFadt().bytes
    eventPutGAS(&bytes, at: 148, space: 1, address: 0x3000)
    eventPutGAS(&bytes, at: 160, space: 0, accessSize: 1, address: 0xfed0_0000)
    let evidence = try fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bytes))).get()
    XCTAssertEqual(evidence.pm1aEvent?.extended?.space, 1)
    XCTAssertEqual(evidence.pm1aEvent?.extended?.address, 0x3000)
    XCTAssertEqual(evidence.pm1bEvent?.extended?.space, 0)
    XCTAssertEqual(evidence.pm1bEvent?.extended?.address, 0xfed0_0000)
    XCTAssertEqual(evidence.pm1bEvent?.extended?.accessSize, 1)
  }

  func testRawFlagSensesAndHardwareReducedEvidenceAreExact() throws {
    let controlMethod = try fixedAcpiPowerEvents(eventFadt(flags: (1 << 4) | (1 << 5) | (1 << 6))).get()
    XCTAssertFalse(controlMethod.powerButtonFixedHardware)
    XCTAssertFalse(controlMethod.sleepButtonFixedHardware)
    XCTAssertFalse(controlMethod.rtcWakeFixedStatus)
    XCTAssertFalse(controlMethod.rtcWakeFromS4)

    var bytes = eventFadt(hardwareReduced: true).bytes
    eventPut32(&bytes, at: 56, 0xffff)
    eventPut32(&bytes, at: 60, 0xffff)
    bytes[88] = 1
    let evidence = try fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bytes))).get()
    XCTAssertTrue(evidence.hardwareReduced)
    XCTAssertNil(evidence.pm1aEvent)
    XCTAssertNil(evidence.pm1bEvent)
  }

  func testMalformedEventEvidenceIsRefused() {
    var oddLength = eventFadt().bytes
    oddLength[88] = 5
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: oddLength))),
      .failure(.malformedPowerEvent))

    var noPM1a = eventFadt().bytes
    eventPut32(&noPM1a, at: 56, 0)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: noPM1a))),
      .failure(.malformedPowerEvent))

    var misaligned = eventFadt().bytes
    eventPut32(&misaligned, at: 60, 0x2006)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: misaligned))),
      .failure(.malformedPowerEvent))

    var badSpace = eventFadt().bytes
    eventPutGAS(&badSpace, at: 148, space: 2, address: 0x3000)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: badSpace))),
      .failure(.malformedPowerEvent))

    var bitOffset = eventFadt().bytes
    eventPutGAS(&bitOffset, at: 148, space: 1, bitOffset: 1, address: 0x3000)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bitOffset))),
      .failure(.malformedPowerEvent))

    var zeroWidth = eventFadt().bytes
    eventPutGAS(&zeroWidth, at: 148, space: 1, bitWidth: 0, address: 0x3000)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: zeroWidth))),
      .failure(.malformedPowerEvent))

    var reserved = eventFadt().bytes
    reserved[111] = 1
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: reserved))), .failure(.malformed))

    var damaged = eventFadt().bytes
    damaged[45] ^= 1
    XCTAssertEqual(fixedAcpiPowerEvents(TreeBlob(bytes: damaged)), .failure(.malformed))
  }

  private func eventPutGPE0(_ bytes: inout [UInt8], port: UInt32, length: UInt8) {
    eventPut32(&bytes, at: 80, port)
    bytes[92] = length
  }

  private func eventPutGPE1(_ bytes: inout [UInt8], port: UInt32, length: UInt8, base: UInt8) {
    eventPut32(&bytes, at: 84, port)
    bytes[93] = length
    bytes[94] = base
  }

  func testAbsentGPEBlocksDecodeAsNoEvents() throws {
    let evidence = try fixedAcpiPowerEvents(eventFadt()).get()
    XCTAssertNil(evidence.generalPurposeEvents.gpe0)
    XCTAssertNil(evidence.generalPurposeEvents.gpe1)
    XCTAssertEqual(evidence.generalPurposeEvents.gpe1Base, 0)
  }

  func testLegacyGPEBlocksAreDecodedWithExactHalves() throws {
    var bytes = eventFadt().bytes
    eventPutGPE0(&bytes, port: 0xafe0, length: 16)
    eventPutGPE1(&bytes, port: 0xafe8, length: 8, base: 0x80)
    let evidence = try fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bytes))).get()
    let gpe0 = try XCTUnwrap(evidence.generalPurposeEvents.gpe0)
    XCTAssertEqual(gpe0.legacyPort, 0xafe0)
    XCTAssertNil(gpe0.extended)
    XCTAssertEqual(gpe0.byteLength, 16)
    XCTAssertEqual(gpe0.halfByteLength, 8)
    XCTAssertEqual(gpe0.enableByteOffset, 8)
    XCTAssertEqual(gpe0.eventCount, 64)
    let gpe1 = try XCTUnwrap(evidence.generalPurposeEvents.gpe1)
    XCTAssertEqual(gpe1.legacyPort, 0xafe8)
    XCTAssertEqual(gpe1.byteLength, 8)
    XCTAssertEqual(gpe1.eventCount, 32)
    XCTAssertEqual(evidence.generalPurposeEvents.gpe1Base, 0x80)
  }

  func testExtendedGPEBlocksArePreservedBesideLegacyForms() throws {
    var bytes = eventFadt().bytes
    eventPutGPE0(&bytes, port: 0xafe0, length: 16)
    eventPutGPE1(&bytes, port: 0, length: 4, base: 0x40)
    eventPutGAS(&bytes, at: 220, space: 1, accessSize: 1, address: 0xb000)
    eventPutGAS(&bytes, at: 232, space: 0, accessSize: 1, address: 0xfed0_1000)
    let evidence = try fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bytes))).get()
    XCTAssertEqual(evidence.generalPurposeEvents.gpe0?.extended?.space, 1)
    XCTAssertEqual(evidence.generalPurposeEvents.gpe0?.extended?.address, 0xb000)
    XCTAssertEqual(evidence.generalPurposeEvents.gpe0?.extended?.accessSize, 1)
    let gpe1 = try XCTUnwrap(evidence.generalPurposeEvents.gpe1)
    XCTAssertEqual(gpe1.legacyPort, 0)
    XCTAssertEqual(gpe1.extended?.space, 0)
    XCTAssertEqual(gpe1.extended?.address, 0xfed0_1000)
  }

  func testGPEBlocksAreAbsentOnHardwareReducedMachines() throws {
    var bytes = eventFadt(hardwareReduced: true).bytes
    eventPutGPE0(&bytes, port: 0xafe0, length: 16)
    let evidence = try fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bytes))).get()
    XCTAssertTrue(evidence.hardwareReduced)
    XCTAssertNil(evidence.generalPurposeEvents.gpe0)
    XCTAssertNil(evidence.generalPurposeEvents.gpe1)
  }

  func testMalformedGPEEvidenceIsRefused() {
    var oddLength = eventFadt().bytes
    eventPutGPE0(&oddLength, port: 0xafe0, length: 9)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: oddLength))),
      .failure(.malformedGeneralPurposeEvent))

    var noAddress = eventFadt().bytes
    noAddress[92] = 8
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: noAddress))),
      .failure(.malformedGeneralPurposeEvent))

    var noLength = eventFadt().bytes
    eventPut32(&noLength, at: 80, 0xafe0)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: noLength))),
      .failure(.malformedGeneralPurposeEvent))

    var lengthlessGPE1 = eventFadt().bytes
    eventPut32(&lengthlessGPE1, at: 84, 0xafe8)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: lengthlessGPE1))),
      .failure(.malformedGeneralPurposeEvent))

    var baseWithoutBlock = eventFadt().bytes
    baseWithoutBlock[94] = 0x80
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: baseWithoutBlock))),
      .failure(.malformedGeneralPurposeEvent))

    var badSpace = eventFadt().bytes
    eventPutGPE0(&badSpace, port: 0, length: 8)
    eventPutGAS(&badSpace, at: 220, space: 2, address: 0xb000)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: badSpace))),
      .failure(.malformedGeneralPurposeEvent))

    var bitOffset = eventFadt().bytes
    eventPutGPE0(&bitOffset, port: 0, length: 8)
    eventPutGAS(&bitOffset, at: 220, space: 1, bitOffset: 4, address: 0xb000)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bitOffset))),
      .failure(.malformedGeneralPurposeEvent))

    var zeroWidth = eventFadt().bytes
    eventPutGPE0(&zeroWidth, port: 0, length: 8)
    eventPutGAS(&zeroWidth, at: 220, space: 1, bitWidth: 0, address: 0xb000)
    XCTAssertEqual(
      fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: zeroWidth))),
      .failure(.malformedGeneralPurposeEvent))

    // Unlike the PM1 blocks, a byte-wide GPE address needs no alignment.
    var unaligned = eventFadt().bytes
    eventPutGPE0(&unaligned, port: 0, length: 8)
    eventPutGAS(&unaligned, at: 220, space: 1, accessSize: 1, address: 0xb001)
    XCTAssertNoThrow(
      try fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: unaligned))).get())
  }

  func testGPEExtendedFormNeedsALongEnoughTable() throws {
    // A table ending before X_GPE1_BLK keeps only the legacy/extended forms
    // it actually carries; the extended form is absent rather than imagined.
    var bytes = eventFadt(length: 232).bytes
    eventPutGPE0(&bytes, port: 0xafe0, length: 16)
    eventPutGPE1(&bytes, port: 0xafe8, length: 4, base: 0x40)
    let evidence = try fixedAcpiPowerEvents(eventRepairChecksum(TreeBlob(bytes: bytes))).get()
    XCTAssertNotNil(evidence.generalPurposeEvents.gpe0)
    XCTAssertNil(evidence.generalPurposeEvents.gpe1?.extended)
    XCTAssertEqual(evidence.generalPurposeEvents.gpe1?.legacyPort, 0xafe8)
  }
}
