import TarwinABI
import TarwinObject
import TarwinSyscall

/// Semantic result of resolving and arming one asynchronous object wait.
/// `armed` also covers a level-triggered Once wait whose first completion was
/// posted synchronously while it was being armed: the operation is complete
/// from the caller's perspective either way, and the syscall result is only
/// the submission result.
public enum ObjectWaitAsyncOutcome {
  case armed
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case outOfMemory
}

/// Kernel composition boundary for Object.waitAsync. The implementation must
/// resolve the source with Wait and the destination port with Write in the
/// caller's handle table, validate the mask against the source type, pin or
/// reserve the exact port object, and arm the object-resident observer as one
/// serialized operation. A partial arm must be rolled back by the context;
/// once `.armed` is returned, object destruction, port cancellation and
/// handle close follow the normal in-flight-operation cancellation paths.
public protocol ObjectWaitAsyncContext {
  mutating func armObjectWait(
    source: UInt64, signals: UInt32, mode: SignalWaitMode,
    port: UInt64, key: UInt64
  ) -> ObjectWaitAsyncOutcome
}

/// Object.waitAsync(handle, signals, options, port, key). Although the call
/// is marked asynchronous in LibTessera's index, arming is itself a bounded
/// synchronous operation; readiness is the completion later posted to `port`.
public struct ObjectWaitAsyncCalls<C: ObjectWaitAsyncContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.objectWaitAsync ? 5 : nil
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.objectWaitAsync else { return Self.error(10) }
    guard words.count == 5 else { return Self.error(1) }
    guard let signals = unsafe UInt32(exactly: words[1]), signals != 0,
      let option = unsafe UInt8(exactly: words[2]), let mode = SignalWaitMode(rawValue: option)
    else { return Self.error(1) }
    switch unsafe context.armObjectWait(
      source: words[0], signals: signals, mode: mode, port: words[3], key: words[4])
    {
    case .armed: return CallResult()
    case .invalidArgument: return Self.error(1)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    case .outOfMemory: return Self.error(30)
    }
  }
}
