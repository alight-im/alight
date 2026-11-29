#if os(macOS)
import Darwin
import Synchronization
import TarwinTaskProtocol

/// Owns the command, gate and task-control rights. Forced termination also
/// reaps the child; ordinary lifecycle remains with the caller. Callers must
/// use this object's reaping methods rather than independently calling waitpid.
public final class SpawnedTask: Sendable {
  private enum Lifecycle {
    case live, terminationRequested, reaped
  }

  public let pid: pid_t
  public let commandSend: mach_port_t
  public let gateReceive: mach_port_t
  private let taskControl: mach_port_t
  private let lifecycle = Mutex(Lifecycle.live)

  fileprivate init(pid: pid_t, ports: KernelTaskPorts) {
    self.pid = pid
    commandSend = ports.commandSend
    gateReceive = ports.gateReceive
    taskControl = ports.taskControl
  }

  deinit {
    TaskMachMessage.releaseSend(commandSend)
    TaskMachMessage.releaseReceive(gateReceive)
    TaskMachMessage.releaseSend(taskControl)
  }

  /// Freeze the task before final accounting and forced termination.
  /// The caller must serialize this operation with termination and must not
  /// resume the task after collecting the final samples.
  public func suspendForTermination() -> Result<Void, TaskTransportError> {
    let status = task_suspend(taskControl)
    return status == KERN_SUCCESS ? .success(()) : .failure(.mach(status))
  }

  /// Stop a task whose command outcome is indeterminate, using its capability
  /// rather than a PID that might have been recycled.
  public func terminateUnresponsive() -> Result<Void, TaskTransportError> {
    lifecycle.withLock { state in
      if state == .reaped { return .success(()) }
      if state == .live {
        if case .failure(let error) = terminateTask() { return .failure(error) }
        state = .terminationRequested
      }
      while true {
        let waited = waitpid(pid, nil, 0)
        if waited == pid || (waited == -1 && errno == ECHILD) {
          state = .reaped
          return .success(())
        }
        if waited == -1 && errno == EINTR { continue }
        return .failure(.childWait(errno))
      }
    }
  }

  /// Request task termination without waiting for the child to be reaped.
  /// The caller must subsequently observe exit and call `reapIfExited()`.
  public func requestTermination() -> Result<Void, TaskTransportError> {
    lifecycle.withLock { state in
      guard state == .live else { return .success(()) }
      if case .failure(let error) = terminateTask() { return .failure(error) }
      state = .terminationRequested
      return .success(())
    }
  }

  /// Reap the child if it has exited. Returns false if it is still running.
  /// Repeated calls after a successful reap return true without using the PID.
  public func reapIfExited() -> Result<Bool, TaskTransportError> {
    lifecycle.withLock { state in
      if state == .reaped { return .success(true) }
      while true {
        let waited = waitpid(pid, nil, WNOHANG)
        if waited == pid {
          state = .reaped
          return .success(true)
        }
        if waited == 0 { return .success(false) }
        if waited == -1 && errno == EINTR { continue }
        return .failure(.childWait(errno))
      }
    }
  }

  private func terminateTask() -> Result<Void, TaskTransportError> {
    let status = task_terminate(taskControl)
    guard status != KERN_SUCCESS else { return .success(()) }
    var rights: mach_port_type_t = 0
    let query = mach_port_type(mach_task_self_, taskControl, &rights)
    // MACH_PORT_TYPE_DEAD_NAME expands through a macro Swift cannot import.
    let deadNameType = mach_port_type_t(1) << (MACH_PORT_RIGHT_DEAD_NAME + 16)
    guard query == KERN_SUCCESS && rights & deadNameType != 0
    else { return .failure(.mach(status)) }
    return .success(())
  }

  public func command(
    _ command: TaskCommand, memoryEntry: mach_port_t = 0, timeout: mach_msg_timeout_t = 5_000
  ) -> Result<TaskCommandReply, TaskTransportError> {
    TaskCommandTransport.call(command, on: commandSend, memoryEntry: memoryEntry, timeout: timeout)
  }

  public func threadIdentity(
    id: UInt64, timeout: mach_msg_timeout_t = 5_000
  ) -> Result<UInt64, TaskTransportError> {
    command(.threadIdentity(id: id), timeout: timeout).flatMap { response in
      guard response.status == KERN_SUCCESS else { return .failure(.mach(response.status)) }
      guard let threadID = response.kernelThreadID else { return .failure(.invalidMessage) }
      return .success(threadID)
    }
  }

