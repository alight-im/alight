#if os(macOS)
import CHostDarwin
import Darwin
import Foundation

/// How one child process ended, decoded from its POSIX wait status.
public struct HostProcessExit: Sendable {
  /// The exact status word returned by `waitpid`.
  public let rawStatus: Int32

  /// The exit code when the process exited normally.
  public var exitCode: Int32? {
    rawStatus & 0x7f == 0 ? (rawStatus >> 8) & 0xff : nil
  }

  /// The terminating signal when the process died from one.
  public var terminatingSignal: Int32? {
    let signal = rawStatus & 0x7f
    return signal == 0 ? nil : signal
  }
}

/// Exclusive ownership of one spawned child process.
///
/// A launch follows the hosted task rule exactly: the child starts suspended
/// by default so its exit registration can be installed before user code runs,
/// receives an empty environment, and inherits neither file
/// descriptors nor the spawning worker's signal mask or ignored dispositions.
/// `reap` is event-driven: register the process with a `HostEventQueue`,
/// resume it, and reap after the exit edge arrives. Destroying an owner whose
/// child is still unreaped kills and reaps it, so a process cannot escape its
/// Tarwin owner or remain as a zombie.
public final class HostProcess: @unchecked Sendable {
  /// The child process number. It names this child only until `reap` returns
  /// its exit; Tarwin must not use it as a reusable host identity afterwards.
  public let processID: Int32
  private let lock = NSLock()
  private var reapedStatus: Int32?
  private var resumePending: Bool

  private init(processID: Int32, startSuspended: Bool) {
    self.processID = processID
    self.resumePending = startSuspended
  }

  /// Spawns an executable whose bootstrap special port is `bootstrapPort`.
  /// The bootstrap right is mandatory because omitting it would silently give
  /// the child this process's ambient bootstrap namespace.
  /// The right is borrowed only for the spawn; the kernel gives the child its
  /// own bootstrap send right, so the parent keeps exactly the ownership it
  /// already had. A receive or send-once right cannot name a bootstrap port.
  public static func spawn(
    executable: String, arguments: [String] = [],
    bootstrapPort: borrowing HostPort, startSuspended: Bool = true
  ) throws -> HostProcess {
    guard bootstrapPort.kind == .send else {
      throw HostError("process bootstrap port", code: KERN_INVALID_RIGHT)
    }
    return try spawn(
      executable: executable, arguments: arguments,
      bootstrapName: bootstrapPort.rawName, exception: nil, startSuspended: startSuspended)
  }

  /// The task-host exception set in the exact `HostExceptionPort` wire form:
  /// hardware faults with `EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES` and
  /// `ARM_THREAD_STATE64` state.
  public static var taskExceptionMask: exception_mask_t {
    exception_mask_t(EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_ARITHMETIC
      | EXC_MASK_BREAKPOINT | EXC_MASK_SOFTWARE | EXC_MASK_GUARD)
  }

  /// Spawns with the child's exception ports already installed. Installation
  /// is part of the spawn rather than a later command, so user code cannot
  /// fault in the window before the hosted kernel's handler exists. The
  /// exception right is borrowed only for the spawn; the kernel installs the
  /// child's own reference. It must be a send right naming the receive right
  /// whose service handles the child; a receive or send-once right is not a
  /// task exception handler.
  public static func spawn(
    executable: String, arguments: [String] = [],
    bootstrapPort: borrowing HostPort, exceptionPort: borrowing HostPort,
    exceptionMask: exception_mask_t? = nil, startSuspended: Bool = true
  ) throws -> HostProcess {
    guard bootstrapPort.kind == .send else {
      throw HostError("process bootstrap port", code: KERN_INVALID_RIGHT)
    }
    guard exceptionPort.kind == .send else {
      throw HostError("process exception port", code: KERN_INVALID_RIGHT)
    }
    let mask = exceptionMask ?? taskExceptionMask
    guard mask != 0 else { throw HostError("process exception mask", code: EINVAL) }
    return try spawn(
      executable: executable, arguments: arguments,
      bootstrapName: bootstrapPort.rawName,
      exception: (name: exceptionPort.rawName, mask: mask), startSuspended: startSuspended)
  }

