import Foundation

#if os(Linux)
  import Glibc
#else
  import Darwin
#endif

public enum ControlledTermination: Equatable, Sendable {
  case exit(Int32)
  case signaled(Int32)
  case spawnFailed(Int32)
  case waitFailed(Int32)
}

public struct ControlledProcessRun: Equatable, Sendable {
  public let termination: ControlledTermination
  public let expired: Bool
  public let durationMilliseconds: Int

  public init(termination: ControlledTermination, expired: Bool, durationMilliseconds: Int) {
    self.termination = termination
    self.expired = expired
    self.durationMilliseconds = durationMilliseconds
  }
}

private final class SpawnCStringTable {
  var values: [UnsafeMutablePointer<CChar>] = []

  init(_ strings: [String]) {
    values = strings.map { strdup($0) }
  }

  var nullTerminated: [UnsafeMutablePointer<CChar>?] {
    values.map { $0 as UnsafeMutablePointer<CChar>? } + [nil]
  }

  deinit {
    for value in values { free(value) }
  }
}

// Runs one child in its own process group. Timeout termination must reach the
// whole group: the QEMU scripts deliberately keep their emulator as a child,
// and SwiftPM may have compiler or test grandchildren. Terminating only the
// direct child previously let that work escape onto shared build machines.
// The group is created with posix_spawn rather than a setsid helper so this
// stays portable across macOS and Linux and adds no executable dependency.
public func runControlledProcess(
  executable: String,
  arguments: [String],
  environment: [String: String],
  nullInput: FileHandle,
  output: FileHandle,
  timeout: TimeInterval,
  terminationGrace: TimeInterval = 2,
  stopWhen: (() -> Bool)? = nil
) -> ControlledProcessRun {
  let started = Date()
  #if os(Linux)
    var actions = posix_spawn_file_actions_t()
    var attributes = posix_spawnattr_t()
  #else
    // Darwin imports both as opaque pointer types whose uninitialized value
    // is nil; Glibc imports them as value types initialized empty.
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
  #endif
  posix_spawn_file_actions_init(&actions)
  posix_spawnattr_init(&attributes)
  defer {
    posix_spawn_file_actions_destroy(&actions)
    posix_spawnattr_destroy(&attributes)
  }
  posix_spawnattr_setpgroup(&attributes, 0)
  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
  posix_spawn_file_actions_adddup2(&actions, nullInput.fileDescriptor, STDIN_FILENO)
  posix_spawn_file_actions_adddup2(&actions, output.fileDescriptor, STDOUT_FILENO)
  posix_spawn_file_actions_adddup2(&actions, output.fileDescriptor, STDERR_FILENO)

  let command = SpawnCStringTable([executable] + arguments)
  let environmentTable = SpawnCStringTable(environment.map { $0.key + "=" + $0.value })
  var commandPointers = command.nullTerminated
  var environmentPointers = environmentTable.nullTerminated
  var pid = pid_t()
  let spawned = posix_spawn(&pid, executable, &actions, &attributes, &commandPointers, &environmentPointers)
  guard spawned == 0 else {
    return ControlledProcessRun(
      termination: .spawnFailed(spawned), expired: false,
      durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
  }

  let boundedTimeout = timeout > 0 ? timeout : 1
  let deadline = started.addingTimeInterval(boundedTimeout)
  let grace = terminationGrace >= 0 ? terminationGrace : 0
  var termination: ControlledTermination?
  var expired = false
  var stopRequested = false
  var terminateSent = false
  var killSent = false
  var killDeadline = Date.distantFuture

  while termination == nil {
    var status: Int32 = 0
    let waited = waitpid(pid, &status, WNOHANG)
    if waited == pid {
      if (status & 0x7f) == 0 {
        termination = .exit((status >> 8) & 0xff)
      } else {
        termination = .signaled(status & 0x7f)
      }
      break
    }
    if waited < 0, errno != EINTR {
      let waitError = errno
      termination = .waitFailed(waitError)
      break
    }

    let now = Date()
    if now >= deadline, !terminateSent {
      expired = true
      terminateSent = true
      if pid > 1 { kill(-pid, SIGTERM) }
      killDeadline = now.addingTimeInterval(grace)
    }
    if !terminateSent, stopWhen?() == true {
      // A controlled early stop (for example a completed emulator transcript)
      // is not a timeout. It still owes the whole process group the same
      // TERM/grace/KILL sequence so emulator or compiler descendants cannot
      // escape onto a shared build machine.
      stopRequested = true
      terminateSent = true
      if pid > 1 { kill(-pid, SIGTERM) }
      killDeadline = now.addingTimeInterval(grace)
    }
    if terminateSent, !killSent, now >= killDeadline {
      killSent = true
      if pid > 1 { kill(-pid, SIGKILL) }
    }
    Thread.sleep(forTimeInterval: 0.01)
  }

  // A direct child often exits promptly on SIGTERM while one of its group
  // members ignores that signal. Reaping the direct child must not end group
  // cleanup: keep the original grace deadline and SIGKILL every remaining
  // group member. `kill(-pid, 0)` is the membership probe; the direct child
  // has already been reaped, so any remaining member is a descendant that
  // would otherwise escape the timeout.
  if (expired || stopRequested), pid > 1, !killSent {
    while Date() < killDeadline {
      if !processGroupExists(pid) { break }
      Thread.sleep(forTimeInterval: 0.01)
    }
    if processGroupExists(pid) {
      kill(-pid, SIGKILL)
      killSent = true
    }
  }

  return ControlledProcessRun(
    termination: termination ?? .waitFailed(0), expired: expired,
    durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
}

private func processGroupExists(_ pid: pid_t) -> Bool {
  if kill(-pid, 0) == 0 { return true }
  return errno == EPERM
}

public func executableInSearchPath(_ name: String, path: String) -> String? {
  for directory in path.split(separator: ":", omittingEmptySubsequences: true) {
    let file = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
    if FileManager.default.isExecutableFile(atPath: file) { return file }
  }
  return nil
}
