import Foundation
import KwiftDB
import Testing

/// A recorded prefix scan reads only enough committed rows to overlay the
/// run's pending writes, then answers those writes in key order.
@Suite("Recorded-run prefix scans")
struct RecordedRunScanPrefixTests {
  @Test("pending inserts and deletes overlay a bounded committed page")
  func pendingWritesOverlayPrefix() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "scan-prefix-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    var batch = WriteBatch()
    for row in 0..<100 { batch.put([UInt8](repeating: 1, count: 8), for: Self.key(row)) }
    try await database.writeBatch(batch)

    let result = try await database.runRecorded { run in
      try await run.delete(Self.key(0))
      try await run.put([2], for: Array("j999".utf8))
      return try await run.scanPrefix(from: [], to: [255], count: 10)
    }
    guard case .success(let page) = result.outcome else {
      Issue.record("scanPrefix failed: \(result.outcome.failureText ?? "unknown error")")
      return
    }
    #expect(page.count == 10)
    #expect(page.map(\.key).first == Array("j999".utf8))
    #expect(page.map(\.key)[1] == Self.key(1))
    #expect(page.map(\.key).last == Self.key(9))
    #expect(page.first?.value == [2])
    try await database.close()
  }

  private static func key(_ row: Int) -> [UInt8] {
    Array("k\(String(format: "%03d", row))".utf8)
  }

}
