@testable import KwiftDB
import Foundation
import Testing

/// A group of one restarted after a crash between appending an entry and
/// applying it. Before the fix the lone leader never committed that tail, so
/// `awaitLeaderReady` waited for it and every later write timed out.
@Suite("Single-member replication restart")
struct ReplicationSingleMemberRestartTests {
  private let group: Group

  init() throws {
    group = try Group(members: [Member(id: "solo", address: "http://127.0.0.1:1")], me: "solo")
  }

  private func batch(_ key: String, _ value: String) -> WriteBatch {
    var batch = WriteBatch()
    batch.put(Array(value.utf8), for: Array(key.utf8))
    return batch
  }

  private func value(_ key: String, in database: Database) async throws -> String? {
    try await database.allPairs()
      .first { $0.key == Array(key.utf8) }
      .map { String(decoding: $0.value, as: UTF8.self) }
  }

  @Test func aLoneLeaderAppliesTheTailACrashLeftUnapplied() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "single-member-\(UUID().uuidString)")
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let database = try Database(directory: root.appending(path: "data"))
    let replication = root.appending(path: "replication")

    // A normal write, applied.
    let first = try ReplicationNode(group: group, database: database, replicationDirectory: replication)
    try await first.start()
    guard case .appended = try await first.submit(batch("before", "applied")) else {
      Issue.record("a lone leader refused a write")
      return
    }
    // A fresh lone member starts its log at 1, so the first write is entry 2.
    #expect(await first.status().applied == Number(2))
    try await first.close()

    // The crash: the next entry reached the log, the process died before applying it.
    let log = try ReplicationLog(directory: replication)
    let term = try await log.state().term
    let tail = Number(3)
    try await log.append(ReplicationEntry(index: tail, term: term, batch: batch("tail", "unapplied")))
    try await log.close()
    #expect(try await value("tail", in: database) == nil)

    // The restart commits and applies the tail before taking new writes.
    let restarted = try ReplicationNode(group: group, database: database, replicationDirectory: replication)
    try await restarted.start()
    let status = await restarted.status()
    #expect(status.role == .leader)
    #expect(status.commit == tail)
    #expect(status.applied == tail)
    #expect(try await value("tail", in: database) == "unapplied")

    guard case .appended(let next) = try await restarted.submit(batch("after", "write")) else {
      Issue.record("the restarted leader refused a write")
      return
    }
    #expect(next == Number(4))
    #expect(await restarted.status().applied == next)
    #expect(try await value("after", in: database) == "write")
    try await restarted.close()
    try await database.close()
  }
}
