import Foundation
import KwiftDB
import KwiftDBQUIC
import Testing

/// A link whose connection dies without a word: the network path goes silent,
/// so no CONNECTION_CLOSE and no stream end ever arrive. The link has to notice
/// on its own, end the session, and a new session has to pick up where the
/// replica left off.
@Suite("Sync over a dead connection")
struct DeadConnectionTests {
  /// The note query and mutation of ``SyncTransportTests``.
  static let functions = SyncTransportTests.functions

  @Test("a session whose path goes silent ends, and the next session resubscribes and gets later changes", .timeLimit(.minutes(2)))
  func silentPathRedials() async throws {
    guard #available(anyAppleOS 27, *) else { return }
    try await checkSilentPathRedials()
  }

  @available(anyAppleOS 27, *)
  private func checkSilentPathRedials() async throws {
    let (certificate, trust) = try LoopbackTLSFixture.credentials()
    let root = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-dead-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("cleanup failed: \(error)") }
    }
    for folder in ["server", "replica", "writer"] {
      try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
    }
    let server = SyncServer(database: try Database(directory: root.appending(path: "server")), functions: Self.functions) { credentials in
      guard case .text(let device) = credentials else { throw FunctionFailure.refused("device required") }
      return .text(device)
    }
    let host = try await SyncHost.bind(server: server, port: 0, certificate: certificate)
    let relay = try await DatagramRelay.start(upstream: host.port)
    let replica = try Replica(directory: root.appending(path: "replica"), functions: Self.functions)
    let query = try await replica.subscribe(name: "note", arguments: .null)
    let link = SyncLink(replica: replica)
    // Another client writes while the first one is cut off, straight to the host.
    let writer = SyncLink(replica: try Replica(directory: root.appending(path: "writer"), functions: Self.functions))

    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await host.run() }
      defer { group.cancelAll() }
      let events = EventLog()
      group.addTask { for await event in link.events { await events.append(event) } }

      group.addTask { await link.run(host: "localhost", port: relay.port, credentials: .text("reader"), trust: trust) }
      #expect(await next(events, within: .seconds(10)) { if case .replica(.welcomed) = $0 { true } else { false } } != nil)

      // The path dies. Nothing tells the link; it has to find out.
      relay.blackhole = true
      let cutOff = ContinuousClock.now
      let ended = await next(events, within: SyncTLS.idleTimeout * 3) { if case .disconnected = $0 { true } else { false } }
      #expect(ended != nil, "the session never ended after its path went silent")
      #expect(await link.connected == false)
      #expect(ContinuousClock.now - cutOff < SyncTLS.idleTimeout * 3)

      // A change made while the link was gone.
      group.addTask { await writer.run(host: "localhost", port: host.port, credentials: .text("writer"), trust: trust) }
      _ = try await writer.replica.mutate(name: "set-note", arguments: .text("written while away"))
      await writer.send()

      // The path is back; the program runs the link again.
      relay.blackhole = false
      group.addTask { await link.run(host: "localhost", port: relay.port, credentials: .text("reader"), trust: trust) }
      #expect(await next(events, within: .seconds(10)) { if case .replica(.welcomed) = $0 { true } else { false } } != nil)
      // The new session resubscribed: the change made while away arrives.
      let caughtUp = await next(events, within: .seconds(10)) {
        if case .replica(.changed(query, .text("written while away"))) = $0 { true } else { false }
      }
      #expect(caughtUp != nil, "the redialed session did not deliver the change made while away")

      // And so does one made after the reconnect.
      _ = try await writer.replica.mutate(name: "set-note", arguments: .text("written after"))
      await writer.send()
      let later = await next(events, within: .seconds(10)) {
        if case .replica(.changed(query, .text("written after"))) = $0 { true } else { false }
      }
      #expect(later != nil, "the redialed session did not deliver a later change")
    }
    try await relay.stop()
  }

  @Test("a session whose flow moves to another server instance ends", .timeLimit(.minutes(2)))
  func flowMovesToAnotherInstance() async throws {
    guard #available(anyAppleOS 27, *) else { return }
    try await checkFlowMoves()
  }

  /// A load balancer in front of several instances sends the flow to one that
  /// never saw the connection; that instance answers the link's packets, if at
  /// all, with stateless resets for connection ids the link does not know.
  @available(anyAppleOS 27, *)
  private func checkFlowMoves() async throws {
    let (certificate, trust) = try LoopbackTLSFixture.credentials()
    let root = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-moved-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("cleanup failed: \(error)") }
    }
    for folder in ["first", "second", "replica"] {
      try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
    }
    func server(_ folder: String) throws -> SyncServer {
      SyncServer(database: try Database(directory: root.appending(path: folder)), functions: Self.functions) { _ in .text("reader") }
    }
    let first = try await SyncHost.bind(server: try server("first"), port: 0, certificate: certificate)
    let second = try await SyncHost.bind(server: try server("second"), port: 0, certificate: certificate)
    let relay = try await DatagramRelay.start(upstream: first.port)
    let link = SyncLink(replica: try Replica(directory: root.appending(path: "replica"), functions: Self.functions))

    await withDiscardingTaskGroup { group in
      group.addTask { await first.run() }
      group.addTask { await second.run() }
      defer { group.cancelAll() }
      let events = EventLog()
      group.addTask { for await event in link.events { await events.append(event) } }
      group.addTask { await link.run(host: "localhost", port: relay.port, credentials: .text("reader"), trust: trust) }
      #expect(await next(events, within: .seconds(10)) { if case .replica(.welcomed) = $0 { true } else { false } } != nil)

      do { try relay.redirect(to: second.port) } catch { Issue.record("redirect failed: \(error)") }
      let ended = await next(events, within: SyncTLS.idleTimeout * 3) { if case .disconnected = $0 { true } else { false } }
      #expect(ended != nil, "the session never ended after its flow moved")
      #expect(await link.connected == false)
    }
    try await relay.stop()
  }

  /// Returns the next event matching `predicate`, or nil once `limit` passes.
  @available(anyAppleOS 27, *)
  private func next(
    _ log: EventLog, within limit: Duration, where predicate: @Sendable (SyncLinkEvent) -> Bool
  ) async -> SyncLinkEvent? {
    let deadline = ContinuousClock.now + limit
    while ContinuousClock.now < deadline {
      if let event = await log.take(where: predicate) { return event }
      do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
    }
    return nil
  }
}

/// Every event a link reported, read in order by the test.
actor EventLog {
  private var events: [SyncLinkEvent] = []
  private var cursor = 0

  func append(_ event: SyncLinkEvent) { events.append(event) }

  /// The first unread event matching `predicate`; the ones before it are read too.
  func take(where predicate: (SyncLinkEvent) -> Bool) -> SyncLinkEvent? {
    while cursor < events.count {
      let event = events[cursor]
      cursor += 1
      if predicate(event) { return event }
    }
    return nil
  }
}
