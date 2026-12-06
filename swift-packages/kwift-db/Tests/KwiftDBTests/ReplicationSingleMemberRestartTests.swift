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

  @Test(arguments: [32, 32_768])
  func aLoneLeaderRetriesAnUnappliedCommitAfterStorageRecovers(retainedEntries: Int) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "replication-apply-retry-\(UUID().uuidString)")
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let database = try Database(directory: root.appending(path: "data"))
    let replicationDirectory = root.appending(path: "replication")
    try await seedAppliedHistory(retainedEntries, database: database, replicationDirectory: replicationDirectory)
    let disk = ApplyDisk(database: database)
    let node = try ReplicationNode(
      group: group, database: database, replicationDirectory: replicationDirectory
    ) { batch in
      try await disk.write(batch)
    }
    try await node.start()
    let original = await node.status().applied

    await disk.failWrites()
    await #expect(throws: KwiftDBError.self) {
      _ = try await node.submit(batch("pending", "durable in the replication log"))
    }
    let stalled = await node.status()
    #expect(stalled.commit > original)
    #expect(stalled.applied == original)
    #expect(try await value("pending", in: database) == nil)

    let now = Date()
    _ = try await node.tick(at: now)
    #expect(await node.status().applied == original)

    await disk.allowWrites()
    _ = try await node.tick(at: now)
    #expect(await node.status().applied == original)
    let clock = ContinuousClock()
    let started = clock.now
    _ = try await node.tick(at: now.addingTimeInterval(60))
    print("replication apply recovery with \(retainedEntries) retained entries: \(clock.now - started)")
    let recovered = await node.status()
    #expect(recovered.term == stalled.term)
    #expect(recovered.commit == stalled.commit)
    #expect(recovered.applied == stalled.commit)
    #expect(try await value("pending", in: database) == "durable in the replication log")
    _ = try await node.tick(at: now.addingTimeInterval(120))
    let applied = await node.takeEvents().compactMap { event -> Number? in
      guard case .applied(let entry) = event else { return nil }
      return entry.index
    }
    #expect(applied == [stalled.commit])

    guard case .appended(let next) = try await node.submit(batch("after", "next write")) else {
      Issue.record("the recovered leader refused a write")
      return
    }
    #expect(await node.status().applied == next)
    #expect(try await value("after", in: database) == "next write")
    try await node.close()
    try await database.close()
  }

  /// Seeds an already applied contiguous history outside the timed interval.
  /// Write the log in one batch so the fixture does not need one fsync per row.
  private func seedAppliedHistory(
    _ count: Int, database: Database, replicationDirectory: URL
  ) async throws {
    let bootstrap = try ReplicationNode(group: group, database: database, replicationDirectory: replicationDirectory)
    try await bootstrap.start()
    try await bootstrap.close()

    let log = try ReplicationLog(directory: replicationDirectory)
    let term = try await log.state().term
    let entries = (2...(count + 1)).map { index in
      ReplicationEntry(index: Number(Int64(index)), term: term, batch: batch("history", String(index)))
    }
    try await log.append(contentsOf: entries)
    try await log.close()

    let lastApplied = Number(Int64(count + 1))
    var applied = batch("history", lastApplied.description)
    let appliedKey = KeyEncoder.encodeTextTuple(["r", "applied"])
    applied.put(Array(try ValueCodec.encode(.number(lastApplied))), for: appliedKey)
    try await database.writeBatch(applied)
  }
}

/// Follower recovery has the same invariant as the lone leader. A member can
/// retry application after the log entry is durable without a new leader commit.
@Suite("Follower replication recovery")
struct ReplicationFollowerRecoveryTests {
  @Test func aFollowerRetriesItsCommittedEntryWithoutAnotherAppend() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "replication-follower-retry-\(UUID().uuidString)")
    defer {
      do {
        try FileManager.default.removeItem(at: directory)
      } catch {
        Issue.record("could not remove \(directory.path): \(error)")
      }
    }
    let members = [
      Member(id: "leader", address: "http://127.0.0.1:1"),
      Member(id: "follower", address: "http://127.0.0.1:2"),
    ]
    let group = try Group(members: members, me: "follower")
    let database = try Database(directory: directory.appending(path: "data"))
    let disk = ApplyDisk(database: database)
    let node = try ReplicationNode(
      group: group, database: database, replicationDirectory: directory.appending(path: "replication")
    ) { batch in
      try await disk.write(batch)
    }
    let now = Date()
    try await node.start(at: now)
    let initial = await node.status().applied
    await disk.failWrites()
    let key = Array("committed upstream".utf8)
    let expectedValue = Array("replayed once".utf8)
    var batch = WriteBatch()
    batch.put(expectedValue, for: key)
    let term = Number(1)
    let committed = ReplicationEntry(index: Number(1), term: term, batch: batch)
    await #expect(throws: KwiftDBError.self) {
      _ = try await node.receive(
        from: "leader", message: .append(
          term: term, leader: "leader", previousIndex: initial, previousTerm: .zero,
          entries: [committed], commit: committed.index, live: ["leader", "follower"]),
        at: now)
    }
    let stalled = await node.status()
    #expect(stalled.commit == committed.index)
    #expect(stalled.applied == initial)

    await disk.allowWrites()
    _ = try await node.tick(at: now)
    let recovered = await node.status()
    #expect(recovered.role == .follower)
    #expect(recovered.leader == "leader")
    #expect(recovered.applied == stalled.commit)
    #expect(try await database.readKey(key) == expectedValue)
    try await node.close()
    try await database.close()
  }
}

/// Applies real database writes unless the test simulates an exhausted disk.
private actor ApplyDisk {
  let database: Database
  var writable = true

  init(database: Database) { self.database = database }

  func failWrites() { writable = false }

  func allowWrites() { writable = true }

  func write(_ batch: WriteBatch) async throws {
    guard writable else { throw KwiftDBError.io("no space left on the test device") }
    try await database.writeBatch(batch)
  }
}
