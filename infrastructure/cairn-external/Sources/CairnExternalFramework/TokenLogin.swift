//! Token-based CLI sign-in, coordinated machine-wide so a fleet repeating
//! the same login cannot mint a pile of independent credentials.

import CairnAPIExternalFramework
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// `cairn login <server> <token>`.
public enum TokenLogin {
  /// Validates `token`, then saves the credential the machine should keep.
  ///
  /// A manually supplied Cairn session is exchanged for an independent CLI
  /// credential, but only when the machine does not already have one for the
  /// same account. Fleet setup often runs the same login in dozens of agent
  /// processes at once: serializing the exchange and adopting the valid CLI
  /// credential that is already there keeps every one of those processes
  /// from minting its own replacement and overwriting the last one. Alight
  /// keys and delegation tokens are externally managed and scoped, so they
  /// are always the credential the caller asked to save.
  public static func signIn(
    server: String, token: String,
    homeDirectory: URL = ClientConfig.home(),
    transport: any ClientTransport = URLSessionTransport()
  ) async throws -> ClientConfig {
    var server = server
    while server.hasSuffix("/") {
      server.removeLast()
    }
    let supplied = ClientConfig(server: server, token: token)
    let suppliedApi = try ClientApi(config: supplied, transport: transport)
    let suppliedUsername: String?
    do {
      // Authentication is what login is checking, so ask the constant-time
      // account route rather than the repository index: a large or briefly
      // unhealthy VCS tree must never make a perfectly valid credential look
      // unusable or turn every fleet login into a repository-listing read.
      suppliedUsername = try await suppliedApi.getApi("/me")["username"]?.string
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw error
    } catch let failure as ClientError {
      // Only a refusal says anything about the token. Anything else — the
      // server down, its own dependencies failing (a 500), the network —
      // means the token could not be checked at all, and blaming it sends
      // the caller into re-login and config-rewrite churn that fixes nothing.
      guard failure.httpStatus == 401 || failure.httpStatus == 403 else {
        throw ClientError(
          "the server could not be asked to check the token (it may be fine)", underlying: failure)
      }
      throw ClientError("the server refused the token")
    } catch {
      throw ClientError(
        "the server could not be asked to check the token (it may be fine)", underlying: error)
    }

    if supplied.token.hasPrefix("cairn_"), suppliedUsername == nil {
      throw ClientError("the server answered the account check without an account")
    }

    return try await ClientConfig.withCliCredentialMintLock(homeDirectory: homeDirectory) {
      if let existing = try? ClientConfig.read(homeDirectory: homeDirectory, environment: [:]),
        existing.normalizedServer == supplied.normalizedServer
      {
        // Rewriting exactly what is already there is not a new login. In
        // particular, when a previous exchange of this same token could not
        // complete, the daemon's ordinary rotation path owns the retry;
        // every repeated fleet login must not mint again at once.
        if existing.token == supplied.token {
          try existing.save(homeDirectory: homeDirectory)
          return existing
        }
        // A Cairn session or CLI token is only a means of getting an
        // uncapped CLI credential. When the machine already has a valid one
        // for this same account, keeping it is the same login without
        // another credential record or config replacement.
        if supplied.token.hasPrefix("cairn_"), existing.token.hasPrefix("cairn_cli_") {
          let existingApi = try ClientApi(config: existing, transport: transport)
          let existingUsername: String?
          do {
            existingUsername = try await existingApi.getApi("/me")["username"]?.string
          } catch is CancellationError {
            throw CancellationError()
          } catch let error as URLError where error.code == .cancelled {
            throw error
          } catch {
            existingUsername = nil
          }
          if let suppliedUsername, let existingUsername, existingUsername == suppliedUsername {
            try existing.save(homeDirectory: homeDirectory)
            return existing
          }
        }
      }

      var config = supplied
      // A Cairn session or CLI credential expires and its age is unknown to
      // the file format when typed by hand. Exchange it for a fresh CLI
      // credential whose expiry is known exactly. When the exchange is
      // unavailable, the valid token is still saved and the daemon retries
      // the rotation before use.
      if !config.token.hasPrefix("alk_"), !config.token.hasPrefix("adt1.") {
        do {
          let issued = try await suppliedApi.issueCliToken()
          config.token = issued.token
          config.tokenExpiresAt = issued.expiresAt
        } catch is CancellationError {
          throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
          throw error
        } catch {
          // The supplied credential was already validated. Losing the
          // exchange to a transient failure must not lose the sign-in.
        }
      }
      try config.save(homeDirectory: homeDirectory)
      return config
    }
  }
}
