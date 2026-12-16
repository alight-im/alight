import Foundation
@testable import KwiftDB
import Testing

/// Decoded blocks are kept only within their budget, and reads past it are
/// still answered in full.
@Suite("Block cache budget")
struct BlockCacheBudgetTests {
  @Test("kept blocks stay within the budget and every read still answers")
  func keptBlocksStayWithinTheBudget() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "block-budget-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    // Enough entries for many blocks.
    let sequence = DatabaseUInt(1)
    let entries = (0..<20_000).map { index in
      Entry(
        key: Array(String(format: "key-%06d", index).utf8), sequence: sequence,
        version: .put(Array(repeating: UInt8(index % 251), count: 40)))
    }
    let url = root.appending(path: "1.table")
    let written = try SortedTable.write(entries: entries, level: 0, number: DatabaseUInt(1), at: url)
    let table = try SortedTable.open(record: written.record, at: url)
    #expect(table.blockCount > 8)

    let limit = 64 << 10
    let budget = BlockCacheBudget(limit: limit)
    var cache: KeptBlocks? = KeptBlocks(count: 1_024, budget: budget)
    for _ in 0..<2 {
      var read: [Entry] = []
      for block in 0..<table.blockCount {
        read.append(contentsOf: try table.entries(inBlock: block, cache: cache!))
        #expect(budget.heldBytes <= limit)
      }
      #expect(read == entries)
    }
    #expect(budget.heldBytes > 0)

    // An active reader keeps its value. The next read repopulates both
    // caches from storage, even after repeated pressure notifications.
    let other = KeptBlocks(budget: budget)
    let held = try table.entries(inBlock: 0, cache: other)
    let elapsed = ContinuousClock().measure {
      for _ in 0..<100 { budget.discardIdleBlocks() }
    }
    print("Releasing idle block caches", elapsed)
    #expect(budget.heldBytes == 0)
    #expect(try table.entries(inBlock: 0, cache: cache!) == held)
    #expect(budget.heldBytes > 0)

    // A block read once the budget is full is still kept: the table's file
    // can be gone and the block is still answered.
    let last = table.blockCount - 1
    let expected = try table.entries(inBlock: last, cache: cache!)
    try Data(count: Int(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! UInt64))
      .write(to: url)
    #expect(try table.entries(inBlock: last, cache: cache!) == expected)

    // A cache that goes away gives its share back.
    cache = nil
    #expect(budget.heldBytes == 0)
  }
}
