import Crypto
import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix

/// The relay server: the NAT-traversal fallback. Two peers that cannot
/// open a direct UDP path both connect here; `packet` frames addressed to
/// a peer ID arrive at its channel as `delivered` frames carrying the
/// sender's ID. Everything inside the frames stays WireGuard-encrypted —
/// the relay sees metadata only.
public final class RelayServer: @unchecked Sendable {
  private let registry = RelayRegistry()
  private var channel: (any Channel)?

  /// `tls` wraps accepted connections when present — production relays
  /// terminate TLS so the packet metadata isn't legible on the wire.
  public init() {}

  public func bind(on group: any EventLoopGroup, host: String, port: Int) async throws {
    let registry = self.registry
    channel = try await ServerBootstrap(group: group)
      .serverChannelOption(ChannelOptions.backlog, value: 64)
      .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
      .childChannelInitializer { child in
        RelayCodec.install(on: child) { frame, channel in
          Task { await Self.handle(frame, on: channel, registry: registry) }
        }
      }
      .childChannelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
      .bind(host: host, port: port)
      .get()
    #log(.info, "relay server listening", in: "meshscale.relay") {
      "address" => "\(host):\(port)"
    }
  }

  private static func handle(
    _ frame: RelayFrame, on channel: any Channel,
    registry: RelayRegistry
  ) async {
    switch frame {
    case .hello(let peerID, let publicKey):
      // Claims are cheap; binding waits for proof of possession, exactly
      // as signal registration does — the same attack lives here.
      let (challenge, ephemeral) = PossessionProof.makeChallenge()
      await registry.beginPending(
        peerID, publicKey: publicKey, channel: channel,
        challenge: challenge, ephemeral: ephemeral)
      channel.closeFuture.whenComplete { _ in
        Task { await registry.unregister(peerID, channel: channel) }
      }
      await write(
        .challenge(
          ephemeralPublicKey: challenge.ephemeralPublicKey, nonce: challenge.nonce),
        on: channel)
      #log(.debug, "peer bound to relay", in: "meshscale.relay") {
        "peer" => peerID.rawValue
      }
    case .proof(let mac):
      do {
        if try await registry.prove(mac, on: channel) {
          #log(.debug, "relay peer proved its key", in: "meshscale.relay") {}
        } else {
          await write(.error("proof did not verify"), on: channel)
        }
      } catch {
        await write(.error("proof did not verify"), on: channel)
      }
    case .packet(let to, let data):
      guard await registry.isProven(channel) else {
        await write(.error("prove your key first"), on: channel)
        return
      }
      guard let sender = await registry.peerID(for: channel) else {
        await write(.error("send hello first"), on: channel)
        return
      }
      guard let recipient = await registry.channel(for: to) else {
        await write(.error("recipient not bound"), on: channel)
        return
      }
      do {
        try await RelayCodec.write(.delivered(from: sender, data: data), on: recipient)
      } catch {
        #log(.notice, "relay forward failed", in: "meshscale.relay") {
          "error" => "\(error)"
        }
      }
    case .ping:
      await write(.pong, on: channel)
    case .delivered, .pong, .error, .challenge:
      // Server never receives these.
      break
    }
  }

  private static func write(_ frame: RelayFrame, on channel: any Channel) async {
    do {
      try await RelayCodec.write(frame, on: channel)
    } catch {
      #log(.notice, "could not write relay frame", in: "meshscale.relay") {
        "error" => "\(error)"
      }
    }
  }

  /// Whether a key holds a proven binding — the test seam.
  func bindingExists(for publicKey: WireGuardPublicKey) async -> Bool {
    await registry.bindingExists(for: publicKey)
  }

  /// Returns when the listener closes — what the daemon waits on.
  public func waitUntilClosed() async throws {
    try await channel?.closeFuture.get()
  }

  public func close() async throws {
    try await channel?.close()
  }
}

/// The relay's bound-peer table. A connection is pending from `hello`
/// until its proof verifies; only proven peers send or receive packets.
actor RelayRegistry {
  private var channelsByPeer: [PeerID: any Channel] = [:]
  private var peersByChannel: [ObjectIdentifier: (PeerID, WireGuardPublicKey)] = [:]
  private var pending: [ObjectIdentifier:
    (peerID: PeerID, publicKey: WireGuardPublicKey,
     challenge: PossessionProof.Challenge,
     ephemeral: Curve25519.KeyAgreement.PrivateKey)] = [:]
  private var proven: Set<ObjectIdentifier> = []

  func beginPending(
    _ peerID: PeerID, publicKey: WireGuardPublicKey, channel: any Channel,
    challenge: PossessionProof.Challenge,
    ephemeral: Curve25519.KeyAgreement.PrivateKey
  ) {
    pending[ObjectIdentifier(channel)] = (peerID, publicKey, challenge, ephemeral)
  }

  /// Verifies a connection's proof. On success the peer is bound and the
  /// answer is `true`; a wrong proof answers `false` and the connection
  /// routes nothing.
  func prove(_ proof: Data, on channel: any Channel) throws -> Bool {
    let id = ObjectIdentifier(channel)
    guard let entry = pending[id] else { return false }
    guard try PossessionProof.verify(
      proof, challenge: entry.challenge,
      ephemeral: entry.ephemeral, claimedPublicKey: entry.publicKey)
    else { return false }
    pending[id] = nil
    proven.insert(id)
    channelsByPeer[entry.peerID] = channel
    peersByChannel[id] = (entry.peerID, entry.publicKey)
    return true
  }

  func isProven(_ channel: any Channel) -> Bool {
    proven.contains(ObjectIdentifier(channel))
  }

  /// A closing channel gives up only what IT holds — an impostor's
  /// dropped connection never evicts the real peer.
  func unregister(_ peerID: PeerID, channel: any Channel) {
    let id = ObjectIdentifier(channel)
    if let registered = channelsByPeer[peerID], ObjectIdentifier(registered) == id {
      channelsByPeer.removeValue(forKey: peerID)
      peersByChannel.removeValue(forKey: id)
    }
    pending[id] = nil
    proven.remove(id)
  }

  func channel(for peerID: PeerID) -> (any Channel)? {
    channelsByPeer[peerID]
  }

  func peerID(for channel: any Channel) -> PeerID? {
    peersByChannel[ObjectIdentifier(channel)]?.0
  }

  func bindingExists(for publicKey: WireGuardPublicKey) -> Bool {
    peersByChannel.values.contains { $0.1 == publicKey }
  }
}
