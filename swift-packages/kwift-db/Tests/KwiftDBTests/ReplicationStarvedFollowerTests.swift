import Foundation
@testable import KwiftDB
import Testing

/// A member starved of time (its timer and its inbox paused past the
/// election timeout, as on an overloaded host) wakes with its election
/// deadline long gone. Pre-vote and leader loyalty keep it from deposing a
/// working leader: it asks first, the members that hear the leader refuse,
/// and nobody's term moves. A leadership transfer during the starvation
/// still completes on the other two members.
///
/// The group runs on a simulated clock with in-order links, so only the
/// starvation the test sets up happens, however loaded the machine is.
@Suite("Replication with a starved follower")
struct ReplicationStarvedFollowerTests {
  @Test("a starved follower neither blocks a transfer nor inflates the term")
  func starvedFollowerCannotDisrupt() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-starved-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let group = try await SimulatedReplicationGroup(ids: ["first", "second", "third"], directory: directory)

    try await group.run(until: { await group.leader() != nil })
    let leader = try #require(await group.leader())
    var data = WriteBatch()
    data.put([1], for: Array("before".utf8))
    guard case .appended(let seed) = try await group.nodes[leader]!.submit(data, at: group.now) else {
      Issue.record("the leader did not append")
      return
    }
    try await group.run(until: { await group.allApplied(seed) })

    let followers = group.ids.filter { $0 != leader }
    let target = followers[0]
    let starved = followers[1]
    group.starveTicks.insert(starved)
    group.starveInbox.insert(starved)
    try await group.run(until: {
      (try? await group.nodes[leader]!.startLeadershipTransfer(to: target, at: group.now)) != nil
    })
    try await group.run(until: {
      let targetRole = await group.nodes[target]!.status().role
      let followed = await group.nodes[leader]!.status().leader
      return targetRole == .leader && followed == target
    })
    let settledTerm = await group.nodes[target]!.status().term
    try await group.run(seconds: 2 * 2 * ReplicationTuning.electionSeconds)

    // Its timer runs again before its inbox drains, as on a host whose
    // network receive is still backed up: it finds its election deadline
    // long gone and, hearing nobody, keeps timing out.
    group.starveTicks.remove(starved)
    try await group.run(seconds: 2 * 2 * ReplicationTuning.electionSeconds)
    group.starveInbox.remove(starved)
    try await group.run(until: { await group.nodes[starved]!.status().leader == target })
    try await group.run(seconds: 2 * ReplicationTuning.electionSeconds)

    for id in group.ids {
      let status = await group.nodes[id]!.status()
      #expect(status.term == settledTerm, "\(id) is at term \(status.term), the transfer settled at \(settledTerm)")
      #expect(status.leader == target)
    }
    var after = WriteBatch()
    after.put([2], for: Array("after".utf8))
    guard case .appended(let written) = try await group.nodes[target]!.submit(after, at: group.now) else {
      Issue.record("the new leader did not append")
      return
    }
    try await group.run(until: { await group.allApplied(written) })
    #expect(try await group.databases[starved]!.readKey(Array("after".utf8)) == [2])
    try await group.close()
  }
}
