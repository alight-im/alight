import TarwinABI
import TarwinSyscall

public protocol DebugCallContext {
  /// Trap only when a debugger is attached; production images make this a no-op.
  mutating func breakIntoDebugger()
  func debuggerAttached() -> Bool
}

public struct DebugCalls<C: DebugCallContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.debugBreak, TarwinCall.debugIsAttached: 0
    default: nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard argumentCount(for: number) != nil else {
      return CallResult(status: syscallStatus(10, 1))
    }
    guard words.isEmpty else { return CallResult(status: syscallStatus(1, 1)) }
    if number == TarwinCall.debugBreak {
      context.breakIntoDebugger()
      return CallResult()
    }
    return CallResult(first: context.debuggerAttached() ? 1 : 0)
  }
}
