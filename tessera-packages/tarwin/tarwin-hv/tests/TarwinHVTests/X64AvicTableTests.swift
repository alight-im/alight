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

@Test func avicLogicalEntryCompositionIsTheArchitecturalTargetForm() throws {
  let valid = try #require(X64AvicTables.logicalEntry(guestPhysicalApicID: 0x80, valid: true))
  #expect(valid == 0x8000_0080)
  let invalid = try #require(X64AvicTables.logicalEntry(guestPhysicalApicID: 0x80, valid: false))
  #expect(invalid == 0x80)
  // The entry carries an xAPIC-width guest physical target. Wider identifiers
  // are refused rather than truncated into another processor's table entry.
  #expect(X64AvicTables.logicalEntry(guestPhysicalApicID: 0x100, valid: true) == nil)
  #expect(X64AvicTables.logicalEntry(guestPhysicalApicID: 0xffff_ffff, valid: true) == nil)
}

@Test func avicLogicalTargetRoundTripAndReservedRejection() throws {
  let entry = try #require(X64AvicTables.logicalEntry(guestPhysicalApicID: 0x40, valid: true))
  let decoded = try #require(X64AvicTables.logicalTarget(entry: entry))
  #expect(decoded.id == 0x40 && decoded.valid)
  let zero = try #require(X64AvicTables.logicalTarget(entry: 0))
  #expect(zero.id == 0 && !zero.valid)
  // Bits 8...30 are reserved. They are machine-memory corruption evidence,
  // not routing input or a second copy of the logical identifier.
  #expect(X64AvicTables.logicalTarget(entry: 1 << 8) == nil)
  #expect(X64AvicTables.logicalTarget(entry: 1 << 30) == nil)
}

@Test func avicFlatLogicalIndexRequiresExactlyOneBit() {
  #expect(X64AvicTables.logicalIndex(ldr: 0x01 << 24, flat: true) == 0)
  #expect(X64AvicTables.logicalIndex(ldr: 0x08 << 24, flat: true) == 3)
  #expect(X64AvicTables.logicalIndex(ldr: 0x80 << 24, flat: true) == 7)
  // Zero, multiple membership bits, an x2-style derived value and noise in
  // the register's low bytes do not name one logical-table entry.
  #expect(X64AvicTables.logicalIndex(ldr: 0, flat: true) == nil)
  #expect(X64AvicTables.logicalIndex(ldr: 0x03 << 24, flat: true) == nil)
  #expect(X64AvicTables.logicalIndex(ldr: (2 << 16) | (1 << 2), flat: true) == nil)
  #expect(X64AvicTables.logicalIndex(ldr: (0x80 << 24) | 1, flat: true) == nil)
}

@Test func avicClusterLogicalIndexIsClusterThenMemberBit() {
  // Cluster mode indexes four member bits within each non-broadcast cluster.
  #expect(X64AvicTables.logicalIndex(ldr: 0x11 << 24, flat: false) == 4)
  #expect(X64AvicTables.logicalIndex(ldr: 0x12 << 24, flat: false) == 5)
  #expect(X64AvicTables.logicalIndex(ldr: 0x24 << 24, flat: false) == 10)
  #expect(X64AvicTables.logicalIndex(ldr: 0xe8 << 24, flat: false) == 59)
  // Cluster fifteen is broadcast-only, and zero or multiple member bits do
  // not name one table entry.
  #expect(X64AvicTables.logicalIndex(ldr: 0xf1 << 24, flat: false) == nil)
  #expect(X64AvicTables.logicalIndex(ldr: 0x10 << 24, flat: false) == nil)
  #expect(X64AvicTables.logicalIndex(ldr: 0x13 << 24, flat: false) == nil)
}

@Test func avicReservedDestinationFormatNamesNoLogicalEntry() {
  #expect(
    X64AvicTables.logicalIndex(ldr: 0x08 << 24, destinationFormat: 0xf000_0000) == 3)
  #expect(
    X64AvicTables.logicalIndex(ldr: 0x24 << 24, destinationFormat: 0x0000_0000) == 10)
  // Reserved destination-format encodings are neither flat nor cluster mode.
  // They cannot borrow cluster fifteen's broadcast behavior or any individual
  // logical-table entry.
  for format in [UInt32(1), 2, 7, 0xe] {
    #expect(
      X64AvicTables.logicalIndex(ldr: 0x24 << 24, destinationFormat: format << 28) == nil)
  }
}

