import Foundation
import Testing

@testable import KwiftDB

/// A store reports the memory its open tables hold (filters and indexes),
/// which grows with what it has written out and is gone once it holds no
/// tables.
@Suite("Store memory use")
struct StoreMemoryUseTests {
  @Test func openTablesReportTheirFiltersAndIndexes() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-memory-use-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("cleanup: \(error)") }
    }
    let store = try Store(directory: root)
    let empty = await store.memoryUse()
    #expect(empty.openTables == 0)
    #expect(empty.tableIndexBytes == 0)

    func writeAndFlush(_ round: Int) async throws {
      for number in 0..<20 {
        var batch = WriteBatch()
        for row in 0..<100 {
          batch.put([UInt8](repeating: 7, count: 500), for: Array("k-\(round)-\(number)-\(row)".utf8))
        }
        try await store.write(batch)
      }
      try await store.flushMemory()
    }
    try await writeAndFlush(0)
    let one = await store.memoryUse()
    #expect(one.openTables > 0)
    #expect(one.tableIndexBytes > 0)
    try await writeAndFlush(1)
    let two = await store.memoryUse()
    #expect(two.tableIndexBytes > one.tableIndexBytes)
    try await store.close()
  }
}
