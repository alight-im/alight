import Testing

@testable import TarwinHV

private let avicTablePage: UInt64 = 0x2_0000

private func avicTableReader(_ memory: UnsafeMutableRawPointer) -> (UInt64, Int) -> UInt64? {
  { physical, width in
    guard physical >= avicTablePage, physical + UInt64(width) <= avicTablePage + 4096,
      width == 4 || width == 8
    else { return nil }
    var value: UInt64 = 0
    for index in 0..<width {
      value |= UInt64(memory.load(fromByteOffset: Int(physical - avicTablePage) + index, as: UInt8.self))
        << UInt64(8 * index)
    }
    return value
  }
}

private func avicTableWriter(_ memory: UnsafeMutableRawPointer) -> (UInt64, Int, UInt64) -> Bool {
  { physical, width, value in
    guard physical >= avicTablePage, physical + UInt64(width) <= avicTablePage + 4096,
      width == 4 || width == 8, width == 8 || value >> 32 == 0
    else { return false }
    for index in 0..<width {
      memory.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(8 * index)),
        toByteOffset: Int(physical - avicTablePage) + index, as: UInt8.self)
    }
    return true
  }
}

private func avicClearedTable() -> UnsafeMutableRawPointer {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  return memory
}

@Test func avicLogicalEntryCompositionIsExact() throws {
  let valid = try #require(X64AvicTables.logicalEntry(logicalApicID: 0x80, valid: true))
  #expect(valid == 0x80 | (1 << 8))
  let invalid = try #require(X64AvicTables.logicalEntry(logicalApicID: 0x80, valid: false))
  #expect(invalid == 0x80)
  // Wider-than-xAPIC identifiers are refused rather than truncated.
  #expect(X64AvicTables.logicalEntry(logicalApicID: 0x100, valid: true) == nil)
  #expect(X64AvicTables.logicalEntry(logicalApicID: 0xffff_ffff, valid: true) == nil)
}

@Test func avicLogicalIdentifierRoundTripAndRejection() throws {
  let entry = try #require(X64AvicTables.logicalEntry(logicalApicID: 0x40, valid: true))
  let decoded = try #require(X64AvicTables.logicalIdentifier(entry: entry))
  #expect(decoded.id == 0x40 && decoded.valid)
  let zero = try #require(X64AvicTables.logicalIdentifier(entry: 0))
  #expect(zero.id == 0 && !zero.valid)
  // Bytes outside the encoding are corruption evidence, not routing input.
  #expect(X64AvicTables.logicalIdentifier(entry: 1 << 9) == nil)
  #expect(X64AvicTables.logicalIdentifier(entry: UInt64(1) << 63) == nil)
}

@Test func avicXapicLogicalIdentifierExtraction() {
  // The xAPIC identifier is the logical destination register's top byte.
  #expect(X64AvicTables.xapicLogicalIdentifier(ldr: 0x80 << 24) == 0x80)
  #expect(X64AvicTables.xapicLogicalIdentifier(ldr: 0) == 0)
  // The derived thirty-two-bit x2 form and partial-register noise refuse.
  #expect(X64AvicTables.xapicLogicalIdentifier(ldr: (2 << 16) | (1 << 2)) == nil)
  #expect(X64AvicTables.xapicLogicalIdentifier(ldr: (0x80 << 24) | 1) == nil)
}

@Test func avicTableEntryPublicationBounds() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let write = avicTableWriter(memory)
  // Misaligned or null tables and out-of-capacity indices publish nothing.
  #expect(!X64AvicTables.publishEntry(table: 0, index: 0, entry: 1, write))
  #expect(!X64AvicTables.publishEntry(table: avicTablePage + 8, index: 0, entry: 1, write))
  #expect(
    !X64AvicTables.publishEntry(
      table: avicTablePage, index: X64AvicTables.entryCapacity, entry: 1, write))
  #expect((0..<4096).allSatisfy { memory.load(fromByteOffset: $0, as: UInt8.self) == 0 })
  // The last in-capacity index writes exactly eight bytes at the page end.
  #expect(
    X64AvicTables.publishEntry(
      table: avicTablePage, index: X64AvicTables.entryCapacity - 1, entry: 0x1122_3344_5566_7788,
      write))
  #expect(memory.load(fromByteOffset: 4088, as: UInt8.self) == 0x88)
  #expect(memory.load(fromByteOffset: 4095, as: UInt8.self) == 0x11)
  #expect(memory.load(fromByteOffset: 4087, as: UInt8.self) == 0)
  #expect(memory.load(fromByteOffset: 0, as: UInt8.self) == 0)
}

