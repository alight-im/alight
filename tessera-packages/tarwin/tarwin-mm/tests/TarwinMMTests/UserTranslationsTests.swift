import KCore
import Testing

@testable import TarwinMM

// A four-level, 4 KiB format with sixteen-entry hinted groups and 2 MiB
// leaves, in the simplest encoding. The real encodings are tested in
// `tarwin-mm/ports`; the table rules in `UserPageTableTests`.
private struct JoinFormat: TranslationFormat {
  let dirtyTracking: Bool

  init(dirtyTracking: Bool = false) { self.dirtyTracking = dirtyTracking }

  var newEntryNeedsInvalidation: Bool { false }
  var architecture: MemoryArchitecture { .rv64 }
  var pageShift: Int { 12 }
  var indexBits: Int { 9 }
  var levels: Int { 4 }
  var userBits: Int { 47 }
  func groupEntries(depth: Int) -> Int { depth == 0 ? 16 : 0 }
  func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? {
    kind == .rv64Napot64KiB ? (0, true) : nil
  }
  func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
    if entry & 1 == 0 { return entry == 0 ? .invalid : nil }
    if entry & 2 != 0 { return depth > 0 ? .table : nil }
    return depth == 0 ? .leaf : nil
  }
  func table(physical: UInt64) -> UInt64 { physical | 3 }
  func tablePhysical(_ entry: UInt64) -> UInt64 { entry & ~0xFFF }
  func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
    guard depth == 0 else { return 0 }
    var entry = leaf.physical | 1
    if leaf.writable { entry |= 4 }
    if leaf.executable { entry |= 8 }
    if grouped { entry |= 16 }
    if leaf.tagged { entry |= 32 }
    entry |= UInt64(leaf.cachePolicy.rawValue) << 6 | 0x200
    if dirtyTracking && leaf.writable && !leaf.executable && leaf.cachePolicy != .device {
      entry |= 0x800
      if leaf.dirtyState == .dirty { entry |= 0x400 }
    }
    return entry
  }
  func decode(_ entry: UInt64, depth: Int, index: Int) -> (leaf: TranslationLeaf, grouped: Bool)? {
    guard kind(entry, depth: depth) == .leaf,
      let policy = MemoryCachePolicy(rawValue: UInt8((entry >> 6) & 3))
    else { return nil }
    var dirtyState = TranslationDirtyState.untracked
    if dirtyTracking && entry & 0x804 == 0x804 && policy != .device {
      dirtyState = entry & 0x400 != 0 ? .dirty : .clean
    }
    return (
      TranslationLeaf(
        physical: entry & ~0xFFF, writable: entry & 4 != 0, executable: entry & 8 != 0,
        cachePolicy: policy, tagged: entry & 32 != 0, dirtyState: dirtyState), entry & 16 != 0
    )
  }
  func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x200 != 0 }
  func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x200) }
  func clearingLeafDirty(_ entry: UInt64, depth: Int) -> UInt64 {
    guard entry & 0xC00 == 0xC00 else { return 0 }
    return entry & ~UInt64(0x400)
  }
  func accessDirtyFaultTransition(
    _ entry: UInt64, depth: Int, access: PageFaultAccess, cause: PageFaultCause
  ) -> UInt64 {
    guard cause == .translation else { return 0 }
    switch access {
    case .read: guard entry & 1 != 0 else { return 0 }
    case .write: guard entry & 4 != 0 else { return 0 }
    case .execute: guard entry & 8 != 0 else { return 0 }
    }
    var updated = entry | 0x200
    if access == .write { updated |= 0x400 }
    return updated == entry ? 0 : updated
  }

  func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
    (old ^ new) & ~UInt64(4 | 8 | 0x200 | 0x400 | 0x800) != 0
  }
}

private final class LoadCount {
  var value = 0
}

private struct JoinTables: TranslationTableMemory {
  var tables: [UInt64: [UInt64]] = [:]
  var next: UInt64 = 0x10_0000_0000
  var limit = Int.max
  var refuseStores = false
  let loadCount = LoadCount()
  var loads: Int { loadCount.value }
  var stores = 0
  /// Entries changed from a valid value and not invalidated since.
  var stale = 0

