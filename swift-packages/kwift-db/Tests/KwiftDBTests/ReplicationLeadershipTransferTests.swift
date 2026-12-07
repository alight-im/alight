import Foundation
@testable import KwiftDB
import Testing

@Suite("Controlled replication leadership transfer")
struct ReplicationLeadershipTransferTests {
  @Test func transfersLeadershipToTheSelectedFollower() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-transfer-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: directory) }
      catch { Issue.record("could not remove transfer fixture: \(error)") }
    }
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
    try await withThrowingTaskGroup(of: Void.self) { tasks in
      // One link per sender and receiver, in order, as a transport keeps: a
      // receiver busy with a large entry delays only what is sent to it.
      for (id, peer) in group {
        var links: [String: AsyncStream<ReplicationMessage>.Continuation] = [:]
        for (target, receiver) in group where target != id {
          let (messages, link) = AsyncStream.makeStream(of: ReplicationMessage.self)
          links[target] = link
          tasks.addTask {
            for await message in messages { try await receiver.node.receive(from: id, message: message) }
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
      // Each member ticks on its own, as each host's transport does: one
      // shared loop would hold every member's timers behind the slowest
      // member's turn, so a busy follower would silence the leader.
      for peer in group.values {
        tasks.addTask {
          while !Task.isCancelled {
            try await peer.node.tick()
            do { try await Task.sleep(for: .milliseconds(25)) }
            catch is CancellationError { return }
          }
        }
      }
      defer { tasks.cancelAll() }
      let initial = try #require(group["first"])
      let destination = try #require(group["second"])
      try await wait { await initial.node.status().role == .leader }

      var data = WriteBatch()
      for index in 0..<10_000 {
        data.put([UInt8(index % 251)], for: Array("handoff/\(index)".utf8))
      }
      let seed = try await initial.node.appendAsLeader(data, notes: [])
      try await wait { await destination.node.status().applied >= seed.index }
      let clock = ContinuousClock()
      let start = clock.now
      try await initial.node.transferLeadership(to: destination.node.me)
      try await wait {
        for peer in group.values where await peer.node.status().leader != destination.node.me { return false }
        return true
      }
      print("leadership handoff with 10,000 existing keys: \(start.duration(to: clock.now))")
      #expect(try await destination.database.readKey(Array("handoff/9999".utf8)) == [UInt8(9999 % 251)])

      var after = WriteBatch()
      after.put([42], for: Array("after-handoff".utf8))
      let newWrite = try await destination.node.appendAsLeader(after, notes: [])
      try await wait { await initial.node.status().applied >= newWrite.index }
      #expect(try await initial.database.readKey(Array("after-handoff".utf8)) == [42])
    }
    for peer in group.values {
      try await peer.node.close()
      try await peer.database.close()
    }
  }

  private func wait(until ready: () async -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(15))
    while clock.now < deadline {
      if await ready() { return }
      try await clock.sleep(for: .milliseconds(25))
    }
    throw ReplicationError.timedOut
  }
}
