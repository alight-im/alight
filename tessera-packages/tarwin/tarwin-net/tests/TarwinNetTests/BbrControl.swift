import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class BbrControlTests: XCTestCase {
  private let rtt: UInt64 = 50_000_000  // 50 ms
  /// 1 MB/s in scaled bytes per second.
  private let bw: UInt64 = 1_000_000 * 1024
  private func sample(
    _ c: BbrControl, bandwidth: UInt64? = nil, inflight: UInt64 = 40000,
    lost: UInt64 = 0, now: UInt64, rtt: UInt64? = nil, appLimited: Bool = false
  ) -> BbrControl.Sample {
    BbrControl.Sample(
      scaledBandwidth: bandwidth ?? bw, deliveredBytes: 1460, lostBytes: lost,
      inflightBytes: inflight, rtt: rtt ?? self.rtt, appLimited: appLimited, now: now)
  }
  private func round(_ c: inout BbrControl, _ now: UInt64, bandwidth: UInt64? = nil,
    inflight: UInt64 = 40000) {
    c.acknowledge(sample(c, bandwidth: bandwidth, inflight: inflight, now: now))
    c.endRound(now: now)
  }
  func testStartupPacingAndCwndGains() {
    var c = BbrControl(mss: 1460)!
    XCTAssertEqual(c.phase, .startup)
    c.acknowledge(sample(c, now: 1_000_000_000))
    // Pacing runs at 2.77× the measured bandwidth.
    XCTAssertEqual(c.pacingRate, bw * 2836 / 1024)
    // cwnd targets 2×BDP: 1 MB/s × 50 ms = 50000 bytes BDP → 100000 bytes.
    XCTAssertEqual(c.congestionBytes, 100000)
  }
  func testFlatBandwidthExitsStartupAfterThreeRounds() {
    var c = BbrControl(mss: 1460)!
    round(&c, 1_000_000_000)
    round(&c, 2_000_000_000)
    XCTAssertEqual(c.phase, .startup)
    round(&c, 3_000_000_000)
    round(&c, 4_000_000_000)
    XCTAssertEqual(c.phase, .drain)
  }
  func testGrowingBandwidthStaysInStartup() {
    var c = BbrControl(mss: 1460)!
    for i in 0..<6 {
      round(&c, UInt64(i + 1) * 1_000_000_000, bandwidth: bw << i)
    }
    XCTAssertEqual(c.phase, .startup)
  }
  func testDrainExitsWhenInflightFitsBdp() {
    var c = BbrControl(mss: 1460)!
    for i in 0..<4 { round(&c, UInt64(i + 1) * 1_000_000_000, inflight: 200000) }
    XCTAssertEqual(c.phase, .drain)
    // BDP is 50000 bytes; draining 200000 down to 300000 does not exit,
    // reaching the BDP does.
    c.acknowledge(sample(c, inflight: 60000, now: 5_000_000_000))
    XCTAssertEqual(c.phase, .drain)
    c.acknowledge(sample(c, inflight: 49000, now: 5_100_000_000))
    XCTAssertEqual(c.phase, .probeBandwidth)
  }
  func testProbeBandwidthCyclesPerRound() {
    var c = BbrControl(mss: 1460)!
    for i in 0..<4 { round(&c, UInt64(i + 1) * 1_000_000_000, inflight: 1000) }
    XCTAssertEqual(c.phase, .drain)
    // One acknowledgment inside drain at BDP inflight exits the phase.
    c.acknowledge(sample(c, inflight: 1000, now: 4_500_000_000))
    XCTAssertEqual(c.phase, .probeBandwidth)
    var rates: [UInt64] = []
    for i in 0..<8 {
      c.acknowledge(sample(c, inflight: 1000, now: 6_000_000_000 + UInt64(i)))
      rates.append(c.pacingRate)
      c.endRound(now: 6_000_000_000 + UInt64(i))
    }
    // Up 1.25, down 0.75, then six cruise rounds, in 1024ths of bandwidth.
    XCTAssertEqual(rates[0], bw * 1280 / 1024)
    XCTAssertEqual(rates[1], bw * 768 / 1024)
    for r in rates.dropFirst(2) { XCTAssertEqual(r, bw) }
  }
  func testProbeRttEntryAndExit() {
    var c = BbrControl(mss: 1460)!
    round(&c, 1_000_000_000)
    // Ten seconds without a smaller RTT forces a propagation re-measurement.
    c.acknowledge(sample(c, now: 11_500_000_000))
    XCTAssertEqual(c.phase, .probeRtt)
    // cwnd collapses to four segments while the pipe drains.
    XCTAssertEqual(c.congestionBytes, 4 * 1460)
    // ProbeRTT holds for at least 200 ms; the round completed inside the
    // window counts toward the one-round minimum.
    c.endRound(now: 11_600_000_000)
    XCTAssertEqual(c.phase, .probeRtt)
    c.endRound(now: 11_800_000_000)
    XCTAssertNotEqual(c.phase, .probeRtt)
  }
  func testLowerRttRefreshesFilter() {
    var c = BbrControl(mss: 1460)!
    c.acknowledge(sample(c, now: 1_000_000_000))
    c.acknowledge(sample(c, now: 11_500_000_000, rtt: 40_000_000))
    XCTAssertEqual(c.minimumRtt, 40_000_000)
    XCTAssertNotEqual(c.phase, .probeRtt)
  }
  func testLossCapsInflight() {
    var c = BbrControl(mss: 1460)!
    c.acknowledge(sample(c, inflight: 100000, lost: 1460, now: 1_000_000_000))
    // inflight_hi = beta × inflight caps the cwnd target, with beta in
    // 1024ths: 100000 × 717/1024.
    XCTAssertEqual(c.congestionBytes, 100000 * 717 / 1024)
  }
  func testAppLimitedSamplesAndTheFilter() {
    var c = BbrControl(mss: 1460)!
    round(&c, 1_000_000_000)
    // A higher application-limited sample still raises the filter: it is
    // positive evidence the path sustains at least that rate.
    c.acknowledge(sample(c, bandwidth: bw * 3, now: 2_000_000_000, appLimited: true))
    XCTAssertEqual(c.scaledBandwidth, bw * 3)
    // A lower limited sample neither lowers nor refreshes the filter: when
    // the window expires, only non-limited evidence may re-seat it.
    c.acknowledge(sample(c, bandwidth: bw, now: 2_100_000_000, appLimited: true))
    XCTAssertEqual(c.scaledBandwidth, bw * 3)
  }
  func testMaxBandwidthFilterExpires() {
    var c = BbrControl(mss: 1460)!
    round(&c, 1_000_000_000, bandwidth: bw * 4)
    // Ten rounds at a lower sustained rate decay the filter.
    for i in 0..<10 {
      round(&c, 2_000_000_000 + UInt64(i) * 1000, bandwidth: bw)
    }
    XCTAssertEqual(c.scaledBandwidth, bw)
  }
  func testTimeoutCollapsesInflightCap() {
    var c = BbrControl(mss: 1460)!
    c.acknowledge(sample(c, inflight: 100000, now: 1_000_000_000))
    c.timeout(inflight: 50000)
    XCTAssertEqual(c.congestionBytes, 1460)
  }
}
