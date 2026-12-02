import Foundation

/// What a provider's token endpoint granted: a sign-in's code exchange or a
/// refresh.
public struct OAuthTokenGrant: Sendable, Equatable {
  /// The Bearer token requests carry.
  public var access: String
  /// The refresh token to keep; providers rotate it on every refresh.
  public var refresh: String
  /// When `access` stops working.
  public var expires: Date
  /// The OpenID Connect ID token, when the provider sent one.
  public var idToken: String?
  /// The granted scopes, space separated, when the provider listed them.
  public var scope: String?
  /// The address the provider knows the account by, when the response named it.
  public var email: String?

  /// Creates a grant.
  public init(
    access: String, refresh: String, expires: Date, idToken: String? = nil, scope: String? = nil,
    email: String? = nil
  ) {
    self.access = access
    self.refresh = refresh
    self.expires = expires
    self.idToken = idToken
    self.scope = scope
    self.email = email
  }
}
