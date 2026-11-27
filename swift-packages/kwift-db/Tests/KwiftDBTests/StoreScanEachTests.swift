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

  /// Enough data to flush many tables and compact them into deeper
  /// levels, so the merge reads level-zero tables and chains of disjoint
  /// deeper tables at once; every range, stopped and resumed anywhere,
  /// still matches the materializing scan.
  @Test("Chunked scans over many levels match the materializing scan")
  func chunkedScansAcrossLevels() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-scan-levels-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try Store(directory: root)
    let padding = String(repeating: "p", count: 300)
    for round in 0..<12 {
      var batch = WriteBatch()
      // Each round touches every third key from a different offset, so
      // tables overlap in key range across rounds.
      for index in stride(from: round % 3, to: 30_000, by: 3) {
        let key = Self.key(index)
        if round > 6, index % 11 == 0 {
          batch.delete(key)
        } else {
          batch.put(Array("\(round)-\(index)-\(padding)".utf8), for: key)
        }
      }
      try await store.write(batch)
    }
    let expected = try await store.scan(from: [], to: [255])
    #expect(expected.count > 20_000)

    // Chunks of 777 pairs, each scan resuming after the last key taken.
    var chunked: [KeyValue] = []
    var start: [UInt8] = []
    while true {
      var taken: [KeyValue] = []
      try await store.scan(from: start, to: [255], visitingWhile: { pair in
        taken.append(pair)
        return taken.count < 777
      })
      chunked += taken
      guard taken.count == 777, let last = taken.last else { break }
      start = last.key + [0]
    }
    #expect(chunked == expected)

    // A narrow range in the middle seeks rather than reading from the start.
    let middle = try await store.scan(from: Self.key(12_345), to: Self.key(12_400))
    var streamed: [KeyValue] = []
    try await store.scanEach(from: Self.key(12_345), to: Self.key(12_400)) { streamed.append($0) }
    #expect(streamed == middle)
    try await store.close()
  }

  private static func key(_ index: Int) -> [UInt8] {
    Array("row-\(String(format: "%05d", index))".utf8)
  }
}
