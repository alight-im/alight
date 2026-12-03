import TarwinABI
import TarwinObject
import TarwinSyscall

/// One validated thread-management operation. Realtime parameters are wire
/// nanoseconds; the boundary owns their scheduler meaning.
public enum ThreadOperation: Equatable {
  case setQos(UInt32)
  case setRealtime(period: UInt64, computation: UInt64, constraint: UInt64)
  case kill
}

/// Semantic result of applying an operation under the task lock. Denied
/// covers a qos above the job cap and other policy refusals; notEntitled
/// covers Realtime without tessera.thread.realtime; badState covers a thread
/// that already terminated or never started; unsupported covers a valid
/// policy the host cannot apply without changing its parameters.
public enum ThreadApplyResult: Equatable {
  case ok
  case denied
  case notEntitled
  case badState
  case unsupported
}

public enum ThreadApplyLookup: Equatable {
  case applied(ThreadApplyResult)
  case invalidHandle
  case wrongType
  case accessDenied
}

/// Kernel boundary for Thread.setQos, Thread.setRealtime and Thread.kill.
/// The implementation resolves the handle in the caller's table requiring
/// the exact type and complete rights mask, then validates and applies the
/// operation against its thread registry atomically: the job tree caps qos,
/// the target process's entitlements gate Realtime, and a kill is flagged
/// for the next safe point without unwinding.
public protocol ThreadManagementContext {
  mutating func applyThread(named: UInt64, need: UInt64, operation: ThreadOperation)
    -> ThreadApplyLookup
}

public struct ThreadManagementCalls<C: ThreadManagementContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.threadSetQos: return 2
    case TarwinCall.threadSetRealtime: return 4
    case TarwinCall.threadKill: return 1
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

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

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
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
      let period = unsafe words[1], computation = unsafe words[2], constraint = unsafe words[3]
      guard period != 0, computation <= constraint, constraint <= period else {
        return Self.error(1)
      }
      operation = .setRealtime(period: period, computation: computation, constraint: constraint)
    case TarwinCall.threadKill:
      guard words.count == 1 else { return Self.error(1) }
      operation = .kill
    default:
      return Self.error(10)
    }
    return unsafe Self.map(context.applyThread(named: words[0], need: TarwinRights.manage, operation: operation))
  }
}
