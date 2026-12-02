import Foundation
import Testing

#if os(Linux)
  import Glibc
#else
  import Darwin
#endif

@testable import ProcessControl

private func shellPath() throws -> String {
  try #require(executableInSearchPath("sh", path: ProcessInfo.processInfo.environment["PATH"] ?? ""))
}

private func logHandle(_ url: URL) throws -> FileHandle {
  #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
  return try #require(try? FileHandle(forWritingTo: url))
}

@Test func controlledProcessCapturesOutputAndExitStatus() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let logURL = root.appendingPathComponent("child.log")
  let log = try logHandle(logURL)
  let run = runControlledProcess(
    executable: try shellPath(),
    arguments: ["-c", "printf controlled-output; exit 7"],
    environment: [:],
    nullInput: FileHandle.nullDevice,
    output: log,
    timeout: 5)
  try? log.close()
  #expect(run.termination == .exit(7))
  #expect(!run.expired)
  #expect(try String(contentsOf: logURL, encoding: .utf8) == "controlled-output")
}

// A controlled early stop is not a timeout: the emulator adapter uses it
// after the guest writes a complete transcript, and the process-group cleanup
// discipline must be the same as for an expired deadline.
@Test func stopWhenTerminatesTheGroupWithoutMarkingATimeout() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let readyURL = root.appendingPathComponent("ready")
  let pidURL = root.appendingPathComponent("pid")
  let logURL = root.appendingPathComponent("child.log")
  let log = try logHandle(logURL)
  let shell = try shellPath()
  let command = "printf '%s' $$ > " + pidURL.path + "; : > " + readyURL.path
    + "; (sleep 30) & wait"
  let run = runControlledProcess(
    executable: shell,
    arguments: ["-c", command],
    environment: [:],
    nullInput: FileHandle.nullDevice,
    output: log,
    timeout: 5,
    terminationGrace: 0.1,
    stopWhen: { FileManager.default.fileExists(atPath: readyURL.path) })
  try? log.close()
  #expect(!run.expired)
  if case .signaled = run.termination {} else {
    Issue.record("expected the stopped shell to terminate by signal, got \(run.termination)")
  }
  let pidText = try String(contentsOf: pidURL, encoding: .utf8)
  let pid = try #require(pid_t(pidText))
  #expect(kill(-pid, 0) != 0)
}

// A timeout is a group termination, not only termination of the direct shell:
// the background sleeper below must not escape and continue consuming the
// shared machine after the harness has reaped the shell.
@Test func timeoutTerminatesTheWholeProcessGroup() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let pidURL = root.appendingPathComponent("pid")
  let logURL = root.appendingPathComponent("child.log")
  let log = try logHandle(logURL)
  let shell = try shellPath()
  let command = "printf '%s' $$ > " + pidURL.path + "; (sleep 30) & wait"
  let run = runControlledProcess(
    executable: shell,
    arguments: ["-c", command],
    environment: [:],
    nullInput: FileHandle.nullDevice,
    output: log,
    timeout: 0.1,
    terminationGrace: 0.1)
  try? log.close()
  #expect(run.expired)
  if case .signaled = run.termination {} else {
    Issue.record("expected the timed-out shell to terminate by signal, got \(run.termination)")
  }
  let pidText = try String(contentsOf: pidURL, encoding: .utf8)
  let pid = try #require(pid_t(pidText))
  #expect(kill(-pid, 0) != 0)
}

// Regression coverage for the harder timeout shape: the direct shell exits
// when SIGTERM arrives, while a descendant in the same process group ignores
// SIGTERM. Reaping the shell must not end cleanup; the runner still owes the
// group its SIGKILL at the end of the grace period.
@Test func timeoutKillsGroupMembersThatOutliveTheDirectChild() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let pidURL = root.appendingPathComponent("pid")
  let logURL = root.appendingPathComponent("child.log")
  let log = try logHandle(logURL)
  let shell = try shellPath()
  let command =
    "printf '%s' $$ > " + pidURL.path
    + "; (trap '' TERM; while :; do sleep 1; done) & wait"
  let run = runControlledProcess(
    executable: shell,
    arguments: ["-c", command],
    environment: [:],
    nullInput: FileHandle.nullDevice,
    output: log,
    timeout: 0.1,
    terminationGrace: 0.1)
  try? log.close()
  #expect(run.expired)

  let pidText = try String(contentsOf: pidURL, encoding: .utf8)
  let pid = try #require(pid_t(pidText))
  var groupExists = kill(-pid, 0) == 0
  for _ in 0..<100 where groupExists {
    Thread.sleep(forTimeInterval: 0.01)
    groupExists = kill(-pid, 0) == 0
  }
  #expect(!groupExists)
}
