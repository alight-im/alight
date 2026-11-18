import XCTest

@testable import TarwinNet

final class FlowPacingTests: XCTestCase {
  func testDepartureSpacingMatchesRate() {
    // 1 GB/s = 1 byte per ns. 1500-byte packets depart 1500 ns apart.
    var p = FlowPacer(rate: 1_000_000_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 10_000), 10_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 10_100), 11_500)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 11_600), 13_000)
  }

  func testQuietFlowRestartsAtNowWithoutBanking() {
    var p = FlowPacer(rate: 1_000_000_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 0), 0)
    // Idle far past the departure time: no credit, next is now.
    XCTAssertEqual(p.schedule(bytes: 1500, now: 1_000_000), 1_000_000)
    // ...but a following packet still waits its own transmission time.
    XCTAssertEqual(p.schedule(bytes: 1500, now: 1_000_001), 1_001_500)
  }

  func testDisarmedPacerImposesNoDelay() {
    var p = FlowPacer(rate: 0)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 777), 777)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 778), 778)
    p.setRate(1_000_000_000)
    XCTAssertEqual(p.schedule(bytes: 1500, now: 779), 779)
    XCTAssertEqual(p.schedule(bytes: 1, now: 780), 779 + 1500)
  }

  func testTinyRateSaturatesInsteadOfWrapping() {
    var p = FlowPacer(rate: 1)  // 1 byte per second
    // Depart near the clock ceiling with centuries of gap ahead: the
    // accumulated departure saturates at .max instead of wrapping.
    _ = p.schedule(bytes: 65535, now: .max - 100)
    // Even after time passes (small `now`, monotonic test clock restart
    // impossible in practice — this exercises the stored saturating value),
    // the answer is the ceiling, never a small wrapped time.
    XCTAssertEqual(p.schedule(bytes: 1, now: 5), .max)
  }

  func testPacingRateConversion() {
    // 15000-byte window over 10 ms RTT = 1.5 MB/s.
    XCTAssertEqual(pacingRate(windowBytes: 15_000, srttNanos: 10_000_000), 1_500_000)
    XCTAssertEqual(pacingRate(windowBytes: 1500, srttNanos: 0), 0)
  }

  func testFlowKeyDiscriminatesEveryTupleElement() {
    let base = flowKey(
      family: .v4, source: [10, 0, 0, 1], destination: [10, 0, 0, 2], sourcePort: 1000,
      destinationPort: 80, transportProtocol: 6)
    XCTAssertNotEqual(base, 0)
    // Deterministic.
    XCTAssertEqual(
      base,
      flowKey(
        family: .v4, source: [10, 0, 0, 1], destination: [10, 0, 0, 2], sourcePort: 1000,
        destinationPort: 80, transportProtocol: 6))
    func variant(
      family: IpFamily = .v4, source: [UInt8] = [10, 0, 0, 1],
      destination: [UInt8] = [10, 0, 0, 2], sourcePort: UInt16 = 1000,
      destinationPort: UInt16 = 80, proto: UInt8 = 6
    ) -> UInt64 {
      flowKey(
        family: family, source: source, destination: destination, sourcePort: sourcePort,
        destinationPort: destinationPort, transportProtocol: proto)
    }
    XCTAssertNotEqual(base, variant(source: [10, 0, 0, 3]))
    XCTAssertNotEqual(base, variant(destination: [10, 0, 0, 3]))
    XCTAssertNotEqual(base, variant(sourcePort: 1001))
    XCTAssertNotEqual(base, variant(destinationPort: 81))
    XCTAssertNotEqual(base, variant(proto: 17))
    // The reversed tuple is a different flow.
    XCTAssertNotEqual(
      base, variant(source: [10, 0, 0, 2], destination: [10, 0, 0, 1], sourcePort: 80,
        destinationPort: 1000))
  }

  func testFlowKeyAvalancheAcrossManyInputs() {
    // Sanity: 1000 distinct flows should produce essentially distinct keys.
    var seen = Set<UInt64>()
    for i in 0..<1000 {
      seen.insert(
        flowKey(
          family: .v4, source: [10, 0, UInt8(i >> 8), UInt8(i & 0xff)], destination: [10, 1, 0, 1],
          sourcePort: UInt16(i), destinationPort: 443, transportProtocol: 6))
    }
    XCTAssertGreaterThan(seen.count, 990)
  }
}