  mutating func allocateTable() -> UInt64? {
    guard tables.count < limit else { return nil }
    next += 0x1000
    tables[next] = [UInt64](repeating: 0, count: 512)
    return next
  }
  mutating func releaseTable(_ physical: UInt64) { tables[physical] = nil }
  func load(table: UInt64, index: Int) -> UInt64 {
    loadCount.value += 1
    return tables[table]![index]
  }
  mutating func store(table: UInt64, index: Int, depth: Int, entry: UInt64) -> Bool {
    if refuseStores { return false }
    stores += 1
    if tables[table]![index] != 0 { stale += 1 }
    tables[table]![index] = entry
    return true
  }
  mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) { stale = 0 }
}

private let frameBase = UInt64(0x8000_0000)
private let joinBase = UInt64(1) << 40

/// An object space, one or two address spaces over it, and the providers a
/// fault and a reclaim step need.
private final class JoinWorld {
  let frames: Int
  let pageCapacity: Int
  let objects: UnsafeMutableBufferPointer<MemoryObjectRecord>
  let entries: UnsafeMutableBufferPointer<MemoryObjectPage>
  let pages: UnsafeMutableBufferPointer<MemoryPageSlot>
  let bytes: UnsafeMutableRawBufferPointer
  let memoryIndex: UnsafeMutablePointer<MemoryObjectSpaceIndex>
  let mappings: UnsafeMutableBufferPointer<MappingRecord>
  let reservations: UnsafeMutableBufferPointer<ReservationRecord>
  let addressIndex: UnsafeMutablePointer<UserAddressSpaceIndex>
  let poolBytes: UnsafeMutableBufferPointer<UInt8>
  let poolSlots: UnsafeMutableBufferPointer<CompressedSlot>
  let poolShards: UnsafeMutableBufferPointer<CompressedSegmentShard>
  let poolPositions: UnsafeMutableBufferPointer<Int>
  let swapSlots: UnsafeMutableBufferPointer<SwapSlot>
  let keyBytes: UnsafeMutableBufferPointer<UInt8>
  let scratch: UnsafeMutableBufferPointer<UInt8>
  let secondScratch: UnsafeMutableBufferPointer<UInt8>
  let nonce: UnsafeMutableBufferPointer<UInt8>
  let largeSlots: UnsafeMutableBufferPointer<LargePageTranslationSlot>

  init(frames: Int, objectCount: Int, pageCapacity: Int, mappingCapacity: Int = 8, large: Int = 8) {
    self.frames = frames
    self.pageCapacity = pageCapacity
    objects = .allocate(capacity: objectCount)
    objects.initialize(repeating: MemoryObjectRecord())
    entries = .allocate(capacity: objectCount * pageCapacity)
    entries.initialize(repeating: MemoryObjectPage())
    pages = .allocate(capacity: frames)
    pages.initialize(repeating: MemoryPageSlot())
    bytes = .allocate(byteCount: frames * 4096, alignment: 4096)
    memoryIndex = .allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    mappings = .allocate(capacity: mappingCapacity)
    mappings.initialize(repeating: MappingRecord())
    reservations = .allocate(capacity: 2)
    reservations.initialize(repeating: ReservationRecord())
    addressIndex = .allocate(capacity: 1)
    addressIndex.initialize(to: UserAddressSpaceIndex())
    poolBytes = .allocate(capacity: 4 * 4096)
    poolBytes.initialize(repeating: 0)
    poolSlots = .allocate(capacity: 256)
    poolSlots.initialize(repeating: CompressedSlot())
    poolShards = .allocate(capacity: 4)
    poolShards.initialize(repeating: CompressedSegmentShard())
    poolPositions = .allocate(capacity: 4)
    poolPositions.initialize(repeating: 0)
    swapSlots = .allocate(capacity: 1)
    swapSlots.initialize(repeating: SwapSlot())
    keyBytes = .allocate(capacity: 32)
    for i in 0..<32 { keyBytes[i] = UInt8(i + 1) }
    scratch = .allocate(capacity: 4096 + 4096 / 32)
    scratch.initialize(repeating: 0)
    secondScratch = .allocate(capacity: 4096 + 4096 / 32)
    secondScratch.initialize(repeating: 0)
    nonce = .allocate(capacity: 24)
    nonce.initialize(repeating: 0)
    largeSlots = .allocate(capacity: large)
    largeSlots.initialize(repeating: LargePageTranslationSlot())
  }

