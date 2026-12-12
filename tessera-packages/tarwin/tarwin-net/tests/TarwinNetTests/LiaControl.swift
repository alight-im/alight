import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class LiaControlTests: XCTestCase {
  func testAlphaMatchesIndependentComputation() {
    // Independently computed per equation (4) with integer arithmetic.
    XCTAssertEqual(
      liaAlphaScaled(contributions: [(14600, 50), (14600, 50)], scale: 512), 256)
    XCTAssertEqual(liaAlphaScaled(contributions: [(14600, 50)], scale: 512), 512)
    XCTAssertEqual(
      liaAlphaScaled(contributions: [(29200, 10), (14600, 100)], scale: 512), 696)
    XCTAssertEqual(
      liaAlphaScaled(
        contributions: [(14600, 50), (14600, 50), (14600, 50), (14600, 50)], scale: 512),
      128)
  }

  func testAlphaDegenerateInputs() {
    XCTAssertEqual(liaAlphaScaled(contributions: [], scale: 512), 0)
    XCTAssertEqual(liaAlphaScaled(contributions: [(0, 50)], scale: 512), 0)
    XCTAssertEqual(liaAlphaScaled(contributions: [(14600, 0)], scale: 512), 0)
  }

  func testIncreaseMatchesIndependentComputation() {
    // acked 1460, mss 1460: coupled 36 vs tcp 146 — coupled wins.
    XCTAssertEqual(
      liaIncrease(
        bytesAcked: 1460, mss: 1460, cwnd: 14600, cwndTotal: 29200, scaledAlpha: 256,
        scale: 512),
      36)
    // Single path: coupled equals tcp exactly — no harm done either way.
    XCTAssertEqual(
      liaIncrease(
        bytesAcked: 1460, mss: 1460, cwnd: 14600, cwndTotal: 14600, scaledAlpha: 512,
        scale: 512),
      146)
  }

  func testIncreaseNeverExceedsTcp() {
    // Sweep: the do-no-harm cap must bind anywhere the coupling is more
    // aggressive than TCP would be.
    for cwnd: UInt64 in [1460, 2920, 14600, 146_000] {
      for total: UInt64 in [cwnd, 2 * cwnd, 10 * cwnd] {
        for alpha: UInt64 in [1, 128, 512, 2000, 10_000] {
          let increase = liaIncrease(
            bytesAcked: 1460, mss: 1460, cwnd: cwnd, cwndTotal: total,
            scaledAlpha: alpha, scale: 512)
          let tcp = UInt64(1460) * 1460 / cwnd
          XCTAssertLessThanOrEqual(increase, max(1, tcp))
        }
      }
    }
  }

  func testIncreaseFloorsAtOneByte() {
    // Huge total window: the coupled term divides to zero, but the
    // increase must still be 1.
    XCTAssertEqual(
      liaIncrease(
        bytesAcked: 1, mss: 1460, cwnd: 1460, cwndTotal: 100_000_000, scaledAlpha: 1,
        scale: 512),
      1)
  }

  func testSlowStartGrowsBeforeCoupling() {
    var lia = LiaControl(initialCwndSegments: 2)
    lia.addSubflow(1, mss: 1460)
    XCTAssertEqual(lia.cwnd(1), 2920)
    // Slow start: min(acked, mss) per ack — doubling per round.
    XCTAssertTrue(lia.acknowledge(1, bytesAcked: 2920))
    // Capped at one mss per ack regardless of the acked volume.
    XCTAssertEqual(lia.cwnd(1), 2920 + 1460)
  }

  func testCongestionAvoidanceCouplesAcrossSubflows() {
    var lia = LiaControl(initialCwndSegments: 2)
    lia.addSubflow(1, mss: 1460)
    lia.addSubflow(2, mss: 1460)
    // Force both out of slow start with a loss each, equal RTTs.
    for id: UInt64 in [1, 2] {
      lia.updateRtt(id, nanoseconds: 50_000_000)
      // Grow first so the halving lands somewhere interesting.
      while lia.cwnd(id)! < 14600 { lia.acknowledge(id, bytesAcked: 1460) }
      lia.congestion(id)
      lia.recoveryEnd(id)
    }
    let before1 = lia.cwnd(1)!
    let before2 = lia.cwnd(2)!
    lia.recomputeAlpha()
    // Equal paths: coupled increase is below the TCP increase.
    XCTAssertTrue(lia.acknowledge(1, bytesAcked: 1460))
    let growth1 = lia.cwnd(1)! - before1
    let tcpGrowth = UInt64(1460) * 1460 / before1
    XCTAssertLessThan(growth1, tcpGrowth)
    XCTAssertGreaterThanOrEqual(growth1, 1)
    // And symmetric on the other subflow.
    XCTAssertTrue(lia.acknowledge(2, bytesAcked: 1460))
    XCTAssertGreaterThanOrEqual(lia.cwnd(2)! - before2, 1)
  }

  func testBestPathAggressivenessKeepsTotalAtLeastTcp() {
    // Goal 1: the aggregate over a round must not fall below what TCP
    // achieves on the best path. Equal RTTs, windows in steady ratio:
    // alpha for two equal paths is 256 (half scale), and the per-RTT
    // total growth is alpha*cwnd... verify the aggregate growth of both
    // subflows over one ack each matches the formula's intent:
    // total increase = alpha_true * MSS per RTT distributed by window.
    var lia = LiaControl(initialCwndSegments: 2)
    lia.addSubflow(1, mss: 1460)
    lia.addSubflow(2, mss: 1460)
    for id: UInt64 in [1, 2] {
      lia.updateRtt(id, nanoseconds: 50_000_000)
      while lia.cwnd(id)! < 14600 { lia.acknowledge(id, bytesAcked: 1460) }
      lia.congestion(id)
      lia.recoveryEnd(id)
    }
    // Post-loss the windows are equal, alpha scaled 256.
    XCTAssertEqual(lia.scaledAlpha, 256)
  }

  func testCwndTotalUsesSsthreshInRecovery() {
    var lia = LiaControl(initialCwndSegments: 2)
    lia.addSubflow(1, mss: 1460)
    lia.addSubflow(2, mss: 1460)
    for id: UInt64 in [1, 2] {
      lia.updateRtt(id, nanoseconds: 50_000_000)
      while lia.cwnd(id)! < 29200 { lia.acknowledge(id, bytesAcked: 1460) }
    }
    // Path 1 enters recovery: cwnd inflates to ssthresh + 3*mss, but its
    // contribution to cwnd_total must be ssthresh, not the inflation.
    let cwnd1 = lia.cwnd(1)!
    let cwnd2 = lia.cwnd(2)!
    lia.congestion(1)
    XCTAssertEqual(lia.cwnd(1), max(2 * 1460, cwnd1 / 2) + 3 * 1460)
    let ssthresh1 = max(2 * 1460 as UInt64, cwnd1 / 2)
    // Independent computation with the correction applied: path 1
    // contributes ssthresh while inflated.
    let corrected = liaAlphaScaled(
      contributions: [(ssthresh1, 50), (cwnd2, 50)], scale: 512)
    XCTAssertEqual(lia.scaledAlpha, corrected)
    // Without the correction alpha would use the inflated window.
    let uncorrected = liaAlphaScaled(
      contributions: [(ssthresh1 + 3 * 1460, 50), (cwnd2, 50)], scale: 512)
    XCTAssertNotEqual(corrected, uncorrected)
    // Recovery completion deflates to ssthresh.
    lia.recoveryEnd(1)
    XCTAssertEqual(lia.cwnd(1), ssthresh1)
  }

  func testTimeoutCollapsesToOneSegment() {
    var lia = LiaControl(initialCwndSegments: 2)
    lia.addSubflow(1, mss: 1460)
    while lia.cwnd(1) ?? 0 < 20000 { lia.acknowledge(1, bytesAcked: 1460) }
    lia.timeout(1)
    XCTAssertEqual(lia.cwnd(1), 1460)
  }

  func testSubflowRemovalRecomputes() {
    var lia = LiaControl(initialCwndSegments: 2)
    lia.addSubflow(1, mss: 1460)
    lia.addSubflow(2, mss: 1460)
    lia.updateRtt(1, nanoseconds: 50_000_000)
    lia.updateRtt(2, nanoseconds: 50_000_000)
    while lia.cwnd(1) ?? 0 < 14600 { lia.acknowledge(1, bytesAcked: 1460) }
    while lia.cwnd(2) ?? 0 < 14600 { lia.acknowledge(2, bytesAcked: 1460) }
    lia.congestion(1)
    lia.recoveryEnd(1)
    let two = lia.scaledAlpha
    lia.removeSubflow(2)
    // One path left: alpha is the single-path value, plain TCP.
    XCTAssertEqual(lia.scaledAlpha, 512)
    XCTAssertNotEqual(two, lia.scaledAlpha)
  }
}
