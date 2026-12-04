import KCore
import Testing

@testable import TarwinMM

// `DirectMapTableMemory` over a block of host memory that stands for the
// direct map of some physical range: the tables `UserPageTable` builds are
// then real 64-bit entries in real frames, which the tests walk themselves.

private struct PlainFormat: TranslationFormat {
  var newEntryNeedsInvalidation: Bool { false }
  var architecture: MemoryArchitecture { .x64 }
  var pageShift: Int { 12 }
  var indexBits: Int { 9 }
  var levels: Int { 4 }
  var userBits: Int { 47 }
  func groupEntries(depth: Int) -> Int { 0 }
  func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? { nil }
  func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
    if entry & 1 == 0 { return entry == 0 ? .invalid : nil }
    if entry & 2 != 0 { return depth > 0 ? .table : nil }
    return depth == 0 ? .leaf : nil
  }
  func table(physical: UInt64) -> UInt64 { physical | 3 }
  func tablePhysical(_ entry: UInt64) -> UInt64 { entry & ~0xFFF }
  func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
    guard depth == 0, !grouped, leaf.cachePolicy == .writeBack, !leaf.tagged else { return 0 }
    return leaf.physical | 1 | (leaf.writable ? 4 : 0) | (leaf.executable ? 8 : 0) | 0x200
  }
  func decode(_ entry: UInt64, depth: Int, index: Int) -> (leaf: TranslationLeaf, grouped: Bool)? {
    guard kind(entry, depth: depth) == .leaf else { return nil }
    return (
      TranslationLeaf(
        physical: entry & ~0xFFF, writable: entry & 4 != 0, executable: entry & 8 != 0,
        cachePolicy: .writeBack, tagged: false), false
    )
  }
  func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x200 != 0 }
  func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x200) }

  func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
    (old ^ new) & ~UInt64(4 | 8 | 0x200) != 0
  }
}

/// Frames handed out in order from a range, released ones first. The frames
/// start dirty so that a table that was not cleared is seen.
private struct FrameStack: TableFrameSource {
  var next: UInt64
  let end: UInt64
  var released: [UInt64] = []
  var outstanding = 0
  mutating func allocateTableFrame() -> UInt64? {
    if let frame = released.popLast() {
      outstanding += 1
      return frame
    }
    guard next < end else { return nil }
    defer { next += 4096 }
    outstanding += 1
    return next
  }
  mutating func releaseTableFrame(_ physical: UInt64) {
    outstanding -= 1
    released.append(physical)
  }
}

private struct Recorded: Equatable {
  let base: UInt64
  let size: UInt64
  let tables: Bool
}

private final class InvalidationLog {
  var calls: [Recorded] = []
}

private struct LoggingInvalidator: TranslationInvalidator {
  let log: InvalidationLog
  mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
    log.calls.append(Recorded(base: base, size: size, tables: tables))
  }
}

/// A writer that refuses on request, as a gated writer whose validation
/// fails does.
private struct RefusingWriter: TableEntryWriter {
  var refuse = false
  var inner = DirectMapEntryWriter()
  @unsafe mutating func clearTable(
    physical: UInt64, table: UnsafeMutablePointer<UInt64>, entries: Int
  ) -> Bool {
    refuse ? false : unsafe inner.clearTable(physical: physical, table: table, entries: entries)
  }
  @unsafe mutating func storeEntry(
    physical: UInt64, index: Int, depth: Int, entry: UInt64, slot: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    refuse
      ? false
      : unsafe inner.storeEntry(
        physical: physical, index: index, depth: depth, entry: entry, slot: slot)
  }
}

private let physicalBase: UInt64 = 0x8000_0000
private typealias Memory = DirectMapTableMemory<FrameStack, RefusingWriter, LoggingInvalidator>

private func withMemory(
  frames: Int, _ body: (inout Memory, UnsafeMutableRawBufferPointer, InvalidationLog) -> Void
) {
  let ram = UnsafeMutableRawBufferPointer.allocate(byteCount: frames * 4096, alignment: 4096)
  defer { ram.deallocate() }
  ram.initializeMemory(as: UInt8.self, repeating: 0xD7)
  let log = InvalidationLog()
  let end = physicalBase + UInt64(frames * 4096)
  guard
    var memory = unsafe Memory(
      frames: FrameStack(next: physicalBase, end: end), writer: RefusingWriter(),
      invalidator: LoggingInvalidator(log: log), directMapBase: UInt(bitPattern: ram.baseAddress!),
      physicalBase: physicalBase, physicalEnd: end, pageShift: 12, indexBits: 9)
  else {
    Issue.record("memory")
    return
  }
  body(&memory, ram, log)
}

