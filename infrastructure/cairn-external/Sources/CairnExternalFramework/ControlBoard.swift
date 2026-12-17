import CairnAPIExternalFramework
import Foundation

/// What the daemon's control plane must answer without joining the daemon
/// actor: liveness, restore progress and sync phases.
///
/// The actor serializes registrations, connects and workspace lookups. A
/// restore can keep it busy for minutes on a machine with dozens of large
/// workspaces, and a `ping` that queued behind that work looked like a dead
/// daemon to every command line, which then killed it mid-restore
/// (2026-12-16). The actor writes here as its state changes; `ping` and the
/// request bookkeeping read here, so they answer whatever the actor is doing.
final class ControlBoard: @unchecked Sendable {
  /// A snapshot of the board, as `ping` reports it.
  struct Snapshot: Sendable, Equatable {
    var liveWorkspaces: Int
    var stopping: Bool
    var restoring: Bool
    var loadingRegistry: Bool
    var restoreTotal: Int
    var restoreDone: Int
  }

  private let lock = NSLock()
  private var snapshotValue = Snapshot(
    liveWorkspaces: 0, stopping: false, restoring: false, loadingRegistry: false,
    restoreTotal: 0, restoreDone: 0)
  private var syncPhases: [String: String] = [:]
  private var lastRequest: UInt64

  init(now: UInt64) {
    lastRequest = now
  }

  var snapshot: Snapshot {
    lock.withLock { snapshotValue }
  }

  func update(_ change: (inout Snapshot) -> Void) {
    lock.withLock { change(&snapshotValue) }
  }

  func replaceSyncPhases(_ phases: [String: String]) {
    lock.withLock { syncPhases = phases }
  }

  func syncPhase(_ operation: String) -> String? {
    lock.withLock { syncPhases[operation] }
  }

  func noteRequest(at now: UInt64) {
    lock.withLock { lastRequest = now }
  }

  /// Seconds since the last request, at `now`.
  func idleSeconds(at now: UInt64) -> UInt64 {
    lock.withLock { now > lastRequest ? now - lastRequest : 0 }
  }
}

/// The daemon's proof of life for command lines that cannot get an answer:
/// `daemon.heartbeat`, rewritten every few seconds once the daemon has
/// answered its own `ping`. A command line whose `ping` timed out reads it
/// before deciding anything; a fresh heartbeat means the daemon is alive and
/// busy, and only a daemon whose heartbeat stopped can be replaced.
public struct DaemonHeartbeat: Codable, Sendable, Equatable {
  /// The daemon process that wrote it.
  public var pid: UInt32
  /// Whether it is still loading and reconnecting the workspaces mounted
  /// before. A restoring daemon is never replaced: its replacement would
  /// start the same restore over.
  public var restoring: Bool
  /// Workspaces reconnected so far and in all, while restoring.
  public var restoreDone: Int
  public var restoreTotal: Int

  public init(pid: UInt32, restoring: Bool, restoreDone: Int = 0, restoreTotal: Int = 0) {
    self.pid = pid
    self.restoring = restoring
    self.restoreDone = restoreDone
    self.restoreTotal = restoreTotal
  }

  /// `<home>/daemon.heartbeat`.
  public static func path(home: URL = ClientConfig.home()) -> URL {
    home.appendingPathComponent("daemon.heartbeat")
  }

  /// The heartbeat and how many seconds ago it was written, or nil when
  /// there is none or it does not decode.
  public static func load(home: URL = ClientConfig.home()) -> (DaemonHeartbeat, age: Double)? {
    let url = path(home: home)
    let store = LocalStore(home: home)
    guard let beat = store.load(DaemonHeartbeat.self, from: url),
      let modified = Control.modificationTime(url.path(percentEncoded: false))
    else { return nil }
    return (beat, max(0, Date().timeIntervalSince1970 - modified))
  }

  /// Writes it whole (aside, then renamed over).
  public func save(home: URL = ClientConfig.home()) throws {
    try LocalStore(home: home).save(self, to: Self.path(home: home))
  }
}

/// Whether `path` exists, asked on a dispatch thread and bounded by
/// `limit`; nil when the file system did not answer in time. A stat of a
/// volume whose server stopped answering can wait in the kernel for as long
/// as that server is gone, and that wait must hold neither the daemon actor
/// nor a thread of Swift's small cooperative pool.
func pathExists(_ path: String, within limit: Duration) async -> Bool? {
  do {
    return try await withinBoundedWait(limit, timeout: ClientError("\(path) did not answer")) {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: FileManager.default.fileExists(atPath: path))
        }
      }
    }
  } catch {
    return nil
  }
}
