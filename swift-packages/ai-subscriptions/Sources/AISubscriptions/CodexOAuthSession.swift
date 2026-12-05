import AI
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Keeps a ChatGPT subscription login usable: hands out the access token and
/// refreshes it before it expires or after the Codex backend rejects it.
///
/// One refresh runs at a time. OpenAI rotates the refresh token, so two
/// concurrent refreshes would leave one of them holding a dead token; callers
/// that arrive during a refresh wait for its result.
public actor CodexOAuthSession {
  /// OpenAI's token endpoint.
  public static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!
  /// The OAuth client id of the Codex CLI, which issued the login.
  public static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
  /// How long before expiry a token is replaced.
  public static let refreshMargin: TimeInterval = 5 * 60

  private let store: any CodexOAuthTokenStore
  private let transport: any HTTPTransport
  private let now: @Sendable () -> Date
  private var tokens: CodexOAuthTokens?
  /// A shared refresh outlives callers so cancellation cannot strand a
  /// provider-rotated token before the new pair is persisted.
  private var refreshing: Task<CodexOAuthTokens, any Error>?

  /// Creates a session over a store.
  ///
  /// - Parameters:
  ///   - store: Where the tokens are loaded from and saved to.
  ///   - transport: The network layer for the token endpoint.
  ///   - now: The clock, replaceable in tests.
  public init(
    store: any CodexOAuthTokenStore,
    transport: any HTTPTransport = URLSessionTransport(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.store = store
    self.transport = transport
    self.now = now
  }

  /// A login whose token is good for at least ``refreshMargin``, refreshing
  /// first when needed.
  ///
  /// - Throws: `AIError.service` with status 401 when there is no login, or
  ///   with the endpoint's status when the refresh is refused.
  public func current() async throws -> CodexOAuthTokens {
    let current = try await loaded()
    if let refreshing { return try await refreshing.value }
    if !current.access.isEmpty, current.expires.timeIntervalSince(now()) > Self.refreshMargin {
      return current
    }
    return try await refresh(replacing: current.access)
  }

  /// Replaces `rejected` with a fresh token; when another caller already
  /// replaced it, answers that newer login without refreshing again.
  public func refresh(replacing rejected: String) async throws -> CodexOAuthTokens {
    if let refreshing { return try await refreshing.value }
    let current = try await loaded()
    // Loading can suspend long enough for another caller to start a refresh.
    if let refreshing { return try await refreshing.value }
    if current.access != rejected { return current }
    let task = Task { try await self.exchange(current) }
    refreshing = task
    defer { refreshing = nil }
    return try await task.value
  }

  private func loaded() async throws -> CodexOAuthTokens {
    if let tokens { return tokens }
    let saved = try await store.load()
    // A delayed store read must not replace a login refreshed in the meantime.
    if let tokens { return tokens }
    guard let saved else {
      throw AIError.service(ServiceFailure(status: 401, kind: "authentication_error", message: "No ChatGPT login is configured."))
    }
    tokens = saved
    return saved
  }

  /// Trades the refresh token for a new login and saves it before use.
  private func exchange(_ current: CodexOAuthTokens) async throws -> CodexOAuthTokens {
    var request = URLRequest(url: Self.tokenURL)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    var form = URLComponents()
    form.queryItems = [
      URLQueryItem(name: "grant_type", value: "refresh_token"),
      URLQueryItem(name: "refresh_token", value: current.refresh),
      URLQueryItem(name: "client_id", value: Self.clientID),
      URLQueryItem(name: "scope", value: "openid profile email"),
    ]
    request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    let response = try await transport.open(request)
    var body = Data()
    for try await chunk in response.body { body.append(chunk) }
    let decoded = Result { try jsonObject(body) }
    guard (200..<300).contains(response.head.status) else {
      let message: String
      switch decoded {
      case .success(let document):
        message = document["error_description"]?.stringValue
          ?? document["error"]?.stringValue
          ?? "status \(response.head.status)"
      case .failure(let error):
        message = "status \(response.head.status); the response could not be decoded: \(error)"
      }
      throw AIError.service(ServiceFailure(
        status: response.head.status, kind: "authentication_error",
        message: "Refreshing the ChatGPT login failed: \(message)."))
    }
    let document: [String: JSONValue]
    switch decoded {
    case .success(let value):
      document = value
    case .failure(let error):
      throw AIError.malformed("The ChatGPT refresh response could not be decoded: \(error)")
    }
    guard let access = document["access_token"]?.stringValue, !access.isEmpty else {
      throw AIError.service(ServiceFailure(
        status: response.head.status, kind: "authentication_error",
        message: "Refreshing the ChatGPT login failed: the response has no access token."))
    }
    let lifetime = jsonInt(document, "expires_in") ?? 3600
    var fresh = CodexOAuthTokens(
      access: access,
      refresh: document["refresh_token"]?.stringValue ?? current.refresh,
      expires: now().addingTimeInterval(TimeInterval(lifetime)),
      account: current.account)
    // Persist the rotated token before inspecting optional account metadata.
    try await store.save(fresh)
    tokens = fresh
    if let idToken = document["id_token"]?.stringValue,
      let account = try Self.account(inIDToken: idToken),
      account != fresh.account
    {
      fresh.account = account
      try await store.save(fresh)
      tokens = fresh
    }
    return fresh
  }

  /// The ChatGPT account id an OpenAI id token names, under its
  /// `https://api.openai.com/auth` claim.
  static func account(inIDToken token: String) throws -> String? {
    let parts = token.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty else {
      throw AIError.malformed("The ChatGPT id token is not a JWT.")
    }
    guard let data = Self.decodeBase64URL(parts[1]) else {
      throw AIError.malformed("The ChatGPT id token's payload is not valid base64url.")
    }
    let claims: [String: JSONValue]
    switch Result(catching: { try jsonObject(data) }) {
    case .success(let value):
      claims = value
    case .failure(let error):
      throw AIError.malformed("The ChatGPT id token could not be decoded: \(error)")
    }
    guard case .object(let auth)? = claims["https://api.openai.com/auth"],
      let account = auth["chatgpt_account_id"]?.stringValue, !account.isEmpty
    else { return nil }
    return account
  }

  /// Decodes unpadded base64url strictly. Foundation's base64 reader skips
  /// characters outside the standard alphabet, so without this check a
  /// credential carrying `+`, `/`, padding or punctuation could be read as a
  /// different payload instead of being refused.
  private static func decodeBase64URL(_ text: some StringProtocol) -> Data? {
    guard text.count % 4 != 1 else { return nil }
    var base64 = String()
    base64.reserveCapacity(text.count + 3)
    for character in text {
      switch character {
      case "A" ... "Z", "a" ... "z", "0" ... "9":
        base64.append(character)
      case "-":
        base64.append("+")
      case "_":
        base64.append("/")
      default:
        return nil
      }
    }
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    return Data(base64Encoded: base64)
  }
}
