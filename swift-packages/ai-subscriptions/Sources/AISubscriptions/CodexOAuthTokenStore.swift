/// Where a ``CodexOAuthSession`` keeps its tokens between runs.
///
/// A refresh rotates the refresh token, so the store must save each new login
/// before it is used again, or the login is lost.
public protocol CodexOAuthTokenStore: Sendable {
  /// The saved login, or nil when there is none.
  func load() async throws -> CodexOAuthTokens?
  /// Saves the login a refresh produced.
  func save(_ tokens: CodexOAuthTokens) async throws
}
