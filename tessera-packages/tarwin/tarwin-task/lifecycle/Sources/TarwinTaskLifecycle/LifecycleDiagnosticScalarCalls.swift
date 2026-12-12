import TarwinABI
import TarwinKernelCalls
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// `Crash.setReporter` at the lifecycle boundary. Canonical scalar validation
/// runs before channel, entitlement or process-registration ownership is
/// consulted; the registration outcome mapping remains the object owner's.
public struct LifecycleCrashReporterCalls<C: CrashReporterContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.crashSetReporter
      ? UInt32(LifecycleDiagnosticScalarContract.oneArgumentCount) : nil
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment is total before handle-table or entitlement
  // authority is consulted. The channel word is forwarded unchanged after
  // that proof.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.crashSetReporter else { return Self.error(10) }
    guard case .valid(.setCrashReporter(let channel)) = unsafe LifecycleDiagnosticScalarContract
      .assessSetCrashReporter(words: words)
    else { return Self.error(1) }
    switch context.registerCrashReporter(named: channel) {
    case .registered: return CallResult()
    case .accessDenied: return Self.error(4)
    case .notEntitled: return Self.error(5)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .badState: return Self.error(23)
    case .outOfMemory: return Self.error(30)
    }
  }
}

/// Debugger control at the lifecycle boundary. Canonical zero-width scalar
/// validation runs before debug-machine evidence is consulted; attachment
/// and break behavior remain with the machine owner.
public struct LifecycleDebugCalls<C: DebugCallContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.debugBreak, TarwinCall.debugIsAttached:
      UInt32(LifecycleDiagnosticScalarContract.zeroArgumentCount)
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

  // Invariant: scalar assessment is total before debugger attachment or trap
  // evidence is consulted; no user address is formed here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let scalar: LifecycleDiagnosticScalarOperation
    switch number {
    case TarwinCall.debugBreak:
      guard case .valid(let operation) = unsafe LifecycleDiagnosticScalarContract
        .assessDebugBreak(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.debugIsAttached:
      guard case .valid(let operation) = unsafe LifecycleDiagnosticScalarContract
        .assessDebugIsAttached(words: words)
      else { return Self.error(1) }
      scalar = operation
    default:
      return Self.error(10)
    }

    switch scalar {
    case .debugBreak:
      context.breakIntoDebugger()
      return CallResult()
    case .debugIsAttached:
      return CallResult(first: context.debuggerAttached() ? 1 : 0)
    case .setCrashReporter(_):
      return Self.error(10)
    }
  }
}
