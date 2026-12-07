@testable import KwiftDB
import Foundation
import Testing

/// Election and vote decisions compare candidate positions against the node's
/// own newest log entry. The node tracks that position as it writes, so a vote
/// round over a long retained log is a point read rather than a scan of the
/// whole log.
@Suite("Replication election log positions")
struct ReplicationElectionScanTests {
  @Test("a vote is decided by the newest entry's term, not its index alone")
  func voteDecidedByNewestEntryTerm() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "vote-term-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }

    let members = [Member(id: "candidate", address: "candidate"), Member(id: "follower", address: "follower")]
    let logDirectory = root.appending(path: "follower-log")
    let log = try ReplicationLog(directory: logDirectory)
    for index in Int64(1)...Int64(4) {
      try await log.append(Self.entry(index: index, term: 1))
    }
    try await log.append(Self.entry(index: 5, term: 3))
    try await log.close()

    let database = try Database(directory: root.appending(path: "follower-data"))
    let follower = try ReplicationNode(
      group: try Group(members: members, me: "follower"),
      database: database,
      replicationDirectory: logDirectory
    )
    let date = Date(timeIntervalSince1970: 6_000)
    try await follower.start(at: date)

    // The candidate's log is longer but its newest entry is from an older
    // term than the follower's entry 5, so the longer log loses.
    let staleReplies = try await follower.receive(
      from: "candidate",
      message: .vote(term: Number(4), candidate: "candidate", lastIndex: Number(40), lastTerm: Number(1)),
      at: date
    )
    guard case .voted(_, let staleGranted)? = staleReplies.first?.message else {
      Issue.record("the follower did not answer the stale vote request")
      return
    }
    #expect(!staleGranted)

    let currentReplies = try await follower.receive(
      from: "candidate",
      message: .vote(term: Number(4), candidate: "candidate", lastIndex: Number(5), lastTerm: Number(3)),
      at: date
    )
    guard case .voted(_, let currentGranted)? = currentReplies.first?.message else {
      Issue.record("the follower did not answer the current vote request")
      return
    }
    #expect(currentGranted)

    try await follower.close()
    try await database.close()
  }

  @Test("a repeated vote request does not reread a long follower log")
  func repeatedVoteRequestDoesNotRereadLongFollowerLog() async throws {
    // What a refused vote reads must not grow with the log: the same rows on
    // a 100-entry log as on one twelve times as long.
    let short = try await Self.rowsReadByRepeatedVotes(logLength: 100)
    let long = try await Self.rowsReadByRepeatedVotes(logLength: 1_199)
    #expect(long == short, "repeated votes read \(long) rows of a 1,199-entry log, \(short) of a 100-entry one")
  }

  /// Rows the follower's log reads to refuse eight identical vote requests,
  /// after the first one raised its term, on a log of `logLength` entries.
  private static func rowsReadByRepeatedVotes(logLength: Int64) async throws -> Int {
    let root = FileManager.default.temporaryDirectory.appending(path: "vote-log-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }

    let members = [Member(id: "candidate", address: "candidate"), Member(id: "follower", address: "follower")]
    let logDirectory = root.appending(path: "follower-log")
    let log = try ReplicationLog(directory: logDirectory)
    var batch: [ReplicationEntry] = []
    for index in Int64(1)...logLength {
      var writes = WriteBatch()
      let byte = UInt8(index % 251)
      writes.put(Array(repeating: byte, count: 2_048), for: [byte])
      // The newest entry is from a later term than the candidate's, so every
      // request is refused without a durable write.
      batch.append(ReplicationEntry(index: Number(index), term: Number(index == logLength ? 2 : 1), batch: writes))
    }
    try await log.append(contentsOf: batch)
    try await log.close()

    let database = try Database(directory: root.appending(path: "follower-data"))
    let follower = try ReplicationNode(
      group: try Group(members: members, me: "follower"),
      database: database,
      replicationDirectory: logDirectory
    )
    let date = Date(timeIntervalSince1970: 7_000)
    try await follower.start(at: date)

    // The first request raises the follower's term; count the identical
    // later requests, when no persistent state changes at all.
    let request = ReplicationMessage.vote(term: Number(4), candidate: "candidate", lastIndex: Number(logLength), lastTerm: Number(1))
    _ = try await follower.receive(from: "candidate", message: request, at: date)
    let before = follower.log.rowsRead.count
    for offset in 1...8 {
      let replies = try await follower.receive(from: "candidate", message: request, at: date.addingTimeInterval(Double(offset) / 100))
      if case .voted(_, let granted)? = replies.first?.message { #expect(!granted) }
    }
    let rows = follower.log.rowsRead.count - before

    try await follower.close()
    try await database.close()
    return rows
  }

  private static func entry(index: Int64, term: Int64) -> ReplicationEntry {
    var batch = WriteBatch()
    let byte = UInt8(index % 251)
    batch.put([byte], for: [byte])
    return ReplicationEntry(index: Number(index), term: Number(term), batch: batch)
  }
}
