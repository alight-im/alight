import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix

/// The userspace WireGuard engine: a NIO UDP socket plus one
/// ``PeerSession`` per configured peer. Platform engines sit behind the
/// same ``WireGuardEngine`` protocol — this is the reference
/// implementation every OS without kernel WireGuard can run, including
/// Tessera's early builds.
///
/// The engine is also its own ``WireGuardTransport``: sessions send
/// through it, and it picks the path — the bound UDP socket today, a relay
/// session when NAT traversal demands one.
public actor UserspaceWireGuardEngine {
  /// Engine events (peer connected, unreachable, unknown-key datagrams).
  public let events: AsyncStream<EngineEvent>

  private let privateKey: WireGuardPrivateKey
  private let tunnel: any TunnelDevice
  private let eventLoopGroup: any EventLoopGroup
  private let listenHost: String
  private let listenPort: Int
  private var socket: UDPSocket?

  private var sessions: [WireGuardPublicKey: PeerSession] = [:]
  /// Config mirror for the synchronous lookups handshakes need.
  private var configs: [WireGuardPublicKey: PeerConfig] = [:]
  /// Inbound datagrams find their session by our index.
  private var sessionsByLocalIndex: [UInt32: WireGuardPublicKey] = [:]
  /// Pending initiator handshakes, keyed by our sender index.
  private var pending: [UInt32: (peer: WireGuardPublicKey, handshake: InitiatorHandshake)] = [:]
  /// Each peer's newest accepted initiation timestamp (TAI64N, big-endian,
  /// so byte order is time order). An initiation that isn't strictly newer
  /// is a replay, or the same initiation arriving over a second endpoint:
  /// answering it again would replace the session the first answer made.
  private var newestInitiation: [WireGuardPublicKey: Data] = [:]
  /// Longest-prefix routing table over the pool and advertised routes.
  private var routes: [(prefix: IPPrefix, peer: WireGuardPublicKey)] = []
  private var acls: [ACL] = [.allowAll]
  /// Rotating preshared keys by peer and hour. The pair-key broker keeps
  /// this warm for the current hour and the next; a responding handshake
  /// answers with the key of the hour the initiation's own timestamp falls
  /// in, so rotation boundaries never drop a handshake. A peer absent here
  /// uses its config's one static key, the classic WireGuard shape.
  private var rotatingKeys: [WireGuardPublicKey: [UInt64: PresharedKey]] = [:]

  /// Replace a peer's rotating keys. Only the live hours are kept — the
  /// acceptance window plus the next one, pre-distributed so the boundary
  /// never interrupts traffic — so the table never grows.
  public func updateRotatingKeys(_ keys: [UInt64: PresharedKey], for peer: WireGuardPublicKey) {
    let window = KeyRotation.acceptanceWindow()
    rotatingKeys[peer] = keys.filter {
      window.contains($0.key) || $0.key == window.upperBound + 1
    }
  }

  /// Forget a peer's rotating keys (it left the map).
  public func clearRotatingKeys(for peer: WireGuardPublicKey) {
    rotatingKeys[peer] = nil
  }

  /// What the rotating table holds for a peer — tests read the vertical
  /// through here: broker pull to engine table.
  func rotatingKeysForTesting(_ peer: WireGuardPublicKey) -> [UInt64: PresharedKey]? {
    rotatingKeys[peer]
  }

  /// The key a responding handshake uses for this initiation: the one
  /// belonging to the hour the initiation's own timestamp falls in,
  /// provided that hour is inside the acceptance window — anything else
  /// is a replay or a clock too broken to peer with, and the handshake
  /// must fail rather than answer with the wrong hour's key.
  func responderKey(for peer: WireGuardPublicKey, timestamp: Data) throws -> PresharedKey? {
    guard let hours = rotatingKeys[peer] else { return nil }
    guard let hour = KeyRotation.hour(ofTimestamp: timestamp),
      KeyRotation.acceptanceWindow().contains(hour),
      let key = hours[hour]
    else {
      throw MeshScaleError.cryptographicFailure("initiation hour outside the rotation window")
    }
    return key
  }
  private let eventContinuation: AsyncStream<EngineEvent>.Continuation
  private var lifecycleTask: Task<Void, Never>?

  public init(
    privateKey: WireGuardPrivateKey, tunnel: any TunnelDevice,
    eventLoopGroup: any EventLoopGroup, listenHost: String = "::",
    listenPort: Int = 0
  ) {
    self.privateKey = privateKey
    self.tunnel = tunnel
    self.eventLoopGroup = eventLoopGroup
    self.listenHost = listenHost
    self.listenPort = listenPort
    var continuation: AsyncStream<EngineEvent>.Continuation!
    self.events = AsyncStream { continuation = $0 }
    self.eventContinuation = continuation
  }

  /// Binds the UDP socket and supervises rekey/keepalive cadence. Returns
  /// when `close` is called.
  public func run() async throws {
    socket = try await UDPSocket.bind(
      on: eventLoopGroup, host: listenHost, port: listenPort
    ) { [weak self] data, endpoint in
      Task { await self?.receiveDatagram(data, from: endpoint) }
    }
    #log(.info, "wireguard engine bound", in: "meshscale.wg") {
      "port" => "\(socket?.localPort ?? 0)"
    }
    lifecycleTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .seconds(5))
        } catch is CancellationError {
          break
        } catch {
          break
        }
        await self?.tick()
      }
    }
    await lifecycleTask?.value
  }

  public func close() async {
    lifecycleTask?.cancel()
    eventContinuation.finish()
    if let socket {
      do {
        try await socket.close()
      } catch {
        #log(.notice, "error closing wireguard socket", in: "meshscale.wg") {
          "error" => "\(error)"
        }
      }
    }
  }

  /// The bound listen port — published to the signal channel as our
  /// reflexive candidate alongside observed addresses.
  public var localPort: Int { socket?.localPort ?? 0 }

  // MARK: - WireGuardEngine

  /// Applies the peer set — sessions are created and removed to match.
  public func updatePeers(_ peers: [PeerConfig]) async throws {
    var wanted = Set<WireGuardPublicKey>()
    for config in peers {
      wanted.insert(config.publicKey)
      if let session = sessions[config.publicKey] {
        await session.updateConfig(config)
      } else {
        sessions[config.publicKey] = PeerSession(config: config, transport: self)
      }
      configs[config.publicKey] = config
    }
    for publicKey in sessions.keys where !wanted.contains(publicKey) {
      sessions.removeValue(forKey: publicKey)
      configs.removeValue(forKey: publicKey)
    }
    routes = peers.flatMap { peer in
      peer.allowedIPs.map { (prefix: $0, peer: peer.publicKey) }
    }.sorted { $0.prefix.prefixLength > $1.prefix.prefixLength }
  }

  /// Replaces the inbound policy — from the network map's `acls`.
  public func updateACLs(_ acls: [ACL]) {
    self.acls = acls
  }

  /// Fresh endpoint candidates for a peer, from the signal channel or a
  /// management endpoint update.
  public func updateEndpoints(
    _ publicKey: WireGuardPublicKey, endpoints: [Endpoint]
  ) async throws {
    await sessions[publicKey]?.updateEndpoints(endpoints)
  }

  /// Outbound packet from the tunnel device: look the destination up by
  /// longest-prefix AllowedIPs and hand it to the owning session.
  public func handleOutbound(_ packet: Data) async throws {
    guard let destination = IPv6Destination(in: packet) else {
      #log(.debug, "dropping non-IPv6 outbound packet", in: "meshscale.wg")
      return
    }
    guard let route = routes.first(where: { $0.prefix.contains(destination.address) }),
      let session = sessions[route.peer]
    else {
      #log(.debug, "no route for outbound packet", in: "meshscale.wg") {
        "destination" => destination.description
      }
      return
    }
    try await session.sendOutbound(packet, initiatingVia: self)
  }

  /// Status for `meshscale status`.
  public func peerSnapshot(_ publicKey: WireGuardPublicKey) async -> EnginePeerSnapshot? {
    await sessions[publicKey]?.snapshot()
  }

  // MARK: - Datagram path

  /// Sends a WireGuard datagram — the ``WireGuardTransport`` sessions use.
  /// Endpoint selection picks the path: direct socket today, the relay
  /// channel when a peer is relay-only.
  public func send(_ datagram: Data, to endpoint: Endpoint) async throws {
    guard let socket else {
      throw MeshScaleError.tunnelUnavailable("engine socket not bound yet")
    }
    try await socket.send(datagram, to: endpoint)
  }

  /// Inbound datagram dispatch by message type. The UDP socket calls
  /// this; relay transports feed the same path with the relay's address
  /// as the remote endpoint.
  public func receiveDatagram(_ data: Data, from remote: Endpoint) async {
    guard data.count >= 8 else { return }
    switch data.loadLE32(0) {
    case WireGuardMessage.Kind.initiation.rawValue:
      await receiveInitiation(data, from: remote)
    case WireGuardMessage.Kind.response.rawValue:
      await receiveResponse(data, from: remote)
    case WireGuardMessage.Kind.cookieReply.rawValue:
      receiveCookieReply(data)
    case WireGuardMessage.Kind.transport.rawValue:
      await receiveTransport(data, from: remote)
    default:
      break
    }
  }

  private func receiveInitiation(_ data: Data, from remote: Endpoint) async {
    guard let initiation = HandshakeInitiation(parsing: data) else { return }
    var attemptedInitiator: WireGuardPublicKey?
    do {
      let result = try ResponderHandshake(localStatic: privateKey)
        .consume(initiation) { initiator, timestamp in
          attemptedInitiator = initiator
          guard let config = configs[initiator] else {
            throw MeshScaleError.unauthorized("unenrolled initiator key")
          }
          if rotatingKeys[initiator] != nil {
            return try responderKey(for: initiator, timestamp: timestamp)
          }
          return config.presharedKey
        }
      guard let session = sessions[result.initiator] else { return }
      if let newest = newestInitiation[result.initiator],
        !newest.lexicographicallyPrecedes(result.timestamp)
      {
        #log(.debug, "dropped a stale or repeated initiation", in: "meshscale.wg") {
          "peer" => result.initiator.description
          "remote" => remote.description
        }
        return
      }
      newestInitiation[result.initiator] = result.timestamp
      // The initiator's first data can follow our response immediately, so
      // the index and keys are in place before the response leaves, and our
      // own queued packets wait until after it: the initiator can only open
      // them once it has the response.
      sessionsByLocalIndex[result.response.sender] = result.initiator
      let evicted = await session.install(
        session: TransportSession(
          peerIndex: result.peerIndex, localIndex: result.response.sender,
          keys: result.keys, isInitiator: false),
        learnedEndpoint: remote)
      for index in evicted { sessionsByLocalIndex[index] = nil }
      try await send(result.response.serialize(), to: remote)
      await session.flushQueued()
      #log(.debug, "session established as responder", in: "meshscale.wg") {
        "peer" => result.initiator.description
        "remote" => remote.description
      }
      eventContinuation.yield(.peerConnected(result.initiator))
    } catch {
      #log(.notice, "rejected handshake initiation", in: "meshscale.wg") {
        "error" => "\(error)"
        "remote" => remote.description
      }
      if let attemptedInitiator, configs[attemptedInitiator] == nil {
        eventContinuation.yield(.unknownPeer(attemptedInitiator))
      }
    }
  }

  private func receiveResponse(_ data: Data, from remote: Endpoint) async {
    guard let response = HandshakeResponse(parsing: data),
      let entry = pending.removeValue(forKey: response.receiver)
    else { return }
    do {
      var handshake = entry.handshake
      let result = try handshake.consume(response)
      guard let session = sessions[entry.peer] else { return }
      // Mapped before the queued packets go out: replies to them may come
      // straight back.
      sessionsByLocalIndex[response.receiver] = entry.peer
      let evicted = await session.install(
        session: TransportSession(
          peerIndex: result.peerIndex, localIndex: response.receiver,
          keys: result.keys, isInitiator: true),
        learnedEndpoint: remote)
      for index in evicted { sessionsByLocalIndex[index] = nil }
      await session.flushQueued()
      #log(.debug, "session established as initiator", in: "meshscale.wg") {
        "peer" => entry.peer.description
        "remote" => remote.description
      }
      eventContinuation.yield(.peerConnected(entry.peer))
    } catch {
      #log(.notice, "handshake response rejected", in: "meshscale.wg") {
        "error" => "\(error)"
        "peer" => entry.peer.description
      }
      eventContinuation.yield(.peerUnreachable(entry.peer))
    }
  }

  /// A cookie reply re-arms the pending handshake's `mac2` for its retry.
  private func receiveCookieReply(_ data: Data) {
    guard let reply = CookieReply(parsing: data),
      var entry = pending[reply.receiver]
    else { return }
    do {
      try entry.handshake.applyCookieReply(reply)
      pending[reply.receiver] = entry
    } catch {
      #log(.notice, "cookie reply rejected", in: "meshscale.wg") {
        "error" => "\(error)"
      }
    }
  }

  private func receiveTransport(_ data: Data, from remote: Endpoint) async {
    guard let datagram = TransportDatagram(parsing: data),
      let publicKey = sessionsByLocalIndex[datagram.receiver],
      let session = sessions[publicKey]
    else { return }
    do {
      let packet = try await session.open(datagram, learnedEndpoint: remote)
      // An empty plaintext is a keepalive: it refreshes the session and
      // the path but carries nothing for the kernel.
      guard !packet.isEmpty else { return }
      try await tunnel.write(packet)
    } catch {
      #log(.debug, "transport datagram dropped", in: "meshscale.wg") {
        "error" => "\(error)"
        "peer" => publicKey.description
      }
    }
  }

  // MARK: - PeerSession callbacks

  /// A session asks for a new initiation — first send, rekey, or retry.
  func beginHandshake(
    for publicKey: WireGuardPublicKey, at endpoints: [Endpoint],
    presharedKey: PresharedKey?
  ) async {
    // A rotating table entry wins over the config's static key: the
    // initiation is stamped now, so the current hour's key is the one the
    // responder — reading the hour back out of the timestamp — answers
    // with. The static config key is the fallback for peers outside the
    // rotating fleet.
    let effective = rotatingKeys[publicKey]?[KeyRotation.hour()] ?? presharedKey
    var handshake = InitiatorHandshake(
      localStatic: privateKey, remoteStatic: publicKey, presharedKey: effective)
    do {
      let initiation = try handshake.makeInitiation()
      pending[handshake.localIndex] = (peer: publicKey, handshake: handshake)
      #log(.debug, "initiating handshake", in: "meshscale.wg") {
        "peer" => publicKey.description
        "endpoints" => endpoints.map(\.description).joined(separator: ",")
      }
      for endpoint in endpoints {
        try await send(initiation.serialize(), to: endpoint)
      }
    } catch {
      #log(.notice, "could not start handshake", in: "meshscale.wg") {
        "error" => "\(error)"
        "peer" => publicKey.description
      }
    }
  }

  /// A session's handshake attempts timed out.
  func peerUnreachable(_ publicKey: WireGuardPublicKey) {
    eventContinuation.yield(.peerUnreachable(publicKey))
  }

  /// Periodic pass over every session: rekey, keepalive, timeouts.
  private func tick() async {
    for session in sessions.values {
      await session.tick(engine: self)
    }
  }
}

/// The WireGuard whitepaper's rekey cadence.
enum Rekey {
  /// Retry a stalled handshake this often.
  static let attemptInterval: TimeInterval = 5
  /// Give up and declare the peer unreachable after this many failures.
  static let maximumAttempts = 6
}

/// The destination address of an IPv6 packet — header bytes 24..<40. The
/// mesh is IPv6 only, so anything else returns nil and is dropped.
struct IPv6Destination {
  let address: MeshAddress

  init?(in packet: Data) {
    guard packet.count >= 40, packet[packet.startIndex] >> 4 == 6,
      let address = MeshAddress(bytes: packet[(packet.startIndex + 24) ..< (packet.startIndex + 40)])
    else { return nil }
    self.address = address
  }
}

extension IPv6Destination: CustomStringConvertible {
  var description: String { address.description }
}

extension UserspaceWireGuardEngine: WireGuardEngine {}
extension UserspaceWireGuardEngine: WireGuardTransport {}
