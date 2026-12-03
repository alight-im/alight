import TarwinABI
import TarwinObject
import TarwinSyscall

public protocol ProcessControlContext {
  /// Resolve the user-supplied process handle under its table epoch, requiring
  /// exact process type and the complete rights mask. Hold the job and task
  /// locks across body; stop requests are queued without re-entering them.
  mutating func withProcess<R>(
    named: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> R
  ) -> ObjectLookup<R>
}

public struct ProcessControlCalls<C: ProcessControlContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.processKill, TarwinCall.processSuspend, TarwinCall.processResume: 1
    default: nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard argumentCount(for: number) != nil else { return Self.error(10) }
    guard words.count == 1 else { return Self.error(1) }
    let lookup = unsafe context.withProcess(named: words[0], need: TarwinRights.manage) {
      process, tree, stop in
      switch number {
      case TarwinCall.processKill:
        if process.exit == nil {
          return process.requestExit(TaskExit(.killed, code: 0), tree: tree, stop: stop)
        }
        return true
      case TarwinCall.processSuspend: return process.setSuspended(true)
      default: return process.setSuspended(false)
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
