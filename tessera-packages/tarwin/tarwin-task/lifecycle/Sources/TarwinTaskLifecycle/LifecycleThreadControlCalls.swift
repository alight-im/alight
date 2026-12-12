import TarwinABI
import TarwinKernelCalls
import TarwinSyscall
import TarwinTaskCore

/// Current-thread control at the lifecycle boundary. The canonical scalar
/// contract owns exact argument width and replacement-control-block alignment
/// before the scheduler or machine thread-pointer edge is consumed. Sleeping,
/// yielding and register replacement semantics remain with the base context.
public struct LifecycleThreadControlCalls<C: ThreadControlContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.threadYield, TarwinCall.threadTlsBase: 0
    case TarwinCall.threadSleep, TarwinCall.threadSetTlsBase: 1
    default: nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` is the dispatcher's checked argument buffer. Scalar
  // assessment is total before scheduler or machine evidence is consumed;
  // no user address is ever formed here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let scalar: ThreadControlScalarOperation
    switch number {
    case TarwinCall.threadYield:
      guard case .valid(let operation) = unsafe ThreadControlScalarContract.assessYield(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.threadSleep:
      guard case .valid(let operation) = unsafe ThreadControlScalarContract.assessSleep(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.threadTlsBase:
      guard case .valid(let operation) = unsafe ThreadControlScalarContract.assessTlsBase(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.threadSetTlsBase:
      guard case .valid(let operation) = unsafe ThreadControlScalarContract.assessSetTlsBase(words: words)
      else { return Self.error(1) }
      scalar = operation
    default:
      return Self.error(10)
    }

    switch scalar {
    case .yield:
      context.yieldNow()
      return CallResult()
    case .sleep(let deadline):
      guard unsafe context.sleep(until: deadline) else { return Self.error(26) }
      return CallResult()
    case .tlsBase:
      return CallResult(first: context.tlsBase())
    case .setTlsBase(let base):
      guard unsafe context.replaceTlsBase(base) else { return Self.error(1) }
      return CallResult()
    }
  }
}
