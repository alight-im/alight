@testable import KwiftDB
import Foundation
import Testing

/// Replication append frames carry a bounded piece of a long log suffix and
/// acknowledgements chain the next piece immediately, so a follower catches up
/// without one unbounded wire frame or one heartbeat per piece.
@Suite("Replication append chunks")
struct ReplicationAppendChunkTests {
  @Test("a leader streams a long log suffix in bounded append pieces")
  func leaderStreamsLongLogSuffixInBoundedAppendPieces() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "append-chunks-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }

    let leaderMember = Member(id: "leader", address: "leader")
    let followerMember = Member(id: "follower", address: "follower")
    let members = [leaderMember, followerMember]
    let leaderDatabase = try Database(directory: root.appending(path: "leader-data"))
    let followerDatabase = try Database(directory: root.appending(path: "follower-data"))
    let followerLogDirectory = root.appending(path: "follower-log")
    let followerLog = try ReplicationLog(directory: followerLogDirectory)
    try await followerLog.store(snapshot: ReplicationSnapshot(index: Number(1), term: Number(1), members: members))
    try await followerLog.close()
    let leader = try ReplicationNode(
      group: try Group(members: members, me: "leader"),
      database: leaderDatabase,
      replicationDirectory: root.appending(path: "leader-log")
    )
    let follower = try ReplicationNode(
      group: try Group(members: members, me: "follower"),
      database: followerDatabase,
      replicationDirectory: followerLogDirectory
    )
    let start = Date(timeIntervalSince1970: 3_000)
    let election = start.addingTimeInterval(10)
    try await leader.start(at: start)
    try await follower.start(at: start)

    let votes = try await leader.tick(at: election)
    guard let vote = votes.first else {
      Issue.record("the candidate did not request a vote")
      return
    }
    let voteReplies = try await follower.receive(from: "leader", message: vote.message, at: election)
    guard let voteReply = voteReplies.first else {
      Issue.record("the follower did not answer the vote request")
      return
    }
    let initialAppends = try await leader.receive(from: "follower", message: voteReply.message, at: election)
    guard let initialAppend = initialAppends.first else {
      Issue.record("the new leader did not append its initial entry")
      return
    }
    let initialAcknowledgements = try await follower.receive(from: "leader", message: initialAppend.message, at: election)
    guard let initialAcknowledgement = initialAcknowledgements.first else {
      Issue.record("the follower did not acknowledge the initial append")
      return
    }
    _ = try await leader.receive(from: "follower", message: initialAcknowledgement.message, at: election)

    _ = try await leader.submit(Self.largeBatch(3))
    let firstOutgoing = await leader.takeOutgoing()
    guard let firstAppend = firstOutgoing.first, let firstEntries = Self.appendEntries(firstAppend) else {
      Issue.record("submitting on the leader did not queue an append")
      return
    }
    #expect(firstEntries.map(\.index) == [Number(3)])

    _ = try await leader.submit(Self.largeBatch(4))
    _ = await leader.takeOutgoing()
    _ = try await leader.submit(Self.largeBatch(5))
    _ = await leader.takeOutgoing()

    var append = firstAppend
    var counts: [Int] = []
    for _ in 0..<8 {
      guard let entries = Self.appendEntries(append) else {
        Issue.record("the chained replication message was not an append")
        return
      }
      counts.append(entries.count)
      let acknowledgements = try await follower.receive(from: "leader", message: append.message, at: election)
      guard let acknowledgement = acknowledgements.first else { break }
      let responses = try await leader.receive(from: "follower", message: acknowledgement.message, at: election)
      guard let next = responses.first(where: { Self.appendEntries($0) != nil }) else { break }
      append = next
    }

    let replicated = [
      try await followerDatabase.readKey([3]) != nil,
      try await followerDatabase.readKey([4]) != nil,
      try await followerDatabase.readKey([5]) != nil,
    ]
    #expect(counts == [1, 1, 1, 0] && replicated.allSatisfy { $0 })

    try await leader.close()
    try await follower.close()
    try await leaderDatabase.close()
    try await followerDatabase.close()
  }

  private static func largeBatch(_ index: Int64) -> WriteBatch {
    var batch = WriteBatch()
    let byte = UInt8(index)
    batch.put(Array(repeating: byte, count: ReplicationTuning.appendChunkBytes / 2), for: [byte])
    return batch
  }

  private static func appendEntries(_ peer: PeerMessage) -> [ReplicationEntry]? {
    guard peer.member == "follower", case .append(_, _, _, _, let entries, _, _) = peer.message else { return nil }
    return entries
  }
}
