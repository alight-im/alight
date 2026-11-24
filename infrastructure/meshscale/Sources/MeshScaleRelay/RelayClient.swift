import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix

/// The device side of a relay: connects, binds our peer identity, sends
/// `packet` frames, yields `delivered` ones. The agent wraps this in a
/// ``WireGuardTransport``-shaped adapter for relay-only peers — the
/// delivered WireGuard datagrams feed straight into the engine.
public actor RelayClient {
  private let endpoint: Endpoint
  private var privateKey: WireGuardPrivateKey?
  private var channel: (any Channel)?
  private let deliveryContinuation:
    AsyncStream<(from: PeerID, data: Data)>.Continuation
  private var keepaliveTask: Task<Void, Never>?

  /// `delivered` frames in arrival order — `(sender peerID, datagram)`.
  public nonisolated let delivered: AsyncStream<(from: PeerID, data: Data)>

  public init(endpoint: Endpoint) {
    self.endpoint = endpoint
    var continuation: AsyncStream<(from: PeerID, data: Data)>.Continuation!
    self.delivered = AsyncStream { continuation = $0 }
    self.deliveryContinuation = continuation
  }

  /// Connects and binds as `peerID` / `publicKey`.
  /// Connects and binds as `peerID` — proving possession of `privateKey`
  /// when the server challenges, as it does before routing anything.
  public func connect(
    on group: any EventLoopGroup, peerID: PeerID, privateKey: WireGuardPrivateKey
  ) async throws {
    let client = self
    self.privateKey = privateKey
    let connected = try await ClientBootstrap(group: group)
      .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
      .connect(host: endpoint.host, port: endpoint.port)
      .get()
    try await RelayCodec.install(on: connected) { frame, _ in
      Task { await client.receive(frame) }
    }.get()
    channel = connected
    try await RelayCodec.write(.hello(peerID: peerID, publicKey: privateKey.publicKey), on: connected)
    keepaliveTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .seconds(25))
        } catch is CancellationError {
          break
        } catch {
          break
        }
        guard let self else { break }
        await self.ping()
      }
    }
  }

  /// Sends a WireGuard datagram to another bound peer.
  public func send(_ datagram: Data, to peerID: PeerID) async throws {
    guard let channel else {
      throw MeshScaleError.sessionFailed("relay channel not connected")
    }
    try await RelayCodec.write(.packet(to: peerID, data: datagram), on: channel)
  }

  private func receive(_ frame: RelayFrame) {
    switch frame {
    case .delivered(let from, let data):
      deliveryContinuation.yield((from: from, data: data))
    case .error(let message):
      #log(.notice, "relay server reported error", in: "meshscale.relay") {
        "error" => message
      }
    case .challenge(let ephemeralPublicKey, let nonce):
      guard let privateKey, let channel else { return }
      Task {
        do {
          let answer = try PossessionProof.answer(
            PossessionProof.Challenge(ephemeralPublicKey: ephemeralPublicKey, nonce: nonce),
            proving: privateKey)
          try await RelayCodec.write(.proof(answer), on: channel)
        } catch {
          #log(.notice, "could not answer the relay challenge", in: "meshscale.relay") {
            "error" => "\(error)"
          }
        }
      }
    case .pong, .hello, .packet, .ping, .proof:
      break
    }
  }

  private func ping() async {
    guard let channel else { return }
    do {
      try await RelayCodec.write(.ping, on: channel)
    } catch {
      #log(.debug, "relay ping failed", in: "meshscale.relay") {
        "error" => "\(error)"
      }
    }
  }

  /// The socket address peers show as our endpoint when relaying — the
  /// relay itself. Used when another peer chooses this path.
  public nonisolated var endpointValue: Endpoint { endpoint }

  /// Whether the stream is usable.
  public var isConnected: Bool { channel?.isActive ?? false }

  public func close() async throws {
    keepaliveTask?.cancel()
    try await channel?.close()
    channel = nil
    deliveryContinuation.finish()
  }
}