  deinit {
    objects.deallocate()
    entries.deallocate()
    pages.deallocate()
    bytes.deallocate()
    memoryIndex.deallocate()
    mappings.deallocate()
    reservations.deallocate()
    addressIndex.deallocate()
    poolBytes.deallocate()
    poolSlots.deallocate()
    poolShards.deallocate()
    poolPositions.deallocate()
    swapSlots.deallocate()
    keyBytes.deallocate()
    scratch.deallocate()
    secondScratch.deallocate()
    nonce.deallocate()
    largeSlots.deallocate()
  }

  var writableTranslationsTrackDirty = false

  func run(
    tagging: Bool = false, dirtyTracking: Bool = false,
    _ body: (
      borrowing MemoryObjectSpace, borrowing UserAddressSpace,
      inout UserTranslations<JoinFormat>, inout JoinTables, inout CompressedSegment
    ) -> Void
  ) {
    writableTranslationsTrackDirty = dirtyTracking
    var tables = JoinTables()
    guard
      let memory = MemoryObjectSpace(
        objects: objects, entries: entries, pages: pages, bytes: bytes, index: memoryIndex,
        pageCapacity: pageCapacity, pageSize: 4096),
      let user = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: addressIndex,
        architecture: .rv64, userBits: 47),
      var translations = UserTranslations(
        format: JoinFormat(dirtyTracking: dirtyTracking), largePages: largeSlots,
        frameBase: frameBase,
        memoryTagging: tagging, memory: &tables),
      var pool = CompressedSegment(
        identity: 9, storage: poolBytes, slots: poolSlots, shards: poolShards,
        shardPositions: poolPositions)
    else {
      Issue.record("world")
      return
    }
    body(memory, user, &translations, &tables, &pool)
  }

  /// Take one fault and carry out its outcome, as a trap handler does.
  func fault(
    _ user: borrowing UserAddressSpace, _ memory: borrowing MemoryObjectSpace,
    _ translations: inout UserTranslations<JoinFormat>, _ tables: inout JoinTables,
    _ pool: inout CompressedSegment, _ address: UInt64, _ access: PageFaultAccess,
    cause: PageFaultCause = .translation
  ) -> PageFaultDisposition {
    guard let key = BootSwapKey(key: keyBytes) else { return .tablesRefused }
    var ledger = SwapLedger(slots: swapSlots)
    let outcome = user.handlePageFault(
      PageFault(address: address, access: access, origin: .user, cause: cause),
      space: memory, frameScratch: scratch, compressedPool: &pool, ledger: &ledger, key: key,
      swapInput: { _ in nil }, compressedScratch: secondScratch, nonceScratch: nonce,
      pinFilePage: { _, _, _, _, _ in FilePageLease(token: 0, physical: 0) },
      unpinFilePage: { _, _ in }, writableTranslationsTrackDirty: writableTranslationsTrackDirty)
    return translations.settle(outcome, objects: memory, memory: &tables)
  }

  /// The bytes a processor reads through a translation.
  func byte(_ found: TranslationLookup?, at address: UInt64) -> UInt8? {
    guard let found else { return nil }
    let offset = Int(found.leaf.physical - frameBase) + Int(address & 4095)
    return bytes[offset]
  }
}

private func put(_ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int, _ value: UInt8) {
  var byte = value
  let wrote = withUnsafeBytes(of: &byte) { memory.write(object, offset: page * 4096, from: $0) }
  #expect(wrote)
}

@Test func aResolvedFaultReachesTheTablesWithTheFrameAndAccessDecided() {
  let world = JoinWorld(frames: 8, objectCount: 2, pageCapacity: 4)
  world.run { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 2),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 8192, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    put(memory, data, page: 1, 0x5A)
    // Nothing is translated before the first access.
    #expect(translations.lookup(base + 4096, memory: &tables) == nil)
    #expect(world.fault(user, memory, &translations, &tables, &pool, base + 4096 + 3, .read) == .resume)
    let read = translations.lookup(base + 4096, memory: &tables)
    // The translation names the frame that holds the object's bytes.
    #expect(world.byte(read, at: base + 4096) == 0x5A)
    #expect(read?.leaf.executable == false && read?.leaf.tagged == false)
    #expect(world.fault(user, memory, &translations, &tables, &pool, base + 4096, .write, cause: .permission) == .resume)
    #expect(translations.lookup(base + 4096, memory: &tables)?.leaf.writable == true)
    #expect(world.byte(translations.lookup(base + 4096, memory: &tables), at: base + 4096) == 0x5A)
    // The neighbouring page was never touched and stays untranslated.
    #expect(translations.lookup(base, memory: &tables) == nil)

    // What is not a publication passes through untouched and writes nothing.
    let before = tables.stores
    let unmapped = world.fault(user, memory, &translations, &tables, &pool, base + (1 << 30), .read)
    #expect(
      unmapped == .exception(PageFaultException(kind: .pageNotMapped, address: base + (1 << 30))))
    #expect(translations.settle(.waitForMemory, objects: memory, memory: &tables) == .waitForMemory)
    #expect(tables.stores == before)
  }
}

