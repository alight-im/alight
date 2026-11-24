import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import MeshScaleCore

/// The management plane's line into the ACS key authority.
///
/// The authority mints each enrolling device's identity and one-time
/// bootstrap; the device itself completes enrollment, so the bootstrap is
/// the only key-shaped thing that ever crosses the control plane — and it
/// dies at first use. The mesh never sees device keys, never sees pair
/// keys: brokering is derivation inside the authority, delivery is sealed
/// envelopes the devices pull themselves.
public protocol ACSBridge: Sendable {
  /// Mint a device and its one-time bootstrap. `user` and `organization`
  /// map the mesh's ownership onto the authority's hierarchy: the mesh is
  /// the organization, the peer's owner is the user.
  func createDevice(
    name: String, user: String, organization: String
  ) async throws -> (device: String, bootstrap: String)
}

/// The production bridge: the authority's admin API over HTTPS.
public struct ACSHTTPBridge: ACSBridge {
  public var baseURL: URL
  /// Admin bearer credential — the authority's CreateDevice is an
  /// IAM-checked operation, never a device credential.
  public var adminToken: String
  /// The authority project devices land in.
  public var project: String

  public init(baseURL: URL, adminToken: String, project: String = "default") {
    self.baseURL = baseURL
    self.adminToken = adminToken
    self.project = project
  }

  public func createDevice(
    name: String, user: String, organization: String
  ) async throws -> (device: String, bootstrap: String) {
    struct Body: Encodable {
      var user: String
      var organization: String
      var name: String
    }
    struct Created: Decodable {
      var device: String
      var bootstrap: String
    }
    guard let url = URL(string: "v1/keys/devices?project=\(project)", relativeTo: baseURL) else {
      throw MeshScaleError.malformed("acs authority url is invalid")
    }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("Bearer \(adminToken)", forHTTPHeaderField: "authorization")
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.httpBody = try JSONEncoder().encode(Body(user: user, organization: organization, name: name))
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
      throw MeshScaleError.unavailable("acs device creation failed: \((response as? HTTPURLResponse)?.statusCode ?? 0)")
    }
    let created = try JSONDecoder().decode(Created.self, from: data)
    return (created.device, created.bootstrap)
  }
}
