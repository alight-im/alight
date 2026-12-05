import KCore
import TarwinBoot
import Testing

private final class BindingBacking {
  var bytes: [UInt8]

  init(count: Int) {
    bytes = Array(repeating: 0, count: count)
  }
}

private struct BindingMemory: ByteBuffer {
  let backing: BindingBacking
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

// The fixture's machine: RSDP at 0x800, XSDT at 0x1000, MADT at 0x1800 and
// the type-0x10 mailbox page at 0x2000 inside one pinned window of 0x8000
// bytes. The handoff memory map is independent bytes describing the same
// physical machine.
private let bindingMailboxPage: UInt64 = 0x2000

private struct BindingFixture {
  static let rsdp: UInt64 = 0x800
  static let xsdt: UInt64 = 0x1000
  static let madt: UInt64 = 0x1800

  let backing = BindingBacking(count: 0x8000)
  var memory: BindingMemory

  init(command: UInt16 = 0) {
    memory = BindingMemory(backing: backing, limit: backing.bytes.count)
    writeRSDP()
    writeXSDT()
    writeMADT()
    memory.putByte(bindingMailboxPage, value: UInt8(command & 255))
    memory.putByte(bindingMailboxPage + 1, value: UInt8(command >> 8))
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

  private mutating func writeXSDT() {
    let length = 36 + 8
    memory.putLE(Self.xsdt, UInt64(ACPIFirmwareTableLayout.xsdtSignature), bytes: 4)
    memory.putLE(Self.xsdt + 4, UInt64(length), bytes: 4)
    memory.putByte(Self.xsdt + 8, value: 2)
    memory.putBytes(Self.xsdt + 10, Array("TARWIN".utf8))
    memory.putLE(Self.xsdt + 36, Self.madt, bytes: 8)
    memory.checksumACPI(start: Self.xsdt, length: length, checksumOffset: 9)
  }

  private mutating func writeMADT() {
    var record = [UInt8(0x10), 24, 1, 0, 0, 0, 0, 0]
    for shift in stride(from: 0, through: 56, by: 8) {
      record.append(UInt8((bindingMailboxPage >> UInt64(shift)) & 255))
    }
    for _ in 0..<8 { record.append(0) }
    var table = Array(repeating: UInt8(0), count: 44) + record
    table.replaceSubrange(0..<4, with: "APIC".utf8)
    for index in 0..<4 {
      table[4 + index] = UInt8(truncatingIfNeeded: table.count >> (8 * index))
    }
    table[8] = 6
    table[9] = 0 &- table.reduce(0, &+)
    memory.putBytes(Self.madt, table)
  }
}

private func admittedMailbox(_ memory: BindingMemory) throws
  -> ACPIMultiprocessorWakeupMailbox
{
  let result = admitACPIX64WakeupMailbox(memory, rsdp: BindingFixture.rsdp)
  return try #require(try result.get())
}

private func bindingMap(_ regions: [PhysicalRegion]) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(regions.count * 32)
  for region in regions {
    for offset in 0..<32 { bytes.append(regionByte(region, offset: UInt64(offset))) }
  }
  return bytes
}

private func standardRegions(
  mailboxKind: UInt32 = 5, mailboxBase: UInt64 = 0x1800, mailboxLength: UInt64 = 0x1800
) -> [PhysicalRegion] {
  [
    PhysicalRegion(base: 0x400, length: 0x400, kind: 1, attributes: 0),
    PhysicalRegion(base: mailboxBase, length: mailboxLength, kind: mailboxKind, attributes: 0),
    PhysicalRegion(base: 0x4000, length: 0x2000, kind: 0, attributes: 0),
  ]
}

private func bindResult(
  mailbox: ACPIMultiprocessorWakeupMailbox,
  regions: [PhysicalRegion],
  memory: BindingMemory
) -> Result<X64WakeupMailboxBinding, X64WakeupMailboxBindingFailure> {
  let mapBytes = bindingMap(regions)
  return mapBytes.withUnsafeBytes { map in
    X64WakeupMailboxBinding.admit(
      mailbox: mailbox, map: map, mapCount: UInt64(regions.count), source: memory)
  }
}

@Test func aNVSPageWithAQuiescentCommandBindsTheMailbox() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  let binding = try bindResult(
    mailbox: mailbox, regions: standardRegions(), memory: fixture.memory
  ).get()
  #expect(binding.mailbox.mailboxAddress == bindingMailboxPage)
}

@Test func exactFitCoverageBinds() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  let regions = standardRegions(mailboxBase: bindingMailboxPage, mailboxLength: 0x1000)
  let binding = try bindResult(mailbox: mailbox, regions: regions, memory: fixture.memory).get()
  #expect(binding.mailbox == mailbox)
}