@Test func aTablePageThatCannotBeHadWaitsForMemoryAndARefusedStoreEndsTheSpace() {
  let world = JoinWorld(frames: 4, objectCount: 1, pageCapacity: 4)
  world.run { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 2),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 8192, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    tables.limit = tables.tables.count
    #expect(world.fault(user, memory, &translations, &tables, &pool, base, .write) == .waitForMemory)
    #expect(translations.lookup(base, memory: &tables) == nil)
    // Once reclamation has freed a page the same fault succeeds.
    tables.limit = .max
    #expect(world.fault(user, memory, &translations, &tables, &pool, base, .write) == .resume)
    #expect(translations.lookup(base, memory: &tables) != nil)
    tables.refuseStores = true
    #expect(world.fault(user, memory, &translations, &tables, &pool, base + 4096, .write) == .tablesRefused)
  }
}

@Test func taggedPublicationFollowsTheProcessAndTheKindOfMemory() {
  let world = JoinWorld(frames: 4, objectCount: 1, pageCapacity: 4)
  world.run(tagging: true) { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 1),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 4096, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    #expect(world.fault(user, memory, &translations, &tables, &pool, base, .write) == .resume)
    #expect(translations.lookup(base, memory: &tables)?.leaf.tagged == true)
    // A file-cache frame is leased from a pager and carries no tags.
    #expect(
      memory.translationFrame(data, page: 0)?.taggable == true
        && memory.translationFrame(data, page: 3) == nil)
  }
}

@Test func theFaultThatCompletesAnExtentMergesItAndAnEditInsideSplitsIt() {
  let extent = 16
  let world = JoinWorld(frames: 3 * extent, objectCount: 1, pageCapacity: 3 * extent)
  world.run { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 3 * extent),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: UInt64(3 * extent * 4096),
        fixedBase: nil, dynamicBase: joinBase, protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    for page in 0..<(3 * extent) {
      put(memory, data, page: page, UInt8(page))
    }
    for page in 0..<(3 * extent) {
      let address = base + UInt64(page * 4096)
      #expect(world.fault(user, memory, &translations, &tables, &pool, address, .write) == .resume)
      // Merged exactly when the last page of its extent is published.
      #expect(translations.largeTranslations() == (page + 1) / extent)
    }
    #expect(translations.merges == 3)
    for page in 0..<(3 * extent) {
      let address = base + UInt64(page * 4096)
      let found = translations.lookup(address, memory: &tables)
      #expect(found?.size == UInt64(extent * 4096))
      #expect(world.byte(found, at: address) == UInt8(page))
    }

    // Unmapping one page of the middle extent: that page is gone, the rest
    // of its extent is base pages granting the same, the neighbours stay
    // merged.
    let hole = base + UInt64((extent + 5) * 4096)
    #expect(translations.remove(base: hole, size: 4096, memory: &tables) == .done)
    #expect(translations.lookup(hole, memory: &tables) == nil)
    #expect(translations.largeTranslations() == 2 && translations.splits == 1)
    let beside = translations.lookup(hole + 4096, memory: &tables)
    #expect(beside?.size == 4096 && beside?.leaf.writable == true)
    #expect(world.byte(beside, at: hole + 4096) == UInt8(extent + 6))
    #expect(translations.lookup(base, memory: &tables)?.size == UInt64(extent * 4096))
    #expect(
      translations.lookup(base + UInt64(2 * extent * 4096), memory: &tables)?.size
        == UInt64(extent * 4096))

    // Taking write away over two extents leaves every page readable through
    // the same frame and no page writable.
    #expect(
      translations.revokeWrite(base: base, size: UInt64(2 * extent * 4096), memory: &tables)
        == .done)
    for page in 0..<(2 * extent) where page != extent + 5 {
      let address = base + UInt64(page * 4096)
      let found = translations.lookup(address, memory: &tables)
      #expect(found?.leaf.writable == false)
      #expect(world.byte(found, at: address) == UInt8(page))
    }
    // What the record of large translations says is what the tables hold.
    var recorded = 0
    for index in 0..<3 where
      translations.lookup(base + UInt64(index * extent * 4096), memory: &tables)?.size
        == UInt64(extent * 4096)
    { recorded += 1 }
    #expect(translations.largeTranslations() == recorded)
    #expect(tables.stale == 0)
  }
}

