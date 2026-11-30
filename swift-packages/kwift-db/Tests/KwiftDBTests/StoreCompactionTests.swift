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
}