@Test func avicPhysicalTableEntryPublicationBounds() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let write = avicTableWriter(memory)
  // Misaligned or null tables and out-of-capacity indices publish nothing.
  #expect(!X64AvicTables.publishPhysicalEntry(table: 0, index: 0, entry: 1, write))
  #expect(!X64AvicTables.publishPhysicalEntry(table: avicTablePage + 8, index: 0, entry: 1, write))
  #expect(
    !X64AvicTables.publishPhysicalEntry(
      table: avicTablePage, index: X64AvicTables.physicalEntryCapacity, entry: 1, write))
  #expect((0..<4096).allSatisfy { memory.load(fromByteOffset: $0, as: UInt8.self) == 0 })
  // The last in-capacity index writes exactly eight bytes at the page end.
  #expect(
    X64AvicTables.publishPhysicalEntry(
      table: avicTablePage, index: X64AvicTables.physicalEntryCapacity - 1,
      entry: 0x1122_3344_5566_7788, write))
  #expect(memory.load(fromByteOffset: 4088, as: UInt8.self) == 0x88)
  #expect(memory.load(fromByteOffset: 4095, as: UInt8.self) == 0x11)
  #expect(memory.load(fromByteOffset: 4087, as: UInt8.self) == 0)
  #expect(memory.load(fromByteOffset: 0, as: UInt8.self) == 0)
}

@Test func avicLogicalTableEntryPublicationBounds() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let write = avicTableWriter(memory)
  #expect(!X64AvicTables.publishLogicalEntry(table: 0, index: 0, entry: 1, write))
  #expect(!X64AvicTables.publishLogicalEntry(table: avicTablePage + 4, index: 0, entry: 1, write))
  #expect(
    !X64AvicTables.publishLogicalEntry(
      table: avicTablePage, index: X64AvicTables.logicalEntryCapacity, entry: 1, write))
  // The last in-capacity logical index writes exactly four bytes at the page end.
  #expect(
    X64AvicTables.publishLogicalEntry(
      table: avicTablePage, index: X64AvicTables.logicalEntryCapacity - 1,
      entry: 0x8000_0042, write))
  #expect(memory.load(fromByteOffset: 4092, as: UInt8.self) == 0x42)
  #expect(memory.load(fromByteOffset: 4095, as: UInt8.self) == 0x80)
  #expect(memory.load(fromByteOffset: 4091, as: UInt8.self) == 0)
}

@Test func avicPhysicalEntryPublicationAndDeschedule() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let read = avicTableReader(memory)
  let write = avicTableWriter(memory)
  let composed = try #require(
    SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 0x109, running: true))
  #expect(X64AvicTables.publishPhysical(table: avicTablePage, index: 3, entry: composed, write))
  let stored = try #require(X64AvicTables.physicalEntry(table: avicTablePage, index: 3, read))
  #expect(stored == composed.raw)
  #expect(stored & 0xfff == 0x109 && stored >> 63 == 1 && stored & (1 << 62) != 0)
  #expect(stored & 0x000f_ffff_ffff_f000 == 0x5000)

  // Descheduling clears exactly the running bit and keeps every other byte.
  #expect(X64AvicTables.deschedulePhysical(table: avicTablePage, index: 3, read, write))
  let cleared = try #require(X64AvicTables.physicalEntry(table: avicTablePage, index: 3, read))
  #expect(cleared == composed.descheduled())
  #expect(cleared & (1 << 62) == 0 && cleared >> 63 == 1)
  #expect(cleared & 0x000f_ffff_ffff_f000 == 0x5000 && cleared & 0xfff == 0x109)

  // Descheduling an already-quiet entry is the exact no-op completion.
  #expect(X64AvicTables.deschedulePhysical(table: avicTablePage, index: 3, read, write))
  #expect(X64AvicTables.physicalEntry(table: avicTablePage, index: 3, read) == composed.descheduled())
}

