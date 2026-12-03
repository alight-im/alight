import LibTesseraTarwin
import TarwinABI

// The time service's own calls (Tarwin.md sections 9.4 and 17.1): the three
// train-private calls of the bank at 0x10400. UTC is set only by the time
// service through the `Clock` resource; every other process reads it from
// the time page. Like every call these leave from LibTessera's code (section
// 10.1).

/// Where a setting of UTC comes from; `Time.realtimeDetails` reports it as
/// `synchronised`.
public enum ClockSource: UInt64, Sendable {
  /// Set by hand.
  case manual = 0
  /// A source the time service trusts (network time, a satellite fix).
  case trusted = 1
}

public enum LeapSecondKind: UInt64, Sendable {
  /// A second is inserted: UTC falls one second behind the unsmeared count.
  case insertion = 0
  /// A second is deleted.
  case deletion = 1
}

extension LibTessera {
  /// Train-private, for the time service: sets UTC to `utc` nanoseconds
  /// since 1970 at once. `clock` is the service's `Clock` resource.
  /// `errorBound` is how far `utc` may be from true time, in nanoseconds.
  /// A step ends a slew or a leap smear in progress. The time page shows the
  /// new UTC when the call returns, and timers are replanned against it.
  /// `BadState` while the system is suspending.
  public mutating func clockStep(
    _ clock: Handle, utc: UInt64, errorBound: UInt64, source: ClockSource
  ) throws(TesseraError) {
    _ = try call(TarwinCall.clockStep, clock.raw, utc, errorBound, source.rawValue)
  }

  /// Train-private, for the time service: corrects UTC by `nanoseconds`
  /// (negative to fall back) with no discontinuity; the kernel spreads the
  /// correction at no more than 500 parts per million (section 17.1). It
  /// replaces a correction still being spread. `BadState` while UTC was
  /// never set.
  public mutating func clockSlew(
    _ clock: Handle, by nanoseconds: Int64, errorBound: UInt64, source: ClockSource
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.clockSlew, clock.raw, UInt64(bitPattern: nanoseconds), errorBound,
      source.rawValue)
  }

  /// Train-private, for the time service: smears one leap second over the
  /// 24 hours that start at `startingAtBoot` on the Boottime clock.
  /// `BadState` when the start has passed, a smear is still running or UTC
  /// was never set. What is known of the clock's source is unchanged.
  public mutating func clockLeap(
    _ clock: Handle, _ kind: LeapSecondKind, startingAtBoot: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.clockLeap, clock.raw, kind.rawValue, startingAtBoot)
  }
}