  /// Read actual CPU service for a thread identified by its XNU identity.
  /// The task-control capability, not a potentially recycled PID, supplies
  /// the thread ports. Returned service includes both user and system time.
  public func threadCpuTime(kernelThreadID: UInt64) -> Result<UInt64, TaskTransportError> {
    guard kernelThreadID != 0 else { return .failure(.mach(KERN_INVALID_ARGUMENT)) }
    var ports: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    let status = task_threads(taskControl, &ports, &count)
    guard status == KERN_SUCCESS else { return .failure(.mach(status)) }
    guard let ports else {
      return count == 0 ? .failure(.mach(KERN_NOT_FOUND)) : .failure(.invalidMessage)
    }

    var result: Result<UInt64, TaskTransportError> = .failure(.mach(KERN_NOT_FOUND))
    var identityFailure: TaskTransportError?
    for index in 0..<Int(count) {
      var identity = thread_identifier_info_data_t()
      let words = MemoryLayout<thread_identifier_info_data_t>.size / MemoryLayout<integer_t>.size
      var size = mach_msg_type_number_t(words)
      let read = withUnsafeMutablePointer(to: &identity) {
        $0.withMemoryRebound(to: integer_t.self, capacity: words) {
          thread_info(ports[index], thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &size)
        }
      }
      guard read == KERN_SUCCESS, size == words else {
        if identityFailure == nil {
          identityFailure = read == KERN_SUCCESS ? .invalidMessage : .mach(read)
        }
        continue
      }
      if identity.thread_id == kernelThreadID {
        result = Self.threadCpuTime(port: ports[index])
        break
      }
    }
    if case .failure(.mach(KERN_NOT_FOUND)) = result, let identityFailure {
      result = .failure(identityFailure)
    }

    var cleanup: kern_return_t = KERN_SUCCESS
    for index in 0..<Int(count) {
      let released = mach_port_deallocate(mach_task_self_, ports[index])
      if cleanup == KERN_SUCCESS && released != KERN_SUCCESS { cleanup = released }
    }
    let released = vm_deallocate(
      mach_task_self_, vm_address_t(bitPattern: ports),
      vm_size_t(count) * vm_size_t(MemoryLayout<thread_t>.stride))
    if cleanup == KERN_SUCCESS { cleanup = released }
    return cleanup == KERN_SUCCESS ? result : .failure(.mach(cleanup))
  }

  private static func threadCpuTime(port: thread_t) -> Result<UInt64, TaskTransportError> {
    var info = thread_basic_info_data_t()
    let words = MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size
    var size = mach_msg_type_number_t(words)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: words) {
        thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &size)
      }
    }
    guard status == KERN_SUCCESS else { return .failure(.mach(status)) }
    guard size == words, info.user_time.seconds >= 0, info.user_time.microseconds >= 0,
      info.user_time.microseconds < 1_000_000, info.system_time.seconds >= 0,
      info.system_time.microseconds >= 0, info.system_time.microseconds < 1_000_000
    else { return .failure(.invalidMessage) }
    let seconds = UInt64(info.user_time.seconds) + UInt64(info.system_time.seconds)
    let microseconds = UInt64(info.user_time.microseconds) + UInt64(info.system_time.microseconds)
    return .success(seconds * 1_000_000_000 + microseconds * 1_000)
  }
}

public enum TaskSpawner {
  public static func spawn(
    executable: String, exceptionPort: mach_port_t = 0, timeout: mach_msg_timeout_t = 5_000
  ) throws -> SpawnedTask {
    var bootstrap: mach_port_t = 0
    let result = TaskMachMessage.newReceive(&bootstrap)
    guard result == KERN_SUCCESS else { throw TaskTransportError.mach(result) }
    defer { TaskMachMessage.releaseReceive(bootstrap) }
    let makeSend = mach_port_insert_right(
      mach_task_self_, bootstrap, bootstrap, UInt32(MACH_MSG_TYPE_MAKE_SEND))
    guard makeSend == KERN_SUCCESS else { throw TaskTransportError.mach(makeSend) }
    defer { TaskMachMessage.releaseSend(bootstrap) }

    var attributes: posix_spawnattr_t?
    try check(posix_spawnattr_init(&attributes))
    defer { posix_spawnattr_destroy(&attributes) }
    try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))
    try check(posix_spawnattr_setspecialport_np(&attributes, bootstrap, TASK_BOOTSTRAP_PORT))
    if exceptionPort != 0 {
      let mask = exception_mask_t(EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_ARITHMETIC
        | EXC_MASK_BREAKPOINT | EXC_MASK_SOFTWARE | EXC_MASK_GUARD)
      try check(posix_spawnattr_setexceptionports_np(
        &attributes, mask, exceptionPort, EXCEPTION_DEFAULT | Int32(bitPattern: MACH_EXCEPTION_CODES),
        ARM_THREAD_STATE64))
    }

    var pid: pid_t = 0
    try executable.withCString { path in
      var argv: [UnsafeMutablePointer<CChar>?] = [UnsafeMutablePointer(mutating: path), nil]
      var envp: [UnsafeMutablePointer<CChar>?] = [nil]
      try check(posix_spawn(&pid, path, nil, &attributes, &argv, &envp))
    }

    switch TaskCheckIn.receive(bootstrap: bootstrap, pid: pid, timeout: timeout) {
    case .success(let ports):
      return SpawnedTask(pid: pid, ports: ports)
    case .failure(let error):
      var status: Int32 = 0
      let waited = waitpid(pid, &status, WNOHANG)
      if waited == pid { throw TaskTransportError.childExited(status) }
      kill(pid, SIGKILL)
      while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
      throw error
    }
  }

  private static func check(_ status: Int32) throws {
    if status != 0 { throw TaskTransportError.spawn(status) }
  }
}
#endif
