import Foundation
import KwiftDB
import Testing

/// A damaged table never stops the database opening: a bad filter costs
/// nothing, an unreadable table fails only the reads that reach it, and the
/// scrub finds bad data blocks before a read does.
@Suite("Storage damage containment")
struct StorageDamageContainmentTests {
  /// A closed database whose `a-` keys are flushed to tables and whose `z-`
  /// key lives only in the log; returns its first table's file name.
  private static func makeDatabase(at root: URL) async throws -> String {
    let database = try Database(directory: root)
    for round in 0..<40 {
      var batch = WriteBatch()
      for index in 0..<400 {
        batch.put(Array("round-\(round)-\(String(repeating: "q", count: 600))".utf8), for: Array("a-\(String(format: "%04d", index))".utf8))
      }
      try await database.writeBatch(batch)
    }
    var last = WriteBatch()
    last.put(Array("only-in-the-log".utf8), for: Array("z-1".utf8))
    try await database.writeBatch(last)
    try await database.close()
    return try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".table") }.sorted().first)
  }

  private static func footerField(_ index: Int, of bytes: Data) -> Int {
    Array(bytes.suffix(24))[index * 4..<index * 4 + 4].reduce(0) { $0 << 8 | Int($1) }
  }

  private static func remove(_ root: URL) {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
  }

  @Test("an unreadable filter is reported and every key still reads")
  func badFilterOpens() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "containment-\(UUID().uuidString)")
    defer { Self.remove(root) }
    let tableName = try await Self.makeDatabase(at: root)
    let before = try Database(directory: root)
    let expected = try await before.scanKeys(from: [], to: [255])
    try await before.close()

    let url = root.appending(path: tableName)
    var bytes = try Data(contentsOf: url)
    bytes[Self.footerField(0, of: bytes) + 2] ^= 0xFF
    try bytes.write(to: url)

    let database = try Database(directory: root)
    let damage = await database.knownDamage()
    #expect(damage.map(\.kind) == [.filter])
    var events = await database.storageEvents().makeAsyncIterator()
    #expect(await events.next() == .damage(try #require(damage.first)))
    let read = try await database.scanKeys(from: [], to: [255])
    #expect(read.map(\.key) == expected.map(\.key))
    try await database.close()
  }

  @Test("an unreadable index fails only the reads that reach the table")
  func unreadableTableIsContained() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "containment-\(UUID().uuidString)")
    defer { Self.remove(root) }
    let tableName = try await Self.makeDatabase(at: root)
    let url = root.appending(path: tableName)
    var bytes = try Data(contentsOf: url)
    let indexOffset = Self.footerField(2, of: bytes)
    bytes.replaceSubrange(indexOffset..<indexOffset + 64, with: Data(count: 64))
    try bytes.write(to: url)

    let database = try Database(directory: root)
    #expect(await database.knownDamage().map(\.kind) == [.unavailable])
    #expect(try await database.readKey(Array("z-1".utf8)) == Array("only-in-the-log".utf8))
    await #expect(throws: KwiftDBError.self) {
      _ = try await database.scanKeys(from: Array("a-".utf8), to: Array("a.".utf8))
    }
    // Writes go on.
    var batch = WriteBatch()
    batch.put(Array("still writing".utf8), for: Array("z-2".utf8))
    try await database.writeBatch(batch)
    try await database.close()
  }

  @Test("the scrub finds a bad data block before any read does")
  func scrubFindsBadBlock() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "containment-\(UUID().uuidString)")
    defer { Self.remove(root) }
    let tableName = try await Self.makeDatabase(at: root)
    let url = root.appending(path: tableName)
    var bytes = try Data(contentsOf: url)
    bytes[64] ^= 0xFF
    try bytes.write(to: url)

    let database = try Database(directory: root)
    #expect(await database.knownDamage().isEmpty)
    var found: [StorageDamage] = []
    for _ in 0..<1_000 {
      let step = try await database.scrubNext()
      if let damage = step.damage { found.append(damage) }
      if step.passFinished { break }
    }
    #expect(found.map(\.table) == [String(tableName.dropLast(".table".count))])
    #expect(found.map(\.kind) == [.blocks])
    #expect(await database.knownDamage().count == 1)
    try await database.close()
  }
}
