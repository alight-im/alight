import TarwinABI
import TarwinSyscall

/// A kernel clock source; nil denotes an unavailable clock, never zero time.
public protocol TimeCallClock {
  func read(clock: UInt32) -> UInt64?
}

/// Time.read delegates all five LibTessera clock selectors to its source.
public struct TimeCalls<C: TimeCallClock>: CallProvider {
  public let clock: C
  public init(clock: C) { self.clock = clock }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.timeRead ? 1 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }
  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.timeRead else { return CallResult(status: syscallStatus(10, 1)) }
    guard words.count == 1, let selector = unsafe UInt32(exactly: words[0]), selector <= 4 else {
      return CallResult(status: syscallStatus(1, 1))
    }
    guard let value = clock.read(clock: selector) else {
      return CallResult(status: syscallStatus(23, 1))
    }
    return CallResult(first: value)
  }
}

/// Realtime clock state for Time.realtimeDetails, mirroring the LibTessera
/// struct field for field.
public struct RealtimeDetailsState {
  public let monotonicOffset: Int64
  public let synchronised: Bool
  public let lastSet: UInt64
  public let errorBound: UInt64
  public init(monotonicOffset: Int64, synchronised: Bool, lastSet: UInt64, errorBound: UInt64) {
    self.monotonicOffset = monotonicOffset
    self.synchronised = synchronised
    self.lastSet = lastSet
    self.errorBound = errorBound
  }
}

/// Kernel boundary for Time.resolution and Time.realtimeDetails. A nil
/// resolution or state denotes an unavailable clock, never zero.
public protocol TimeDetailsSource {
  func resolution(clock: UInt32) -> UInt64?
  func realtimeDetails() -> RealtimeDetailsState?
  var userRange: Range<UInt64> { get }
  /// Copy through the fault-recoverable unprivileged user accessor.
  mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool
}

public struct TimeDetailsCalls<C: TimeDetailsSource>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.timeResolution: return 1
    case TarwinCall.timeRealtimeDetails: return 1
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.timeResolution:
      guard words.count == 1, let selector = unsafe UInt32(exactly: words[0]), selector <= 4 else {
        return Self.error(1)
      }
      guard let value = context.resolution(clock: selector) else { return Self.error(23) }
      return CallResult(first: value)
    case TarwinCall.timeRealtimeDetails:
      guard words.count == 1 else { return Self.error(1) }
      let address = unsafe words[0]
      guard userBufferInRange(
        address, 32, context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      guard let state = context.realtimeDetails() else { return Self.error(23) }
      var wire = InlineArray<32, UInt8>(repeating: 0)
      func put64(_ offset: Int, _ value: UInt64) {
        for i in 0..<8 { wire[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8)) }
      }
      put64(0, UInt64(bitPattern: state.monotonicOffset))
      wire[8] = state.synchronised ? 1 : 0
      put64(16, state.lastSet)
      put64(24, state.errorBound)
      let copied = withUnsafeBytes(of: &wire) { raw in
        unsafe context.writeBytes(to: address, from: raw)
      }
      guard copied else { return Self.error(1) }
      return CallResult()
    default:
      return Self.error(10)
    }
  }
}
