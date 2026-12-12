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

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it. Scalar realtime
  // input never leaves the kernel argument window before the canonical
  // contract validates it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let operation: ThreadOperation
    switch number {
    case TarwinCall.threadSetQos:
      guard words.count == 2, let qos = unsafe UInt32(exactly: words[1]), qos <= 5 else {
        return Self.error(1)
      }
      operation = .setQos(qos)
    case TarwinCall.threadSetRealtime:
      guard words.count == 4 else { return Self.error(1) }
      let period = unsafe words[1]
      let computation = unsafe words[2]
      let constraint = unsafe words[3]
      guard case .valid(let policy) = ThreadRealtimeContract.assess(
        period: period, computation: computation, constraint: constraint)
      else { return Self.error(1) }
      operation = .setRealtime(
        period: policy.period, computation: policy.computation, constraint: policy.constraint)
    case TarwinCall.threadKill:
      guard words.count == 1 else { return Self.error(1) }
      operation = .kill
    default:
      return Self.error(10)
    }
    return unsafe Self.map(
      context.applyThread(named: words[0], need: TarwinRights.manage, operation: operation))
  }
}
