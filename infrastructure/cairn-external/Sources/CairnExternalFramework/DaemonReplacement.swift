//! When a command line may replace a daemon that does not answer `ping`.
//!
//! Many agents run `cairn` at once. Under load a daemon can miss one
//! five-second ping while it is perfectly alive, and every command that
//! missed it used to kill it and start another, which lost the restore in
//! progress and made the next command miss its ping too (2026-12-16). Now a
//! command waits with backoff, believes the daemon's heartbeat, never
//! replaces a daemon that is restoring, and writes every replacement into
//! `daemon.log` with the command that did it.

import CairnAPIExternalFramework
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

extension Control {
  /// What a command line does about a daemon whose `ping` failed.
  public enum UnresponsiveDaemonDecision: Equatable, Sendable {
    /// Keep waiting for it to answer.
    case wait
    /// Its process is gone: start a new one, there is nothing to stop.
    case gone
    /// It stopped beating long enough ago to be wedged: replace it.
    case replace(String)
    /// Stop waiting and fail this command, leaving the daemon running.
    case giveUp(String)
  }

  /// How long without a heartbeat before a daemon that does not answer is
  /// taken for wedged. The daemon writes one every couple of seconds.
  static let heartbeatStaleAfter: Double = 30
  /// How long a command waits, retrying `ping`, before it may replace a
  /// daemon at all.
  static let unresponsiveMinimumWait: Double = 60
  /// How long a command waits for a busy (beating or restoring) daemon
  /// before it fails instead.
  static let unresponsiveWaitBudget: Double = 300
  /// A restoring heartbeat older than this no longer protects the daemon.
  static let restoringHeartbeatLimit: Double = 600

  /// Decides what to do about daemon process `pid` after its `ping` failed
  /// for `waited` seconds: `processAlive` is whether that pid still runs the
  /// daemon executable, `heartbeat` the newest `daemon.heartbeat` and its age.
  public static func unresponsiveDaemonDecision(
    pid: UInt32, processAlive: Bool,
    heartbeat: (beat: DaemonHeartbeat, age: Double)?, waited: Double
  ) -> UnresponsiveDaemonDecision {
    guard processAlive else { return .gone }
    let own = heartbeat.flatMap { $0.beat.pid == pid ? $0 : nil }
    if let own, own.beat.restoring, own.age < restoringHeartbeatLimit {
      if waited >= unresponsiveWaitBudget {
        let progress = own.beat.restoreTotal > 0
          ? " (\(own.beat.restoreDone) of \(own.beat.restoreTotal) workspaces reconnected)" : ""
        return .giveUp(
          "the workspace daemon (process \(pid)) is still reconnecting workspaces\(progress) "
            + "and did not answer; try again shortly")
      }
      return .wait
    }
    if let own, own.age < heartbeatStaleAfter {
      if waited >= unresponsiveWaitBudget {
        return .giveUp(
          "the workspace daemon (process \(pid)) is alive but too busy to answer; try again shortly")
      }
      return .wait
    }
    if waited < unresponsiveMinimumWait {
      return .wait
    }
    let silence = own.map { "no heartbeat for \(Int($0.age))s" } ?? "no heartbeat"
    return .replace("\(silence) and no answer to ping for \(Int(waited))s")
  }

  /// Retries `ping` with backoff until the daemon answers (true) or the
  /// decision says to replace it or that it is gone (false). Throws when a
  /// busy daemon outlasts the wait budget: the command fails, the daemon
  /// keeps running.
  static func waitOutUnresponsiveDaemon(
    _ info: DaemonInfo, home: URL = ClientConfig.home()
  ) async throws -> Bool {
    let started = ContinuousClock.now
    var delay: Double = 0.5
    while true {
      if await alive(info) { return true }
      let elapsed = ContinuousClock.now - started
      let waited = Double(elapsed.components.seconds)
        + Double(elapsed.components.attoseconds) / 1e18
      let processAlive: Bool
      if let path = info.binary ?? siblingDaemon()?.path {
        processAlive = processIsDaemon(pid: info.pid, expectedPath: path)
      } else {
        processAlive = kill(pid_t(info.pid), 0) == 0
      }
      let heartbeat = DaemonHeartbeat.load(home: home).map { (beat: $0.0, age: $0.age) }
      switch unresponsiveDaemonDecision(
        pid: info.pid, processAlive: processAlive, heartbeat: heartbeat, waited: waited)
      {
      case .wait:
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        delay = min(delay * 2, 10)
      case .gone:
        return false
      case .replace(let reason):
        noteDaemonReplacement(
          "replacing unresponsive daemon process \(info.pid): \(reason)", home: home)
        return false
      case .giveUp(let reason):
        throw ClientError(reason)
      }
    }
  }

  /// Appends a line to `daemon.log` saying which command replaced or
  /// stopped the daemon and why. A replacement used to be visible only on
  /// the stderr of whichever agent did it, so nobody could tell why the
  /// daemon kept restarting.
  static func noteDaemonReplacement(_ what: String, home: URL = ClientConfig.home()) {
    let caller = CommandLine.arguments.joined(separator: " ")
    let line = "cairn (process \(ProcessInfo.processInfo.processIdentifier): \(caller)): \(what)\n"
    let path = home.appendingPathComponent("daemon.log").path(percentEncoded: false)
    let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    let bytes = Array(line.utf8)
    _ = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
  }
}
