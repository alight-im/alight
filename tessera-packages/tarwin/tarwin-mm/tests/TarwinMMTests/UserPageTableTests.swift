import KCore
import Testing

@testable import TarwinMM

// A four-level, 4 KiB format with 2 MiB and 1 GiB leaves and sixteen-entry
// hinted groups, encoded in the simplest way that keeps every property the
// table code relies on. The real encodings are tested in `tarwin-mm/ports`.
private struct PlainFormat: TranslationFormat {
  var fenced = false
  var newEntryNeedsInvalidation: Bool { fenced }
  var architecture: MemoryArchitecture { .x64 }
  var pageShift: Int { 12 }
  var indexBits: Int { 9 }
  var levels: Int { 4 }
  var userBits: Int { 47 }

  func groupEntries(depth: Int) -> Int { depth == 0 ? 16 : 0 }

  func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? {
    switch kind {
    case .x64Page2MiB: (1, false)
    case .x64Page1GiB: (2, false)
    case .rv64Napot64KiB: (0, true)
    default: nil
    }
  }

  func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
    if entry & 1 == 0 { return entry == 0 ? .invalid : nil }
    if entry & 2 != 0 { return depth > 0 ? .table : nil }
    return depth <= 2 ? .leaf : nil
  }

  func table(physical: UInt64) -> UInt64 { physical | 3 }
  func tablePhysical(_ entry: UInt64) -> UInt64 { entry & ~0xFFF }

  func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
    guard depth <= 2, !grouped || depth == 0 else { return 0 }
    var entry = leaf.physical | 1
    if leaf.writable { entry |= 4 }
    if leaf.executable { entry |= 8 }
    if grouped { entry |= 16 }
    if leaf.tagged { entry |= 32 }
    entry |= UInt64(leaf.cachePolicy.rawValue) << 6
    entry |= 0x200
    return entry
  }

  func decode(_ entry: UInt64, depth: Int, index: Int) -> (leaf: TranslationLeaf, grouped: Bool)? {
    guard kind(entry, depth: depth) == .leaf,
      let policy = MemoryCachePolicy(rawValue: UInt8((entry >> 6) & 3))
    else { return nil }
    return (
      TranslationLeaf(
        physical: entry & ~0xFFF, writable: entry & 4 != 0, executable: entry & 8 != 0,
        cachePolicy: policy, tagged: entry & 32 != 0), entry & 16 != 0
    )
  }

  func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x200 != 0 }
  func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x200) }

  func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
    (old ^ new) & ~UInt64(4 | 8 | 0x200) != 0
  }
}

private struct Slot: Hashable {
  let table: UInt64
  let index: Int
}

private struct Invalidation: Equatable {
  let base: UInt64
  let size: UInt64
  let tables: Bool
}

/// Table pages in a dictionary, with the rules a real machine imposes
/// checked on every store and release.
private struct TableMemory: TranslationTableMemory {
  var tables: [UInt64: [UInt64]] = [:]
  var next: UInt64 = 0x1000_0000
  var limit = Int.max
  /// Search every table for a name of each released one.
  var audit = true
  var refuseStores = false
  var invalidations: [Invalidation] = []
  /// Entries changed from a valid value and not invalidated since.
  var stale = 0
  var staleTables = 0
  /// Entries made invalid and not invalidated since.
  var broken: Set<Slot> = []
  var violations: [String] = []
  let format = PlainFormat()

  mutating func allocateTable() -> UInt64? {
    guard tables.count < limit else { return nil }
    next += 0x1000
    tables[next] = [UInt64](repeating: 0, count: 512)
    return next
  }

  mutating func releaseTable(_ physical: UInt64) {
    if staleTables != 0 { violations.append("table released before its walks were invalidated") }
    if tables.removeValue(forKey: physical) == nil { violations.append("released twice") }
    guard audit else { return }
    for (_, entries) in tables {
      for entry in entries where entry & 3 == 3 && entry & ~0xFFF == physical {
        violations.append("released table still named")
      }
    }
  }

  func load(table: UInt64, index: Int) -> UInt64 { tables[table]![index] }

