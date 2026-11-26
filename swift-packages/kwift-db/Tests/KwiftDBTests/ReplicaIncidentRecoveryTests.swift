import Foundation
import KwiftDB
import Testing

/// Recovery of replicas whose numeric keys and cached rows came from the
/// 2026-11-26 encoding incident.
@Suite("Replica incident recovery")
struct ReplicaIncidentRecoveryTests {
  static let functions: Functions = try! Functions(
    queries: [],
    mutations: [
      MutationFunction(name: "set-note") { _, _, arguments in arguments }
    ]
  )

  @Test("out-of-order pending keys open as the contiguous mutation suffix")
  func normalizesPendingKeys() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-incident-pending-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let setup = try Database(directory: root)
    var batch = WriteBatch()
    batch.put(try Self.encoded(.number(Number(52))), for: try Self.key([.text("s"), .text("next-mutation")]))
    for number in [1, 2, 51] {
      batch.put(
        try Self.encoded(.document(Document(fields: [
          DocumentField("name", .text("set-note")),
          DocumentField("arguments", .text("note-\(number)")),
        ]))),
        for: try Self.key([.text("s"), .text("pending"), .number(Number(Int64(number)))])
      )
    }
    try await setup.writeBatch(batch)
    try await setup.close()

    let replica = try Replica(directory: root, functions: Self.functions)
    _ = try await replica.connect(credentials: .null)
    try await replica.close()

    let check = try Database(directory: root)
    for number in [1, 2, 48] {
      #expect(try await check.readKey(Self.key([.text("s"), .text("pending"), .number(Number(Int64(number)))])) == nil)
    }
    for number in [49, 50, 51] {
      #expect(try await check.readKey(Self.key([.text("s"), .text("pending"), .number(Number(Int64(number)))])) != nil)
    }
    try await check.close()
  }

  @Test("the one-time cache reset keeps sync state and does not repeat")
  func resetsServerCacheOnce() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-incident-cache-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let setup = try Database(directory: root)
    var batch = WriteBatch()
    batch.put(try Self.encoded(.number(Number(7))), for: try Self.key([.text("s"), .text("client")]))
    batch.put(try Self.encoded(.number(Number(1))), for: try Self.key([.text("s"), .text("next-mutation")]))
    batch.put(try Self.encoded(.list([])), for: try Self.key([.text("s"), .text("held")]))
    batch.put(
      try Self.encoded(.document(Document(fields: [
        DocumentField("name", .text("set-note")),
        DocumentField("arguments", .text("pending")),
      ]))),
      for: try Self.key([.text("s"), .text("pending"), .number(Number(1))])
    )
    batch.put(try Self.encoded(.text("cached")), for: try Self.key([.text("d"), .text("notes"), .text("main")]))
    try await setup.writeBatch(batch)
    try await setup.close()

    let replica = try Replica(directory: root, functions: Self.functions)
    try await replica.resetServerCacheOnce(named: "test-reset")
    try await replica.close()

    let check = try Database(directory: root)
    #expect(try await check.readKey(Self.key([.text("s"), .text("client")])) != nil)
    #expect(try await check.readKey(Self.key([.text("s"), .text("next-mutation")])) != nil)
    #expect(try await check.readKey(Self.key([.text("s"), .text("pending"), .number(Number(1))])) != nil)
    #expect(try await check.readKey(Self.key([.text("s"), .text("held")])) == nil)
    #expect(try await check.readKey(Self.key([.text("d"), .text("notes"), .text("main")])) == nil)
    #expect(try await check.readKey(Self.key([.text("s"), .text("cache-reset"), .text("test-reset")])) != nil)

    var again = WriteBatch()
    again.put(try Self.encoded(.text("new")), for: try Self.key([.text("d"), .text("notes"), .text("new")]))
    try await check.writeBatch(again)
    try await check.close()

    let reopened = try Replica(directory: root, functions: Self.functions)
    try await reopened.resetServerCacheOnce(named: "test-reset")
    try await reopened.close()

    let final = try Database(directory: root)
    #expect(try await final.readKey(Self.key([.text("d"), .text("notes"), .text("new")])) != nil)
    try await final.close()
  }

  private static func key(_ values: [Value]) throws -> [UInt8] {
    try KeyEncoder.encodeTuple(values)
  }

  private static func encoded(_ value: Value) throws -> [UInt8] {
    Array(try ValueCodec.encode(value))
  }
}
