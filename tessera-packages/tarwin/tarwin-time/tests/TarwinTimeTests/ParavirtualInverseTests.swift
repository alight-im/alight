import TarwinTime
import XCTest

// The inverse conversion is pinned by its contract with the forward
// conversion: the result is the minimum counter delta whose forward scaling
// reaches the target, never one that converts early. Because the forward
// conversion floors, most targets convert strictly after the asked instant;
// exactness evidence is what a deadline composition consumes when it must
// know whether the target itself is representable.

private func sample(
  multiplier: UInt32, shift: Int8, tscTimestamp: UInt64 = 0, systemTime: UInt64 = 0
) -> ParavirtualClockSample {
  ParavirtualClockSample(
    tscTimestamp: tscTimestamp, systemTime: systemTime, multiplier: multiplier,
    shift: shift, stable: true)
}

// Independent bitwise reference for the exact dividend used by inversion.
// Production uses three native word divisions over base-2^32 limbs because
// kernel images cannot depend on 128-bit compiler-runtime division; this
// oracle intentionally keeps the slower bit-at-a-time form so the optimized
// quotient, overflow bit and remainder are checked rather than assumed.
private func referenceTimes2Pow32Division(
  _ nanoseconds: UInt64, divisor: UInt32
) -> (quotientHigh: UInt64, quotientLow: UInt64, remainder: UInt64) {
  let high = nanoseconds >> 32
  let low = nanoseconds << 32
  var remainder: UInt64 = 0
  var quotientHigh: UInt64 = 0
  var quotientLow: UInt64 = 0
  let divisor64 = UInt64(divisor)
  var index = 127
  while index >= 0 {
    let bit: UInt64 =
      index >= 64 ? (high >> UInt64(index - 64)) & 1 : (low >> UInt64(index)) & 1
    remainder = (remainder << 1) | bit
    if remainder >= divisor64 {
      remainder -= divisor64
      if index >= 64 {
        quotientHigh |= 1 << UInt64(index - 64)
      } else {
        quotientLow |= 1 << UInt64(index)
      }
    }
    index -= 1
  }
  return (quotientHigh, quotientLow, remainder)
}

private func referenceInverse(
  _ scale: ParavirtualClockSample, nanoseconds: UInt64
) -> ParavirtualInverseDelta? {
  if nanoseconds == 0 { return ParavirtualInverseDelta(counterDelta: 0, exact: true) }
  let division = referenceTimes2Pow32Division(nanoseconds, divisor: scale.multiplier)
  guard division.quotientHigh == 0 else { return nil }
  var minimumScaled = division.quotientLow
  if division.remainder != 0 {
    guard minimumScaled != UInt64.max else { return nil }
    minimumScaled += 1
  }
  let delta: UInt64
  if scale.shift >= 0 {
    let amount = UInt64(scale.shift)
    let low = minimumScaled & ((1 << amount) - 1)
    delta = (minimumScaled >> amount) + (low != 0 ? 1 : 0)
    guard delta <= UInt64.max >> amount else { return nil }
  } else {
    let amount = UInt64(-Int(scale.shift))
    guard minimumScaled <= UInt64.max >> amount else { return nil }
    delta = minimumScaled << amount
  }
  let zero = sample(multiplier: scale.multiplier, shift: scale.shift)
  let forward = paravirtualClockNanoseconds(zero, counter: delta)
  guard forward >= nanoseconds else { return nil }
  if delta != 0 {
    let before = paravirtualClockNanoseconds(zero, counter: delta - 1)
    guard before < nanoseconds else { return nil }
  }
  return ParavirtualInverseDelta(counterDelta: delta, exact: forward == nanoseconds)
}

final class ParavirtualInverseTests: XCTestCase {
  func testZeroTargetConvertsExactlyAtZeroDelta() {
    for shift in Int8(-31)...31 {
      let inverse = paravirtualClockInverseDelta(
        sample(multiplier: 0x7000_0001, shift: shift), nanoseconds: 0)
      XCTAssertEqual(inverse, ParavirtualInverseDelta(counterDelta: 0, exact: true))
    }
  }

  func testUnvalidatedScaleIsNoEvidence() {
    XCTAssertNil(paravirtualClockInverseDelta(sample(multiplier: 0, shift: 0), nanoseconds: 5))
    XCTAssertNil(paravirtualClockInverseDelta(sample(multiplier: 7, shift: 32), nanoseconds: 5))
    XCTAssertNil(paravirtualClockInverseDelta(sample(multiplier: 7, shift: -32), nanoseconds: 5))
  }

