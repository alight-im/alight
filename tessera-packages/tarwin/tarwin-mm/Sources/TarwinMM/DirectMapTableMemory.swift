import KCore

// §13.1, §13.14, §25.2.1: the memory behind a running address space's
// translation tables. `UserPageTable` edits tables through a
// `TranslationTableMemory`; this is the one a kernel gives it. A table is a
// frame of the page allocator, read through the kernel's direct map, written
// through the composition's entry writer (the gated writer of §25.2.1 where
// table frames are protected), and its cached translations are removed by
// the architecture's invalidation. Each of the three is a small protocol so
// that this type holds the rules they share and none of their machinery.

/// Where table frames come from: the page allocator (§14.4), charged to the
/// process whose tables they are (§13.13).
public protocol TableFrameSource: ~Copyable {
  /// The physical address of one frame of the table size that nothing else
  /// uses, or nil when none is free. Its contents are whatever they were.
  mutating func allocateTableFrame() -> UInt64?
  /// Take back a frame `allocateTableFrame` returned.
  mutating func releaseTableFrame(_ physical: UInt64)
}

/// One buddy leaf as a source of table frames: a table is one page of it.
/// A kernel's page allocator conforms the same way over its whole set.
extension PageArena: TableFrameSource {
  public mutating func allocateTableFrame() -> UInt64? {
    let taken = takePages(&self, order: 0)
    return taken.ok ? taken.address : nil
  }

  public mutating func releaseTableFrame(_ physical: UInt64) {
    _ = givePages(&self, address: physical, order: 0)
  }
}

/// How table memory is written. `slot` and `table` are direct-map
/// addresses of memory the caller proved lies inside the direct map; a
/// writer whose table frames are read-only there opens its own writable
/// alias (§25.2.1) instead of storing through them.
public protocol TableEntryWriter: ~Copyable {
  /// Fill a new table frame with invalid entries before anything names it.
  // Invariant: The caller of this `@unsafe` requirement passes the
  // direct-map address of one whole table frame it owns and nothing walks.
  @unsafe mutating func clearTable(
    physical: UInt64, table: UnsafeMutablePointer<UInt64>, entries: Int
  ) -> Bool
  /// Store one entry so that a concurrent hardware walk reads the old value
  /// or the new one, never a mixture. False is a refusal; nothing was
  /// stored.
  // Invariant: The caller of this `@unsafe` requirement passes the
  // direct-map address of entry `index` of the live table at `physical`.
  @unsafe mutating func storeEntry(
    physical: UInt64, index: Int, depth: Int, entry: UInt64, slot: UnsafeMutablePointer<UInt64>
  ) -> Bool
}

/// The architecture's removal of cached translations of one address space.
public protocol TranslationInvalidator: ~Copyable {
  /// Remove every cached translation of `[base, base + size)` from every
  /// processor that may hold one and return when that is complete. `tables`
  /// says cached table entries of the range go too.
  mutating func invalidate(base: UInt64, size: UInt64, tables: Bool)
}

/// The writer of a kernel whose table frames are writable in its direct
/// map: one aligned 64-bit store, which every Tarwin architecture performs
/// as a single access.
public struct DirectMapEntryWriter: TableEntryWriter {
  public init() {}

  // Invariant: by the protocol's contract `table` is the direct-map address
  // of a table frame the caller owns, mapped writable, holding `entries`
  // 64-bit entries.
  @unsafe public mutating func clearTable(
    physical: UInt64, table: UnsafeMutablePointer<UInt64>, entries: Int
  ) -> Bool {
    unsafe table.update(repeating: 0, count: entries)
    return true
  }

  // Invariant: by the protocol's contract `slot` is the direct-map address
  // of one aligned entry of a table frame the caller owns, mapped writable.
  @unsafe public mutating func storeEntry(
    physical: UInt64, index: Int, depth: Int, entry: UInt64, slot: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    unsafe slot.pointee = entry
    return true
  }
}

public struct DirectMapTableMemory<
  Frames: TableFrameSource & ~Copyable, Writer: TableEntryWriter & ~Copyable,
  Invalidator: TranslationInvalidator & ~Copyable