@Test func avicPhysicalEntryPublicationAndDeschedule() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let read = avicTableReader(memory)
  let write = avicTableWriter(memory)
  let composed = try #require(
    SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 9, running: true, x2: false))
  #expect(
    X64AvicTables.publishPhysical(table: avicTablePage, index: 3, entry: composed, write))
  let stored = try #require(X64AvicTables.entry(table: avicTablePage, index: 3, read))
  #expect(stored == composed.raw)
  #expect(stored & 0xff == 9 && stored >> 63 == 1 && stored & (1 << 62) != 0)
  #expect(stored & 0x000f_ffff_ffff_f000 == 0x5000)

  // Descheduling clears exactly the running bit and keeps every other byte.
  #expect(
    X64AvicTables.deschedulePhysical(table: avicTablePage, index: 3, read, write))
  let cleared = try #require(X64AvicTables.entry(table: avicTablePage, index: 3, read))
  #expect(cleared == composed.descheduled())
  #expect(cleared & (1 << 62) == 0 && cleared >> 63 == 1)
  #expect(cleared & 0x000f_ffff_ffff_f000 == 0x5000 && cleared & 0xff == 9)

  // Descheduling an already-quiet entry is the exact no-op completion.
  #expect(
    X64AvicTables.deschedulePhysical(table: avicTablePage, index: 3, read, write))
  #expect(
    X64AvicTables.entry(table: avicTablePage, index: 3, read) == composed.descheduled())
}

@Test func avicPhysicalDescheduleNeverRepublishesStaleEvidence() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let read = avicTableReader(memory)
  let write = avicTableWriter(memory)
  let first = try #require(
    SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 9, running: true, x2: false))
  let second = try #require(
    SVMAvicPhysicalEntry(backingPage: 0x9000, hostApicID: 12, running: true, x2: false))
  #expect(X64AvicTables.publishPhysical(table: avicTablePage, index: 1, entry: first, write))
  // Another owner republishes the entry for a migrated vCPU; descheduling
  // must clear the running bit of the machine's current entry, never of a
  // remembered composition.
  #expect(X64AvicTables.publishPhysical(table: avicTablePage, index: 1, entry: second, write))
  #expect(X64AvicTables.deschedulePhysical(table: avicTablePage, index: 1, read, write))
  let stored = try #require(X64AvicTables.entry(table: avicTablePage, index: 1, read))
  #expect(stored == second.descheduled())
  #expect(stored & 0x000f_ffff_ffff_f000 == 0x9000 && stored & 0xff == 12)
}

@Test func avicLogicalPublicationAndInvalidation() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let read = avicTableReader(memory)
  let write = avicTableWriter(memory)
  // Flat-mode logical destination of processor 3 publishes valid.
  #expect(
    X64AvicTables.publishLogical(
      table: avicTablePage, index: 3, ldr: 0x08 << 24, valid: true, write))
  let stored = try #require(X64AvicTables.entry(table: avicTablePage, index: 3, read))
  let decoded = try #require(X64AvicTables.logicalIdentifier(entry: stored))
  #expect(decoded.id == 0x08 && decoded.valid)

  // A register value outside the xAPIC encoding publishes nothing.
  #expect(
    !X64AvicTables.publishLogical(
      table: avicTablePage, index: 3, ldr: (2 << 16) | (1 << 2), valid: true, write))
  #expect(X64AvicTables.entry(table: avicTablePage, index: 3, read) == stored)

  // Invalidation is the all-zero invalid encoding.
  #expect(X64AvicTables.invalidateLogical(table: avicTablePage, index: 3, write))
  #expect(X64AvicTables.entry(table: avicTablePage, index: 3, read) == 0)
}

@Test func avicTablePublicationFailsClosedOnPartialMachineMemory() {
  // A writer that cannot complete the eight-byte store publishes nothing.
  let refusing: (UInt64, Int, UInt64) -> Bool = { _, _, _ in false }
  #expect(
    !X64AvicTables.publishEntry(table: avicTablePage, index: 0, entry: 1, refusing))
  let narrow: (UInt64, Int, UInt64) -> Bool = { _, width, _ in width != 8 }
  #expect(
    !X64AvicTables.publishEntry(table: avicTablePage, index: 0, entry: 1, narrow))
  let unreadable: (UInt64, Int) -> UInt64? = { _, _ in nil }
  #expect(X64AvicTables.entry(table: avicTablePage, index: 0, unreadable) == nil)
  #expect(X64AvicTables.entry(table: 0, index: 0, unreadable) == nil)
}
