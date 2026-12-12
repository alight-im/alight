import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class PragueControlTests: XCTestCase {
  let mss: Int64 = 1460

  func testAdditiveIncreaseGrowsOneSegmentPerRound() {
    var p = PragueControl(initialCwndSegments: 10)
    let start = p.cwnd
    // Ten clean full-sized acks across one round: ~1 segment of growth.
    for i in 0..<10 {
      p.onAck(ackedBytes: mss, ceBytes: 0, mss: mss, srtt: 50, roundEnd: i == 9)
    }
    let grew = p.cwnd - start
    // Slightly under 1.0: per-ack integer division truncates, as in the
    // Linux reference.
    XCTAssertEqual(Double(grew) / Double(1 << 20), 1.0, accuracy: 0.1)
  }

  func testMarkedBytesDoNotFeedAdditiveIncrease() {
    var p = PragueControl(initialCwndSegments: 10)
    let start = p.cwnd
    // Every acked byte is CE-marked: no increase at all.
    for i in 0..<10 {
      p.onAck(ackedBytes: mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: i == 9)
    }
    XCTAssertLessThanOrEqual(p.cwnd, start)
  }

  func testFirstCeFeedbackRespondsAtFullStrength() {
    var p = PragueControl(initialCwndSegments: 10)
    // First CE: alpha initializes to 1, reduction cwnd/2 accrues into the
    // carry; the reference integer logic deducts one segment immediately.
    let before = p.cwnd
    p.onAck(ackedBytes: mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: false)
    XCTAssertEqual(before - p.cwnd, Int64(1 << 20))
    XCTAssertTrue(p.cwr)
    XCTAssertEqual(p.ssthresh, p.cwnd)
  }

  func testCwrSuppressesFurtherDecreaseWithinRound() {
    var p = PragueControl(initialCwndSegments: 10)
    p.onAck(ackedBytes: mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: false)
    let afterFirst = p.cwnd
    // Second CE in the same round: suppressed — no further deduction,
    // though the carry still accrues.
    p.onAck(ackedBytes: mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: false)
    XCTAssertEqual(p.cwnd, afterFirst)
    // Round end lifts the suppression.
    p.onAck(ackedBytes: mss, ceBytes: 0, mss: mss, srtt: 50, roundEnd: true)
    XCTAssertFalse(p.cwr)
  }

  func testEwmaConvergesToMarkingFraction() {
    var p = PragueControl(initialCwndSegments: 10)
    // Seed alpha below max via a first mark, then run rounds at 1/4
    // marking and confirm convergence near 1/4.
    p.onAck(ackedBytes: mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: true)
    for _ in 0..<200 {
      p.onAck(ackedBytes: 4 * mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: true)
    }
    let alpha = Double(p.upscaledAlpha >> 4) / Double(1 << 20)
    XCTAssertEqual(alpha, 0.25, accuracy: 0.03)
  }

  func testFractionalCarryAccumulatesSmallReductions() {
    var p = PragueControl(initialCwndSegments: 100)
    // Drive alpha to a small value: many rounds at low marking. Then CE
    // feedback alone must eventually deduct whole segments — nothing
    // rounds away to zero responsiveness.
    p.onAck(ackedBytes: mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: true)
    for _ in 0..<300 {
      p.onAck(ackedBytes: 50 * mss, ceBytes: mss, mss: mss, srtt: 50, roundEnd: true)
    }
    let alpha = Double(p.upscaledAlpha >> 4) / Double(1 << 20)
    XCTAssertLessThan(alpha, 0.1)
    XCTAssertGreaterThan(alpha, 0.0)
  }

  func testLossHalvesOncePerRound() {
    var p = PragueControl(initialCwndSegments: 10)
    p.onLoss()
    XCTAssertEqual(p.cwnd, 5 * Int64(1 << 20))
    p.onLoss()
    XCTAssertEqual(p.cwnd, 5 * Int64(1 << 20))
    // Next round: suppression lifts, another halving lands. The round-end
    // ack itself feeds additive increase first: cwnd 5 segs grows by
    // 1/5 seg, then halves.
    p.onAck(ackedBytes: mss, ceBytes: 0, mss: mss, srtt: 50, roundEnd: true)
    p.onLoss()
    XCTAssertEqual(p.cwnd, (5 * Int64(1 << 20) + Int64(1 << 20) / 5) / 2)
  }

  func testLossFloorIsTwoSegments() {
    var p = PragueControl(initialCwndSegments: 3)
    p.onLoss()
    XCTAssertEqual(p.cwnd, 2 * Int64(1 << 20))
  }

  func testTimeoutCollapsesToOneSegment() {
    var p = PragueControl(initialCwndSegments: 10)
    p.onTimeout()
    XCTAssertEqual(p.cwnd, Int64(1 << 20))
    XCTAssertFalse(p.cwr)
  }

  func testSmallRttScalingEngagesOnlyAfterDelay() {
    var fast = PragueControl(initialCwndSegments: 10)
    // srtt 5ms < 25ms floor: before 500 rounds growth is unscaled.
    let startFast = fast.cwnd
    for i in 0..<10 {
      fast.onAck(ackedBytes: mss, ceBytes: 0, mss: mss, srtt: 5, roundEnd: i == 9)
    }
    let earlyGrowth = Double(fast.cwnd - startFast) / Double(1 << 20)
    XCTAssertEqual(earlyGrowth, 1.0, accuracy: 0.05)
    // Past the delay the same input grows far less: M = 25/5 = 5, so the
    // increase scales by 1/25.
    fast.rounds = 500
    let beforeScaled = fast.cwnd
    for i in 0..<10 {
      fast.onAck(ackedBytes: mss, ceBytes: 0, mss: mss, srtt: 5, roundEnd: i == 9)
    }
    let scaledGrowth = Double(fast.cwnd - beforeScaled) / Double(1 << 20)
    XCTAssertEqual(scaledGrowth, 0.04, accuracy: 0.02)
  }
}
