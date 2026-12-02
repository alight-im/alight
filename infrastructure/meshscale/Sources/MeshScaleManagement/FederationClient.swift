import Foundation
import KwiftLog
import MeshScaleCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The outbound half of federation: posts offers to other control planes
/// and pulls their maps on a timer. Foundation-only — runs wherever the
/// management service does.
public struct FederationClient: Sendable {

  /// `POST {endpoint}/v1/federation/offers` — carries our descriptor and
  /// the permission proof (TCS token or shared secret).
  public func sendOffer(
    to endpoint: String, offer: ManagementAPI.FederationOffer
  ) async throws -> ManagementAPI.FederationGrant {
    var request = try urlRequest("POST", endpoint, "v1/federation/offers")
    request.httpBody = try JSONEncoder().encode(offer)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return try await send(request, as: ManagementAPI.FederationGrant.self)
  }

  /// `GET {endpoint}/v1/federation/map` with the grant's bearer token.
  public func pullMap(
    from endpoint: String, token: String
  ) async throws -> ManagementAPI.FederationMapResponse {
    var request = try urlRequest("GET", endpoint, "v1/federation/map")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return try await send(request, as: ManagementAPI.FederationMapResponse.self)
  }

  private func urlRequest(_ method: String, _ endpoint: String, _ path: String) throws -> URLRequest {
    guard let base = URL(string: endpoint) else {
      throw MeshScaleError.malformed("bad federation endpoint \(endpoint)")
    }
    guard let url = URL(string: path, relativeTo: base) else {
      throw MeshScaleError.malformed("bad federation path \(path)")
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    return request
  }

  private func send<Result: Decodable>(
    _ request: URLRequest, as _: Result.Type
  ) async throws -> Result {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw MeshScaleError.malformed("non-HTTP federation reply")
    }
    guard (200..<300).contains(http.statusCode) else {
      var message = "federation peer returned \(http.statusCode)"
      do {
        message = try JSONDecoder().decode(ManagementAPI.ErrorBody.self, from: data).message
      } catch {
        #log(.debug, "federation error reply was not an envelope", in: "meshscale.mgmt") {
          "error" => "\(error)"
        }
      }
      throw MeshScaleError.unauthorized(message)
    }
    do {
      return try JSONDecoder().decode(Result.self, from: data)
    } catch {
      throw MeshScaleError.malformed("federation reply decode: \(error)")
    }
  }
}
