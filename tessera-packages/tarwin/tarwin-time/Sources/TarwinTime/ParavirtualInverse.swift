// Section 23.7 guest side: the inverse of the paravirtual clock conversion.
// `paravirtualClockNanoseconds` scales a counter delta forward into host
// nanoseconds; programming a comparator or admitting a deadline needs the
// exact opposite direction — the smallest counter delta whose forward
// conversion reaches a nanosecond target. A comparator programmed with a
// rounded-down or truncated inverse fires before its deadline, and one
// programmed with an over-rounded inverse fires late, so neither rounding
// improvisation is acceptable: the inverse is the minimum counter delta
// exactly, plus evidence of whether the target is exactly representable.
//
// The forward conversion floors twice (a negative shift truncates the delta
// before scaling, and the fixed-point product keeps only the bits above
// 2^32), so most nanosecond targets have no exactly converting delta. The
// minimum-delta inverse still exists because the forward conversion is
// monotonic nondecreasing in the counter inside the non-wrapping domain;
// outside that domain the answer is no-evidence (nil) rather than a modular
// guess, matching the package's treatment of corrupted records.

/// The inverse of one paravirtual clock conversion for a nanosecond target:
/// the minimum counter delta whose forward conversion reaches the target,
/// and whether the target is exactly representable in the record's scale.
public struct ParavirtualInverseDelta: Equatable, Sendable {
  /// The minimum counter delta with `forward(delta) >= nanoseconds`.
  public let counterDelta: UInt64
  /// True when the forward conversion of `counterDelta` is exactly the
  /// target rather than the first representable instant after it.
  public let exact: Bool

  @_semantics("tarwin.context.any")
  public init(counterDelta: UInt64, exact: Bool) {
    self.counterDelta = counterDelta
    self.exact = exact
  }
}

/// The counter value a comparator must hold for an absolute paravirtual
/// system-time target: the anchor plus the exact inverse delta.
public struct ParavirtualCounterDeadline: Equatable, Sendable {
  public let counter: UInt64
  public let exact: Bool

  @_semantics("tarwin.context.any")
  public init(counter: UInt64, exact: Bool) {
    self.counter = counter
    self.exact = exact
  }
}

// Exact division of `nanoseconds * 2^32` by the record's 32-bit multiplier.
// The dividend is a three-limb base-2^32 number: the high and low halves of
// the nanosecond word followed by a zero limb. Because the divisor is 32
// bits, the running remainder is below 2^32, so concatenating it with the
// next 32-bit limb never overflows a machine word. Three native word
// divisions therefore replace a 128-step bitwise loop without invoking the
// compiler runtime's 128-bit division helpers (which freestanding kernel
// images do not link). `quotientHigh` is the quotient limb at bit 64 and
// remains nonzero precisely when the inverse leaves the UInt64 counter
// domain; the two lower limbs form `quotientLow`.
@_semantics("tarwin.context.any")
private func divideNanosecondsTimes2Pow32By32(
  _ nanoseconds: UInt64, divisor: UInt32
) -> (quotientHigh: UInt64, quotientLow: UInt64, remainder: UInt64) {
  let divisor64 = UInt64(divisor)

  let limbHigh = nanoseconds >> 32
  let quotientHigh = limbHigh / divisor64
  var remainder = limbHigh % divisor64

  let middleDividend = (remainder << 32) | (nanoseconds & 0xffff_ffff)
  let quotientMiddle = middleDividend / divisor64
  remainder = middleDividend % divisor64

  let lowDividend = remainder << 32
  let quotientLow = lowDividend / divisor64
  remainder = lowDividend % divisor64

  return (quotientHigh, quotientMiddle << 32 | quotientLow, remainder)
}

/// The forward conversion of one counter delta without any anchor, in the
/// exact fixed-point form of `paravirtualClockNanoseconds`.
@_semantics("tarwin.context.any")
private func paravirtualForwardDelta(multiplier: UInt32, shift: Int8, delta: UInt64) -> UInt64 {
  var scaled = delta
  if shift >= 0 {
    scaled <<= UInt64(shift) & 63
  } else {
    scaled >>= UInt64(-Int(shift)) & 63
  }
  let product = scaled.multipliedFullWidth(by: UInt64(multiplier))
  return product.high << 32 | product.low >> 32
}

