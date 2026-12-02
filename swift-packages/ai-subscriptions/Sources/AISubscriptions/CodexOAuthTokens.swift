import Foundation

/// A ChatGPT subscription login, as the Codex CLI holds it: the short-lived
/// access token, the refresh token that replaces it, and the ChatGPT account
/// the requests bill to.
public struct CodexOAuthTokens: Sendable, Equatable {
  /// The Bearer token requests carry; empty before the first refresh.
  public var access: String
  /// The token that buys the next access token. OpenAI rotates it on every
  /// refresh, so only the newest one works.
  public var refresh: String
  /// When `access` stops working.
  public var expires: Date
  /// The ChatGPT account id, sent as `chatgpt-account-id`.
  public var account: String

  /// Creates a login.
  public init(access: String, refresh: String, expires: Date, account: String) {
    self.access = access
    self.refresh = refresh
    self.expires = expires
    self.account = account
  }
}
