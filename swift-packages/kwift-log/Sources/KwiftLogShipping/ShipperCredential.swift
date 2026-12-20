import Foundation
import Kten
import KwiftLog

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The shipper's own credential: an access token for its uploads and a
/// refresh token that mints the next pair, once (docs: Logging, Spool and
/// shipper, Credentials). Kten, with the member names of ACS's agent
/// credential, so the log service's refresh answer decodes as it is.
public struct ShipperCredential: Codable, Sendable, Equatable {
  public var identity: String
  public var accessToken: String
  public var accessExpiresAt: Date
  public var refreshToken: String
  public var refreshExpiresAt: Date

  public init(identity: String, accessToken: String, accessExpiresAt: Date, refreshToken: String, refreshExpiresAt: Date) {
    self.identity = identity
    self.accessToken = accessToken
    self.accessExpiresAt = accessExpiresAt
    self.refreshToken = refreshToken
    self.refreshExpiresAt = refreshExpiresAt
  }
}

/// What the shipper asks for when it has no credential: one of its own,
/// for its machine. Kten.
public struct ShipperCredentialRequest: Codable, Sendable, Equatable {
  public var machine: String

  public init(machine: String) {
    self.machine = machine
  }
}

/// A refresh: the refresh token being spent. Kten.
struct ShipperRefreshRequest: Codable, Sendable {
  var refreshToken: String
}

/// Where the shipper's bearer comes from, and how it is kept fresh.
///
/// With a credential file, the shipper uses its access token and refreshes
/// it before it expires, writing the new pair (owner-only, by an atomic
/// rename) before it uses it, since a refresh token is spent once. Without
/// one, or after its chain was refused, it asks for a new credential for
/// its machine with the bootstrap token, which may do nothing but that.
/// A plain token file is used as it is, for hosts without refresh.
public actor ShipperCredentials {
  /// The sources the shipper may use.
  public struct Configuration: Sendable {
    /// A plain bearer token, read before every batch.
    public var tokenFile: URL?
    /// The refreshing credential, Kten.
    public var credentialFile: URL?
    /// Where a refresh is sent (`v1/iam/agent-credentials/refresh`).
    public var refreshEndpoint: URL?
    /// Where a new credential is asked for (`v1/logs/shipper-credentials`).
    public var issueEndpoint: URL?
    /// The bootstrap token allowed to ask for one.
    public var bootstrapTokenFile: URL?
    /// The machine the credential is for.
    public var machine: String

    public init(
      tokenFile: URL? = nil, credentialFile: URL? = nil, refreshEndpoint: URL? = nil, issueEndpoint: URL? = nil,
      bootstrapTokenFile: URL? = nil, machine: String
    ) {
      self.tokenFile = tokenFile
      self.credentialFile = credentialFile
      self.refreshEndpoint = refreshEndpoint
      self.issueEndpoint = issueEndpoint
      self.bootstrapTokenFile = bootstrapTokenFile
      self.machine = machine
    }
  }

  /// Why no bearer could be had.
  public enum Failure: Error, Sendable, Equatable {
    /// The service answered a refresh or an issue with this status.
    case refused(status: Int, operation: String)
    /// No source is configured that can produce a credential.
    case unavailable(String)
  }

  /// Refresh when the access token has less than this left.
  static let refreshAhead: TimeInterval = 600

  public nonisolated let configuration: Configuration
  private let exchange: @Sendable (URLRequest) async throws -> (status: Int, body: Data)
  private var cached: ShipperCredential?

  /// Credentials exchanged through `exchange`.
  public init(configuration: Configuration, exchange: @escaping @Sendable (URLRequest) async throws -> (status: Int, body: Data)) {
    self.configuration = configuration
    self.exchange = exchange
  }

  /// Credentials exchanged with their own URL session.
  public init(configuration: Configuration) {
    let session = URLSession(configuration: .ephemeral)
    self.init(configuration: configuration) { request in
      let (data, response) = try await session.data(for: request)
      return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
  }

  /// The bearer for the next upload, nil when none is configured at all.
  public func bearer(now: Date = Date()) async throws -> String? {
    if let tokenFile = configuration.tokenFile {
      return try String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let file = configuration.credentialFile else { return nil }
    var credential = try cached ?? load(file)
    if let current = credential, current.accessExpiresAt.timeIntervalSince(now) < Self.refreshAhead {
      do {
        credential = try await refresh(current, into: file)
      } catch Failure.refused(let status, let operation) where status == 401 || status == 403 {
        // The chain was spent elsewhere or lapsed: start a new one.
        #log(.warning, "the shipper's credential was refused; asking for a new one", in: "kwiftlog.shipper") {
          "operation" => operation
          "status" => status
        }
        credential = nil
      }
    }
    if credential == nil { credential = try await issue(into: file) }
    cached = credential
    return credential?.accessToken
  }

  /// Forgets the cached credential, so the next bearer is read again (after
  /// the service refused an upload's credential).
  public func invalidate() {
    cached = nil
  }

  private func load(_ file: URL) throws -> ShipperCredential? {
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try KtenDecoder().decode(ShipperCredential.self, from: Data(contentsOf: file))
  }

  private func refresh(_ credential: ShipperCredential, into file: URL) async throws -> ShipperCredential {
    guard let endpoint = configuration.refreshEndpoint else { throw Failure.unavailable("no refresh endpoint") }
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/x-kten", forHTTPHeaderField: "content-type")
    request.httpBody = try KtenEncoder().encode(ShipperRefreshRequest(refreshToken: credential.refreshToken))
    let renewed = try await answer(request, operation: "refresh")
    try store(renewed, in: file)
    #log(.info, "the shipper's credential was refreshed", in: "kwiftlog.shipper") { "identity" => renewed.identity }
    return renewed
  }

  private func issue(into file: URL) async throws -> ShipperCredential {
    guard let endpoint = configuration.issueEndpoint, let tokenFile = configuration.bootstrapTokenFile else {
      throw Failure.unavailable("no credential, and no bootstrap token to ask for one")
    }
    let token = try String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/x-kten", forHTTPHeaderField: "content-type")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
    request.httpBody = try KtenEncoder().encode(ShipperCredentialRequest(machine: configuration.machine))
    let issued = try await answer(request, operation: "issue")
    try store(issued, in: file)
    #log(.notice, "the shipper was issued a credential of its own", in: "kwiftlog.shipper") { "identity" => issued.identity }
    return issued
  }

  private func answer(_ request: URLRequest, operation: String) async throws -> ShipperCredential {
    let (status, body) = try await exchange(request)
    guard (200..<300).contains(status) else { throw Failure.refused(status: status, operation: operation) }
    return try KtenDecoder().decode(ShipperCredential.self, from: body)
  }

  /// Written owner-only beside the file and renamed over it, so the pair a
  /// refresh minted is on disk before the spent one is forgotten.
  private func store(_ credential: ShipperCredential, in file: URL) throws {
    let staged = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).next")
    let data = try KtenEncoder().encode(credential)
    guard FileManager.default.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: staged.path])
    }
    guard rename(staged.path, file.path) == 0 else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
    }
  }
}
