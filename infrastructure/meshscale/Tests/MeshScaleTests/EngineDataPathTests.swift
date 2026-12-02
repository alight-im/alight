import Foundation
import MeshScaleCore
import MeshScaleWireGuard
import NIOCore
import NIOPosix
import Testing

/// Two real engines over loopback UDP: an IP packet the kernel hands one
/// tunnel comes out of the other peer's tunnel, after a real handshake.
/// This is the path every TCP and UDP connection over the mesh takes.
@Suite("Engine data path")
struct EngineDataPathTests {
  @Test func packetsCrossTheMeshBothWays() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let aliceKey = WireGuardPrivateKey(), bobKey = WireGuardPrivateKey()
    let aliceTunnel = MemoryTunnel(), bobTunnel = MemoryTunnel()
    let alice = UserspaceWireGuardEngine(
      privateKey: aliceKey, tunnel: aliceTunnel, eventLoopGroup: group, listenHost: "::1")
    let bob = UserspaceWireGuardEngine(
      privateKey: bobKey, tunnel: bobTunnel, eventLoopGroup: group, listenHost: "::1")
    let aliceRun = Task { try await alice.run() }
    let bobRun = Task { try await bob.run() }
    let alicePort = try await boundPort(of: alice), bobPort = try await boundPort(of: bob)

    let aliceAddress = try #require(MeshAddress("fd6d:6573:6800::2"))
    let bobAddress = try #require(MeshAddress("fd6d:6573:6800::3"))
    try await alice.updatePeers([
      PeerConfig(publicKey: bobKey.publicKey, address: bobAddress, endpoints: [Endpoint(host: "::1", port: bobPort)])
    ])
    try await bob.updatePeers([
      PeerConfig(publicKey: aliceKey.publicKey, address: aliceAddress, endpoints: [Endpoint(host: "::1", port: alicePort)])
    ])

    // A UDP datagram from Alice to Bob: the first packet also drives the
    // handshake, so it waits in the session's queue until keys exist.
    let udp = Self.ipv6Packet(protocol: 17, from: aliceAddress, to: bobAddress, payload: Data("dns over the mesh".utf8))
    try await alice.handleOutbound(udp)
    #expect(try await bobTunnel.next() == udp)

    // A TCP segment back, over the session the handshake established.
    let tcp = Self.ipv6Packet(protocol: 6, from: bobAddress, to: aliceAddress, payload: Data(repeating: 0x5A, count: 1_380))
    try await bob.handleOutbound(tcp)
    #expect(try await aliceTunnel.next() == tcp)

    // A packet for an address no peer owns goes nowhere.
    let stray = Self.ipv6Packet(protocol: 17, from: aliceAddress, to: MeshAddress("fd6d:6573:6800::fe")!, payload: Data([1]))
    try await alice.handleOutbound(stray)

