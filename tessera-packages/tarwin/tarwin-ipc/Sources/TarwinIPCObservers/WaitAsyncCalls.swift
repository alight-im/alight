import TarwinABI
import TarwinObject
import TarwinSyscall

/// What `Object.waitAsync` needs from its kernel composition: locked access
/// to the calling process's handle table and the selected object's observer
/// list together, with the kernel's monotonic clock. The composition
/// supplies identity and time; user operands never name either.
public protocol SignalCaller {
  associatedtype Ports: SignalPorts
  /// Use the current task's identity and locked table, the selected object's
  /// locked observer list, and the kernel monotonic clock, not user operands.
  mutating func withObservers(
    source: UInt64,
    _ body: (UInt64, borrowing HandleTable, inout SignalObservers, inout Ports, UInt64) ->
      SignalArmResult
  ) -> SignalArmResult
}

/// The system-call provider of asynchronous `Object.wait` (Tarwin §9.6).
/// The mask must be nonzero and the mode byte one the wire defines before
/// any observer list is locked; a wait that is taken on completes exactly
/// once on the destination port, and exhausting observer storage or the
/// port's completion reservations refuses the call with `OutOfMemory`.
public struct WaitAsyncCalls<C: SignalCaller>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for n: UInt64) -> UInt32? { n == TarwinCall.objectWaitAsync ? 5 : nil }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.objectWaitAsync else {
      return CallResult(status: syscallStatus(10, 1))
    }
    guard words.count == 5, let mask = unsafe UInt32(exactly: words[1]), mask != 0,
      let raw = unsafe UInt8(exactly: words[2]), let mode = SignalWaitMode(rawValue: raw)
    else { return CallResult(status: syscallStatus(1, 1)) }
    let result = unsafe context.withObservers(source: words[0]) { process, table, observers, ports, now in
      unsafe observers.arm(
        process: process, source: words[0], mask: mask, mode: mode,
        destination: words[3], key: words[4], table: table, at: now, ports: &ports)
    }
    let code: UInt32
    switch result {
    case .armed: return CallResult()
    case .invalidArgument: code = 1
    case .invalidHandle: code = 2
    case .wrongType: code = 3
    case .denied: code = 4
    // A system call arms under locks it may wait for, so it is never busy.
    // Fixed observer-list and completion-reservation storage is kernel memory.
    case .limit, .busy: code = 30
    }
    return CallResult(status: syscallStatus(code, 1))
  }
}
