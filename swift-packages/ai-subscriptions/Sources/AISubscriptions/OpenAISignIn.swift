import AI
import Foundation

/// Sign in with ChatGPT for open-source apps: a ChatGPT plan's tokens used
/// directly on `https://api.openai.com/v1` (Responses, `store: false`,
/// streamed).
///
/// The first sign-in registers the app with `client_id=dynamic_agent_client`;
/// the callback carries the client id OpenAI issued, which every later
/// exchange, refresh and sign-in uses.
public enum OpenAISignIn {
  /// Where the person approves the sign-in.
  public static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
  /// The token endpoint.
  public static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
  /// The ID token's issuer.
  public static let issuer = "https://auth.openai.com"
  /// The key set ID tokens are signed with.
  public static let keySetURL = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
  /// The API the tokens are for.
  public static let resource = "https://api.openai.com/v1"
  /// The client id of a first sign-in, before OpenAI issued one.
  public static let registrationClient = "dynamic_agent_client"
  /// The scope that lets the tokens call the API directly.
  public static let directUse = "chatgpt.tokens.use.direct"
  /// The scopes asked for.
  public static let scope = "openid profile email offline_access resource.invoke \(directUse)"
  /// The error codes that mean the plan is out of usage.
  public static let usageLimitCodes: Set<String> = [
    "subscription_sharing_usage_limit_exceeded", "subscription_sharing_usage_unavailable",
  ]

  /// The address that starts the sign-in.
  ///
  /// - Parameters:
  ///   - client: The issued client id, or nil for a first sign-in.
  ///   - redirect: `http://127.0.0.1:<port>/auth/callback`.
  ///   - hostID: This host's `urn:uuid:` id, the same on every sign-in.
  ///   - idTokenHint: The last ID token of the account, when signing in again.
  public static func authorize(
    client: String?, redirect: String, challenge: String, state: String, nonce: String, hostID: String,
    agentName: String, idTokenHint: String? = nil
  ) -> URL {
    var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
    var items = [
      URLQueryItem(name: "client_id", value: client ?? registrationClient),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "redirect_uri", value: redirect),
      URLQueryItem(name: "scope", value: scope),
      URLQueryItem(name: "resource", value: resource),
      URLQueryItem(name: "code_challenge", value: challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "nonce", value: nonce),
      URLQueryItem(name: "ext_agent_host_id", value: hostID),
    ]
    if client == nil { items.append(URLQueryItem(name: "agent_name_hint", value: agentName)) }
    if let idTokenHint { items.append(URLQueryItem(name: "id_token_hint", value: idTokenHint)) }
    components.queryItems = items
    return components.url!
  }

  /// Trades the callback's code for tokens. The caller verifies the grant's
  /// ID token and scopes.
  public static func exchange(
    code: String, client: String, verifier: String, redirect: String, transport: any HTTPTransport
  ) async throws -> OAuthTokenGrant {
    let body = OAuthTokenEndpoint.form([
      ("grant_type", "authorization_code"), ("client_id", client), ("code", code), ("code_verifier", verifier),
      ("redirect_uri", redirect), ("resource", resource),
    ])
    return try await OAuthTokenEndpoint.grant(
      tokenURL, body: body, contentType: "application/x-www-form-urlencoded", what: "Signing in to OpenAI",
      transport: transport)
  }

  /// Trades `refresh` for new tokens with the issued `client` id.
  public static func refresh(_ refresh: String, client: String, transport: any HTTPTransport) async throws
    -> OAuthTokenGrant
  {
    let body = OAuthTokenEndpoint.form([
      ("grant_type", "refresh_token"), ("client_id", client), ("refresh_token", refresh), ("resource", resource),
    ])
    return try await OAuthTokenEndpoint.grant(
      tokenURL, body: body, contentType: "application/x-www-form-urlencoded",
      what: "Refreshing the OpenAI login", keeping: refresh, transport: transport)
  }
}