/// Walk the tables in the block the way a processor does: from the root,
/// nine bits of the address per level, reading the entries from the frames.
private func walk(_ ram: UnsafeMutableRawBufferPointer, root: UInt64, _ address: UInt64) -> UInt64? {
  var table = root
  for depth in stride(from: 3, through: 0, by: -1) {
    let index = Int((address >> UInt64(12 + 9 * depth)) & 511)
    let entry = ram.load(fromByteOffset: Int(table - physicalBase) + index * 8, as: UInt64.self)
    guard entry & 1 == 1 else { return nil }
    if depth == 0 { return entry }
    table = entry & ~0xFFF
  }
  return nil
}

@Test func tablesBuiltThroughTheDirectMapAreWhatAWalkOfTheFramesFinds() {
  withMemory(frames: 16) { memory, ram, log in
    guard var table = UserPageTable(format: PlainFormat(), memory: &memory) else {
      Issue.record("table")
      return
    }
    let address: UInt64 = 0x7f12_3456_7000
    let leaf = TranslationLeaf(
      physical: 0x1_2345_6000, writable: true, executable: false, cachePolicy: .writeBack,
      tagged: false)
    let r1 = table.publish(virtual: address, leaf: leaf, memory: &memory)
    #expect(r1 == .done)
    // The frames came dirty; every entry but the four on the path is invalid.
    let v1 = table.root
    // Publication is itself the first access, so the architecture's access
    // evidence bit (0x200 in this format) is present from the beginning.
    #expect(walk(ram, root: v1, address) == 0x1_2345_6000 | 1 | 4 | 0x200)
    let v2 = table.root
    #expect(walk(ram, root: v2, address + 4096) == nil)
    let v3 = table.root
    #expect(walk(ram, root: v3, 0x1000) == nil)
    let v4 = memory.liveTables
    let v5 = memory.frames.outstanding
    #expect(v4 == 4 && v5 == 4)
    // Nothing was cached for an entry that was invalid.
    #expect(log.calls.isEmpty)

    let r2 = table.revokeWrite(base: address, size: 4096, memory: &memory)
    #expect(r2 == .done)
    let v6 = table.root
    #expect(walk(ram, root: v6, address) == 0x1_2345_6000 | 1 | 0x200)
    #expect(log.calls.last == Recorded(base: address, size: 4096, tables: false))

    let r3 = table.remove(base: address, size: 4096, memory: &memory)
    #expect(r3 == .done)
    let v7 = table.root
    #expect(walk(ram, root: v7, address) == nil)
    let v8 = memory.invalidations
    #expect(v8 == UInt64(log.calls.count))
    let r4 = table.destroy(memory: &memory)
    #expect(r4)
    let v9 = memory.liveTables
    let v10 = memory.frames.outstanding
    let v11 = memory.peakTables
    #expect(v9 == 0 && v10 == 0 && v11 == 4)
  }
}

@Test func aFrameThatIsNotInTheDirectMapIsNeverReadWrittenOrKept() {
  withMemory(frames: 4) { memory, ram, _ in
    let outside = physicalBase + UInt64(4 * 4096)
    let r5 = memory.load(table: outside, index: 0)
    #expect(r5 == 0)
    let r6 = memory.load(table: physicalBase - 4096, index: 0)
    #expect(r6 == 0)
    let r7 = memory.store(table: outside, index: 0, depth: 0, entry: 1)
    #expect(!r7)
    let r8 = memory.store(table: physicalBase + 8, index: 0, depth: 0, entry: 1)
    #expect(!r8)
    let r9 = memory.store(table: physicalBase, index: 512, depth: 0, entry: 1)
    #expect(!r9)
    let r10 = memory.store(table: physicalBase, index: -1, depth: 0, entry: 1)
    #expect(!r10)
    // The block is as it was.
    #expect(ram.load(fromByteOffset: 0, as: UInt64.self) == 0xD7D7_D7D7_D7D7_D7D7)
    // A source that hands out a frame beyond the direct map gets it back.
    memory.frames.next = outside
    memory.frames = FrameStack(next: outside, end: outside + 4096)
    let r11 = memory.allocateTable()
    #expect(r11 == nil)
    let v12 = memory.frames.outstanding
    let v13 = memory.liveTables
    #expect(v12 == 0 && v13 == 0)
    // Releasing what is not a table frame releases nothing.
    memory.releaseTable(outside)
    memory.releaseTable(physicalBase)
    let v14 = memory.frames.released
    #expect(v14 == [outside])
  }
}

