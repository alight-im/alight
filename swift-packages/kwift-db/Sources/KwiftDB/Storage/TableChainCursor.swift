/// Reads a chain of sorted tables whose key ranges do not overlap, in key
/// order, as one source: the tables of one deeper level, which compaction
/// keeps disjoint.
///
/// A streaming merge then holds one source per chain instead of one per
/// table, so a scan over a store of thousands of tables merges a handful of
/// sources and keeps one decoded block per source, not one per table.
struct TableChainCursor {
  private let tables: [SortedTable]
  private let start: [UInt8]
  private var position = 0
  private var cursor: TableCursor?

  /// A cursor over `tables`, ascending and disjoint, starting at the first
  /// block of the first table that can hold `start`.
  init(_ tables: [SortedTable], from start: [UInt8]) {
    self.tables = tables
    self.start = start
  }

  /// The entry under the cursor, or nil past the chain's last one.
  mutating func current(cache: inout KeptBlocks) throws -> Entry? {
    while true {
      if cursor == nil {
        guard position < tables.count else { return nil }
        // Only the first table can hold keys before `start`; seeking costs
        // nothing on the later ones, whose keys all follow it.
        cursor = TableCursor(tables[position], from: start)
        position += 1
      }
      if let entry = try cursor?.current(cache: &cache) { return entry }
      cursor = nil
    }
  }

  mutating func advance() { cursor?.advance() }

  /// Groups `tables` into chains: every table of level zero alone, since
  /// level zero's tables overlap, and each deeper level's tables into as few
  /// ascending disjoint chains as their ranges allow (one, for a level
  /// compaction keeps disjoint).
  static func chains(of tables: [SortedTable]) -> [[SortedTable]] {
    var chains: [[SortedTable]] = []
    let byLevel = Dictionary(grouping: tables, by: \.record.level)
    for level in byLevel.keys.sorted() {
      let levelTables = byLevel[level] ?? []
      if level == 0 {
        chains += levelTables.map { [$0] }
        continue
      }
      var levelChains: [[SortedTable]] = []
      for table in levelTables.sorted(by: { $0.record.smallest.lexicographicallyPrecedes($1.record.smallest) }) {
        if let index = levelChains.firstIndex(where: { $0[$0.count - 1].record.largest.lexicographicallyPrecedes(table.record.smallest) }) {
          levelChains[index].append(table)
        } else {
          levelChains.append([table])
        }
      }
      chains += levelChains
    }
    return chains
  }
}