@Test func anExtentIsNotKeptLargeWhenThereIsNoRoomToRecordIt() {
  let extent = 16
  let world = JoinWorld(frames: 2 * extent, objectCount: 1, pageCapacity: 2 * extent, large: 1)
  world.run { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 2 * extent),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: UInt64(2 * extent * 4096),
        fixedBase: nil, dynamicBase: joinBase, protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    for page in 0..<(2 * extent) {
      #expect(
        world.fault(
          user, memory, &translations, &tables, &pool, base + UInt64(page * 4096), .write)
          == .resume)
    }
    #expect(translations.largeTranslations() == 1)
    #expect(translations.lookup(base, memory: &tables)?.size == UInt64(extent * 4096))
    // The second extent is fully published and usable, as base pages.
    let second = translations.lookup(base + UInt64(extent * 4096), memory: &tables)
    #expect(second?.size == 4096 && second?.leaf.writable == true)
  }
}

private func touchAll(
  _ world: JoinWorld, _ user: borrowing UserAddressSpace, _ memory: borrowing MemoryObjectSpace,
  _ translations: inout UserTranslations<JoinFormat>, _ tables: inout JoinTables,
  _ pool: inout CompressedSegment, whole: UInt64, tail: UInt64, window: UInt64, unrelated: UInt64
) {
  func touch(
    _ address: UInt64, _ access: PageFaultAccess, _ translations: inout UserTranslations<JoinFormat>,
    _ tables: inout JoinTables, _ pool: inout CompressedSegment
  ) {
    #expect(world.fault(user, memory, &translations, &tables, &pool, address, access) == .resume)
  }
  for page in 0..<8 { touch(whole + UInt64(page * 4096), .write, &translations, &tables, &pool) }
  for page in 0..<4 {
    touch(tail + UInt64(page * 4096), .read, &translations, &tables, &pool)
    touch(window + UInt64(page * 4096), .write, &translations, &tables, &pool)
  }
  for page in 0..<2 { touch(unrelated + UInt64(page * 4096), .write, &translations, &tables, &pool) }
}

@Test func revokingAnObjectsPagesReachesEveryMappingAndEverySharedSlice() {
  let world = JoinWorld(frames: 16, objectCount: 4, pageCapacity: 8)
  world.run { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 8),
      let other = memory.create(kind: .anonymous, pages: 2),
      let slice = memory.sliceShared(data, offset: 2, count: 4),
      let whole = user.map(
        space: memory, object: data, objectOffset: 0, size: 8 * 4096, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false),
      let tail = user.map(
        space: memory, object: data, objectOffset: 4 * 4096, size: 4 * 4096, fixedBase: nil,
        dynamicBase: joinBase + (1 << 30), protection: .read, writeRight: false,
        executeRight: false),
      let window = user.map(
        space: memory, object: slice, objectOffset: 0, size: 4 * 4096, fixedBase: nil,
        dynamicBase: joinBase + (2 << 30), protection: .readWrite, writeRight: true,
        executeRight: false),
      let unrelated = user.map(
        space: memory, object: other, objectOffset: 0, size: 2 * 4096, fixedBase: nil,
        dynamicBase: joinBase + (3 << 30), protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    touchAll(
      world, user, memory, &translations, &tables, &pool, whole: whole, tail: tail,
      window: window, unrelated: unrelated)
    // The slice and the object translate to the same frame.
    #expect(
      translations.lookup(window, memory: &tables)?.leaf.physical
        == translations.lookup(whole + 2 * 4096, memory: &tables)?.leaf.physical)

    // Object pages 4 and 5 are whole+4.., tail+0.. and window+2...
    let revoked = translations.revoke(
      .all, of: data, pageRange: 4..<6, objects: memory, addressSpace: user, memory: &tables)
    #expect(revoked)
    for page in 0..<8 {
      let gone = page == 4 || page == 5
      #expect((translations.lookup(whole + UInt64(page * 4096), memory: &tables) == nil) == gone)
    }
    for page in 0..<4 {
      #expect((translations.lookup(tail + UInt64(page * 4096), memory: &tables) == nil) == (page < 2))
      #expect((translations.lookup(window + UInt64(page * 4096), memory: &tables) == nil) == (page >= 2))
    }
    #expect(translations.lookup(unrelated, memory: &tables) != nil)

    // Named through the slice, the same frames are found: slice pages 0 and
    // 1 are object pages 2 and 3. Only writing is taken away.
    touchAll(
      world, user, memory, &translations, &tables, &pool, whole: whole, tail: tail,
      window: window, unrelated: unrelated)
    let writeRevoked = translations.revoke(
      .write, of: slice, pageRange: 0..<2, objects: memory, addressSpace: user, memory: &tables)
    #expect(writeRevoked)
    for page in 0..<8 {
      #expect(
        translations.lookup(whole + UInt64(page * 4096), memory: &tables)?.leaf.writable
          == !(page == 2 || page == 3))
    }
    for page in 0..<4 {
      #expect(
        translations.lookup(window + UInt64(page * 4096), memory: &tables)?.leaf.writable
          == (page >= 2))
    }
    #expect(translations.lookup(unrelated, memory: &tables)?.leaf.writable == true)
    #expect(tables.stale == 0)

    // A range that is not the object's is refused and changes nothing.
    let stores = tables.stores
    let outside = translations.revoke(
      .all, of: data, pageRange: 6..<9, objects: memory, addressSpace: user, memory: &tables)
    #expect(!outside && tables.stores == stores)
  }
}

