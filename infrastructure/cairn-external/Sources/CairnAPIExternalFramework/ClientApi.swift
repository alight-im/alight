import BLAKE3
import CairnCompression
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// The server's `/api/vcs` over HTTP — Rust `api.rs`.
///
/// The server may be a group of servers (`CAIRN_SERVER=http://a,http://b`).
/// A request that finds a server down, or a group with no leader yet,
/// moves on to the next one; the one that answered is tried first next
/// time.

/// What a request round-trip looks like, so tests can answer without a
/// server.
public protocol ClientTransport: Sendable {
  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// `URLSession` doing the real requests — Rust's
/// `reqwest::blocking::Client`.
///
/// The 15 seconds bound how long a request may wait without a byte
/// arriving, not how long it may take: a 32 MB blob pack from a busy
/// server is still moving after fifteen seconds, and cutting it off then
/// failed whole fetches that were making progress. A transfer that keeps
/// moving gets up to an hour. The shorter idle bound is also the connect
/// bound `URLSession` exposes: a blackholed server must fail into failover
/// and backoff in seconds, not after minutes.
private final class RedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    // Foundation can strip Authorization even after a delegate restores it.
    // Issue a fresh request after validating the destination instead.
    completionHandler(nil)
  }
}

/// The idle ceiling for an ordinary API request. It is repeated on each
/// request because some `URLSession` implementations let the request's own
/// timeout win over the session configuration's.
private let ordinaryRequestTimeout: TimeInterval = 15

public struct URLSessionTransport: ClientTransport {
  private let session: URLSession

  public init() {
    let configuration = URLSessionConfiguration.ephemeral
    // Main moves with every landing: an answer is never reused. Ephemeral
    // sessions still keep an in-memory cache unless told not to.
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = ordinaryRequestTimeout
    configuration.timeoutIntervalForResource = 3600
    #if canImport(Darwin)
      configuration.waitsForConnectivity = false
    #endif
    session = URLSession(
      configuration: configuration,
      delegate: RedirectDelegate(),
      delegateQueue: nil)
  }

  /// Follow Cairn's immutable blob and tree redirects without sending
  /// credentials or request bodies to another origin.
  public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    var current = request
    for _ in 0...5 {
      let (data, response) = try await session.data(for: current)
      guard let http = response as? HTTPURLResponse else {
        throw ClientError("the response is not HTTP")
      }
      guard let next = try Self.redirect(current, response: http) else { return (data, http) }
      current = next
    }
    throw ClientError("too many Cairn redirects")
  }

  static func redirect(_ request: URLRequest, response: HTTPURLResponse) throws -> URLRequest? {
    guard [301, 302, 303, 307, 308].contains(response.statusCode) else { return nil }
    guard let origin = request.url, let location = response.value(forHTTPHeaderField: "Location"),
      let target = URL(string: location, relativeTo: origin)?.absoluteURL,
      target.scheme?.lowercased() == origin.scheme?.lowercased(),
      target.host?.lowercased() == origin.host?.lowercased(),
      target.port == origin.port, target.user == nil, target.password == nil
    else { throw ClientError("refusing a redirect outside the Cairn server") }
    var next = request
    next.url = target
    if response.statusCode == 303 || ([301, 302].contains(response.statusCode) && request.httpMethod == "POST") {
      next.httpMethod = request.httpMethod == "HEAD" ? "HEAD" : "GET"
      next.httpBody = nil
      next.setValue(nil, forHTTPHeaderField: "Content-Length")
      next.setValue(nil, forHTTPHeaderField: "Content-Type")
    }
    return next
  }
}

/// The `config.json` a long-lived client follows, so `cairn login` (or an
/// edit of the file) takes effect on its next request without a restart.
public struct FollowedConfig: Sendable {
  /// The home holding `config.json`, resolved once: resolving it can
  /// migrate the home, which is not work for every request.
  public let homeDirectory: URL
  /// The environment whose `CAIRN_SERVER` / `CAIRN_TOKEN` override the file.
  public let environment: [String: String]

  public init(
    homeDirectory: URL = ClientConfig.home(),
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.homeDirectory = homeDirectory
    self.environment = environment
  }

  /// What identifies one version of the file: a rewrite (always a rename
  /// over it) changes the inode, and an edit in place the time or size.
  struct Stamp: Equatable {
    var device: UInt64
    var inode: UInt64
    var size: Int64
    var seconds: Int
    var nanoseconds: Int
  }

  /// The file's stamp, or nil when it cannot be read.
  func stamp() -> Stamp? {
    let path = homeDirectory.appendingPathComponent("config.json").path
    #if canImport(Darwin) || canImport(Glibc)
      var status = stat()
      guard stat(path, &status) == 0 else { return nil }
      #if canImport(Darwin)
        let modified = status.st_mtimespec
      #else
        let modified = status.st_mtim
      #endif
      return Stamp(
        device: UInt64(status.st_dev), inode: UInt64(status.st_ino), size: Int64(status.st_size),
        seconds: Int(modified.tv_sec), nanoseconds: Int(modified.tv_nsec))
    #else
      let attributes: [FileAttributeKey: Any]
      do {
        attributes = try FileManager.default.attributesOfItem(atPath: path)
      } catch {
        return nil
      }
      guard let modified = attributes[.modificationDate] as? Date else { return nil }
      let interval = modified.timeIntervalSince1970
      return Stamp(
        device: 0, inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
        size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
        seconds: Int(interval), nanoseconds: Int((interval - interval.rounded(.down)) * 1e9))
    #endif
  }
}