  mutating func store(table: UInt64, index: Int, depth: Int, entry: UInt64) -> Bool {
    if refuseStores { return false }
    let old = tables[table]![index]
    if entry & 4 != 0 && entry & 8 != 0 && entry & 2 == 0 {
      violations.append("writable and executable")
    }
    if old != 0 && entry != 0 && old != entry {
      if old & 2 != 0 || entry & 2 != 0
        || format.replacementNeedsBreak(old: old, new: entry, depth: depth)
      {
        violations.append("valid entry replaced without a break")
      }
    }
    if old != 0 && old != entry {
      stale += 1
      if old & 2 != 0 { staleTables += 1 }
    }
    if old != 0 && entry == 0 { broken.insert(Slot(table: table, index: index)) }
    if entry != 0 && broken.contains(Slot(table: table, index: index)) {
      violations.append("made before the break was invalidated")
    }
    tables[table]![index] = entry
    return true
  }

  mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
    invalidations.append(Invalidation(base: base, size: size, tables: tables))
    if tables || staleTables == 0 { stale = 0 }
    broken = []
    if tables { staleTables = 0 }
  }
}

private let megabyte2 = UInt64(2) << 20
private let userBase = UInt64(0x40_0000_0000)

private func page(_ physical: UInt64, write: Bool = false, execute: Bool = false) -> TranslationLeaf
{
  TranslationLeaf(physical: physical, writable: write, executable: execute)
}

private func settled(_ memory: TableMemory, sourceLocation: SourceLocation = #_sourceLocation) {
  #expect(memory.violations == [], sourceLocation: sourceLocation)
  #expect(memory.stale == 0, sourceLocation: sourceLocation)
  #expect(memory.staleTables == 0, sourceLocation: sourceLocation)
}

@Test func userPageTablePublishesAndTranslatesAFaultedPage() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  #expect(table.lookup(userBase, memory: &memory) == nil)
  #expect(
    table.publish(virtual: userBase, leaf: page(0x8000_0000, write: true), memory: &memory)
      == .done)
  let found = table.lookup(userBase + 0x123, memory: &memory)
  #expect(found?.leaf == page(0x8000_0000, write: true))
  #expect(found?.size == 4096)
  #expect(table.lookup(userBase + 4096, memory: &memory) == nil)
  // The path was new, so no processor could hold anything to invalidate.
  #expect(memory.invalidations.isEmpty)
  #expect(table.tablePages == memory.tables.count)
  #expect(
    table.publish(virtual: userBase, leaf: page(0x8000_0000, write: true), memory: &memory)
      == .unchanged)
  settled(memory)
  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
  #expect(memory.tables.isEmpty)
}