/// One reclaim step whose revoker is the address space's translations, as
/// a composition wires it. Returns the mechanism and the pages it was asked
/// to revoke; `frameHeld` is false if a page had already lost its frame
/// when its translations were asked for.
private func reclaim(
  _ world: JoinWorld, _ user: borrowing UserAddressSpace, _ memory: borrowing MemoryObjectSpace,
  _ translations: inout UserTranslations<JoinFormat>, _ tables: inout JoinTables,
  _ pool: inout CompressedSegment, allow: Bool = true
) -> (step: ReclaimMechanism, asked: [Int], frameHeld: Bool) {
  guard let key = BootSwapKey(key: world.keyBytes) else { return (.exhausted, [], false) }
  var ledger = SwapLedger(slots: world.swapSlots)
  var table = TestTable()
  let noSwap = UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)
  var asked: [Int] = []
  var frameHeld = true
  let step = memory.reclaimStep(
    compressedPool: &pool, ledger: &ledger, key: key, device: .phone, coldThreshold: 1,
    frameScratch: world.scratch, compressedScratch: world.secondScratch,
    swapOutput: { _ in noSwap }, nonceScratch: world.nonce, table: &table,
    revokeTranslations: { object, pages in
      for page in pages where memory.translationFrame(object, page: page) == nil {
        frameHeld = false
      }
      asked.append(contentsOf: pages)
      guard allow else { return false }
      return translations.revoke(
        .all, of: object, pageRange: pages, objects: memory, addressSpace: user,
        memory: &tables)
    })
  return (step, asked, frameHeld)
}

@Test func reclamationRevokesAPageBeforeItsFrameIsTakenAndTheNextAccessBringsItBack() {
  let world = JoinWorld(frames: 8, objectCount: 2, pageCapacity: 4)
  world.run { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 4),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 4 * 4096, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    for page in 0..<4 {
      put(memory, data, page: page, UInt8(0xA0 + page))
      #expect(world.fault(user, memory, &translations, &tables, &pool, base + UInt64(page * 4096), .write) == .resume)
    }
    for _ in 0..<8 { memory.ageResidentPages() }
    // A revoker that cannot remove the translations keeps the frame where
    // it is: nothing is compressed out from under a live translation.
    let refused = reclaim(world, user, memory, &translations, &tables, &pool, allow: false)
    #expect(refused.step != .compress && !refused.asked.isEmpty)
    for page in 0..<4 {
      #expect(memory.translationFrame(data, page: page) != nil)
      #expect(translations.lookup(base + UInt64(page * 4096), memory: &tables) != nil)
    }

    // The frame is still the page's when its translations are removed.
    let taken = reclaim(world, user, memory, &translations, &tables, &pool)
    #expect(taken.step == .compress && taken.asked.count == 1 && taken.frameHeld)
    guard let page = taken.asked.first else { return }
    let address = base + UInt64(page * 4096)
    #expect(memory.translationFrame(data, page: page) == nil)
    #expect(translations.lookup(address, memory: &tables) == nil)
    #expect(tables.stale == 0)
    // Every other page is still translated.
    for kept in 0..<4 where kept != page {
      #expect(translations.lookup(base + UInt64(kept * 4096), memory: &tables) != nil)
    }
    // The next access faults, decompresses and translates to the bytes.
    #expect(world.fault(user, memory, &translations, &tables, &pool, address, .read) == .resume)
    #expect(world.byte(translations.lookup(address, memory: &tables), at: address) == UInt8(0xA0 + page))
  }
}