  private static func spawn(
    executable: String, arguments: [String],
    bootstrapName: mach_port_t, exception: (name: mach_port_t, mask: exception_mask_t)?,
    startSuspended: Bool
  ) throws -> HostProcess {
    guard !executable.isEmpty, validCString(executable) else {
      throw HostError("process executable", code: EINVAL)
    }
    for argument in arguments where !validCString(argument) {
      throw HostError("process argument", code: EINVAL)
    }
    var attributes: posix_spawnattr_t?
    var status = posix_spawnattr_init(&attributes)
    guard status == 0 else { throw HostError("posix_spawnattr_init", code: status) }
    defer { posix_spawnattr_destroy(&attributes) }
    status = th_posix_spawnattr_set_task_launch(&attributes, startSuspended ? 1 : 0)
    guard status == 0 else { throw HostError("posix_spawn task launch attributes", code: status) }
    status = posix_spawnattr_setspecialport_np(&attributes, bootstrapName, TASK_BOOTSTRAP_PORT)
    guard status == 0 else { throw HostError("posix_spawn bootstrap port", code: status) }
    if let exception {
      status = posix_spawnattr_setexceptionports_np(
        &attributes, exception.mask, exception.name,
        EXCEPTION_DEFAULT | Int32(bitPattern: MACH_EXCEPTION_CODES), ARM_THREAD_STATE64)
      guard status == 0 else { throw HostError("posix_spawn exception ports", code: status) }
    }

    var allocated: [UnsafeMutablePointer<CChar>] = []
    defer { for string in allocated { free(string) } }
    func copy(_ string: String) throws -> UnsafeMutablePointer<CChar> {
      guard let copied = strdup(string) else { throw HostError("process string copy", code: errno) }
      allocated.append(copied)
      return copied
    }

    var child: pid_t = 0
    let spawnStatus: Int32
    do {
      let executableCString = try copy(executable)
      var argv: [UnsafeMutablePointer<CChar>?] = [executableCString]
      for argument in arguments { argv.append(try copy(argument)) }
      argv.append(nil)
      var envp: [UnsafeMutablePointer<CChar>?] = [nil]
      spawnStatus = posix_spawn(&child, executableCString, nil, &attributes, &argv, &envp)
    } catch {
      throw error
    }
    guard spawnStatus == 0 else { throw HostError("posix_spawn", code: spawnStatus) }
    return HostProcess(processID: child, startSuspended: startSuspended)
  }

  private static func validCString(_ string: String) -> Bool {
    !string.utf8.contains(0)
  }

  /// Installs this process's one-shot exit edge. Call before `resume` on a
  /// launch that started suspended; the event does not reap the child.
  public borrowing func registerExit(on queue: HostEventQueue) throws -> HostEventToken {
    try queue.registerProcessExit(processID)
  }

  /// Continues a process launched suspended. The first successful call is the
  /// edge; later calls are no-ops, so replay cannot signal a recycled process
  /// number after this owner has reaped its child.
  public borrowing func resume() throws {
    lock.lock()
    defer { lock.unlock() }
    guard resumePending else { return }
    guard kill(processID, SIGCONT) == 0 else {
      throw HostError("process resume", code: errno)
    }
    resumePending = false
  }

  /// Sends SIGKILL to an unreaped child. The exit itself remains observable
  /// through the registered edge and exact through `reap`.
  public borrowing func terminate() throws {
    lock.lock()
    defer { lock.unlock() }
    guard reapedStatus == nil else { return }
    guard kill(processID, SIGKILL) == 0 else {
      throw HostError("process terminate", code: errno)
    }
  }

  /// Reaps the child if it has already exited. Returns nil while it is still
  /// running, caches the exact status once, and refuses external reaping rather
  /// than treating a recycled process number as this child.
  @discardableResult
  public borrowing func reap() throws -> HostProcessExit? {
    lock.lock()
    defer { lock.unlock() }
    if let reapedStatus { return HostProcessExit(rawStatus: reapedStatus) }
    var status: Int32 = 0
    let result = waitpid(processID, &status, WNOHANG)
    if result == 0 { return nil }
    guard result == processID else {
      throw HostError("process reap", code: errno)
    }
    reapedStatus = status
    return HostProcessExit(rawStatus: status)
  }

  deinit {
    guard reapedStatus == nil else { return }
    _ = kill(processID, SIGKILL)
    var status: Int32 = 0
    while true {
      let result = waitpid(processID, &status, 0)
      if result == processID { break }
      if result != -1 || errno != EINTR { break }
    }
  }
}
#endif
