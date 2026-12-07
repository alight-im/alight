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
    let group = try await SimulatedGroup(ids: ["first", "second", "third"], directory: directory)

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

/// Three replication nodes on a simulated clock, with in-order links and
/// members whose timer or inbox the test can pause.
private final class SimulatedGroup {
  let ids: [String]
  var nodes: [String: ReplicationNode] = [:]
  var databases: [String: Database] = [:]
  var now = Date(timeIntervalSince1970: 10_000)
  var starveTicks: Set<String> = []
  var starveInbox: Set<String> = []
  private var inboxes: [String: [(sender: String, message: ReplicationMessage)]] = [:]
  private static let step = 0.05

  init(ids: [String], directory: URL) async throws {
    self.ids = ids
    let members = ids.map { Member(id: $0, address: $0) }
    for id in ids {
      let files = directory.appending(path: id)
      let log = try ReplicationLog(directory: files.appending(path: "log"))
      try await log.store(snapshot: ReplicationSnapshot(index: Number(1), term: Number(1), members: members))
      try await log.close()
      let database = try Database(directory: files.appending(path: "data"))
      let node = try ReplicationNode(group: try Group(members: members, me: id), database: database,
                                     replicationDirectory: files.appending(path: "log"))
      try await node.start(at: now)
      nodes[id] = node
      databases[id] = database
      inboxes[id] = []
    }
  }

  /// The member every member follows, once they agree on one.
  func leader() async -> String? {
    var leaders: Set<String?> = []
    for id in ids { leaders.insert(await nodes[id]!.status().leader) }
    guard leaders.count == 1, let leader = leaders.first ?? nil else { return nil }
    return await nodes[leader]!.status().role == .leader ? leader : nil
  }

  func allApplied(_ index: Number) async -> Bool {
    for id in ids where await nodes[id]!.status().applied < index { return false }
    return true
  }

  func run(until done: () async -> Bool) async throws {
    for _ in 0..<2_000 {
      if await done() { return }
      try await advance()
    }
    throw ReplicationError.timedOut
  }

  func run(seconds: Double) async throws {
    for _ in 0..<Int(seconds / Self.step) { try await advance() }
  }

  /// One clock step: every member not starved ticks, then messages flow
  /// until every inbox not starved is empty.
  private func advance() async throws {
    for id in ids where !starveTicks.contains(id) {
      try route(from: id, try await nodes[id]!.tick(at: now))
      try route(from: id, await nodes[id]!.heartbeat(at: now))
    }
    var delivered = true
    while delivered {
      delivered = false
      for id in ids where !starveInbox.contains(id) && !inboxes[id]!.isEmpty {
        let (sender, message) = inboxes[id]!.removeFirst()
        try route(from: id, try await nodes[id]!.receive(from: sender, message: message, at: now))
        delivered = true
      }
    }
    for id in ids { try route(from: id, await nodes[id]!.takeOutgoing()) }
    now = now.addingTimeInterval(Self.step)
  }

  private func route(from sender: String, _ messages: [PeerMessage]) throws {
    for outgoing in messages {
      inboxes[outgoing.member]!.append((sender, try ReplicationMessage.decodeValue(outgoing.message.encodedValue())))
    }
  }

  func close() async throws {
    for id in ids {
      try await nodes[id]!.close()
      try await databases[id]!.close()
    }
  }
}