@Test func purgingAVolatileObjectRevokesItsTranslationsFirst() {
  let world = JoinWorld(frames: 8, objectCount: 2, pageCapacity: 4)
  world.run { memory, user, translations, tables, pool in
    guard let cache = memory.create(kind: .anonymous, pages: 4),
      let base = user.map(
        space: memory, object: cache, objectOffset: 0, size: 4 * 4096, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    for page in 0..<4 {
      #expect(world.fault(user, memory, &translations, &tables, &pool, base + UInt64(page * 4096), .write) == .resume)
    }
    #expect(memory.markPurgeable(cache, volatile: true) == true)
    let step = reclaim(world, user, memory, &translations, &tables, &pool).step
    #expect(step == .purgeVolatile)
    for page in 0..<4 {
      #expect(memory.translationFrame(cache, page: page) == nil)
      #expect(translations.lookup(base + UInt64(page * 4096), memory: &tables) == nil)
    }
  }
}

@Test func revocationCostFollowsTheObjectsMappingsNotTheAddressSpace() {
  // The same one-page revocation in an address space with few mappings
  // and with many: table reads and writes must not grow with the others.
  func cost(bystanders: Int) -> Int {
    var spent = -1
    let world = JoinWorld(
      frames: bystanders + 8, objectCount: bystanders + 2, pageCapacity: 4,
      mappingCapacity: bystanders + 4)
    world.run { memory, user, translations, tables, pool in
      guard let data = memory.create(kind: .anonymous, pages: 4),
        let base = user.map(
          space: memory, object: data, objectOffset: 0, size: 4 * 4096, fixedBase: nil,
          dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
      else {
        Issue.record("setup")
        return
      }
      for index in 0..<bystanders {
        guard let other = memory.create(kind: .anonymous, pages: 1),
          let at = user.map(
            space: memory, object: other, objectOffset: 0, size: 4096, fixedBase: nil,
            dynamicBase: joinBase + UInt64(index + 1) << 22, protection: .readWrite,
            writeRight: true, executeRight: false)
        else {
          Issue.record("bystander \(index)")
          return
        }
        #expect(world.fault(user, memory, &translations, &tables, &pool, at, .write) == .resume)
      }
      for page in 0..<4 {
        #expect(world.fault(user, memory, &translations, &tables, &pool, base + UInt64(page * 4096), .write) == .resume)
      }
      let before = tables.loads + tables.stores
      let revoked = translations.revoke(
        .all, of: data, pageRange: 1..<2, objects: memory, addressSpace: user, memory: &tables)
      #expect(revoked)
      spent = tables.loads + tables.stores - before
      #expect(translations.lookup(base + 4096, memory: &tables) == nil)
    }
    return spent
  }
  let few = cost(bystanders: 4)
  let many = cost(bystanders: 1500)
  #expect(few > 0 && many == few)
}

/// Set the test format's access bit on the leaf that translates `physical`,
/// as hardware does when a processor uses that translation.
private func markAccessed(_ tables: inout JoinTables, physical: UInt64) -> Bool {
  for table in tables.tables.keys {
    guard var entries = tables.tables[table] else { continue }
    for index in entries.indices
    where entries[index] & 1 != 0 && entries[index] & ~UInt64(0xFFF) == physical {
      entries[index] |= 0x200
      tables.tables[table] = entries
      return true
    }
  }
  return false
}


/// Set the test format's dirty bit on the leaf that translates `physical`,
/// as a hardware walker does when a processor writes through it.
private func markDirty(_ tables: inout JoinTables, physical: UInt64) -> Bool {
  for table in tables.tables.keys {
    guard var entries = tables.tables[table] else { continue }
    for index in entries.indices
    where entries[index] & 1 != 0 && entries[index] & ~UInt64(0xFFF) == physical {
      entries[index] |= 0x400
      tables.tables[table] = entries
      return true
    }
  }
  return false
}

@Test func accessAgingSeesUsesSatisfiedByHardwareWalkedTranslations() {
  let world = JoinWorld(frames: 8, objectCount: 2, pageCapacity: 4)
  world.run { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 4),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 4 * 4096, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    for page in 0..<4 {
      #expect(
        world.fault(user, memory, &translations, &tables, &pool, base + UInt64(page * 4096), .write)
          == .resume)
    }

    // Publishing is itself an access. The first epoch scan collects that
    // evidence and clears every leaf; a repeated scan has nothing to collect.
    let initialScan = translations.collectAccessedFrames(objects: memory, addressSpace: user, memory: &tables)
    let repeatedScan = translations.collectAccessedFrames(objects: memory, addressSpace: user, memory: &tables)
    #expect(initialScan == .done)
    #expect(repeatedScan == .unchanged)
    memory.ageResidentPages()

    // Hardware then uses only page 1 through the already-published tables.
    guard let translation = memory.translationFrame(data, page: 1),
      case .frame(let position) = translation.location
    else {
      Issue.record("resident frame")
      return
    }
    let physical = frameBase + UInt64(position) * 4096
    #expect(markAccessed(&tables, physical: physical))
    let accessScan = translations.collectAccessedFrames(objects: memory, addressSpace: user, memory: &tables)
    let repeatedAccessScan = translations.collectAccessedFrames(objects: memory, addressSpace: user, memory: &tables)
    #expect(accessScan == .done)
    #expect(repeatedAccessScan == .unchanged)

    // Three epochs cool an untouched page from 127 to 15 but the used page
    // only from 255 to 31. Cold-page selection must therefore pass over the
    // hardware-used page and choose one of the untouched pages.
    memory.ageResidentPages()
    memory.ageResidentPages()
    memory.ageResidentPages()
    guard let candidate = memory.compressionCandidate(coldThreshold: 15) else {
      Issue.record("cold candidate missing")
      return
    }
    #expect(candidate.handle == data)
    #expect(candidate.page != 1)
  }
}