@Test func aRefusingWriterLeavesNoTableAndEndsTheEdit() {
  withMemory(frames: 16) { memory, ram, _ in
    memory.writer.refuse = true
    let r12 = memory.allocateTable()
    #expect(r12 == nil)
    let v15 = memory.frames.outstanding
    #expect(v15 == 0)
    memory.writer.refuse = false
    guard var table = UserPageTable(format: PlainFormat(), memory: &memory) else {
      Issue.record("table")
      return
    }
    let leaf = TranslationLeaf(
      physical: 0x4000, writable: false, executable: false, cachePolicy: .writeBack, tagged: false)
    let r13 = table.publish(virtual: 0x40_0000, leaf: leaf, memory: &memory)
    #expect(r13 == .done)
    memory.writer.refuse = true
    let r14 = table.revokeWrite(base: 0x40_0000, size: 4096, memory: &memory)
    #expect(r14 == .unchanged)
    let r15 = table.remove(base: 0x40_0000, size: 4096, memory: &memory)
    #expect(r15 == .refused)
    let v16 = table.root
    #expect(walk(ram, root: v16, 0x40_0000) == 0x4000 | 1)
  }
}

@Test func geometryThatIsNotADirectMapIsRefused() {
  let make = { (base: UInt, start: UInt64, end: UInt64, shift: Int, bits: Int) -> Bool in
    let memory = unsafe DirectMapTableMemory(
      frames: FrameStack(next: start, end: end), writer: DirectMapEntryWriter(),
      invalidator: LoggingInvalidator(log: InvalidationLog()), directMapBase: base,
      physicalBase: start, physicalEnd: end, pageShift: shift, indexBits: bits)
    return memory != nil
  }
  #expect(make(0x1000_0000, 0x8000_0000, 0x8001_0000, 12, 9))
  #expect(make(0x1000_0000, 0x8000_0000, 0x8001_0000, 14, 11))
  #expect(!make(0x1000_0800, 0x8000_0000, 0x8001_0000, 12, 9))
  #expect(!make(0x1000_0000, 0x8000_0000, 0x8000_0000, 12, 9))
  #expect(!make(0x1000_0000, 0x8000_0000, 0x8001_0000, 12, 10))
  #expect(!make(0x1000_0000, 0x8000_2000, 0x8001_0000, 14, 11))
  #expect(!make(UInt.max - 0xFFF, 0x8000_0000, 0x8001_0000, 12, 9))
}

