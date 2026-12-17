//! The daemon's control API: JSON over HTTP on 127.0.0.1, guarded by a
//! secret only the signed-in user can read (`~/.cairn/daemon.json`) —
//! port of `client/src/control.rs`.
//!
//! The command line calls `Control.call`; when no daemon answers it starts
//! `cairnd` in the background and waits for it.
//!
//! The wire speaks `JSONValue` (the `serde_json::Value` analogue), as does
//! the workspace engine: `ClientApi` itself is the `WorkspaceApi` the
//! engine wants.
//!
//! `BackingPlatform` is the plain-backing `WorkspacePlatform` — the
//! `backing.rs` placeholder semantics with no kernel projection — so the
//! daemon's workspaces are correct for every daemon-driven operation
//! (status, diff, push, sync, conflicts). Hydrating a placeholder on open
//! needs a real provider (FUSE, File Provider); that platform port is
//! another agent's work and drops in here without the protocol changing.

import CairnAPIExternalFramework
import Dispatch
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
#if canImport(Darwin)
  import Darwin
#endif
#if canImport(Glibc)
  import Glibc
#endif

// MARK: - serde display and pretty printing

extension JSONValue {
  /// The text serde's `Display for Value` produces — what the Rust
  /// `println!("{}", value)` sites print: `null`, `true`, `5`, `"x"` with
  /// quotes, objects and arrays as compact JSON.
  public var display: String {
    do {
      return String(decoding: try encoded(), as: UTF8.self)
    } catch {
      switch self {
      case .null: return "null"
      case .bool(let flag): return flag ? "true" : "false"
      case .number(let value): return "\(value)"
      case .string(let text): return "\"\(text)\""
      case .array, .object: return ""
      }
    }
  }

  /// `serde_json::to_string_pretty`: two-space indent, keys sorted.
  public func prettyPrinted() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(self)
    guard let text = String(data: data, encoding: .utf8) else {
      throw ClientError("unprintable JSON")
    }
    return text
  }
}

// MARK: - daemon process lock

/// The process-wide daemon lock. A successful acquisition deliberately keeps
/// its descriptor open until process exit; closing it is what releases the
/// lock, so there is no token object to keep alive accidentally.
public enum DaemonProcessLock {
  /// Returns false when another daemon already holds `daemon.lock`.
  public static func acquire(home: URL) throws -> Bool {
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let path = home.appendingPathComponent("daemon.lock")
    let descriptor = open(path.path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
    guard descriptor >= 0 else {
      throw posixFailure("open", path: path)
    }
    guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
      let failure = errno
      close(descriptor)
      throw ClientError(
        "close-on-exec \(path.path(percentEncoded: false))",
        underlying: ClientError(String(cString: strerror(failure))))
    }
    if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      let failure = errno
      close(descriptor)
      if failure == EWOULDBLOCK {
        return false
      }
      throw ClientError(
        "lock \(path.path(percentEncoded: false))",
        underlying: ClientError(String(cString: strerror(failure))))
    }
    return true
  }
}

// MARK: - path helpers

/// `path` made absolute and free of `.`/`..` with symlinks resolved — Rust
/// `fs::canonicalize` (a path that cannot be resolved comes back unchanged).
private func canonical(_ path: String) -> String {
  #if os(Windows)
    // `GetFinalPathNameByHandle`-backed resolution lands in `canonicalize`.
    let url = URL(fileURLWithPath: path)
    let resolved = url.resolvingSymlinksInPath().path(percentEncoded: false)
    return resolved.isEmpty ? path : resolved
  #else
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
  #endif
}

/// One loopback control response, already associated into a sendable value
/// so the watchdog can race the request task safely.
private struct ControlHTTPAnswer: Sendable {
  var status: Int
  var data: Data
}

/// One daemon control answer, associated as a sendable value so the
/// peer-disconnect watchdog can race the operation task safely.
private struct ControlCommandAnswer: Sendable {
  var status: Int
  var data: JSONValue
}

/// The daemon side and the client side of the control conversation.
public enum Control {

  /// The version of the command line and daemon's conversation. It rises when
  /// a command sends the daemon something an older one would ignore, so the
  /// command line restarts a daemon that speaks an older one.
  /// 2: pathspecs, conflicts, `sync --abort`.
  /// 3: a push limited to paths keeps the request's other files; sync and push
  ///    look paths up in the snapshot.
  /// 4: human-readable status can cross the control socket as one text body.
  /// 5: move-aware sync, links, background sync and drift warnings; sync
  ///    answers `moved` and `hydrateFiles`.
  /// 6: a pathspec naming a link means the link.
  /// 7: `stop` lets running operations finish; `ping` reports `stopping`.
  /// 8: links survive the snapshot cache; sync and fetch skip links.
  /// 9: files the workspace never fetched are not deletions.
  /// 10: `pin`, `convert` and `mount`'s `fskit`; the daemon trims the
  /// machine cache.
  /// 11: `convert` goes both ways (`to`: `plain`) and takes full workspaces.
  /// 12: an FSKit workspace is mounted when the daemon connects it.
  /// 13: the daemon never blocks on a volume: mount checks read the mount
  /// table, mount and unmount run with a time limit, `convert` never waits,
  /// and a vanished volume is mounted again.
  /// 14: the daemon follows `config.json` (server and token) while it runs;
  /// `ping` reports its `server`, `binary` and `binaryModified`.
  /// 15: sync accepts a whole-file preference and returns resolved paths.
  /// 16: sync can include the resulting status and verifies FSKit mounts.
  public static let `protocol`: UInt64 = 16

  /// A path as one comparable string: absolute, no `\\?\`, lower case on
  /// Windows (where paths ignore case) — Rust `norm`.
  public static func norm(_ path: String) -> String {
    let absolute = canonical(path)
    var text = absolute.replacingOccurrences(of: "/", with: "\\")
    if text.hasPrefix("\\\\?\\") {
      text = String(text.dropFirst(4))
    }
    while text.hasSuffix("\\") {
      text = String(text.dropLast())
    }
    #if os(Windows)
      return text.lowercased()
    #else
      return text
    #endif
  }

  /// An absolute path without `\\?\`, keeping its case (for display and for
  /// registering with Windows) — Rust `norm_keep_case`.
  static func normKeepCase(_ path: String) -> String {
    var text = canonical(path)
    if text.hasPrefix("\\\\?\\") {
      text = String(text.dropFirst(4))
    }
    return text
  }

  static func nowSecs() -> UInt64 {
    UInt64(Date().timeIntervalSince1970)
  }

  /// A short, one-way name for a token, so the daemon can say which one it
  /// uses without revealing it.
  public static func fingerprint(_ token: String) -> String {
    String(hash(Data(token.utf8)).prefix(16))
  }

  // -- the client ----------------------------------------------------------

  /// What the command line does with the daemon that answered a ping.
  public enum DaemonVerdict: Equatable, Sendable {
    /// Use it.
    case keep
    /// Use it, but tell the person it talks to another server than
    /// `config.json` names (an environment override it started with).
    case keepButWarn(String)
    /// Stop it and start a fresh one, for this reason.
    case replace(String)
    /// Leave it running and fail this command, for this reason: replacing
    /// it would put another install's build in charge of the machine.
    case refuse(String)
  }

  /// Whether the daemon that answered `ping` serves this command line, given
  /// the config this command runs with and the `cairnd` beside it (its path
  /// and modification time, when found).
  ///
  /// `machineHome` is true when the command uses the machine's own Cairn
  /// home (no `CAIRN_HOME`). There, a daemon running from an installed app
  /// (`….app/Contents/…`) is replaced only by the `cairn` of that same app:
  /// a `cairn` from a development build that replaced it would leave every
  /// agent's workspaces served by a binary that may vanish (a scratch
  /// folder). Such a command fails and says so. A daemon that is not an
  /// installed app's (a stray development one) is replaced as usual, so the
  /// installed `cairn` always takes the machine back.
  public static func verdict(
    ping: JSONValue, config: ClientConfig, sibling: (path: String, modified: Double)?,
    machineHome: Bool = false
  ) -> DaemonVerdict {
    if ping["stopping"]?.boolean == true {
      return .replace("it is stopping")
    }
    let running = ping["binary"]?.string
    let foreign =
      machineHome && running != sibling?.path
      && (running?.contains(".app/Contents/") ?? false)
    func replaceOrRefuse(_ reason: String) -> DaemonVerdict {
      guard foreign, let running else { return .replace(reason) }
      return .refuse(
        "the machine's workspace daemon runs \(running) and \(reason); this cairn is "
          + "from another install (\(sibling?.path ?? "unknown")) and will not replace it. "
          + "Use the installed cairn, or set CAIRN_HOME to a separate home for this build")
    }
    // A daemon of an older build would ignore what this command sends
    // (pathspecs, for one) and answer for the whole workspace.
    if ping["protocol"]?.unsignedInteger != Self.`protocol` {
      return replaceOrRefuse("it speaks another protocol")
    }
    if ping["token"]?.string != fingerprint(config.token) {
      return replaceOrRefuse("it is signed in with another token")
    }
    // On the machine's home, the installed app's cairn takes the machine
    // back from a daemon that is no installed app's (a development build
    // started there), whatever protocol it speaks.
    if machineHome, let running, let ours = sibling?.path, running != ours,
      ours.contains(".app/Contents/"), !running.contains(".app/Contents/")
    {
      return .replace("it runs \(running), not the installed \(ours)")
    }
    // The same `cairnd` file rewritten since the daemon started: an update
    // installed a newer build. Another install's daemon is left alone.
    if let sibling, let binary = ping["binary"]?.string, binary == sibling.path,
      let started = ping["binaryModified"]?.double, sibling.modified > started
    {
      // A daemon still reconnecting the workspaces mounted before finishes
      // first: its replacement would only start the same restore over.
      if ping["restoring"]?.boolean == true || ping["loadingRegistry"]?.boolean == true {
        return .keepButWarn(
          "\(binary) was updated; the running daemon is replaced once it finishes reconnecting workspaces")
      }
      return .replace("\(binary) was updated after it started")
    }
    let configured = config.normalizedServer
    if let server = ping["server"]?.string, server != configured {
      return .keepButWarn(
        "the workspace daemon talks to \(server), but this command is configured for "
          + "\(configured) (CAIRN_SERVER set differently when it started?); "
          + "run `cairn daemon restart` to start it with this configuration")
    }
    return .keep
  }

  /// The machine's client, for every process that serves workspaces for
  /// days (the daemon and the FSKit extension): it follows `config.json`,
  /// so a `cairn login` to another server or a new token reaches it at the
  /// next request, and it takes its server and token from the file only
  /// (see ``daemonEnvironment(_:)``). A client that read the file once kept
  /// a development `127.0.0.1:8800` in the FSKit extension for three days
  /// after the login moved on (2026-12-07): every read of a file not yet
  /// downloaded failed with `EIO` while `cairn cat` served it.
  public static func machineApi(
    homeDirectory: URL = ClientConfig.home(),
    environment: [String: String] = ProcessInfo.processInfo.environment,
    transport: any ClientTransport = URLSessionTransport()
  ) throws -> ClientApi {
    try ClientApi(
      following: FollowedConfig(
        homeDirectory: homeDirectory, environment: daemonEnvironment(environment)),
      transport: transport)
  }

  /// The environment a daemon starts with. The machine's daemon (no
  /// `CAIRN_HOME`) serves every command on the machine for days, so it takes
  /// its server and token from `config.json` only: a `CAIRN_SERVER` or
  /// `CAIRN_TOKEN` meant for the one command that happened to start it would
  /// otherwise stay in charge (a development `127.0.0.1:8800` did, for days).
  /// A daemon for a separate `CAIRN_HOME` is that setup's own and keeps them.
  static func daemonEnvironment(_ environment: [String: String]) -> [String: String] {
    guard isMachineHome(environment) else { return environment }
    var cleaned = environment
    cleaned["CAIRN_SERVER"] = nil
    cleaned["CAIRN_TOKEN"] = nil
    return cleaned
  }