@Test func userPageTableRefusesWhatAnAddressSpaceMayNotHold() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  let before = memory.tables
  #expect(
    table.publish(
      virtual: userBase, leaf: page(0x8000_0000, write: true, execute: true), memory: &memory)
      == .invalid)
  #expect(
    table.publish(virtual: UInt64(1) << 47, leaf: page(0x8000_0000), memory: &memory) == .invalid)
  #expect(table.publish(virtual: userBase + 1, leaf: page(0x8000_0000), memory: &memory) == .invalid)
  #expect(table.publish(virtual: userBase, leaf: page(0x8000_0010), memory: &memory) == .invalid)
  #expect(table.remove(base: userBase, size: 0, memory: &memory) == .invalid)
  #expect(
    table.remove(base: (UInt64(1) << 47) - 4096, size: 8192, memory: &memory) == .invalid)
  #expect(memory.tables == before)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableLeavesNothingBehindWhenTablePagesRunOut() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  memory.limit = 3
  let before = memory.tables
  #expect(table.publish(virtual: userBase, leaf: page(0x8000_0000), memory: &memory) == .noMemory)
  #expect(memory.tables == before)
  #expect(table.tablePages == 1)
  memory.limit = .max
  #expect(table.publish(virtual: userBase, leaf: page(0x8000_0000), memory: &memory) == .done)
  #expect(table.lookup(userBase, memory: &memory) != nil)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableReportsAGatedWriterRefusal() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  memory.refuseStores = true
  #expect(table.publish(virtual: userBase, leaf: page(0x8000_0000), memory: &memory) == .refused)
  memory.refuseStores = false
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableReplacesACopiedPageThroughABreak() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  #expect(table.publish(virtual: userBase, leaf: page(0x8000_0000), memory: &memory) == .done)
  // Copy-on-write resolved: another frame, now writable.
  #expect(
    table.publish(virtual: userBase, leaf: page(0x9000_0000, write: true), memory: &memory)
      == .done)
  #expect(table.lookup(userBase, memory: &memory)?.leaf == page(0x9000_0000, write: true))
  #expect(memory.invalidations == [Invalidation(base: userBase, size: 4096, tables: false)])
  settled(memory)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableRevokesWriteOverARangeWithOneInvalidation() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  for index in 0..<64 {
    #expect(
      table.publish(
        virtual: userBase + UInt64(index) * 4096,
        leaf: page(0x8000_0000 + UInt64(index) * 4096, write: index % 2 == 0), memory: &memory)
        == .done)
  }
  #expect(table.revokeWrite(base: userBase + 8 * 4096, size: 32 * 4096, memory: &memory) == .done)
  for index in 0..<64 {
    let leaf = table.lookup(userBase + UInt64(index) * 4096, memory: &memory)?.leaf
    #expect(leaf?.physical == 0x8000_0000 + UInt64(index) * 4096)
    #expect(leaf?.writable == (index % 2 == 0 && !(8..<40).contains(index)))
  }
  #expect(memory.invalidations.count == 1)
  #expect(memory.invalidations.first?.base == userBase + 8 * 4096)
  settled(memory)
  #expect(
    table.revokeWrite(base: userBase + 8 * 4096, size: 32 * 4096, memory: &memory) == .unchanged)
  #expect(memory.invalidations.count == 1)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableRevokesExecuteAndWriteIndependently() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  #expect(
    table.publish(virtual: userBase, leaf: page(0x8000_0000, write: true), memory: &memory)
      == .done)
  #expect(
    table.publish(virtual: userBase + 4096, leaf: page(0x8000_1000, execute: true), memory: &memory)
      == .done)
  #expect(
    table.publish(virtual: userBase + 8192, leaf: page(0x8000_2000), memory: &memory)
      == .done)

  #expect(table.revokeExecute(base: userBase, size: 3 * 4096, memory: &memory) == .done)
  #expect(table.lookup(userBase, memory: &memory)?.leaf == page(0x8000_0000, write: true))
  #expect(table.lookup(userBase + 4096, memory: &memory)?.leaf == page(0x8000_1000))
  #expect(table.lookup(userBase + 8192, memory: &memory)?.leaf == page(0x8000_2000))
  #expect(table.revokeExecute(base: userBase, size: 3 * 4096, memory: &memory) == .unchanged)

  #expect(table.revokeWrite(base: userBase, size: 3 * 4096, memory: &memory) == .done)
  #expect(table.lookup(userBase, memory: &memory)?.leaf == page(0x8000_0000))
  #expect(table.revokeWriteOrExecute(base: userBase, size: 3 * 4096, memory: &memory) == .unchanged)
  settled(memory)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableRemovesARangeAndReturnsItsTables() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  // Three last-level tables' worth, starting mid-table.
  let base = userBase + megabyte2 - 16 * 4096
  let pages = 512 + 32
  for index in 0..<pages {
    #expect(
      table.publish(
        virtual: base + UInt64(index) * 4096, leaf: page(0x8000_0000 + UInt64(index) * 4096),
        memory: &memory) == .done)
  }
  let full = table.tablePages
  #expect(full == 1 + 2 + 3)
  // Keep the first page; remove the rest.
  #expect(table.remove(base: base + 4096, size: UInt64(pages - 1) * 4096, memory: &memory) == .done)
  #expect(table.lookup(base, memory: &memory)?.leaf == page(0x8000_0000))
  for index in 1..<pages {
    #expect(table.lookup(base + UInt64(index) * 4096, memory: &memory) == nil)
  }
  #expect(table.tablePages == 1 + 2 + 1)
  #expect(table.tablePages == memory.tables.count)
  settled(memory)
  #expect(table.remove(base: base, size: 4096, memory: &memory) == .done)
  #expect(table.tablePages == 1)
  #expect(memory.tables.count == 1)
  settled(memory)
  #expect(table.remove(base: base, size: 4096, memory: &memory) == .unchanged)
  _ = table.destroy(memory: &memory)
}

private func fill(
  _ table: inout UserPageTable<PlainFormat>, _ memory: inout TableMemory, base: UInt64,
  physical: UInt64, pages: Int, write: Bool = false
) {
  for index in 0..<pages {
    #expect(
      table.publish(
        virtual: base + UInt64(index) * 4096,
        leaf: page(physical + UInt64(index) * 4096, write: write), memory: &memory) == .done)
  }
}

