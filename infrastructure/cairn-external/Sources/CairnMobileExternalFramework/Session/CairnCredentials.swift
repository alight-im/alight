import Foundation

/// The server the app signs in to and the token it signs in with.
public struct CairnCredentials: Sendable, Hashable {
  /// The server's address as `ClientApi` takes it, such as
  /// `https://cairn.example.com`.
  public var server: String
  /// A Cairn token (`cairn_cli_…` or a session token).
  public var token: String

  public init(server: String, token: String) {
    self.server = server
    self.token = token
  }
}

/// What a person types as a server address, made into the address the
/// client takes: `https://` when no scheme is given, without trailing
/// slashes. Nil when it names no host.
public enum ServerAddress {
  public static func normalized(_ typed: String) -> String? {
    var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "https://" + text }
    guard let components = URLComponents(string: text),
      let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
      let host = components.host, !host.isEmpty
    else { return nil }
    return text
  }
}
