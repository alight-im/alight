import TarwinABI
import TarwinSyscall

/// What the time service asks of the kernel's clocks through its `Clock`
/// resource (Tarwin §9.4, §17.1).
public enum ClockChange {
  /// Set UTC to `utc` nanoseconds since 1970 at once.
  case step(utc: UInt64)
  /// Correct UTC by `nanoseconds` without a discontinuity.
  case slew(nanoseconds: Int64)
  /// Smear one leap second over the 24 hours that start at `startingAtBoot`
  /// on the Boot clock; `insertion` is false for a deleted second.
  case leap(insertion: Bool, startingAtBoot: UInt64)
}

public enum ClockControlOutcome {
  case done
  case invalidHandle, wrongType, accessDenied
  /// The clocks cannot take the change now: UTC was never set (slew, leap),
  /// a smear is still running (leap), the start is past (leap), or the
  /// system is suspending.
  case badState
}

/// Kernel boundary of the three clock-setting calls. The context proves the
/// handle is the registered `Clock` resource before anything changes.
public protocol ClockControlContext {
  /// `trusted` and `errorBound` describe the source of a step or a slew and
  /// are what `Time.realtimeDetails` reports afterwards; a leap leaves them.
  mutating func changeClock(
    resource: UInt64, _ change: ClockChange, trusted: Bool, errorBound: UInt64
  ) -> ClockControlOutcome
}

/// `Clock.step(clock, utc, errorBound, source)`,
/// `Clock.slew(clock, nanoseconds, errorBound, source)` and
/// `Clock.leap(clock, kind, startingAtBoot)`: train-private calls of the time
/// service. `source` is 0 for a time set by hand and 1 for a trusted source;
/// `kind` is 0 for an inserted second and 1 for a deleted one.
public struct ClockCalls<C: ClockControlContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.clockStep, TarwinCall.clockSlew: 4
    case TarwinCall.clockLeap: 3
    default: nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    let resource = unsafe words[0]
    let change: ClockChange
    var trusted = false
    var errorBound: UInt64 = 0
    if number == TarwinCall.clockLeap {
      guard unsafe words[1] <= 1 else { return Self.error(1) }
      change = unsafe .leap(insertion: words[1] == 0, startingAtBoot: words[2])
    } else {
      guard unsafe words[3] <= 1 else { return Self.error(1) }
      trusted = unsafe words[3] == 1
      errorBound = unsafe words[2]
      change =
        number == TarwinCall.clockStep
        ? unsafe .step(utc: words[1])
        : unsafe .slew(nanoseconds: Int64(bitPattern: words[1]))
    }
    switch context.changeClock(
      resource: resource, change, trusted: trusted, errorBound: errorBound)
    {
    case .done: return CallResult()
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    case .badState: return Self.error(23)
    }
  }
}