@Test func userPageTableRemovePrunesInteriorEmptySubtrees() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  let boundary = userBase
  let gigabyte = UInt64(1) << 30
  let first = boundary - 4096
  let interior = boundary
  let last = boundary + gigabyte
  #expect(table.publish(virtual: first, leaf: page(0x8000_0000), memory: &memory) == .done)
  #expect(table.publish(virtual: interior, leaf: page(0x8000_1000), memory: &memory) == .done)
  #expect(table.publish(virtual: last, leaf: page(0x8000_2000), memory: &memory) == .done)
  #expect(table.tablePages == 1 + 1 + 3 + 3)

  let size = last + 4096 - first
  #expect(table.remove(base: first, size: size, memory: &memory) == .done)
  #expect(table.lookup(first, memory: &memory) == nil)
  #expect(table.lookup(interior, memory: &memory) == nil)
  #expect(table.lookup(last, memory: &memory) == nil)
  #expect(table.tablePages == 1)
  #expect(memory.tables.count == 1)
  settled(memory)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableMergesAProvedExtentIntoOneLargePage() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  fill(&table, &memory, base: userBase, physical: 0x8000_0000, pages: 512, write: true)
  let before = table.tablePages
  memory.invalidations = []
  let proof = LargePagePromotionProof(base: userBase, kind: .x64Page2MiB, size: megabyte2)
  #expect(table.promote(proof, memory: &memory) == .done)
  #expect(table.tablePages == before - 1)
  #expect(memory.tables.count == table.tablePages)
  // The table entry was broken and its walks invalidated before the leaf.
  #expect(memory.invalidations == [Invalidation(base: userBase, size: megabyte2, tables: true)])
  for index in [0, 1, 255, 511] {
    let found = table.lookup(userBase + UInt64(index) * 4096, memory: &memory)
    #expect(found?.leaf == page(0x8000_0000 + UInt64(index) * 4096, write: true))
    #expect(found?.size == megabyte2)
  }
  settled(memory)
  #expect(table.promote(proof, memory: &memory) == .unchanged)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableLeavesAnExtentThatIsNotOneLargePageAlone() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  let proof = LargePagePromotionProof(base: userBase, kind: .x64Page2MiB, size: megabyte2)
  // A hole.
  fill(&table, &memory, base: userBase, physical: 0x8000_0000, pages: 511)
  #expect(table.promote(proof, memory: &memory) == .invalid)
  // Complete, but one frame is elsewhere.
  #expect(
    table.publish(virtual: userBase + 511 * 4096, leaf: page(0xA000_0000), memory: &memory)
      == .done)
  #expect(table.promote(proof, memory: &memory) == .invalid)
  // Consecutive, but one page differs in what it grants.
  #expect(
    table.publish(
      virtual: userBase + 511 * 4096, leaf: page(0x8000_0000 + 511 * 4096, write: true),
      memory: &memory) == .done)
  #expect(table.promote(proof, memory: &memory) == .invalid)
  // Frames consecutive but not aligned to the large page.
  let other = userBase + 4 * megabyte2
  fill(&table, &memory, base: other, physical: 0xC000_1000, pages: 512)
  #expect(
    table.promote(
      LargePagePromotionProof(base: other, kind: .x64Page2MiB, size: megabyte2), memory: &memory)
      == .invalid)
  // A kind this architecture does not have.
  #expect(
    table.promote(
      LargePagePromotionProof(base: userBase, kind: .aarch64Block32MiB, size: 32 << 20),
      memory: &memory) == .invalid)
  #expect(table.lookup(userBase, memory: &memory)?.size == 4096)
  settled(memory)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableSplitsALargePageWhenOnePageChanges() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  fill(&table, &memory, base: userBase, physical: 0x8000_0000, pages: 512)
  let proof = LargePagePromotionProof(base: userBase, kind: .x64Page2MiB, size: megabyte2)
  #expect(table.promote(proof, memory: &memory) == .done)
  // A fault the large page already satisfies changes nothing.
  #expect(
    table.publish(virtual: userBase + 7 * 4096, leaf: page(0x8000_0000 + 7 * 4096), memory: &memory)
      == .unchanged)
  // A private copy of one page.
  #expect(
    table.publish(
      virtual: userBase + 7 * 4096, leaf: page(0xD000_0000, write: true), memory: &memory)
      == .done)
  for index in 0..<512 {
    let found = table.lookup(userBase + UInt64(index) * 4096, memory: &memory)
    #expect(found?.size == 4096)
    #expect(
      found?.leaf
        == (index == 7
          ? page(0xD000_0000, write: true) : page(0x8000_0000 + UInt64(index) * 4096)))
  }
  #expect(table.tablePages == memory.tables.count)
  settled(memory)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableSplitsOnlyAtTheEdgesOfAPartialRange() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  for large in 0..<3 {
    let base = userBase + UInt64(large) * megabyte2
    fill(&table, &memory, base: base, physical: 0x8000_0000 + UInt64(large) * megabyte2, pages: 512, write: true)
    #expect(
      table.promote(
        LargePagePromotionProof(base: base, kind: .x64Page2MiB, size: megabyte2), memory: &memory)
        == .done)
  }
  // From the middle of the first to the middle of the third.
  #expect(
    table.revokeWrite(base: userBase + megabyte2 / 2, size: 2 * megabyte2, memory: &memory)
      == .done)
  #expect(table.lookup(userBase, memory: &memory)?.size == 4096)
  #expect(table.lookup(userBase, memory: &memory)?.leaf.writable == true)
  #expect(table.lookup(userBase + megabyte2 / 2, memory: &memory)?.leaf.writable == false)
  // The middle one stayed a large page, read-only now.
  let middle = table.lookup(userBase + megabyte2 + 4096, memory: &memory)
  #expect(middle?.size == megabyte2)
  #expect(middle?.leaf == page(0x8000_0000 + megabyte2 + 4096))
  #expect(table.lookup(userBase + 2 * megabyte2 + megabyte2 / 2, memory: &memory)?.leaf.writable == true)
  settled(memory)
  #expect(table.remove(base: userBase, size: 3 * megabyte2, memory: &memory) == .done)
  #expect(table.tablePages == 1)
  #expect(memory.tables.count == 1)
  settled(memory)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableGroupsAndUngroupsHintedRuns() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  let size = UInt64(16 * 4096)
  fill(&table, &memory, base: userBase, physical: 0x8000_0000, pages: 32, write: true)
  memory.invalidations = []
  let proof = LargePagePromotionProof(base: userBase + size, kind: .rv64Napot64KiB, size: size)
  #expect(table.promote(proof, memory: &memory) == .done)
  // Every entry of the run was invalid before any carried the hint.
  #expect(memory.invalidations == [Invalidation(base: userBase + size, size: size, tables: false)])
  #expect(table.lookup(userBase + size + 5 * 4096, memory: &memory)?.size == size)
  #expect(
    table.lookup(userBase + size + 5 * 4096, memory: &memory)?.leaf
      == page(0x8000_0000 + 21 * 4096, write: true))
  #expect(table.lookup(userBase, memory: &memory)?.size == 4096)
  #expect(table.promote(proof, memory: &memory) == .unchanged)
  settled(memory)
  // One page of the run loses write: the run is base pages again.
  #expect(table.revokeWrite(base: userBase + size + 4096, size: 4096, memory: &memory) == .done)
  for index in 16..<32 {
    let found = table.lookup(userBase + UInt64(index) * 4096, memory: &memory)
    #expect(found?.size == 4096)
    #expect(found?.leaf == page(0x8000_0000 + UInt64(index) * 4096, write: index != 17))
  }
  settled(memory)
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableSplitsLargePagesOnRequest() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  fill(&table, &memory, base: userBase, physical: 0x8000_0000, pages: 512)
  #expect(
    table.promote(
      LargePagePromotionProof(base: userBase, kind: .x64Page2MiB, size: megabyte2), memory: &memory)
      == .done)
  fill(&table, &memory, base: userBase + megabyte2, physical: 0x9000_0000, pages: 16)
  #expect(
    table.promote(
      LargePagePromotionProof(base: userBase + megabyte2, kind: .rv64Napot64KiB, size: 65536),
      memory: &memory) == .done)
  #expect(
    table.splitLargePages(base: userBase + 4096, size: megabyte2 + 4096, memory: &memory) == .done)
  #expect(table.lookup(userBase, memory: &memory)?.size == 4096)
  #expect(table.lookup(userBase + megabyte2, memory: &memory)?.size == 4096)
  #expect(table.lookup(userBase + megabyte2 + 4096, memory: &memory)?.leaf == page(0x9000_1000))
  #expect(
    table.splitLargePages(base: userBase, size: 2 * megabyte2, memory: &memory) == .unchanged)
  settled(memory)
  _ = table.destroy(memory: &memory)
}