@Test func aBuddyArenaIsTheFrameSourceAndGetsEveryFrameBack() {
  let arenaBase: UInt64 = 0x8000_0000
  let ram = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  defer { ram.deallocate() }
  ram.initializeMemory(as: UInt8.self, repeating: 0xD7)
  guard
    var memory = unsafe DirectMapTableMemory(
      frames: makeArena(arenaBase, pageSize: 4096, usable: .max), writer: DirectMapEntryWriter(),
      invalidator: LoggingInvalidator(log: InvalidationLog()),
      directMapBase: UInt(bitPattern: ram.baseAddress!), physicalBase: arenaBase,
      physicalEnd: arenaBase + 64 * 4096, pageShift: 12, indexBits: 9),
    var table = UserPageTable(format: PlainFormat(), memory: &memory)
  else {
    Issue.record("memory")
    return
  }
  // Addresses a gigabyte apart share only the two upper tables: each new
  // one takes two frames until the arena has none left.
  var published = 0
  var refused = 0
  for region in 0..<40 {
    let leaf = TranslationLeaf(
      physical: 0x1_0000_0000 + UInt64(region) * 4096, writable: true, executable: false,
      cachePolicy: .writeBack, tagged: false)
    let result = table.publish(
      virtual: 0x1000_0000_0000 + UInt64(region) << 30, leaf: leaf, memory: &memory)
    if result == .done { published += 1 } else { refused += 1 }
  }
  #expect(published > 0 && refused > 0)
  let live = memory.liveTables
  let occupied = memory.frames.occupied.nonzeroBitCount
  #expect(live == occupied)
  // What was published before the arena ran out is still there.
  for region in 0..<published {
    let found = table.lookup(0x1000_0000_0000 + UInt64(region) << 30, memory: &memory)
    #expect(found?.leaf.physical == 0x1_0000_0000 + UInt64(region) * 4096)
  }
  let destroyed = table.destroy(memory: &memory)
  let after = memory.frames.occupied
  let liveAfter = memory.liveTables
  #expect(destroyed && after == 0 && liveAfter == 0)
}

/// Counts the stores an edit makes.
private struct CountingWriter: TableEntryWriter {
  var stores = 0
  var clears = 0
  var inner = DirectMapEntryWriter()
  @unsafe mutating func clearTable(
    physical: UInt64, table: UnsafeMutablePointer<UInt64>, entries: Int
  ) -> Bool {
    clears += 1
    return unsafe inner.clearTable(physical: physical, table: table, entries: entries)
  }
  @unsafe mutating func storeEntry(
    physical: UInt64, index: Int, depth: Int, entry: UInt64, slot: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    stores += 1
    return unsafe inner.storeEntry(
      physical: physical, index: index, depth: depth, entry: entry, slot: slot)
  }
}

/// The work of publishing and removing one page in a fresh region of an
/// address space that already holds `regions` regions of tables.
private func editWork(regions: Int) -> (stores: Int, clears: Int, seconds: Double)? {
  let frames = 2 * regions + 16
  let ram = UnsafeMutableRawBufferPointer.allocate(byteCount: frames * 4096, alignment: 4096)
  defer { ram.deallocate() }
  let end = physicalBase + UInt64(frames * 4096)
  guard
    var memory = unsafe DirectMapTableMemory(
      frames: FrameStack(next: physicalBase, end: end), writer: CountingWriter(),
      invalidator: LoggingInvalidator(log: InvalidationLog()),
      directMapBase: UInt(bitPattern: ram.baseAddress!), physicalBase: physicalBase,
      physicalEnd: end, pageShift: 12, indexBits: 9),
    var table = UserPageTable(format: PlainFormat(), memory: &memory)
  else { return nil }
  let leaf = TranslationLeaf(
    physical: 0x1_2345_6000, writable: true, executable: false, cachePolicy: .writeBack,
    tagged: false)
  for region in 0..<regions {
    guard table.publish(virtual: UInt64(region + 1) << 30, leaf: leaf, memory: &memory) == .done
    else { return nil }
  }
  let stores = memory.writer.stores
  let clears = memory.writer.clears
  let fresh = UInt64(regions + 1) << 30
  let clock = ContinuousClock()
  let start = clock.now
  for _ in 0..<2000 {
    guard table.publish(virtual: fresh, leaf: leaf, memory: &memory) == .done,
      table.remove(base: fresh, size: 4096, memory: &memory) == .done
    else { return nil }
  }
  let elapsed = clock.now - start
  let seconds =
    Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
  let result = (memory.writer.stores - stores, memory.writer.clears - clears, seconds)
  _ = table.destroy(memory: &memory)
  return result
}

@Test func anEditCostsTheSameHoweverManyTablesTheAddressSpaceHolds() {
  guard let small = editWork(regions: 4), let large = editWork(regions: 4000) else {
    Issue.record("edit")
    return
  }
  // A thousand times the tables, the same stores and cleared frames.
  #expect(small.stores == large.stores && small.clears == large.clears)
  print(
    "direct-map table edit: \(small.seconds / 4000 * 1e9) ns with 4 regions, "
      + "\(large.seconds / 4000 * 1e9) ns with 4000")
  #expect(large.seconds < small.seconds * 8 + 0.05)
}
