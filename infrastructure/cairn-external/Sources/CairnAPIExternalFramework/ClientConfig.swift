import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Everything the client keeps lives under `~/.cairn`:
///
/// - `config.json`: the server and the token (from `cairn login`)
/// - `daemon.json`: where the running daemon listens, and its secret
/// - `workspaces/<id>.json`: one file per mounted workspace
/// - `blobs/`: downloaded file contents, shared by every workspace
public struct ClientConfig: Codable, Sendable, Equatable {
  /// The non-credential config key carrying the next time any client on this
  /// machine may try rotating the credential again. It lives in the existing
  /// config object rather than a side file so credential writes, readers and
  /// future clients all treat it as part of the one atomic credential state.
  static let tokenRefreshNotBeforeKey = "tokenRefreshNotBefore"
  /// How long the rotation-failure epilogue may wait for an in-flight
  /// config writer before deciding the machine-wide backoff could not be
  /// recorded. Config critical sections are small file replacements, so one
  /// second is coordination with a live writer, not permission to hang
  /// behind a wedged one.
  static let tokenRefreshBackoffWriteLockWait: TimeInterval = 1

  /// The server address(es) — a comma-separated group is allowed.
  public var server: String
  /// The bearer token from `cairn login`.
  public var token: String
  /// When the bearer token stops being accepted, in seconds since 1970.
  /// Alight API keys and delegation tokens are not Cairn session credentials
  /// and leave this empty; a missing value on a CLI token means the client
  /// must refresh it once to learn the replacement's expiry.
  public var tokenExpiresAt: TimeInterval?

  public init(server: String = "", token: String = "", tokenExpiresAt: TimeInterval? = nil) {
    self.server = server
    self.token = token
    self.tokenExpiresAt = tokenExpiresAt
  }

  /// The `~/.cairn` directory — `CAIRN_HOME` when set, else the shared
  /// App Group home on macOS, else `.cairn` under the user directory.
  /// Rust `config::home`.
  public static func home(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if let directory = environment["CAIRN_HOME"] {
      return URL(fileURLWithPath: directory)
    }
    let user = environment["USERPROFILE"] ?? environment["HOME"] ?? "."
    #if os(macOS)
      if let groupHome = appGroupHome(at: URL(fileURLWithPath: user)) {
        return groupHome
      }
    #endif
    return URL(fileURLWithPath: user).appendingPathComponent(".cairn", isDirectory: true)
  }

  #if os(macOS)
    /// Cairn's File Provider extension runs in a separate sandboxed
    /// process. The signed app, CLI, daemon and extension therefore share
    /// state through the existing Cairn App Group. An unsigned
    /// development build falls back to the traditional home directory.
    /// Rust `config::app_group_home`.
    public static func appGroupHome(
      environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
      let user = environment["USERPROFILE"] ?? environment["HOME"] ?? "."
      return appGroupHome(at: URL(fileURLWithPath: user))
    }

