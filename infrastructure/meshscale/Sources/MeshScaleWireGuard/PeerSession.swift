import Foundation
import KwiftLog
import MeshScaleCore

/// One peer's WireGuard state: its config, its transport sessions, the
/// pending handshake (if any) and a small queue of outbound packets
/// waiting for the first handshake to land. Owned by the engine, which is
/// the only caller.
///
/// Like WireGuard's keypairs, a peer holds a few sessions at once: the
/// newest sends, and every recent one still receives, by its index. Two
/// handshakes can cross (both sides initiating at the same moment) and
/// leave each side's newest session a different one; each side can still
/// open what the other sends.
actor PeerSession {
  private let transport: any WireGuardTransport
  private(set) var config: PeerConfig
  /// Every session still accepted inbound, oldest first. Each session
  /// lives here once: its send counter and replay window are one value.
  private var sessions: [TransportSession] = []
  /// The session outbound packets use, by our index: the most recently
  /// installed.
  private var currentIndex: UInt32?
  /// Datagrams held while a handshake is in flight; flushed on install.
  private var queued: [Data] = []
  private var handshakeInFlight = false
  private var failedAttempts = 0
  private var lastAttemptAt = Date.distantPast
  /// Endpoint the last successful handshake or datagram came from.
  private var endpoint: Endpoint?
  private var bytesSent: UInt64 = 0
  private var bytesReceived: UInt64 = 0
  private var lastHandshakeAt: Date?
  private var lastSentAt = Date.distantPast

  private static let maximumQueuedPackets = 32
  /// Sessions kept for receiving: the current one and two before it.
  static let receivingSessions = 3

  init(config: PeerConfig, transport: any WireGuardTransport) {
    self.config = config
    self.transport = transport
  }

  var stableAllowedIPs: [IPPrefix] { config.allowedIPs }
  var stableConfig: PeerConfig { config }

  func updateConfig(_ config: PeerConfig) {
    self.config = config
  }

  func updateEndpoints(_ endpoints: [Endpoint]) {
    config.endpoints = endpoints
    if !endpoints.isEmpty { endpoint = endpoints[0] }
  }

  /// Outbound path: seal and send on the current session, starting a
  /// re-key alongside when it is due; or queue and handshake when there is
  /// no usable session.
  func sendOutbound(
    _ packet: Data, initiatingVia engine: UserspaceWireGuardEngine
  ) async throws {
    if let slot = currentSlot, !sessions[slot].isExpired, let endpoint {
      if sessions[slot].needsRekey { await startHandshake(via: engine) }
      let datagram = try seal(packet, inSlot: slot)
      try await send(datagram, to: endpoint)
      bytesSent += UInt64(packet.count)
      lastSentAt = Date()
      return
    }
    queue(packet)
    await startHandshake(via: engine)
  }

  /// Where the current session sits in `sessions`.
  private var currentSlot: Int? {
    currentIndex.flatMap { index in sessions.firstIndex { $0.localIndex == index } }
  }

  /// Seals with the session in `slot`, advancing its counter in place.
  /// Synchronous, so no other call can interleave between the counter's
  /// use and its write-back.
  private func seal(_ packet: Data, inSlot slot: Int) throws -> Data {
    var session = sessions[slot]
    let datagram = try session.seal(packet)
    sessions[slot] = session
    return datagram
  }

  /// Begins a handshake unless one is already in flight and recent.
  private func startHandshake(via engine: UserspaceWireGuardEngine) async {
    guard !handshakeInFlight || Date().timeIntervalSince(lastAttemptAt) > Rekey.attemptInterval else { return }
    handshakeInFlight = true
    lastAttemptAt = Date()
    await engine.beginHandshake(
      for: config.publicKey, at: config.endpoints,
      presharedKey: config.presharedKey)
  }

  /// Installs a completed session as the current one and flips in any
  /// endpoint we just learned. Queued packets wait for ``flushQueued()``,
  /// which the engine calls once the peer can open them. Returns the
  /// indices of sessions no longer kept, for the engine to forget.
  func install(
    session newSession: TransportSession, learnedEndpoint: Endpoint?
  ) -> [UInt32] {
    sessions.append(newSession)
    currentIndex = newSession.localIndex
    var evicted: [UInt32] = []
    while sessions.count > Self.receivingSessions {
      evicted.append(sessions.removeFirst().localIndex)
    }
    if let learnedEndpoint { endpoint = learnedEndpoint }
    handshakeInFlight = false
    failedAttempts = 0
    lastHandshakeAt = Date()
    return evicted
  }

  /// Seals and sends the packets held while the handshake was in flight.
  func flushQueued() async {
    let pending = queued
    queued = []
    for packet in pending {
      do {
        guard let slot = currentSlot else { break }
        let datagram = try seal(packet, inSlot: slot)
        if let endpoint { try await send(datagram, to: endpoint) }
        bytesSent += UInt64(packet.count)
      } catch {
        #log(.notice, "failed flushing queued packet", in: "meshscale.wg") {
          "error" => "\(error)"
          "peer" => config.publicKey.description
        }
      }
    }
  }

  /// Opens an inbound transport datagram with the session its receiver
  /// index names; the engine writes the plaintext to the tunnel device.
  func open(_ datagram: TransportDatagram, learnedEndpoint: Endpoint) async throws -> Data {
    guard let slot = sessions.firstIndex(where: { $0.localIndex == datagram.receiver }) else {
      throw MeshScaleError.sessionFailed("no session for datagram")
    }
    var session = sessions[slot]
    guard !session.isExpired else {
      throw MeshScaleError.sessionFailed("datagram on an expired session")
    }
    let packet = try session.open(datagram)
    sessions[slot] = session
    endpoint = learnedEndpoint  // roaming: follow the peer's latest source
    bytesReceived += UInt64(packet.count)
    return packet
  }

  /// The engine's periodic pass: rekey old sessions, keepalive NATted
  /// peers, time out dead handshakes.
  func tick(engine: UserspaceWireGuardEngine) async {
    // The initiator re-keys an aging session while it still carries
    // traffic; the old one keeps working until the new one lands.
    if let slot = currentSlot, sessions[slot].needsRekey, !handshakeInFlight {
      await startHandshake(via: engine)
      return
    }
    sessions.removeAll { $0.isExpired }
    if handshakeInFlight,
      Date().timeIntervalSince(lastAttemptAt) > Rekey.attemptInterval
    {
      failedAttempts += 1
      lastAttemptAt = Date()
      if failedAttempts >= Rekey.maximumAttempts {
        handshakeInFlight = false
        failedAttempts = 0
        await engine.peerUnreachable(config.publicKey)
        return
      }
      await engine.beginHandshake(
        for: config.publicKey, at: config.endpoints,
        presharedKey: config.presharedKey)
    }
    // Persistent keepalive: an empty transport datagram keeps NATs open.
    if let keepalive = config.persistentKeepalive, let slot = currentSlot,
      let endpoint,
      Date().timeIntervalSince(lastSentAt) > TimeInterval(keepalive)
    {
      do {
        let datagram = try seal(Data(), inSlot: slot)
        lastSentAt = Date()
        try await send(datagram, to: endpoint)
      } catch {
        #log(.debug, "keepalive failed", in: "meshscale.wg") {
          "error" => "\(error)"
          "peer" => config.publicKey.description
        }
      }
    }
  }

  private func send(_ datagram: Data, to endpoint: Endpoint) async throws {
    try await transport.send(datagram, to: endpoint)
  }

  private func queue(_ packet: Data) {
    if queued.count >= Self.maximumQueuedPackets { queued.removeFirst() }
    queued.append(packet)
  }

  func snapshot() -> EnginePeerSnapshot {
    EnginePeerSnapshot(
      publicKey: config.publicKey, endpoint: endpoint,
      viaRelay: false, lastHandshakeAt: lastHandshakeAt,
      bytesSent: bytesSent, bytesReceived: bytesReceived)
  }
}
