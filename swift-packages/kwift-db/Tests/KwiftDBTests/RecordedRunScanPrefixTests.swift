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

  @Test("interspersed pending writes merge in key order")
  func interspersedPendingWritesMergeInOrder() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "scan-prefix-merge-\(UUID().uuidString)")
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
      try await run.put([2], for: Array("a999".utf8))
      try await run.delete(Self.key(1))
      try await run.put([3], for: Self.key(2))
      try await run.put([4], for: Array("z999".utf8))
      return try await run.scanPrefix(from: [], to: [255], count: 5)
    }
    guard case .success(let page) = result.outcome else {
      Issue.record("scanPrefix failed: \(result.outcome.failureText ?? "unknown error")")
      return
    }
    #expect(page == [
      KeyValue(key: Array("a999".utf8), value: [2]),
      KeyValue(key: Self.key(0), value: [UInt8](repeating: 1, count: 8)),
      KeyValue(key: Self.key(2), value: [3]),
      KeyValue(key: Self.key(3), value: [UInt8](repeating: 1, count: 8)),
      KeyValue(key: Self.key(4), value: [UInt8](repeating: 1, count: 8)),
    ])
    try await database.close()
  }

  @Test("a page stays fast when many pending writes sort after it")
  func farPendingWritesDoNotExpandPrefixScan() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "scan-prefix-latency-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    var batch = WriteBatch()
    let value = [UInt8](repeating: 1, count: 512)
    for row in 0..<20_000 { batch.put(value, for: Self.key(row)) }
    try await database.writeBatch(batch)

    let result = try await database.runRecorded { run in
      for row in 0..<20_000 {
        try await run.put(value, for: Array("z\(String(format: "%05d", row))".utf8))
      }
      let clock = ContinuousClock()
      var slowest = Duration.zero
      for _ in 0..<10 {
        let started = clock.now
        let page = try await run.scanPrefix(from: [], to: [255], count: 10)
        slowest = max(slowest, clock.now - started)
        if page.count != 10 { throw KwiftDBError.table("prefix page is short") }
      }
      return slowest
    }
    guard case .success(let slowest) = result.outcome else {
      Issue.record("scanPrefix failed: \(result.outcome.failureText ?? "unknown error")")
      return
    }
    print("recorded prefix scan latency with far pending writes: slowest \(slowest)")
    #expect(slowest < .milliseconds(20), "slowest scan took \(slowest)")
    try await database.close()
  }

  private static func key(_ row: Int) -> [UInt8] {
    Array("k\(String(format: "%03d", row))".utf8)
  }

}
