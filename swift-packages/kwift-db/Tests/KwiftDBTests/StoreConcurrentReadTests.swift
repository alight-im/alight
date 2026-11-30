import Foundation
import KwiftDB
import Testing

/// Database reads run from immutable snapshots while writes and compaction
/// continue. A scan that pins a table being compacted still reads that table's
/// bytes, and disjoint writer traffic does not alter the scan's rows.
@Suite("Store concurrent reads")
struct StoreConcurrentReadTests {
  @Test("concurrent scans and batched point reads survive compaction")
  func readsSurviveCompaction() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-concurrent-reads-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)

    // Rewrite one stable keyspace until it occupies enough memory tables to
    // compact. The readers below always expect this final version.
    for round in 0..<25 {
      var batch = WriteBatch()
      for row in 0..<4_000 {
        batch.put(Self.value(round: round, row: row), for: Self.key(row))
      }
      try await database.writeBatch(batch)
    }

    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<6 {
        group.addTask {
          for _ in 0..<12 {
            let rows = try await database.scanKeys(from: Self.key(1_000), to: Self.key(1_200))
            #expect(rows.count == 200)
            #expect(rows.first?.key == Self.key(1_000))
            #expect(rows.first?.value == Self.value(round: 24, row: 1_000))
            #expect(rows.last?.key == Self.key(1_199))

            let keys = (1_000..<1_050).map(Self.key)
            let values = try await database.readKeys(keys)
            #expect(values.count == keys.count)
            #expect(values.allSatisfy { $0 != nil })
          }
        }
      }
      group.addTask {
        // Disjoint writer traffic fills and compacts tables while the readers
        // hold snapshots. The key ranges eventually overlap inside deeper
        // compaction outputs, retiring the tables those snapshots pinned.
        for round in 0..<20 {
          var batch = WriteBatch()
          for row in 0..<4_000 {
            batch.put(Self.writerValue(round: round, row: row), for: Self.writerKey(row))
          }
          try await database.writeBatch(batch)
        }
      }
      try await group.waitForAll()
    }
    try await database.close()
  }

  private static func key(_ row: Int) -> [UInt8] {
    Array("r-\(String(format: "%05d", row))".utf8)
  }

  private static func writerKey(_ row: Int) -> [UInt8] {
    Array("w-\(String(format: "%05d", row))".utf8)
  }

  private static func value(round: Int, row: Int) -> [UInt8] {
    Array("seed-\(round)-\(row)-\(String(repeating: "s", count: 96))".utf8)
  }

  private static func writerValue(round: Int, row: Int) -> [UInt8] {
    Array("write-\(round)-\(row)-\(String(repeating: "w", count: 96))".utf8)
  }
}
