import Foundation
@testable import KwiftDB
import Testing

/// A member starved of time (its ticks and its inbox paused past the
/// election timeout, as on an overloaded host) wakes with its election
/// deadline long gone. Pre-vote and leader loyalty keep it from deposing a
/// working leader: it asks first, the members that hear the leader refuse,
/// and nobody's term moves. A leadership transfer during the starvation
/// still completes on the other two members.
@Suite("Replication with a starved follower")
struct ReplicationStarvedFollowerTests {
  @Test("a starved follower neither blocks a transfer nor inflates the term", .timeLimit(.minutes(2)))
  func starvedFollowerCannotDisrupt() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-starved-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let members = ["first", "second", "third"].map { Member(id: $0, address: $0) }
    var peers: [String: (node: ReplicationCoordinator, database: Database)] = [:]
    for member in members {
      let files = directory.appending(path: member.id)
      let database = try Database(directory: files.appending(path: "data"))
      let node = try ReplicationCoordinator(group: Group(members: members, me: member.id),
                                           database: database, replicationDirectory: files.appending(path: "log"))
      try await node.start()
      peers[member.id] = (node, database)
    }
    let group = peers
    let starvation = Starvation()
    try await withThrowingTaskGroup(of: Void.self) { tasks in
      for (id, peer) in group {
        var links: [String: AsyncStream<ReplicationMessage>.Continuation] = [:]
        for (target, receiver) in group where target != id {
          let (messages, link) = AsyncStream.makeStream(of: ReplicationMessage.self)
          links[target] = link
          tasks.addTask {
            for await message in messages {
              // A starved member's inbox waits, in order, until it runs again.
              while await starvation.isInboxStarved(target) { try await Task.sleep(for: .milliseconds(10)) }
              try await receiver.node.receive(from: id, message: message)
            }
          }
        }
        let outbound = links
        tasks.addTask {
          defer { for link in outbound.values { link.finish() } }
          for await outgoing in peer.node.outgoing {
            guard let link = outbound[outgoing.member] else { throw ReplicationError.unavailable }
            link.yield(try ReplicationMessage.decodeValue(outgoing.message.encodedValue()))
          }
        }
      }
      for (id, peer) in group {
        tasks.addTask {
          while !Task.isCancelled {
            if !(await starvation.isStarved(id)) { try await peer.node.tick() }
            do { try await Task.sleep(for: .milliseconds(25)) }
            catch is CancellationError { return }
          }
        }
      }
      defer { tasks.cancelAll() }
      let first = try #require(group["first"])
      let second = try #require(group["second"])
      let third = try #require(group["third"])
      try await wait { await first.node.status().role == .leader }
      var data = WriteBatch()
      data.put([1], for: Array("before".utf8))
      let seed = try await first.node.appendAsLeader(data, notes: [])
      try await wait {
        for peer in group.values where await peer.node.status().applied < seed.index { return false }
        return true
      }

      // Starve the third member past twice the longest election timeout.
      await starvation.starve("third")
      // The leader refuses until it has seen the target hold its log tip.
      var transferred = false
      for _ in 0..<200 where !transferred {
        do {
          try await first.node.transferLeadership(to: second.node.me)
          transferred = true
        } catch ReplicationError.refused {
          try await Task.sleep(for: .milliseconds(25))
        }
      }
      #expect(transferred)
      try await wait { await first.node.status().leader == second.node.me }
      let settledTerm = await second.node.status().term
      try await Task.sleep(for: .seconds(2 * 2 * ReplicationTuning.electionSeconds))
      // Its timer runs again before its inbox drains, as on a host whose
      // network receive is still backed up: it finds its election deadline
      // long gone and, hearing nobody, keeps timing out.
      await starvation.feedTicks("third")
      try await Task.sleep(for: .seconds(2 * 2 * ReplicationTuning.electionSeconds))
      await starvation.feed("third")

      // Once it runs again it follows the new leader at that leader's term.
      try await wait { await third.node.status().leader == second.node.me }
      try await Task.sleep(for: .seconds(2 * ReplicationTuning.electionSeconds))
      for peer in group.values {
        let status = await peer.node.status()
        #expect(status.term == settledTerm, "\(peer.node.me) is at term \(status.term), the transfer settled at \(settledTerm)")
        #expect(status.leader == second.node.me)
      }
      var after = WriteBatch()
      after.put([2], for: Array("after".utf8))
      let written = try await second.node.appendAsLeader(after, notes: [])
      try await wait { await third.node.status().applied >= written.index }
      #expect(try await third.database.readKey(Array("after".utf8)) == [2])
    }
    for peer in group.values {
      try await peer.node.close()
      try await peer.database.close()
    }
  }

  private func wait(until ready: () async -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(30))
    while clock.now < deadline {
      if await ready() { return }
      try await clock.sleep(for: .milliseconds(25))
    }
    throw ReplicationError.timedOut
  }
}

/// Which members are starved of time: their ticks, and their inboxes.
private actor Starvation {
  private var ticks: Set<String> = []
  private var inboxes: Set<String> = []
  func starve(_ id: String) {
    ticks.insert(id)
    inboxes.insert(id)
  }
  func feedTicks(_ id: String) { ticks.remove(id) }
  func feed(_ id: String) {
    ticks.remove(id)
    inboxes.remove(id)
  }
  func isStarved(_ id: String) -> Bool { ticks.contains(id) }
  func isInboxStarved(_ id: String) -> Bool { inboxes.contains(id) }
}
