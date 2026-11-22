import TarwinABI
import TarwinSyscall

/// Kernel boundary for the current-thread control calls. The implementation
/// owns the run queue and the thread control block; the provider only
/// validates the wire shape. Sleeping returns false when the sleep is
/// cancelled by a thread kill rather than woken by its deadline.
public protocol ThreadControlContext {
  mutating func yieldNow()
  mutating func sleep(until deadline: UInt64) -> Bool
  func tlsBase() -> UInt64
  mutating func setTlsBase(_ base: UInt64)
}

/// Thread.yield, Thread.sleep, Thread.tlsBase and Thread.setTlsBase act on
/// the calling thread itself, so they take no handle and need no table. The
/// architectural thread pointer is a raw register value: LibTessera and the
/// runtime own what it points at, so the kernel neither validates nor
/// interprets it.
public struct ThreadControlCalls<C: ThreadControlContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.threadYield, TarwinCall.threadTlsBase: return 0
    case TarwinCall.threadSleep, TarwinCall.threadSetTlsBase: return 1
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.threadYield:
      guard words.isEmpty else { return Self.error(1) }
      context.yieldNow()
      return CallResult()
    case TarwinCall.threadSleep:
      guard words.count == 1 else { return Self.error(1) }
      guard unsafe context.sleep(until: words[0]) else { return Self.error(26) }
      return CallResult()
    case TarwinCall.threadTlsBase:
      guard words.isEmpty else { return Self.error(1) }
      return CallResult(first: context.tlsBase())
    case TarwinCall.threadSetTlsBase:
      guard words.count == 1 else { return Self.error(1) }
      unsafe context.setTlsBase(words[0])
      return CallResult()
    default:
      return Self.error(10)
    }
  }
}