/// The HTTP client, Rust `Api`.
public actor ClientApi {
  /// Every server's `/api`, in the order given.
  public private(set) var roots: [String]
  /// The server group this client talks to, as `ClientConfig.normalizedServer`
  /// spells it.
  public private(set) var server: String
  /// The server that answered last — Rust's `AtomicUsize`.
  private var current = 0
  /// Incremented in the same actor-critical section that replaces `roots`,
  /// so an in-flight request carries the exact generation its evidence
  /// belongs to even when another login crosses before its answer arrives.
  private var serverGroupVersion: UInt64 = 0
  private var token: String
  private var tokenExpiresAt: TimeInterval?
  private let transport: any ClientTransport
  /// The file this client follows, and the version of it last read.
  private let followed: FollowedConfig?
  private var followedStamp: FollowedConfig.Stamp?
  /// How a failure that cannot have changed the server is tried again:
  /// the first pause, doubled after each try up to 30 seconds, for at most
  /// `window`.
  private let transientRetry: TransientRetry
  /// Reachability evidence and the recovery probes shared by concurrent
  /// retries. It is in memory only: no negative verdict can survive a
  /// process restart, and even here it never gates a request.
  private let health = ServerHealthMonitor()
  /// Refresh is best-effort and serialized. A failure waits this long before
  /// another request in this process tries it again, and is also recorded in
  /// the atomic credential state so every other client on the machine backs
  /// off instead of adding one credential round-trip to every operation.
  private var refreshingCliToken = false
  private var cliTokenRefreshNotBefore = 0.0
  /// Whether the file state already read on this rotation generation rules
  /// rotation out (most importantly a process-specific server override). It
  /// is reset whenever the followed file is taken in again, so it never
  /// becomes a sticky negative verdict.
  private var cliTokenRotationSuppressed = false

  /// The lifetime the server gives a CLI credential. Current login flows
  /// carry the answer's expiry explicitly; this is only the compatibility
  /// fallback for a browser page old enough not to post it.
  public static let cliTokenLifetime: TimeInterval = 90 * 24 * 60 * 60
  /// Rotate a CLI credential with this much of its life still left. A month
  /// is deliberately generous: a machine may be offline or the server may be
  /// down for days without letting a perfectly usable credential expire.
  private static let cliTokenRefreshMargin: TimeInterval = 30 * 24 * 60 * 60
  private static let cliTokenRefreshRetryPause: TimeInterval = 10 * 60

  /// Rust `Api::new`.
  public init(
    config: ClientConfig,
    transport: any ClientTransport = URLSessionTransport()
  ) throws {
    try self.init(config: config, transport: transport, followed: nil, stamp: nil)
  }

  /// A client whose transient-failure retries pause and give up on the
  /// given schedule, so tests need not wait out the real one.
  init(
    config: ClientConfig,
    transport: any ClientTransport,
    transientRetry: TransientRetry
  ) throws {
    try self.init(
      config: config, transport: transport, followed: nil, stamp: nil,
      transientRetry: transientRetry)
  }

  private init(
    config: ClientConfig,
    transport: any ClientTransport,
    followed: FollowedConfig?,
    stamp: FollowedConfig.Stamp?,
    transientRetry: TransientRetry = TransientRetry()
  ) throws {
    guard !config.token.isEmpty else {
      throw ClientError(
        "not signed in: run `cairn login <server> <token>` or set CAIRN_TOKEN")
    }
    let servers = ClientConfig.serverRoots(config.server)
    guard !servers.isEmpty else {
      throw ClientError(
        "no Cairn server configured: config.json is missing, unreadable or names none; run `cairn login <server> <token>` (or set CAIRN_SERVER)")
    }
    self.roots = servers.map { "\($0)/api" }
    self.server = servers.joined(separator: ",")
    self.token = config.token
    self.tokenExpiresAt = config.tokenExpiresAt
    self.transport = transport
    self.followed = followed
    self.followedStamp = stamp
    self.transientRetry = transientRetry
  }

  /// A client that follows `config.json`: before each request it checks
  /// whether the file changed and, when it did, talks to the server and with
  /// the token it now names. A daemon that runs for days uses this, so a
  /// `cairn login` to another server reaches it at once. While the file is
  /// missing, unreadable or names no server and token, the client keeps what
  /// it last read.
  public init(
    following followed: FollowedConfig,
    transport: any ClientTransport = URLSessionTransport()
  ) throws {
    // The stamp first: a rewrite landing between the two reads is then
    // taken in by the first request.
    let stamp = followed.stamp()
    try self.init(
      config: ClientConfig.load(
        homeDirectory: followed.homeDirectory, environment: followed.environment),
      transport: transport, followed: followed, stamp: stamp)
  }

  /// The server group and token in use, after taking in any change to the
  /// followed `config.json`.
  public func settings() async -> (server: String, token: String) {
    await followConfig()
    return (server, token)
  }

  /// What this process currently knows about reaching the server group.
  ///
  /// The answer is diagnostic and backoff input only. It is intentionally
  /// not a gate: callers do not have to clear a remembered `offline` verdict,
  /// because every operation still attempts the request it was asked to make.
  public func serverHealth() async -> ServerHealthState {
    await health.state
  }

  /// Asks each server's public `/health` once and records the answer.
  ///
  /// A positive answer is immediate online evidence. A negative one only
  /// means no healthy server answered this probe now; subsequent operations
  /// still run and their own answers supersede it, so a false negative can
  /// never become sticky.
  @discardableResult
  public func checkServerHealth() async -> Bool {
    await health.check {
      await self.probeServersOnce()
    }
  }

  /// Takes in the followed `config.json` when it changed since it was last
  /// read. One `stat` when it did not.
  private func followConfig() async {
    guard let followed else { return }
    let stamp = followed.stamp()
    guard let stamp, stamp != followedStamp else { return }
    let config: ClientConfig
    do {
      config = try ClientConfig.read(
        homeDirectory: followed.homeDirectory, environment: followed.environment)
    } catch {
      // Half-written or corrupt: keep what was read before and look again
      // on the next request.
      return
    }
    let servers = ClientConfig.serverRoots(config.server)
    guard !servers.isEmpty, !config.token.isEmpty else { return }
    followedStamp = stamp
    let followedServer = servers.joined(separator: ",")
    let serverChanged = followedServer != server
    let replacingCredential = serverChanged || config.token != token
    if serverChanged {
      roots = servers.map { "\($0)/api" }
      server = followedServer
      current = 0
    }
    token = config.token
    tokenExpiresAt = config.tokenExpiresAt
    if replacingCredential {
      // Backoff is evidence about the credential that failed, never about
      // its replacement. The machine-wide writer proves this before it
      // writes; the in-memory clock needs the same replacement boundary.
      cliTokenRefreshNotBefore = 0
    }
    cliTokenRotationSuppressed = false
    if serverChanged {
      // Offline or online evidence gathered from the group just left says
      // nothing about this one. In particular a recovered old server must
      // not shortcut the first backoff on the new one, nor an old outage
      // keep probing the wrong address. The generation advances in the same
      // actor-critical section as the roots it names; the suspension only
      // publishes that boundary to the health monitor.
      serverGroupVersion += 1
      await health.noteServerGroupChanged(to: serverGroupVersion)
    }
  }

  /// Mints an independent CLI credential from the credential this client is
  /// using. The server keeps the old one valid until its own expiry; the
  /// answer is the token to store and when that replacement expires, in
  /// seconds since 1970.
  public func issueCliToken() async throws -> (token: String, expiresAt: TimeInterval) {
    let answer = try await postApi("/auth/cli-token", body: .object([:]))
    guard let token = answer["token"]?.string, token.hasPrefix("cairn_cli_") else {
      throw ClientError("the server answered cli-token without a valid CLI credential")
    }
    let lifetime: TimeInterval
    if let days = answer["expiresInDays"]?.double {
      guard days.isFinite, days > 0 else {
        throw ClientError("the server answered cli-token with an invalid expiry")
      }
      lifetime = days * 24 * 60 * 60
    } else {
      lifetime = Self.cliTokenLifetime
    }
    return (token, Date().timeIntervalSince1970 + lifetime)
  }

  /// Whether the CLI credential in use is close enough to expiry to rotate.
  /// A missing expiry is how configs written before credential refresh say
  /// "unknown": rotate once, then carry every replacement's expiry forward.
  private func cliTokenNeedsRefresh(_ token: String, expiresAt: TimeInterval?, now: TimeInterval) -> Bool {
    guard token.hasPrefix("cairn_") else { return false }
    guard let expiresAt else { return true }
    return expiresAt <= now + Self.cliTokenRefreshMargin
  }

  /// Takes in the followed config and rotates its credential when due. The
  /// daemon calls this on its maintenance clock as well as requests calling
  /// it before use: a machine idle through the whole refresh margin still
  /// has its credential renewed before expiry. It never throws; a failure is
  /// retried on a later maintenance pass or request.
  public func maintainCredentials() async {
    await followConfig()
    await refreshFollowedCliTokenIfNeeded()
  }

  /// Rotates the followed file's CLI credential before it can expire.
  ///
  /// This is deliberately part of the client, not of an external shim or
  /// repair job: every long-lived daemon already follows `config.json`, so
  /// the same path that notices a login keeps the credential it uses alive.
  /// Refresh is best-effort. A server or network failure must not fail an
  /// operation that the current credential can still serve, so failures only
  /// back the next attempt off.
  private func refreshFollowedCliTokenIfNeeded() async {
    guard let followed, followed.environment["CAIRN_TOKEN"] == nil, !refreshingCliToken else { return }
    let now = Date().timeIntervalSince1970
    guard now >= cliTokenRefreshNotBefore,
      !cliTokenRotationSuppressed,
      cliTokenNeedsRefresh(token, expiresAt: tokenExpiresAt, now: now)
    else { return }
    // The credential state whose rotation is in flight is the file's.
    // Capture it once read so a failure cannot attach its backoff to a login
    // that replaced the credential while the network request was in flight.
    var rotatingFileServer: String?
    var rotatingFileToken: String?
    refreshingCliToken = true
    defer { refreshingCliToken = false }
    // One machine-wide credential mint may be in flight. This separate lock
    // may span the network request because ordinary config writes never take
    // it; a stalled server therefore cannot stall a settings edit. Manual
    // token login takes the same lock only around its adoption-or-exchange
    // decision: it may wait behind a slow live mint, but must never answer
    // that wait by minting an independent credential of its own.
    // Config-lock critical sections below still never span the network. It is
    // held into the failure epilogue as well: the machine-wide backoff is
    // written before another process may become the next minter.
    let rotationLock: ConfigFileLock
    do {
      guard let acquired = try ConfigFileLock.acquire(
        homeDirectory: followed.homeDirectory, blocking: false,
        file: "config.json.refresh.lock")
      else { return }
      rotationLock = acquired
    } catch {
      cliTokenRefreshNotBefore = Date().timeIntervalSince1970 + Self.cliTokenRefreshRetryPause
      return
    }
    defer { rotationLock.unlock() }

    do {
      // The rotation lock serializes concurrent minters, but it cannot carry
      // a failure after the process that made it has moved on. That verdict
      // lives in the credential object itself, so a fleet of short-lived CLIs
      // does not take turns minting one doomed replacement each while the
      // server is down or the credential can no longer authorize rotation.
      if let machineNotBefore = ClientConfig.tokenRefreshNotBefore(
        homeDirectory: followed.homeDirectory),
        now < machineNotBefore,
        // The only legitimate writer backs off for one fixed pause. A copied,
        // restored or corrupted config carrying a farther future must not
        // become a persistent negative verdict that disables rotation.
        machineNotBefore <= now + Self.cliTokenRefreshRetryPause
      {
        cliTokenRefreshNotBefore = max(cliTokenRefreshNotBefore, machineNotBefore)
        return
      }

      // Read under the config lock, drop it while minting the replacement,
      // then take it again and prove the file still names the same server
      // and credential before writing. A login in between is never
      // overwritten; a non-cooperating edit is never made worse either.
      let fileConfig: ClientConfig
      do {
        guard let lock = try ConfigFileLock.acquire(
          homeDirectory: followed.homeDirectory, blocking: false)
        else { return }
        defer { lock.unlock() }
        fileConfig = try ClientConfig.read(
          homeDirectory: followed.homeDirectory, environment: [:])
      }
      // A process-specific CAIRN_SERVER override may name a different
      // account database entirely. Minting there but writing the replacement
      // into the file's server state would poison every non-override client;
      // such a process needs CAIRN_TOKEN or its own CAIRN_HOME, not a shared
      // rotation.
      guard fileConfig.normalizedServer == server,
        fileConfig.token == token,
        cliTokenNeedsRefresh(fileConfig.token, expiresAt: fileConfig.tokenExpiresAt, now: now)
      else {
        // This exact file generation cannot or need not rotate. Do not make
        // every operation stat-lock-read-parse the same answer again; any
        // edit that makes rotation possible also changes the followed stamp,
        // which clears the suppression in followConfig.
        cliTokenRotationSuppressed = true
        return
      }
      rotatingFileServer = fileConfig.normalizedServer
      rotatingFileToken = fileConfig.token
      let issued = try await issueCliToken()
      var writtenStamp: FollowedConfig.Stamp?
      do {
        guard let lock = try ConfigFileLock.acquire(
          homeDirectory: followed.homeDirectory, blocking: false)
        else {
          // The mint already happened. Even though a writer currently holds
          // the file — possibly a login whose replacement will make this
          // backoff unnecessary — the failure epilogue must get its chance
          // to coordinate the machine instead of silently freeing every
          // process to mint again.
          throw ClientError("config.json is busy after credential rotation")
        }
        defer { lock.unlock() }
        let currentConfig = try ClientConfig.read(
          homeDirectory: followed.homeDirectory, environment: [:])
        guard currentConfig.server == fileConfig.server,
          currentConfig.token == fileConfig.token,
          cliTokenNeedsRefresh(
            currentConfig.token, expiresAt: currentConfig.tokenExpiresAt, now: now)
        else { return }
        var updated = currentConfig
        updated.token = issued.token
        updated.tokenExpiresAt = issued.expiresAt
        try updated.writeUnlocked(homeDirectory: followed.homeDirectory)
        // Take the written file's stamp while the lock still excludes every
        // cooperating writer. Stamping after unlocking could attribute a
        // later login's file version to the token still in memory here,
        // hiding that login from follow-up requests entirely.
        writtenStamp = followed.stamp()
      }
      token = issued.token
      tokenExpiresAt = issued.expiresAt
      followedStamp = writtenStamp
      cliTokenRefreshNotBefore = 0
    } catch is CancellationError {
      // Cancellation says nothing about the server or credential. Recording
      // it as rotation evidence would manufacture exactly the false negative
      // this backoff exists to bound.
      return
    } catch let error as URLError where error.code == .cancelled {
      return
    } catch {
      let retryAt = Date().timeIntervalSince1970 + Self.cliTokenRefreshRetryPause
      // Best effort like the refresh itself: the next request can still use
      // the credential it already has, and a missing backoff must never turn
      // into a failure of that request. When the write does land it is part
      // of the same atomic config object login and rotation already merge.
      if let rotatingFileServer, let rotatingFileToken {
        // The actor is re-entered while minting. If a concurrent request
        // already followed the replacement login, the old credential's
        // failure must not reattach this process's backoff after that reset.
        if server == rotatingFileServer, token == rotatingFileToken {
          cliTokenRefreshNotBefore = retryAt
        }
        try? ClientConfig.writeTokenRefreshNotBefore(
          retryAt, homeDirectory: followed.homeDirectory,
          server: rotatingFileServer, token: rotatingFileToken)
      } else {
        // A failure before the file's credential could even be proved (most
        // importantly an unreadable config) is not machine evidence about
        // that credential, but this process need not retry its local parse
        // on every operation either.
        cliTokenRefreshNotBefore = retryAt
      }
    }
  }

  /// Sends a request, and tries again on the ``TransientRetry`` schedule
  /// while the failure cannot have changed anything on the server. For an
  /// `idempotent` one (a read: asking again changes nothing) that is every
  /// transient failure — a timeout, a lost or refused connection, a 502,
  /// 503 or 504. A long fetch is hundreds of such reads; one busy moment
  /// on the server must not fail all of them. A write is repeated only
  /// when the failure proves the request never arrived — the connection
  /// was refused, so not a byte of it reached the server, or the server's
  /// load shedder answered before routing it: a server that is restarting
  /// or momentarily overloaded then no longer fails a push outright, while
  /// a write whose fate is uncertain (it may have landed before the
  /// connection dropped) is still never repeated.
  private func send(
    idempotent: Bool = false,
    _ makeRequest: (String) throws -> URLRequest
  ) async throws -> (Data, HTTPURLResponse) {
    let clock = ContinuousClock()
    let deadline = clock.now + transientRetry.window
    var pause = transientRetry.firstPause
    while true {
      let outcome: Result<(Data, HTTPURLResponse), any Error>
      do {
        outcome = .success(try await sendOnce(idempotent: idempotent, makeRequest))
      } catch {
        outcome = .failure(error)
      }
      let transient: Bool
      var wait = pause
      var waitIsRetryAfterFloor = false
      var probeWhileWaiting = false
      switch outcome {
      case .success((_, let response)):
        let retryAfter = Self.loadShedRetryAfter(response)
        // A write is repeated after a server answer only when the answer
        // is the load shedder's pre-routing refusal: it carries a numeric
        // Retry-After, and no part of the request was handled.
        transient = (idempotent && [502, 503, 504].contains(response.statusCode))
          || retryAfter != nil
        if transient, let retryAfter {
          wait = max(pause, .seconds(retryAfter))
          waitIsRetryAfterFloor = true
        }
      case .failure(let error as URLError):
        transient = idempotent
          ? error.code.retriesAfterAPause
          : error.code.provesTheRequestNeverArrived
        probeWhileWaiting = transient && error.code.healthProbeCanShortenBackoff
      case .failure:
        transient = false
      }
      let remaining = clock.now.duration(to: deadline)
      guard transient, wait < remaining else { return try outcome.get() }
      // Exponential backoff without jitter makes every concurrent client
      // wake in lockstep after the same outage: each retry wave is itself a
      // small fleet-wide thundering herd. Keep the same mean pause but spread
      // it around the nominal backoff; a Retry-After floor instead gets only
      // extra spread, so no client returns before the server asked it to.
      let baseNanoseconds =
        wait.components.seconds * 1_000_000_000
        + wait.components.attoseconds / 1_000_000_000
      if baseNanoseconds > 0 {
        let half = max(1, baseNanoseconds / 2)
        let jittered = waitIsRetryAfterFloor
          ? baseNanoseconds + Int64.random(in: 0...half)
          : Int64.random(in: half...baseNanoseconds + half)
        let remainingNanoseconds =
          remaining.components.seconds * 1_000_000_000
          + remaining.components.attoseconds / 1_000_000_000
        // Spread never extends the retry window either: the next attempt
        // still starts inside the budget `wait` itself fitted into.
        let backoff = Duration.nanoseconds(min(jittered, remainingNanoseconds))
        if probeWhileWaiting {
          // A refused connection left the server's state unknown. While the
          // backoff runs, the shared monitor probes `/health`; positive
          // evidence shortens the pause, negative evidence never extends or
          // gates it, and the retried request remains the ultimate check.
          let recovered = try await health.waitForRecovery(for: backoff) {
            await self.probeServersOnce()
          }
          if recovered {
            // Positive evidence wakes every waiter of this process in the
            // same instant, and the outage proved the fleet sees the same
            // server: unspread, the recovery wave is the lockstep thundering
            // herd the backoff jitter exists to prevent, arriving when the
            // server just came back. A quarter of a second spreads hundreds
            // of waiters without delaying one materially; the cap keeps the
            // retry inside the window the pause itself fitted into.
            let herdSpreadNanoseconds: Int64 = 250_000_000
            let left = clock.now.duration(to: deadline)
            let leftNanoseconds =
              left.components.seconds * 1_000_000_000
              + left.components.attoseconds / 1_000_000_000
            let spread = min(
              Int64.random(in: 0...min(half, herdSpreadNanoseconds)), leftNanoseconds)
            if spread > 0 {
              try await Task.sleep(for: .nanoseconds(spread))
            }
          }
        } else {
          // An HTTP 502/503/504 is already fresh evidence from the server
          // path, and a timeout may mean saturation rather than absence.
          // Health can answer while the route's memory budget is still full,
          // and Retry-After is explicit backpressure, so none of these waits
          // may be short-circuited by a probe.
          try await Task.sleep(for: backoff)
        }
      }
      pause = min(pause * 2, .seconds(30))
    }
  }

  /// The seconds of Cairn's pre-routing load-shed refusal, or nil when a
  /// 503 is any other server answer. `MemoryBudgetBusy` is raised before
  /// the request reaches its route and always carries a numeric
  /// `Retry-After`; a plain 503, or one whose header is a HTTP date, does
  /// not prove that a write was never handled.
  private static func loadShedRetryAfter(_ response: HTTPURLResponse) -> Int64? {
    guard response.statusCode == 503,
      let delay = response.value(forHTTPHeaderField: "Retry-After")?
        .trimmingCharacters(in: .whitespaces),
      !delay.isEmpty, delay.utf8.allSatisfy({ (48...57).contains($0) })
    else { return nil }
    return Int64(delay) ?? Int64.max
  }

  /// Positive transport evidence, published only while the group that
  /// produced it is still the group this client is configured with. The
  /// monitor keeps its own generation check as well; this actor-local check
  /// is the authoritative boundary because it is made beside the roots that
  /// generated the evidence, with no cross-actor ordering window.
  private func noteRequestAnswered(serverGroup: UInt64) async {
    guard serverGroup == serverGroupVersion else { return }
    await health.noteRequestAnswered(serverGroup: serverGroup)
  }

  /// Negative transport evidence, bounded to its server group in the same
  /// way as positive evidence.
  private func noteRequestGroupUnreachable(serverGroup: UInt64) async {
    guard serverGroup == serverGroupVersion else { return }
    await health.noteRequestGroupUnreachable(serverGroup: serverGroup)
  }

  /// Sends a request to the servers in turn until one answers with
  /// something other than "unavailable" — Rust `Api::send`. A write moves
  /// to the next server only when the failure proves it never arrived:
  /// a write that timed out may have landed on the first server, and
  /// asking the next one would apply it twice.
  private func sendOnce(
    idempotent: Bool = false,
    _ makeRequest: (String) throws -> URLRequest
  ) async throws -> (Data, HTTPURLResponse) {
    await followConfig()
    await refreshFollowedCliTokenIfNeeded()
    // The actor is re-entered while the network request is in flight, and a
    // concurrent request may follow a login to another server group. Snapshot
    // the group membership, its credential and the health generation this
    // attempt is evidence about. Otherwise failover after a login could index
    // a replaced `roots` array, send the replacement login's token to the
    // group just left, or let the old group's late answer mark its
    // replacement online.
    let attemptedRoots = roots
    let attemptedToken = token
    let evidenceServerGroup = serverGroupVersion
    let start = current
    var lastError: Error? = nil
    var groupAnswered = false
    var groupUnreachable = false
    for offset in 0..<attemptedRoots.count {
      let index = (start + offset) % attemptedRoots.count
      var request = try makeRequest(attemptedRoots[index])
      request.timeoutInterval = ordinaryRequestTimeout
      request.setValue("Bearer \(attemptedToken)", forHTTPHeaderField: "Authorization")
      // The server refuses clients older than it serves, saying to update.
      request.setValue(String(CairnClientRelease.current), forHTTPHeaderField: CairnClientRelease.header)
      // Packs and archives come back as LZFSE, which every platform
      // decodes without a system `libzstd`.
      request.setValue(PackEncoding.lzfse.rawValue, forHTTPHeaderField: PackEncoding.acceptHeader)
      do {
        let reply = try await transport.data(for: request)
        if Self.loadShedRetryAfter(reply.1) != nil {
          // The load shedder is part of the server application and answers
          // before routing. Busy is not offline.
          groupAnswered = true
          await noteRequestAnswered(serverGroup: evidenceServerGroup)
        } else if [502, 503, 504].contains(reply.1.statusCode) {
          groupUnreachable = true
        } else {
          // Any other HTTP answer proves that the server application was
          // reached, even when it refuses this particular request.
          groupAnswered = true
          await noteRequestAnswered(serverGroup: evidenceServerGroup)
        }
        if offset + 1 < attemptedRoots.count,
          (idempotent && [502, 503, 504].contains(reply.1.statusCode))
            || Self.loadShedRetryAfter(reply.1) != nil
        {
          lastError = ClientError("\(attemptedRoots[index]) is unavailable")
          continue
        }
        if offset + 1 == attemptedRoots.count, groupUnreachable, !groupAnswered {
          await noteRequestGroupUnreachable(serverGroup: evidenceServerGroup)
        }
        if roots == attemptedRoots {
          current = index
        }
        return reply
      } catch let error as URLError {
        // Cancellation and client-side URL mistakes are not evidence about
        // the server; network reachability failures are.
        if error.code.retriesOnNextServer {
          groupUnreachable = true
        }
        guard error.code.retriesOnNextServer
          && (idempotent || error.code.provesTheRequestNeverArrived)
        else {
          // A write whose fate is uncertain may not ask the other members,
          // so their reachability stays unknown; with only one member the
          // failure already is the group's answer.
          if attemptedRoots.count == 1, groupUnreachable {
            await noteRequestGroupUnreachable(serverGroup: evidenceServerGroup)
          }
          throw error
        }
        lastError = error
        continue
      }
      // Any other failure — a bad URL, a cancelled task, a TLS error —
      // fails the request, Rust `Err(e) => return Err(e.into())`.
    }
    // Offline evidence belongs to the server group, not to one member of
    // it. A member that refuses a connection while the request is failing
    // over says nothing by itself; only when every server the request was
    // allowed to try has failed without any answer is the group offline.
    if groupUnreachable, !groupAnswered {
      await noteRequestGroupUnreachable(serverGroup: evidenceServerGroup)
    }
    throw lastError ?? ClientError("no server answered")
  }

  /// One round of lightweight health probes, trying the server that answered
  /// last first. The probe uses the transport directly rather than `send`:
  /// recovery detection must never recursively enter the retry machinery it
  /// is feeding. Any server whose health route answers `ok` makes the group
  /// reachable; a request that needs a route that is still down will discover
  /// that authoritative fact when it is retried.
  private func probeServersOnce() async -> (healthy: Bool, serverGroup: UInt64) {
    await followConfig()
    let probedRoots = roots
    let probedToken = token
    let evidenceServerGroup = serverGroupVersion
    guard !probedRoots.isEmpty else { return (false, evidenceServerGroup) }
    let start = current
    for offset in 0..<probedRoots.count {
      let index = (start + offset) % probedRoots.count
      do {
        var request = URLRequest(url: try endpoint(probedRoots[index], "/health"))
        request.httpMethod = "GET"
        request.timeoutInterval = transientRetry.probeTimeoutInterval
        request.setValue("Bearer \(probedToken)", forHTTPHeaderField: "Authorization")
        request.setValue(String(CairnClientRelease.current), forHTTPHeaderField: CairnClientRelease.header)
        let (body, response) = try await transport.data(for: request)
        guard response.statusCode == 200 else { continue }
        let answer = try? JSONDecoder().decode(JSONValue.self, from: body)
        if answer?["ok"]?.boolean == true {
          // The healthy member answers the retried request first as well.
          // Without this, recovery detection can know the second member is
          // healthy while every real retry still pays the first member's
          // blackhole timeout before failover reaches it. A login replacing
          // the roots while the probe was in flight keeps its own ordering.
          if roots == probedRoots {
            current = index
          }
          return (true, evidenceServerGroup)
        }
      } catch {
        continue
      }
    }
    return (false, evidenceServerGroup)
  }

  /// Non-2xx becomes a `ClientError` carrying the server's
  /// `error.message` and the status — Rust `Api::check`.
  private static func check(
    _ reply: (Data, HTTPURLResponse)
  ) throws -> (Data, HTTPURLResponse) {
    guard (200..<300).contains(reply.1.statusCode) else {
      let body: JSONValue
      do {
        body = try JSONDecoder().decode(JSONValue.self, from: reply.0)
      } catch {
        // `resp.json().unwrap_or(Value::Null)`.
        body = .null
      }
      let message = body["error"]?["message"]?.string ?? "request failed"
      throw ClientError(
        "\(message) (\(httpStatusText(reply.1.statusCode)))", httpStatus: reply.1.statusCode)
    }
    return reply
  }

  /// `resp.json()?` — the answer body as `Value`.
  private static func decodeJSON(of reply: (Data, HTTPURLResponse)) throws -> JSONValue {
    do {
      return try JSONDecoder().decode(JSONValue.self, from: reply.0)
    } catch {
      throw ClientError(
        "the answer is not JSON", underlying: error)
    }
  }

  /// `format!("{root}{path}")` parsed into a URL.
  private func endpoint(_ root: String, _ path: String) throws -> URL {
    guard let url = URL(string: root + path) else {
      throw ClientError("bad URL \(root)\(path)")
    }
    return url
  }

  private func get(_ root: String, _ path: String) throws -> URLRequest {
    var request = URLRequest(url: try endpoint(root, path))
    request.httpMethod = "GET"
    return request
  }

  private func postJSON(_ root: String, _ path: String, body: JSONValue) throws
    -> URLRequest
  {
    var request = URLRequest(url: try endpoint(root, path))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try body.encoded()
    return request
  }

  private func postBody(_ root: String, _ path: String, body: Data) throws
    -> URLRequest
  {
    var request = URLRequest(url: try endpoint(root, path))
    request.httpMethod = "POST"
    request.httpBody = body
    return request
  }

  // MARK: - any `/api` route

  /// Any `/api` route (not only `/api/vcs`) — Rust `Api::get_api`.
  public func getApi(_ path: String) async throws -> JSONValue {
    let reply = try await send(idempotent: true) { root in try self.get(root, path) }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::delete_api`.
  public func deleteApi(_ path: String) async throws -> JSONValue {
    let reply = try await send { root in
      var request = URLRequest(url: try self.endpoint(root, path))
      request.httpMethod = "DELETE"
      return request
    }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Any `/api` route (not only `/api/vcs`) — Rust `Api::post_api`.
  public func postApi(_ path: String, body: JSONValue) async throws -> JSONValue {
    let reply = try await send { root in try self.postJSON(root, path, body: body) }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  // MARK: - `/api/vcs` routes

  /// Rust `Api::get`.
  public func get(_ path: String) async throws -> JSONValue {
    let reply = try await send(idempotent: true) { root in try self.get(root, "/vcs\(path)") }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::post` as the workspace protocol asks it: exactly two
  /// arguments, with the idempotent form below carrying the retry flag.
  public func post(_ path: String, body: JSONValue) async throws -> JSONValue {
    try await post(path, body: body, idempotent: false)
  }

  /// Rust `Api::post`. `idempotent` marks a POST that is a read in
  /// effect — the body only carries what a GET cannot, and asking again
  /// changes nothing on the server — so transient failures are retried
  /// like a read's.
  public func post(_ path: String, body: JSONValue, idempotent: Bool = false) async throws -> JSONValue {
    let reply = try await send(idempotent: idempotent) { root in
      try self.postJSON(root, "/vcs\(path)", body: body)
    }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::post_bytes` — a zstd body.
  public func postBytes(_ path: String, _ bytes: Data) async throws -> JSONValue {
    let reply = try await send { root in
      var request = try self.postBody(root, "/vcs\(path)", body: bytes)
      request.setValue(PackEncoding.lzfseContentType, forHTTPHeaderField: "Content-Type")
      return request
    }
    return try Self.decodeJSON(of: Self.check(reply))
  }

  /// Rust `Api::bytes` — a raw body.
  ///
  /// When the answer names the blob it is (a file read redirects to
  /// `/blobs/<id>`; the file route also sends `x-cairn-blob`), the bytes
  /// are checked against it: an answer cut short throws instead of
  /// returning a shorter file. A `cairn cat` into a file left partial files
  /// behind that way (2026-12-16).
  public func bytes(_ path: String) async throws -> Data {
    let reply = try await send(idempotent: true) { root in try self.get(root, "/vcs\(path)") }
    let (data, response) = try Self.check(reply)
    try Self.verifyNamedBlob(data, response: response, what: path)
    return data
  }

  /// The blob id an answer says its body is, if it names one.
  static func namedBlob(_ response: HTTPURLResponse) -> String? {
    if let header = response.value(forHTTPHeaderField: "x-cairn-blob"), !header.isEmpty {
      return header
    }
    if let url = response.url, url.deletingLastPathComponent().lastPathComponent == "blobs" {
      return url.lastPathComponent
    }
    return nil
  }

  /// Throws when `data` is not the blob `response` names. A name that is
  /// not a blob id (64 lowercase hex digits) is no claim and is ignored.
  static func verifyNamedBlob(_ data: Data, response: HTTPURLResponse, what: String) throws {
    guard let named = namedBlob(response), named.count == 64,
      named.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) })
    else { return }
    let hasher = BLAKE3()
    hasher.update(data: data)
    guard hexString(hasher.finalizeData()) == named else {
      throw ClientError(
        "the server's answer for \(what) is not its content (\(data.count) bytes; cut short?)")
    }
  }

  /// Rust `Api::blob`.
  public func blob(_ blobId: String) async throws -> Data {
    try await bytes("/blobs/\(blobId)")
  }

  /// An LZFSE answer, unpacked. A zstd answer means the server predates
  /// LZFSE packing and has to be updated.
  static func unpack(_ packed: Data, what: String) throws -> Data {
    do {
      return try Lzfse.decompress(packed, upTo: Int.max)
    } catch .notLzfse(found: .zstd) {
      throw ClientError("the server answered the \(what) in zstd: update cairn-server to a release that packs LZFSE")
    } catch {
      throw ClientError("unpack the \(what): \(error)")
    }
  }

  /// Whether a pack arrived whole: the server streams it in pieces and, when
  /// a later piece fails, stops before the end-of-stream block.
  static func endsItsStream(_ body: Data) -> Bool {
    body.suffix(Lzfse.endOfStreamBlock.count).elementsEqual(Lzfse.endOfStreamBlock)
  }

  /// Many blobs in one request, `len`-framed and LZFSE-compressed like
  /// the upload chunks, in the order the ids were asked for. `nil` when
  /// the server is too old to know the route — Rust `Api::blobs_pack`.
  /// Throws ``BlobPackCutShort`` when the answer stopped before its end.
  public func blobsPack(_ blobIds: [String]) async throws -> [Data]? {
    let reply = try await send(idempotent: true) { root in
      try self.postJSON(
        root, "/vcs/blobs/pack",
        body: json(["ids": .array(blobIds.map(JSONValue.string))]))
    }
    if reply.1.statusCode == 404 {
      return nil
    }
    let body = try Self.check(reply).0
    guard PackEncoding.of(body) != .lzfse || Self.endsItsStream(body) else {
      throw BlobPackCutShort(receivedBytes: body.count)
    }
    let raw: Data
    do {
      raw = try Lzfse.decompress(body, upTo: Int.max)
    } catch .notLzfse(found: .zstd) {
      throw ClientError("the server answered the blob pack in zstd: update cairn-server to a release that packs LZFSE")
    } catch {
      throw BlobPackUndecodable(reason: error.description, bytes: body.count)
    }
    var blobs: [Data] = []
    var offset = 0
    while offset < raw.count {
      guard offset + 8 <= raw.count else {
        throw ClientError("a pack frame is cut short")
      }
      var length: UInt64 = 0
      for byte in raw[offset..<(offset + 8)].reversed() {
        length = (length << 8) | UInt64(byte)
      }
      guard length <= UInt64(raw.count - offset - 8) else {
        throw ClientError("a pack frame is cut short")
      }
      blobs.append(raw[(offset + 8)..<(offset + 8 + Int(length))])
      offset += 8 + Int(length)
    }
    guard blobs.count == blobIds.count else {
      throw ClientError(
        "the pack came back with \(blobs.count) blobs, asked for \(blobIds.count)")
    }
    return blobs
  }

  /// Rust `Api::upload` — the new blob's id.
  ///
  /// A blob is named by its contents, so asking again can never apply the
  /// write twice: the second try either stores the identical bytes under
  /// the identical id or finds them already stored. It is retried like a
  /// read, and a server restart in the middle of a push no longer fails the
  /// blobs that were in flight when it started.
  public func upload(_ bytes: Data) async throws -> String {
    let reply = try await send(idempotent: true) { root in
      try self.postBody(root, "/vcs/blobs", body: bytes)
    }
    return try Self.decodeJSON(of: Self.check(reply))["id"]?.string ?? ""
  }

  /// Uploads whichever of `files` (id and contents, read on demand) the
  /// server does not have yet. Returns how many were sent — Rust
  /// `Api::upload_missing`.
  ///
  /// They go in compressed chunks of about `chunkByteLimit`, four at a
  /// time, each read only when its chunk is built; a chunk that fails is
  /// sent again, up to three times in all.
  ///
  /// `nonisolated`: the chunk list and the worker tasks it feeds are a
  /// purely local pipeline; only the network calls hop onto the actor.
  public nonisolated func uploadMissing(
    _ files: [(blobId: String, path: URL)]
  ) async throws -> Int {
    let chunkByteLimit: UInt64 = 16 << 20
    var missing = Set<String>()
    var offset = 0
    while offset < files.count {
      try Task.checkCancellation()
      let slice = files[offset..<min(offset + 2000, files.count)]
      let answer = try await post(
        "/blobs/missing",
        body: json(["ids": .array(slice.map { .string($0.blobId) })]),
        idempotent: true)
      missing.formUnion(answer["missing"]?.array?.compactMap(\.string) ?? [])
      offset += slice.count
    }
    // Each missing file once, grouped by size into chunks.
    var chunks: [[(blobId: String, path: URL)]] = []
    var chunkSize: UInt64 = 0
    for file in files where missing.remove(file.blobId) != nil {
      try Task.checkCancellation()
      let length: UInt64
      do {
        length = UInt64(
          try file.path.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
      } catch {
        length = 0
      }
      if chunks.isEmpty
        || (chunkSize + length > chunkByteLimit && !(chunks.last?.isEmpty ?? false))
      {
        chunks.append([])
        chunkSize = 0
      }
      chunks[chunks.count - 1].append(file)
      chunkSize += length
    }
    let sent = chunks.reduce(0) { $0 + $1.count }
    let readyChunks = chunks
    let cursor = ChunkCursor(count: readyChunks.count)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<min(4, readyChunks.count) {
        group.addTask {
          while let index = await cursor.next() {
            try Task.checkCancellation()
            try await self.uploadChunk(readyChunks[index])
          }
        }
      }
      try await group.waitForAll()
    }
    return sent
  }

  /// One chunk: built, compressed, and sent until the server takes it —
  /// Rust `Api::upload_chunk`.
  private func uploadChunk(_ files: [(blobId: String, path: URL)]) async throws {
    var raw = Data()
    for file in files {
      try Task.checkCancellation()
      let bytes = try Data(contentsOf: file.path)
      var head = UInt64(bytes.count).littleEndian
      raw.append(Data(bytes: &head, count: 8))
      raw.append(bytes)
    }
    let body: Data
    do {
      body = try Lzfse.compress(raw)
    } catch {
      throw ClientError("compress an upload chunk: \(error)")
    }
    var lastError: Error? = nil
    for attempt in 0..<3 {
      try Task.checkCancellation()
      if attempt > 0 {
        try await Task.sleep(for: .milliseconds(500 << attempt))
      }
      let reply: (Data, HTTPURLResponse)
      do {
        // Every blob in the chunk is named by its contents and the answer
        // is verified id by id below, so the chunk is as repeatable as a
        // read: a retry after an uncertain failure stores the identical
        // bytes again, never a write applied twice. The transient schedule
        // then rides out a server restart instead of the three tries here
        // failing a push that was unlucky enough to overlap one.
        reply = try Self.check(
          await send(idempotent: true) { root in
            try self.postBody(root, "/vcs/blobs/chunk", body: body)
          })
      } catch {
        if error is CancellationError { throw error }
        lastError = error
        continue
      }
      let echoed = try Self.decodeJSON(of: reply)["ids"]?.array?.compactMap(\.string) ?? []
      for (index, file) in files.enumerated() {
        let got = index < echoed.count ? echoed[index] : ""
        guard got == file.blobId else {
          throw ClientError("\(file.path.path) changed while uploading")
        }
      }
      return
    }
    throw lastError ?? ClientError("the chunk was not sent")
  }

  /// The repository's `main` sequence — Rust `Api::main`.
  public func main(repo: String) async throws -> UInt64 {
    let answer = try await get("/repos/\(percentEncode(repo))")
    guard let sequence = answer["repo"]?["main"]?.unsignedInteger else {
      throw ClientError("repository \(repo) did not return a valid main sequence")
    }
    return sequence
  }
}

/// The next unclaimed chunk index — Rust's `AtomicUsize` worker counter.
private actor ChunkCursor {
  private var nextIndex = 0
  private let count: Int

  init(count: Int) {
    self.count = count
  }

  func next() -> Int? {
    guard nextIndex < count else { return nil }
    defer { nextIndex += 1 }
    return nextIndex
  }
}

extension URLError.Code {
  /// Rust's `e.is_connect() || e.is_timeout()`: the failure is about
  /// reaching the server, not about the request, so the next server gets
  /// a turn.
  fileprivate var retriesOnNextServer: Bool {
    switch self {
    case .timedOut, .cannotFindHost, .cannotConnectToHost,
      .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed:
      return true
    default:
      return false
    }
  }

  /// The server was reached or is coming back (busy, restarting, a
  /// dropped connection), so the same read may answer in a moment. A
  /// machine that is offline or cannot resolve the name fails at once:
  /// waiting minutes would only hide that.
  fileprivate var retriesAfterAPause: Bool {
    switch self {
    case .timedOut, .networkConnectionLost, .cannotConnectToHost:
      return true
    default:
      return false
    }
  }

  /// A healthy probe is meaningful recovery evidence for a refused
  /// connection: the server was absent and is now back. It is not meaningful
  /// for a timeout or dropped connection, which a busy server also produces:
  /// health can answer quickly while the route that failed is still
  /// saturated, so those failures keep their full exponential backoff.
  fileprivate var healthProbeCanShortenBackoff: Bool {
    self == .cannotConnectToHost
  }

  /// The connection was refused: not a byte of the request reached the
  /// server, so even a write may be asked again — its first try never
  /// arrived. This is the one failure a server restart or crash loop
  /// produces while the network itself is fine, and the one under which
  /// repeating a write can never apply it twice. Timeouts and lost
  /// connections are uncertain: the request may already have landed.
  fileprivate var provesTheRequestNeverArrived: Bool {
    self == .cannotConnectToHost
  }
}

/// Percent-encodes a query or path value (keeping `/`) — Rust `enc`.
public func percentEncode(_ value: String) -> String {
  var result = ""
  for byte in value.utf8 {
    switch byte {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"),
      UInt8(ascii: "a")...UInt8(ascii: "z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"),
      UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."),
      UInt8(ascii: "~"), UInt8(ascii: "/"):
      result.append(Character(UnicodeScalar(byte)))
    default:
      result += String(format: "%%%02X", byte)
    }
  }
  return result
}
