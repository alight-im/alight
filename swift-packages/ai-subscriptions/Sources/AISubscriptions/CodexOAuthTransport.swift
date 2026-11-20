import AI
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A transport that signs Codex backend requests with the session's current
/// login, and retries once with a fresh token when the backend answers 401.
///
/// Use it with ``CodexBackend``, whose requests carry no token; every other
/// request passes through untouched, so it can wrap another signing transport.
public struct CodexOAuthTransport: HTTPTransport {
  /// The transport that sends the requests.
  public let base: any HTTPTransport
  /// The login the token comes from.
  public let session: CodexOAuthSession
  /// Where the subscription's usage windows go after each signed response.
  public let quotas: AsyncStream<SubscriptionQuota>.Continuation?

  /// Creates a transport over `base`, reporting the subscription's usage to `quotas`.
  public init(
    session: CodexOAuthSession, base: any HTTPTransport = URLSessionTransport(),
    quotas: AsyncStream<SubscriptionQuota>.Continuation? = nil
  ) {
    self.session = session
    self.base = base
    self.quotas = quotas
  }

  /// Sends the request, adding the token and account to unsigned Codex requests.
  public func open(_ request: URLRequest) async throws -> HTTPResponse {
    guard request.url?.absoluteString.hasPrefix(CodexBackend.defaultBaseURL) == true,
      request.value(forHTTPHeaderField: "Authorization") == nil
    else { return try await base.open(request) }
    let login = try await session.current()
    var response = try await base.open(signed(request, with: login))
    if response.head.status == 401 {
      let fresh = try await session.refresh(replacing: login.access)
      response = try await base.open(signed(request, with: fresh))
    }
    if let quota = SubscriptionQuota.codex(response.head) { quotas?.yield(quota) }
    return response
  }

  private func signed(_ request: URLRequest, with login: CodexOAuthTokens) -> URLRequest {
    var signed = request
    signed.setValue("Bearer " + login.access, forHTTPHeaderField: "Authorization")
    signed.setValue(login.account, forHTTPHeaderField: "chatgpt-account-id")
    return signed
  }
}