  /// Whether `environment` names the machine's own Cairn home: no
  /// `CAIRN_HOME`, or one that resolves to the default home (`~/.cairn` or
  /// the App Group home it links to). Spelling the default home out in
  /// `CAIRN_HOME` must not make a command's overrides the machine's.
  static func isMachineHome(_ environment: [String: String]) -> Bool {
    guard let named = environment["CAIRN_HOME"] else { return true }
    // `~/.cairn` resolves to the App Group home where there is one. It is
    // only read here: `ClientConfig.home` would migrate (link) the home.
    guard let user = environment["USERPROFILE"] ?? environment["HOME"] else { return false }
    func resolved(_ path: String) -> String {
      URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
    return resolved(named) == resolved(
      URL(fileURLWithPath: user).appendingPathComponent(".cairn", isDirectory: true).path)
  }

  /// Why `cairn daemon restart` must not replace the daemon that answered
  /// `ping`, or nil when it may: on the machine's home, an installed app's
  /// daemon is restarted only by that app's own `cairn`, never by a
  /// development build's.
  static func restartRefusal(
    ping: JSONValue, sibling: (path: String, modified: Double)?, machineHome: Bool
  ) -> String? {
    guard machineHome, let running = ping["binary"]?.string,
      running.contains(".app/Contents/"), running != sibling?.path
    else { return nil }
    return "the machine's workspace daemon runs \(running); this cairn is from another install "
      + "(\(sibling?.path ?? "unknown")) and will not replace it. Restart it with the installed "
      + "cairn, or set CAIRN_HOME to a separate home for this build"
  }

  /// The `cairnd` beside this executable and when it was last modified.
  static func siblingDaemon() -> (path: String, modified: Double)? {
    do {
      let path = try daemonExecutable().path(percentEncoded: false)
      guard let modified = modificationTime(path) else { return nil }
      return (path, modified)
    } catch {
      return nil
    }
  }

  /// The running daemon, starting or replacing it as needed. A daemon running
  /// with another token or protocol, or from a `cairnd` updated since it
  /// started, is restarted; one talking to another server than the config
  /// names is used with a warning.
  private static func readyDaemon() async throws -> DaemonInfo {
    if let info = DaemonInfo.load() {
      var ping: JSONValue?
      do {
        ping = try await tryCall(info, "ping", .object([:]))
      } catch {
        ping = nil
      }
      if let ping {
        let machineHome = isMachineHome(ProcessInfo.processInfo.environment)
        switch verdict(
          ping: ping, config: ClientConfig.load(), sibling: siblingDaemon(),
          machineHome: machineHome)
        {
        case .refuse(let reason):
          throw ClientError(reason)
        case .keep:
          return info
        case .keepButWarn(let warning):
          FileHandle.standardError.write(Data("cairn: warning: \(warning)\n".utf8))
          return info
        case .replace(let reason):
          noteDaemonReplacement("asked daemon process \(info.pid) to stop: \(reason)")
          try await stop(info, ping: ping)
        }
      }
    }
    try await startDaemon()
    guard let info = DaemonInfo.load() else {
      throw ClientError("the daemon did not start")
    }
    return info
  }

  /// Asks the daemon to stop and waits until it is gone. A stopping daemon
  /// first finishes what it is doing (a sync, a push).
  private static func stop(_ info: DaemonInfo, ping: JSONValue) async throws {
    if ping["stopping"]?.boolean != true {
      do {
        _ = try await tryCall(info, "stop", .object([:]))
      } catch {
        // A daemon we cannot stop is still replaced by a fresh one.
      }
    }
    let deadline = ContinuousClock.now + .seconds(120)
    while await alive(info) && ContinuousClock.now < deadline {
      try await Task.sleep(nanoseconds: 100_000_000)
    }
  }

  /// `cairn daemon restart`: stops the running daemon once its operations
  /// finish, starts the `cairnd` beside this executable, and returns the new
  /// daemon's ping.
  public static func restartDaemon() async throws -> JSONValue {
    if let info = DaemonInfo.load() {
      let ping: JSONValue?
      do {
        ping = try await tryCall(info, "ping", .object([:]))
      } catch {
        // None answers: there is nothing to stop.
        ping = nil
      }
      if let ping {
        if let refusal = restartRefusal(
          ping: ping, sibling: siblingDaemon(),
          machineHome: isMachineHome(ProcessInfo.processInfo.environment))
        {
          throw ClientError(refusal)
        }
        try await stop(info, ping: ping)
      }
    }
    try await startDaemon()
    guard let info = DaemonInfo.load() else {
      throw ClientError("the daemon did not start")
    }
    return try await tryCall(info, "ping", .object([:]))
  }

  /// Calls the daemon, starting it first when none answers.
  /// For long syncs, report the daemon's current phase on the existing liveness probe.
  public static func call(
    _ command: String, _ body: JSONValue = .object([:]),
    progress: (@Sendable (String) -> Void)? = nil
  ) async throws -> JSONValue {
    let info = try await readyDaemon()
    do {
      return try await tryCall(info, command, body, progress: progress)
    } catch let error as URLError where retriesAfterDaemonDisconnect(command, error: error) {
      // A connection refused before the request arrived — or any idempotent
      // control read — can go to the fresh daemon. A lost push answer cannot:
      // the old daemon may already have committed the revision, and repeating
      // the whole command blindly was how one push became two revisions or
      // two requests.
      return try await tryCall(try await readyDaemon(), command, body, progress: progress)
    }
  }

  /// Whether a call failed because the daemon's connection went away.
  static func daemonWentAway(_ error: URLError) -> Bool {
    [.networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet].contains(error.code)
  }

  /// Whether a daemon disconnect proves enough about a command to repeat it.
  /// `cannotConnect` never carried the request. After any other loss only a
  /// read may go to the fresh daemon blindly; writes and workspace moves have
  /// to reconcile or fail rather than risk applying their effect twice.
  static func retriesAfterDaemonDisconnect(_ command: String, error: URLError) -> Bool {
    guard daemonWentAway(error) else { return false }
    if error.code == .cannotConnectToHost { return true }
    return [
      "conflicts", "diff", "ping", "stage", "status", "status-text", "workspace", "workspaces",
    ].contains(command)
  }

  /// Calls a control endpoint whose successful answer is one UTF-8 text body.
  /// Errors remain the protocol's JSON object, so refusals carry the same text
  /// as a JSON call.
  public static func callText(_ command: String, _ body: JSONValue = .object([:])) async throws -> String {
    let info = try await readyDaemon()
    do {
      return try await tryCallText(info, command, body)
    } catch let error as URLError where daemonWentAway(error) {
      return try await tryCallText(try await readyDaemon(), command, body)
    }
  }

  /// One POST to the daemon: `http://127.0.0.1:<port>/<command>` with the
  /// `x-cairn-secret` header and a JSON body. A refused answer carries the
  /// daemon's `error` field text. Long operations keep their long transport
  /// budget, but after `watchdogAfter` the client concurrently asks the same
  /// daemon for a ping: control requests are answered concurrently, so a
  /// daemon whose actor can still schedule answers at once. If it cannot,
  /// the operation is not left hanging for an hour behind a wedged process;
  /// the call fails as a lost daemon connection and normal startup recovery
  /// verifies the process image before replacing it.
  private static func post(
    _ info: DaemonInfo, _ command: String, _ body: JSONValue,
    watchdogAfter: TimeInterval, pingTimeout: TimeInterval, progress: (@Sendable (String) -> Void)? = nil
  ) async throws -> ControlHTTPAnswer {
    enum Race {
      case answer(ControlHTTPAnswer)
      case wedged
      case stopped
    }

    // A ping is answered at once by a daemon that is up; anything else may
    // run as long as a push or a full download does.
    let wait: TimeInterval = command == "ping" ? pingTimeout : 3600
    guard let url = URL(string: "http://127.0.0.1:\(info.port)/\(command)") else {
      throw ClientError("bad daemon address")
    }
    var mutableRequest = URLRequest(url: url)
    mutableRequest.httpMethod = "POST"
    mutableRequest.setValue(info.secret, forHTTPHeaderField: "x-cairn-secret")
    mutableRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    mutableRequest.httpBody = try body.encoded()
    mutableRequest.timeoutInterval = wait
    let request = mutableRequest
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = wait
    configuration.timeoutIntervalForResource = wait
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }

    return try await withThrowingTaskGroup(of: Race.self) { group in
      group.addTask {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
          throw ClientError("the daemon answered something unreadable")
        }
        return .answer(ControlHTTPAnswer(status: http.statusCode, data: data))
      }
      if command != "ping" {
        group.addTask {
          while true {
            do {
              try await Task.sleep(nanoseconds: UInt64(watchdogAfter * 1_000_000_000))
            } catch {
              return .stopped
            }
            do {
              let ping = try await tryCall(
                info, "ping", .object(["operation": body["operation"] ?? .null]), watchdogAfter: watchdogAfter,
                pingTimeout: pingTimeout)
              if let phase = ping["progress"]?.string { progress?(phase) }
            } catch {
              // One missed ping from a daemon that is still beating is load,
              // not a wedge: abandoning the operation then would only send
              // the command off to replace a live daemon.
              if let (beat, age) = DaemonHeartbeat.load(), beat.pid == info.pid,
                age < heartbeatStaleAfter
              {
                continue
              }
              return .wedged
            }
          }
        }
      }
      do {
        guard let first = try await group.next() else {
          throw ClientError("the daemon answer ended early")
        }
        session.invalidateAndCancel()
        group.cancelAll()
        switch first {
        case .answer(let value):
          return value
        case .wedged:
          throw URLError(.networkConnectionLost)
        case .stopped:
          throw CancellationError()
        }
      } catch {
        session.invalidateAndCancel()
        group.cancelAll()
        throw error
      }
    }
  }

  /// One JSON control POST. The watchdog belongs to the transport in
  /// `post`, so long JSON commands and the status text endpoint share the
  /// same liveness behavior.
  static func tryCall(
    _ info: DaemonInfo, _ command: String, _ body: JSONValue,
    watchdogAfter: TimeInterval = 10, pingTimeout: TimeInterval = 5,
    progress: (@Sendable (String) -> Void)? = nil
  ) async throws -> JSONValue {
    let answer = try await post(
      info, command, body, watchdogAfter: watchdogAfter, pingTimeout: pingTimeout, progress: progress)
    let value: JSONValue
    do {
      value = try JSONDecoder().decode(JSONValue.self, from: answer.data)
    } catch {
      throw ClientError("the daemon answered something unreadable")
    }
    guard (200 ... 299).contains(answer.status) else {
      throw ClientError(value["error"]?.string ?? "the daemon refused")
    }
    return value
  }

  /// One POST whose successful body is plain UTF-8 text.
  static func tryCallText(
    _ info: DaemonInfo, _ command: String, _ body: JSONValue,
    watchdogAfter: TimeInterval = 10, pingTimeout: TimeInterval = 5
  ) async throws -> String {
    let answer = try await post(
      info, command, body, watchdogAfter: watchdogAfter, pingTimeout: pingTimeout)
    guard (200 ... 299).contains(answer.status) else {
      let value = try? JSONDecoder().decode(JSONValue.self, from: answer.data)
      throw ClientError(value?["error"]?.string ?? "the daemon refused")
    }
    guard let text = String(data: answer.data, encoding: .utf8) else {
      throw ClientError("the daemon answered non-UTF-8 text")
    }
    return text
  }

  static func alive(_ info: DaemonInfo) async -> Bool {
    do {
      _ = try await tryCall(info, "ping", .object([:]))
      return true
    } catch {
      return false
    }
  }

  /// The executable image of `pid`, or nil when it is gone or cannot be
  /// inspected. Recovery never signals a pid whose image it cannot check:
  /// process ids are reused, while `daemon.json` can easily be hours old.
  static func executablePathOfProcess(_ pid: UInt32) -> String? {
    #if canImport(Darwin)
      var buffer = [CChar](repeating: 0, count: 4096)
      let count = buffer.withUnsafeMutableBytes { pointer -> Int in
        guard let base = pointer.baseAddress else { return 0 }
        return Int(proc_pidpath(pid_t(pid), base, UInt32(pointer.count)))
      }
      guard count > 0 else { return nil }
      let end = buffer.firstIndex(of: 0) ?? min(count, buffer.count)
      return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    #elseif canImport(Glibc)
      var buffer = [CChar](repeating: 0, count: 4096)
      let count = buffer.withUnsafeMutableBufferPointer { pointer -> Int in
        guard let base = pointer.baseAddress else { return -1 }
        return readlink("/proc/\(pid)/exe", base, pointer.count - 1)
      }
      guard count >= 0 else { return nil }
      var path = String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
      // Linux marks the image of a process whose binary was replaced while
      // it ran. That is the normal upgrade shape, not evidence of a reused
      // pid: compare it with the path it was executed from.
      if path.hasSuffix(" (deleted)") {
        path.removeLast(" (deleted)".count)
      }
      return path
    #else
      return nil
    #endif
  }

  /// Whether `pid` is still the daemon image `expectedPath` was checked
  /// against. The path is compared on every signal and wait iteration, so a
  /// process id recycled after the daemon exits is never the recovery's
  /// target.
  static func processIsDaemon(pid: UInt32, expectedPath: String) -> Bool {
    guard let actual = executablePathOfProcess(pid) else { return false }
    return canonical(actual) == canonical(expectedPath)
  }

  private static func signalDaemon(pid: UInt32, expectedPath: String, _ signal: Int32) -> Bool {
    guard processIsDaemon(pid: pid, expectedPath: expectedPath) else { return false }
    return kill(pid_t(pid), signal) == 0
  }

  /// Stops a daemon that still exists but no longer answers even `ping`.
  /// The control listener answers pings independently of workspace scans, so
  /// reaching this path means the process itself is wedged or gone while its
  /// record remains. State writes are atomic or journaled precisely so this
  /// recovery cannot choose a corrupted half-write over leaving the machine
  /// without a daemon.
  ///
  /// Answers false without signalling anything when the pid cannot be proven
  /// to be the daemon executable named by the record (or, for an old record,
  /// the sibling daemon). Killing an innocent process that reused the pid
  /// would be worse than asking the caller to start again.
  static func terminateWedgedDaemon(_ info: DaemonInfo) async -> Bool {
    guard let expectedPath = info.binary ?? siblingDaemon()?.path,
      processIsDaemon(pid: info.pid, expectedPath: expectedPath)
    else { return false }
    if signalDaemon(pid: info.pid, expectedPath: expectedPath, SIGTERM) {
      for _ in 0..<40 {
        if !processIsDaemon(pid: info.pid, expectedPath: expectedPath) { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
    }
    if processIsDaemon(pid: info.pid, expectedPath: expectedPath) {
      _ = signalDaemon(pid: info.pid, expectedPath: expectedPath, SIGKILL)
      for _ in 0..<20 {
        if !processIsDaemon(pid: info.pid, expectedPath: expectedPath) { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
    }
    return !processIsDaemon(pid: info.pid, expectedPath: expectedPath)
  }

  /// This process's executable, symlinks resolved.
  public static func executablePath() throws -> String {
    canonical(try unresolvedExecutablePath())
  }

  private static func unresolvedExecutablePath() throws -> String {
    #if canImport(Darwin)
      var buffer = [CChar](repeating: 0, count: 4096)
      var length = UInt32(buffer.count)
      guard _NSGetExecutablePath(&buffer, &length) == 0 else {
        throw ClientError("find this executable")
      }
      let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
      return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    #elseif canImport(Glibc)
      var buffer = [CChar](repeating: 0, count: 4096)
      let count = buffer.withUnsafeMutableBufferPointer { pointer -> Int in
        guard let base = pointer.baseAddress else { return -1 }
        return readlink("/proc/self/exe", base, pointer.count - 1)
      }
      guard count >= 0 else {
        throw ClientError("find this executable")
      }
      return String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    #else
      throw ClientError("find this executable")
    #endif
  }

  /// When the file at `path` was last modified, in seconds since 1970, or
  /// nil when it cannot be read.
  public static func modificationTime(_ path: String) -> Double? {
    let attributes: [FileAttributeKey: Any]
    do {
      attributes = try FileManager.default.attributesOfItem(atPath: path)
    } catch {
      return nil
    }
    return (attributes[.modificationDate] as? Date)?.timeIntervalSince1970
  }

  /// The `cairnd` beside this executable. Symlinks are resolved
  /// (~/.local/bin/cairn, Cairn.app/Contents/Helpers/cairn), so it is the
  /// one beside the real binary.
  static func daemonExecutable() throws -> URL {
    try daemon(besideExecutable: try executablePath())
  }

  /// The `cairnd` beside `executable`, its symlinks resolved. A daemon
  /// reports its own resolved path, so an install whose `cairnd` is a link
  /// to the app's must name the app's file too: compared unresolved, the
  /// command line took the app's own daemon for another install's and
  /// neither replaced it after an update nor recognized it as its own.
  static func daemon(besideExecutable executable: String) throws -> URL {
    let daemon = URL(fileURLWithPath: executable).deletingLastPathComponent()
      .appendingPathComponent("cairnd", isDirectory: false)
    guard FileManager.default.fileExists(atPath: daemon.path(percentEncoded: false)) else {
      throw ClientError("cairnd is not next to \(executable)")
    }
    return URL(fileURLWithPath: canonical(daemon.path(percentEncoded: false)), isDirectory: false)
  }

  /// The most `daemon.log` grows to before it is rotated: one previous log
  /// (`daemon.log.1`) is kept, so the logs hold at most twice this.
  public static let daemonLogLimit: UInt64 = 8 << 20

  /// Rotates `<home>/daemon.log` when it is over `daemonLogLimit`: it
  /// becomes `daemon.log.1`, replacing the previous one. With
  /// `reopenOutput`, this process's standard output and error (the daemon's,
  /// which write the log) move to the fresh file. Answers whether it rotated.
  @discardableResult
  public static func rotateDaemonLog(home: URL, reopenOutput: Bool) -> Bool {
    let log = home.appendingPathComponent("daemon.log").path(percentEncoded: false)
    guard let status = statusOf(URL(fileURLWithPath: log)), status.size > daemonLogLimit else {
      return false
    }
    guard rename(log, log + ".1") == 0 else { return false }
    if reopenOutput {
      let descriptor = open(log, O_WRONLY | O_CREAT | O_APPEND, 0o644)
      if descriptor >= 0 {
        _ = dup2(descriptor, STDOUT_FILENO)
        _ = dup2(descriptor, STDERR_FILENO)
        close(descriptor)
      }
    }
    return true
  }

  /// Starts `cairnd` in the background (beside this executable) and waits
  /// until it answers.
  public static func startDaemon() async throws {
    let daemon = try daemonExecutable()
    let home = ClientConfig.home()
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

    // Concurrent commands notice a missing daemon together. Serialize the
    // start and the wait for its first answer so only the first spawns it;
    // the rest acquire the lock after it is answering and return to it.
    let startLock = home.appendingPathComponent("daemon-start.lock")
    let lockDescriptor = open(startLock.path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
    guard lockDescriptor >= 0 else {
      throw posixFailure("lock", path: startLock)
    }
    guard fcntl(lockDescriptor, F_SETFD, FD_CLOEXEC) == 0 else {
      let failure = errno
      close(lockDescriptor)
      throw ClientError(
        "close-on-exec \(startLock.path(percentEncoded: false))",
        underlying: ClientError(String(cString: strerror(failure))))
    }
    guard flock(lockDescriptor, LOCK_EX) == 0 else {
      let failure = errno
      close(lockDescriptor)
      throw ClientError(
        "lock \(startLock.path(percentEncoded: false))",
        underlying: ClientError(String(cString: strerror(failure))))
    }
    defer { close(lockDescriptor) }
    if let info = DaemonInfo.load() {
      // `daemon.lock` also stops a replacement while the old process is
      // alive. When even ping cannot get through for long, recovery has to
      // clear that holder itself; merely spawning another cairnd made every
      // command pay fifteen seconds and then fail with "already running"
      // forever. But a daemon that is only busy must never be killed: one
      // missed ping under load used to kill it mid-restore, over and over,
      // with agents restarting it from every command (2026-12-16).
      if try await waitOutUnresponsiveDaemon(info) {
        return
      }
      // The signal path re-checks the executable image so a recycled pid is
      // not collateral damage.
      if await terminateWedgedDaemon(info) {
        FileHandle.standardError.write(Data(
          "cairn: replaced unresponsive workspace daemon process \(info.pid)\n".utf8))
      }
    }

    rotateDaemonLog(home: home, reopenOutput: false)
    let log = home.appendingPathComponent("daemon.log").path(percentEncoded: false)

    // posix_spawn with SETSID: its own process group, so closing the
    // terminal (or the SSH session) does not take the daemon with it.
    // On Darwin these are opaque pointers (optionals in Swift); on Linux
    // small structs.
    #if canImport(Darwin)
      var attributes: posix_spawnattr_t? = nil
      var actions: posix_spawn_file_actions_t? = nil
    #else
      var attributes = posix_spawnattr_t()
      var actions = posix_spawn_file_actions_t()
    #endif
    posix_spawnattr_init(&attributes)
    posix_spawn_file_actions_init(&actions)
    defer {
      posix_spawnattr_destroy(&attributes)
      posix_spawn_file_actions_destroy(&actions)
    }
    // The daemon starts with default signal handling and nothing blocked,
    // whatever the command that started it ignored: a shell that ignores
    // SIGTERM must not leave a daemon that `kill` (or systemd) cannot stop.
    var defaultSignals = sigset_t()
    sigemptyset(&defaultSignals)
    sigaddset(&defaultSignals, SIGTERM)
    sigaddset(&defaultSignals, SIGINT)
    posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
    var noSignalsBlocked = sigset_t()
    sigemptyset(&noSignalsBlocked)
    posix_spawnattr_setsigmask(&attributes, &noSignalsBlocked)
    let resetSignals = Int32(POSIX_SPAWN_SETSIGDEF) | Int32(POSIX_SPAWN_SETSIGMASK)
    #if canImport(Darwin)
      posix_spawnattr_setflags(&attributes, Int16(Int32(POSIX_SPAWN_SETSID) | resetSignals))
    #elseif canImport(Glibc)
      let posixSpawnSetSid: Int32 = 0x80
      posix_spawnattr_setflags(&attributes, Int16(posixSpawnSetSid | resetSignals))
    #endif
    guard let logPath = strdup(log) else {
      throw ClientError("allocate the daemon's log path")
    }
    defer { free(logPath) }
    func addOpen(_ descriptor: Int32, _ path: UnsafePointer<CChar>, _ flags: Int32) throws {
      guard posix_spawn_file_actions_addopen(&actions, descriptor, path, flags, 0o644) == 0
      else {
        throw ClientError("redirect the daemon's output")
      }
    }
    try addOpen(STDIN_FILENO, "/dev/null", O_RDONLY)
    try addOpen(STDOUT_FILENO, logPath, O_WRONLY | O_CREAT | O_APPEND)
    try addOpen(STDERR_FILENO, logPath, O_WRONLY | O_CREAT | O_APPEND)
    let environment = daemonEnvironment(ProcessInfo.processInfo.environment)
      .map { strdup("\($0.key)=\($0.value)") }
    defer {
      for pointer in environment { free(pointer) }
    }
    var environmentPointers: [UnsafeMutablePointer<CChar>?] = environment + [nil]
    let path = daemon.path(percentEncoded: false)
    let spawned = path.withCString { pathCString -> pid_t in
      guard let argv0 = strdup(pathCString) else { return -1 }
      defer { free(argv0) }
      var arguments: [UnsafeMutablePointer<CChar>?] = [argv0, nil]
      var pid = pid_t()
      let result = environmentPointers.withUnsafeMutableBufferPointer { envp -> Int32 in
        arguments.withUnsafeMutableBufferPointer { argv -> Int32 in
          guard let argvBase = argv.baseAddress, let envBase = envp.baseAddress else {
            return -1
          }
          return posix_spawn(
            &pid, pathCString, &actions, &attributes,
            argvBase, envBase)
        }
      }
      return result == 0 ? pid : -1
    }
    guard spawned > 0 else {
      throw ClientError("start \(daemon.path(percentEncoded: false))")
    }
    let deadline = ContinuousClock.now + .seconds(15)
    while ContinuousClock.now < deadline {
      // The daemon answering may be another one started at the same
      // moment, which this one then leaves to it.
      if let info = DaemonInfo.load(), await alive(info) {
        return
      }
      try await Task.sleep(nanoseconds: 150_000_000)
    }
    throw ClientError(
      "the daemon did not answer; see \(home.appendingPathComponent("daemon.log").path(percentEncoded: false))")
  }
}

/// One HTTP request read off a loopback connection — the small surface
/// `control.rs` and `browser_login.rs` need of `tiny_http::Request`.
public struct LoopbackRequest: Sendable {
  public var method: String
  /// The request target as sent (`/status`); query stays attached.
  public var target: String
  /// Header names lower-cased, in arrival order.
  public var headers: [(name: String, value: String)]
  public var body: Data

  /// The first header with this name, case-insensitive.
  public func header(_ name: String) -> String? {
    headers.first { $0.name == name.lowercased() }?.value
  }
}

/// A bare HTTP/1.1 reply.
public struct LoopbackResponse: Sendable {
  public var status: Int
  public var contentType: String
  /// Extra header lines after Content-Type (`Cache-Control` and friends).
  public var extraHeaders: [(name: String, value: String)]
  public var body: Data

  public init(
    status: Int, contentType: String = "application/json",
    extraHeaders: [(name: String, value: String)] = [], body: Data
  ) {
    self.status = status
    self.contentType = contentType
    self.extraHeaders = extraHeaders
    self.body = body
  }
}

/// One accepted loopback connection.
public struct LoopbackConnection: Sendable {
  public let descriptor: Int32

  /// Whether the peer has hung up. This peeks rather than reads: the control
  /// protocol has one request per connection, so any byte that did arrive is
  /// still the request's to consume. A daemon operation watches this while it
  /// runs because a client that timed out must not leave its push queued or
  /// running as though the answer still had somewhere to go.
  func peerClosed() -> Bool {
    var watched = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    let ready = poll(&watched, 1, 0)
    guard ready > 0 else { return false }
    if (watched.revents & Int16(POLLHUP | POLLERR)) != 0 { return true }
    guard (watched.revents & Int16(POLLIN)) != 0 else { return false }
    var byte: UInt8 = 0
    let peeked = withUnsafeMutablePointer(to: &byte) { pointer in
      recv(descriptor, pointer, 1, Int32(MSG_PEEK | MSG_DONTWAIT))
    }
    return peeked == 0
  }

  /// Closes the socket; safe to call more than once.
  public func close() {
    shutdown(descriptor, Int32(SHUT_RDWR))
    #if canImport(Darwin)
      Darwin.close(descriptor)
    #elseif canImport(Glibc)
      Glibc.close(descriptor)
    #endif
  }
}

/// A minimal HTTP/1.1 listener on a loopback port — the Rust
/// `tiny_http::Server` equivalent for the control API and the browser login
/// callback. POSIX sockets, no GCD; blocking `accept`/`read` run inside
/// `Task.detached` like Rust's thread-per-request.
public final class LoopbackHTTP: Sendable {
  /// The port the listener took.
  public let port: UInt16
  private let listenDescriptor: Int32

  /// Binds `127.0.0.1:port` (port 0 picks a free one).
  public init(port requested: UInt16 = 0) throws {
    #if canImport(Darwin)
      let socketType = Int32(SOCK_STREAM)
    #else
      let socketType = Int32(SOCK_STREAM.rawValue)
    #endif
    let descriptor = socket(AF_INET, socketType, 0)
    guard descriptor >= 0 else {
      throw ClientError("listen: \(String(cString: strerror(errno)))")
    }
    var reuse: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(requested).bigEndian
    address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, listen(descriptor, 16) == 0 else {
      let code = errno
      close(descriptor)
      throw ClientError("listen: \(String(cString: strerror(code)))")
    }
    var actual = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    guard withUnsafeMutablePointer(to: &actual, { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(descriptor, $0, &length)
      }
    }) == 0 else {
      let code = errno
      close(descriptor)
      throw ClientError("listen: \(String(cString: strerror(code)))")
    }
    self.port = UInt16(bigEndian: actual.sin_port)
    self.listenDescriptor = descriptor
  }

  deinit {
    close(listenDescriptor)
  }

  /// Whether `descriptor` is readable inside `timeout`. Any ready state is
  /// left to the following `accept`/`recv`, so a hangup reports its real
  /// error rather than looking like a timeout.
  private static func waitForReadable(_ descriptor: Int32, timeout: Duration) throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while true {
      let remaining = deadline - .now
      guard remaining > .zero else { return false }
      var watched = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let attosecondsPerMillisecond: Int64 = 1_000_000_000_000_000
      let components = remaining.components
      let milliseconds = Int32(clamping:
        components.seconds * 1_000
          + (components.attoseconds + attosecondsPerMillisecond - 1) / attosecondsPerMillisecond)
      let ready = poll(&watched, 1, milliseconds)
      if ready == 0 { return false }
      if ready < 0, errno == EINTR { continue }
      guard ready > 0 else {
        throw ClientError("poll: \(String(cString: strerror(errno)))")
      }
      return true
    }
  }

  /// The next connection, or nil when `timeout` passes first (the Rust
  /// `recv_timeout` used by the browser login).
  public func accept(timeout: Duration? = nil) throws -> LoopbackConnection? {
    if let timeout {
      guard try Self.waitForReadable(listenDescriptor, timeout: timeout) else { return nil }
    }
    while true {
      var peer = sockaddr_in()
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let connection = withUnsafeMutablePointer(to: &peer) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          #if canImport(Darwin)
            Darwin.accept(listenDescriptor, $0, &length)
          #elseif canImport(Glibc)
            Glibc.accept(listenDescriptor, $0, &length)
          #endif
        }
      }
      if connection < 0 {
        if errno == EINTR { continue }
        throw ClientError("listen: \(String(cString: strerror(errno)))")
      }
      // SIGPIPE must not kill the process when a caller hangs up early.
      #if canImport(Darwin)
        var noSignal: Int32 = 1
        setsockopt(
          connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
          socklen_t(MemoryLayout<Int32>.size))
      #endif
      return LoopbackConnection(descriptor: connection)
    }
  }

  /// Reads one whole request (the server speaks one request per connection).
  /// Caps the head at 64 KiB and the declared body at `maxBody` bytes. With
  /// `timeout`, that is a whole-request deadline rather than a per-read idle
  /// limit, so a peer trickling one byte at a time cannot hold the connection
  /// forever either.
  public static func readRequest(
    _ connection: LoopbackConnection, maxBody: Int = 1 << 20,
    timeout: Duration? = nil
  ) throws -> LoopbackRequest {
    let deadline = timeout.map { ContinuousClock.now + $0 }
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 65_536)
    var headerEnd: Range<Data.Index>?
    var contentLength = 0
    while true {
      if let end = buffer.range(of: Data([13, 10, 13, 10])) {
        headerEnd = end
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
        contentLength = head.components(separatedBy: "\r\n").dropFirst().first { line in
          line.lowercased().hasPrefix("content-length:")
        }.flatMap { line in
          Int(line.split(separator: ":").dropFirst().joined().trimmingCharacters(in: .whitespaces))
        } ?? 0
        if contentLength > maxBody {
          throw ClientError("request body too large")
        }
        if buffer.count >= end.upperBound + contentLength {
          break
        }
      } else if buffer.count > 65_536 {
        throw ClientError("request head too large")
      }
      if let deadline {
        let remaining = deadline - .now
        guard remaining > .zero,
          try waitForReadable(connection.descriptor, timeout: remaining)
        else {
          throw ClientError("request read timed out")
        }
      }
      let received = chunk.withUnsafeMutableBytes { pointer in
        recv(connection.descriptor, pointer.baseAddress, pointer.count, 0)
      }
      if received < 0 {
        if errno == EINTR { continue }
        throw ClientError("read: \(String(cString: strerror(errno)))")
      }
      if received == 0 {
        throw ClientError("connection closed mid-request")
      }
      buffer.append(contentsOf: chunk[..<received])
    }
    guard let headerEnd else {
      throw ClientError("request head too large")
    }
    let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
    let lines = head.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else {
      throw ClientError("empty request")
    }
    let parts = requestLine.split(separator: " ")
    guard parts.count >= 2 else {
      throw ClientError("bad request line")
    }
    let headers: [(name: String, value: String)] = lines.dropFirst().compactMap { line in
      guard let colon = line.firstIndex(of: ":") else { return nil }
      let name = line[..<colon].lowercased().trimmingCharacters(in: .whitespaces)
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      return (name, value)
    }
    let body = Data(buffer[headerEnd.upperBound ..< headerEnd.upperBound + contentLength])
    return LoopbackRequest(
      method: String(parts[0]), target: String(parts[1]), headers: headers, body: body)
  }

  /// The reason phrase for the status codes the loopback listeners send.
  private static func httpReason(_ status: Int) -> String {
    switch status {
    case 200: return "OK"
    case 400: return "Bad Request"
    case 403: return "Forbidden"
    case 404: return "Not Found"
    default: return "Status"
    }
  }

  /// Writes the response and closes the connection (`Connection: close` —
  /// the Rust client opens one connection per call).
  public static func respond(
    _ connection: LoopbackConnection, _ response: LoopbackResponse
  ) throws {
    var head = "HTTP/1.1 \(response.status) \(httpReason(response.status))\r\n"
    head += "Content-Type: \(response.contentType)\r\n"
    for extra in response.extraHeaders {
      head += "\(extra.name): \(extra.value)\r\n"
    }
    head += "Content-Length: \(response.body.count)\r\n"
    head += "Connection: close\r\n\r\n"
    let bytes = Data(head.utf8) + response.body
    #if os(Linux)
      let sendFlags = Int32(MSG_NOSIGNAL)
    #else
      let sendFlags: Int32 = 0  // SO_NOSIGNAL was set on the socket instead
    #endif
    try bytes.withUnsafeBytes { pointer in
      guard let base = pointer.baseAddress else { return }
      var sent = 0
      while sent < bytes.count {
        let written = send(
          connection.descriptor, base.advanced(by: sent),
          bytes.count - sent, sendFlags)
        if written < 0 {
          if errno == EINTR { continue }
          throw ClientError("write: \(String(cString: strerror(errno)))")
        }
        sent += written
      }
    }
    connection.close()
  }
}

