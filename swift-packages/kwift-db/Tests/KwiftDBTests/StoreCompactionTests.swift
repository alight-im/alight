import Foundation
@testable import KwiftDB
import Testing

/// Compaction decides tombstone retention key by key: a deletion whose key
/// has no older version deeper down disappears, while one that still shadows
/// a deeper value remains until that value compacts away.
@Suite("Store compaction")
struct StoreCompactionTests {
  @Test("unshadowed tombstones drop and shadowed tombstones remain")
  func tombstonesDropKeyByKey() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-compaction-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let shadowArtifact = try SortedTable.write(
      entries: [Entry(key: Array("kept".utf8), sequence: DatabaseUInt(1), version: .put([1]))],
      level: 2,
      number: DatabaseUInt(1),
      at: root.appending(path: "1.table")
    )
    let inputArtifact = try SortedTable.write(
      entries: [
        Entry(key: Array("dropped".utf8), sequence: DatabaseUInt(2), version: .delete),
        Entry(key: Array("kept".utf8), sequence: DatabaseUInt(2), version: .delete),
      ],
      level: 0,
      number: DatabaseUInt(2),
      at: root.appending(path: "2.table")
    )

    let job = MaintenanceJob(
      work: .compact(inputs: [inputArtifact.record], shadowing: [shadowArtifact.record]),
      level: 1,
      numbers: [DatabaseUInt(3)],
      directory: root
    )
    let written = try job.run()
    #expect(written.count == 1)
    let output = try SortedTable.open(record: written[0].record, at: root.appending(path: "3.table"))
    let cache = KeptBlocks()
    let entries = try output.allEntries(cache: cache)
    #expect(entries == [Entry(key: Array("kept".utf8), sequence: DatabaseUInt(2), version: .delete)])
    try output.close()
  }

  @Test("overlapping inputs stream into the last reservation and preserve shadowed deletes")
  func compressedRanges() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ranges-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove test files: \(error)") }
    }
    func write(_ entries: [Entry], level: Int, number: UInt64) throws -> TableRecord {
      try SortedTable.write(entries: entries, level: level, number: DatabaseUInt(number),
        at: root.appending(path: "\(number).table")).record
    }
    let payload = [UInt8](repeating: 9, count: 8192)
    var inputs: [TableRecord] = []
    var shadows: [TableRecord] = []
    var updates: [Entry] = []
    var expected: [Entry] = []
    for group in 0..<32 {
      let rows = (0..<32).map { index in
        Entry(key: [UInt8(group), UInt8(index)], sequence: DatabaseUInt(1), version: .put(payload))
      }
      inputs.append(try write(rows, level: 1, number: UInt64(group + 1)))
      let deletion = Entry(key: rows[0].key, sequence: DatabaseUInt(2), version: .delete)
      updates.append(deletion)
      if group.isMultiple(of: 2) {
        shadows.append(try write([rows[0]], level: 2, number: UInt64(50 + group)))
        expected.append(deletion)
      }
      expected.append(contentsOf: rows.dropFirst())
    }
    inputs.append(try write(updates, level: 0, number: 90))
    let job = MaintenanceJob(work: .compact(inputs: inputs.reversed(), shadowing: shadows.reversed()),
      level: 1, numbers: [DatabaseUInt(100), DatabaseUInt(101)], directory: root, tableBytes: payload.count)
    let start = ContinuousClock.now
    let written = try job.run()
    print("Compacted \(inputs.count) tables in \(start.duration(to: .now))")
    var actual: [Entry] = []
    for result in written {
      let table = try SortedTable.open(record: result.record, at: Store.tableURL(root, number: result.record.number))
      defer { try? table.close() }
      actual += try table.allEntries(cache: KeptBlocks())
    }
    #expect(actual == expected)
  }
}
