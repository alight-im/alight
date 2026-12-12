import TarwinABI
import TarwinSyscall

/// Outcome of an asynchronous power operation. The boundary validates the
/// destination port and the entitlement atomically with registration;
/// limit covers wake-lock table, wake-alarm table and port capacity alike.
public enum PowerOutcome: Equatable {
  case ok(UInt64)
  /// The reason faulted for a caller that passed the authority and port
  /// checks.
  case invalidArgument
  case notEntitled
  case invalidHandle
  case wrongType
  case accessDenied
  case limit
}

/// Kernel boundary for the power calls. The implementation owns the shared
/// power page, the wake-lock objects and the wake alarms; the providers only
/// validate the wire shape and move bytes.
public protocol PowerCallContext {
  var userRange: Range<UInt64> { get }
  /// Copy through the fault-recoverable unprivileged user accessor.
  mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool
  /// Fill exactly 64 bytes with the current shared-page power snapshot.
  mutating func copyPowerInfo(into: UnsafeMutableRawBufferPointer)
  /// Register a wake-lock acquisition; the completion delivers the handle.
  /// The implementation validates the port and the entitlement first, then
  /// copies the reason out of user memory itself: authority precedes any
  /// user-memory access, and a faulting reason is InvalidArgument only for a
  /// caller otherwise entitled to make the call.
  mutating func acquireWakeLock(
    kind: UInt32, reason: Range<UInt64>, timeout: UInt64, port: UInt64, key: UInt64
  ) -> PowerOutcome
  /// Register a wake alarm; the completion is the wake itself.
  mutating func scheduleWake(deadline: UInt64, tolerance: UInt64, port: UInt64, key: UInt64)
    -> PowerOutcome
}

public struct PowerCalls<C: PowerCallContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.powerRead: return 1
    case TarwinCall.wakeLockAcquire: return 6
    case TarwinCall.powerScheduleWake: return 4
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func map(_ outcome: PowerOutcome) -> CallResult {
    switch outcome {
    case .ok(let first): return CallResult(first: first)
    case .invalidArgument: return error(1)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .limit: return error(33)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard argumentCount(for: number) != nil else { return Self.error(10) }
    guard words.count == Int(argumentCount(for: number)!) else { return Self.error(1) }
    switch number {
    case TarwinCall.powerRead:
      let address = unsafe words[0]
      guard userBufferInRange(
        address, 64, context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      var storage = InlineArray<64, UInt8>(repeating: 0)
      let copied = withUnsafeMutableBytes(of: &storage) { raw -> Bool in
        unsafe context.copyPowerInfo(into: raw)
        return unsafe context.writeBytes(to: address, from: UnsafeRawBufferPointer(raw))
      }
      guard copied else { return Self.error(1) }
      return CallResult()
    case TarwinCall.wakeLockAcquire:
      guard let kind = unsafe UInt32(exactly: words[0]), kind <= 3 else { return Self.error(1) }
      // The audit reason is bounded like a log subsystem field: 64 bytes.
      guard unsafe words[2] <= 64 else { return Self.error(8) }
      guard unsafe userBufferInRange(
        words[1], words[2], context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      return unsafe Self.map(
        context.acquireWakeLock(
          kind: kind, reason: words[1]..<(words[1] + words[2]),
          timeout: words[3], port: words[4], key: words[5]))
    case TarwinCall.powerScheduleWake:
      return unsafe Self.map(
        context.scheduleWake(deadline: words[0], tolerance: words[1], port: words[2], key: words[3]))
    default:
      preconditionFailure("arity table and dispatch disagree")
    }
  }
}
