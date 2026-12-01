import Foundation
import KwiftDB
import Testing

/// Paged collection scans read only their page and pick up exactly where the
/// previous page ended, so a listing never scans the rows after it.
@Suite("Document collection pages")
struct DocumentCollectionPageTests {
  @Test func pagesConcatenateToTheWholeCollectionInKeyOrder() async throws {
    let (database, root) = try Self.openDatabase()
    defer { Self.remove(root) }
    let collection = database.collection(named: "entries")
    try await Self.writeDocuments(20, into: collection)

    var paged: [DocumentEntry] = []
    var after: Value?
    while true {
      let page = try await collection.documents(upTo: 6, after: after)
      if page.isEmpty { break }
      paged.append(contentsOf: page)
      after = page.last?.key
    }
    let all = try await collection.allDocuments()

    #expect(paged == all)
    try await database.close()
  }

  @Test func afterKeyIsExclusive() async throws {
    let (database, root) = try Self.openDatabase()
    defer { Self.remove(root) }
    let collection = database.collection(named: "entries")
    try await Self.writeDocuments(4, into: collection)

    let first = try await collection.documents(upTo: 2)
    let rest = try await collection.documents(upTo: 10, after: first.last?.key)

    #expect(rest.map(\.key) == (2..<4).map { Self.key($0) })
    try await database.close()
  }

  @Test func pageAfterTheLastKeyIsEmpty() async throws {
    let (database, root) = try Self.openDatabase()
    defer { Self.remove(root) }
    let collection = database.collection(named: "entries")
    try await Self.writeDocuments(4, into: collection)

    let page = try await collection.documents(upTo: 5, after: Self.key(3))

    #expect(page.isEmpty)
    try await database.close()
  }

  @Test func pageSkipsKeysOutsideTheCollection() async throws {
    let (database, root) = try Self.openDatabase()
    defer { Self.remove(root) }
    let collection = database.collection(named: "entries")
    let other = database.collection(named: "entries-longer-name")
    try await Self.writeDocuments(3, into: collection)
    try await Self.writeDocuments(3, into: other)

    let page = try await collection.documents(upTo: 10)

    #expect(page.map(\.key) == (0..<3).map { Self.key($0) })
    try await database.close()
  }

  /// The page goes through the session's bounded scan. A session whose
  /// full-range scan always fails still answers the page, proving the
  /// collection does not read every document and truncate afterwards.
  @Test func pagesUseTheBoundedSessionScan() async throws {
    let (database, root) = try Self.openDatabase()
    defer { Self.remove(root) }
    try await Self.writeDocuments(20, into: database.collection(named: "entries"))
    let session = FullScanFailingSession(database: database)
    let collection = DocumentCollection(session: session, name: "entries")

    let page = try await collection.documents(upTo: 5)

    #expect(page.map(\.key) == (0..<5).map { Self.key($0) })
    try await database.close()
  }

  private static func key(_ row: Int) -> Value {
    .number(Number(Int64(row)))
  }

  private static func writeDocuments(_ count: Int, into collection: DocumentCollection) async throws {
    for row in 0..<count {
      try await collection.put(Document([
        DocumentField("id", key(row)),
      ]), for: key(row))
    }
  }

  private static func openDatabase() throws -> (Database, URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: "collection-pages-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (try Database(directory: root), root)
  }

  private static func remove(_ root: URL) {
    do { try FileManager.default.removeItem(at: root) }
    catch { Issue.record("could not remove \(root.path): \(error)") }
  }
}

/// A session that proves callers use its bounded scan: the unbounded scan is
/// unreachable by construction, while every other operation passes through to
/// a real database.
private actor FullScanFailingSession: DatabaseSession {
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