/// Synchronous tree walks and removals, serialized on one dispatch worker.
/// The worker may wait in the kernel for as long as a filesystem makes it;
/// neither the daemon's actor nor Swift's cooperative executor is occupied
/// while it does. Serialization also keeps two upkeep passes from deleting
/// the same tree at once.
private final class SerialTreeWorkExecutor: @unchecked Sendable {
  private let queue = DispatchQueue(label: "cairn.daemon.tree-work", qos: .utility)

  func run<T: Sendable>(_ operation: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      queue.async {
        continuation.resume(returning: operation())
      }
    }
  }

  func run(_ url: URL, operation: @escaping @Sendable (URL) -> UInt64) async -> UInt64 {
    await run { operation(url) }
  }

  /// A throwing piece of tree work, still off the daemon actor: migration
  /// can walk a large backing tree and must not turn that scan into a
  /// control-plane outage.
  func runThrowing<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do {
          continuation.resume(returning: try operation())
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }
}

/// The daemon: keeps every workspace mounted and answers the `cairn`
/// command line — Rust `control::Daemon`.
public actor Daemon {
  private static let treeWorkExecutor = SerialTreeWorkExecutor()
  /// A mount must be able to finish even while generated output from a
  /// different workspace is being removed on the tree worker.
  private static let registrationExecutor = SerialTreeWorkExecutor()
  /// A mounted workspace; the platform instance lives inside it
  /// (`Workspace.platform`), as Rust's `Live._connection` held it.
  /// The engine-facing view of `api` — `ClientApi` itself is the
  /// `WorkspaceApi` the engine wants (the `Arc<Api>` the Rust `Mount` holds).
  private let api: any WorkspaceApi
  /// The server group and token the daemon talks with, as `ping` reports them.
  private let settings: @Sendable () async -> (server: String, token: String)
  /// The executable this daemon runs, and when that file was last
  /// modified as it started: a newer file there is a newer build.
  private let binary: String?
  private let binaryModified: Double?
  private let cache: BlobCache
  private let store: LocalStore
  /// What `ping` and the request bookkeeping read without joining this
  /// actor; every property mirrored there updates it as it changes.
  private nonisolated let board = ControlBoard(now: Control.nowSecs())
  private var liveByRoot: [String: Workspace] = [:] {
    didSet {
      let count = liveByRoot.count
      board.update { $0.liveWorkspaces = count }
    }
  }
  private var rootByID: [String: String] = [:]
  private var live: Dictionary<String, Workspace>.Values { liveByRoot.values }
  private var loadingRoots = false {
    didSet {
      let loading = loadingRoots
      board.update { $0.loadingRegistry = loading }
    }
  }
  /// Owns live, disconnected and pruned registrations alike. Only a
  /// daemon start decodes the registry. Subsequent mounts read at most
  /// their own pruned record, even on a machine with many large workspaces.
  private var mountDirectory: MountDirectory?
  private var registrationRevision: UInt64 = 0
  /// Open FUSE sessions by workspace id. They must outlive `connect`:
  /// releasing one unmounts the projection.
  private var connections: [String: any ProjectionConnection] = [:]
  /// Whether the workspaces mounted before are not reconnected yet: true
  /// until the first reconnect pass ends, so an idle exit never mistakes a
  /// daemon that has not restored for one with nothing to serve.
  private var restoring = true
  /// Whether a restore is running right now, from `startRestore` (or
  /// `restore`) until its reconnect pass ends. `ping`, the heartbeat and
  /// `workspaces` report this one: a daemon driven without a restore (as
  /// tests do) is not reconnecting anything.
  private var restoreInProgress = false {
    didSet {
      let value = restoreInProgress
      board.update { $0.restoring = value }
    }
  }
  /// The roots (normalized) of the workspaces mounted before that are not
  /// reconnected yet. A command waits only for its own workspace: one slow
  /// reconnect, or a slow platform call before it, never holds commands for
  /// every other workspace or for folders that are no workspace at all.
  private var pendingRoots: Set<String> = []
  /// Backoff tasks for workspaces whose last reconnect failed, by id. A
  /// transient server, projection or volume failure must not turn a daemon
  /// restart into a manual remount for every affected workspace.
  private var reconnectRetries: [String: Task<Void, Never>] = [:]
  /// Normalized roots with a mount in flight. `live` and the stored registry
  /// cannot cover that race for a first-time mount: neither has the workspace
  /// until the slow registration and first connect finish.
  private var mountingRoots: Set<String> = []
  /// Workspace ids with a connect in flight. Registration is reentrant and
  /// can take minutes, so `live` alone is not ownership evidence yet.
  private var connectingIds: Set<String> = []
  /// Periodic workspace upkeep is a queue with a bounded worker pool, never
  /// one serial pass. A scan wedged in one workspace occupies one worker but
  /// must not decide whether every later workspace is ever checked again.
  private var upkeepQueue: [Workspace] = []
  private var upkeepQueued: Set<String> = []
  private var upkeepInFlight: Set<String> = []
  private var upkeepWorkers = 0
  /// The check itself, injectable so scheduling is tested and benchmarked
  /// without making its controlled delay part of a real scan.
  private let workspaceUpkeep: @Sendable (Workspace) async -> String?
  /// Set by `stop`: the daemon finishes what runs and takes nothing new.
  private var stopping = false {
    didSet {
      let value = stopping
      board.update { $0.stopping = value }
    }
  }
  private var syncProgress: [String: String] = [:] {
    didSet { board.replaceSyncPhases(syncProgress) }
  }

  private func noteSync(_ operation: String, _ phase: String) {
    syncProgress[operation] = phase
  }
  /// Migration failures already logged for each retired-provider workspace,
  /// so one unresolved filename collision cannot turn the retry loop into
  /// the same log spam the domain cleanup backoff exists to stop.
  private var fileProviderMigrationFailureLogs: [String: Int] = [:]
  /// Removes the app's File Provider domains. They are the machine's, not
  /// this home's: only a home that had a workspace in one removes them.
  private let removeFileProviderDomains: @Sendable (LocalStore) async throws -> Void
  /// Potentially large tree walks, always running off the daemon actor.
  /// Deleting a build tree is minutes of synchronous filesystem work on a
  /// full machine and can wait in the kernel; neither may stop `ping`,
  /// `status` or every other workspace's control request behind it.
  private let removeTreeOffExecutor: @Sendable (URL) async -> UInt64
  private let treeBytesOffExecutor: @Sendable (URL) async -> UInt64
  /// Test and benchmark projection, instead of the platform's real one.
  private let platformOverride: (any WorkspacePlatform)?
  /// Seconds before reconnect retry number `failures`; injectable so retry
  /// behavior is tested rather than slept through at production backoff.
  private let reconnectDelaySeconds: @Sendable (Int) -> Double

  /// Production reconnect backoff: quick at first, bounded and jittered so
  /// a fleet-wide server blip does not retry every workspace in lockstep.
  private static func reconnectBackoff(failures: Int) -> Double {
    let exponent = min(failures, 5)
    let baseSeconds = min(1 << exponent, 30)
    return Double(baseSeconds) * Double.random(in: 0.75 ... 1.25)
  }

  /// Runs one synchronous tree walk on the serial worker. Merely wrapping
  /// the walk in `async` would still run its syscalls on the daemon actor
  /// until completion; a detached task would still occupy Swift's
  /// cooperative executor while a filesystem syscall waited in the kernel.
  private static func offloadingTreeWork(
    _ operation: @escaping @Sendable (URL) -> UInt64
  ) -> @Sendable (URL) async -> UInt64 {
    { url in
      await treeWorkExecutor.run(url, operation: operation)
    }
  }

  /// The production upkeep check: drift maintenance and a clean background
  /// sync, as `Workspace.keepCurrent` defines it.
  package static let defaultWorkspaceUpkeep: @Sendable (Workspace) async -> String? = { workspace in
    await workspace.keepCurrent()
  }

  public init() throws {
    // Following the file, not a copy read once: a daemon runs for days,
    // and `cairn login` to another server must reach it without a restart.
    // The machine's daemon follows config.json only; see
    // `Control.daemonEnvironment`.
    let api = try Control.machineApi()
    self.api = api
    self.settings = { await api.settings() }
    do {
      let binary = try Control.executablePath()
      self.binary = binary
      self.binaryModified = Control.modificationTime(binary)
    } catch {
      self.binary = nil
      self.binaryModified = nil
    }
    self.cache = BlobCache()
    self.store = LocalStore()
    self.removeFileProviderDomains = Self.removeAppDomains
    self.removeTreeOffExecutor = Self.offloadingTreeWork { removeTree($0) }
    self.treeBytesOffExecutor = Self.offloadingTreeWork { treeBytes($0) }
    self.platformOverride = nil
    self.reconnectDelaySeconds = Self.reconnectBackoff
    self.workspaceUpkeep = Self.defaultWorkspaceUpkeep
  }

  /// The real removal: every Cairn File Provider domain of this user.
  private static let removeAppDomains: @Sendable (LocalStore) async throws -> Void = { store in
    #if canImport(FileProvider)
      try await FileProviderProjection(store: store).removeAllDomains()
    #endif
  }

  /// A daemon over the Cairn home `store` talking to `api`: for tests,
  /// which drive `handle` the way the command line does.
  init(
    store: LocalStore, api: any WorkspaceApi,
    removeFileProviderDomains: @escaping @Sendable (LocalStore) async throws -> Void = { _ in },
    removeTreeOperation: @escaping @Sendable (URL) -> UInt64 = { removeTree($0) },
    treeBytesOperation: @escaping @Sendable (URL) -> UInt64 = { treeBytes($0) },
    workspaceUpkeep: @escaping @Sendable (Workspace) async -> String? =
      Daemon.defaultWorkspaceUpkeep
  ) {
    self.removeFileProviderDomains = removeFileProviderDomains
    self.api = api
    self.settings = { ("test", "") }
    self.binary = nil
    self.binaryModified = nil
    self.cache = BlobCache(directory: store.blobsDirectory)
    self.store = store
    self.removeTreeOffExecutor = Self.offloadingTreeWork(removeTreeOperation)
    self.treeBytesOffExecutor = Self.offloadingTreeWork(treeBytesOperation)
    platformOverride = nil
    reconnectDelaySeconds = Self.reconnectBackoff
    self.workspaceUpkeep = workspaceUpkeep
  }

  /// The configurable daemon package benchmarks use to measure restore,
  /// reconnect and upkeep scheduling without the machine's real projection
  /// services.
  package init(
    store: LocalStore, api: any WorkspaceApi,
    removeFileProviderDomains: @escaping @Sendable (LocalStore) async throws -> Void,
    removeTreeOperation: @escaping @Sendable (URL) -> UInt64,
    treeBytesOperation: @escaping @Sendable (URL) -> UInt64,
    platform: (any WorkspacePlatform)?,
    reconnectDelaySeconds: @escaping @Sendable (Int) -> Double,
    workspaceUpkeep: @escaping @Sendable (Workspace) async -> String? =
      Daemon.defaultWorkspaceUpkeep
  ) {
    self.removeFileProviderDomains = removeFileProviderDomains
    self.api = api
    self.settings = { ("test", "") }
    self.binary = nil
    self.binaryModified = nil
    self.cache = BlobCache(directory: store.blobsDirectory)
    self.store = store
    self.removeTreeOffExecutor = Self.offloadingTreeWork(removeTreeOperation)
    self.treeBytesOffExecutor = Self.offloadingTreeWork(treeBytesOperation)
    self.platformOverride = platform
    self.reconnectDelaySeconds = reconnectDelaySeconds
    self.workspaceUpkeep = workspaceUpkeep
  }

  /// Mark the registry as loading before opening the control socket.
  /// Commands arriving while records decode wait for a definitive lookup.
  package func startRestore() {
    loadingRoots = true
    restoreInProgress = true
    Task { await self.restore() }
  }

  /// A registration can be forgotten during restore. Never publish stale
  /// ownership over the actor's newer changes after an off-actor read.
  private func loadMountDirectory() async -> [WorkspaceState] {
    while true {
      let revision = registrationRevision
      let (states, directory) = await Self.registrationExecutor.run {
        let states = self.store.loadWorkspaces()
        var directory = MountDirectory()
        for state in states { directory.record(state) }
        return (states, directory)
      }
      guard revision == registrationRevision else { continue }
      mountDirectory = directory
      return states
    }
  }

  private func prepareMountDirectory() async throws {
    // Direct daemon users can mount and unmount before startup restore.
    while loadingRoots && mountDirectory == nil {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    if mountDirectory == nil { _ = await loadMountDirectory() }
  }

  /// Records a registration and writes it on `registrationExecutor`.
  ///
  /// Encoding a large record (its drift and populated sets) took seconds on
  /// the actor and held every command behind it during a restore. The write
  /// runs off the actor; the ownership index changes first, in the same
  /// actor turn, and every registry write and removal is submitted to the
  /// same serial worker before this suspends, so they land in actor order.
  private func saveRegistration(_ state: WorkspaceState) async throws {
    registrationRevision &+= 1
    mountDirectory?.record(state)
    let store = store
    do {
      try await Self.registrationExecutor.runThrowing { try store.saveWorkspace(state) }
    } catch {
      // The index must describe the disk, not the write that failed.
      let onDisk = await Self.registrationExecutor.run { store.loadWorkspace(id: state.id) }
      registrationRevision &+= 1
      if let onDisk { mountDirectory?.record(onDisk) } else { mountDirectory?.remove(id: state.id) }
      throw error
    }
  }

  /// Removes a workspace's record (and a legacy `.json` beside it) on
  /// `registrationExecutor`, after every registry write submitted before it.
  /// Throws when the Kten record existed and could not be removed.
  private func removeRegistrationRecord(_ id: String) async throws {
    let store = store
    try await Self.registrationExecutor.runThrowing {
      let legacy = store.workspacesDirectory.appendingPathComponent("\(id).json")
      _ = unlink(legacy.path(percentEncoded: false))
      let record = store.workspaceFile(id: id).path(percentEncoded: false)
      if unlink(record) != 0 && errno != ENOENT {
        throw ClientError("remove \(record): \(String(cString: strerror(errno)))")
      }
    }
  }

  private func releaseRegistration(_ id: String) {
    registrationRevision &+= 1
    mountDirectory?.remove(id: id)
  }

  /// One workspace's record, decoded on `registrationExecutor` after every
  /// registry write submitted before it: never on the actor, which a large
  /// record would hold for seconds.
  private func loadRecord(_ id: String) async -> WorkspaceState? {
    let store = store
    return await Self.registrationExecutor.run { store.loadWorkspace(id: id) }
  }

  /// Reconnects every workspace mounted before.
  public func restore() async {
    restoring = true
    restoreInProgress = true
    loadingRoots = true
    // Workspace records at fleet scale hold large populated and fetched sets;
    // decoding them on the daemon actor would starve even `ping` for the whole
    // restore. Load them on the filesystem worker. Both root spellings are
    // pending: File Provider migration below can move the user-visible root
    // while a command is already waiting on either form.
    let states = await loadMountDirectory()
    pendingRoots = mountDirectory?.activeRoots ?? []
    loadingRoots = false
    await leaveFileProvider(states)
    // Moving workspaces out of File Provider rewrites both root fields, so
    // the pre-migration list is stale then. That migration is rare; reload
    // off the actor only when it was possible, and use the post-migration
    // registry for both the pending paths and the reconnect pass.
    let restoredStates: [WorkspaceState]
    if states.contains(where: { isRetiredFileProviderWorkspace($0) }) {
      restoredStates = await loadMountDirectory()
      pendingRoots = mountDirectory?.activeRoots ?? []
    } else {
      restoredStates = states
    }
    await reconnectAll(restoredStates)
    // Reconnect retries continue independently after this pass. Commands
    // wait only while an attempt is actually in flight; one permanent
    // failure holds neither the restore phase nor a later command open.
    restoring = false
    restoreInProgress = false
  }

  /// File Provider is off: a workspace still rooted inside a Cairn domain
  /// under `~/Library/CloudStorage` moves to plain backing — its shadow's
  /// materialized files go to the folder it was mounted at — and the
  /// registered domains go with the extension's life behind it.
  ///
  /// The domains are registered for the user, not for a Cairn home, so
  /// they are removed only by a home that had a workspace in one, as part
  /// of moving it out. Any other daemon (a second home, a test, a fresh
  /// build run beside the installed one) leaves them alone: removing them
  /// from there pulled the domain out from under the home still using it.
  ///
  /// One pass answers true while provider work remains, so the maintenance
  /// loop retries it without a daemon restart.
  @discardableResult
  package func leaveFileProvider() async -> Bool {
    let states = await Self.treeWorkExecutor.run { self.store.loadWorkspaces() }
    return await leaveFileProvider(states)
  }

  @discardableResult
  package func leaveFileProvider(_ states: [WorkspaceState]) async -> Bool {
    let inProvider = states.filter { isRetiredFileProviderWorkspace($0) }
    let backoffURL = store.home.appendingPathComponent("file-provider-cleanup.kten")
    // A recorded cleanup failure is retried even once every workspace has
    // been moved out: the migration is exactly what makes the domains
    // removable, so requiring a workspace still inside one would never let
    // a backed-off cleanup finish. The projection owns the record's schema
    // and schedule; here its presence is only the proof that this home owns
    // the machine-wide cleanup it started.
    guard !inProvider.isEmpty
      || FileManager.default.fileExists(atPath: backoffURL.path(percentEncoded: false))
    else { return false }
    var migrationFailed = false
    for var state in inProvider {
      let from = state.root
      let root = migrationRoot(for: state)
      do {
        let files = state.filesURL
        try await Self.treeWorkExecutor.runThrowing {
          try releaseBacking(root: root, files: files)
        }
        state.root = root.path(percentEncoded: false)
        state.requestedRoot = nil
        state.files = nil
        try await saveRegistration(state)
        fileProviderMigrationFailureLogs.removeValue(forKey: state.id)
        FileHandle.standardError.write(Data(
          "cairnd: moved \(state.id) out of File Provider; it is at \(root.path(percentEncoded: false))\n".utf8))
      } catch {
        migrationFailed = true
        let failures = (fileProviderMigrationFailureLogs[state.id] ?? 0) + 1
        fileProviderMigrationFailureLogs[state.id] = failures
        if failures <= 2 || failures % 20 == 0 {
          FileHandle.standardError.write(Data(
            "cairnd: could not move \(from) out of File Provider: \(error)\n".utf8))
        }
      }
    }
    // The domains are the projection those workspaces are still using. A
    // migration that cannot complete (most importantly a filename collision
    // it correctly refuses to overwrite) must leave them registered: removing
    // them anyway would make the workspace disappear while its only safe copy
    // is still in the backing shadow. The maintenance loop retries after the
    // collision is resolved.
    guard !migrationFailed else { return true }
    do {
      try await removeFileProviderDomains(store)
    } catch {
      FileHandle.standardError.write(Data(
        "cairnd: could not remove Cairn File Provider domains: \(error)\n".utf8))
      return true
    }
    // A cleanup skipped for its recorded backoff still has work to finish;
    // the projection removes that record only after the domains are gone.
    return FileManager.default.fileExists(atPath: backoffURL.path(percentEncoded: false))
  }

  /// Whether this record is one the retired provider made. macOS replaced
  /// its root with the domain's CloudStorage folder, kept the requested
  /// folder in `requestedRoot`. File Provider was the projection with a
  /// separate backing shadow, and the two root spellings differ because
  /// macOS — not the user's own mount request — chose the visible one.
  /// Those facts together matter: iCloud Drive and every other cloud
  /// provider share `Library/CloudStorage`, so a plain workspace a user put
  /// in one must never be "migrated" out of it, and an FSKit volume there
  /// is already the replacement rather than the retired projection. This is
  /// deliberately broader than
  /// `inSharedDomain`: migration also owes the legacy one-domain-per-
  /// workspace layout, whose root sat directly below CloudStorage.
  private nonisolated func isRetiredFileProviderWorkspace(_ state: WorkspaceState) -> Bool {
    guard let requestedRoot = state.requestedRoot else { return false }
    return state.projection == .folder && !state.full && state.files != nil
      && state.root.contains("/Library/CloudStorage/")
      && Control.norm(requestedRoot) != Control.norm(state.root)
  }

  /// The real folder a File Provider workspace's files move to: the
  /// folder it was mounted at, or a folder under home when the request
  /// was itself a folder inside the domain.
  private func migrationRoot(for state: WorkspaceState) -> URL {
    if let requested = state.requestedRootURL,
      !requested.path(percentEncoded: false).contains("/Library/CloudStorage/")
    {
      return requested
    }
    var leaf = state.rootURL.lastPathComponent
    if leaf.isEmpty { leaf = "Cairn Workspace" }
    let home = FileManager.default.homeDirectoryForCurrentUser
    let plain = home.appendingPathComponent(leaf, isDirectory: true)
    guard FileManager.default.fileExists(atPath: plain.path(percentEncoded: false))
    else { return plain }
    return home.appendingPathComponent(
      "\(leaf)-\(String(state.id.prefix(8)))", isDirectory: true)
  }

  private struct ReconnectOutcome: Sendable {
    var state: WorkspaceState
    var error: String?
  }

  /// One reconnect attempt, including the projection's after-connect
  /// metadata refresh and the timing line operators use to spot a slow one.
  private func reconnectOne(_ state: WorkspaceState) async throws {
    let started = ContinuousClock.now
    let mount = try await connect(state)
    // macOS may hold item metadata from an older provider build.
    if !state.full {
      await mount.platform.changed(workspace: mount)
    }
    let elapsed = ContinuousClock.now - started
    let seconds =
      Double(elapsed.components.seconds)
      + Double(elapsed.components.attoseconds) / 1e18
    let rootPath = await mount.root().path(percentEncoded: false)
    FileHandle.standardError.write(Data(
      "cairnd: reconnected \(rootPath) in \(String(format: "%.1f", seconds))s\n".utf8))
  }

  /// How long one workspace's reconnect may take before the restore pass
  /// moves on and retries it later. A volume or registration that never
  /// answers must not keep the restore, and every workspace queued behind
  /// it, waiting.
  private var reconnectLimit: Duration = .seconds(180)

  /// Tests shorten the per-workspace reconnect limit.
  package func setReconnectLimit(_ limit: Duration) {
    reconnectLimit = limit
  }

  /// How long `workspaces` waits for a restore in progress before it says
  /// the daemon is still reconnecting.
  private var workspaceListRestoreWait: Duration = .seconds(30)

  /// Tests shorten the wait.
  package func setWorkspaceListRestoreWait(_ wait: Duration) {
    workspaceListRestoreWait = wait
  }

  private func reconnectOutcome(_ state: WorkspaceState) async -> ReconnectOutcome {
    let limit = reconnectLimit
    do {
      try await withinBoundedWait(
        limit,
        timeout: ClientError("reconnecting \(state.root) took longer than \(limit); retrying later")
      ) {
        try await self.reconnectOne(state)
      }
      return ReconnectOutcome(state: state, error: nil)
    } catch {
      return ReconnectOutcome(state: state, error: String(describing: error))
    }
  }

  /// Schedule another reconnect after a failure. The retry is independent
  /// of the initial restore pass, jittered so a fleet-wide server blip does
  /// not make every workspace (or every machine) retry in lockstep, and
  /// unbounded in count because the workspace is still registered: a later
  /// server recovery must bring it back without a manual remount. The root
  /// is not pending while the task is only asleep; `retryReconnect` marks it
  /// for the attempt itself.
  private func scheduleReconnect(_ state: WorkspaceState, failures: Int) {
    guard reconnectRetries[state.id] == nil else { return }
    let delay = reconnectDelaySeconds(failures)
    reconnectRetries[state.id] = Task.detached {
      do {
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      await self.retryReconnect(state, failures: failures)
    }
  }

  private func retryReconnect(_ original: WorkspaceState, failures: Int) async {
    reconnectRetries.removeValue(forKey: original.id)
    guard let state = await loadRecord(original.id), state.pruned == nil else {
      pendingRoots.remove(Control.norm(original.root))
      if let requested = original.requestedRoot {
        pendingRoots.remove(Control.norm(requested))
      }
      return
    }
    // Only an attempt in flight is pending. During the backoff between
    // attempts a command for this workspace fails fast with its real state —
    // registered but disconnected — rather than paying the two-minute
    // reconnect wait for a task that is only asleep.
    pendingRoots.insert(Control.norm(state.root))
    if let requested = state.requestedRoot {
      pendingRoots.insert(Control.norm(requested))
    }
    do {
      try await reconnectOne(state)
      pendingRoots.remove(Control.norm(original.root))
      pendingRoots.remove(Control.norm(state.root))
      if let requested = original.requestedRoot {
        pendingRoots.remove(Control.norm(requested))
      }
      if let requested = state.requestedRoot {
        pendingRoots.remove(Control.norm(requested))
      }
    } catch {
      pendingRoots.remove(Control.norm(original.root))
      pendingRoots.remove(Control.norm(state.root))
      if let requested = original.requestedRoot {
        pendingRoots.remove(Control.norm(requested))
      }
      if let requested = state.requestedRoot {
        pendingRoots.remove(Control.norm(requested))
      }
      guard let latest = await loadRecord(original.id), latest.pruned == nil else {
        return
      }
      // The first failure was logged by the restore pass. Retry failures
      // stay visible without turning a long outage into one line per
      // workspace per half-minute forever.
      if failures <= 2 || failures % 20 == 0 {
        FileHandle.standardError.write(Data(
          "cairnd: could not reconnect \(state.root): \(error)\n".utf8))
      }
      scheduleReconnect(latest, failures: failures + 1)
    }
  }

  /// Every spelling one registration answers to as a tree owner. File
  /// Provider migration can leave the requested folder and the user-visible
  /// domain root different; either one naming another registration makes
  /// the two records owners of the same tree.
  private nonisolated static func registrationKeys(of state: WorkspaceState) -> Set<String> {
    Set([state.root, state.requestedRoot].compactMap { $0 }.map { Control.norm($0) })
  }

  /// The record that may own a duplicated tree. Base order is the existing
  /// salvage rule: the newer sequence is the one whose local-change meaning
  /// matches the folder closest. At the same base, keep the record still
  /// carrying the user's work binding rather than opening a second request
  /// or losing an unfinished merge; the id is only the final deterministic
  /// tie-breaker, never input-order luck.
  private nonisolated static func preferredWorkspaceRegistration(
    _ first: WorkspaceState, _ second: WorkspaceState
  ) -> WorkspaceState {
    if first.base != second.base {
      return first.base > second.base ? first : second
    }
    if (first.merge != nil) != (second.merge != nil) {
      return first.merge != nil ? first : second
    }
    if (first.task != nil) != (second.task != nil) {
      return first.task != nil ? first : second
    }
    if (first.changeset != nil) != (second.changeset != nil) {
      return first.changeset != nil ? first : second
    }
    return first.id < second.id ? first : second
  }

  /// Groups registrations that name the same tree through any root spelling
  /// and chooses one stable owner per group. `loadWorkspaces` intentionally
  /// has no ordering contract: a duplicate group decided by dictionary order
  /// can change owner on every daemon start, with commands then updating
  /// different state files for the same folder.
  private nonisolated static func deduplicatedWorkspaceRegistrations(
    _ states: [WorkspaceState]
  ) -> [(keep: WorkspaceState, duplicates: [WorkspaceState])] {
    let ordered = states.sorted(by: { $0.id < $1.id })
    var parent = Array(ordered.indices)
    func representative(_ index: Int) -> Int {
      if parent[index] != index {
        parent[index] = representative(parent[index])
      }
      return parent[index]
    }
    func union(_ first: Int, _ second: Int) {
      let firstRoot = representative(first)
      let secondRoot = representative(second)
      if firstRoot != secondRoot {
        parent[max(firstRoot, secondRoot)] = min(firstRoot, secondRoot)
      }
    }
    var ownerByKey: [String: Int] = [:]
    for index in ordered.indices {
      for key in registrationKeys(of: ordered[index]) {
        if let other = ownerByKey[key] {
          union(index, other)
        } else {
          ownerByKey[key] = index
        }
      }
    }
    var statesByGroup: [Int: [WorkspaceState]] = [:]
    for index in ordered.indices {
      statesByGroup[representative(index), default: []].append(ordered[index])
    }
    return statesByGroup.values.map { states in
      var keep = states[0]
      for state in states.dropFirst() {
        keep = preferredWorkspaceRegistration(keep, state)
      }
      let duplicates = states.filter { $0.id != keep.id }
        .sorted(by: { $0.id < $1.id })
      return (keep: keep, duplicates: duplicates)
    }.sorted { first, second in
      if first.keep.root != second.keep.root {
        return first.keep.root < second.keep.root
      }
      return first.keep.id < second.keep.id
    }
  }

  /// How long restore waits to learn whether one workspace's folder exists.
  private static let existenceLimit: Duration = .seconds(10)

  private func reconnectAll(_ stored: [WorkspaceState]) async {
    // A pruned workspace has no folder until it is mounted again.
    var states = stored.filter { $0.pruned == nil }
    states.sort { $0.root < $1.root }
    var present: [WorkspaceState] = []
    for state in states {
      // A mount left by a daemon that stopped answers nothing, so entering
      // the user-facing folder can hang forever. Its backing is what counts,
      // and the backing answers without touching that mount; only when it is
      // gone does the user-facing path matter. Both are asked off the actor
      // and bounded: an FSKit workspace's backing is its volume, and a
      // volume whose extension stopped answering would otherwise hold the
      // actor, and every command, for as long as the kernel waits. A path
      // that does not answer is still there.
      let backing = await pathExists(
        state.filesRootURL.path(percentEncoded: false), within: Self.existenceLimit)
      let gone: Bool
      if backing == false {
        gone = await pathExists(state.root, within: Self.existenceLimit) == false
      } else {
        gone = false
      }
      if gone {
        // Its hash cache describes files that are gone: freed now. The
        // record stays (the folder may be on a volume not mounted yet).
        let freed = store.removeDerivedState(id: state.id, includingLock: false)
        FileHandle.standardError.write(Data(
          "cairnd: \(state.root) is gone (freed \(formatByteSize(freed)) of its cache); run `cairn unmount` to forget it\n".utf8))
        pendingRoots.remove(Control.norm(state.root))
        if let requested = state.requestedRoot {
          pendingRoots.remove(Control.norm(requested))
        }
      } else {
        present.append(state)
      }
      #if os(Linux)
        if let files = state.filesURL {
          // Restore runs only in the daemon that holds the machine's daemon
          // lock, so no previous FUSE server can still be using what it
          // orphaned. A crash does not run the unmount teardown that clears
          // those files; without this startup pass they collect forever.
          do {
            try Backing.clearOrphans(forFiles: files)
          } catch {
            noteFailure("clear orphans before restoring \(state.root)", error)
          }
        }
      #endif
    }

    // Older daemons could register the same folder twice when a remount raced
    // restore (often differing only by a trailing slash). Mounting both stacks
    // two FUSE projections over one path and makes status arbitrarily choose
    // one backing store. Keep every record on disk for salvage, but restore
    // only one stable registration for a root; the skipped backing store is
    // not deleted or overwritten.
    let registrations = Self.deduplicatedWorkspaceRegistrations(present)
    present = registrations.map(\.keep)
    for group in registrations {
      for skip in group.duplicates {
        // The skipped registration never gets a reconnect outcome that would
        // clear its own pending alias. Aliases shared with the kept workspace
        // stay pending through that workspace's outcome.
        let keptRoots = Self.registrationKeys(of: group.keep)
        for skippedRoot in [skip.root, skip.requestedRoot].compactMap({ $0 }) {
          let normalized = Control.norm(skippedRoot)
          if !keptRoots.contains(normalized) {
            pendingRoots.remove(normalized)
          }
        }
        FileHandle.standardError.write(Data(
          "cairnd: not reconnecting duplicate workspace \(skip.id) at \(skip.root); using \(group.keep.id) at base \(group.keep.base)\n".utf8))
      }
    }

    // Registration and projection setup are independent per workspace. A
    // bounded wave restores a machine of dozens of workspaces in parallel
    // without turning a server or filesystem blip into an unbounded storm.
    let parallelism = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
    let total = present.count
    board.update {
      $0.restoreTotal = total
      $0.restoreDone = 0
    }
    await withTaskGroup(of: ReconnectOutcome.self) { group in
      var next = 0
      var running = 0
      while next < present.count || running > 0 {
        while running < parallelism && next < present.count {
          let state = present[next]
          next += 1
          running += 1
          group.addTask {
            await self.reconnectOutcome(state)
          }
        }
        guard running > 0, let outcome = await group.next() else { break }
        running -= 1
        board.update { $0.restoreDone += 1 }
        if let error = outcome.error {
          FileHandle.standardError.write(Data(
            "cairnd: could not reconnect \(outcome.state.root): \(error)\n".utf8))
          pendingRoots.remove(Control.norm(outcome.state.root))
          if let requested = outcome.state.requestedRoot {
            pendingRoots.remove(Control.norm(requested))
          }
          // A connect can lose to an unmount while registration is in
          // flight. That failure is the workspace going away, not a reason
          // to keep retrying it.
          if let latest = await loadRecord(outcome.state.id), latest.pruned == nil {
            scheduleReconnect(latest, failures: 1)
          }
        } else {
          pendingRoots.remove(Control.norm(outcome.state.root))
          if let requested = outcome.state.requestedRoot {
            pendingRoots.remove(Control.norm(requested))
          }
        }
      }
    }
  }

  /// The platform a workspace runs on: an FSKit volume (macOS) when the
  /// workspace was made or converted for one, else the plain folder.
  private func platform(for projection: WorkspaceProjection) -> any WorkspacePlatform {
    if let platformOverride { return platformOverride }
    #if os(macOS)
      if projection == .fskit { return FSKitProjection(store: store) }
      return BackingPlatform(store: store)
    #elseif os(Linux)
      return FuseProjection(store: store)
    #else
      return BackingPlatform(store: store)
    #endif
  }

  /// Whether the workspace record a connect started from still exists.
  /// Registration can take minutes in a kernel projection; unmounting the
  /// workspace meanwhile must win over every later write the connect makes.
  /// Root is deliberately not compared: a projection may answer its final
  /// user-visible root during the connect itself.
  ///
  /// Answered from the ownership index, which every registry change goes
  /// through: decoding the whole record from disk here, twice per connect,
  /// was most of a restore's time on the actor (2026-12-16). Only before
  /// the index is loaded is the record read, and then off the actor.
  private func registrationIsCurrent(_ state: WorkspaceState) async -> Bool {
    if let mountDirectory {
      return mountDirectory.isActive(id: state.id, repo: state.repo, prefix: state.prefix)
    }
    let store = store
    let latest = await Self.registrationExecutor.run { store.loadWorkspace(id: state.id) }
    guard let latest, latest.pruned == nil else { return false }
    return latest.repo == state.repo && latest.prefix == state.prefix
  }

  private nonisolated static func rootsOverlap(_ first: String, _ second: String) -> Bool {
    first == second || first.hasPrefix(second + "\\") || second.hasPrefix(first + "\\")
  }

  /// Undo a connect whose workspace was forgotten underneath it. The
  /// unmount that won the race may have run before registration finished;
  /// the inverse registration here is what removes artifacts that only came
  /// into existence afterwards. Platform unregisters are idempotent for an
  /// already-released backing, so a second one is safe.
  private func abandonConnect(
    _ state: WorkspaceState, platform: any WorkspacePlatform, mount: Workspace?
  ) async {
    if let mount {
      await mount.retire()
    }
    connections.removeValue(forKey: state.id)
    guard !state.full else { return }
    do {
      try await platform.unregister(
        root: state.requestedRootURL ?? state.rootURL, id: state.id, files: state.filesURL)
    } catch {
      noteFailure("abandon connecting \(state.root)", error)
    }
  }

  /// Brings one workspace up: a `Workspace` plus, unless it is a `--dangerous-full-download`
  /// plain folder, the platform projection that shows it.
  private func connect(_ state: WorkspaceState) async throws -> Workspace {
    // A workspace still inside the retired provider is not a plain backing
    // workspace yet: its visible tree belongs to the provider domain and its
    // backing shadow is the migration's input. Connecting it as a plain one
    // would let the daemon write the shadow underneath that projection and,
    // worse, leave a live object pointing at both after a deferred migration
    // moves the shadow away. Migration reconnects it once its record names
    // the real folder.
    guard !isRetiredFileProviderWorkspace(state) else {
      throw ClientError(
        "\(state.root) is still waiting for its File Provider data to move out")
    }
    if let existing = liveWorkspace(id: state.id) {
      return existing
    }
    // A duplicate reconnect is not a failure storm: registration of the
    // first attempt can legitimately outlive an unmount's retried inverse
    // or two overlapping restore passes. Wait off the actor until that
    // attempt either enters `live` or releases its connect ownership.
    while connectingIds.contains(state.id) {
      if let existing = liveWorkspace(id: state.id) {
        return existing
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    if let existing = liveWorkspace(id: state.id) {
      return existing
    }
    connectingIds.insert(state.id)
    defer { connectingIds.remove(state.id) }
    var state = state
    let platform = self.platform(for: state.projection)
    if !state.full {
      // Rust's `platform::Connection::open` first, re-registering when the
      // registration was lost (another tool, a profile reset). Under the
      // plain backing the registration is the `.files` folder itself, so
      // a missing one is renewed the same way.
      let files = state.filesURL
        ?? store.workspacesDirectory.appendingPathComponent(
          "\(state.id).files", isDirectory: true)
      if !FileManager.default.fileExists(atPath: files.path(percentEncoded: false)) {
        let requestedRoot = state.requestedRootURL ?? state.rootURL
        state.files = try await platform.register(root: requestedRoot, id: state.id)?
          .path(percentEncoded: false)
        state.requestedRoot = requestedRoot.path(percentEncoded: false)
        state.root = try await platform.userVisibleRoot(root: requestedRoot, id: state.id)
          .path(percentEncoded: false)
        guard await registrationIsCurrent(state) else {
          await abandonConnect(state, platform: platform, mount: nil)
          throw ClientError("\(state.root) was unmounted while it was reconnecting")
        }
        try await saveRegistration(state)
      }
    }
    let mount = Workspace(
      api: api, cache: cache, state: state, platform: platform, store: store)
    #if os(macOS)
      // The Cairn file system shows the workspace once its volume is
      // mounted; the mount outlives this daemon, so one already there stays.
      if state.projection == .fskit {
        _ = try await FSKitProjection(store: store).connect(workspace: mount)
      }
    #elseif os(Linux)
      if !state.full, let projection = platform as? FuseProjection {
        connections[state.id] = try await projection.connect(workspace: mount)
      }
    #endif
    // A full plain-folder workspace downloads every file in the background;
    // others start nothing.
    await mount.startBackgroundDownload()
    if let existing = liveWorkspace(id: state.id) {
      // Two connects can race while their platform registrations are in
      // flight (a retry and an explicit mount, or a retry whose unmount did
      // not wait for it). Only the first may enter the machine's registry;
      // the duplicate's background work and later state writes stop here.
      await mount.retire()
      guard await registrationIsCurrent(state) else {
        throw ClientError("\(state.root) was unmounted while it was reconnecting")
      }
      return existing
    }
    guard await registrationIsCurrent(state) else {
      // An unmount can complete while registration is still in flight. The
      // state-record check and the registry append are one actor-serialized
      // step, so the workspace cannot be resurrected behind that unmount.
      await abandonConnect(state, platform: platform, mount: mount)
      throw ClientError("\(state.root) was unmounted while it was reconnecting")
    }
    let root = Control.norm(state.root)
    if liveByRoot[root] != nil {
      await mount.retire()
      throw ClientError("a workspace is already connected at \(state.root)")
    }
    liveByRoot[root] = mount
    rootByID[state.id] = root
    return mount
  }

  private func liveWorkspace(id: String) -> Workspace? {
    rootByID[id].flatMap { liveByRoot[$0] }
  }

  private func removeLive(_ mount: Workspace) {
    guard let root = rootByID[mount.workspaceId], liveByRoot[root] === mount else { return }
    liveByRoot[root] = nil
    rootByID[mount.workspaceId] = nil
  }

  /// Locate the most specific containing workspace without joining unrelated
  /// workspace actors. Check readiness in the same actor turn as the lookup,
  /// so a reconnect cannot finish between a miss and the decision to wait.
  package func find(_ cwd: String) async throws -> Workspace {
    let deadline = ContinuousClock.now + .seconds(120)
    let here = Control.norm(cwd)
    while true {
      if let mount = containingWorkspace(here) {
        mount.noteUse()
        return mount
      }
      let pending = pendingRoots.contains(where: { here == $0 || here.hasPrefix($0 + "\\") })
      if (loadingRoots || pending) && ContinuousClock.now < deadline {
        try await Task.sleep(nanoseconds: 100_000_000)
        continue
      }
      throw ClientError(notConnectedReason(cwd, here: here, pending: pending))
    }
  }

  /// Why a folder has no live workspace, in the words a command line
  /// shows. A daemon still loading or reconnecting says so: answering "not
  /// inside a Cairn workspace" for a registered workspace sent agents
  /// looking for a registry that was only still loading (2026-12-16).
  private func notConnectedReason(_ cwd: String, here: String, pending: Bool) -> String {
    let progress = board.snapshot
    let counts = progress.restoreTotal > 0
      ? " (\(progress.restoreDone) of \(progress.restoreTotal) workspaces reconnected)" : ""
    if loadingRoots {
      return "the workspace daemon is still loading its registry; try again shortly"
    }
    if pending {
      return "\(cwd) is in a workspace that is still reconnecting\(counts); try again shortly"
    }
    if mountDirectory?.registersPath(here) == true {
      return "\(cwd) is in a registered workspace that is not connected; the daemon keeps "
        + "retrying it (see daemon.log)"
    }
    return "\(cwd) is not inside a Cairn workspace (see `cairn workspaces`)"
  }

  private func containingWorkspace(_ normalized: String) -> Workspace? {
    var path = normalized[...]
    while true {
      if let mount = liveByRoot[String(path)] { return mount }
      guard let separator = path.lastIndex(of: "\\") else { return nil }
      path = path[..<separator]
    }
  }

  private func mountWorkspace(_ body: JSONValue) async throws -> JSONValue {
    guard let repository = body["repo"]?.string else {
      throw ClientError("repo is required")
    }
    guard let rootText = body["root"]?.string else {
      throw ClientError("root is required")
    }
    let prefix = (body["path"]?.string ?? "")
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let full = body["full"]?.boolean ?? false
    let (root, wanted) = try await Self.registrationExecutor.runThrowing {
      let folder = URL(fileURLWithPath: rootText, isDirectory: true)
      let path = folder.path(percentEncoded: false)
      if FileManager.default.fileExists(atPath: path),
        !(try FileManager.default.contentsOfDirectory(atPath: path)).isEmpty
      {
        throw ClientError("\(path) is not empty; a workspace starts in an empty folder")
      }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let physical = Control.normKeepCase(path)
      return (URL(fileURLWithPath: physical, isDirectory: true), Control.norm(physical))
    }
    try await prepareMountDirectory()
    guard mountDirectory?.overlaps(wanted) == false else {
      throw ClientError("\(root.path(percentEncoded: false)) overlaps a registered workspace")
    }
    for other in mountingRoots {
      if Self.rootsOverlap(wanted, other) {
        throw ClientError(
          "\(root.path(percentEncoded: false)) overlaps a workspace being mounted at \(other)")
      }
    }
    mountingRoots.insert(wanted)
    defer { mountingRoots.remove(wanted) }
    let base: UInt64
    if let at = body["at"]?.unsignedInteger {
      base = at
    } else {
      base = try await api.main(repo: repository)
    }
    if !prefix.isEmpty {
      // Validate from the parent folder's listing only. A snapshot here
      // would read the whole repository before a shallow mount could start.
      let slash = prefix.lastIndex(of: "/")
      let parent = slash.map { String(prefix[..<$0]) } ?? ""
      let name = slash.map { String(prefix[prefix.index(after: $0)...]) } ?? prefix
      let view = View(repo: repository, prefix: prefix, store: store)
      let entries = try await view.list(api: api, at: base, directory: parent)
      guard entries.contains(where: { $0.name == name && $0.isDirectory }) else {
        throw ClientError("`\(prefix)` is not a folder of \(repository) at sequence \(base)")
      }
    }
    // A workspace pruned from this folder comes back as it was recorded:
    // its id, request and pins. Its folder is filled again from its base.
    let revived: WorkspaceState?
    if let id = mountDirectory?.revival(root: wanted, repo: repository, prefix: prefix),
      let record = store.loadWorkspace(id: id), record.pruned != nil, record.id == id,
      record.repo == repository, record.prefix == prefix,
      Control.norm(record.requestedRoot ?? record.root) == wanted
    {
      revived = record
    } else {
      revived = nil
    }
    let workspaceId = revived?.id ?? paddedHex(UInt64.random(in: .min ... .max), width: 16)
    var state = WorkspaceState(
      id: workspaceId,
      repo: repository,
      root: root.path(percentEncoded: false),
      requestedRoot: nil,
      prefix: prefix,
      base: base,
      populated: [],
      keepDownloaded: body["keep_downloaded"]?.boolean ?? false,
      full: full,
      projection: body["fskit"]?.boolean == true ? .fskit : .folder
    )
    if let revived {
      state.base = body["at"]?.unsignedInteger ?? revived.base
      state.changeset = revived.changeset
      state.task = revived.task
      state.pinned = revived.pinned
      if body["fskit"]?.boolean != true { state.projection = revived.projection }
    }
    let platform = self.platform(for: state.projection)
    if !full {
      state.requestedRoot = root.path(percentEncoded: false)
      state.files = try await platform.register(root: root, id: workspaceId)?
        .path(percentEncoded: false)
      state.root = try await platform.userVisibleRoot(root: root, id: workspaceId)
        .path(percentEncoded: false)
    }
    try await saveRegistration(state)
    do {
      _ = try await connect(state)
    } catch {
      do {
        try await removeRegistrationRecord(workspaceId)
        releaseRegistration(workspaceId)
      } catch {
        // The state file is already as gone as it can be.
      }
      if !full {
        do {
          try await platform.unregister(
            root: state.requestedRootURL ?? state.rootURL, id: workspaceId,
            files: state.filesURL)
        } catch {
          // The registration is already as gone as it can be.
        }
      }
      throw error
    }
    return .object([
      "id": .string(workspaceId),
      "repo": .string(repository),
      "root": .string(state.root),
      "path": .string(prefix),
      "base": .number(Double(base)),
      "full": .bool(full),
    ])
  }

  private func storedWorkspace(containing cwd: String) -> WorkspaceState? {
    let wanted = Control.norm(cwd)
    var best: (length: Int, state: WorkspaceState)? = nil
    let ids = mountDirectory?.candidates(containing: wanted) ?? []
    let stored = ids.compactMap { store.loadWorkspace(id: $0) }
    let active = stored.filter { $0.pruned == nil }
    // A duplicate owner must be the same one restore chose. Picking through
    // the raw registry here can forget the other record instead, after which
    // the skipped duplicate would resurrect the folder on the next start.
    let candidates = Self.deduplicatedWorkspaceRegistrations(active).map(\.keep)
      + stored.filter { $0.pruned != nil }
    for state in candidates {
      for root in [state.requestedRoot, state.root].compactMap({ $0 }) {
        let norm = Control.norm(root)
        guard wanted == norm || wanted.hasPrefix(norm + "\\") else { continue }
        if norm.count > (best?.length ?? -1) {
          best = (norm.count, state)
        }
      }
    }
    return best?.state
  }

  private func forgetMissingWorkspace(_ state: WorkspaceState) async {
    do {
      try await removeRegistrationRecord(state.id)
    } catch {
      noteFailure("forget \(state.root)", error)
    }
    store.removeDerivedState(id: state.id, includingLock: true)
    removeProjectionSidecars(of: state.filesRootURL)
    WorkspaceActivity(store: store).forget(id: state.id)
    releaseRegistration(state.id)
  }

  private func unmount(_ body: JSONValue) async throws -> JSONValue {
    guard let cwd = body["root"]?.string else {
      throw ClientError("root is required")
    }
    // Unmount is the control operation that must not wait for a workspace
    // still reconnecting: unmounting is exactly how its owner abandons a
    // restore or retry that cannot finish. A live workspace is retired
    // through the full path below; a stored but disconnected one is forgotten
    // here, and `connect` revalidates its record before entering `live` so
    // an in-flight registration cannot resurrect it.
    try await prepareMountDirectory()
    let mount: Workspace
    if let liveMount = containingWorkspace(Control.norm(cwd)) {
      mount = liveMount
    } else {
      guard let state = storedWorkspace(containing: cwd) else {
        throw ClientError("\(cwd) is not inside a Cairn workspace (see `cairn workspaces`)")
      }
      reconnectRetries.removeValue(forKey: state.id)?.cancel()
      do {
        if !state.full {
          try await platform(for: state.projection).unregister(
            root: state.requestedRootURL ?? state.rootURL, id: state.id,
            files: state.filesURL)
        }
      } catch {
        // The unmount did not happen, so the workspace is still registered.
        // Cancelling its sleeping retry was only safe when the forget was
        // going to win; put that retry back rather than stranding the
        // workspace until the next daemon start.
        if let latest = await loadRecord(state.id), latest.pruned == nil {
          scheduleReconnect(latest, failures: 1)
        }
        throw error
      }
      let wasRetiredFileProvider = isRetiredFileProviderWorkspace(state)
      fileProviderMigrationFailureLogs.removeValue(forKey: state.id)
      await forgetMissingWorkspace(state)
      pendingRoots.remove(Control.norm(state.root))
      if let requestedRoot = state.requestedRoot {
        pendingRoots.remove(Control.norm(requestedRoot))
      }
      // Unmounting a workspace whose migration was still pending is that
      // migration: its backing has just been released to the requested
      // folder. When it was the last one, the machine-wide domains have no
      // remaining user and the startup migration loop must not be their only
      // chance to go. Cleanup failure is deliberately not an unmount
      // failure — the workspace data is already safe — but the projection's
      // backoff record keeps the retry alive.
      if wasRetiredFileProvider,
        await Self.registrationExecutor.run({
          !self.store.loadWorkspaces().contains(where: self.isRetiredFileProviderWorkspace)
        })
      {
        do {
          try await removeFileProviderDomains(store)
        } catch {
          FileHandle.standardError.write(Data(
            "cairnd: could not remove Cairn File Provider domains: \(error)\n".utf8))
        }
      }
      return .object(["root": .string(state.root), "repo": .string(state.repo)])
    }
    // Stop it before its record goes: a download or reconnect retry still
    // running would write the state back and resurrect the workspace.
    let state = await mount.state()
    reconnectRetries.removeValue(forKey: state.id)?.cancel()
    await mount.retire()
    // Gone first, so File Provider drops the workspace's folder. A `.json`
    // record left by the Rust daemon goes too.
    do {
      try await removeRegistrationRecord(state.id)
    } catch {
      noteFailure("remove the record of \(state.root)", error)
    }
    if !state.full {
      connections.removeValue(forKey: state.id)
      do {
        try await mount.platform.unregister(
          root: state.requestedRootURL ?? state.rootURL, id: state.id,
          files: state.filesURL)
      } catch {
        do {
          try await saveRegistration(state)
        } catch {
          // The state file was already removed; nothing to restore.
        }
        // Still mounted after all: let it write and download again.
        await mount.reinstate()
        throw error
      }
    }
    // Its hash cache and lock go with the record, and the projection's
    // files beside its folder: an unmounted workspace leaves nothing of
    // Cairn's behind but the folder itself.
    store.removeDerivedState(id: state.id, includingLock: true)
    removeProjectionSidecars(of: state.filesRootURL)
    WorkspaceActivity(store: store).forget(id: state.id)
    releaseRegistration(state.id)
    removeLive(mount)
    return .object(["root": .string(state.root), "repo": .string(state.repo)])
  }

  private func workspaceList() async -> JSONValue {
    var out: [JSONValue] = []
    for mount in live {
      let state = await mount.state()
      out.append(.object([
        "id": .string(state.id),
        "repo": .string(state.repo),
        "root": .string(state.root),
        "path": .string(state.prefix),
        "base": .number(Double(state.base)),
        "changeset": state.changeset.map { .number(Double($0)) } ?? .null,
        "task": state.task.map { .number(Double($0)) } ?? .null,
        "populated": .number(Double(state.populated.count)),
        "full": .bool(state.full),
        "keep_downloaded": .bool(state.keepDownloaded),
        "downloading": .number(Double(await mount.downloading)),
      ]))
    }
    return .array(out)
  }

  /// Mounts main at `root` and replays a conflicted revision onto it.
  private func resolve(_ body: JSONValue) async throws -> JSONValue {
    guard let repository = body["repo"]?.string else {
      throw ClientError("repo is required")
    }
    guard let task = body["task"]?.unsignedInteger else {
      throw ClientError("task is required")
    }
    let claimed = try await api.post(
      "/repos/\(percentEncode(repository))/tasks/\(task)/claim", body: .object([:]))
    let claimedTask = claimed["task"]
    let changeset = claimedTask?["changeset"]?.unsignedInteger ?? 0
    let revision = claimedTask?["revision"]?.unsignedInteger ?? 0
    let changesetInfo = try await api.get(
      "/repos/\(percentEncode(repository))/changesets/\(changeset)")
    guard let revisionBody = (changesetInfo["revisions"]?.array ?? []).first(where: {
      $0["number"]?.unsignedInteger == revision
    }) else {
      throw ClientError("revision \(revision) missing")
    }
    let mounted = try await mountWorkspace(
      .object([
        "repo": .string(repository),
        "root": body["root"] ?? .null,
        "path": body["path"] ?? .null,
      ]))
    let mount = try await find(mounted["root"]?.string ?? "")
    let marked = try await mount.replay(
      changeset: changeset, task: task,
      revision: revisionBody,
      base: revisionBody["base"]?.unsignedInteger ?? 0)
    return .object([
      "task": .number(Double(task)),
      "changeset": .number(Double(changeset)),
      "revision": .number(Double(revision)),
      "root": mounted["root"] ?? .null,
      "base": mounted["base"] ?? .null,
      "marked": .array(marked.map { .string($0) }),
    ])
  }

  /// The status one control request asks for, after the same cwd/pathspec
  /// resolution and filtering the JSON endpoint has always applied.
  private func controlStatus(_ body: JSONValue) async throws -> Status {
    func here() throws -> String {
      guard let cwd = body["cwd"]?.string else {
        throw ClientError("cwd is required")
      }
      return cwd
    }
    let mount = try await find(try here())
    let only = try await mount.pathspecs(cwd: try here(), strings(body["paths"]))
    var status = try await mount.status(only: only)
    #if os(macOS)
      if status.projection == .fskit {
        let state = await mount.state()
        if let entry = mountEntry(at: state.rootURL), let files = state.filesURL {
          status.mounted = isCairnMount(type: entry.type, source: entry.source, backing: files)
        } else {
          status.mounted = false
        }
        if status.mounted != true {
          status.warnings.append("FSKit is not showing this workspace at its root. Sync checks and restores a missing mount.")
        }
      }
    #endif
    status.changes = status.changes.filter { within($0.path, only: only) }
    status.ignored = status.ignored.filter { within($0, only: only) }
    status.conflicts = status.conflicts.filter { within($0.path, only: only) }
    return status
  }

  /// One control command, as `control.rs` `handle` serves it: JSON object in,
  /// JSON value out.
  public func handle(_ command: String, _ body: JSONValue) async throws -> JSONValue {
    func here() throws -> String {
      guard let cwd = body["cwd"]?.string else {
        throw ClientError("cwd is required")
      }
      return cwd
    }
    func pathspecs(_ mount: Workspace) async throws -> [String] {
      try await mount.pathspecs(cwd: try here(), strings(body["paths"]))
    }
    switch command {
    case "ping":
      return await pingAnswer(body)
    case "stop":
      // Answer first; then let every running operation finish, start no
      // new one, and go. Exiting mid-sync would leave a workspace half
      // moved to main.
      stopping = true
      let workspaces = live
      Task.detached {
        do {
          try await Task.sleep(nanoseconds: 200_000_000)
        } catch {
          return
        }
        for workspace in workspaces {
          await workspace.quiesce()
        }
        Foundation.exit(0)
      }
      return .object(["stopping": .bool(true)])
    case "mount":
      return try await mountWorkspace(body)
    case "trim-output":
      let idle = body["idle"]?.double ?? CachePolicy.load(from: store).outputMinimumIdle
      return try await freeOutput(
        bytesToFree: nil, minimumIdle: idle, dryRun: body["dry_run"]?.boolean == true
      ).json
    case "prune":
      let idle = body["idle"]?.double ?? CachePolicy.load(from: store).pruneIdle
      return .array(
        await prune(idle: idle, dryRun: body["dry_run"]?.boolean == true).map(\.json))
    case "unmount":
      return try await unmount(body)
    case "workspaces":
      // While the daemon still reconnects the workspaces mounted before,
      // its list is only what came back so far. An empty or partial list
      // then read as a lost registry (2026-12-16): wait a little for the
      // restore, and if it is still going, say so instead of answering.
      let deadline = ContinuousClock.now + workspaceListRestoreWait
      while restoreInProgress && ContinuousClock.now < deadline {
        try await Task.sleep(nanoseconds: 100_000_000)
      }
      if restoreInProgress {
        let progress = board.snapshot
        throw ClientError(
          loadingRoots
            ? "the workspace daemon is still loading its registry; try again shortly"
            : "the workspace daemon is still reconnecting workspaces (\(progress.restoreDone) of "
              + "\(progress.restoreTotal) so far); try again shortly")
      }
      return await workspaceList()
    case "status":
      return statusObject(try await controlStatus(body))
    case "conflicts":
      let mount = try await find(try here())
      let only = try await pathspecs(mount)
      return .object([
        "conflicts": .array(mount.conflicts(only: only).map(conflictObject))
      ])
    case "add":
      let mount = try await find(try here())
      let only = try await pathspecs(mount)
      return .object([
        "resolved": .array(try await mount.markResolved(only: only).map { .string($0) })
      ])
    case "checkout-side":
      let mount = try await find(try here())
      let only = try await pathspecs(mount)
      return .object([
        "resolved": .array(
          try await mount.takeSide(only: only, theirs: body["theirs"]?.boolean == true)
            .map { .string($0) })
      ])
    case "stage":
      let mount = try await find(try here())
      guard let path = body["path"]?.string else {
        throw ClientError("path is required")
      }
      guard let stage = body["stage"]?.unsignedInteger, stage <= 255 else {
        throw ClientError("stage must be 1, 2 or 3")
      }
      let resolved = try await mount.pathspecs(cwd: try here(), [path])
      guard resolved.count == 1, let file = resolved.first else {
        throw ClientError("`\(path)` is not a file")
      }
      let blob = try mount.stage(file, Int(stage))
      return .object([
        "path": .string(file),
        "blob": blob.map { .string($0) } ?? .null,
      ])
    case "diff":
      let mount = try await find(try here())
      let only = try await pathspecs(mount)
      return .object(["diff": .string(try await mount.diff(only: only))])
    case "push":
      let target: PushTarget
      switch (body["new"]?.boolean == true, body["to"]?.unsignedInteger, body["on"]?.unsignedInteger) {
      case (_, .some(let changesetId), .none):
        target = .to(changesetId)
      case (_, .none, .some(let changesetId)):
        target = .on(changesetId)
      case (_, .some, .some):
        throw ClientError("push to one changeset request: --to or --on, not both")
      case (true, .none, .none):
        target = .new
      case (false, .none, .none):
        target = .bound
      }
      let mount = try await find(try here())
      let only = try await pathspecs(mount)
      do {
        return try await mount.push(
          title: body["title"]?.string,
          description: body["description"]?.string,
          target: target,
          only: only)
      } catch let error as NothingToPush where body["empty_ok"]?.boolean == true {
        // The command line asks for "up to date" to be a success, as `git push` does.
        return .object(["pushed": .bool(false), "base": .number(Double(error.base))])
      }
    case "sync":
      let operation = body["operation"]?.string ?? UUID().uuidString
      syncProgress[operation] = "waiting for workspace"
      defer { syncProgress[operation] = nil }
      let mount = try await find(try here())
      #if os(macOS)
        if await mount.state().projection == .fskit {
          syncProgress[operation] = "verifying FSKit volume"
          _ = try await FSKitProjection(store: store).connect(workspace: mount)
        }
      #endif
      var result: JSONValue
      if body["abort"]?.boolean == true {
        result = try await mount.abortSync()
      } else {
        result = try await mount.sync(takeTheirs: body["theirs"]?.boolean == true) { phase in
          await self.noteSync(operation, phase)
        }
      }
      syncProgress[operation] = "downloading changed files"
      let state = await mount.state()
      if case .object(var fields) = result {
        fields["projection"] = .string(state.projection.rawValue)
        // Never send the CLI through the raw FSKit backing store. A read
        // there bypasses the extension and can return placeholder zeros.
        if state.projection == .folder, let paths = fields["hydrate"]?.array {
          let hydrate = paths.compactMap(\.string)
          try await hydrateAfterSync(mount, hydrate)
          fields["hydrateFiles"] = .array(
            hydrate.map { .string(diskPath(state.filesRootURL, $0).path(percentEncoded: false)) })
          fields["hydrated"] = .bool(true)
        }
        if body["status"]?.boolean == true {
          syncProgress[operation] = "checking resulting workspace"
          let status = try await controlStatus(.object(["cwd": .string(state.root)]))
          fields["status"] = body["json"]?.boolean == true
            ? statusObject(status) : .string(StatusText.render(status))
        }
        result = .object(fields)
      }
      return result
    case "keep-downloaded":
      let message =
        "keep-downloaded is for macOS File Provider workspaces; a `--dangerous-full-download` workspace already has every file"
      #if os(macOS)
        let mount = try await find(try here())
        if await mount.state().full {
          throw ClientError(message)
        }
        let keep = body["on"]?.boolean ?? true
        try await mount.setKeepDownloaded(keep)
        await mount.platform.changed(workspace: mount)
        return .object([
          "root": .string(await mount.root().path(percentEncoded: false)),
          "keep_downloaded": .bool(keep),
        ])
      #else
        _ = try await find(try here())
        throw ClientError(message)
      #endif
    case "files":
      let mount = try await find(try here())
      let requested = strings(body["paths"])
      let only = try await pathspecs(mount)
      // A root pathspec (`.`, the workspace folder, or a parent reference
      // resolving there) is the whole workspace exactly like a bare fetch.
      // Make that scope explicit: accidental whole-monorepo hydration is the
      // operation agents experience as a hang.
      if body["all"]?.boolean != true && (requested.isEmpty || only.isEmpty) {
        throw ClientError(
          "fetching the whole workspace needs `cairn fetch --all`; name exact files or folders instead")
      }
      let state = await mount.state()
      // The Cairn file system reads every file on demand: nothing to fetch.
      var hydratedInDaemon = false
      if !state.full && state.projection == .folder {
        // A provider (FUSE, File Provider) would fill each folder on
        // enumeration and hydrate each file on open; the plain backing has
        // nothing intercepting either, so `cairn fetch` gets the same
        // result here: fill every folder a listed file needs, then
        // hydrate the file. The workspace engine owns the operation gate,
        // packed cache prefetch and bounded parallel hydration. Reading one
        // placeholder after another here made even a targeted fetch cost
        // one network round trip per file.
        _ = try await mount.hydratePlainFolderFiles(only: only)
        hydratedInDaemon = true
      }
      let files = try await mount.filePaths(only: only)
      return .object([
        "files": .array(
          files.map {
            .string($0.path(percentEncoded: false))
          }),
        // Plain-folder hydration already verified every download and put
        // every byte on disk; reading every file back would double the I/O.
        "hydrated": .bool(hydratedInDaemon),
      ])
    case "resolve":
      return try await resolve(body)
    case "revert":
      // A revert or reapply plan the server worked out for this
      // workspace's base, written in as local edits and conflicts.
      let mount = try await find(try here())
      guard let plan = body["plan"], plan != .null else { throw ClientError("plan is required") }
      return try await mount.applyRevert(plan)
    case "workspace":
      // Which workspace `cwd` is in: its repository and base.
      let state = await (try await find(try here())).state()
      return .object([
        "repo": .string(state.repo),
        "base": .number(Double(state.base)),
        "root": .string(state.root),
      ])
    case "pin":
      return try await pin(body)
    case "convert" where body["to"]?.string == "plain":
      return try await convertToPlainFolder(body)
    case "convert":
      return try await convertToFileSystem(body)
    default:
      throw ClientError("unknown command `\(command)`")
    }
  }

  /// `cairn pin` / `cairn pin --remove`: folders kept local for offline
  /// use. Pinning downloads what the folder lacks, in packed requests; the
  /// trim never removes a pinned folder's blobs.
  private func pin(_ body: JSONValue) async throws -> JSONValue {
    guard let cwd = body["cwd"]?.string else { throw ClientError("cwd is required") }
    let mount = try await find(cwd)
    let folders = try await mount.pathspecs(cwd: cwd, strings(body["paths"]))
    let chosen = folders.isEmpty ? [await mount.state().prefix] : folders
    let remove = body["remove"]?.boolean == true
    try await mount.setPinned(chosen, pinned: !remove)
    var downloaded = 0
    if !remove {
      if await mount.state().projection == .folder {
        // In a plain folder nothing intercepts a later open, so keeping a
        // pin's blobs in the machine cache is not enough: the pin means the
        // folder itself is readable offline. Hydration uses the same packed
        // prefetch and also records the recursive fetched promise for sync.
        _ = try await mount.hydratePlainFolderFiles(only: chosen)
      } else {
        for folder in chosen {
          downloaded += try await mount.prefetch(under: folder)
        }
      }
    }
    return .object([
      "pinned": .array(await mount.state().pinned.sorted().map { .string($0) }),
      "downloaded": .number(Double(downloaded)),
    ])
  }

  /// `cairn convert --fskit`: a plain-folder workspace becomes an FSKit
  /// volume. Its folder is renamed (one atomic rename on its volume) to its
  /// backing folder, and the volume is mounted where the folder was; local
  /// edits and downloaded files carry over untouched.
  private func convertToFileSystem(_ body: JSONValue) async throws -> JSONValue {
    #if os(macOS)
      guard let cwd = body["cwd"]?.string else { throw ClientError("cwd is required") }
      let mount = try await find(cwd)
      var state = await mount.state()
      if state.projection == .fskit {
        return .object(["root": .string(state.root), "converted": .bool(false)])
      }
      guard state.files == nil else {
        throw ClientError("only a plain-folder workspace converts to the Cairn file system")
      }
      // A full workspace stays marked full: its files are all on disk, the
      // Cairn file system downloads nothing ahead of a read, and converting
      // back to a plain folder makes it a full download again.
      // Never wait on a running push or sync: refuse instead.
      guard await mount.tryQuiesce() else {
        throw ClientError("a push, sync or fetch is running in this workspace; convert it once that is done")
      }
      await mount.retire()
      let root = state.rootURL
      let files = FSKitProjection.backingFolder(root: root, id: state.id, store: store)
      guard sameVolume(root, files.deletingLastPathComponent()) else {
        await mount.reinstate()
        throw ClientError("\(files.path(percentEncoded: false)) is not on the volume of \(state.root)")
      }
      guard rename(root.path(percentEncoded: false), files.path(percentEncoded: false)) == 0 else {
        let failure = posixFailure("move", path: root)
        await mount.reinstate()
        throw failure
      }
      let plain = state
      state.files = files.path(percentEncoded: false)
      state.requestedRoot = state.root
      state.projection = .fskit
      try await saveRegistration(state)
      removeLive(mount)
      do {
        _ = try await connect(state)
      } catch {
        // The volume did not mount: the folder goes back where it was, so
        // the workspace is never left missing.
        do {
          try await unmountVolume(at: root, backing: files)
        } catch {
          noteFailure("unmount \(root.path(percentEncoded: false))", error)
        }
        rmdir(root.path(percentEncoded: false))
        if rename(files.path(percentEncoded: false), root.path(percentEncoded: false)) != 0 {
          throw ClientError(
            "the Cairn file system did not mount, and the files stay in \(files.path(percentEncoded: false))",
            underlying: error)
        }
        try await saveRegistration(plain)
        removeLive(mount)
        _ = try await connect(plain)
        throw ClientError("the Cairn file system did not mount; the workspace stays a plain folder", underlying: error)
      }
      return .object(["root": .string(state.root), "converted": .bool(true)])
    #else
      throw ClientError("the Cairn file system is macOS's (FSKit); Linux workspaces use FUSE")
    #endif
  }

  /// `cairn convert --plain`: an FSKit workspace becomes a plain folder
  /// again. The volume is unmounted and the backing folder is renamed back
  /// to the workspace folder (one atomic rename on its volume): edits,
  /// conflicts and downloaded files stay as they are; files never read stay
  /// placeholders, as in any plain-folder workspace. A step that fails puts
  /// the workspace back on the Cairn file system.
  private func convertToPlainFolder(_ body: JSONValue) async throws -> JSONValue {
    #if os(macOS)
      guard let cwd = body["cwd"]?.string else { throw ClientError("cwd is required") }
      let mount = try await find(cwd)
      var state = await mount.state()
      guard state.projection == .fskit, let files = state.filesURL else {
        return .object(["root": .string(state.root), "converted": .bool(false)])
      }
      // Never wait on a running push or sync: refuse instead.
      guard await mount.tryQuiesce() else {
        throw ClientError("a push, sync or fetch is running in this workspace; convert it once that is done")
      }
      await mount.retire()
      removeLive(mount)
      let root = state.rootURL
      do {
        try await unmountVolume(at: root, backing: files)
        // The mount point is an empty folder now; the files take its place.
        if rmdir(root.path(percentEncoded: false)) != 0 && errno != ENOENT {
          throw posixFailure("remove the mount point", path: root)
        }
        if rename(files.path(percentEncoded: false), root.path(percentEncoded: false)) != 0 {
          throw posixFailure("move \(files.path(percentEncoded: false)) to", path: root)
        }
      } catch {
        _ = try await connect(state)
        throw error
      }
      state.files = nil
      state.requestedRoot = nil
      state.projection = .folder
      try await saveRegistration(state)
      _ = try await connect(state)
      return .object(["root": .string(state.root), "converted": .bool(true)])
    #else
      throw ClientError("the Cairn file system is macOS's (FSKit); Linux workspaces use FUSE")
    #endif
  }

  /// Downloads what a sync brought into fetched folders, the way `cairn
  /// fetch` does: a build right after a sync must see main's new files.
  private func hydrateAfterSync(_ mount: Workspace, _ paths: [String]) async throws {
    guard !paths.isEmpty else { return }
    let state = await mount.state()
    // On the Cairn file system a file downloads when it is read.
    guard state.projection == .folder else { return }
    let backing = Backing(workspace: mount, files: state.filesRootURL)
    for path in paths where !linkOnTheWay(state.filesRootURL, path) {
      try await mount.ensureDirectory(parent(path))
      try await backing.hydrate(path)
    }
  }

  /// The strings of a JSON array (anything else is an empty list) —
  /// Rust `strings()`.
  private func strings(_ value: JSONValue?) -> [String] {
    value?.array?.compactMap(\.string) ?? []
  }

  /// Records a served request for the idle exit, without joining the actor.
  private nonisolated func noteRequest() {
    board.noteRequest(at: Control.nowSecs())
  }

  /// `ping`'s answer, from the board alone: a daemon busy restoring or
  /// registering answers it at once, so no command line mistakes it for a
  /// dead one.
  nonisolated func pingAnswer(_ body: JSONValue) async -> JSONValue {
    let settings = await self.settings()
    let now = board.snapshot
    var answer: [String: JSONValue] = [
      "ok": .bool(true),
      "pid": .number(Double(ProcessInfo.processInfo.processIdentifier)),
      "workspaces": .number(Double(now.liveWorkspaces)),
      "token": .string(Control.fingerprint(settings.token)),
      "server": .string(settings.server),
      "protocol": .number(Double(Control.`protocol`)),
      "stopping": .bool(now.stopping),
      "restoring": .bool(now.restoring),
      "loadingRegistry": .bool(now.loadingRegistry),
      "restoreDone": .number(Double(now.restoreDone)),
      "restoreTotal": .number(Double(now.restoreTotal)),
    ]
    if let binary { answer["binary"] = .string(binary) }
    if let operation = body["operation"]?.string, let phase = board.syncPhase(operation) {
      answer["progress"] = .string(phase)
    }
    if let binaryModified { answer["binaryModified"] = .number(binaryModified) }
    return .object(answer)
  }

  /// Rewrites `daemon.heartbeat` every few seconds, each time this daemon
  /// has just answered its own `ping` over the loopback port. The heartbeat
  /// stops when the control plane stops answering, which is the one case a
  /// command line may replace this daemon (`Control.startDaemon`).
  private nonisolated func keepHeartbeat(_ info: DaemonInfo) {
    let home = store.home
    Task.detached { [board] in
      while true {
        do {
          _ = try await Control.tryCall(info, "ping", .object([:]))
          let now = board.snapshot
          try DaemonHeartbeat(
            pid: info.pid, restoring: now.restoring || now.loadingRegistry,
            restoreDone: now.restoreDone, restoreTotal: now.restoreTotal
          ).save(home: home)
        } catch {
          // No heartbeat this round: that silence is the signal.
        }
        do {
          try await Task.sleep(nanoseconds: 2_000_000_000)
        } catch {
          return
        }
      }
    }
  }

  /// Serves the control API until the process ends.
  public func serve() async throws {
    let server = try LoopbackHTTP(port: 0)
    let secret = paddedHex(UInt64.random(in: .min ... .max), width: 16)
      + paddedHex(UInt64.random(in: .min ... .max), width: 16)
    let info = DaemonInfo(
      port: server.port, secret: secret,
      pid: UInt32(ProcessInfo.processInfo.processIdentifier),
      binary: binary)
    try info.save()
    FileHandle.standardError.write(Data(
      "cairnd: listening on 127.0.0.1:\(server.port), \(live.count) workspace(s) connected\n".utf8))
    keepHeartbeat(info)
    exitWhenIdle()
    keepWorkspacesCurrent()
    keepCredentialsCurrent()
    trimCacheRegularly()
    keepFileSystemsMounted()
    keepFileProviderMigrationMoving()
    // Rust blocks in `incoming_requests` and spawns a thread per request.
    // The blocking `accept` must run on a real thread, not merely a detached
    // task: on Linux a blocking task can occupy the cooperative executor that
    // would answer the connection it just accepted, so even `ping` starves
    // while workspaces restore. Requests themselves still enter Swift
    // concurrency one at a time.
    Thread.detachNewThread {
      while true {
        do {
          guard let connection = try server.accept() else { continue }
          Task.detached {
            self.noteRequest()
            await self.answer(connection, secret: secret)
          }
        } catch {
          return
        }
      }
    }
    while true {
      try await Task.sleep(nanoseconds: 3_600_000_000_000)
    }
  }

  /// One request: check the secret, dispatch, answer. Any failure to read
  /// the request just drops the connection (Rust's `let _ =` on the read).
  private nonisolated func answer(_ connection: LoopbackConnection, secret: String) async {
    do {
      let request = try LoopbackHTTP.readRequest(connection)
      let allowed = request.header("x-cairn-secret") == secret
      let command = String(request.target.drop(while: { $0 == "/" }))
      var status: Int
      var out: JSONValue
      if !allowed {
        status = 403
        out = .object(["error": .string("wrong secret")])
      } else {
        let input: JSONValue
        do {
          input = try JSONDecoder().decode(JSONValue.self, from: request.body)
        } catch {
          input = .null
        }
        // The client speaks one request per connection. Once that connection
        // is gone there is no answer to deliver, and abandoning a timeout must
        // cancel the queued or running workspace operation rather than let a
        // ghost push or scan wake up later and write.
        func cancellingWhenPeerDisconnects<T: Sendable>(
          _ body: @escaping @Sendable () async -> T
        ) async -> T {
          let operation = Task {
            await body()
          }
          let disconnectWatch = Task.detached {
            while !operation.isCancelled {
              if connection.peerClosed() {
                operation.cancel()
                return
              }
              do {
                try await Task.sleep(nanoseconds: 50_000_000)
              } catch {
                return
              }
            }
          }
          let value = await operation.value
          disconnectWatch.cancel()
          _ = await disconnectWatch.value
          return value
        }
        if command == "status-text" {
          let response = await cancellingWhenPeerDisconnects {
            do {
              let text = StatusText.render(try await self.controlStatus(input))
              return LoopbackResponse(
                status: 200, contentType: "text/plain; charset=utf-8",
                body: Data(text.utf8))
            } catch {
              let errorBody =
                (try? JSONValue.object(["error": .string("\(error)")]).encoded())
                ?? Data("{\"error\":\"status failed\"}".utf8)
              return LoopbackResponse(
                status: 400, contentType: "application/json", body: errorBody)
            }
          }
          try LoopbackHTTP.respond(connection, response)
          return
        }
        let answer = await cancellingWhenPeerDisconnects {
          // `ping` never joins the actor: see `ControlBoard`.
          if command == "ping" {
            return ControlCommandAnswer(status: 200, data: await self.pingAnswer(input))
          }
          do {
            return ControlCommandAnswer(status: 200, data: try await self.handle(command, input))
          } catch {
            return ControlCommandAnswer(
              status: 400, data: JSONValue.object(["error": .string("\(error)")]))
          }
        }
        status = answer.status
        out = answer.data
      }
      var body = Data()
      do {
        body = try out.encoded()
      } catch {
        body = Data("{\"error\":\"answer could not be encoded\"}".utf8)
      }
      let response = LoopbackResponse(
        status: status, contentType: "application/json", body: body)
      try LoopbackHTTP.respond(connection, response)
    } catch {
      connection.close()
    }
  }

  /// Ends the daemon once it has held no workspace and answered nothing for
  /// a while: one with nothing mounted serves no one, and a daemon left
  /// running holds its executable, which an update then cannot replace.
  /// The next command that needs one starts it again.
  private func exitWhenIdle() {
    let idleSeconds: UInt64 = 60
    Task.detached { [self] in
      while true {
        do {
          try await Task.sleep(nanoseconds: 5_000_000_000)
        } catch {
          return
        }
        let idle = await self.idleTime()
        let empty = await self.liveIsEmptyForIdleExit()
        if idle >= idleSeconds && empty {
          if DaemonInfo.load()?.pid == UInt32(ProcessInfo.processInfo.processIdentifier) {
            do {
              try FileManager.default.removeItem(at: DaemonInfo.path())
            } catch {
              // Already gone; the next starter rewrites it.
            }
          }
          FileHandle.standardError.write(Data(
            "cairnd: no workspaces for \(idleSeconds)s, exiting\n".utf8))
          Foundation.exit(0)
        }
      }
    }
  }

  /// Queue every live workspace whose upkeep is not already waiting or
  /// running, and make sure the bounded worker pool is draining the queue.
  /// A workspace that never finishes keeps only its worker: it is not
  /// enqueued again, while the other workers continue through every other
  /// workspace and through later rounds.
  package func scheduleWorkspaceUpkeep() {
    guard !stopping else { return }
    for mount in live {
      let id = mount.workspaceId
      guard !upkeepQueued.contains(id), !upkeepInFlight.contains(id) else { continue }
      upkeepQueued.insert(id)
      upkeepQueue.append(mount)
    }
    // Two is the floor even on a one-core machine: the pool exists so one
    // wedged workspace cannot be the reason no other workspace is checked.
    let parallelism = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount))
    while upkeepWorkers < parallelism, !upkeepQueue.isEmpty {
      upkeepWorkers += 1
      Task.detached { [self] in
        await self.runWorkspaceUpkeepWorker()
      }
    }
  }

  /// Takes the next queued workspace for one worker. The queue is FIFO:
  /// later rounds append behind work already waiting, so an early quick
  /// workspace cannot starve workspaces behind a permanent hang. A queued
  /// object that is no longer the live workspace for its id is dropped:
  /// unmounting or converting it must not be followed minutes later by a
  /// scan the old object had only been waiting to start.
  private func nextWorkspaceUpkeep() -> Workspace? {
    while !stopping, !upkeepQueue.isEmpty {
      let mount = upkeepQueue.removeFirst()
      upkeepQueued.remove(mount.workspaceId)
      guard liveWorkspace(id: mount.workspaceId) === mount else { continue }
      upkeepInFlight.insert(mount.workspaceId)
      return mount
    }
    if stopping {
      upkeepQueue.removeAll()
      upkeepQueued.removeAll()
    }
    upkeepWorkers -= 1
    return nil
  }

  private func finishWorkspaceUpkeep(_ id: String) {
    upkeepInFlight.remove(id)
  }

  /// One upkeep worker. It exits when the queue is empty; the next timer
  /// round starts it again. Finishing workspaces are removed from
  /// `upkeepInFlight` only after their check really returns, so overlapping
  /// rounds never pile duplicate scans or syncs onto one workspace.
  private func runWorkspaceUpkeepWorker() async {
    while let mount = nextWorkspaceUpkeep() {
      if let note = await workspaceUpkeep(mount) {
        FileHandle.standardError.write(Data("cairnd: \(note)\n".utf8))
      }
      finishWorkspaceUpkeep(mount.workspaceId)
    }
  }

  /// Every few minutes, each workspace is checked against main: synced
  /// when that is clean, its would-be conflicts recorded otherwise (see
  /// `Workspace.keepCurrent`). `CAIRN_BACKGROUND_SYNC_SECONDS` sets the
  /// period; 0 turns it off.
  private func keepWorkspacesCurrent() {
    let configured = ProcessInfo.processInfo.environment["CAIRN_BACKGROUND_SYNC_SECONDS"]
      .flatMap { UInt64($0) }
    let period = configured ?? 300
    guard period > 0 else { return }
    Task.detached { [self] in
      while true {
        do {
          try await Task.sleep(nanoseconds: period * 1_000_000_000)
        } catch {
          return
        }
        await self.scheduleWorkspaceUpkeep()
      }
    }
  }

  /// Every five seconds, each workspace on the Cairn file system whose own
  /// volume is gone (its extension restarted, or was replaced by an update)
  /// is mounted again, so its folder is never left empty or hidden by a
  /// stale foreign mount. The check reads the kernel's mount table only; it
  /// never touches a volume.
  private func keepFileSystemsMounted() {
    #if os(macOS)
      Task.detached { [self] in
        while true {
          do {
            try await Task.sleep(for: .seconds(5))
          } catch {
            return
          }
          await self.remountMissingVolumes()
        }
      }
    #endif
  }

  /// Retries File Provider migration and domain cleanup while either has
  /// work left. Restore does the first pass; if a collision is fixed hours
  /// later, or the provider service recovers after its recorded backoff, the
  /// daemon finishes the migration it already started rather than waiting for
  /// a restart. The loop ends once no workspace and no cleanup record mention
  /// the provider — no recurring scan of machine state after the migration is
  /// over.
  private func keepFileProviderMigrationMoving() {
    let retryDelay = Duration.seconds(300)
    Task.detached { [self] in
      while true {
        do {
          try await Task.sleep(for: .seconds(5))
        } catch {
          return
        }
        if await self.stopping {
          return
        }
        if await !self.restoring {
          let remaining = await self.leaveFileProvider()
          guard remaining else { return }
          do {
            try await Task.sleep(for: retryDelay)
          } catch {
            return
          }
        }
      }
    }
  }

  #if os(macOS)
    private func remountMissingVolumes() async {
      let mounts = kernelMountTable()
      for workspace in live where await !workspace.isRetired {
        let state = await workspace.state()
        guard state.projection == .fskit else { continue }
        if let mounted = mountEntry(in: mounts, at: state.rootURL), let files = state.filesURL,
          isCairnMount(type: mounted.type, source: mounted.source, backing: files)
        {
          continue
        }
        do {
          _ = try await FSKitProjection(store: store).connect(workspace: workspace)
          FileHandle.standardError.write(Data("cairnd: mounted \(state.root) again\n".utf8))
        } catch {
          noteFailure("mount \(state.root) again", error)
        }
      }
    }
  #endif

  /// Immediately and then every ten minutes, keep the followed credential
  /// ahead of its expiry. Requests do the same before use, but a daemon whose
  /// workspaces are idle for weeks still has to rotate in time; waiting for
  /// the first request after expiry would make the refresh credential itself
  /// useless. The check is one config `stat` unless rotation is due.
  private func keepCredentialsCurrent() {
    let api = self.api
    Task.detached {
      let tenMinutes = Duration.seconds(600)
      while true {
        if let client = api as? ClientApi {
          await client.maintainCredentials()
        }
        do {
          try await Task.sleep(for: tenMinutes)
        } catch {
          return
        }
      }
    }
  }

  /// A minute after the start and then every ten minutes, the machine
  /// cache is held to its budget (`MachineCache.maintain`): least recently
  /// used content goes through the eviction index, stale snapshot lists,
  /// records of gone workspaces and dead downloads go, and the daemon's log
  /// is rotated. Each run costs what it removes. `CAIRN_CACHE_TRIM_SECONDS`
  /// sets the period; 0 turns it off.
  private func trimCacheRegularly() {
    let configured = ProcessInfo.processInfo.environment["CAIRN_CACHE_TRIM_SECONDS"]
      .flatMap { UInt64($0) }
    let period = configured ?? 600
    guard period > 0 else { return }
    let store = self.store
    Task.detached { [self] in
      var wait: UInt64 = min(60, period)
      while true {
        do {
          try await Task.sleep(nanoseconds: wait * 1_000_000_000)
        } catch {
          return
        }
        wait = period
        Control.rotateDaemonLog(home: store.home, reopenOutput: true)
        let policy = CachePolicy.load(from: store)
        let cache = MachineCache(store: store, policy: policy)
        let outcome = cache.maintain(workspaces: store.loadWorkspaces())
        // Then generated output, idlest workspace first, while the volume is
        // short of its free-space target; then workspaces idle past the
        // prune age with nothing unpushed.
        let toFree = policy.outputBytesToFree(
          available: availableSpace(at: store.home), capacity: volumeCapacity(at: store.home))
        let output = await self.freeOutput(bytesToFree: toFree, minimumIdle: policy.outputMinimumIdle)
        if output.freed > 0 {
          FileHandle.standardError.write(Data(
            "cairnd: removed \(formatByteSize(output.freed)) of build output in \(output.folders.count) folder(s), least recently used workspace first\n".utf8))
        }
        // A prune checks each idle workspace with a full status scan: once a day.
        let prunes = await self.pruneIsDue() ? await self.prune(idle: policy.pruneIdle, dryRun: false) : []
        for result in prunes {
          FileHandle.standardError.write(Data(
            (result.pruned
              ? "cairnd: pruned \(result.root) (idle, nothing unpushed; freed \(formatByteSize(result.freed))); `cairn mount \(result.repo) \(result.root)` brings it back\n"
              : "cairnd: kept idle \(result.root): \(result.reason ?? "")\n").utf8))
        }
        if outcome.freedBytes > 0 || outcome.rebuiltIndex {
          FileHandle.standardError.write(Data(
            "cairnd: cache maintenance freed \(formatByteSize(outcome.freedBytes)) (budget \(formatByteSize(outcome.budget)), held \(formatByteSize(outcome.cachedBefore))): \(outcome.eviction.removed) evicted after reading \(outcome.eviction.linesRead) journal lines, \(outcome.removedSnapshots) snapshot lists, \(outcome.removedStrayFiles) stray files\n".utf8))
        }
        for failure in outcome.eviction.failures.prefix(5) {
          FileHandle.standardError.write(Data("cairnd: cache maintenance: \(failure)\n".utf8))
        }
      }
    }
  }

  // MARK: - generated output and idle workspaces

  /// What removing generated output did.
  public struct OutputRemoval: Sendable {
    public var freed: UInt64 = 0
    /// Folder paths (under each workspace root) removed, or that would be.
    public var folders: [(root: String, path: String, bytes: UInt64)] = []
    /// Folders left because the base has them now.
    public var kept: [(root: String, path: String)] = []

    var json: JSONValue {
      .object([
        "freed": .number(Double(freed)),
        "folders": .array(folders.map { folder in
          .object([
            "root": .string(folder.root), "path": .string(folder.path),
            "bytes": .number(Double(folder.bytes)),
          ])
        }),
        "kept": .array(kept.map { .object(["root": .string($0.root), "path": .string($0.path)]) }),
      ])
    }
  }

  /// Removes generated output, the least recently used workspace first,
  /// until `bytesToFree` are freed (all of it when nil). A workspace used
  /// within `minimumIdle` keeps its output. Victims come from each
  /// workspace's `<id>.outputs` record, so choosing them reads no tree; the
  /// only walk is the removal. Each folder is removed through the
  /// workspace's own folder, after its base is asked once more that it
  /// tracks nothing there: tracked files and edits are never touched.
  func freeOutput(bytesToFree: UInt64?, minimumIdle: TimeInterval, dryRun: Bool = false) async
    -> OutputRemoval
  {
    var removal = OutputRemoval()
    if bytesToFree == 0 { return removal }
    let activity = WorkspaceActivity(store: store)
    var states: [WorkspaceState] = []
    var mounts: [String: Workspace] = [:]
    for mount in live {
      let state = await mount.state()
      if state.pruned == nil {
        states.append(state)
        mounts[state.id] = mount
      }
    }
    let order = await Self.treeWorkExecutor.run { [states] in
      outputEvictionOrder(states, activity: activity, minimumIdle: minimumIdle)
    }
    workspaces: for candidate in order {
      guard let mount = liveWorkspace(id: candidate.id), mount === mounts[candidate.id] else { continue }
      var remaining = candidate.folders
      for folder in candidate.folders {
        if let bytesToFree, removal.freed >= bytesToFree { break workspaces }
        if await mount.baseHas(folder) {
          removal.kept.append((candidate.root, folder))
          continue
        }
        let full = URL(fileURLWithPath: candidate.root, isDirectory: true)
          .appendingPathComponent(folder, isDirectory: true)
        let bytes: UInt64
        if dryRun {
          bytes = await treeBytesOffExecutor(full)
        } else {
          bytes = await removeTreeOffExecutor(full)
        }
        removal.freed += bytes
        removal.folders.append((candidate.root, folder, bytes))
        remaining.removeAll { $0 == folder }
      }
      if !dryRun {
        var outputs = activity.outputs(id: candidate.id)
        outputs.folders = remaining
        activity.record(outputs, id: candidate.id)
      }
    }
    return removal
  }

  private var lastAutomaticPrune: Date?

  /// Whether the daemon's own daily prune is due, marking it done if so.
  private func pruneIsDue() -> Bool {
    if let last = lastAutomaticPrune, Date().timeIntervalSince(last) < 24 * 60 * 60 { return false }
    lastAutomaticPrune = Date()
    return true
  }

  /// What pruning did with one idle workspace.
  public struct PruneResult: Sendable {
    public var root: String
    public var repo: String
    public var pruned: Bool
    /// Why it was kept, when it was.
    public var reason: String?
    public var freed: UInt64

    var json: JSONValue {
      .object([
        "root": .string(root), "repo": .string(repo), "pruned": .bool(pruned),
        "reason": reason.map(JSONValue.string) ?? .null, "freed": .number(Double(freed)),
      ])
    }
  }

  /// Prunes every workspace unused for `idle` seconds that holds nothing
  /// unpushed: no change, no sync waiting on conflicts, no ignored local
  /// file. Its folder (with its build output) is removed and its record
  /// kept, so `cairn mount` with the same folder brings it back at once. A
  /// workspace with unpushed work stays, with the reason reported.
  func prune(idle: TimeInterval, dryRun: Bool) async -> [PruneResult] {
    guard idle > 0 else { return [] }
    let activity = WorkspaceActivity(store: store)
    var results: [PruneResult] = []
    for mount in live {
      let state = await mount.state()
      guard Date().timeIntervalSince(activity.lastUse(of: state)) >= idle else { continue }
      var result = PruneResult(
        root: state.root, repo: state.repo, pruned: false, reason: nil, freed: 0)
      if let reason = await unpushedWork(mount, state: state) {
        result.reason = reason
        results.append(result)
        continue
      }
      if dryRun {
        result.pruned = true
        results.append(result)
        continue
      }
      do {
        result.freed = try await pruneWorkspace(mount, state: state)
        result.pruned = true
      } catch {
        result.reason = "could not prune: \(error)"
      }
      results.append(result)
    }
    return results
  }

  /// Why `mount` cannot be pruned, or nil when nothing in it is unpushed.
  private func unpushedWork(_ mount: Workspace, state: WorkspaceState) async -> String? {
    if state.merge != nil { return "a sync is waiting on conflicts" }
    let status: Status
    do {
      status = try await mount.status()
    } catch {
      return "its status could not be read: \(error)"
    }
    if !status.changes.isEmpty {
      return "\(status.changes.count) unpushed change(s), first \(status.changes[0].path)"
    }
    // The status scan just recorded what is ignored and local.
    let outputs = WorkspaceActivity(store: store).outputs(id: state.id)
    if outputs.holdsLocalData {
      return "ignored local data nothing makes again (\(outputs.ignoredFolders.count) folder(s), \(outputs.ignoredFileCount) file(s)), first \(outputs.localData.first ?? "?")"
    }
    return nil
  }

  /// Unmounts `mount`, removes its folder and every rebuildable record, and
  /// marks its record pruned. Answers the bytes freed.
  private func pruneWorkspace(_ mount: Workspace, state: WorkspaceState) async throws -> UInt64 {
    await mount.retire()
    let root = state.requestedRootURL ?? state.rootURL
    if !state.full {
      connections.removeValue(forKey: state.id)
      do {
        try await platform(for: state.projection).unregister(
          root: root, id: state.id, files: state.filesURL)
      } catch {
        await mount.reinstate()
        throw error
      }
    }
    var freed = await removeTreeOffExecutor(root)
    removeProjectionSidecars(of: state.filesRootURL)
    freed += store.removeDerivedState(id: state.id, includingLock: true)
    freed += WorkspaceActivity(store: store).forget(id: state.id)
    var record = state
    record.pruned = UInt64(Date().timeIntervalSince1970)
    record.root = root.path(percentEncoded: false)
    record.requestedRoot = nil
    record.files = nil
    record.populated = []
    record.fetched = []
    try await saveRegistration(record)
    removeLive(mount)
    return freed
  }

  private nonisolated func idleTime() -> UInt64 {
    board.idleSeconds(at: Control.nowSecs())
  }

  func liveIsEmptyForIdleExit() -> Bool {
    live.isEmpty && !restoring
  }
}

/// `status` as the JSON object `serde_json::to_value(Status)` produces —
/// same field names, nulls kept.
private func statusObject(_ status: Status) -> JSONValue {
  .object([
    "repo": .string(status.repo),
    "root": .string(status.root),
    "projection": .string(status.projection.rawValue),
    "mounted": status.mounted.map(JSONValue.bool) ?? .null,
    "prefix": .string(status.prefix),
    "base": .number(Double(status.base)),
    "main": status.main.map { .number(Double($0)) } ?? .null,
    "changeset": status.changeset.map { .number(Double($0)) } ?? .null,
    "parent": status.parent.map { .number(Double($0)) } ?? .null,
    "task": status.task.map { .number(Double($0)) } ?? .null,
    "populated": .number(Double(status.populated)),
    "full": .bool(status.full),
    "downloading": .number(Double(status.downloading)),
    "changes": .array(status.changes.map(changeObject)),
    "ignored": .array(status.ignored.map { .string($0) }),
    "conflicts": .array(status.conflicts.map(conflictObject)),
    "merging_from": status.mergingFrom.map { .number(Double($0)) } ?? .null,
    "warnings": .array(status.warnings.map { .string($0) }),
  ])
}

/// A `Change` as `{ "kind": "modified"|"added"|"deleted", "path": …,
/// "blob": … }` — serde's tagged-lowercase form (deleted carries no blob).
private func changeObject(_ change: Change) -> JSONValue {
  switch change {
  case .modified(let path, let blob):
    return .object(["kind": .string("modified"), "path": .string(path), "blob": .string(blob)])
  case .added(let path, let blob):
    return .object(["kind": .string("added"), "path": .string(path), "blob": .string(blob)])
  case .deleted(let path):
    return .object(["kind": .string("deleted"), "path": .string(path)])
  }
}

/// A `ConflictEntry` as its serde shape (kind snake_case, Option fields as
/// explicit nulls).
private func conflictObject(_ conflict: ConflictEntry) -> JSONValue {
  .object([
    "path": .string(conflict.path),
    "kind": .string(conflict.kind.rawValue),
    "code": .string(conflict.code),
    "label": .string(conflict.label),
    "base": conflict.base.map { .string($0) } ?? .null,
    "ours": conflict.ours.map { .string($0) } ?? .null,
    "theirs": conflict.theirs.map { .string($0) } ?? .null,
    "movedTo": conflict.movedTo.map { .array($0.map { .string($0) }) } ?? .null,
    "remains": conflict.remains.map { .string($0) } ?? .null,
    "sideFiles": conflict.sideFiles.map { .array($0.map { .string($0) }) } ?? .null,
  ])
}
