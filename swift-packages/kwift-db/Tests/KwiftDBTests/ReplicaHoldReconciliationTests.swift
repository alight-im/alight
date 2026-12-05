import Foundation
import KwiftDB
import Testing

/// A hold restates its whole range by merging the server's ordered rows with
/// the replica's stored rows: equal rows stay untouched, differing rows are
/// replaced and rows missing on either side are written or deleted.
@Suite("Replica hold reconciliation")
struct ReplicaHoldReconciliationTests {
  @Test("a restated hold converges interleaved equal, changed, new and stale rows")
  func restatedHoldConvergesRows() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "replica-hold-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let serverDirectory = root.appending(path: "server")
    let replicaDirectory = root.appending(path: "replica")

    let serverSeed = try Database(directory: serverDirectory)
    try await Self.put("server-a", for: "a", in: serverSeed)
    try await Self.put("server-c", for: "c", in: serverSeed)
    try await Self.put("server-d", for: "d", in: serverSeed)
    try await serverSeed.close()

    let replicaSeed = try Database(directory: replicaDirectory)
    try await Self.put("server-a", for: "a", in: replicaSeed)
    try await Self.put("local-only-b", for: "b", in: replicaSeed)
    try await Self.put("stale-c", for: "c", in: replicaSeed)
    try await replicaSeed.close()

    let functions = try Self.noteFunctions()
    let server = SyncServer(database: try Database(directory: serverDirectory), functions: functions) { _ in .text("owner") }
    let replica = try Replica(directory: replicaDirectory, functions: functions)
    let messages = try await replica.connect(credentials: .null)
    guard case .hello(let client, let credentials)? = messages.first,
          case .accepted(let connection, let welcome) = await server.connect(client: client, credentials: credentials)
    else { Issue.record("not accepted"); return }
    _ = try await replica.receive(welcome)

    let query = try await replica.subscribe(name: "notes", arguments: .null)
    for message in await replica.takeOutgoing() {
      for reply in try await server.receive(message, from: connection) {
        _ = try await replica.receive(reply)
      }
    }

    #expect(await replica.isReady(query))
    #expect(await replica.value(of: query) == .list([.text("server-a"), .text("server-c"), .text("server-d")]))
    try await replica.close()
  }

  @Test("unordered hold pairs reconcile order-independently")
  func unorderedHoldPairsReconcile() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "replica-hold-unordered-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let replicaDirectory = root.appending(path: "replica")

    let replicaSeed = try Database(directory: replicaDirectory)
    try await Self.put("stale-a", for: "a", in: replicaSeed)
    try await Self.put("server-b", for: "b", in: replicaSeed)
    try await Self.put("local-only-x", for: "x", in: replicaSeed)
    try await replicaSeed.close()

    let functions = try Self.noteFunctions()
    let replica = try Replica(directory: replicaDirectory, functions: functions)
    let query = try await replica.subscribe(name: "notes", arguments: .null)
    let pairs = try [
      Self.pair("c", text: "server-c"),
      Self.pair("a", text: "server-a"),
      Self.pair("b", text: "server-b"),
    ]
    _ = try await replica.receive(.transition(
      version: try Number("1"),
      applied: .zero,
      changes: [.hold(range: Self.collectionRange(), pairs: pairs)],
      ready: [SyncReady(query: query)],
      results: []
    ))

    #expect(await replica.isReady(query))
    #expect(await replica.value(of: query) == .list([.text("server-a"), .text("server-b"), .text("server-c")]))
    try await replica.close()
  }

  private static func noteFunctions() throws -> Functions {
    try Functions(
      queries: [
        QueryFunction(name: "notes") { run, _, _ in
          let entries = try await run.collection(named: "notes").allDocuments()
          return .list(entries.map { $0.document["text"] ?? .null })
        },
      ],
      mutations: []
    )
  }

  private static func put(_ text: String, for key: String, in database: Database) async throws {
    try await database.collection(named: "notes").put(
      Document(fields: [DocumentField("text", .text(text))]),
      for: .text(key)
    )
  }

  private static func pair(_ key: String, text: String) throws -> KeyValue {
    let storageKey = try KeyEncoder.encodeTuple([.text("d"), .text("notes"), .text(key)])
    let value = try ValueCodec.encode(.document(Document(fields: [DocumentField("text", .text(text))])))
    return KeyValue(key: storageKey, value: Array(value))
  }

  private static func collectionRange() throws -> KeyRange {
    let prefix = try KeyEncoder.encodeTuple([.text("d"), .text("notes")])
    var end = prefix
    for index in end.indices.reversed() where end[index] != .max {
      end[index] += 1
      end.removeSubrange((index + 1)..<end.count)
      return KeyRange(start: prefix, end: end)
    }
    return KeyRange(start: prefix, end: prefix + [0])
  }
}
