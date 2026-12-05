@testable import KwiftDB
import Foundation
import Testing

/// Snapshot installation carries a large consistent keyspace in ordered pieces,
/// including byte keys beyond every finite upper bound, and rejects pieces that
/// do not belong to the same snapshot.
@Suite("Replication snapshot installation")
struct ReplicationSnapshotInstallationTests {
  @Test("a leader streams a large full keyspace snapshot in ordered pieces")
  func leaderStreamsLargeFullKeyspaceSnapshot() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "snapshot-install-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }

    let leaderMember = Member(id: "leader", address: "leader")
    let followerMember = Member(id: "follower", address: "follower")
    let members = [leaderMember, followerMember]
    let leaderGroup = try Group(members: members, me: "leader")
    let followerGroup = try Group(members: members, me: "follower")
    let leaderDatabase = try Database(directory: root.appending(path: "leader-data"))
    let followerDatabase = try Database(directory: root.appending(path: "follower-data"))

    let bigKey: [UInt8] = [1]
    let bigValue = Array(repeating: UInt8(7), count: ReplicationTuning.snapshotChunkBytes)
    let highKey: [UInt8] = [UInt8.max, 0]
    let highValue = Array("high-key".utf8)
    var leaderBatch = WriteBatch()
    // Enough large pairs in one batch flush the memory table, so the scan
    // below merges sorted-table content rather than only memory entries.
    for number in 1...17 {
      leaderBatch.put(bigValue, for: [UInt8(number)])
    }
    leaderBatch.put(highValue, for: highKey)
    try await leaderDatabase.writeBatch(leaderBatch)

    let staleHighKey: [UInt8] = [UInt8.max, 1]
    var followerBatch = WriteBatch()
    followerBatch.put(Array("stale".utf8), for: staleHighKey)
    try await followerDatabase.writeBatch(followerBatch)

    let leader = try ReplicationNode(group: leaderGroup, database: leaderDatabase, replicationDirectory: root.appending(path: "leader-log"))
    let follower = try ReplicationNode(group: followerGroup, database: followerDatabase, replicationDirectory: root.appending(path: "follower-log"))
    let start = Date(timeIntervalSince1970: 1_000)
    try await leader.start(at: start)
    try await follower.start(at: start)
    let election = start.addingTimeInterval(10)

    var pending = try await leader.tick(at: election).map { (source: "leader", peer: $0) }
    var installs: [ReplicationMessage] = []
    var foundFinalPiece = false
    var routed = 0
    while !pending.isEmpty, !foundFinalPiece, routed < 200 {
      routed += 1
      let item = pending.removeFirst()
      if item.source == "leader", case .install = item.peer.message {
        installs.append(item.peer.message)
        if case .install(_, _, _, _, _, _, _, let done) = item.peer.message, done { foundFinalPiece = true }
        continue
      }
      let target = item.peer.member
      let responses: [PeerMessage]
      switch target {
      case "leader":
        responses = try await leader.receive(from: item.source, message: item.peer.message, at: election)
      case "follower":
        responses = try await follower.receive(from: item.source, message: item.peer.message, at: election)
      default:
        throw KwiftDBError.invalidEncoding("test message names an unknown member")
      }
      pending.append(contentsOf: responses.map { (source: target, peer: $0) })
    }

    #expect(foundFinalPiece)
    #expect(installs.count > 1)
    var expectedOffset = 0
    var streamedPairs: [KeyValue] = []
    for (position, message) in installs.enumerated() {
      guard case .install(_, _, _, _, _, let offset, let pairs, let done) = message else {
        Issue.record("a non-install message entered the install piece list")
        return
      }
      #expect(offset == Number(Int64(expectedOffset)))
      #expect(done == (position == installs.count - 1))
      expectedOffset += pairs.count
      streamedPairs.append(contentsOf: pairs)
    }
    #expect(streamedPairs.contains(where: { $0.key == bigKey && $0.value == bigValue }))
    #expect(streamedPairs.contains(where: { $0.key == highKey && $0.value == highValue }))

    var acknowledgements: [PeerMessage] = []
    for message in installs {
      acknowledgements.append(contentsOf: try await follower.receive(from: "leader", message: message, at: election))
    }
    #expect(acknowledgements.contains { peer in
      if case .installed = peer.message { return true }
      return false
    })
    #expect(try await followerDatabase.readKey(bigKey) == bigValue)
    #expect(try await followerDatabase.readKey(highKey) == highValue)
    #expect(try await followerDatabase.readKey(staleHighKey) == nil)

    try await leader.close()
    try await follower.close()
    try await leaderDatabase.close()
    try await followerDatabase.close()
  }

  @Test("snapshot pieces with inconsistent membership are rejected")
  func inconsistentSnapshotMembershipIsRejected() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "snapshot-consistency-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }

    let leaderMember = Member(id: "leader", address: "leader")
    let followerMember = Member(id: "follower", address: "follower")
    let members = [leaderMember, followerMember]
    let database = try Database(directory: root.appending(path: "data"))
    let follower = try ReplicationNode(
      group: try Group(members: members, me: "follower"),
      database: database,
      replicationDirectory: root.appending(path: "replication")
    )
    let date = Date(timeIntervalSince1970: 2_000)
    try await follower.start(at: date)
    let firstPair = KeyValue(key: [1], value: [2])
    _ = try await follower.receive(
      from: "leader",
      message: .install(
        term: Number(2), leader: "leader", index: Number(1), indexTerm: Number(1),
        members: members, offset: .zero, pairs: [firstPair], done: false
      ),
      at: date
    )

    let inconsistentMembers = [Member(id: "leader", address: "changed"), followerMember]
    await #expect(throws: KwiftDBError.self) {
      _ = try await follower.receive(
        from: "leader",
        message: .install(
          term: Number(2), leader: "leader", index: Number(1), indexTerm: Number(1),
          members: inconsistentMembers, offset: Number(1), pairs: [], done: true
        ),
        at: date
      )
    }
    try await follower.close()
    try await database.close()
  }
}
