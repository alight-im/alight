import Foundation
import Observation

/// Makes the remote the app talks to for a set of credentials. The app uses
/// ``ClientApiRemote``; tests answer from memory.
public typealias RemoteFactory = @Sendable (CairnCredentials) throws -> any CairnRemote

/// A signed-in server: the credentials, the remote over them and, once the
/// server confirmed it, the account.
public struct CairnConnection: Sendable {
  public var credentials: CairnCredentials
  public var remote: any CairnRemote
  /// Nil until the server answered who the token belongs to.
  public var account: CairnAccount?

  public init(credentials: CairnCredentials, remote: any CairnRemote, account: CairnAccount?) {
    self.credentials = credentials
    self.remote = remote
    self.account = account
  }
}

/// The app's sign-in: restoring the kept credentials at launch, signing in
/// with a server and a token (checked against the server before they are
/// kept), and signing out.
///
/// Main-actor state: SwiftUI reads it, and every change happens there.
@MainActor @Observable
public final class CairnSession {
  /// Where the session stands.
  public enum Phase: Sendable {
    /// The kept credentials are still being read.
    case restoring
    case signedOut
    case signedIn(CairnConnection)
  }

  public private(set) var phase: Phase = .restoring
  /// A sign-in is being checked with the server.
  public private(set) var isSigningIn = false
  /// The last failure, for the app to show.
  public var problem: CairnProblem?

  private let store: any CredentialStore
  private let makeRemote: RemoteFactory
  @ObservationIgnored private var generation: UInt64 = 0

  /// A session keeping its credentials in `store` and reaching servers
  /// through `makeRemote`.
  public init(
    store: any CredentialStore,
    makeRemote: @escaping RemoteFactory = { try ClientApiRemote(server: $0.server, token: $0.token) }
  ) {
    self.store = store
    self.makeRemote = makeRemote
  }

  /// The signed-in connection, if any.
  public var connection: CairnConnection? {
    guard case .signedIn(let connection) = phase else { return nil }
    return connection
  }

  /// Starts signed out without reading or deleting saved credentials, for
  /// example after the device switched away from a manual login.
  public func skipRestore() {
    guard case .restoring = phase else { return }
    phase = .signedOut
  }

  /// Reads the kept credentials. Signed in at once when there are some, so
  /// the app opens on its last screen even offline; the account is then
  /// confirmed, and a token the server refuses signs out.
  public func restore() async {
    guard case .restoring = phase else { return }
    let kept: CairnCredentials?
    do {
      kept = try store.load()
    } catch {
      problem = CairnProblem("read the kept sign-in", error)
      phase = .signedOut
      return
    }
    guard let kept else {
      phase = .signedOut
      return
    }
    do {
      phase = .signedIn(CairnConnection(credentials: kept, remote: try makeRemote(kept), account: nil))
    } catch {
      problem = CairnProblem("connect to \(kept.server)", error)
      phase = .signedOut
      return
    }
    await confirmAccount()
  }

  /// Asks the server who the token belongs to. A refused token signs out;
  /// any other failure (offline, say) keeps the session.
  public func confirmAccount() async {
    guard let connection else { return }
    let attempt = generation
    do {
      let account = try await connection.remote.account()
      guard !Task.isCancelled, generation == attempt else { return }
      guard case .signedIn(var current) = phase, current.credentials == connection.credentials else { return }
      current.account = account
      phase = .signedIn(current)
    } catch {
      guard !Task.isCancelled, generation == attempt else { return }
      let problem = CairnProblem("confirm the sign-in", error)
      guard !problem.isCancellation else { return }
      self.problem = problem
      if problem.isSignInRefused { signOut() }
    }
  }

  /// Signs in to `server` with `token`. The token is checked with the
  /// server first; only a token it accepts is kept. Returns whether it
  /// signed in; a failure is in ``problem`` and nothing changes.
  @discardableResult
  public func signIn(server typedServer: String, token typedToken: String) async -> Bool {
    let token = typedToken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let server = ServerAddress.normalized(typedServer) else {
      problem = CairnProblem(operation: "sign in", detail: "“\(typedServer)” is not a server address")
      return false
    }
    guard !token.isEmpty else {
      problem = CairnProblem(operation: "sign in", detail: "the token is empty")
      return false
    }
    guard !Task.isCancelled else { return false }
    generation &+= 1
    let attempt = generation
    isSigningIn = true
    defer { if generation == attempt { isSigningIn = false } }
    let credentials = CairnCredentials(server: server, token: token)
    do {
      let remote = try makeRemote(credentials)
      let account = try await remote.account()
      guard !Task.isCancelled, generation == attempt else { return false }
      try store.save(credentials)
      phase = .signedIn(CairnConnection(credentials: credentials, remote: remote, account: account))
      problem = nil
      return true
    } catch {
      guard !Task.isCancelled, generation == attempt else { return false }
      problem = CairnProblem("sign in to \(server)", error)
      return false
    }
  }

  /// Forgets the credentials and signs out.
  public func signOut() {
    generation &+= 1
    isSigningIn = false
    do {
      try store.remove()
    } catch {
      problem = CairnProblem("forget the sign-in", error)
    }
    phase = .signedOut
  }
}
