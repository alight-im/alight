/// Reads one sorted table's entries in order, a block at a time.
struct TableCursor {
  let table: SortedTable
  private var block = 0
  private var entries: [Entry] = []
  private var index = 0

  init(_ table: SortedTable) { self.table = table }

  /// A cursor starting at the first block that can hold `start`, so a scan
  /// of a narrow range reads only the blocks it overlaps, not the table
  /// from its first block.
  init(_ table: SortedTable, from start: [UInt8]) {
    self.table = table
    self.block = table.unavailableError() == nil ? table.firstBlock(whoseLastKeyIsAtLeast: start) : 0
  }

  /// The entry under the cursor, or nil past the last one.
  mutating func current(cache: inout KeptBlocks) throws -> Entry? {
    // An unavailable table has no blocks to walk; its keys must not read as absent.
    if let error = table.unavailableError() { throw error }
    while index >= entries.count {
      guard block < table.blockCount else { return nil }
      entries = try table.entries(inBlock: block, cache: &cache)
      block += 1
      index = 0
    }
    return entries[index]
  }

  mutating func advance() { index += 1 }
}
