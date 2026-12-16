import Foundation
import Testing

@testable import CairnExternalFramework

/// When a command line whose `ping` went unanswered may replace the daemon.
/// A busy daemon is never killed; only one that stopped beating is.
@Suite("daemon replacement")
struct DaemonReplacementTests {
  private let pid: UInt32 = 4242

  @Test func aDaemonWhoseProcessIsGoneIsStartedAgainWithoutWaiting() {
    #expect(
      Control.unresponsiveDaemonDecision(
        pid: pid, processAlive: false, heartbeat: nil, waited: 0) == .gone)
  }

  @Test func aRestoringDaemonIsNeverReplaced() {
    let beat = (beat: DaemonHeartbeat(pid: pid, restoring: true, restoreDone: 3, restoreTotal: 70),
      age: 1.0)
    #expect(
      Control.unresponsiveDaemonDecision(
        pid: pid, processAlive: true, heartbeat: beat,
        waited: Control.unresponsiveMinimumWait * 2) == .wait)
    // Past the command's patience it gives up; the daemon keeps running.
    let late = Control.unresponsiveDaemonDecision(
      pid: pid, processAlive: true, heartbeat: beat, waited: Control.unresponsiveWaitBudget)
    guard case .giveUp = late else {
      Issue.record("expected the command to give up, got \(late)")
      return
    }
  }

  @Test func aBeatingDaemonIsWaitedForNotReplaced() {
    let beat = (beat: DaemonHeartbeat(pid: pid, restoring: false), age: 1.0)
    #expect(
      Control.unresponsiveDaemonDecision(
        pid: pid, processAlive: true, heartbeat: beat,
        waited: Control.unresponsiveMinimumWait * 2) == .wait)
  }

  @Test func oneMissedPingNeverReplacesADaemon() {
    #expect(
      Control.unresponsiveDaemonDecision(
        pid: pid, processAlive: true, heartbeat: nil, waited: 5) == .wait)
  }

  @Test func aDaemonThatStoppedBeatingIsReplacedAfterTheWait() {
    let stale = (beat: DaemonHeartbeat(pid: pid, restoring: false),
      age: Control.heartbeatStaleAfter + 1)
    let decision = Control.unresponsiveDaemonDecision(
      pid: pid, processAlive: true, heartbeat: stale, waited: Control.unresponsiveMinimumWait)
    guard case .replace = decision else {
      Issue.record("expected a replacement, got \(decision)")
      return
    }
  }

  /// Another daemon's heartbeat (an older process that wrote last) proves
  /// nothing about this one.
  @Test func anotherProcessHeartbeatDoesNotProtectThisOne() {
    let foreign = (beat: DaemonHeartbeat(pid: pid + 1, restoring: true), age: 1.0)
    let decision = Control.unresponsiveDaemonDecision(
      pid: pid, processAlive: true, heartbeat: foreign, waited: Control.unresponsiveMinimumWait)
    guard case .replace = decision else {
      Issue.record("expected a replacement, got \(decision)")
      return
    }
  }

  /// A second install whose `cairnd` links to the app's names the app's
  /// file, the path that daemon reports for itself, so both installs agree
  /// which daemon is theirs.
  @Test func aLinkedDaemonIsNamedByTheFileItLinksTo() throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-installs-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let app = scratch.appendingPathComponent("App/MacOS", isDirectory: true)
    let local = scratch.appendingPathComponent("local/libexec", isDirectory: true)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    let appDaemon = app.appendingPathComponent("cairnd")
    try Data("daemon".utf8).write(to: appDaemon)
    try FileManager.default.createSymbolicLink(
      at: local.appendingPathComponent("cairnd"), withDestinationURL: appDaemon)

    let named = try Control.daemon(
      besideExecutable: local.appendingPathComponent("cairn").path(percentEncoded: false))
    let expected = try #require(realpath(appDaemon.path(percentEncoded: false), nil))
    defer { free(expected) }
    #expect(named.path(percentEncoded: false) == String(cString: expected))
    #expect(throws: ClientError.self) {
      _ = try Control.daemon(
        besideExecutable: scratch.appendingPathComponent("cairn").path(percentEncoded: false))
    }
  }

  @Test func theHeartbeatRoundTripsWithItsAge() throws {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-heartbeat-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let beat = DaemonHeartbeat(pid: pid, restoring: true, restoreDone: 1, restoreTotal: 2)
    try beat.save(home: home)
    let (loaded, age) = try #require(DaemonHeartbeat.load(home: home))
    #expect(loaded == beat)
    #expect(age < 60)
  }
}