private struct Generator {
  var state: UInt64
  mutating func next(_ bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % UInt64(bound))
  }
}

@Test func userPageTableFencesNewEntriesWhereInvalidOnesAreCached() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(fenced: true), memory: &memory)!
  var result = table.publish(virtual: userBase, leaf: page(0x8000_0000), memory: &memory)
  #expect(result == .done)
  // The new path hangs off one root entry: everything below it is fenced.
  #expect(
    memory.invalidations == [Invalidation(base: userBase & ~((1 << 39) - 1), size: 1 << 39, tables: true)])
  result = table.publish(virtual: userBase + 4096, leaf: page(0x8000_1000), memory: &memory)
  #expect(result == .done)
  #expect(memory.invalidations.last == Invalidation(base: userBase + 4096, size: 4096, tables: false))
  // A replaced frame: broken, invalidated, made, fenced.
  result = table.publish(virtual: userBase, leaf: page(0x9000_0000), memory: &memory)
  #expect(result == .done)
  #expect(
    memory.invalidations.suffix(2) == [
      Invalidation(base: userBase, size: 4096, tables: false),
      Invalidation(base: userBase, size: 4096, tables: false),
    ])
  settled(memory)
  _ = table.destroy(memory: &memory)
}

/// The kernel's half of a shared root is not this table's to walk or free.
@Test func userPageTableLeavesTheRestOfTheRootAlone() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  let kernel = memory.allocateTable()!
  memory.tables[table.root]![256] = kernel | 3
  let result = table.publish(virtual: userBase, leaf: page(0x8000_0000), memory: &memory)
  #expect(result == .done)
  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
  #expect(Array(memory.tables.keys) == [kernel])
}

