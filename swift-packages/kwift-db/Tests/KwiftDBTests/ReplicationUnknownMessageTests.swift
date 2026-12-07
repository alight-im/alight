import Foundation
@testable import KwiftDB
import Testing

/// A member receiving a message type it does not know, from a newer member
/// in a rolling upgrade, drops it as a lost message and keeps taking the
/// messages after it on the same connection; only damage fails it.
@Suite("Replication messages of unknown types")
struct ReplicationUnknownMessageTests {
  @Test("a receiver skips a message of an unknown type and keeps going")
  func receiverSkipsUnknownTypeAndKeepsGoing() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-unknown-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let members = [Member(id: "old", address: "old"), Member(id: "new", address: "new")]
    let database = try Database(directory: directory.appending(path: "data"))
    let node = try ReplicationCoordinator(group: Group(members: members, me: "old"), database: database,
                                         replicationDirectory: directory.appending(path: "log"))
    try await node.start()

    let future = try ValueCodec.encode(.document(Document(fields: [
      DocumentField("type", .text("messageFromTheFuture")), DocumentField("term", .number(Number(7))),
    ])))
    guard case .unknown = try ReplicationMessage.decodeFrame(future) else {
      Issue.record("a message of an unknown type decoded as a known one")
      return
    }
    var batch = WriteBatch()
    batch.put([1], for: Array("after".utf8))
    let following = try ReplicationMessage.forward(batch: WriteBatchCodec.encode(batch), notes: []).encodedValue()

    // Twice, as a newer member keeps sending it; then the next message on
    // the connection still arrives.
    try await node.receive(from: "new", frame: future)
    try await node.receive(from: "new", frame: future)
    try await node.receive(from: "new", frame: following)
    var requests = node.forwardRequests.makeAsyncIterator()
    let forwarded = await requests.next()
    #expect(forwarded?.sender == "new")
    #expect(forwarded?.batch == batch)

    // A known type with damaged fields is still refused.
    let damaged = try ValueCodec.encode(.document(Document(fields: [
      DocumentField("type", .text("voted")), DocumentField("term", .text("not a number")),
    ])))
    await #expect(throws: KwiftDBError.self) { try await node.receive(from: "new", frame: damaged) }

    try await node.close()
    try await database.close()
  }
}