@Test func aMailboxOutsideEveryEntryIsUncoveredEvidence() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  // acpiNVS coverage exists only above the mailbox page.
  let regions = standardRegions(mailboxBase: 0x3000, mailboxLength: 0x1000)
  let result = bindResult(mailbox: mailbox, regions: regions, memory: fixture.memory)
  #expect(result == .failure(.mailboxBaseUncovered))
}

@Test func aNonNVSKindIsNamedWithTheKindItFound() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  let result = bindResult(
    mailbox: mailbox, regions: standardRegions(mailboxKind: 1), memory: fixture.memory)
  #expect(result == .failure(.mailboxCoverageNotNVS(kind: 1)))
}

@Test func usableMemoryIsNeverMailboxBackingHoweverAligned() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  let result = bindResult(
    mailbox: mailbox, regions: standardRegions(mailboxKind: 0), memory: fixture.memory)
  #expect(result == .failure(.mailboxCoverageNotNVS(kind: 0)))
}

@Test func anEntryEndingInsideThePageIsFragmentedCoverage() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  // The NVS entry covers the mailbox base at 0x2000 but ends at 0x2800,
  // halfway through the 4 KiB page.
  let regions = standardRegions(mailboxBase: 0x1800, mailboxLength: 0x1000)
  let result = bindResult(mailbox: mailbox, regions: regions, memory: fixture.memory)
  #expect(
    result == .failure(.fragmentedMailboxCoverage(entryEnd: 0x2800, mailboxEnd: 0x3000)))
}

@Test func aWrongKindStillWinsOverFragmentation() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  let regions = standardRegions(mailboxKind: 4, mailboxBase: 0x1800, mailboxLength: 0x1000)
  let result = bindResult(mailbox: mailbox, regions: regions, memory: fixture.memory)
  #expect(result == .failure(.mailboxCoverageNotNVS(kind: 4)))
}

@Test func anEntryStartingInsideThePageDoesNotCoverItsBase() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  // The NVS entry begins at 0x2400, inside the page whose base is 0x2000.
  let regions = standardRegions(mailboxBase: 0x2400, mailboxLength: 0x1000)
  let result = bindResult(mailbox: mailbox, regions: regions, memory: fixture.memory)
  #expect(result == .failure(.mailboxBaseUncovered))
}

@Test func aCommandOutsideThePinnedWindowIsUnpinnedEvidence() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  let pinned = fixture.memory.limited(to: Int(bindingMailboxPage) + 1)
  let result = bindResult(mailbox: mailbox, regions: standardRegions(), memory: pinned)
  #expect(result == .failure(.mailboxCommandUnpinned))
}

@Test func aNonzeroFirstCommandIsExactEvidence() throws {
  let fixture = BindingFixture(command: 1)
  let mailbox = try admittedMailbox(fixture.memory)
  let result = bindResult(mailbox: mailbox, regions: standardRegions(), memory: fixture.memory)
  #expect(result == .failure(.mailboxCommandNotNoop(command: 1)))
}

@Test func aHighCommandByteIsReadLittleEndian() throws {
  let fixture = BindingFixture(command: 0x200)
  let mailbox = try admittedMailbox(fixture.memory)
  let result = bindResult(mailbox: mailbox, regions: standardRegions(), memory: fixture.memory)
  #expect(result == .failure(.mailboxCommandNotNoop(command: 0x200)))
}

@Test func aMutatedMapNamesTheEntryIndex() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  var regions = standardRegions()
  // Overlap: the second entry begins inside the first, which the immutable
  // map never carried at admission time.
  regions[1] = PhysicalRegion(base: 0x500, length: 0x2800, kind: 5, attributes: 0)
  let result = bindResult(mailbox: mailbox, regions: regions, memory: fixture.memory)
  #expect(result == .failure(.malformedMemoryMap(entryIndex: 1)))
}

@Test func aTruncatedMapIsExactSubstitutionEvidence() throws {
  let fixture = BindingFixture()
  let mailbox = try admittedMailbox(fixture.memory)
  let regions = standardRegions()
  var mapBytes = bindingMap(regions)
  mapBytes.removeLast(32)
  let result = mapBytes.withUnsafeBytes { map in
    X64WakeupMailboxBinding.admit(
      mailbox: mailbox, map: map, mapCount: UInt64(regions.count), source: fixture.memory)
  }
  #expect(
    result == .failure(
      .truncatedMemoryMap(
        requiredBytes: UInt64(regions.count) * 32, providedBytes: UInt64(mapBytes.count))))
}