@Test func dirtyTrackedWritesReachTheObjectBeforeWriteRevocation() {
  let world = JoinWorld(frames: 8, objectCount: 2, pageCapacity: 4)
  world.run(dirtyTracking: true) { memory, user, translations, tables, pool in
    guard let data = memory.create(kind: .anonymous, pages: 1),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 4096, fixedBase: nil,
        dynamicBase: joinBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    #expect(world.fault(user, memory, &translations, &tables, &pool, base, .write) == .resume)
    #expect(translations.lookup(base, memory: &tables)?.leaf.dirtyState == .clean)
    guard let translation = memory.translationFrame(data, page: 0),
      case .frame(let position) = translation.location
    else {
      Issue.record("resident frame")
      return
    }
    #expect(memory.pageDebugState(data, page: 0)?.dirty == false)

    // On a software-update hart the first write through the clean leaf is
    // an accounting fault. Consuming it both performs the architectural
    // transition and transfers the write fact to object ownership.
    #expect(
      translations.consumeAccessDirtyFault(
        PageFault(address: base, access: .write, origin: .user, cause: .translation),
        objects: memory, addressSpace: user, memory: &tables) == .done)
    #expect(translations.lookup(base, memory: &tables)?.leaf.dirtyState == .dirty)
    #expect(memory.pageDebugState(data, page: 0)?.dirty == true)

    // The epoch scan consumes the evidence before re-arming. Object dirty
    // state is monotone, so the scan does not erase the write fact there.
    #expect(
      translations.collectEvidenceFrames(objects: memory, addressSpace: user, memory: &tables)
        == .done)
    #expect(translations.lookup(base, memory: &tables)?.leaf.dirtyState == .clean)
    #expect(memory.pageDebugState(data, page: 0)?.dirty == true)

    // A hardware-update hart sets the same evidence without a fault. Write
    // revocation consumes it before narrowing the leaf rather than erasing
    // machine state the object never received.
    #expect(markDirty(&tables, physical: frameBase + UInt64(position) * 4096))
    #expect(
      translations.revoke(
        .write, of: data, pageRange: 0..<1, objects: memory, addressSpace: user,
        memory: &tables))
    #expect(translations.lookup(base, memory: &tables)?.leaf.writable == false)
  }
}
