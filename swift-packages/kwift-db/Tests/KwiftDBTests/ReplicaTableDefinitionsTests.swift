import Foundation
import KwiftDB
import Testing

/// Every replica holds every table's definition, so its speculative
/// mutations can read and write tables none of its queries has read.
@Suite("Replica table definitions")
struct ReplicaTableDefinitionsTests {
  static func notes() throws -> TableSchema {
    try TableSchema(
      name: "notes", columns: [Column(name: "name", type: .text), Column(name: "text", type: .text)], primaryKey: ["name"])
  }

  static func requests() throws -> TableSchema {
    try TableSchema(
      name: "requests", columns: [Column(name: "request", type: .text)], primaryKey: ["request"])
  }

  static func functions() throws -> Functions {
    try Functions(
      queries: [
        QueryFunction(name: "notes") { run, _, _ in
          guard let notes = try await run.tables().table(named: "notes") else { throw FunctionFailure.missingTable("notes") }
          return .list(try await run.tables().query(Query(table: notes)).map { $0["text"] ?? .null })
        }
      ],
      mutations: [
        // Like a send: refuses a request it has seen, in a table no query reads.
        MutationFunction(name: "request-note") { run, _, arguments in
          guard case .text(let text) = arguments else { throw FunctionFailure.refused("text") }
          let tables = await run.tables()
          guard let notes = try await tables.table(named: "notes"),
                let requests = try await tables.table(named: "requests") else {
            throw FunctionFailure.missingTable("notes or requests")
          }
          let seen = try await tables.query(Query(table: requests, conditions: [
            .compare(Comparison(column: "request", relation: .equal, value: .text(text)))
          ]))
          guard seen.isEmpty else { throw FunctionFailure.refused("request already exists") }
          try await tables.replace(try Document(fields: [DocumentField("request", .text(text))]), in: requests)
          try await tables.replace(
            try Document(fields: [DocumentField("name", .text(text)), DocumentField("text", .text(text))]), in: notes)
          return .null
        }
      ]
    )
  }

  @Test("a speculative mutation shows at once when it reads a table no query has read")
  func mutationReadingAnUnreadTableShowsAtOnce() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "replica-definitions-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let server = SyncServer(database: try Database(directory: root.appending(path: "server")), functions: try Self.functions()) { _ in
      .text("owner")
    }
    try await server.change { run in
      _ = try await run.tables().create(try Self.notes())
      _ = try await run.tables().create(try Self.requests())
    }
    let replica = try Replica(directory: root.appending(path: "replica"), functions: try Self.functions())
    let hello = try await replica.connect(credentials: .null)
    guard case .hello(let client, let credentials)? = hello.first,
          case .accepted(let connection, let welcome) = await server.connect(client: client, credentials: credentials)
    else { Issue.record("not accepted"); return }
    _ = try await replica.receive(welcome)

    let notes = try await replica.subscribe(name: "notes", arguments: .null)
    for message in await replica.takeOutgoing() {
      for reply in try await server.receive(message, from: connection) { _ = try await replica.receive(reply) }
    }
    #expect(await replica.value(of: notes) == .list([]))

    // Not sent to the server: the note shows from the replica alone.
    _ = try await replica.mutate(name: "request-note", arguments: .text("hello"))
    #expect(await replica.value(of: notes) == .list([.text("hello")]))
  }
}