/// Parity with a plain dictionary of pages across a long random run of
/// every operation, large pages included.
@Test func userPageTableAgreesWithAPageModelUnderRandomEdits() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  var model: [UInt64: TranslationLeaf] = [:]
  var random = Generator(state: 0x5EED)
  let regions = 6
  func regionBase(_ region: Int) -> UInt64 { userBase + UInt64(region) * 8 * megabyte2 }
  func regionPhysical(_ region: Int) -> UInt64 { 0x1_0000_0000 + UInt64(region) * megabyte2 }
  for step in 0..<4000 {
    let region = random.next(regions)
    let base = regionBase(region)
    switch random.next(10) {
    case 0, 1, 2:
      // Fault in a run of the region's own frames.
      let first = random.next(512)
      let count = 1 + random.next(64)
      let write = random.next(2) == 0
      for index in first..<Swift.min(512, first + count) {
        let virtual = base + UInt64(index) * 4096
        let leaf = page(regionPhysical(region) + UInt64(index) * 4096, write: write)
        let result = table.publish(virtual: virtual, leaf: leaf, memory: &memory)
        #expect(result == .done || result == .unchanged)
        model[virtual] = leaf
      }
    case 3:
      // Fill the region so that it can merge.
      for index in 0..<512 {
        let virtual = base + UInt64(index) * 4096
        let leaf = page(regionPhysical(region) + UInt64(index) * 4096, write: true)
        _ = table.publish(virtual: virtual, leaf: leaf, memory: &memory)
        model[virtual] = leaf
      }
    case 4:
      let result = table.promote(
        LargePagePromotionProof(base: base, kind: .x64Page2MiB, size: megabyte2), memory: &memory)
      #expect(result == .done || result == .unchanged || result == .invalid)
    case 5:
      let group = UInt64(random.next(32)) * 65536
      let result = table.promote(
        LargePagePromotionProof(base: base + group, kind: .rv64Napot64KiB, size: 65536),
        memory: &memory)
      #expect(result == .done || result == .unchanged || result == .invalid)
    case 6:
      // A private copy somewhere.
      let virtual = base + UInt64(random.next(512)) * 4096
      let leaf = page(0x7_0000_0000 + UInt64(step) * 4096, write: true)
      #expect(table.publish(virtual: virtual, leaf: leaf, memory: &memory) == .done)
      model[virtual] = leaf
    case 7:
      let first = random.next(512)
      let count = 1 + random.next(512 - first)
      let result = table.revokeWrite(
        base: base + UInt64(first) * 4096, size: UInt64(count) * 4096, memory: &memory)
      #expect(result == .done || result == .unchanged)
      for index in first..<(first + count) {
        model[base + UInt64(index) * 4096]?.writable = false
      }
    case 8:
      let first = random.next(512)
      let count = 1 + random.next(512 - first)
      let result = table.remove(
        base: base + UInt64(first) * 4096, size: UInt64(count) * 4096, memory: &memory)
      #expect(result == .done || result == .unchanged)
      for index in first..<(first + count) { model[base + UInt64(index) * 4096] = nil }
    default:
      let result = table.remove(base: base, size: megabyte2, memory: &memory)
      #expect(result == .done || result == .unchanged)
      for index in 0..<512 { model[base + UInt64(index) * 4096] = nil }
    }
    #expect(memory.violations == [])
    #expect(memory.stale == 0)
    #expect(table.tablePages == memory.tables.count)
    if step % 50 == 0 || step == 3999 {
      for check in 0..<regions {
        for index in 0..<512 {
          let virtual = regionBase(check) + UInt64(index) * 4096
          #expect(table.lookup(virtual, memory: &memory)?.leaf == model[virtual])
        }
      }
    }
  }
  for region in 0..<regions {
    _ = table.remove(base: regionBase(region), size: megabyte2, memory: &memory)
  }
  #expect(table.tablePages == 1)
  #expect(memory.tables.count == 1)
  let destroyed = table.destroy(memory: &memory)
  #expect(destroyed)
  #expect(memory.tables.isEmpty)
}

