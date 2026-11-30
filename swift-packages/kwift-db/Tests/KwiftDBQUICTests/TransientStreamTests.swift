import Foundation
import KwiftDB
import KwiftDBQUIC
import Testing

@Suite("Transient sync streams")
struct TransientStreamTests {
  @Test("replacing a sync session notifies its transport")
  func replacement() async throws {
    guard #available(macOS 15, iOS 18, *) else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-replacement-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try Database(directory: root)
    let functions = try Functions(queries: [], mutations: [])
    let server = SyncServer(database: database, functions: functions) { credentials in credentials }
    guard case .accepted(let first, .welcome(let client, _)) =
      await server.connect(client: .zero, credentials: .text("device"))
    else {
      Issue.record("first session was not accepted")
      return
    }
    let (notifications, signal) = AsyncStream<Void>.makeStream()
    #expect(await server.onSessionReplaced(first) { signal.yield(()) })
    guard case .accepted(let second, _) =
      await server.connect(client: client, credentials: .text("device"))
    else {
      Issue.record("replacement session was not accepted")
      return
    }
    var iterator = notifications.makeAsyncIterator()
    #expect(await iterator.next(isolation: #isolation) != nil)
    #expect(await server.onSessionReplaced(first) { signal.yield(()) } == false)
    await server.disconnect(second)
    try await database.close()
    try FileManager.default.removeItem(at: root)
  }

