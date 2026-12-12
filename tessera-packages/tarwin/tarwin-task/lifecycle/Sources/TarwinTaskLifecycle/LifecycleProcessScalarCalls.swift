import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// `Process.current` at the lifecycle boundary. The canonical scalar contract
/// proves zero-width input before the scheduler's current-process context is
/// consulted; handle installation and current-process state remain with that
/// context.
public struct LifecycleProcessCurrentCalls<C: CurrentProcessContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.processCurrent
      ? UInt32(ProcessLifecycleScalarContract.zeroArgumentCount) : nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment is total before the current-process owner is
  // entered; no user address is formed here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.processCurrent else { return Self.error(10) }
    guard case .valid(.current) = unsafe ProcessLifecycleScalarContract.assessCurrent(words: words)
    else { return Self.error(1) }
    guard let result = context.withCaller({ $0.currentHandle(tree: $1) }) else {
      return Self.error(23)
    }
    switch result {
    case .installed(let name): return CallResult(first: name)
    case .accessDenied: return Self.error(4)
    case .invalidHandle: return Self.error(23)
    case .limit: return Self.error(33)
    }
  }
}

/// `Process.exit` at the lifecycle boundary. The exact signed scalar code is
/// interpreted once by the canonical contract and then forwarded as terminal
/// process evidence; the process owner remains responsible for first-claimant
/// termination and the nonreturning execution edge.
public struct LifecycleProcessExitCalls<C: ExitingProcessContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.processExit
      ? UInt32(ProcessLifecycleScalarContract.oneArgumentCount) : nil
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment is total before the exiting caller's job or
  // task locks are taken. The code's bit pattern is preserved exactly.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.processExit else { return Self.error(10) }
    guard case .valid(.exit(let code)) = unsafe ProcessLifecycleScalarContract.assessExit(words: words)
    else { return Self.error(1) }
    let cause = TaskExit(.exited, code: code)
    let stopping = context.withExitingCaller { process, tree, stop in
      process.exit != nil || process.requestExit(cause, tree: tree, stop: stop)
    }
    return stopping == true ? CallResult() : Self.error(23)
  }
}

/// Manage-authorized process control at the lifecycle boundary. Kill,
/// suspend and resume share one exact one-word scalar shape whose handle is
/// opaque until the object owner proves type and Manage rights.
public struct LifecycleProcessControlCalls<C: ProcessControlContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.processKill, TarwinCall.processSuspend, TarwinCall.processResume:
      UInt32(ProcessLifecycleScalarContract.oneArgumentCount)
    default:
      nil
    }
  }

  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment is total before handle-table, job or task
  // authority is consulted. The assessed operation is the only interpretation
  // of the input words used by this invocation.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let scalar: ProcessLifecycleScalarOperation
    switch number {
    case TarwinCall.processKill:
      guard case .valid(let operation) = unsafe ProcessLifecycleScalarContract.assessKill(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.processSuspend:
      guard case .valid(let operation) = unsafe ProcessLifecycleScalarContract.assessSuspend(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.processResume:
      guard case .valid(let operation) = unsafe ProcessLifecycleScalarContract.assessResume(words: words)
      else { return Self.error(1) }
      scalar = operation
    default:
      return Self.error(10)
    }

    let handle: UInt64
    switch scalar {
    case .kill(let process), .suspend(let process), .resume(let process):
      handle = process
    case .current, .exit(_), .start(_):
      return Self.error(10)
    }

    let lookup = context.withProcess(named: handle, need: TarwinRights.manage) {
      process, tree, stop in
      switch scalar {
      case .kill(_):
        if process.exit == nil {
          return process.requestExit(TaskExit(.killed, code: 0), tree: tree, stop: stop)
        }
        return true
      case .suspend(_):
        return process.setSuspended(true)
      case .resume(_):
        return process.setSuspended(false)
      case .current, .exit(_), .start(_):
        return false
      }
    }
    switch lookup {
    case .value(let ok): return ok ? CallResult() : Self.error(23)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    }
  }
}
