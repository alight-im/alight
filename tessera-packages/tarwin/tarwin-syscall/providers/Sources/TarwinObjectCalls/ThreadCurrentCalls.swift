import TarwinABI
import TarwinObject
import TarwinSyscall

public protocol CurrentThreadContext {
  /// Select the scheduler's current process and nonzero thread identity, and
  /// hold the job, process and table writer locks for the call.
  mutating func withCaller<R>(
    _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
  ) -> R?
}

public struct ThreadCurrentCalls<C: CurrentThreadContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadCurrent ? 0 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadCurrent else {
      return CallResult(status: syscallStatus(10, 1))
    }
    guard words.isEmpty else { return CallResult(status: syscallStatus(1, 1)) }
    guard let result = context.withCaller({ $0.currentThreadHandle($2, tree: $1) }) else {
      return CallResult(status: syscallStatus(23, 1))
    }
    switch result {
    case .installed(let name): return CallResult(first: name)
    case .accessDenied: return CallResult(status: syscallStatus(4, 1))
    case .invalidHandle: return CallResult(status: syscallStatus(23, 1))
    case .limit: return CallResult(status: syscallStatus(33, 1))
    }
  }
}