>: TranslationTableMemory, ~Copyable {
  public var frames: Frames
  public var writer: Writer
  public var invalidator: Invalidator
  /// Direct-map address of physical address `physicalBase`.
  private let directMapBase: UInt
  private let physicalBase: UInt64
  private let physicalEnd: UInt64
  private let tableBytes: UInt64
  private let entries: Int

  /// Table frames in use, and the most ever in use at once.
  public private(set) var liveTables = 0
  public private(set) var peakTables = 0
  /// Invalidations issued: each is work on every processor.
  public private(set) var invalidations: UInt64 = 0

  /// `physicalBase ..< physicalEnd` is the physical memory the direct map
  /// maps, at `directMapBase` onward; a table outside it is never read or
  /// written. `pageShift` and `indexBits` are the format's.
  // Invariant: The caller of this `@unsafe` initializer passes the kernel's
  // direct map: `directMapBase + (p - physicalBase)` is the mapped address
  // of every physical address `p` of the range, readable for as long as this
  // value is used, and the frames `frames` returns lie inside the range.
  @unsafe public init?(
    frames: consuming Frames, writer: consuming Writer, invalidator: consuming Invalidator,
    directMapBase: UInt, physicalBase: UInt64, physicalEnd: UInt64, pageShift: Int, indexBits: Int
  ) {
    guard pageShift >= 12, pageShift < 32, indexBits >= 1, indexBits + 3 <= pageShift else {
      return nil
    }
    let page = UInt64(1) << UInt64(pageShift)
    guard physicalBase < physicalEnd, physicalBase & (page - 1) == 0,
      physicalEnd & (page - 1) == 0, UInt64(directMapBase) & (page - 1) == 0,
      physicalEnd - physicalBase <= UInt64(UInt.max - directMapBase)
    else { return nil }
    self.frames = frames
    self.writer = writer
    self.invalidator = invalidator
    self.directMapBase = directMapBase
    self.physicalBase = physicalBase
    self.physicalEnd = physicalEnd
    tableBytes = page
    entries = 1 << indexBits
  }

  /// The direct-map address of entry `index` of the table at `table`, or
  /// nil for anything that is not an entry of a table frame of the direct
  /// map.
  // Invariant: the address is formed only for an aligned frame inside the
  // direct-mapped physical range and an index inside the table, so it lies
  // in the direct map the creator vouched for; nothing is dereferenced.
  private func slot(table: UInt64, index: Int) -> UnsafeMutablePointer<UInt64>? {
    guard table & (tableBytes - 1) == 0, table >= physicalBase, table < physicalEnd,
      index >= 0, index < entries
    else { return nil }
    let address = directMapBase + UInt(table - physicalBase) + UInt(index) * 8
    return unsafe UnsafeMutablePointer<UInt64>(bitPattern: address)
  }

  // Invariant: `slot` answers only for an entry of a table frame inside the
  // direct map, which the creator keeps mapped; the frame is one this
  // structure took from its frame source or was told is a table.
  public mutating func allocateTable() -> UInt64? {
    guard let physical = frames.allocateTableFrame() else { return nil }
    // A frame outside the direct map, or one the writer will not clear, is
    // not a table: it goes back unused.
    guard let first = unsafe slot(table: physical, index: 0),
      unsafe writer.clearTable(physical: physical, table: first, entries: entries)
    else {
      frames.releaseTableFrame(physical)
      return nil
    }
    liveTables += 1
    if liveTables > peakTables { peakTables = liveTables }
    return physical
  }

  // Invariant: `slot` answers only for an entry of a table frame inside the
  // direct map, which the creator keeps mapped; the frame is one this
  // structure took from its frame source or was told is a table.
  public mutating func releaseTable(_ physical: UInt64) {
    guard unsafe slot(table: physical, index: 0) != nil, liveTables > 0 else { return }
    liveTables -= 1
    frames.releaseTableFrame(physical)
  }

  /// An entry that is not in the direct map reads as invalid: the walk ends
  /// there, and a store through the same address is refused.
  // Invariant: `slot` answers only for an entry of a table frame inside the
  // direct map, which the creator keeps mapped; the frame is one this
  // structure took from its frame source or was told is a table.
  public func load(table: UInt64, index: Int) -> UInt64 {
    guard let slot = unsafe slot(table: table, index: index) else { return 0 }
    return unsafe slot.pointee
  }

  // Invariant: `slot` answers only for an entry of a table frame inside the
  // direct map, which the creator keeps mapped; the frame is one this
  // structure took from its frame source or was told is a table.
  public mutating func store(table: UInt64, index: Int, depth: Int, entry: UInt64) -> Bool {
    guard let slot = unsafe slot(table: table, index: index) else { return false }
    return unsafe writer.storeEntry(
      physical: table, index: index, depth: depth, entry: entry, slot: slot)
  }

  public mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
    guard size != 0 else { return }
    invalidations += 1
    invalidator.invalidate(base: base, size: size, tables: tables)
  }
}
