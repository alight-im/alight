import Foundation
@testable import KwiftDB

/// Replication nodes on a simulated clock, with in-order links and members
/// whose timer or inbox a test can pause. Each step every member ticks, then
/// messages flow until every inbox not paused is empty: progress is driven by
/// steps, never by wall-clock time, so machine load cannot fail a test.
final class SimulatedReplicationGroup {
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
