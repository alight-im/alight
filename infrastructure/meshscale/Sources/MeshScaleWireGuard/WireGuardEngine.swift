import Foundation
import MeshScaleCore

/// One peer as the engine configures it — built from the network map.
public struct PeerConfig: Sendable, Hashable {
  public var publicKey: WireGuardPublicKey
  /// The peer's overlay address — its AllowedIPs entry.
  public var address: MeshAddress
  /// Extra prefixes this peer routes (external routes through a gateway).
  public var extraAllowedIPs: [IPPrefix]
  /// Last endpoints the control plane or signal channel reported.
  public var endpoints: [Endpoint]
  public var presharedKey: PresharedKey?
  /// Seconds between keepalives when behind NAT; nil disables.
  public var persistentKeepalive: Int?

  public init(
    publicKey: WireGuardPublicKey, address: MeshAddress,
    extraAllowedIPs: [IPPrefix] = [], endpoints: [Endpoint] = [],
    presharedKey: PresharedKey? = nil, persistentKeepalive: Int? = nil
  ) {
    self.publicKey = publicKey
    self.address = address
    self.extraAllowedIPs = extraAllowedIPs
    self.endpoints = endpoints
    self.presharedKey = presharedKey
    self.persistentKeepalive = persistentKeepalive
  }

  /// The full AllowedIPs set for this peer: its own address as a host
  /// route, plus what it routes for others.
  public var allowedIPs: [IPPrefix] {
    [IPPrefix(network: address, prefixLength: 128)] + extraAllowedIPs
  }
}

/// The boundary between the engine and the kernel: a TUN device, a
/// NetworkExtension packet flow, wireguard-nt, or a test harness. Anything
/// that can read and write whole IP packets satisfies it.
public protocol TunnelDevice: Sendable {
  /// Outbound IP packets the OS wants delivered into the mesh.
  var packets: any AsyncSequence<Data, Never> & Sendable { get }
  /// Delivers an inbound IP packet to the OS.
  func write(_ packet: Data) async throws
  /// Applies the mesh's interface address and routes. Called once at
  /// bring-up and again whenever the route set changes.
  func configure(address: MeshAddress, routes: [IPPrefix]) async throws
}

/// Where a WireGuard datagram goes when it leaves the device: a real UDP
/// socket, or a relay session as the NAT-traversal fallback.
public protocol WireGuardTransport: Sendable {
  /// Sends an encrypted WireGuard message toward `endpoint`.
  func send(_ datagram: Data, to endpoint: Endpoint) async throws
}

/// Events the engine reports upward — the agent turns them into status.
public enum EngineEvent: Sendable {
  /// A session completed its first handshake (or re-established).
  case peerConnected(WireGuardPublicKey)
  /// A session's handshake attempts timed out.
  case peerUnreachable(WireGuardPublicKey)
  /// An inbound datagram came from a key that isn't an enrolled peer.
  case unknownPeer(WireGuardPublicKey)
}

/// The WireGuard data plane. The userspace engine implements this over NIO
/// UDP; platform engines (NetworkExtension on Apple OSes, wireguard-nt on
/// Windows, kernel WireGuard where available) satisfy the same contract so
/// the agent never sees the difference.
public protocol WireGuardEngine: Sendable {
  /// Applies the peer set — sessions rotate in and out to match.
  func updatePeers(_ peers: [PeerConfig]) async throws
  /// Records fresh endpoint candidates for a peer, from the signal channel
  /// or a management endpoint update.
  func updateEndpoints(_ publicKey: WireGuardPublicKey, endpoints: [Endpoint]) async throws
  /// Sends an outbound packet that arrived on the tunnel device. The engine
  /// looks the destination up by AllowedIPs, drives the handshake if there
  /// is no live session, seals and sends.
  func handleOutbound(_ packet: Data) async throws
  /// Status snapshots for `meshscale status`.
  func peerSnapshot(_ publicKey: WireGuardPublicKey) async -> EnginePeerSnapshot?
  /// Lifecycle.
  func run() async throws
  func close() async
}

/// What `meshscale status` prints per peer.
public struct EnginePeerSnapshot: Sendable {
  public var publicKey: WireGuardPublicKey
  public var endpoint: Endpoint?
  /// Whether transport was via a relay rather than direct UDP.
  public var viaRelay: Bool
  public var lastHandshakeAt: Date?
  public var bytesSent: UInt64
  public var bytesReceived: UInt64

  public init(
    publicKey: WireGuardPublicKey, endpoint: Endpoint? = nil,
    viaRelay: Bool = false, lastHandshakeAt: Date? = nil,
    bytesSent: UInt64 = 0, bytesReceived: UInt64 = 0
  ) {
    self.publicKey = publicKey
    self.endpoint = endpoint
    self.viaRelay = viaRelay
    self.lastHandshakeAt = lastHandshakeAt
    self.bytesSent = bytesSent
    self.bytesReceived = bytesReceived
  }
}
