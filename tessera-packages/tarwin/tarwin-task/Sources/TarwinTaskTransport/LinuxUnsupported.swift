#if !os(macOS)
#if os(Linux)
import Glibc
#else
import Foundation
#endif
import TarwinTaskProtocol

// Mach is the production task-transport primitive and exists only on macOS.
// These compatibility types let portable packages typecheck the same public
// surface on Linux. Every operation fails closed with `.unsupported`; there
// is no fake task execution and no silent emulation of kernel authority.
public typealias mach_port_t = UInt32
public typealias mach_msg_timeout_t = UInt32
public typealias mach_msg_return_t = Int32
public typealias kern_return_t = Int32

public let KERN_SUCCESS: kern_return_t = 0
public let KERN_INVALID_ADDRESS: kern_return_t = 1
public let KERN_PROTECTION_FAILURE: kern_return_t = 2
public let KERN_INVALID_ARGUMENT: kern_return_t = 4
public let KERN_FAILURE: kern_return_t = 5
public let KERN_RESOURCE_SHORTAGE: kern_return_t = 6
public let KERN_NOT_SUPPORTED: kern_return_t = 46
public let KERN_RETURN_MAX: kern_return_t = 0x4000

public enum TaskTransportError: Error, Equatable {
  case mach(mach_msg_return_t)
  case spawn(Int32)
  case childWait(Int32)
  case childExited(Int32)
  case invalidMessage
  case unsupported
}

public struct TaskHostPorts: Sendable {
  public let commandReceive: mach_port_t
  public let gateSend: mach_port_t
}

struct KernelTaskPorts: Sendable {
  let commandSend: mach_port_t
  let gateReceive: mach_port_t
  let taskControl: mach_port_t
}

public enum TaskCheckIn {
  public static let messageID: Int32 = 0x5457_0100
  public static let byteCount = 8

  public static func send(
    bootstrap: mach_port_t, timeout: mach_msg_timeout_t = 5_000
  ) -> Result<TaskHostPorts, TaskTransportError> {
    .failure(.unsupported)
  }

  static func receive(
    bootstrap: mach_port_t, pid: pid_t, timeout: mach_msg_timeout_t
  ) -> Result<KernelTaskPorts, TaskTransportError> {
    .failure(.unsupported)
  }
}

public final class SpawnedTask: Sendable {
  public let pid: pid_t
  public let commandSend: mach_port_t
  public let gateReceive: mach_port_t

  init(pid: pid_t, ports: KernelTaskPorts) {
    self.pid = pid
    commandSend = ports.commandSend
    gateReceive = ports.gateReceive
  }

  public func suspendForTermination() -> Result<Void, TaskTransportError> {
    .failure(.unsupported)
  }

  public func terminateUnresponsive() -> Result<Void, TaskTransportError> {
    .failure(.unsupported)
  }

  public func requestTermination() -> Result<Void, TaskTransportError> {
    .failure(.unsupported)
  }

  public func reapIfExited() -> Result<Bool, TaskTransportError> {
    .failure(.unsupported)
  }

  public func command(
    _ command: TaskCommand, memoryEntry: mach_port_t = 0, timeout: mach_msg_timeout_t = 5_000
  ) -> Result<TaskCommandReply, TaskTransportError> {
    .failure(.unsupported)
  }

  public func threadIdentity(
    id: UInt64, timeout: mach_msg_timeout_t = 5_000
  ) -> Result<UInt64, TaskTransportError> {
    .failure(.unsupported)
  }

  public func threadCpuTime(kernelThreadID: UInt64) -> Result<UInt64, TaskTransportError> {
    .failure(.unsupported)
  }
}

public enum TaskSpawner {
  public static func spawn(
    executable: String, exceptionPort: mach_port_t = 0, timeout: mach_msg_timeout_t = 5_000
  ) throws -> SpawnedTask {
    throw TaskTransportError.unsupported
  }
}

public enum TaskCommandTransport {
  public static func call(
    _ command: TaskCommand, on port: mach_port_t, memoryEntry: mach_port_t = 0,
    timeout: mach_msg_timeout_t = 5_000
  ) -> Result<TaskCommandReply, TaskTransportError> {
    .failure(.unsupported)
  }

  public static func serveOne(
    on port: mach_port_t, timeout: mach_msg_timeout_t? = nil,
    _ handle: (TaskCommand, mach_port_t) -> kern_return_t
  ) -> Result<TaskCommand.Opcode, TaskTransportError> {
    .failure(.unsupported)
  }

  public static func serveOneReply(
    on port: mach_port_t, timeout: mach_msg_timeout_t? = nil,
    _ handle: (TaskCommand, mach_port_t) -> TaskCommandReply
  ) -> Result<TaskCommand.Opcode, TaskTransportError> {
    .failure(.unsupported)
  }
}

extension SpawnedTask {
  public func readMemory(
    address: UInt64, into buffer: UnsafeMutableRawBufferPointer, timeout: mach_msg_timeout_t = 5_000
  ) -> Result<Void, TaskTransportError> {
    .failure(.unsupported)
  }

  public func writeMemory(
    address: UInt64, data: UnsafeRawBufferPointer, timeout: mach_msg_timeout_t = 5_000
  ) -> Result<Void, TaskTransportError> {
    .failure(.unsupported)
  }
}
#endif
