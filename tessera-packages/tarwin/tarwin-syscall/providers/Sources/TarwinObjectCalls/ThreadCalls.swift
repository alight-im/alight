import TarwinABI
import TarwinObject
import TarwinSyscall

public protocol ThreadObjectContext {
  /// Resolve under the caller's table read epoch, requiring exact thread type
  /// and the complete rights mask. Pin the object across body.
  mutating func withThread<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R>
}

public struct ThreadCalls<C: ThreadObjectContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadId ? 1 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. An object header comes from
  // a pinned handle, a held grant or a fresh mint and is alive for the whole
  // use.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadId else { return Self.error(10) }
    guard words.count == 1 else { return Self.error(1) }
    switch unsafe context.withThread(named: words[0], need: 0, { unsafe $0.pointee.koid }) {
    case .value(let id): return CallResult(first: id)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    }
  }
}
