import AI
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Posts to an OAuth token endpoint and reads its grant. The answer is
/// JSON because providers answer so; it is read here, at the boundary.
///
/// Public so that sign-in flows built in other packages trade codes and
/// refresh tokens the same way ``OpenAISignIn`` does.
public enum OAuthTokenEndpoint {
  /// A form-encoded POST body (`application/x-www-form-urlencoded`).
  static func form(_ fields: [(String, String)]) -> Data {
    var form = URLComponents()
    form.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
    return Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
  }

  /// Sends `body` to `url` and answers the grant, or throws
  /// `AIError.service` saying `what` failed.
  ///
  /// - Parameters:
  ///   - url: The provider's token endpoint.
  ///   - body: The encoded request body.
  ///   - contentType: The body's media type.
  ///   - what: What the request does, for the failure's message
  ///     (`"Signing in to OpenAI"`).
  ///   - now: When the grant starts, from which its expiry is counted.
  ///   - refresh: The refresh token to keep when the endpoint does not
  ///     rotate it; nil requires the answer to carry one.
  ///   - transport: The network layer.
  public static func grant(
    _ url: URL, body: Data, contentType: String, what: String, now: Date = Date(),
    keeping refresh: String? = nil, transport: any HTTPTransport
  ) async throws -> OAuthTokenGrant {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = body
    let response = try await transport.open(request)
    var data = Data()
    for try await chunk in response.body { data.append(chunk) }
    let document = try? jsonObject(data)
    guard (200..<300).contains(response.head.status),
      let access = document?["access_token"]?.stringValue, !access.isEmpty,
      let renewed = document?["refresh_token"]?.stringValue ?? refresh, !renewed.isEmpty
    else {
      let message = document?["error_description"]?.stringValue ?? document?["error"]?.stringValue
      throw AIError.service(ServiceFailure(
        status: response.head.status, kind: "authentication_error",
        message: "\(what) failed: \(message ?? "status \(response.head.status)")."))
    }
    var email: String?
    if case .object(let account)? = document?["account"] { email = account["email_address"]?.stringValue }
    return OAuthTokenGrant(
      access: access,
      refresh: renewed,
      expires: now.addingTimeInterval(TimeInterval(document.flatMap { jsonInt($0, "expires_in") } ?? 3600)),
      idToken: document?["id_token"]?.stringValue,
      scope: document?["scope"]?.stringValue,
      email: email)
  }
}
