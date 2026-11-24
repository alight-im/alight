import Foundation

/// A peer's identity inside the control plane.
public struct PeerID: Sendable, Hashable, Codable, RawRepresentable, CustomStringConvertible {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init() {
    self.rawValue = UUID().uuidString.lowercased()
  }

  public var description: String { rawValue }
}

/// A UDP endpoint a peer was observed at, e.g. a NAT-mapped address.
/// `host` is an IP literal (IPv6 without brackets) or a host name.
public struct Endpoint: Sendable, Hashable, Codable, CustomStringConvertible {
  public var host: String
  public var port: Int

  public init(host: String, port: Int) {
    self.host = host
    self.port = port
  }

  /// Parses `host:port` or `[ipv6]:port`, tolerating a `tcp://` or
  /// `ws://` scheme in front.
  public init?(parsing text: some StringProtocol) {
    var rest = Substring(text.trimmingCharacters(in: .whitespaces))
    for scheme in ["tcp://", "ws://"] where rest.hasPrefix(scheme) { rest = rest.dropFirst(scheme.count) }
    let host: Substring, portText: Substring
    if rest.hasPrefix("[") {
      guard let close = rest.firstIndex(of: "]"), rest[rest.index(after: close)...].hasPrefix(":") else { return nil }
      host = rest[rest.index(after: rest.startIndex) ..< close]
      portText = rest[rest.index(close, offsetBy: 2)...]
    } else {
      guard let colon = rest.lastIndex(of: ":"), !rest[..<colon].contains(":") else { return nil }
      host = rest[..<colon]
      portText = rest[rest.index(after: colon)...]
    }
    guard !host.isEmpty, let port = Int(portText), (0 ... 65_535).contains(port) else { return nil }
    self.init(host: String(host), port: port)
  }

  /// `host:port`, with an IPv6 host in brackets.
  public var description: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
}

/// What the enrolling device reports about itself.
public struct PeerMetadata: Sendable, Hashable, Codable {
  /// `macos`, `ios`, `tvos`, `windows`, `linux` or `tessera`.
  public var platform: String
  public var osVersion: String
  public var hostname: String

  public init(platform: String, osVersion: String, hostname: String) {
    self.platform = platform
    self.osVersion = osVersion
    self.hostname = hostname
  }
}

/// A device in the mesh. The registry's record and the network map's view
/// of a peer are the same shape.
public struct Peer: Sendable, Hashable, Codable {
  public var id: PeerID
  /// The display name the owner gave the device.
  public var name: String
  /// The DNS label form of `name` — `dnsLabel.zone` is the peer's mesh name
  /// unless `dnsName` overrides it.
  public var dnsLabel: String
  /// A full Magic DNS name the peer was enrolled under, outside the zone:
  /// `tcs.us-east-1.control-plane.ab3k9`. Infrastructure peers get names
  /// chosen before they boot, so whatever reaches them is configured with
  /// the name ahead of time.
  public var dnsName: String?
  public var publicKey: WireGuardPublicKey
  public var address: MeshAddress
  /// Endpoints this peer reported or the signal channel observed.
  public var endpoints: [Endpoint]
  public var metadata: PeerMetadata
  /// Prefixes this peer routes into the mesh on behalf of others —
  /// a TCS edge PoP publishing an external route, or a device sharing its
  /// LAN.
  public var advertisedRoutes: [IPPrefix]
  public var enrolledAt: Date
  public var lastSeen: Date
  /// The mesh that enrolled this peer — `nil` means the map's own control
  /// plane; federated peers carry the remote mesh's ID so the merged mesh
  /// can tell where a peer is governed.
  public var origin: MeshID?
  /// The peer's device in the ACS key authority. Present for devices that
  /// enrolled with one: pair keys for transport rotation are brokered
  /// against it, so maps carry it to every other peer.
  public var acsDevice: String?

  public init(
    id: PeerID, name: String, publicKey: WireGuardPublicKey, address: MeshAddress,
    endpoints: [Endpoint] = [], metadata: PeerMetadata,
    advertisedRoutes: [IPPrefix] = [], enrolledAt: Date = Date(), lastSeen: Date = Date(),
    origin: MeshID? = nil, dnsName: String? = nil, acsDevice: String? = nil
  ) {
    self.id = id
    self.name = name
    self.dnsLabel = MeshName.label(from: name)
    self.publicKey = publicKey
    self.address = address
    self.endpoints = endpoints
    self.metadata = metadata
    self.advertisedRoutes = advertisedRoutes
    self.enrolledAt = enrolledAt
    self.lastSeen = lastSeen
    self.origin = origin
    self.dnsName = dnsName
    self.acsDevice = acsDevice
  }

  /// The peer's Magic DNS name: its explicit `dnsName`, or its display
  /// name inside the zone (`priams-macbook.mesh`).
  public func meshName(zone: String) -> MeshName {
    if let dnsName, let name = MeshName(fqdn: dnsName) { return name }
    return MeshName(displayName: name, zone: zone)
  }
}
