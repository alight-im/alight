import Foundation
import KwiftDB
import Testing

/// Secondary-index scans produce row keys in index order. The catalog reads
/// that candidate page through the session's batched point read rather than
/// paying one storage round trip for every row.
@Suite("Table candidate batch reads")
struct TableCatalogBatchReadTests {
  @Test func secondaryIndexCandidatesAreReadAsOneBatch() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "table-batch-read-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let probe = BatchProbeSession(database: database)
    let catalog = TableCatalog(session: probe)
    let schema = try TableSchema(
      name: "members",
      columns: [
        Column(name: "id", type: .number),
        Column(name: "group", type: .text),
      ],
      primaryKey: ["id"],
      indexes: [IndexSchema(name: "byGroup", columns: ["group"])]
    )
    let table = try await catalog.create(schema)
    for row in 0..<12 {
      try await catalog.insert(try Document([
        DocumentField("id", .number(Number(Int64(row)))),
        DocumentField("group", .text(row % 2 == 0 ? "even" : "odd")),
      ]), into: table)
    }

    await probe.resetCounts()
    let rows = try await catalog.query(Query(
      table: table,
      conditions: [.compare(Comparison(column: "group", relation: .equal, value: .text("even")))]
    ))

    #expect(rows.count == 6)
    let pointReads = await probe.rowPointReads
    let batchReads = await probe.rowBatchReads
    #expect(pointReads == 0)
    #expect(batchReads == 1)
    try await database.close()
  }

  /// A recorded run's batch read is part of its projected state: held puts
  /// and deletes shadow the one committed snapshot, in the caller's key order.
  @Test func recordedBatchPointReadsOverlayHeldWrites() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "recorded-batch-read-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    var committed = WriteBatch()
    committed.put([1], for: [1])
    committed.put([2], for: [2])
    try await database.writeBatch(committed)

    let result = try await database.runRecorded(commitWrites: false) { run in
      var held = WriteBatch()
      held.delete([1])
      held.put([4], for: [2])
      try await run.writeBatch(held)
      return try await run.readKeys([[2], [1], [3]])
    }
    guard case .success(let values) = result.outcome else {
      Issue.record("recorded batch read failed: \(result.outcome.failureText ?? "unknown error")")
      return
    }

    let expected: [[UInt8]?] = [[4], nil, nil]
    #expect(values == expected)
    try await database.close()
  }
}

/// Counts point reads of table-row keys while delegating storage to a real
/// database. Row keys start with the encoded text component `t`; catalog keys
/// start with `c` and index keys with `i`, so query bookkeeping is not counted.
private actor BatchProbeSession: DatabaseSession {
  private let database: Database
  private(set) var rowPointReads = 0
  private(set) var rowBatchReads = 0

  init(database: Database) {
    self.database = database
  }

  func resetCounts() {
    rowPointReads = 0
    rowBatchReads = 0
  }

  func readKey(_ key: [UInt8]) async throws -> [UInt8]? {
    if Self.isRowKey(key) { rowPointReads += 1 }
    return try await database.readKey(key)
  }

  func readKeys(_ keys: [[UInt8]]) async throws -> [[UInt8]?] {
    if keys.contains(where: Self.isRowKey) { rowBatchReads += 1 }
    return try await database.readKeys(keys)
  }

  func scanKeys(from start: [UInt8], to end: [UInt8]) async throws -> [KeyValue] {
    try await database.scanKeys(from: start, to: end)
  }

  func writeBatch(_ batch: WriteBatch) async throws {
    try await database.writeBatch(batch)
  }

  private static let rowPrefix = (try? KeyEncoder.encodeTuple([.text("t")])) ?? []

  private static func isRowKey(_ key: [UInt8]) -> Bool {
    !rowPrefix.isEmpty && key.count > rowPrefix.count && key.starts(with: rowPrefix)
  }
}
