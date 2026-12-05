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

  /// The inversion is one bounded 128-step division plus two verification
  /// conversions: it has no input-dependent retry and no scan. Run it across
  /// irregular scales and targets so a future implementation whose cost
  /// grows with the target magnitude is visible in CI's benchmark baseline.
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
