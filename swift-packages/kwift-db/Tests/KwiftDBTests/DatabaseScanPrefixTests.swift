import Foundation
import KwiftDB
import Testing

/// Live bounded table pages go through the session's prefix scan. A session
/// whose full-range scan always fails still answers the page, proving the
/// table catalog does not read every row and truncate it afterwards.
@Suite("Live database prefix pages")
struct DatabaseScanPrefixTests {
  @Test func queryPageUsesTheBoundedSessionScan() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "database-scan-prefix-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let session = PrefixOnlySession(database: database)
    let catalog = TableCatalog(session: session)
    let table = try await Self.writeEntries(through: catalog)

    let page = try await catalog.queryPage(Query(
      table: table,
      orders: [Order(column: "id")],
      limit: 5
    ))

    #expect(page.compactMap { $0["id"] } == (0..<5).map { Value.number(Number(Int64($0))) })
    try await database.close()
  }

  @Test func limitedPrimaryQueryUsesTheBoundedSessionScan() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "database-query-prefix-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let catalog = TableCatalog(session: PrefixOnlySession(database: database))
    let table = try await Self.writeEntries(through: catalog)

    let rows = try await catalog.query(Query(table: table, limit: 5))

    #expect(rows.compactMap { $0["id"] } == (0..<5).map { Value.number(Number(Int64($0))) })
    try await database.close()
  }

  /// The common page shape — one equality-constrained primary-key prefix and
  /// ascending order on the next key column — follows the stored key order.
  /// Its limit can therefore bound the storage scan itself.
  @Test func limitedCompoundPrimaryQueryUsesTheBoundedSessionScan() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "database-compound-query-prefix-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let catalog = TableCatalog(session: PrefixOnlySession(database: database))
    let schema = try TableSchema(
      name: "tenantEntries",
      columns: [
        Column(name: "tenant", type: .text),
        Column(name: "id", type: .number),
      ],
      primaryKey: ["tenant", "id"]
    )
    let table = try await catalog.create(schema)
    for tenant in ["a", "z"] {
      for row in 0..<10 {
        try await catalog.insert(try Document([
          DocumentField("tenant", .text(tenant)),
          DocumentField("id", .number(Number(Int64(row)))),
        ]), into: table)
      }
    }

    let rows = try await catalog.query(Query(
      table: table,
      conditions: [.compare(Comparison(column: "tenant", relation: .equal, value: .text("a")))],
      orders: [Order(column: "id")],
      limit: 4
    ))

    #expect(rows.compactMap { $0["id"] } == (0..<4).map { Value.number(Number(Int64($0))) })
    try await database.close()
  }

  /// A secondary index already emits rows in indexed-column then primary-key
  /// order. When that is the query's ordering, a limit bounds the index scan;
  /// the indexed rows themselves are then read as one batch.
  @Test func limitedIndexOrderedQueryUsesTheBoundedSessionScan() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "database-index-query-prefix-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let catalog = TableCatalog(session: PrefixOnlySession(database: database))
    let schema = try TableSchema(
      name: "members",
      columns: [
        Column(name: "id", type: .number),
        Column(name: "group", type: .text),
        Column(name: "ordinal", type: .number),
      ],
      primaryKey: ["id"],
      indexes: [IndexSchema(name: "byGroup", columns: ["group", "ordinal"])]
    )
    let table = try await catalog.create(schema)
    for row in 0..<12 {
      try await catalog.insert(try Document([
        DocumentField("id", .number(Number(Int64(row)))),
        DocumentField("group", .text(row % 2 == 0 ? "even" : "odd")),
        DocumentField("ordinal", .number(Number(Int64(row)))),
      ]), into: table)
    }

    let rows = try await catalog.query(Query(
      table: table,
      conditions: [.compare(Comparison(column: "group", relation: .equal, value: .text("even")))],
      orders: [Order(column: "ordinal")],
      limit: 3
    ))

    #expect(rows.compactMap { $0["ordinal"] } == [0, 2, 4].map { Value.number(Number(Int64($0))) })
    try await database.close()
  }

  /// A limit must never discard candidates before a residual predicate has
  /// filtered them. The matching rows are deliberately after the first two
  /// primary-key candidates, so truncating the scan at the limit would answer
  /// an empty page instead of these rows.
  @Test func residualPredicateReadsBeyondInitialLimitedCandidates() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "database-residual-query-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let catalog = database.tables()
    let schema = try TableSchema(
      name: "filteredEntries",
      columns: [
        Column(name: "id", type: .number),
        Column(name: "payload", type: .text),
      ],
      primaryKey: ["id"]
    )
    let table = try await catalog.create(schema)
    for row in 1...20 {
      try await catalog.insert(try Document([
        DocumentField("id", .number(Number(Int64(row)))),
        DocumentField("payload", .text(row >= 18 ? "wanted" : "other")),
      ]), into: table)
    }

    let rows = try await catalog.query(Query(
      table: table,
      conditions: [
        .compare(Comparison(column: "id", relation: .greater, value: .number(Number(Int64(0))))),
        .compare(Comparison(column: "payload", relation: .equal, value: .text("wanted"))),
      ],
      orders: [Order(column: "id")],
      limit: 2
    ))

    #expect(rows.compactMap { $0["id"] } == [18, 19].map { Value.number(Number(Int64($0))) })
    try await database.close()
  }

  /// A recorded run keeps invalidation to the page it actually read. When the
  /// catalog falls back to a whole-range scan, rows after the page are inside
  /// the recorded range and every later write to them invalidates the query.
  @Test func recordedQueryPageRecordsOnlyTheRowsItRead() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "database-recorded-prefix-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let table = try await Self.writeEntries(through: database.tables())

    let result = try await database.runRecorded(readOnly: true) { run in
      try await run.tables().queryPage(Query(
        table: table,
        orders: [Order(column: "id")],
        limit: 5
      ))
    }
    guard case .success(_) = result.outcome else {
      Issue.record("queryPage failed: \(result.outcome.failureText ?? "unknown error")")
      return
    }
    let stored = try await database.scanKeys(from: [], to: [255])
    let rowKeys = stored.compactMap { item -> [UInt8]? in
      guard let value = try? ValueCodec.decode(Data(item.value)),
            case .document(let row) = value,
            row.count == 1, row["id"] != nil else { return nil }
      return item.key
    }
    let rowsInsideWidestRange = result.ranges.map { range in
      rowKeys.filter { key in
        !key.lexicographicallyPrecedes(range.start) && key.lexicographicallyPrecedes(range.end)
      }.count
    }.max() ?? 0

    #expect(rowsInsideWidestRange == 5)
    try await database.close()
  }

  private static func writeEntries(through catalog: TableCatalog) async throws -> Table {
    let schema = try TableSchema(
      name: "entries",
      columns: [Column(name: "id", type: .number)],
      primaryKey: ["id"]
    )
    let table = try await catalog.create(schema)
    for row in 0..<20 {
      try await catalog.insert(try Document([
        DocumentField("id", .number(Number(Int64(row)))),
      ]), into: table)
    }
    return table
  }
}

/// A session that proves callers use its bounded scan: the unbounded scan is
/// unreachable by construction, while every other operation passes through to
/// a real database.
private actor PrefixOnlySession: DatabaseSession {
  private enum Failure: Error {
    case fullScan
  }

  private let database: Database

  init(database: Database) {
    self.database = database
  }

  func readKey(_ key: [UInt8]) async throws -> [UInt8]? {
    try await database.readKey(key)
  }

  func scanKeys(from start: [UInt8], to end: [UInt8]) async throws -> [KeyValue] {
    throw Failure.fullScan
  }

  func scanPrefix(from start: [UInt8], to end: [UInt8], count: Int) async throws -> [KeyValue] {
    try await database.scanPrefix(from: start, to: end, count: count)
  }

  func writeBatch(_ batch: WriteBatch) async throws {
    try await database.writeBatch(batch)
  }
}