    /// The migration into the App Group container, Rust
    /// `app_group_home_at`.
    private static func appGroupHome(at user: URL) -> URL? {
      let groupIdentifier = "F3U5976KWH.com.sundaycloud.cairn"
      guard
        let container = FileManager.default.containerURL(
          forSecurityApplicationGroupIdentifier: groupIdentifier),
        let rootPath = nonEmpty(container.path)
      else { return nil }
      let root = URL(fileURLWithPath: rootPath)
      // macOS returns a plausible URL even when the process lacks the
      // app-group entitlement. Require the container to exist so ad-hoc
      // CLI builds do not silently create an inaccessible parallel home.
      guard isDirectory(root.path) else { return nil }
      // The CLI and daemon can both initialize this directory during the
      // first mount. Serialize migration so one process cannot move
      // ~/.cairn while the other falls back to it and creates a second
      // state tree.
      let lockPath = root.appendingPathComponent(".cairn-home-migration.lock").path
      guard let lockDescriptor = openAndLock(lockPath) else { return nil }
      defer { close(lockDescriptor) }
      let groupHome = root.appendingPathComponent(
        "Library/Application Support/Cairn", isDirectory: true)
      let legacy = user.appendingPathComponent(".cairn", isDirectory: true)
      if isSymbolicLink(legacy.path) {
        guard let legacyTarget = canonicalPath(legacy.path),
          let groupTarget = canonicalPath(groupHome.path)
        else { return nil }
        return legacyTarget == groupTarget ? groupHome : nil
      }
      if !exists(groupHome.path) {
        if isDirectory(legacy.path) {
          createDirectories(groupHome.deletingLastPathComponent())
          // Moving the directory on the same APFS volume preserves a
          // large blob cache without copying it. If the move fails,
          // keep using the old home and let the signed bundle surface
          // the migration error through its normal config access path.
          guard rename(legacy.path, groupHome.path) == 0 else { return nil }
        } else {
          createDirectories(groupHome.deletingLastPathComponent())
          createDirectories(groupHome)
        }
      }
      guard isDirectory(groupHome.path) else { return nil }

      // The app group may have been initialized by a previous signed
      // build while the old home still contains config or workspaces.
      // Move missing entries over without overwriting newer group data;
      // preserve collisions in a named legacy folder so no local state
      // is discarded.
      if isDirectory(legacy.path) {
        do {
          try mergeMissing(from: legacy, into: groupHome)
        } catch {
          return nil
        }
        if directoryIsEmpty(legacy.path) {
          _ = rmdir(legacy.path)
        } else {
          let archive = user.appendingPathComponent(
            ".cairn-legacy-\(paddedHex(UInt64(UInt32.random(in: .min ... .max)), width: 8))",
            isDirectory: true)
          guard rename(legacy.path, archive.path) == 0 else { return nil }
          fputs(
            "cairn: preserved conflicting old state at \(archive.path)\n", stderr)
        }
      }

      // The desktop app still reads ~/.cairn. Keep that path resolving
      // to the shared store after the first signed Cairn helper starts.
      if !exists(legacy.path) {
        _ = symlink(groupHome.path, legacy.path)
      }
      return groupHome
    }
  #endif