    await alice.close()
    await bob.close()
    _ = await (aliceRun.result, bobRun.result)
    try await group.shutdownGracefully()
  }

  /// A peer reachable at two endpoints (a private and a public address in
  /// the same network) receives each initiation twice. Answering both would
  /// leave the responder on the second session's keys and the initiator on
  /// the first's, so nothing would decrypt; the repeat must be dropped.
  @Test func anInitiationArrivingTwiceMakesOneSession() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let aliceKey = WireGuardPrivateKey(), bobKey = WireGuardPrivateKey()
    let aliceTunnel = MemoryTunnel(), bobTunnel = MemoryTunnel()
    let alice = UserspaceWireGuardEngine(
      privateKey: aliceKey, tunnel: aliceTunnel, eventLoopGroup: group, listenHost: "::1")
    let bob = UserspaceWireGuardEngine(
      privateKey: bobKey, tunnel: bobTunnel, eventLoopGroup: group, listenHost: "::1")
    let aliceRun = Task { try await alice.run() }
    let bobRun = Task { try await bob.run() }
    let alicePort = try await boundPort(of: alice), bobPort = try await boundPort(of: bob)

    let aliceAddress = try #require(MeshAddress("fd6d:6573:6800::2"))
    let bobAddress = try #require(MeshAddress("fd6d:6573:6800::3"))
    let bobEndpoint = Endpoint(host: "::1", port: bobPort)
    try await alice.updatePeers([
      PeerConfig(publicKey: bobKey.publicKey, address: bobAddress, endpoints: [bobEndpoint, bobEndpoint])
    ])
    try await bob.updatePeers([
      PeerConfig(publicKey: aliceKey.publicKey, address: aliceAddress, endpoints: [Endpoint(host: "::1", port: alicePort)])
    ])

    for round in 0 ..< 3 {
      let ping = Self.ipv6Packet(protocol: 17, from: aliceAddress, to: bobAddress, payload: Data("ping \(round)".utf8))
      try await alice.handleOutbound(ping)
      #expect(try await bobTunnel.next() == ping)
      let pong = Self.ipv6Packet(protocol: 17, from: bobAddress, to: aliceAddress, payload: Data("pong \(round)".utf8))
      try await bob.handleOutbound(pong)
      #expect(try await aliceTunnel.next() == pong)
    }

    await alice.close()
    await bob.close()
    _ = await (aliceRun.result, bobRun.result)
    try await group.shutdownGracefully()
  }

  /// Both peers start a handshake at the same moment, so each is
  /// initiator of one and responder of the other, and each side's newest
  /// session can be a different one. Traffic must flow both ways anyway.
  @Test func crossingHandshakesStillCarryTraffic() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    let aliceKey = WireGuardPrivateKey(), bobKey = WireGuardPrivateKey()
    let aliceTunnel = MemoryTunnel(), bobTunnel = MemoryTunnel()
    let alice = UserspaceWireGuardEngine(
      privateKey: aliceKey, tunnel: aliceTunnel, eventLoopGroup: group, listenHost: "::1")
    let bob = UserspaceWireGuardEngine(
      privateKey: bobKey, tunnel: bobTunnel, eventLoopGroup: group, listenHost: "::1")
    let aliceRun = Task { try await alice.run() }
    let bobRun = Task { try await bob.run() }
    let alicePort = try await boundPort(of: alice), bobPort = try await boundPort(of: bob)
    let aliceAddress = try #require(MeshAddress("fd6d:6573:6800::2"))
    let bobAddress = try #require(MeshAddress("fd6d:6573:6800::3"))
    try await alice.updatePeers([
      PeerConfig(publicKey: bobKey.publicKey, address: bobAddress, endpoints: [Endpoint(host: "::1", port: bobPort)])
    ])
    try await bob.updatePeers([
      PeerConfig(publicKey: aliceKey.publicKey, address: aliceAddress, endpoints: [Endpoint(host: "::1", port: alicePort)])
    ])

    let first = Self.ipv6Packet(protocol: 17, from: aliceAddress, to: bobAddress, payload: Data("from alice".utf8))
    let second = Self.ipv6Packet(protocol: 17, from: bobAddress, to: aliceAddress, payload: Data("from bob".utf8))
    async let aliceSent: Void = alice.handleOutbound(first)
    async let bobSent: Void = bob.handleOutbound(second)
    _ = try await (aliceSent, bobSent)
    #expect(try await bobTunnel.next() == first)
    #expect(try await aliceTunnel.next() == second)

    for round in 0 ..< 5 {
      let ping = Self.ipv6Packet(protocol: 6, from: aliceAddress, to: bobAddress, payload: Data("ping \(round)".utf8))
      try await alice.handleOutbound(ping)
      #expect(try await bobTunnel.next() == ping)
      let pong = Self.ipv6Packet(protocol: 6, from: bobAddress, to: aliceAddress, payload: Data("pong \(round)".utf8))
      try await bob.handleOutbound(pong)
      #expect(try await aliceTunnel.next() == pong)
    }

    await alice.close()
    await bob.close()
    _ = await (aliceRun.result, bobRun.result)
    try await group.shutdownGracefully()
  }

  /// With several peers, each packet goes to the peer that owns its
  /// destination: every peer's address is a host route.
  @Test func packetsReachTheRightPeerAmongSeveral() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let keys = (0 ..< 3).map { _ in WireGuardPrivateKey() }
    let tunnels = (0 ..< 3).map { _ in MemoryTunnel() }
    let engines = (0 ..< 3).map {
      UserspaceWireGuardEngine(privateKey: keys[$0], tunnel: tunnels[$0], eventLoopGroup: group, listenHost: "::1")
    }
    let runs = engines.map { engine in Task { try await engine.run() } }
    var ports: [Int] = []
    for engine in engines { ports.append(try await boundPort(of: engine)) }
    let addresses = try (2 ... 4).map { try #require(MeshAddress("fd6d:6573:6800::\($0)")) }
    for (index, engine) in engines.enumerated() {
      try await engine.updatePeers((0 ..< 3).filter { $0 != index }.map {
        PeerConfig(publicKey: keys[$0].publicKey, address: addresses[$0], endpoints: [Endpoint(host: "::1", port: ports[$0])])
      })
    }
    for target in [2, 1, 2, 1] {
      let packet = Self.ipv6Packet(protocol: 17, from: addresses[0], to: addresses[target], payload: Data("to \(target)".utf8))
      try await engines[0].handleOutbound(packet)
      #expect(try await tunnels[target].next() == packet)
    }

    for engine in engines { await engine.close() }
    for run in runs { _ = await run.result }
    try await group.shutdownGracefully()
  }

  @Test func aPeersAddressIsAHostRoute() throws {
    let address = try #require(MeshAddress("fd6d:6573:6800::7"))
    let config = PeerConfig(publicKey: WireGuardPrivateKey().publicKey, address: address)
    #expect(config.allowedIPs == [IPPrefix(network: address, prefixLength: 128)])
  }

  /// Waits for the engine's socket to bind.
  private func boundPort(of engine: UserspaceWireGuardEngine) async throws -> Int {
    for _ in 0 ..< 200 {
      let port = await engine.localPort
      if port != 0 { return port }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw MeshScaleError.tunnelUnavailable("engine never bound")
  }

  /// A minimal IPv6 packet: the engine routes on the destination address.
  static func ipv6Packet(protocol number: UInt8, from source: MeshAddress, to destination: MeshAddress, payload: Data) -> Data {
    var header = Data([0x60, 0, 0, 0, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF), number, 64])
    header.append(contentsOf: source.bytes)
    header.append(contentsOf: destination.bytes)
    return header + payload
  }

}

/// A tunnel whose kernel side is the test: `write` is what the engine
/// delivered to this device.
final class MemoryTunnel: TunnelDevice {
  let packets: any AsyncSequence<Data, Never> & Sendable = AsyncStream<Data> { _ in }
  private let delivered: AsyncStream<Data>
  private let continuation: AsyncStream<Data>.Continuation

  init() {
    (delivered, continuation) = AsyncStream.makeStream(of: Data.self)
  }

  func write(_ packet: Data) async throws {
    continuation.yield(packet)
  }

  func configure(address: MeshAddress, routes: [IPPrefix]) async throws {}

  /// The next delivered packet, or a failure after five seconds.
  func next() async throws -> Data? {
    let stream = delivered
    return try await withThrowingTaskGroup(of: Data?.self) { group in
      group.addTask {
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
      }
      group.addTask {
        try await Task.sleep(for: .seconds(5))
        throw MeshScaleError.sessionFailed("no packet arrived within five seconds")
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
  }
}
