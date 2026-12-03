import Crypto
import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix

/// The signal server: every online peer holds one TCP stream here. Peers
/// register their public key with `hello`, then `envelope` messages are
/// forwarded verbatim to the addressed peer — the server routes on the
/// recipient's public key and cannot read the payloads.
public final class SignalServer: @unchecked Sendable {
  /// Live connection table: peer public key → channel.
  private let registry = ConnectionRegistry()
  private var channel: (any Channel)?

  public init() {}

  public func bind(on group: any EventLoopGroup, host: String, port: Int) async throws {
    let registry = self.registry
    channel = try await ServerBootstrap(group: group)
      .serverChannelOption(ChannelOptions.backlog, value: 64)
      .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
      .childChannelInitializer { child in
        SignalCodec.install(on: child) { message, channel in
          Task { await Self.handle(message, on: channel, registry: registry) }
        }
      }
      .childChannelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
      .bind(host: host, port: port)
      .get()
    #log(.info, "signal server listening", in: "meshscale.signal") {
      "address" => "\(host):\(port)"
    }
  }

  private static func handle(
    _ message: SignalMessage, on channel: any Channel,
    registry: ConnectionRegistry
  ) async {
    switch message.kind {
    case .hello:
      guard let peerID = message.peerID, let publicKey = message.publicKey else {
        await writeError("hello needs peerID and publicKey", on: channel)
        return
      }
      // Claims are cheap; registration waits for proof. The challenge is
      // per-connection and single-use — a proof never replays elsewhere.
      let (challenge, ephemeral) = PossessionProof.makeChallenge()
      await registry.beginPending(
        publicKey, channel: channel, challenge: challenge, ephemeral: ephemeral)
      channel.closeFuture.whenComplete { _ in
        Task { await registry.unregister(publicKey, channel: channel) }
      }
      do {
        try await SignalCodec.write(.challenge(challenge), on: channel)
      } catch {
        #log(.notice, "could not challenge peer", in: "meshscale.signal") {
          "error" => "\(error)"
        }
      }
      #log(.debug, "peer subscribed to signal", in: "meshscale.signal") {
        "peer" => peerID.rawValue
      }
    case .proof:
      guard let proof = message.proof else {
        await writeError("proof message needs its mac", on: channel)
        return
      }
      do {
        if try await registry.prove(proof, on: channel) {
          #log(.debug, "peer proved its key", in: "meshscale.signal") {}
        } else {
          await writeError("proof did not verify", on: channel)
        }
      } catch {
        await writeError("proof did not verify", on: channel)
      }
    case .envelope:
      guard await registry.isProven(channel) else {
        await writeError("prove your key first", on: channel)
        return
      }
      guard let envelope = message.envelope else {
        await writeError("envelope message needs an envelope", on: channel)
        return
      }
      guard let recipient = await registry.channel(for: envelope.to) else {
        await writeError("recipient not online", on: channel)
        return
      }
      do {
        try await SignalCodec.write(.forward(envelope), on: recipient)
      } catch {
        #log(.notice, "envelope forward failed", in: "meshscale.signal") {
          "error" => "\(error)"
        }
      }
    case .error, .challenge:
      break
    }
  }

  private static func writeError(_ text: String, on channel: any Channel) async {
    do {
      try await SignalCodec.write(.error(text), on: channel)
    } catch {
      #log(.notice, "could not report signal error to peer", in: "meshscale.signal") {
        "error" => "\(error)"
      }
    }
  }

  /// Whether a key holds a proven registration — the test seam the
  /// impostor suite asserts through.
  func registrationExists(for publicKey: WireGuardPublicKey) async -> Bool {
    await registry.channel(for: publicKey) != nil
  }

  /// Returns when the listener closes — what the daemon waits on.
  public func waitUntilClosed() async throws {
    try await channel?.closeFuture.get()
  }

  public func close() async throws {
    try await channel?.close()
  }
}

/// The server's online table. Channels are NIO objects — thread-safe to
/// write from anywhere. A connection is pending from `hello` until its
/// proof verifies; only proven keys route envelopes.
actor ConnectionRegistry {
  private var channels: [WireGuardPublicKey: any Channel] = [:]
  private var pending: [ObjectIdentifier:
    (publicKey: WireGuardPublicKey, challenge: PossessionProof.Challenge,
     ephemeral: Curve25519.KeyAgreement.PrivateKey)] = [:]
  /// Proven connections by identity — envelope routing checks membership
  /// in constant time, never a scan of the table.
  private var proven: Set<ObjectIdentifier> = []

  func beginPending(
    _ publicKey: WireGuardPublicKey, channel: any Channel,
    challenge: PossessionProof.Challenge,
    ephemeral: Curve25519.KeyAgreement.PrivateKey
  ) {
    pending[ObjectIdentifier(channel)] = (publicKey, challenge, ephemeral)
  }

  /// Verifies a connection's proof. On success the claimed key is
  /// registered and the answer is `true`; a wrong proof answers `false`
  /// and the connection stays pending — it routes nothing.
  func prove(_ proof: Data, on channel: any Channel) throws -> Bool {
    let id = ObjectIdentifier(channel)
    guard let entry = pending[id] else { return false }
    guard try PossessionProof.verify(
      proof, challenge: entry.challenge,
      ephemeral: entry.ephemeral, claimedPublicKey: entry.publicKey)
    else { return false }
    pending[id] = nil
    proven.insert(id)
    channels[entry.publicKey] = channel
    return true
  }

  func isProven(_ channel: any Channel) -> Bool {
    proven.contains(ObjectIdentifier(channel))
  }

  /// A closing channel gives up only what IT holds: the registration if
  /// it is the registered channel, the pending entry if it is the pending
  /// one. An impostor's dropped connection never evicts the real peer.
  func unregister(_ publicKey: WireGuardPublicKey, channel: any Channel) {
    let id = ObjectIdentifier(channel)
    if let registered = channels[publicKey], ObjectIdentifier(registered) == id {
      channels.removeValue(forKey: publicKey)
    }
    pending[id] = nil
    proven.remove(id)
  }

  func channel(for publicKey: WireGuardPublicKey) -> (any Channel)? {
    channels[publicKey]
  }
}
