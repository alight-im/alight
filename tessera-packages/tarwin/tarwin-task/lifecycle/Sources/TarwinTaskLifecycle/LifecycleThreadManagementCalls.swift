import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// Tarwin §11.6 thread-management input validation at the lifecycle boundary.
/// QoS has the same closed zero-through-five public domain as LibTessera, and
/// realtime input is validated by the task owner's canonical realtime
/// contract before it becomes a semantic operation. In particular zero
/// computation is malformed kernel input even when it satisfies the weaker
/// ordering inequalities; it is not a realtime reservation and must never be
/// admitted to a context as one.
public struct LifecycleThreadManagementCalls<C: ThreadManagementContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.threadSetQos: 2
    case TarwinCall.threadSetRealtime: 4
    case TarwinCall.threadKill: 1
    default: nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func map(_ lookup: ThreadApplyLookup) -> CallResult {
    switch lookup {
    case .applied(.ok): return CallResult()
    case .applied(.denied): return error(4)
    case .applied(.notEntitled): return error(5)
    case .applied(.badState): return error(23)
    case .applied(.unsupported): return error(10)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    }
  }

  // Invariant: `words` is the dispatcher's checked argument buffer. The
  // canonical scalar contract proves exact width and field order before any
  // word becomes thread evidence, so malformed input cannot consume object
  // authority merely to discover scalar geometry.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let scalar: ThreadManagementScalarOperation
    switch number {
    case TarwinCall.threadSetQos:
      guard case .valid(let operation) = unsafe ThreadManagementScalarContract.assessSetQos(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.threadSetRealtime:
      guard case .valid(let operation) = unsafe ThreadManagementScalarContract.assessSetRealtime(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.threadKill:
      guard case .valid(let operation) = unsafe ThreadManagementScalarContract.assessKill(words: words)
      else { return Self.error(1) }
      scalar = operation
    default:
      return Self.error(10)
    }

    let thread: UInt64
    let operation: ThreadOperation
    switch scalar {
    case .setQos(let handle, let qos):
      thread = handle
      operation = .setQos(qos)
    case .setRealtime(let handle, let policy):
      thread = handle
      operation = .setRealtime(
        period: policy.period, computation: policy.computation, constraint: policy.constraint)
    case .kill(let handle):
      thread = handle
      operation = .kill
    }
    return unsafe Self.map(
      context.applyThread(named: thread, need: TarwinRights.manage, operation: operation))
  }
}
