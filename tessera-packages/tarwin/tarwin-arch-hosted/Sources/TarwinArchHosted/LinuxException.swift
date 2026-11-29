#if os(Linux)
import Foundation
import Glibc

/// The editable AArch64 user registers exposed by the hosted exception boundary.
public struct HostExceptionState: Sendable {
  public var pc: UInt64
  public var sp: UInt64
  public var x: [UInt64]
  /// Requires exactly x0 through x28; invalid resumed states terminate the faulting task.
  public init(pc: UInt64, sp: UInt64, x: [UInt64]) {
    self.pc = pc
    self.sp = sp
    self.x = x
  }
}

/// The port is borrowed only during the sink callback; threadID is the stable kernel identity.
public struct HostThreadIdentity: Sendable {
  public let port: UInt32
  public let threadID: UInt64
}

/// A decoded Mach exception with its two 64-bit codes and faulting register state.
public struct HostException: Sendable {
  /// Exception numbers match XNU's public EXC_* constants.
  public enum Kind: Int32, Sendable {
    case unknown = 0, badAccess = 1, badInstruction = 2, arithmetic = 3, software = 5
    case breakpoint = 6, guardViolation = 12
  }
  public let kind: Kind
  /// The original XNU exception number, including unrecognized numbers.
  public let rawKind: Int32
  public let code: UInt64
  public let subcode: UInt64
  public let faultAddress: UInt64
  public let state: HostExceptionState
  public let thread: HostThreadIdentity
  /// A Mach state/identity operation failure, or zero when decoding succeeded.
  public let handlingError: Int32
  public var pc: UInt64 { state.pc }
  public var sp: UInt64 { state.sp }
  public var x: [UInt64] { state.x }
}

/// A synchronous disposition applied before replying to the faulting thread.
public enum HostExceptionDisposition: Sendable {
  case resume(HostExceptionState)
  case terminate
}

/// Receives faults on the exception worker; termination kills the faulting task, not just its thread.
public protocol HostExceptionSink: Sendable {
  func handle(_ exception: HostException) -> HostExceptionDisposition
  /// Called before the host attempts to terminate the faulting task, even if decoding or resume fails.
  func taskWillTerminate(_ exception: HostException)
  /// Called after the host attempts to terminate the faulting task.
  func taskTerminationFinished(_ exception: HostException, status: Int32)
}

extension HostExceptionSink {
  public func taskWillTerminate(_ exception: HostException) {}
}

/// Linux has no Mach exception port. This service is intentionally inert:
/// Linux-hosted tests cannot spawn Mach task hosts, so there are no remote
/// task faults to receive. Installation or send-right creation fails closed.
public final class HostExceptionPort: Sendable {
  /// No receive right exists on Linux; zero is never a borrowed Mach name here.
  public var rawName: UInt32 { 0 }
  public init(sink: any HostExceptionSink) throws {}
  public func makeSend() throws -> HostPort {
    throw HostError("exception send right unsupported", code: ENOSYS)
  }
  public func install(task: UInt32) throws {
    throw HostError("task exception port unsupported", code: ENOSYS)
  }
  public func install(thread: UInt32) throws {
    throw HostError("thread exception port unsupported", code: ENOSYS)
  }
}
#endif
