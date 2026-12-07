import Foundation
@testable import KwiftDB
import Testing

/// A leader holding a large state hands leadership to the follower it
/// selects: every member then follows that follower, which holds every
/// write, and the old leader replicates the new leader's writes.
@Suite("Controlled replication leadership transfer")
struct ReplicationLeadershipTransferTests {
  @Test func transfersLeadershipToTheSelectedFollower() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-transfer-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: directory) }
      catch { Issue.record("could not remove transfer fixture: \(error)") }
    }
    let group = try await SimulatedReplicationGroup(ids: ["first", "second", "third"], directory: directory)
    try await group.run(until: { await group.leader() != nil })
    let initial = try #require(await group.leader())
    let destination = try #require(group.ids.first { $0 != initial })

    var data = WriteBatch()
    for index in 0..<10_000 {
      data.put([UInt8(index % 251)], for: Array("handoff/\(index)".utf8))
    }
    guard case .appended(let seed) = try await group.nodes[initial]!.submit(data, at: group.now) else {
      Issue.record("the leader did not append the seed")
      return
    }
    try await group.run(until: { await group.allApplied(seed) })

    // The leader refuses until it has seen the target hold its log tip.
    try await group.run(until: {
      (try? await group.nodes[initial]!.startLeadershipTransfer(to: destination, at: group.now)) != nil
    })
    try await group.run(until: { await group.leader() == destination })
    #expect(try await group.databases[destination]!.readKey(Array("handoff/9999".utf8)) == [UInt8(9999 % 251)])

    var after = WriteBatch()
    after.put([42], for: Array("after-handoff".utf8))
    guard case .appended(let written) = try await group.nodes[destination]!.submit(after, at: group.now) else {
      Issue.record("the new leader did not append")
      return
    }
    try await group.run(until: { await group.allApplied(written) })
    #expect(try await group.databases[initial]!.readKey(Array("after-handoff".utf8)) == [42])
    try await group.close()
  }
}
