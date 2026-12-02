import Foundation
@testable import KwiftDB
import Testing

/// Scans use their own decoded-block cache, so even a deliberately colliding
/// streaming read cannot push out the block a point read just kept hot.
@Suite("Store scan cache")
struct StoreScanCacheTests {
  @Test("a scan does not evict blocks point reads kept")
  func scanDoesNotEvictPointReadBlocks() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-scan-cache-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try Store(directory: root)

    // Give the artificial tables a real committed sequence to sit at.
    var batch = WriteBatch()
    batch.put([1], for: Array("unrelated".utf8))
    try await store.write(batch)

    let pointKey = Array("point".utf8)
    let pointValue = Array("point-value".utf8)
    let pointURL = root.appending(path: "10.table")
    let scanURL = root.appending(path: "43.table")
    let sequence = DatabaseUInt(1)
    let pointArtifact = try SortedTable.write(
      entries: [Entry(key: pointKey, sequence: sequence, version: .put(pointValue))],
      level: 0,
      number: DatabaseUInt(10),
      at: pointURL
    )
    let scanEntries = (0...35).map { block in
      Entry(
        key: Array("scan-\(String(format: "%02d", block))".utf8),
        sequence: sequence,
        version: .put([UInt8](repeating: UInt8(block), count: Tuning.blockBytes))
      )
    }
    let scanArtifact = try SortedTable.write(
      entries: scanEntries,
      level: 0,
      number: DatabaseUInt(43),
      at: scanURL
    )
    let pointTable = try SortedTable.open(record: pointArtifact.record, at: pointURL)
    let scanTable = try SortedTable.open(record: scanArtifact.record, at: scanURL)
    #expect(scanTable.blockCount == 36)
    await store.installTablesForScanCacheTest([pointTable, scanTable])

    #expect(try await store.get(pointKey) == pointValue)

    // Block 0 of table 10 and block 35 of table 43 both map to slot 610 of
    // the direct-mapped point-read cache. Reading exactly the second block
    // therefore proves whether the scan shares the point-read cache: if it
    // does, the point block is gone after this one-block scan.
    let scanKey = Array("scan-35".utf8)
    let scanned = try await store.scan(from: scanKey, to: scanKey + [0])
    #expect(scanned.count == 1)
    #expect(scanned.first?.key == scanKey)

    let original = try Data(contentsOf: pointURL).prefix(64)
    let corrupted = Data(original.map { $0 ^ 0xff })
    let corruption = try FileHandle(forUpdating: pointURL)
    try corruption.write(contentsOf: corrupted)
    try corruption.close()

    // A correct hit in the isolated point cache answers without touching the
    // damaged file. If the scan evicted the block, this read reaches the file
    // again and fails its checksum instead.
    #expect(try await store.get(pointKey) == pointValue)
    try await store.close()
  }
}

private extension Store {
  /// Installs fixture tables for this cache test; the normal path reaches
  /// them through the manifest, which these table-level fixtures do not use.
  func installTablesForScanCacheTest(_ installed: [SortedTable]) {
    tables = installed
  }
}
