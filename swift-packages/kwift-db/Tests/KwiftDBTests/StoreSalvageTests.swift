import Foundation
import KwiftDB
import Testing

/// A table with an unreadable part is found, and salvaging it keeps every
/// readable entry and the damaged file.
@Suite("Store salvage")
struct StoreSalvageTests {
  /// A closed database with flushed tables, and its first table's name.
  private static func makeDatabase(at root: URL) async throws -> String {
    let database = try Database(directory: root)
    for round in 0..<40 {
      var batch = WriteBatch()
      for index in 0..<400 {
        batch.put(Array("round-\(round)-\(String(repeating: "z", count: 600))".utf8), for: Array("key-\(String(format: "%04d", index))".utf8))
      }
      try await database.writeBatch(batch)
    }
    try await database.close()
    return try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".table") }.sorted().first)
  }

  private static func flip(byteAt offset: Int, in url: URL) throws {
    var bytes = try Data(contentsOf: url)
    bytes[offset] ^= 0xFF
    try bytes.write(to: url)
  }

  private static func remove(_ root: URL) {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
  }

  @Test("a corrupt data block is reported, then salvaged so the database reads cleanly")
  func salvageCorruptDataBlock() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "salvage-\(UUID().uuidString)")
    defer { Self.remove(root) }
    let tableName = try await Self.makeDatabase(at: root)
    let number = String(tableName.dropLast(".table".count))
    try Self.flip(byteAt: 64, in: root.appending(path: tableName))  // inside the first data block

    let found = try Store.damagedTables(in: root)
    #expect(found.map(\.number) == [number])
    #expect(found.first?.lost.map(\.block) == [0])
    #expect(found.first?.filterFailure == nil)

    let checkpoint = root.appending(path: "checkpoint")
    try Store.checkpoint(closedDirectory: root, into: checkpoint)
    let salvaged = try Store.salvageTable(number: number, in: root)
    #expect(salvaged.lost.count == 1)
    #expect(try Store.damagedTables(in: root).isEmpty)
    #expect(FileManager.default.fileExists(atPath: root.appending(path: "\(tableName).corrupt").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: tableName).path))

    let reopened = try Database(directory: root)
    try await reopened.verify()
    #expect(try await reopened.readKey(Array("key-0399".utf8)) != nil)
    try await reopened.close()
    // The checkpoint still holds the damaged table, for comparison.
    #expect(try Store.damagedTables(in: checkpoint).map(\.number) == [number])
  }

  @Test("a corrupt filter block is salvaged with nothing lost")
  func salvageCorruptFilter() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "salvage-\(UUID().uuidString)")
    defer { Self.remove(root) }
    let tableName = try await Self.makeDatabase(at: root)
    let number = String(tableName.dropLast(".table".count))
    let tableURL = root.appending(path: tableName)

    let before = try Database(directory: root)
    let expected = try await before.scanKeys(from: [], to: [255])
    try await before.close()

    // The footer's first field is the filter block's offset.
    let bytes = try Data(contentsOf: tableURL)
    let footer = bytes.suffix(24)
    let filterOffset = footer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
    try Self.flip(byteAt: filterOffset + 2, in: tableURL)
    // The database still opens: the table is read without its filter.
    let opened = try Database(directory: root)
    #expect(await opened.knownDamage().map(\.kind) == [.filter])
    try await opened.close()

    let found = try Store.damagedTables(in: root)
    #expect(found.map(\.number) == [number])
    #expect(found.first?.filterFailure != nil)
    #expect(found.first?.lost.isEmpty == true)

    let salvaged = try Store.salvageTable(number: number, in: root)
    #expect(salvaged.lost.isEmpty)
    let after = try Database(directory: root)
    try await after.verify()
    let restored = try await after.scanKeys(from: [], to: [255])
    #expect(restored.map(\.key) == expected.map(\.key))
    #expect(restored.map(\.value) == expected.map(\.value))
    try await after.close()
  }

  @Test("a zeroed run through the last data blocks, filter and index is salvaged by walking the file")
  func salvageZeroedTail() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "salvage-\(UUID().uuidString)")
    defer { Self.remove(root) }
    let tableName = try await Self.makeDatabase(at: root)
    let number = String(tableName.dropLast(".table".count))
    let tableURL = root.appending(path: tableName)
    let before = try Database(directory: root)
    let firstValue = try await before.readKey(Array("key-0000".utf8))
    try await before.close()

    // What a crash leaves when pages were never written: zeros from inside
    // the data blocks through the filter and most of the index.
    var bytes = try Data(contentsOf: tableURL)
    let footer = Array(bytes.suffix(24))
    func field(_ index: Int) -> Int { footer[index * 4..<index * 4 + 4].reduce(0) { $0 << 8 | Int($1) } }
    let filterOffset = field(0), indexOffset = field(2), indexLength = field(3)
    let zeroStart = filterOffset - min(filterOffset / 3, 40_000)
    let zeroEnd = indexOffset + indexLength - min(indexLength / 4, 200)
    bytes.replaceSubrange(zeroStart..<zeroEnd, with: Data(count: zeroEnd - zeroStart))
    try bytes.write(to: tableURL)
    // The database still opens, with the table unavailable until salvaged.
    let opened = try Database(directory: root)
    #expect(await opened.knownDamage().map(\.kind) == [.unavailable])
    try await opened.close()

    let found = try #require(try Store.damagedTables(in: root).first)
    #expect(found.number == number)
    #expect(found.indexFailure != nil)
    #expect(found.lost.count == 1)

    let salvaged = try Store.salvageTable(number: number, in: root)
    #expect(salvaged == found)
    #expect(try Store.damagedTables(in: root).isEmpty)
    let after = try Database(directory: root)
    try await after.verify()
    #expect(try await after.readKey(Array("key-0000".utf8)) == firstValue)
    try await after.close()
  }

  @Test("salvaging an intact table is refused")
  func intactTableRefused() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "salvage-\(UUID().uuidString)")
    defer { Self.remove(root) }
    let tableName = try await Self.makeDatabase(at: root)
    #expect(throws: KwiftDBError.self) {
      _ = try Store.salvageTable(number: String(tableName.dropLast(".table".count)), in: root)
    }
  }

  @Test("inspect a closed production-size checkpoint", .enabled(if: ProcessInfo.processInfo.environment["KWIFTDB_INSPECTION_BENCHMARK_CHECKPOINT"] != nil))
  func inspectProductionSizeCheckpoint() throws {
    let path = try #require(ProcessInfo.processInfo.environment["KWIFTDB_INSPECTION_BENCHMARK_CHECKPOINT"])
    let checkpoint = URL(fileURLWithPath: path, isDirectory: true)
    let clock = ContinuousClock()
    let started = clock.now
    let damaged = try Store.damagedTables(in: checkpoint)
    print("Closed checkpoint inspection took \(started.duration(to: clock.now))")
    #expect(damaged.isEmpty)
  }
}
