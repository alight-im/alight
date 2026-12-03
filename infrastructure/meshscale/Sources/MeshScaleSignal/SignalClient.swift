import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix

/// The device side of the signal channel: holds the TCP stream to the
/// signal server, registers with `hello`, and yields the sealed
/// envelopes other peers send us. Reconnect policy lives in the agent —
/// the client is one connection's lifecycle.
public actor SignalClient {
  private let endpoint: Endpoint
  private var privateKey: WireGuardPrivateKey?
  private var channel: (any Channel)?
  /// Envelopes delivered to the agent.
  private let envelopeContinuation: AsyncStream<SignalEnvelope>.Continuation
  /// Errors the server reported.
  private let errorContinuation: AsyncStream<String>.Continuation

  /// Incoming sealed envelopes, in arrival order.
  public nonisolated let envelopes: AsyncStream<SignalEnvelope>
  /// Server-side error messages, for diagnostics.
  public let serverErrors: AsyncStream<String>

  public init(endpoint: Endpoint) {
    self.endpoint = endpoint
    var envelopeContinuation: AsyncStream<SignalEnvelope>.Continuation!
    self.envelopes = AsyncStream { envelopeContinuation = $0 }
    self.envelopeContinuation = envelopeContinuation
    var errorContinuation: AsyncStream<String>.Continuation!
    self.serverErrors = AsyncStream { errorContinuation = $0 }
    self.errorContinuation = errorContinuation
  }

  /// Connects and subscribes as `peerID` — proving possession of
  /// `privateKey` when the server challenges, as it does before routing
  /// anything. The key never leaves the device; the proof is an
  /// ephemeral-DH answer good for this connection only.
  public func connect(
    on group: any EventLoopGroup, peerID: PeerID, privateKey: WireGuardPrivateKey
  ) async throws {
    let client = self
    self.privateKey = privateKey
    let connected = try await ClientBootstrap(group: group)
      .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
      .connect(host: endpoint.host, port: endpoint.port)
      .get()
    try await SignalCodec.install(on: connected) { message, _ in
      Task { await client.receive(message) }
    }.get()
    channel = connected
    try await SignalCodec.write(
      .hello(peerID: peerID, publicKey: privateKey.publicKey), on: connected)
  }

  /// Sends a sealed envelope toward another peer.
  public func send(_ envelope: SignalEnvelope) async throws {
    guard let channel else {
      throw MeshScaleError.sessionFailed("signal channel not connected")
    }
    try await SignalCodec.write(.forward(envelope), on: channel)
  }

  private func receive(_ message: SignalMessage) {
    switch message.kind {
    case .envelope:
      if let envelope = message.envelope {
        envelopeContinuation.yield(envelope)
      }
    case .error:
      if let text = message.message {
        errorContinuation.yield(text)
      }
    case .hello:
      break
    case .challenge:
      guard let challenge = message.challenge, let privateKey, let channel else { return }
      // receive is the codec's sync hop; the answer is one quick write.
      Task {
        do {
          let answer = try PossessionProof.answer(challenge, proving: privateKey)
          try await SignalCodec.write(.proof(answer), on: channel)
        } catch {
          self.errorContinuation.yield("could not answer the registration challenge: \(error)")
        }
      }
    case .proof:
      break
    }
  }

  /// Whether the stream is usable — the agent reconnects on `false`.
  public var isConnected: Bool { channel?.isActive ?? false }

  public func close() async throws {
    try await channel?.close()
    channel = nil
    envelopeContinuation.finish()
    errorContinuation.finish()
  }
}
