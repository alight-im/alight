@testable import TarwinTCP
import XCTest

final class TcpControlTests: XCTestCase {
  private func emptyFlight() -> TcpFlightRecord {
    TcpFlightRecord(
      sequence: TcpSequenceNumber(0), payloadBytes: 1, firstSent: 0, lastSent: 0)
  }

  func testRttEstimatorAppliesKarnStyleMeasurementAndBackoff() {
    var estimator = TcpRttEstimator(minimumRetransmissionTimeout: 1_000_000)
    let initial = estimator.timeout
    estimator.measure(100_000_000)
    XCTAssertLessThan(estimator.timeout, initial)
    let measured = estimator.timeout
    estimator.backoff()
    XCTAssertGreaterThan(estimator.timeout, measured)
    estimator.backoff()
    XCTAssertGreaterThanOrEqual(estimator.timeout, 2 * measured - 1)
    estimator.measure(80_000_000)
    XCTAssertEqual(estimator.backoffShift, 0)
  }

  func testCubicLossFastConvergenceAndTimeoutBehavior() {
    guard var cubic = CubicControl(initialSegments: 10) else {
      return XCTFail("valid CUBIC control rejected")
    }
    let before = cubic.segments
    cubic.congestion(now: 1_000_000_000)
    XCTAssertLessThan(cubic.segments, before)
    XCTAssertFalse(cubic.slowStart)
    let reduced = cubic.segments
    cubic.acknowledge(scaledAcknowledged: CubicControl.scale, roundTripTime: 50_000_000, now: 2_000_000_000)
    XCTAssertGreaterThanOrEqual(cubic.segments, reduced)
    cubic.timeout(now: 3_000_000_000)
    XCTAssertEqual(cubic.segments, 1)
  }

  func testBbrStartupDrainsAndProducesPacingRate() {
    guard var bbr = BbrControl(maximumSegmentSize: 1_000) else {
      return XCTFail("valid BBR control rejected")
    }
    for round in 0..<4 {
      bbr.acknowledge(TcpCongestionAck(
        scaledBandwidth: 1024 * 1_000_000, deliveredBytes: 10_000,
        inflightBytes: 20_000, roundTripTime: 50_000_000,
        now: UInt64(round) * 50_000_000 + 50_000_000))
      bbr.endRound(now: UInt64(round + 1) * 50_000_000 + 1)
    }
    XCTAssertEqual(bbr.phase, .drain)
    XCTAssertGreaterThan(bbr.pacingRate, 0)
    bbr.acknowledge(TcpCongestionAck(
      scaledBandwidth: 1024 * 1_000_000, deliveredBytes: 10_000,
      inflightBytes: 100, roundTripTime: 50_000_000,
      now: 300_000_000))
    XCTAssertEqual(bbr.phase, .probeBandwidth)
  }

  func testPragueRespondsOncePerRoundAndAccumulatesFractionalReductions() {
    var prague = PragueControl(initialSegments: 10)
    let start = prague.segmentsX1024
    prague.acknowledge(
      acknowledgedBytes: 10_000, ceBytes: 5_000, maximumSegmentSize: 1_000,
      roundTripTime: 20, roundEnded: false)
    let reduced = prague.segmentsX1024
    XCTAssertLessThanOrEqual(reduced, start)
    let afterFirst = prague.segmentsX1024
    prague.acknowledge(
      acknowledgedBytes: 10_000, ceBytes: 5_000, maximumSegmentSize: 1_000,
      roundTripTime: 20, roundEnded: false)
    // A repeated CE report in the same round must not apply another
    // multiplicative decrease. Additive increase may still advance the
    // window, so the observable invariant is that the window never moves
    // below the first post-reduction value.
    XCTAssertGreaterThanOrEqual(prague.segmentsX1024, afterFirst)
    prague.acknowledge(
      acknowledgedBytes: 10_000, ceBytes: 0, maximumSegmentSize: 1_000,
      roundTripTime: 20, roundEnded: true)
    XCTAssertFalse(prague.congestionWindowReduced)
  }

  func testFlightTableSackRackRetransmitAndCumulativeAcknowledgment() {
    var storage = [emptyFlight(), emptyFlight(), emptyFlight(), emptyFlight()]
    storage.withUnsafeMutableBufferPointer { records in
      var table = TcpFlightTable(records: records)
      let first = TcpFlightRecord(
        sequence: TcpSequenceNumber(100), payloadBytes: 100,
        firstSent: 1_000, lastSent: 1_000)
      let second = TcpFlightRecord(
        sequence: TcpSequenceNumber(200), payloadBytes: 100,
        firstSent: 2_000, lastSent: 2_000)
      XCTAssertTrue(table.append(first))
      XCTAssertTrue(table.append(second))
      XCTAssertEqual(table.outstandingUnits, 200)
      XCTAssertEqual(table.payloadBytes, 200)

      let covered = table.acknowledgeSelectively(
        TcpSequenceRange(start: TcpSequenceNumber(200), end: TcpSequenceNumber(300)))
      XCTAssertEqual(covered, 100)
      XCTAssertEqual(table.outstandingUnits, 100)
      // Selective acknowledgment reduces congestion flight size but not
      // the cumulative unacknowledged payload ownership Nagle tests.
      XCTAssertEqual(table.payloadBytes, 200)

      let detection = table.detectRackLosses(
        deliveredSent: 2_000, deliveredEnd: TcpSequenceNumber(300),
        roundTripTime: 100, reorderingWindow: 0, now: 2_101)
      XCTAssertEqual(detection.newlyLostUnits, 100)
      XCTAssertEqual(detection.newlyLostFlights, 1)
      guard let lost = table.firstLost() else { return XCTFail("RACK did not mark the earlier flight lost") }
      XCTAssertEqual(lost.flight.sequence, TcpSequenceNumber(100))
      XCTAssertTrue(table.noteRetransmission(index: lost.index, now: 3_000, timestamp: nil))
      XCTAssertEqual(table.lostUnits, 0)
      XCTAssertEqual(table.outstandingUnits, 100)

      let ack = table.acknowledgeThrough(TcpSequenceNumber(300))
      XCTAssertEqual(ack.payloadBytes, 200)
      XCTAssertTrue(table.isEmpty)
      XCTAssertEqual(table.payloadBytes, 0)
    }
  }

  func testAccurateEcnNegotiationAndByteFeedback() {
    XCTAssertEqual(
      TcpAccurateEcn.clientMode(synAckAce: 0b110), .accurate(synMark: .ce))
    XCTAssertEqual(TcpAccurateEcn.serverAnswer(synAce: 0b111, synMark: .ect0, accurate: true), 0b100)

    var receiver = AccurateEcnByteReceiver()
    receiver.data(mark: .ce, bytes: 120)
    receiver.data(mark: .ect0, bytes: 80)
    let option = receiver.option()
    var sender = AccurateEcnByteSender()
    let decoded = sender.decode(option, newlyAcknowledgedBytes: 200, timestampIsNewer: false)
    XCTAssertEqual(decoded?.ce, 120)
    XCTAssertEqual(decoded?.e0, 80)
  }
}
