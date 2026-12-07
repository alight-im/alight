/// Reads one sorted table's entries in order, a block at a time.
struct TableCursor {
  let table: SortedTable
  private var block = 0
  private var packed: PackedBlock?
  private var index = 0
  /// The entry under the cursor once decoded, at ``decodedIndex``.
  private var decoded: Entry?
  private var decodedIndex = -1

  init(_ table: SortedTable) { self.table = table }

  /// A cursor starting at the first block that can hold `start`, so a scan
  /// of a narrow range reads only the blocks it overlaps, not the table
  /// from its first block.
  init(_ table: SortedTable, from start: [UInt8]) {
    self.table = table
    self.block = table.unavailableError() == nil ? table.firstBlock(whoseLastKeyIsAtLeast: start) : 0
  }

  /// The entry under the cursor, or nil past the last one.
  mutating func current(cache: KeptBlocks) throws -> Entry? {
    // An unavailable table has no blocks to walk; its keys must not read as absent.
    if let error = table.unavailableError() { throw error }
    while index >= (packed?.count ?? 0) {
      guard block < table.blockCount else { return nil }
      packed = try table.block(block, cache: cache)
      block += 1
      index = 0
      decodedIndex = -1
    }
    if decodedIndex != index, let packed {
      decoded = packed.entry(at: index)
      decodedIndex = index
    }
    return decoded
  }

  mutating func advance() { index += 1 }
}
