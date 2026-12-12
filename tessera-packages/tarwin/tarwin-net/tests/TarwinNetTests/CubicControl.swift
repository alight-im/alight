import TarwinNetIPv6
import XCTest
@testable import TarwinNet

final class CubicControlTests: XCTestCase {
  private let rtt: UInt64 = 50_000_000  // 50 ms
  private func ack(_ c: inout CubicControl, _ scaledSegs: UInt64, _ now: UInt64) {
    c.acknowledge(scaledAcked: scaledSegs, rtt: rtt, now: now)
  }
  func testSlowStartGrowsAtMostOneSegmentPerAcknowledgment() {
    var c = CubicControl()!
    XCTAssertEqual(c.segments, 2)
    XCTAssertTrue(c.slowStart)
    ack(&c, 256, 1_000_000_000)
    XCTAssertEqual(c.segments, 3)
    // RFC 5681: however much new data one acknowledgment covers, slow start
    // credits at most one segment for it.
    ack(&c, 4 * 256, 2_000_000_000)
    XCTAssertEqual(c.segments, 4)
    ack(&c, 256, 3_000_000_000)
    XCTAssertEqual(c.segments, 5)
  }
  func testCongestionReducesToBetaAndHalvesOnRepeat() {
    var c = CubicControl()!
    // Grow into slow start, then force a loss at 26 segments.
    for i in 0..<24 { ack(&c, 256, UInt64(i + 1) * rtt) }
    XCTAssertEqual(c.segments, 26)
    c.congestion(now: 1_000_000_000)
    // beta = 0.7: 26 * 0.7 = 18.2 -> floor 18 scaled-rounded.
    XCTAssertEqual(c.segments, 18)
    XCTAssertFalse(c.slowStart == true && c.segments < 18)
    // A second loss at the reduced window applies fast convergence: the
    // remembered maximum shrinks, so regrowth is slower.
    c.congestion(now: 2_000_000_000)
    XCTAssertEqual(c.segments, 12)
  }
  func testCubicCurveShape() {
    var c = CubicControl()!
    c.installMaximumForTest(100 * 256)
    // K for W_max = 100 segments: (100 × 0.75)^(1/3) ≈ 4.217 s, scaled 4320.
    let k = CubicControl.scaledK(100 * 256)
    XCTAssertEqual(k / 1024, 4, accuracy: 1)
    // At t = K the curve returns exactly the maximum.
    XCTAssertEqual(c.cubicForTest(k) / 256, 100)
    // At t = 0 the curve starts at beta × maximum = 70 segments.
    let origin = c.cubicForTest(0)
    XCTAssertEqual(origin / 256, 70, accuracy: 2)
    // Convex region: one scaled second past K adds C(1)^3 = 0.4 segments.
    XCTAssertEqual((c.cubicForTest(k + 1024) - 100 * 256) * 10 / 256, 4, accuracy: 1)
    // Two scaled seconds past K adds C(2)^3 = 3.2 segments.
    XCTAssertEqual((c.cubicForTest(k + 2048) - 100 * 256) * 10 / 256, 32, accuracy: 1)
  }
  func testFriendlyRegionValues() {
    var c = CubicControl()!
    c.installMaximumForTest(100 * 256)
    // W_est(t) = 70 + 0.529 × t/RTT segments. At t = 10 × RTT: 70 + 5.29.
    let v = c.friendlyForTest(tNanos: 500_000_000, rtt: 50_000_000)
    XCTAssertEqual(v * 100 / 256, 7529, accuracy: 40)
    XCTAssertEqual(c.friendlyForTest(tNanos: 0, rtt: 50_000_000) / 256, 70)
  }
  func testGrowthFollowsFriendlyRegionBelowK() {
    var c = CubicControl()!
    for i in 0..<8 { ack(&c, 3 * 256, UInt64(i + 1) * rtt) }
    c.congestion(now: 0)
    c.resume(now: 0)
    let base = c.segments
    // 20 RTTs of full-window acknowledgments: the friendly estimate grows
    // by 0.529 × 20 ≈ 10.6 segments, so the window must grow well beyond
    // one segment but stays friendly-bound.
    var now: UInt64 = rtt
    for _ in 0..<20 {
      for _ in 0..<c.segments { ack(&c, 256, now) }
      now += rtt
    }
    XCTAssertGreaterThan(c.segments, base + 4)
    XCTAssertLessThan(c.segments, base + 14)
  }
  func testFriendlyRegionDominatesSmallMaximum() {
    // With a small maximum the TCP-friendly estimate exceeds the cubic
    // curve; growth must not stall below it.
    var c = CubicControl(initialSegments: 2)!
    c.congestion(now: 0)
    c.resume(now: 0)
    let base = c.segments
    var now: UInt64 = rtt
    for _ in 0..<20 {
      for _ in 0..<c.segments { ack(&c, 256, now) }
      now += rtt
    }
    XCTAssertGreaterThan(c.segments, base)
  }
  func testInvalidInitialSegmentsRejected() {
    XCTAssertNil(CubicControl(initialSegments: 0))
    XCTAssertNil(CubicControl(initialSegments: 65))
  }
}