/// Benchmark: publishing, write-protecting and removing one page costs the
/// same number of entry loads and stores in an address space that maps a
/// million pages as in one that maps a handful, and removing a range costs
/// in proportion to the range, not to what else is mapped.
@Test func userPageTableEditsStayBoundedAtScale() {
  var memory = TableMemory()
  memory.audit = false
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  let probe = userBase + (UInt64(1) << 40)

  func measure(_ table: inout UserPageTable<PlainFormat>, _ memory: inout TableMemory) -> [Int] {
    var costs: [Int] = []
    #expect(table.publish(virtual: probe, leaf: page(0x8000_0000, write: true), memory: &memory) == .done)
    costs.append(table.lastLoads + table.lastStores)
    #expect(table.revokeWrite(base: probe, size: 4096, memory: &memory) == .done)
    costs.append(table.lastLoads + table.lastStores)
    _ = table.lookup(probe, memory: &memory)
    costs.append(table.lastLoads)
    #expect(table.remove(base: probe, size: 4096, memory: &memory) == .done)
    costs.append(table.lastLoads + table.lastStores)
    return costs
  }

  let small = measure(&table, &memory)
  // A million pages across two thousand last-level tables, spread over
  // several higher-level tables.
  let pages = 1 << 20
  for index in 0..<pages {
    let virtual = userBase + UInt64(index) * 4096
    guard
      table.publish(
        virtual: virtual, leaf: page(0x10_0000_0000 + UInt64(index) * 4096), memory: &memory)
        != .refused
    else {
      Issue.record("publish refused")
      return
    }
  }
  #expect(table.tablePages > 2000)
  let large = measure(&table, &memory)
  #expect(large == small)

  // A range's cost follows its own length.
  #expect(table.remove(base: userBase, size: 64 * 4096, memory: &memory) == .done)
  let short = table.lastLoads + table.lastStores
  #expect(table.remove(base: userBase + megabyte2, size: 64 * 64 * 4096, memory: &memory) == .done)
  let long = table.lastLoads + table.lastStores
  #expect(long < short * 64 * 2)
  #expect(short < 64 * 2 + 512 * 2 + 64)

  // A sparse removal follows the tables that exist, not the length of the
  // empty hole it crosses. The large request is a million pages long while
  // the small one is a single page, and both remove the same single mapping.
  let sparse = userBase + (UInt64(2) << 40) + 4096
  #expect(table.publish(virtual: sparse, leaf: page(0x9000_0000), memory: &memory) == .done)
  #expect(table.remove(base: sparse, size: 4096, memory: &memory) == .done)
  let sparseShort = table.lastLoads + table.lastStores
  #expect(table.publish(virtual: sparse, leaf: page(0x9000_0000), memory: &memory) == .done)
  #expect(table.remove(base: sparse, size: (UInt64(1) << 20) * 4096, memory: &memory) == .done)
  let sparseLong = table.lastLoads + table.lastStores
  #expect(sparseLong < sparseShort * 8)
  #expect(memory.violations == [])
  _ = table.destroy(memory: &memory)
  #expect(memory.tables.isEmpty)
}