@Test func avicPhysicalDescheduleNeverRepublishesStaleEvidence() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let read = avicTableReader(memory)
  let write = avicTableWriter(memory)
  let first = try #require(
    SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 9, running: true))
  let second = try #require(
    SVMAvicPhysicalEntry(backingPage: 0x9000, hostApicID: 12, running: true))
  #expect(X64AvicTables.publishPhysical(table: avicTablePage, index: 1, entry: first, write))
  // Another owner republishes the entry for a migrated vCPU; descheduling
  // must clear the running bit of the machine's current entry, never of a
  // remembered composition.
  #expect(X64AvicTables.publishPhysical(table: avicTablePage, index: 1, entry: second, write))
  #expect(X64AvicTables.deschedulePhysical(table: avicTablePage, index: 1, read, write))
  let stored = try #require(X64AvicTables.physicalEntry(table: avicTablePage, index: 1, read))
  #expect(stored == second.descheduled())
  #expect(stored & 0x000f_ffff_ffff_f000 == 0x9000 && stored & 0xfff == 12)
}

@Test func avicLogicalPublicationAndInvalidation() throws {
  let memory = avicClearedTable()
  defer { memory.deallocate() }
  let read = avicTableReader(memory)
  let write = avicTableWriter(memory)
  // Flat-mode logical bit 3 stores the guest physical target in the entry at
  // index 3; the logical identifier itself is the index, not entry payload.
  #expect(
    X64AvicTables.publishLogical(
      table: avicTablePage, ldr: 0x08 << 24, flat: true, guestPhysicalApicID: 7,
      valid: true, write))
  let stored = try #require(X64AvicTables.logicalEntry(table: avicTablePage, index: 3, read))
  #expect(stored == 0x8000_0007)
  #expect(X64AvicTables.logicalEntry(table: avicTablePage, index: 0, read) == 0)

  // Cluster 2 member bit 2 is index 2 × 4 + 2.
  #expect(
    X64AvicTables.publishLogical(
      table: avicTablePage, ldr: 0x24 << 24, flat: false, guestPhysicalApicID: 9,
      valid: true, write))
  #expect(X64AvicTables.logicalEntry(table: avicTablePage, index: 10, read) == 0x8000_0009)

  // A register value naming no one logical bit publishes nothing.
  #expect(
    !X64AvicTables.publishLogical(
      table: avicTablePage, ldr: 0x03 << 24, flat: true, guestPhysicalApicID: 7,
      valid: true, write))
  #expect(X64AvicTables.logicalEntry(table: avicTablePage, index: 3, read) == stored)

  // Invalidation is the all-zero invalid encoding at the previously occupied index.
  #expect(X64AvicTables.invalidateLogical(table: avicTablePage, index: 3, write))
  #expect(X64AvicTables.logicalEntry(table: avicTablePage, index: 3, read) == 0)
  #expect(X64AvicTables.logicalEntry(table: avicTablePage, index: 10, read) == 0x8000_0009)
}

@Test func avicTablePublicationFailsClosedOnPartialMachineMemory() {
  let refusing: (UInt64, Int, UInt64) -> Bool = { _, _, _ in false }
  #expect(!X64AvicTables.publishPhysicalEntry(table: avicTablePage, index: 0, entry: 1, refusing))
  #expect(!X64AvicTables.publishLogicalEntry(table: avicTablePage, index: 0, entry: 1, refusing))
  let wrongWidth: (UInt64, Int, UInt64) -> Bool = { _, width, _ in width != 8 }
  #expect(!X64AvicTables.publishPhysicalEntry(table: avicTablePage, index: 0, entry: 1, wrongWidth))
  let unreadable: (UInt64, Int) -> UInt64? = { _, _ in nil }
  #expect(X64AvicTables.physicalEntry(table: avicTablePage, index: 0, unreadable) == nil)
  #expect(X64AvicTables.logicalEntry(table: avicTablePage, index: 0, unreadable) == nil)
  #expect(X64AvicTables.physicalEntry(table: 0, index: 0, unreadable) == nil)
  #expect(X64AvicTables.logicalEntry(table: 0, index: 0, unreadable) == nil)
}
