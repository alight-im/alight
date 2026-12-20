import Foundation
import KwiftDB
import KwiftDBQUIC
import Testing

/// A link whose address changes while the host is in the middle of sending it
/// a large change: a NAT rebinding, or a phone moving between networks. The
/// host has to carry on over the new path, and the session has to deliver the
/// change and keep going.
@Suite("Sync across a client address change")
struct ClientAddressChangeTests {
  /// The note query and mutation of ``SyncTransportTests``.
  static let functions = SyncTransportTests.functions

  @Test("a link whose address changes during a large change from the host receives it and stays connected", .timeLimit(.minutes(2)))
  func addressChangesDuringLargeChange() async throws {
    guard #available(anyAppleOS 27, *) else { try Test.cancel("SwiftNIO QUIC needs the 27 releases") }
    try await checkAddressChangesDuringLargeChange()
  }

  @available(anyAppleOS 27, *)
  private func checkAddressChangesDuringLargeChange() async throws {
    let (certificate, trust) = try LoopbackTLSFixture.credentials()
    let root = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-rebind-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("cleanup failed: \(error)") }
    }
    for folder in ["server", "reader", "writer"] {
      try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
    }
    let server = SyncServer(database: try Database(directory: root.appending(path: "server")), functions: Self.functions) { credentials in
      guard case .text(let device) = credentials else { throw FunctionFailure.refused("device required") }
      return .text(device)
    }
    let host = try await SyncHost.bind(server: server, port: 0, certificate: certificate)
    let relay = try await DatagramRelay.start(upstream: host.port)
    let reader = try Replica(directory: root.appending(path: "reader"), functions: Self.functions)
    let query = try await reader.subscribe(name: "note", arguments: .null)
    let link = SyncLink(replica: reader)
    // The large change comes from another client, straight to the host, so
    // the host is the one sending it to the link whose address changes.
    let writer = SyncLink(replica: try Replica(directory: root.appending(path: "writer"), functions: Self.functions))
    // Many packets' worth, so the host still has stream data queued when the
    // link's first datagram from its new address arrives.
    let large = Value.text(String(repeating: "0123456789abcdef", count: 256 * 1024))

    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await host.run() }
      defer { group.cancelAll() }
      let events = EventLog()
      group.addTask { for await event in link.events { await events.append(event) } }
      group.addTask { await link.run(host: "localhost", port: relay.port, credentials: .text("reader"), trust: trust) }
      #expect(await next(events, within: .seconds(10)) { if case .replica(.welcomed) = $0 { true } else { false } } != nil)
      group.addTask { await writer.run(host: "localhost", port: host.port, credentials: .text("writer"), trust: trust) }

      // A small part of the change reaches the link from its old address;
      // everything it sends after that leaves from the new one.
      relay.rebind(afterForwarding: 64 * 1024)
      _ = try await writer.replica.mutate(name: "set-note", arguments: large)
      await writer.send()

      let delivered = await next(events, within: .seconds(60)) { event in
        switch event {
        case .replica(.changed(query, large)), .disconnected: true
        default: false
        }
      }
      guard case .replica? = delivered else {
        Issue.record("the large change did not arrive after the address change: \(String(describing: delivered))")
        return
      }
      #expect(relay.hasRebound, "the relay never moved the link to its new address")
      #expect(await link.connected)

      // The session carries on over the new path.
      _ = try await writer.replica.mutate(name: "set-note", arguments: .text("written after"))
      await writer.send()
      let later = await next(events, within: .seconds(10)) { event in
        switch event {
        case .replica(.changed(query, .text("written after"))), .disconnected: true
        default: false
        }
      }
      guard case .replica? = later else {
        Issue.record("a later change did not arrive over the new path: \(String(describing: later))")
        return
      }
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
