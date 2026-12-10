import Foundation
import KwiftLog
import MeshScaleCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The device-side REST client for `meshscale-management`. Foundation-
/// only so it links on every platform the agent does.
public struct ManagementClient: Sendable {
  public var baseURL: URL
  /// The peer token from enrollment — nil until `enroll` returns.
  public var peerToken: String?

  public init(baseURL: URL, peerToken: String? = nil) {
    self.baseURL = baseURL
    self.peerToken = peerToken
  }

  /// `POST /v1/enroll` — trades a setup key or TCS token for credentials.
  public func enroll(
    setupKey: String? = nil, tcsToken: String? = nil,
    name: String, publicKey: WireGuardPublicKey,
    endpoints: [Endpoint] = [], metadata: PeerMetadata, dnsName: String? = nil,
    acsDevice: String? = nil
  ) async throws -> ManagementAPI.EnrollResponse {
    try await call(
      "POST", "v1/enroll", body: ManagementAPI.EnrollRequest(
        setupKey: setupKey, tcsToken: tcsToken, name: name,
        publicKey: publicKey, endpoints: endpoints, metadata: metadata,
        dnsName: dnsName, acsDevice: acsDevice),
      authenticated: false)
  }

  /// `GET /v1/network-map?serial=&wait=` — long-poll for map changes.
  /// Pass `wait` seconds to hold the request; `0` returns immediately.
  public func networkMap(serial: UInt64 = 0, wait: Int = 0) async throws -> ManagementAPI.NetworkMapResponse {
    try await call("GET", "v1/network-map?serial=\(serial)&wait=\(wait)")
  }

  /// `POST /v1/setup-keys` — mints an enrollment key. Authenticated with an Alight Account session or scoped ACS key.
  public func createSetupKey(
    label: String, expiresInSeconds: Int? = nil, uses: Int? = nil,
    token: String
  ) async throws -> ManagementAPI.SetupKeyResponse {
    let body = ManagementAPI.CreateSetupKeyRequest(
      label: label, expiresInSeconds: expiresInSeconds, uses: uses)
    var request = try urlRequest("POST", "v1/setup-keys")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(body)
    return try await send(request, as: ManagementAPI.SetupKeyResponse.self)
  }

  /// `POST /v1/routes` — advertises external prefixes we forward for.
  public func publishRoutes(prefixes: [IPPrefix], via: String) async throws {
    let _: Empty = try await call(
      "POST", "v1/routes",
      body: ManagementAPI.PublishRoutesRequest(prefixes: prefixes, via: via),
      expectNoContent: true)
  }

  /// `POST /v1/endpoints` — refreshes our observed endpoints.
  public func updateEndpoints(_ endpoints: [Endpoint]) async throws {
    let _: Empty = try await call(
      "POST", "v1/endpoints",
      body: ManagementAPI.UpdateEndpointsRequest(endpoints: endpoints),
      expectNoContent: true)
  }

  /// `GET /v1/peers` — operator listing.
  public func peers(token: String) async throws -> [Peer] {
    var request = try urlRequest("GET", "v1/peers")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return try await send(request, as: [Peer].self)
  }

  /// `POST /v1/federation/request` — operator: send a federation offer to
  /// another control plane. Returns the partner's descriptor on grant.
  public func requestFederation(
    endpoint: String, tcsToken: String? = nil, federationSecret: String? = nil,
    token: String
  ) async throws -> MeshDescriptor {
    let body = ManagementAPI.FederationRequest(
      endpoint: endpoint, tcsToken: tcsToken, federationSecret: federationSecret)
    var request = try urlRequest("POST", "v1/federation/request")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(body)
    return try await send(request, as: MeshDescriptor.self)
  }

  /// `GET /v1/federation` — operator: established links.
  public func federations(token: String) async throws -> [ManagementAPI.FederationStatus] {
    var request = try urlRequest("GET", "v1/federation")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return try await send(request, as: [ManagementAPI.FederationStatus].self)
  }

  // MARK: - Plumbing

  private struct Empty: Decodable {}

  private func call<Body: Encodable, Result: Decodable>(
    _ method: String, _ path: String, body: Body,
    authenticated: Bool = true, expectNoContent: Bool = false
  ) async throws -> Result {
    var request = try urlRequest(method, path)
    if authenticated {
      guard let peerToken else {
        throw MeshScaleError.notEnrolled
      }
      request.setValue("Bearer \(peerToken)", forHTTPHeaderField: "Authorization")
    }
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(body)
    return try await send(request, as: Result.self, expectNoContent: expectNoContent)
  }

  private func call<Result: Decodable>(
    _ method: String, _ path: String
  ) async throws -> Result {
    var request = try urlRequest(method, path)
    guard let peerToken else { throw MeshScaleError.notEnrolled }
    request.setValue("Bearer \(peerToken)", forHTTPHeaderField: "Authorization")
    return try await send(request, as: Result.self)
  }

  private func urlRequest(_ method: String, _ path: String) throws -> URLRequest {
    guard let url = URL(string: path, relativeTo: baseURL) else {
      throw MeshScaleError.malformed("bad management path \(path)")
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    return request
  }

  private func send<Result: Decodable>(
    _ request: URLRequest, as _: Result.Type, expectNoContent: Bool = false
  ) async throws -> Result {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw MeshScaleError.malformed("non-HTTP reply")
    }
    guard (200..<300).contains(http.statusCode) else {
      var message = "management returned \(http.statusCode)"
      do {
        message = try JSONDecoder().decode(ManagementAPI.ErrorBody.self, from: data).message
      } catch {
        #log(.debug, "error body was not an envelope", in: "meshscale.kit") {
          "error" => "\(error)"
        }
      }
      throw MeshScaleError.unauthorized(message)
    }
    if expectNoContent, let empty = Empty() as? Result { return empty }
    do {
      return try JSONDecoder().decode(Result.self, from: data)
    } catch {
      throw MeshScaleError.malformed("response decode: \(error)")
    }
  }
}
