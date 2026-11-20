import Foundation

/// A control plane's identity. Every `meshscale-management` instance is
/// one mesh; federation links meshes so their peers form one merged
/// network — a device still enrolls in exactly one control plane, but its
/// network map then carries peers from every federated mesh.
public struct MeshID: Sendable, Hashable, Codable, RawRepresentable, CustomStringConvertible {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init() {
    self.rawValue =
      "msh_"
      + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        .lowercased()
  }

  public var description: String { rawValue }
}

/// What a mesh presents to a federation partner: identity plus the
/// reachability facts the partner needs to validate and pull from it.
public struct MeshDescriptor: Sendable, Hashable, Codable {
  public var id: MeshID
  /// Human label for admin listings — `tcs-eu-west`, `home-lab`.
  public var name: String
  /// The management base URL partners pull maps from.
  public var endpoint: String
  /// The mesh's overlay pool. Federated pools must not overlap — the
  /// merged mesh routes by address, so two meshes sharing a range would
  /// make peers unreachable.
  public var pool: IPPrefix
  /// The mesh's DNS zone. Zones must differ, or the same label resolves
  /// to two devices.
  public var dnsZone: String

  public init(id: MeshID, name: String, endpoint: String, pool: IPPrefix, dnsZone: String) {
    self.id = id
    self.name = name
    self.endpoint = endpoint
    self.pool = pool
    self.dnsZone = dnsZone
  }
}
