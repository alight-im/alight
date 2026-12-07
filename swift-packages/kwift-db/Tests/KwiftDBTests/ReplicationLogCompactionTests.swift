@testable import KwiftDB
import Foundation
import Testing

/// The replication log only exists to bring members up to date, so it must
/// not keep every write forever. A lone member never sends a snapshot, which
/// was the only thing that trimmed the log: Cairn's single server kept half a
/// gigabyte of applied entries next to the database that already held them.
@Suite("Replication log compaction")
struct ReplicationLogCompactionTests {
  private let group: Group
  /// Small, so the behavior shows within a few hundred writes.
  private let retention = ReplicationLogRetention(retainedAppliedEntries: 16, compactionStep: 32)

  init() throws {
    group = try Group(members: [Member(id: "solo", address: "http://127.0.0.1:1")], me: "solo")
  }

  private func write(_ index: Int, to node: ReplicationNode) async throws {
    var batch = WriteBatch()
    batch.put(Array("value-\(index)".utf8), for: Array("key-\(index)".utf8))
    guard case .appended = try await node.submit(batch) else {
      Issue.record("a lone leader refused write \(index)")
      return
    }
  }

  private func retainedEntries(in directory: URL) async throws -> Int {
    // Closed before returning: the next node opens the same directory.
    let log = try ReplicationLog(directory: directory)
    let count: Int
    do {
      count = try await log.entries(after: .zero).count
    } catch {
      try? await log.close()
      throw error
    }
    try await log.close()
    return count
  }

  @Test("a lone member's log stays bounded while every write stays in the database", .timeLimit(.minutes(1)))
  func aLoneMembersLogStaysBounded() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "replication-compaction-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try Database(directory: root.appending(path: "data"))
    let replication = root.appending(path: "replication")

    // Enough writes that the log would hold several compaction steps' worth.
    let round = Int(retention.retainedAppliedEntries + 4 * retention.compactionStep)
    let node = try ReplicationNode(group: group, database: database, replicationDirectory: replication, logRetention: retention)
    try await node.start()
    for index in 0..<round { try await write(index, to: node) }
    try await node.close()
    let afterOneRound = try await retainedEntries(in: replication)
    #expect(afterOneRound < round / 2, "kept \(afterOneRound) of \(round) entries")

    // Twice the writes do not keep twice the log.
    let again = try ReplicationNode(group: group, database: database, replicationDirectory: replication, logRetention: retention)
    try await again.start()
    for index in round..<(2 * round) { try await write(index, to: again) }
    let applied = await again.status().applied
    try await again.close()
    let afterTwoRounds = try await retainedEntries(in: replication)
    #expect(afterTwoRounds <= afterOneRound + Int(retention.compactionStep), "kept \(afterTwoRounds) entries after \(2 * round) writes")

    // Every write is in the database, and a restart picks up where it left off.
    let pairs = try await database.allPairs()
    for index in [0, round - 1, round, 2 * round - 1] {
      #expect(pairs.contains { $0.key == Array("key-\(index)".utf8) && $0.value == Array("value-\(index)".utf8) }, "key-\(index)")
    }
    let restarted = try ReplicationNode(group: group, database: database, replicationDirectory: replication, logRetention: retention)
    try await restarted.start()
    #expect(await restarted.status().role == .leader)
    #expect(await restarted.status().applied == applied)
    try await write(2 * round, to: restarted)
    #expect(try await database.allPairs().contains { $0.key == Array("key-\(2 * round)".utf8) })
    try await restarted.close()
    try await database.close()
  }
}
