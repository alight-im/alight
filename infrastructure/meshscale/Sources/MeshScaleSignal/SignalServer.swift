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
      await registry.register(publicKey, channel: channel)
      #log(.debug, "peer subscribed to signal", in: "meshscale.signal") {
        "peer" => peerID.rawValue
      }
      channel.closeFuture.whenComplete { _ in
        Task { await registry.unregister(publicKey) }
      }
    case .envelope:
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
    case .error:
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

  /// Returns when the listener closes — what the daemon waits on.
  public func waitUntilClosed() async throws {
    try await channel?.closeFuture.get()
  }

  public func close() async throws {
    try await channel?.close()
  }
}

/// The server's online table. Channels are NIO objects — thread-safe to
/// write from anywhere.
actor ConnectionRegistry {
  private var channels: [WireGuardPublicKey: any Channel] = [:]

  func register(_ publicKey: WireGuardPublicKey, channel: any Channel) {
    channels[publicKey] = channel
  }

  func unregister(_ publicKey: WireGuardPublicKey) {
    channels.removeValue(forKey: publicKey)
  }

  func channel(for publicKey: WireGuardPublicKey) -> (any Channel)? {
    channels[publicKey]
  }
}
