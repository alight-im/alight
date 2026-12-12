// Pure collaborative-performance control arithmetic (ACPI 6.5 §8.4.6.1).
// Register access remains architecture and board composition. These helpers
// implement only the specification's exact counter, autonomous activity
// window and performance-limited encodings, without allocation or policy.

/// The decoded meaning of ACPI's sticky Performance Limited Register.
///
/// Bit zero is a desired-performance excursion and bit one a
/// minimum-performance excursion. Reserved bits are not evidence a portable
/// consumer can interpret, so any nonzero reserved bit makes the register
/// malformed instead of being masked away.
public struct AcpiPerformanceLimitation: Equatable, Sendable {
  /// Delivered performance was constrained below Desired Performance (or,
  /// when autonomous selection is enabled, this bit is not used).
  public let desiredExcursion: Bool
  /// Delivered performance was constrained below Minimum Performance.
  public let minimumExcursion: Bool

  /// Decode one register read. Nil means reserved bits were set.
  public init?(rawValue: UInt64) {
    guard rawValue & ~UInt64(0x3) == 0 else { return nil }
    desiredExcursion = rawValue & 0x1 != 0
    minimumExcursion = rawValue & 0x2 != 0
  }
}

/// The modulo-width difference of one ACPI performance counter sample pair.
///
/// ACPI defines reference and delivered performance counters as 32- or
/// 64-bit wrapping counters. `start` and `end` must already be the exact
/// zero-extended register reads; a value with bits outside the stated width,
/// or a width outside ACPI's pair, is invalid input. The result is correct
/// across one wrap. Whether the sampling interval was short enough that at
/// most one wrap could occur is separate firmware evidence carried by
/// `AcpiCollaborativeControl.counterWraparoundTime`.
public func acpiPerformanceCounterDelta(
  from start: UInt64, to end: UInt64, bitWidth: UInt8
) -> UInt64? {
  switch bitWidth {
  case 32:
    guard start <= UInt64(UInt32.max), end <= UInt64(UInt32.max) else { return nil }
    return (end &- start) & UInt64(UInt32.max)
  case 64:
    return end &- start
  default:
    return nil
  }
}

/// Delivered performance over one counter sample interval.
///
/// ACPI defines the rational ratio
/// `referencePerformance × deliveredDelta / referenceDelta`. This integer
/// helper returns the truncating quotient and therefore never hides the
/// inputs a composition needs for a different rounding or comparison policy.
/// Pass the currently valid Reference Performance value when firmware
/// provides one, otherwise Nominal Performance. The result is nil when the
/// reference counter did not advance, the truncated quotient is not
/// representable in ACPI's 32-bit performance vocabulary, or intermediate
/// arithmetic would overflow. The result is deliberately not clamped to
/// Lowest/Highest
/// Performance: a counter pair outside firmware's stated range is hardware
/// evidence the composition must handle, not input to hide.
public func acpiCollaborativeDeliveredPerformance(
  referenceDelta: UInt64, deliveredDelta: UInt64, referencePerformance: UInt32
) -> UInt32? {
  guard referenceDelta != 0 else { return nil }
  let product = deliveredDelta.multipliedFullWidth(by: UInt64(referencePerformance))
  guard product.high < referenceDelta else { return nil }
  let division = referenceDelta.dividingFullWidth((high: product.high, low: product.low))
  guard division.quotient <= UInt64(UInt32.max) else { return nil }
  return UInt32(division.quotient)
}

/// Whether an interval in whole seconds is longer than the counter
/// wraparound bound firmware stated.
///
/// ACPI says counters may wrap undetectably when more than the stated time
/// elapses. A zero input is the specification's never-wraps answer and
/// always returns false. Fractional-second scheduling remains composition:
/// callers with a more precise clock should compare it against the stated
/// second count after converting that count to their clock unit with
/// overflow checking.
public func acpiPerformanceCountersMayHaveWrapped(
  elapsedSeconds: UInt64, counterWraparoundTime: UInt32
) -> Bool {
  counterWraparoundTime != 0 && elapsedSeconds > UInt64(counterWraparoundTime)
}

/// Decode ACPI's ten-bit Autonomous Activity Window value to nanoseconds.
///
/// Bits six through zero are a significand and bits nine through seven a
/// decimal exponent in one-microsecond units, giving the specification's
/// exact range from one microsecond to 1,270 seconds. Zero is ACPI's
/// platform-selected window and decodes to zero. Values with bits outside
/// the ten-bit encoding are not register values ACPI defines.
public func acpiAutonomousActivityWindowNanoseconds(_ encoded: UInt64) -> UInt64? {
  guard encoded & ~UInt64(0x3ff) == 0 else { return nil }
  var microseconds = encoded & 0x7f
  let exponent = (encoded >> 7) & 0x7
  // A zero significand with a nonzero exponent is not the integer zero ACPI
  // defines as platform-selected and has no defined nonzero duration.
  guard microseconds != 0 || exponent == 0 else { return nil }
  for _ in 0..<exponent { microseconds *= 10 }
  return microseconds * 1_000
}

/// Encode a nanosecond duration as ACPI's ten-bit Autonomous Activity
/// Window value, or nil when it is not exactly representable.
///
/// Zero selects ACPI's platform-determined window. Nonzero inputs must be
/// whole microseconds of the form `significand × 10^exponent`, with the
/// significand at most 127 and the exponent at most seven. The helper does
/// not round: rounding a power-management sensitivity window would silently
/// change the policy the composition asked firmware to apply.
public func acpiAutonomousActivityWindowEncoding(nanoseconds: UInt64) -> UInt16? {
  guard nanoseconds != 0 else { return 0 }
  guard nanoseconds % 1_000 == 0 else { return nil }
  var microseconds = nanoseconds / 1_000
  for exponent in UInt64(0)...UInt64(7) {
    if microseconds <= 127 {
      return UInt16(exponent << 7 | microseconds)
    }
    guard microseconds % 10 == 0 else { return nil }
    microseconds /= 10
  }
  return nil
}
