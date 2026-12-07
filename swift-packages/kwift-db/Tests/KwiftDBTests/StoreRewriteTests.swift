import Foundation
@testable import KwiftDB
import Testing

/// Bulk rewrites replace every table at once with the merged, rewritten
/// keyspace, or, when anything fails, leave the store exactly as it was.
@Suite("Store bulk rewrite")
struct StoreRewriteTests {
  /// Moves every `a/` key to `b/` with the same suffix, keeps the rest, and
  /// keeps an existing `b/` key only where nothing lands on it.
  struct PrefixMove: StoreRewriter {
    let streamCount = 2
    var failAtFinish = false
    var reverse = false

    mutating func map(_ pair: KeyValue, inStream stream: Int) throws -> KeyValue? {
      if stream == 0 { return pair }
      guard pair.key.first == UInt8(ascii: "a") else { return nil }
      var key = pair.key
      key[0] = UInt8(ascii: "b")
      if reverse { key = [UInt8(ascii: "b"), 255 - pair.key[1]] }
      return KeyValue(key: key, value: pair.value)
    }

    mutating func store(_ key: [UInt8], candidates: [RewriteCandidate]) throws -> [UInt8]? {
      if let moved = candidates.first(where: { $0.stream == 1 }) { return moved.value }
      return key.first == UInt8(ascii: "a") ? nil : candidates[0].value
    }

    func finish() throws {
      if failAtFinish { throw KwiftDBError.table("refused at finish") }
    }
  }

  private func withStore(_ body: (Store, URL) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-rewrite-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try Store(directory: root)
    try await body(store, root)
  }

  /// Several megabytes over many tables and levels, the last round left in
  /// the memory table, with overwrites and deletions.
  private func fill(_ store: Store) async throws {
    let padding = String(repeating: "v", count: 200)
    for round in 0..<6 {
      var batch = WriteBatch()
      for index in stride(from: round % 2, to: 20_000, by: 2) {
        let prefix = index % 4 < 2 ? "a" : "c"
        let key = Array(prefix.utf8) + Array(String(format: "%06d", index).utf8)
        if round == 5, index % 7 == 0 { batch.delete(key) } else { batch.put(Array("\(round)\(padding)".utf8), for: key) }
      }
      try await store.write(batch)
    }
    var extra = WriteBatch()
    extra.put([9], for: Array("b000001".utf8))
    extra.put([9], for: Array("d".utf8))
    try await store.write(extra)
  }

  private func tableFiles(_ root: URL) throws -> Set<String> {
    Set(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".table") })
  }

  @Test("A rewrite moves and keeps exactly what the rewriter says, at one level, durably")
  func rewritesAndInstalls() async throws {
    try await withStore { store, root in
      try await fill(store)
      let before = try await store.scan(from: [], to: [255])
      let versionBefore = try await store.version()
      var expected: [[UInt8]: [UInt8]] = [:]
      // Kept keys first, then moved ones: a move takes the key it lands on.
      for pair in before where pair.key.first != UInt8(ascii: "a") { expected[pair.key] = pair.value }
      for pair in before where pair.key.first == UInt8(ascii: "a") {
        expected[[UInt8(ascii: "b")] + pair.key.dropFirst()] = pair.value
      }
      let (_, summary) = try await store.rewrite(
        [KeyRange(start: Array("a".utf8), end: Array("c".utf8))], with: PrefixMove())
      let after = try await store.scan(from: [], to: [255])
      #expect(Dictionary(uniqueKeysWithValues: after.map { ($0.key, $0.value) }) == expected)
      #expect(summary.pairs == after.count)
      #expect(try await store.version() != versionBefore)
      #expect(try tableFiles(root).count == summary.tables)
      try await store.close()

      let reopened = try Store(directory: root)
      #expect(try await reopened.scan(from: [], to: [255]) == after)
      try await reopened.verify()
      var batch = WriteBatch()
      batch.put([1], for: Array("a000000".utf8))
      try await reopened.write(batch)
      #expect(try await reopened.get(Array("a000000".utf8)) == [1])
      try await reopened.close()
    }
  }

  @Test("A rewriter that refuses at the end leaves the store and its files as they were")
  func refusalLeavesTheStore() async throws {
    try await withStore { store, root in
      try await fill(store)
      let before = try await store.scan(from: [], to: [255])
      var rewriter = PrefixMove()
      rewriter.failAtFinish = true
      await #expect(throws: KwiftDBError.self) {
        _ = try await store.rewrite([KeyRange(start: Array("a".utf8), end: Array("c".utf8))], with: rewriter)
      }
      // Background upkeep resumed after the rewrite; let its job finish so
      // the files compared are the rewrite's alone.
      await store.stopAutomaticUpkeep()
      let files = try tableFiles(root)
      #expect(try await store.scan(from: [], to: [255]) == before)
      try await store.close()
      let reopened = try Store(directory: root)
      #expect(try await reopened.scan(from: [], to: [255]) == before)
      #expect(try tableFiles(root) == files)
      try await reopened.close()
    }
  }

  @Test("A stream whose keys do not ascend stops the rewrite")
  func descendingStreamIsRefused() async throws {
    try await withStore { store, _ in
      try await fill(store)
      let before = try await store.scan(from: [], to: [255])
      var rewriter = PrefixMove()
      rewriter.reverse = true
      await #expect(throws: KwiftDBError.self) {
        _ = try await store.rewrite([KeyRange(start: Array("a".utf8), end: Array("c".utf8))], with: rewriter)
      }
      #expect(try await store.scan(from: [], to: [255]) == before)
      var batch = WriteBatch()
      batch.put([2], for: Array("z".utf8))
      try await store.write(batch)
      try await store.close()
    }
  }

  @Test("A survey makes the rewrite's decisions, sees unflushed writes, and writes nothing")
  func surveyWritesNothing() async throws {
    try await withStore { store, root in
      try await fill(store)
      // Background upkeep finishes its job and stops, so only the survey
      // could change a file.
      await store.stopAutomaticUpkeep()
      let files = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
      let manifest = try Data(contentsOf: root.appending(path: "MANIFEST"))
      let version = try await store.version()
      let ranges = [KeyRange(start: Array("a".utf8), end: Array("c".utf8))]
      let (_, survey) = try await store.surveyRewrite(ranges, with: PrefixMove())
      #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == files)
      #expect(try Data(contentsOf: root.appending(path: "MANIFEST")) == manifest)
      #expect(try await store.version() == version)

      let (_, rewrite) = try await store.rewrite(ranges, with: PrefixMove())
      #expect(survey.pairs == rewrite.pairs)
      try await store.close()
    }
  }
}