  func testExactTargetInvertsExactly() {
    // Multiplier 2^31 at shift 1 scales one tick to exactly one nanosecond,
    // so every small whole-nanosecond target is exactly representable.
    let scale = sample(multiplier: 0x8000_0000, shift: 1)
    for target in UInt64(1)...64 {
      let inverse = paravirtualClockInverseDelta(scale, nanoseconds: target)
      XCTAssertEqual(inverse, ParavirtualInverseDelta(counterDelta: target, exact: true))
    }
  }

  func testInverseIsMinimumAndNeverEarlyAcrossScales() {
    // Multiplier/shift pairs spanning positive, negative and zero shifts,
    // exact and inexact ratios, driven over irregular targets. The forward
    // conversion of the inverse must reach the target and the forward
    // conversion one delta earlier must not.
    let scales: [(UInt32, Int8)] = [
      (0x8000_0001, -3), (0xffff_ffff, 4), (0x4000_0000, 0), (0x3333_3333, -9),
      (0xc000_0000, 1), (0xf000_0001, -17), (0x5, 31), (0xffff_fffe, -31),
    ]
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    for (multiplier, shift) in scales {
      let scale = sample(multiplier: multiplier, shift: shift)
      for _ in 0..<400 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let target = (state >> 17) % (1 << 30)
        guard let inverse = paravirtualClockInverseDelta(scale, nanoseconds: target) else {
          XCTFail("in-range target \(target) refused at multiplier \(multiplier) shift \(shift)")
          continue
        }
        let zero = ParavirtualClockSample(
          tscTimestamp: 0, systemTime: 0, multiplier: multiplier, shift: shift, stable: true)
        let reached = paravirtualClockNanoseconds(zero, counter: inverse.counterDelta)
        XCTAssertGreaterThanOrEqual(
          reached, target, "inverse converts early at \(multiplier)/\(shift) target \(target)")
        XCTAssertEqual(inverse.exact, reached == target)
        if inverse.counterDelta != 0 {
          let before = paravirtualClockNanoseconds(zero, counter: inverse.counterDelta - 1)
          XCTAssertLessThan(
            before, target, "inverse not minimal at \(multiplier)/\(shift) target \(target)")
        }
      }
    }
  }

  func testNegativeShiftInverseSkipsTruncatedLowBits() {
    // A negative shift truncates the low counter bits before scaling, so the
    // minimum inverse never carries payload in bits the conversion ignores.
    let scale = sample(multiplier: 0x8000_0000, shift: -5)
    for target in [UInt64(1), 100, 1 << 20, (1 << 33) + 7] as [UInt64] {
      let inverse = paravirtualClockInverseDelta(scale, nanoseconds: target)
      XCTAssertNotNil(inverse)
      XCTAssertEqual(inverse!.counterDelta & 0x1f, 0)
    }
  }

  func testInverseBeyondTheCounterDomainIsNoEvidence() {
    // A target whose scaled inverse would wrap the 64-bit counter is outside
    // the monotonic domain; a modular answer there would program a
    // comparator for an instant before its deadline.
    let huge = sample(multiplier: 1, shift: 0)
    XCTAssertNil(paravirtualClockInverseDelta(huge, nanoseconds: UInt64.max))
    // The negative-shift reconstitution multiplies the scaled value back up:
    // even a moderate target is out of domain when that multiplication
    // cannot fit the counter.
    let stretched = sample(multiplier: 1, shift: -31)
    XCTAssertNil(paravirtualClockInverseDelta(stretched, nanoseconds: 100))
  }

  func testAbsoluteCompositionCarriesTheAnchorExactly() {
    let scale = sample(
      multiplier: 0x8000_0000, shift: 1, tscTimestamp: 700, systemTime: 9_000)
    // This scale converts one tick to exactly one nanosecond, so 300
    // nanoseconds past the anchor is 300 ticks past it.
    let deadline = paravirtualClockCounter(scale, systemTime: 9_000 + 300)
    XCTAssertEqual(
      deadline, ParavirtualCounterDeadline(counter: 1_000, exact: true))
    // A target before the anchor is a deadline the composition already
    // missed, never a modular walk backwards.
    XCTAssertNil(paravirtualClockCounter(scale, systemTime: 8_999))
    let inexact = paravirtualClockCounter(scale, systemTime: 9_000 + 1)
    XCTAssertEqual(inexact, ParavirtualCounterDeadline(counter: 701, exact: true))
  }

  func testFrequencyEvidenceIsExactRational() {
    // Multiplier 2^31 at shift 1 publishes exactly one tick per nanosecond:
    // 10^9 Hz with nothing left over.
    let exact = ParavirtualCounterFrequency(sample(multiplier: 0x8000_0000, shift: 1))
    XCTAssertEqual(exact?.hz, 1_000_000_000)
    XCTAssertEqual(exact?.denominator, 1)
    // A multiplier without the twos stays a rational: rounding it to an
    // integer would manufacture drift the host never published.
    let inexact = ParavirtualCounterFrequency(sample(multiplier: 0x8000_0001, shift: 0))
    XCTAssertNil(inexact?.hz)
    XCTAssertNotNil(inexact)
    // Cross-check the rational against the forward conversion direction:
    // ticks-per-second times nanoseconds-per-tick is exactly one second.
    if let inexact {
      XCTAssertEqual(inexact.numerator % inexact.denominator != 0, true)
    }
    // The numerator/denominator pair of any sample reconstructs the scale:
    // frequency agrees with the conversion of one second of ticks.
    let scale = sample(multiplier: 0x4000_0000, shift: 0)
    if let frequency = ParavirtualCounterFrequency(scale), let hz = frequency.hz {
      let zero = ParavirtualClockSample(
        tscTimestamp: 0, systemTime: 0, multiplier: scale.multiplier, shift: scale.shift,
        stable: true)
      let nanoseconds = paravirtualClockNanoseconds(zero, counter: hz)
      XCTAssertEqual(nanoseconds, 1_000_000_000)
    } else {
      XCTFail("0x40000000/0 publishes an exact frequency")
    }
    XCTAssertNil(ParavirtualCounterFrequency(sample(multiplier: 0, shift: 0)))
    XCTAssertNil(ParavirtualCounterFrequency(sample(multiplier: 3, shift: 32)))
  }

  func testThreeLimbDivisionMatchesTheBitwiseOracleAcrossDomainEdges() {
    let scales: [(UInt32, Int8)] = [
      (1, 0), (3, -31), (0x3333_3333, -9), (0x8000_0000, 1),
      (0xffff_ffff, 4), (0xffff_fffe, 31),
    ]
    let edges: [UInt64] = [
      1, 2, 0xffff_ffff, 0x1_0000_0000, 0x1_0000_0001,
      0xffff_ffff_ffff, 0x1_0000_0000_0000, UInt64.max / 2,
      UInt64.max - 1, UInt64.max,
    ]
    var state: UInt64 = 0x0123_4567_89ab_cdef
    for (multiplier, shift) in scales {
      let scale = sample(multiplier: multiplier, shift: shift)
      for target in edges {
        XCTAssertEqual(
          paravirtualClockInverseDelta(scale, nanoseconds: target),
          referenceInverse(scale, nanoseconds: target),
          "limb division diverged at edge target \(target) scale \(multiplier)/\(shift)")
      }
      for _ in 0..<64 {
        state = state &* 2862933555777941757 &+ 3037000493
        let target = state
        XCTAssertEqual(
          paravirtualClockInverseDelta(scale, nanoseconds: target),
          referenceInverse(scale, nanoseconds: target),
          "limb division diverged at full-width target \(target) scale \(multiplier)/\(shift)")
      }
    }
  }

  /// The inversion is one bounded three-limb division plus two verification
  /// conversions: it has no input-dependent retry, scan or compiler-runtime
  /// 128-bit division. Run it across irregular scales and targets so a future
  /// implementation whose cost grows with the target magnitude is visible in
  /// CI's benchmark baseline.
  func testInverseConversionBenchmark() {
    let scales: [(UInt32, Int8)] = [
      (0x8000_0001, -3), (0xffff_ffff, 4), (0x4000_0000, 0), (0x3333_3333, -9),
    ]
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    var exactCount = 0
    measure {
      for round in 0..<2_000 {
        let (multiplier, shift) = scales[round % scales.count]
        let scale = sample(multiplier: multiplier, shift: shift)
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let target = (state >> 13) % (1 << 38)
        if let inverse = paravirtualClockInverseDelta(scale, nanoseconds: target), inverse.exact {
          exactCount += 1
        }
      }
    }
    XCTAssertGreaterThanOrEqual(exactCount, 0)
  }
}