@Test func userPageTableAdoptsTheKernelHalfAndNeverTouchesItAgain() {
  var memory = TableMemory()
  guard var table = UserPageTable(format: PlainFormat(), memory: &memory) else {
    Issue.record("no table")
    return
  }
  // The kernel's template: a table entry in each position of its half.
  #expect(table.kernelRootEntries == 256)
  let adopted = table.adoptKernelHalf(memory: &memory) { position in
    0x7000_0000 + UInt64(position) * 0x1000 | 3
  }
  #expect(adopted)
  #expect(table.lastStores == 256)
  let root = table.root
  for position in 0..<256 {
    #expect(memory.tables[root]![256 + position] == 0x7000_0000 + UInt64(position) * 0x1000 | 3)
  }
  #expect(memory.tables[root]![..<256].allSatisfy { $0 == 0 })

  // User edits at the top of the user range, a removal of the whole range
  // and teardown leave the half as it was and release none of its tables.
  let top = (UInt64(1) << 47) - 4096
  #expect(
    table.publish(
      virtual: top, leaf: TranslationLeaf(physical: 0x5000_0000, writable: true, executable: false),
      memory: &memory) == .done)
  #expect(table.lookup(top, memory: &memory)?.leaf.physical == 0x5000_0000)
  // A subtree cut off at its top is released with its inner tables still
  // naming each other, which the audit would report.
  memory.audit = false
  #expect(table.remove(base: 0, size: UInt64(1) << 47, memory: &memory) == .done)
  for position in 0..<256 {
    #expect(memory.tables[root]![256 + position] == 0x7000_0000 + UInt64(position) * 0x1000 | 3)
  }
  #expect(table.tablePages == 1)
  #expect(memory.violations == [])
  _ = table.destroy(memory: &memory)
  #expect(memory.tables.isEmpty)
}

@Test func userPageTableReportsAWriterThatRefusesTheKernelHalf() {
  var memory = TableMemory()
  guard var table = UserPageTable(format: PlainFormat(), memory: &memory) else {
    Issue.record("no table")
    return
  }
  memory.refuseStores = true
  #expect(!table.adoptKernelHalf(memory: &memory) { _ in 0x7000_0003 })
  memory.refuseStores = false
  _ = table.destroy(memory: &memory)
}

@Test func userPageTableCollectsAndClearsHardwareAccessEvidence() {
  var memory = TableMemory()
  var table = UserPageTable(format: PlainFormat(), memory: &memory)!
  #expect(table.publish(virtual: userBase, leaf: page(0x8000_0000), memory: &memory) == .done)
  #expect(
    table.publish(virtual: userBase + 4096, leaf: page(0x8000_1000, write: true), memory: &memory)
      == .done)
  memory.invalidations.removeAll()

  var visited: [(physical: UInt64, size: UInt64)] = []
  let firstScan = table.clearAccessedLeaves(memory: &memory, visit: { _, physical, size in
    visited.append((physical, size))
  })
  #expect(firstScan == .done)
  #expect(visited.map { $0.physical } == [0x8000_0000, 0x8000_1000])
  #expect(visited.allSatisfy { $0.size == 4096 })
  // Clearing access evidence weakens what a walker may use, so the scan
  // completes one invalidation before the table is trusted for the epoch.
  #expect(memory.invalidations == [Invalidation(base: 0, size: UInt64(1) << 47, tables: false)])
  settled(memory)

  // The evidence is clear until hardware (or the access-fault republication
  // path) sets it again: a second scan of the same epoch visits nothing.
  visited.removeAll()
  let secondScan = table.clearAccessedLeaves(memory: &memory, visit: { _, physical, size in
    visited.append((physical, size))
  })
  #expect(secondScan == .unchanged)
  #expect(visited.isEmpty)
  #expect(memory.invalidations.count == 1)
  settled(memory)

  _ = table.destroy(memory: &memory)
}
