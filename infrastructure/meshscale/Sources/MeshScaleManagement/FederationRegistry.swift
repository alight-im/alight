import Foundation
import KwiftLog
import MeshScaleCore

/// The control plane's view of other control planes: which meshes are
/// linked, the credential each link uses, and how fresh our copy of each
/// remote map is. Peer contents live in ``PeerRegistry`` — this actor owns
/// only the links.
public actor FederationRegistry {
  /// An established link to another control plane.
  public struct Link: Sendable {
    public var mesh: MeshDescriptor
    /// The credential the partner presents on `GET /v1/federation/map`
    /// (inbound grant), or the credential we present when pulling the
    /// partner's map (outbound grant). Both directions keep one token.
    public var token: String
    public var remoteSerial: UInt64 = 0
    public var lastSyncAt: Date?

    public init(mesh: MeshDescriptor, token: String) {
      self.mesh = mesh
      self.token = token
    }
  }

  /// This control plane's own descriptor, handed out in grants.
  public let local: MeshDescriptor
  private var links: [MeshID: Link] = [:]
  /// Federation tokens we've issued → the mesh they were issued to.
  private var grantsByToken: [String: MeshID] = [:]

  public init(local: MeshDescriptor) {
    self.local = local
  }

  /// Records an accepted inbound offer: validates the partner is
  /// linkable, mints its map-pull credential, returns our descriptor +
  /// token. Idempotent on the same mesh ID — a repeated offer refreshes
  /// the credential.
  public func grant(_ remote: MeshDescriptor) throws -> ManagementAPI.FederationGrant {
    try validate(remote)
    let token = issueToken()
    var link = links[remote.id] ?? Link(mesh: remote, token: token)
    link.mesh = remote
    link.token = token
    links[remote.id] = link
    grantsByToken[token] = remote.id
    #log(.info, "federation link established", in: "meshscale.mgmt") {
      "mesh" => remote.name
      "meshID" => remote.id.rawValue
    }
    return ManagementAPI.FederationGrant(mesh: local, federationToken: token)
  }

  /// Records the grant a partner gave us — our half of the link, keyed by
  /// the partner's descriptor.
  public func applyGrant(_ grant: ManagementAPI.FederationGrant) {
    var link = links[grant.mesh.id] ?? Link(mesh: grant.mesh, token: grant.federationToken)
    link.mesh = grant.mesh
    link.token = grant.federationToken
    links[grant.mesh.id] = link
    #log(.info, "federation outbound link accepted", in: "meshscale.mgmt") {
      "mesh" => grant.mesh.name
      "meshID" => grant.mesh.id.rawValue
    }
  }

  /// Whether an offer is structurally linkable: distinct identity,
  /// non-overlapping pools, distinct zones.
  public func validate(_ remote: MeshDescriptor) throws {
    guard remote.id != local.id else {
      throw MeshScaleError.malformed("a mesh cannot federate with itself")
    }
    guard !remote.pool.overlaps(local.pool) else {
      throw MeshScaleError.malformed(
        "federation rejected: pool \(remote.pool) overlaps \(local.pool)")
    }
    for existing in links.values where existing.mesh.id != remote.id {
      guard !remote.pool.overlaps(existing.mesh.pool) else {
        throw MeshScaleError.malformed(
          "federation rejected: pool \(remote.pool) overlaps linked mesh \(existing.mesh.name)'s \(existing.mesh.pool)")
      }
    }
    guard remote.dnsZone != local.dnsZone else {
      throw MeshScaleError.malformed(
        "federation rejected: zone \(remote.dnsZone) collides with ours")
    }
  }

  /// The mesh a map-pull token belongs to — `GET /v1/federation/map`
  /// auth.
  public func mesh(forToken token: String) -> MeshID? {
    grantsByToken[token] ?? links.first(where: { $0.value.token == token })?.key
  }

  /// Every established link, for the admin listing and the sync loop.
  public func allLinks() -> [Link] {
    Array(links.values).sorted { $0.mesh.name < $1.mesh.name }
  }

  public func link(_ id: MeshID) -> Link? { links[id] }

  /// A pull completed — stamp freshness so `GET /v1/federation` reports it.
  public func noteSync(_ id: MeshID, remoteSerial: UInt64) {
    links[id]?.remoteSerial = remoteSerial
    links[id]?.lastSyncAt = Date()
  }

  /// Drops a link and its credential.
  public func remove(_ id: MeshID) {
    if let link = links.removeValue(forKey: id) {
      grantsByToken.removeValue(forKey: link.token)
      #log(.info, "federation link removed", in: "meshscale.mgmt") {
        "mesh" => link.mesh.name
        "meshID" => link.mesh.id.rawValue
      }
    }
  }

  private func issueToken() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = bytes.withUnsafeMutableBytes { SecRandomCompat.fill($0) }
    return "ms_fed_" + Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