  @Test("a sync-only host rejects a transient stream without closing sync", .timeLimit(.minutes(1)))
  func legacyHost() async throws {
    guard #available(anyAppleOS 27, *) else { return }
    let (certificate, trust) = try Self.loopbackTLS()
    let root = try Self.temporaryRoot("legacy")
    let functions = try Functions(queries: [], mutations: [])
    let database = try Database(directory: root.appending(path: "server"))
    let server = SyncServer(database: database, functions: functions) { credentials in credentials }
    let host = try await SyncHost.bind(server: server, port: 0, certificate: certificate)
    let replica = try Replica(directory: root.appending(path: "replica"), functions: functions)
    let link = SyncLink(replica: replica)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await host.run() }
      group.addTask { await link.run(host: "localhost", port: host.port, credentials: .text("device"), trust: trust) }
      defer { group.cancelAll() }
      try await Self.requireWelcome(link)
      let bytes = try await link.withTransientStream { stream in
        try await stream.write([0x42])
        stream.finishWriting()
        var iterator = stream.incoming.makeAsyncIterator()
        return try await iterator.next(isolation: #isolation)
      }
      #expect(bytes == nil)
      #expect(await link.connected)
    }
    try FileManager.default.removeItem(at: root)
  }

  @Test("replacing the sync session closes its live stream", .timeLimit(.minutes(1)))
  func replacedSessionClosesStream() async throws {
    guard #available(anyAppleOS 27, *) else { return }
    let (certificate, trust) = try Self.loopbackTLS()
    let root = try Self.temporaryRoot("replaced")
    let functions = try Functions(queries: [], mutations: [])
    let database = try Database(directory: root.appending(path: "server"))
    let server = SyncServer(database: database, functions: functions) { credentials in credentials }
    let (opened, openedSink) = AsyncStream<Number>.makeStream()
    let host = try await SyncHost.bind(server: server, port: 0, certificate: certificate, transientStreams: { caller, stream in
      openedSink.yield(caller.client)
      for try await _ in stream.incoming {}
    })
    let replica = try Replica(directory: root.appending(path: "replica"), functions: functions)
    let link = SyncLink(replica: replica)

    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await host.run() }
      group.addTask { await link.run(host: "localhost", port: host.port, credentials: .text("device"), trust: trust) }
      defer { group.cancelAll() }
      try await Self.requireWelcome(link)

      try await withThrowingTaskGroup(of: String.self) { streams in
        streams.addTask {
          do {
            let bytes = try await link.withTransientStream { stream in
              try await stream.write([0x42])
              var iterator = stream.incoming.makeAsyncIterator()
              return try await iterator.next(isolation: #isolation)
            }
            return bytes == nil ? "closed" : "unexpected bytes"
          } catch {
            return "stream ended: \(error)"
          }
        }
        defer { streams.cancelAll() }
        var incoming = opened.makeAsyncIterator()
        let client = try #require(await incoming.next(isolation: #isolation))
        guard case .accepted(let replacement, _) =
          await server.connect(client: client, credentials: .text("device"))
        else {
          Issue.record("replacement session was not accepted")
          return
        }
        let outcome = try #require(try await streams.next())
        #expect(outcome == "closed" || outcome.hasPrefix("stream ended: "))
        await server.disconnect(replacement)
      }
    }
    try FileManager.default.removeItem(at: root)
  }

  @Test("the per-connection stream limit preserves the first stream", .timeLimit(.minutes(1)))
  func streamLimit() async throws {
    guard #available(anyAppleOS 27, *) else { return }
    let (certificate, trust) = try Self.loopbackTLS()
    let root = try Self.temporaryRoot("stream-limit")
    let functions = try Functions(queries: [], mutations: [])
    let database = try Database(directory: root.appending(path: "server"))
    let server = SyncServer(database: database, functions: functions) { credentials in credentials }
    let (opened, openedSink) = AsyncStream<Void>.makeStream()
    let host = try await SyncHost.bind(
      server: server, port: 0, certificate: certificate,
      transientStreams: { _, stream in
        openedSink.yield(())
        for try await bytes in stream.incoming { try await stream.write(bytes) }
        stream.finishWriting()
      },
      transientStreamLimit: 1)
    let replica = try Replica(directory: root.appending(path: "replica"), functions: functions)
    let link = SyncLink(replica: replica)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await host.run() }
      group.addTask { await link.run(host: "localhost", port: host.port, credentials: .text("device"), trust: trust) }
      defer { group.cancelAll() }
      try await Self.requireWelcome(link)
      let (release, releaseSink) = AsyncStream<Void>.makeStream()
      try await withThrowingTaskGroup(of: [UInt8]?.self) { streams in
        defer { releaseSink.finish(); streams.cancelAll() }
        streams.addTask {
          try await link.withTransientStream { stream in
            try await stream.write([0x01])
            var incoming = stream.incoming.makeAsyncIterator()
            let reply = try await incoming.next(isolation: #isolation)
            var releaseIterator = release.makeAsyncIterator()
            _ = await releaseIterator.next(isolation: #isolation)
            stream.finishWriting()
            return reply
          }
        }
        var openedIterator = opened.makeAsyncIterator()
        try #require(await openedIterator.next(isolation: #isolation) != nil)
        let rejected = try await link.withTransientStream { stream in
          try await stream.write([0x02])
          stream.finishWriting()
          var incoming = stream.incoming.makeAsyncIterator()
          return try await incoming.next(isolation: #isolation)
        }
        #expect(rejected == nil)
        #expect(await link.connected)
        releaseSink.yield(())
        let first = try #require(try await streams.next())
        #expect(first == [0x01])
      }
    }
    try FileManager.default.removeItem(at: root)
  }

  @Test("binary bytes travel in both directions without database writes", .timeLimit(.minutes(1)))
  func duplex() async throws {
    guard #available(anyAppleOS 27, *) else { return }
    let (certificate, trust) = try Self.loopbackTLS()
    let root = try Self.temporaryRoot("transient")
    let functions = try Functions(queries: [], mutations: [])
    let database = try Database(directory: root.appending(path: "server"))
    let server = SyncServer(database: database, functions: functions) { credentials in credentials }
    let host = try await SyncHost.bind(server: server, port: 0, certificate: certificate, transientStreams: { caller, stream in
      #expect(caller.identity == .text("device-a"))
      for try await bytes in stream.incoming {
        try await stream.write(bytes.map { $0 ^ 0xff })
      }
      stream.finishWriting()
    })
    let replica = try Replica(directory: root.appending(path: "replica"), functions: functions)
    let link = SyncLink(replica: replica)
    await #expect(throws: SyncTransportError.self) {
      try await link.withTransientStream { _ in () }
    }

    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await host.run() }
      group.addTask { await link.run(host: "localhost", port: host.port, credentials: .text("device-a"), trust: trust) }
      defer { group.cancelAll() }

      try await Self.requireWelcome(link)
      let version = try await database.version()
      let answer = try await link.withTransientStream { stream in
        try await stream.write([0x00, 0x7f, 0x80, 0xff])
        stream.finishWriting()
        var received: [UInt8] = []
        for try await bytes in stream.incoming { received.append(contentsOf: bytes) }
        return received
      }
      #expect(answer == [0xff, 0x80, 0x7f, 0x00])
      #expect(try await database.version() == version)
      #expect(await link.connected)
    }
    try FileManager.default.removeItem(at: root)
  }

  @available(anyAppleOS 27, *)
  private static func loopbackTLS() throws -> (SyncHostCertificate, SyncTrust) {
    let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    let certificate = SyncHostCertificate(
      serverName: "localhost",
      chainPath: fixtures.appending(path: "loopback-chain.pem").path,
      privateKeyPath: fixtures.appending(path: "loopback-key.pem").path)
    return (certificate, .roots(path: fixtures.appending(path: "loopback-root.pem").path))
  }

  private static func temporaryRoot(_ name: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "kwiftdb-\(name)-\(UUID().uuidString)")
    for folder in ["server", "replica"] {
      try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
    }
    return root
  }

  @available(anyAppleOS 27, *)
  private static func requireWelcome(_ link: SyncLink) async throws {
    var events = link.events.makeAsyncIterator()
    while let event = await events.next(isolation: #isolation) {
      if case .replica(.welcomed) = event { return }
      if case .disconnected(let reason) = event {
        Issue.record("sync disconnected before welcome: \(reason ?? "cleanly")")
        break
      }
    }
    try #require(Bool(false), "sync did not welcome the replica")
  }
}
