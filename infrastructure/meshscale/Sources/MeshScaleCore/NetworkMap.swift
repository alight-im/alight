import Foundation

/// Magic DNS configuration the control plane pushes with each map.
public struct DNSConfig: Sendable, Hashable, Codable {
  /// The zone peer names live under — `mesh` by default, or a TCS-scoped
  /// zone like `acme.mesh.tcs`.
  public var zone: String
  /// Upstream resolvers non-mesh queries forward to.
  public var upstreams: [String]
  /// Whether the agent should claim the system resolver for the zone.
  public var matchSystemResolver: Bool

  public init(zone: String = "mesh", upstreams: [String] = [], matchSystemResolver: Bool = true) {
    self.zone = zone
    self.upstreams = upstreams
    self.matchSystemResolver = matchSystemResolver
  }
}

/// An external route into the mesh: `prefix` is reachable from outside via
/// `gatewayPeer`. This is how a Mac behind CGNAT becomes reachable from the
/// public Internet — a TCS edge PoP (or any peer with a public address)
/// advertises the route, management folds it into every map, and peers who
/// own the prefix accept inbound flows the gateway forwards.
public struct ExternalRoute: Sendable, Hashable, Codable {
  /// The peer carrying traffic for this prefix.
  public var gatewayPeer: PeerID
  /// The externally reachable prefix the gateway forwards for.
  public var prefix: IPPrefix
  /// Where the prefix is announced — `tcs-edge` for a TCS PoP, `lan` for a
  /// device sharing its local network.
  public var via: String

  public init(gatewayPeer: PeerID, prefix: IPPrefix, via: String) {
    self.gatewayPeer = gatewayPeer
    self.prefix = prefix
    self.via = via
  }
}

/// Access policy between peers. The engine enforces it on the receive path:
/// a packet is accepted only when a matching rule allows the flow.
public struct ACL: Sendable, Hashable, Codable {
  /// Peers matched by label or `"*"`.
  public var from: [String]
  public var to: [String]
  /// Allowed destination ports; empty means all.
  public var ports: [Int]

  public init(from: [String] = ["*"], to: [String] = ["*"], ports: [Int] = []) {
    self.from = from
    self.to = to
    self.ports = ports
  }

  /// The open default a fresh mesh runs with.
  public static let allowAll = ACL()
}

/// Everything a peer needs to configure itself: the full peer list, DNS,
/// routes and policy, stamped with a monotonically increasing serial so a
/// peer can long-poll the control plane for changes.
public struct NetworkMap: Sendable, Hashable, Codable {
  public var serial: UInt64
  public var peers: [Peer]
  public var dns: DNSConfig
  public var routes: [ExternalRoute]
  public var acls: [ACL]

  public init(
    serial: UInt64, peers: [Peer], dns: DNSConfig,
    routes: [ExternalRoute] = [], acls: [ACL] = [.allowAll]
  ) {
    self.serial = serial
    self.peers = peers
    self.dns = dns
    self.routes = routes
    self.acls = acls
  }

  /// The map from one peer's vantage point — every peer but itself.
  public func remotePeers(for peerID: PeerID) -> [Peer] {
    peers.filter { $0.id != peerID }
  }
}