  /// The saved config, with `CAIRN_SERVER` / `CAIRN_TOKEN` taking
  /// precedence — Rust `Config::load`.
  public static func load(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> ClientConfig {
    load(homeDirectory: home(environment: environment), environment: environment)
  }

  /// The config saved under `homeDirectory`, with `CAIRN_SERVER` /
  /// `CAIRN_TOKEN` taking precedence. A missing or unreadable file is the
  /// default config.
  public static func load(
    homeDirectory: URL,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> ClientConfig {
    do {
      return try read(homeDirectory: homeDirectory, environment: environment)
    } catch {
      // A missing or corrupt config is the default config — Rust
      // `read(...).ok().and_then(|b| from_slice(&b).ok())`.
      return ClientConfig().resolved(environment: environment)
    }
  }

  /// The config saved under `homeDirectory`, with the environment's
  /// overrides, or an error when the file is missing or unreadable — for a
  /// long-lived process that keeps what it has rather than fall back to the
  /// defaults.
  public static func read(
    homeDirectory: URL,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> ClientConfig {
    let file = homeDirectory.appendingPathComponent("config.json")
    return try JSONDecoder().decode(ClientConfig.self, from: Data(contentsOf: file))
      .resolved(environment: environment)
  }

  /// This config with the environment's overrides applied and trailing
  /// slashes dropped. There is no built-in server: a missing or unreadable
  /// `config.json` leaves it empty, and the client refuses to start
  /// (`cairn login` names one), rather than quietly talking to a
  /// development address while the saved server is ignored.
  private func resolved(environment: [String: String]) -> ClientConfig {
    var config = self
    if let server = environment["CAIRN_SERVER"] {
      config.server = server
    }
    if let token = environment["CAIRN_TOKEN"] {
      config.token = token
      // The expiry in the file belongs to the file's token, never to a
      // different credential supplied for this one process.
      config.tokenExpiresAt = nil
    }
    while config.server.hasSuffix("/") {
      config.server.removeLast()
    }
    return config
  }

  /// The server group as `ClientApi` uses it: each address trimmed, without
  /// trailing slashes, joined by commas. Two configs naming the same servers
  /// spelled differently compare equal through it.
  public var normalizedServer: String {
    Self.serverRoots(server).joined(separator: ",")
  }

  /// Each server address of a comma-separated group, trimmed and without
  /// trailing slashes; empty pieces are dropped.
  static func serverRoots(_ server: String) -> [String] {
    server.split(separator: ",")
      .map { piece -> String in
        var root = piece.trimmingCharacters(in: .whitespaces)
        while root.hasSuffix("/") { root.removeLast() }
        return root
      }
      .filter { !$0.isEmpty }
  }

  /// Rust `Config::save` — `config.json` under `home`, written like a
  /// secret. Every writer holds `config.json.lock` first: a login and a
  /// token refresh on the same machine are serialized instead of racing
  /// their read-check-write transactions.
  public func save(
    homeDirectory: URL = ClientConfig.home()
  ) throws {
    guard let lock = try ConfigFileLock.acquire(homeDirectory: homeDirectory, blocking: true)
    else { throw ClientError("could not lock config.json") }
    defer { lock.unlock() }
    try writeUnlocked(homeDirectory: homeDirectory)
  }

  /// Serializes a device exchange with CLI renewals. A concurrent change
  /// of server or account takes precedence over an in-flight sign-in.
  public static func authorizeDevice(
    homeDirectory: URL = ClientConfig.home(),
    exchange: @Sendable () async throws -> ClientConfig
  ) async throws {
    try await withCliCredentialMintLock(homeDirectory: homeDirectory) {
      func current() throws -> ClientConfig? {
        do { return try read(homeDirectory: homeDirectory, environment: [:]) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
      }
      let original = try current()
      let answer = try await exchange()
      try Task.checkCancellation()
      guard answer.token.hasPrefix("cairn_cli_"), !answer.server.isEmpty,
            let expiry = answer.tokenExpiresAt, expiry > Date().timeIntervalSince1970,
            let lock = try ConfigFileLock.acquire(homeDirectory: homeDirectory, blocking: true)
      else { throw ClientError("cannot store the device sign-in") }
      defer { lock.unlock() }
      guard try current() == original else { throw ClientError("the saved account changed during sign-in") }
      try answer.writeUnlocked(homeDirectory: homeDirectory)
    }
  }

  /// How long one credential mint waits for another. Unlike a config write,
  /// the critical section can include one network exchange, so the wait is
  /// longer than that exchange rather than the small file-write bound. Waiting
  /// clients are the storm being prevented; they must not give up halfway
  /// through a slow-but-live mint and mint replacements of their own.
  static let cliCredentialMintLockWait: TimeInterval = 60

  /// Runs `operation` with the machine-wide CLI credential minting lock
  /// held. Unlike the config lock, this one may span the credential
  /// request: whether a login is exchanging a session or the daemon is
  /// rotating before expiry, only one client on the machine may be minting
  /// that replacement at a time. It is the same lock file the rotation path
  /// tries, so either kind of mint excludes the other; config writes remain
  /// independent and can never be stalled behind the network request.
  package static func withCliCredentialMintLock<T>(
    homeDirectory: URL = ClientConfig.home(),
    operation: () async throws -> T
  ) async throws -> T {
    guard let lock = try ConfigFileLock.acquire(
      homeDirectory: homeDirectory, blocking: true,
      file: "config.json.refresh.lock", maximumWait: cliCredentialMintLockWait)
    else { throw ClientError("could not lock CLI credential minting") }
    defer { lock.unlock() }
    return try await operation()
  }

  /// Writes this config when the caller already holds the config lock.
  ///
  /// The write is a merge into the object already on disk, not a bare encode
  /// of ``ClientConfig``: keys a newer client, the desktop app or an
  /// installer added survive an older client's login or credential rotation.
  /// The three credential keys themselves are always replaced as a group;
  /// in particular a nil expiry is removed rather than left describing what
  /// is now a different token. Replacing the credential supersedes every
  /// earlier rotation failure, so its machine-wide backoff is removed with
  /// the credential it described; rewriting the same credential preserves it.
  /// Rewriting an unchanged, already-private file is skipped so fifty agents
  /// signing in with the same externally managed key do not churn the inode
  /// every daemon follows.
  func writeUnlocked(homeDirectory: URL) throws {
    let path = homeDirectory.appendingPathComponent("config.json")
    var fields = Self.jsonObjectFields(at: path) ?? [:]
    let priorServer = (fields["server"] as? String).map {
      Self.serverRoots($0).joined(separator: ",")
    }
    // Rotation backoff belongs to the exact credential. Rewriting the same
    // credential must not clear it — that would let many clients continually
    // overwrite each other's backoff with unchanged settings — while any real
    // replacement is fresh evidence and starts without the old failure.
    let replacingCredential = priorServer != normalizedServer
      || fields["token"] as? String != token
    fields["server"] = server
    fields["token"] = token
    if let tokenExpiresAt {
      fields["tokenExpiresAt"] = tokenExpiresAt
    } else {
      fields.removeValue(forKey: "tokenExpiresAt")
    }
    if replacingCredential {
      fields.removeValue(forKey: Self.tokenRefreshNotBeforeKey)
    }
    let contents = try JSONSerialization.data(
      withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
    if configFileAlreadyContains(path, contents: contents) { return }
    try writePrivateFile(at: path, contents: contents)
  }

  /// The next time any client on this machine may try rotating the config's
  /// credential, or nil when no failed rotation is being backed off. This is
  /// read only on the rotation path, never on ordinary requests.
  static func tokenRefreshNotBefore(homeDirectory: URL) -> TimeInterval? {
    let path = homeDirectory.appendingPathComponent("config.json")
    guard let fields = jsonObjectFields(at: path),
      let number = fields[tokenRefreshNotBeforeKey] as? NSNumber
    else { return nil }
    let notBefore = number.doubleValue
    guard notBefore.isFinite, notBefore > 0 else { return nil }
    return notBefore
  }

  /// Records a failed credential rotation for every client on this machine.
  /// The rotation lock already serializes minters; this takes the ordinary
  /// config lock only for the small atomic merge, and a concurrent login or
  /// credential write wins by making the backoff unnecessary to record. The
  /// failure applies only to the exact server group and credential whose
  /// rotation failed: a login that landed while that network request was in
  /// flight must never inherit its backoff.
  static func writeTokenRefreshNotBefore(
    _ notBefore: TimeInterval, homeDirectory: URL,
    server: String, token: String
  ) throws {
    // A writer in flight is usually finishing a small atomic replacement.
    // Wait briefly for it rather than losing the one machine-wide backoff
    // and letting every queued minter make its own doomed request; the lock
    // acquisition itself is still bounded, so a wedged writer cannot hang
    // the operation that happened to notice the rotation failure. Once the
    // writer finishes, the credential comparison below decides whether its
    // login made this backoff unnecessary.
    guard let lock = try ConfigFileLock.acquire(
      homeDirectory: homeDirectory, blocking: true,
      maximumWait: tokenRefreshBackoffWriteLockWait)
    else { return }
    defer { lock.unlock() }
    let path = homeDirectory.appendingPathComponent("config.json")
    guard var fields = jsonObjectFields(at: path) else {
      throw ClientError("config.json is not a whole credential object")
    }
    let configuredServer = (fields["server"] as? String).map {
      Self.serverRoots($0).joined(separator: ",")
    }
    guard configuredServer == server, fields["token"] as? String == token else { return }
    fields[tokenRefreshNotBeforeKey] = notBefore
    let contents = try JSONSerialization.data(
      withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
    if configFileAlreadyContains(path, contents: contents) { return }
    try writePrivateFile(at: path, contents: contents)
  }

  /// The object currently in `path`, or nil when it is missing or not one
  /// whole JSON object. Writers start fresh in that case; readers of a
  /// non-credential key treat it as absent rather than repairing the file
  /// behind the credential write path's back.
  private static func jsonObjectFields(at path: URL) -> [String: Any]? {
    guard let existing = try? Data(contentsOf: path),
      let object = try? JSONSerialization.jsonObject(with: existing)
    else { return nil }
    return object as? [String: Any]
  }
}

/// A cross-process `flock` on a config-maintenance side file. Readers never
/// take these locks: the config itself is always replaced atomically, and
/// making every request wait behind a login or refresh would turn one stuck
/// writer into a machine-wide outage.
final class ConfigFileLock: @unchecked Sendable {
  /// The longest a writer may wait for another writer by default. Config
  /// critical sections are a small file read, rename and fsync and never span
  /// a network request, so a lock still held after this long means the holder
  /// is wedged or stopped; failing the new write with a clear error is then
  /// the only safe answer, since stealing a flock would race its write. The
  /// one network-sized critical section (credential minting) passes its own
  /// bounded wait instead of stretching this file-write bound.
  static let maximumLockWait: TimeInterval = 10
  private static let lockPollInterval: TimeInterval = 0.01

  private var descriptor: Int32?

  private init(descriptor: Int32?) {
    self.descriptor = descriptor
  }

  /// Locks `file` inside `homeDirectory`. A non-blocking try answers nil
  /// while another process holds it; a blocking acquisition waits, but not
  /// forever. The lock is on a side file because `config.json` is replaced
  /// by rename.
  static func acquire(
    homeDirectory: URL, blocking: Bool, file: String = "config.json.lock",
    maximumWait: TimeInterval = ConfigFileLock.maximumLockWait
  ) throws -> ConfigFileLock? {
    try FileManager.default.createDirectory(
      at: homeDirectory, withIntermediateDirectories: true)
    #if canImport(Darwin) || canImport(Glibc)
      let path = homeDirectory.appendingPathComponent(file)
      let descriptor = open(path.path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
      guard descriptor >= 0 else {
        throw posixFailure("open", path: path)
      }
      let maximumWaitMilliseconds = Int64((maximumWait * 1000).rounded(.up))
      let deadline = ContinuousClock.now + .milliseconds(maximumWaitMilliseconds)
      while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
        let failure = errno
        guard failure == EWOULDBLOCK || failure == EAGAIN || failure == EINTR else {
          close(descriptor)
          throw ClientError(
            "lock \(path.path(percentEncoded: false))",
            underlying: ClientError(String(cString: strerror(failure))))
        }
        guard blocking else {
          close(descriptor)
          return nil
        }
        guard ContinuousClock.now < deadline else {
          close(descriptor)
          throw ClientError(
            "\(path.path(percentEncoded: false)) is still held after "
              + "\(maximumWaitMilliseconds) milliseconds; another cairn process is stuck writing the config")
        }
        Thread.sleep(forTimeInterval: lockPollInterval)
      }
      return ConfigFileLock(descriptor: descriptor)
    #else
      // The Windows port does not yet expose a flock equivalent here; the
      // atomic replacement still protects readers there.
      return ConfigFileLock(descriptor: nil)
    #endif
  }

  func unlock() {
    guard let descriptor else { return }
    self.descriptor = nil
    #if canImport(Darwin) || canImport(Glibc)
      _ = flock(descriptor, LOCK_UN)
      close(descriptor)
    #endif
  }

  deinit {
    unlock()
  }
}

/// Where the daemon listens. Written by the daemon when it starts — Rust
/// `DaemonInfo`.
public struct DaemonInfo: Codable, Sendable, Equatable {
  public var port: UInt16
  public var secret: String
  public var pid: UInt32
  /// The daemon executable as it started. Recovery uses it to tell the
  /// process this record belongs to from a reused pid before signalling it;
  /// records written before the field existed fall back to the sibling
  /// daemon path of the command doing the recovery.
  public var binary: String?

  public init(port: UInt16, secret: String, pid: UInt32, binary: String? = nil) {
    self.port = port
    self.secret = secret
    self.pid = pid
    self.binary = binary
  }

  public static func path(
    homeDirectory: URL = ClientConfig.home()
  ) -> URL {
    homeDirectory.appendingPathComponent("daemon.json")
  }

  public static func load(
    homeDirectory: URL = ClientConfig.home()
  ) -> DaemonInfo? {
    do {
      return try JSONDecoder().decode(
        DaemonInfo.self, from: Data(contentsOf: path(homeDirectory: homeDirectory)))
    } catch {
      return nil
    }
  }

  public func save(
    homeDirectory: URL = ClientConfig.home()
  ) throws {
    try FileManager.default.createDirectory(
      at: homeDirectory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted]
    try writePrivateFile(
      at: Self.path(homeDirectory: homeDirectory),
      contents: encoder.encode(self))
  }
}

/// Whether `path` is already a private regular file with exactly these
/// contents. A symlink or world-readable file is never accepted as current:
/// replacing it is what puts the credential back inside the storage contract.
private func configFileAlreadyContains(_ path: URL, contents: Data) -> Bool {
  #if canImport(Darwin) || canImport(Glibc)
    var status = stat()
    let filename = path.path(percentEncoded: false)
    guard lstat(filename, &status) == 0,
      (status.st_mode & S_IFMT) == S_IFREG,
      status.st_mode & 0o077 == 0,
      let existing = try? Data(contentsOf: path)
    else { return false }
    return existing == contents
  #else
    return (try? Data(contentsOf: path)) == contents
  #endif
}

/// Writes a file the way a secret should be written: whole, or not at
/// all — Rust `config::write_private`.
public func writePrivateFile(at path: URL, contents: Data) throws {
  let filename = path.lastPathComponent
  guard !filename.isEmpty, filename != "/" else {
    throw ClientError("missing secret filename")
  }
  // An exclusive, randomized temp file in the destination directory
  // prevents following pre-planted symlinks and concurrent writers
  // clobbering each other.
  let temporary = path.deletingLastPathComponent().appendingPathComponent(
    ".\(filename).tmp-\(paddedHex(UInt64.random(in: .min ... .max), width: 16))")
  let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
  guard descriptor >= 0 else {
    throw posixFailure("create", path: temporary)
  }
  var closed = false
  do {
    try contents.withUnsafeBytes { buffer in
      var written = 0
      while written < buffer.count, let base = buffer.baseAddress {
        let result = write(
          descriptor, base.advanced(by: written),
          buffer.count - written)
        guard result > 0 else {
          throw posixFailure("write", path: temporary)
        }
        written += result
      }
    }
    guard fsync(descriptor) == 0 else {
      throw posixFailure("sync", path: temporary)
    }
    close(descriptor)
    closed = true
    guard rename(temporary.path, path.path) == 0 else {
      throw posixFailure("replace", path: path)
    }
    // The file's own fsync is not enough: a crash can still lose the
    // directory entry for the rename. Flush the directory so the whole
    // replacement is as durable as the secret it protects.
    let directory = path.deletingLastPathComponent()
    let directoryDescriptor = open(directory.path(percentEncoded: false), O_RDONLY)
    guard directoryDescriptor >= 0 else {
      throw posixFailure("open", path: directory)
    }
    let syncResult = fsync(directoryDescriptor)
    let syncError = errno
    close(directoryDescriptor)
    guard syncResult == 0 else {
      throw ClientError(
        "sync \(directory.path(percentEncoded: false))",
        underlying: ClientError(String(cString: strerror(syncError))))
    }
  } catch {
    if !closed { close(descriptor) }
    unlink(temporary.path)
    throw error
  }
}

// MARK: - file-system helpers

private func nonEmpty(_ path: String?) -> String? {
  guard let path, !path.isEmpty else { return nil }
  return path
}

private func exists(_ path: String) -> Bool {
  var status = stat()
  return stat(path, &status) == 0
}

private func isDirectory(_ path: String) -> Bool {
  var status = stat()
  return stat(path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFDIR
}

private func isSymbolicLink(_ path: String) -> Bool {
  var status = stat()
  return lstat(path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFLNK
}

private func canonicalPath(_ path: String) -> String? {
  guard let resolved = realpath(path, nil) else { return nil }
  defer { free(resolved) }
  return String(cString: resolved)
}

private func directoryIsEmpty(_ path: String) -> Bool {
  do {
    return try FileManager.default.contentsOfDirectory(atPath: path).isEmpty
  } catch {
    return false
  }
}

private func createDirectories(_ url: URL) {
  do {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  } catch {
    // Best effort — the caller checks the result path again.
  }
}

#if os(macOS)
  /// `open(2)` + `flock(LOCK_EX)`, Rust `OpenOptions` +
  /// `File::lock`. Returns the held descriptor.
  private func openAndLock(_ path: String) -> Int32? {
    let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
    guard descriptor >= 0 else { return nil }
    guard flock(descriptor, LOCK_EX) == 0 else {
      close(descriptor)
      return nil
    }
    return descriptor
  }

  /// Moves every entry of `source` that `destination` lacks — Rust
  /// `merge_missing`. Entries present on both sides keep the
  /// destination's copy; two folders merge recursively.
  private func mergeMissing(from source: URL, into destination: URL) throws {
    for name in try FileManager.default.contentsOfDirectory(atPath: source.path) {
      let from = source.appendingPathComponent(name)
      let to = destination.appendingPathComponent(name)
      var status = stat()
      if lstat(to.path, &status) != 0 {
        guard errno == ENOENT else {
          throw posixFailure("stat", path: to)
        }
        guard rename(from.path, to.path) == 0 else {
          throw posixFailure("move", path: from)
        }
        continue
      }
      if (status.st_mode & S_IFMT) == S_IFDIR, isDirectory(from.path) {
        try mergeMissing(from: from, into: to)
        if directoryIsEmpty(from.path) {
          _ = rmdir(from.path)
        }
      }
      // Keep the older collision in the legacy folder.
    }
  }
#endif
