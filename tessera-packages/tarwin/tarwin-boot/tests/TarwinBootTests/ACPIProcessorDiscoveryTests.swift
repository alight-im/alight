import KCore
import TarwinBoot
import Testing

private final class ACPIBacking {
  var bytes: [UInt8]

  init(count: Int) {
    bytes = Array(repeating: 0, count: count)
  }
}

private struct ACPIMemory: ByteBuffer {
  let backing: ACPIBacking
  let limit: Int

  func byteCount() -> UInt64 { UInt64(limit) }
  func byteAt(_ offset: UInt64) -> UInt8 { backing.bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { backing.bytes[Int(offset)] = value }

  mutating func putLE(_ offset: UInt64, _ value: UInt64, bytes: Int) {
    for index in 0..<bytes {
      putByte(offset + UInt64(index), value: UInt8((value >> UInt64(8 * index)) & 255))
    }
  }

  mutating func putBytes(_ offset: UInt64, _ bytes: [UInt8]) {
    for index in bytes.indices { putByte(offset + UInt64(index), value: bytes[index]) }
  }

  mutating func checksumACPI(start: UInt64, length: Int, checksumOffset: UInt64) {
    putByte(start + checksumOffset, value: 0)
    var sum: UInt8 = 0
    for index in 0..<length { sum &+= byteAt(start + UInt64(index)) }
    putByte(start + checksumOffset, value: 0 &- sum)
  }

  func limited(to count: Int) -> Self {
    Self(backing: backing, limit: count)
  }
}

private func discoveryLocalAPIC(uid: UInt8, id: UInt8) -> [UInt8] {
  [0, 8, uid, id, 1, 0, 0, 0]
}

private func discoveryMADT(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for index in 0..<4 {
    table[4 + index] = UInt8(truncatingIfNeeded: table.count >> (8 * index))
  }
  table[8] = 6
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private struct ACPIFixture {
  static let rsdp: UInt64 = 0x800
  static let xsdt: UInt64 = 0x1000
  static let madt: UInt64 = 0x1800

  let backing = ACPIBacking(count: 0x2400)
  var memory: ACPIMemory

  init(madtRecords: [UInt8]? = nil, xsdtEntries: [UInt64]? = nil) {
    memory = ACPIMemory(backing: backing, limit: backing.bytes.count)
    let records = madtRecords
      ?? (discoveryLocalAPIC(uid: 11, id: 11) + discoveryLocalAPIC(uid: 22, id: 22))
    let entries = xsdtEntries ?? [Self.madt]
    writeMADT(records: records)
    writeXSDT(entries: entries)
    writeRSDP()
  }

  private mutating func writeRSDP() {
    memory.putLE(Self.rsdp, ACPIFirmwareTableLayout.rsdpSignature, bytes: 8)
    memory.putBytes(Self.rsdp + 9, Array("TARWIN".utf8))
    memory.putByte(Self.rsdp + 15, value: 2)
    memory.putLE(Self.rsdp + 20, UInt64(ACPIFirmwareTableLayout.rsdpBytes), bytes: 4)
    memory.putLE(Self.rsdp + 24, Self.xsdt, bytes: 8)
    memory.checksumACPI(start: Self.rsdp, length: 20, checksumOffset: 8)
    memory.checksumACPI(start: Self.rsdp, length: 36, checksumOffset: 32)
  }

  private mutating func writeXSDT(entries: [UInt64]) {
    let length = 36 + entries.count * 8
    memory.putLE(Self.xsdt, UInt64(ACPIFirmwareTableLayout.xsdtSignature), bytes: 4)
    memory.putLE(Self.xsdt + 4, UInt64(length), bytes: 4)
    memory.putByte(Self.xsdt + 8, value: 2)
    memory.putBytes(Self.xsdt + 10, Array("TARWIN".utf8))
    for (index, entry) in entries.enumerated() {
      memory.putLE(Self.xsdt + 36 + UInt64(index * 8), entry, bytes: 8)
    }
    memory.checksumACPI(start: Self.xsdt, length: length, checksumOffset: 9)
  }

  private mutating func writeMADT(records: [UInt8]) {
    memory.putBytes(Self.madt, discoveryMADT(records))
  }

  mutating func replaceMADT(records: [UInt8]) {
    writeMADT(records: records)
  }
}

private struct DiscoveredInventory: Equatable {
  var hardwareIDs: [UInt64]
  var acpiUIDs: [UInt32?]
}

private func inventoryResult(
  _ memory: ACPIMemory, capacity: Int = 4
) -> Result<DiscoveredInventory, ACPIProcessorDiscoveryFailure> {
  var output = Array(repeating: FirmwareProcessor.empty, count: capacity)
  return output.withUnsafeMutableBufferPointer { storage in
    switch admitACPIProcessors(memory, rsdp: ACPIFixture.rsdp, family: .x64, into: storage) {
    case .success(let count):
      let processors = Array(storage.prefix(count))
      return .success(DiscoveredInventory(
        hardwareIDs: processors.map(\.hardwareID), acpiUIDs: processors.map(\.acpiUID)))
    case .failure(let failure): return .failure(failure)
    }
  }
}

@Test func acpiRootChainAdmitsTheFirmwareProcessorInventory() throws {
  let fixture = ACPIFixture()
  let inventory = try #require(try? inventoryResult(fixture.memory).get())
  #expect(inventory.hardwareIDs == [11, 22] && inventory.acpiUIDs == [11, 22])
}

@Test func rsdpChecksumMismatchIsExactDiscoveryEvidence() {
  var fixture = ACPIFixture()
  fixture.memory.putByte(ACPIFixture.rsdp + 9, value: 0xff)
  #expect(
    inventoryResult(fixture.memory)
      == .failure(.firmware(.rsdpChecksumMismatch)))
}

@Test func unsupportedRSDPRevisionIsExactDiscoveryEvidence() {
  var fixture = ACPIFixture()
  fixture.memory.putByte(ACPIFixture.rsdp + 15, value: 1)
  #expect(
    inventoryResult(fixture.memory)
      == .failure(.firmware(.unsupportedRSDPRevision(1))))
}