/// The minimum counter delta whose forward conversion under `sample` reaches
/// `nanoseconds`, or nil when the inverse leaves the non-wrapping counter
/// domain. A validated record always has a nonzero multiplier and a shift
/// inside -31...31; anything else is no-evidence here exactly as it is in
/// the forward reader. The target zero converts exactly at delta zero.
///
/// The inversion is exact rather than iterative: the minimum pre-shift
/// scaled value is `ceil(nanoseconds * 2^32 / multiplier)`, and the minimum
/// counter delta producing it follows the shift direction — for a negative
/// shift the forward conversion truncates low counter bits, so the minimum
/// delta is the scaled value shifted back up; for a positive shift the
/// minimum delta is the ceiling division by the shift factor.
@_semantics("tarwin.context.any")
public func paravirtualClockInverseDelta(
  _ sample: ParavirtualClockSample, nanoseconds: UInt64
) -> ParavirtualInverseDelta? {
  guard sample.multiplier != 0, sample.shift >= -31, sample.shift <= 31 else { return nil }
  if nanoseconds == 0 { return ParavirtualInverseDelta(counterDelta: 0, exact: true) }

  // nanoseconds * 2^32 divided exactly by the multiplier. The divisor's
  // nonzero proof above is part of the validated scale contract.
  let division = divideNanosecondsTimes2Pow32By32(
    nanoseconds, divisor: sample.multiplier)
  guard division.quotientHigh == 0 else { return nil }
  var minimumScaled = division.quotientLow
  if division.remainder != 0 {
    guard minimumScaled != UInt64.max else { return nil }
    minimumScaled += 1
  }

  let delta: UInt64
  if sample.shift >= 0 {
    // Minimum delta with delta << shift >= minimumScaled: ceiling division
    // by the shift factor, computed without an overflowing addition.
    let amount = UInt64(sample.shift)
    let low = minimumScaled & ((1 << amount) - 1)
    delta = (minimumScaled >> amount) + (low != 0 ? 1 : 0)
    // The reconstituted scaled value must not wrap out of the counter
    // domain: past that point the modular forward conversion is no longer
    // monotonic evidence for a deadline.
    guard delta <= UInt64.max >> amount else { return nil }
  } else {
    // The forward conversion truncates the low -shift counter bits, so the
    // minimum delta reproducing minimumScaled exactly is the scaled value
    // shifted back up; any larger low bits would only convert later.
    let amount = UInt64(-Int(sample.shift))
    guard minimumScaled <= UInt64.max >> amount else { return nil }
    delta = minimumScaled << amount
  }

  let forward = paravirtualForwardDelta(
    multiplier: sample.multiplier, shift: sample.shift, delta: delta)
  // Construction guarantees forward >= nanoseconds; equality is the exact
  // evidence, and a smaller delta is checked once rather than assumed away:
  // if it already reached the target the inverse above was not minimal,
  // which is a defect this composition must never publish silently.
  guard forward >= nanoseconds else { return nil }
  if delta != 0 {
    let before = paravirtualForwardDelta(
      multiplier: sample.multiplier, shift: sample.shift, delta: delta - 1)
    guard before < nanoseconds else { return nil }
  }
  return ParavirtualInverseDelta(counterDelta: delta, exact: forward == nanoseconds)
}

/// The counter value whose paravirtual conversion reaches an absolute
/// system-time target: the record's anchor plus the exact inverse delta,
/// with the anchor addition in the format's wrapping arithmetic. A target
/// before the record's published anchor is no-evidence rather than a
/// modular walk backwards, because a composition asking for one has already
/// missed the deadline it meant to program.
@_semantics("tarwin.context.any")
public func paravirtualClockCounter(
  _ sample: ParavirtualClockSample, systemTime: UInt64
) -> ParavirtualCounterDeadline? {
  guard systemTime >= sample.systemTime else { return nil }
  guard let inverse = paravirtualClockInverseDelta(sample, nanoseconds: systemTime - sample.systemTime)
  else { return nil }
  return ParavirtualCounterDeadline(
    counter: sample.tscTimestamp &+ inverse.counterDelta, exact: inverse.exact)
}

/// The exact rational counter frequency the record publishes, in ticks per
/// second: `10^9 * 2^(32 - shift) / multiplier` before reduction. The
/// counter advances one tick per `multiplier * 2^(shift - 32)` nanoseconds,
/// so this rational is the only exact frequency evidence — an integer
/// rounding of it manufactures drift the host never published. `hz` carries
/// the whole part when it is exact, letting compositions that can consume an
/// integer frequency refuse inexact scales instead of inheriting error.
public struct ParavirtualCounterFrequency: Equatable, Sendable {
  /// The exact frequency as the rational `numerator / denominator` ticks
  /// per second with the power-of-two factor folded in.
  public let numerator: UInt64
  public let denominator: UInt64
  /// The whole frequency when the rational is an exact integer, else nil.
  public let hz: UInt64?

  @_semantics("tarwin.context.any")
  public init?(_ sample: ParavirtualClockSample) {
    guard sample.multiplier != 0, sample.shift >= -31, sample.shift <= 31 else { return nil }
    // 10^9 = 2^9 * 1_953_125, so the rational is 2^(41 - shift) * 1_953_125
    // / multiplier. The shift bound keeps the power inside 10...72, and the
    // odd part 5^9 never cancels a two, so exactness is decided entirely by
    // how many twos the multiplier carries.
    var power = 41 - Int(sample.shift)
    var denominator = UInt64(sample.multiplier)
    // Cancel twos against the denominator first: the multiplier commonly
    // carries the powers of two that make real records exact.
    while power > 0, denominator & 1 == 0 {
      denominator >>= 1
      power -= 1
    }
    guard power < 64, UInt64(1_953_125) <= UInt64.max >> power else { return nil }
    numerator = 1_953_125 << UInt64(power)
    self.denominator = denominator
    hz = numerator % denominator == 0 ? numerator / denominator : nil
  }
}
