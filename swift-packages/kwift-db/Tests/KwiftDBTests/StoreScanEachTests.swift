import Foundation
import KwiftDB
import Testing

/// The streaming scan yields exactly what the materializing scan returns:
/// every visible pair in key order, with overwrites shadowed and deletions
/// dropped, however many tables the entries spread across.
@Suite("Store streaming scan")
struct StoreScanEachTests {
  @Test("scanEach matches scan across flushed tables, overwrites and deletes")
  func streamingMatchesMaterialized() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-scaneach-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try Store(directory: root)
    // Write in rounds so maintenance-level flushes spread entries across
    // tables: later rounds overwrite and delete earlier keys.
    for round in 0..<60 {
      var batch = WriteBatch()
      for index in 0..<200 {
        let key = Self.key(index)
        if round % 3 == 2, index % 5 == 0 {
          batch.delete(key)
        } else {
          batch.put(Array("value-\(round)-\(index)-\(String(repeating: "x", count: index % 40))".utf8), for: key)
        }
      }
      try await store.write(batch)
    }

    let expected = try await store.scan(from: [], to: [255, 255, 255, 255])
    var streamed: [KeyValue] = []
    try await store.scanEach(from: [], to: [255, 255, 255, 255]) { pair in
      streamed.append(pair)
    }
    #expect(streamed.count == expected.count)
    #expect(streamed.map(\.key) == expected.map(\.key))
    #expect(streamed.map(\.value) == expected.map(\.value))

    // A middle range matches too.
    let start = Self.key(50), end = Self.key(150)
    let rangedExpected = try await store.scan(from: start, to: end)
    var ranged: [KeyValue] = []
    try await store.scanEach(from: start, to: end) { pair in ranged.append(pair) }
    #expect(ranged.map(\.key) == rangedExpected.map(\.key))
    #expect(ranged.map(\.value) == rangedExpected.map(\.value))
    try await store.close()
  }

  private static func key(_ index: Int) -> [UInt8] {
    Array("row-\(String(format: "%05d", index))".utf8)
  }
}