@Test func xsdtChecksumMismatchIsExactDiscoveryEvidence() {
  var fixture = ACPIFixture()
  fixture.memory.putByte(ACPIFixture.xsdt + 36, value: 1)
  #expect(
    inventoryResult(fixture.memory)
      == .failure(.firmware(.xsdtChecksumMismatch)))
}

@Test func madtChecksumMismatchIsExactDiscoveryEvidence() {
  var fixture = ACPIFixture()
  fixture.memory.putByte(ACPIFixture.madt + 44, value: 0xff)
  #expect(
    inventoryResult(fixture.memory)
      == .failure(.firmware(.madtChecksumMismatch)))
}

@Test func missingMADTIsExactDiscoveryEvidence() {
  let missing = ACPIFixture(xsdtEntries: [])
  #expect(inventoryResult(missing.memory) == .failure(.firmware(.missingMADT)))
}

@Test func duplicateMADTIsExactDiscoveryEvidence() {
  let duplicate = ACPIFixture(xsdtEntries: [ACPIFixture.madt, ACPIFixture.madt])
  #expect(
    inventoryResult(duplicate.memory)
      == .failure(.firmware(.duplicateMADT(entryIndex: 1))))
}

@Test func duplicateProcessorIdentitySurvivesAsInventoryEvidence() {
  let duplicate = discoveryLocalAPIC(uid: 11, id: 11) + discoveryLocalAPIC(uid: 12, id: 11)
  let fixture = ACPIFixture(madtRecords: duplicate)
  #expect(
    inventoryResult(fixture.memory)
      == .failure(.inventory(.duplicateProcessorHardwareID(hardwareID: 11))))
}

@Test func anXSDTEntryOutsideThePinnedWindowCannotBeProvenNotToBeAMADT() {
  let fixture = ACPIFixture()
  let limited = fixture.memory.limited(to: Int(ACPIFixture.xsdt + 44))
  #expect(
    inventoryResult(limited)
      == .failure(.firmware(.xsdtEntryOutsideWindow(
        index: 0, pointer: ACPIFixture.madt, windowBytes: ACPIFixture.xsdt + 44))))
}

@Test func processorScratchCapacityIsExactInventoryEvidence() {
  let fixture = ACPIFixture()
  var output = Array(repeating: FirmwareProcessor.empty, count: 1)
  let failure: ACPIProcessorDiscoveryFailure? = output.withUnsafeMutableBufferPointer { storage in
    if case .failure(let failure) = admitACPIProcessors(
      fixture.memory, rsdp: ACPIFixture.rsdp, family: .x64, into: storage)
    {
      return failure
    }
    return nil
  }
  #expect(failure == .inventory(.processorScratchTooSmall(processorIndex: 1, provided: 1)))
}
