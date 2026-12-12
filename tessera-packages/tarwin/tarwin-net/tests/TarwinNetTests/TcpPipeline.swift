import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpPipelineTests: XCTestCase {
  /// Established connection with a large peer window and no timestamps, so
  /// one full segment is 1460 bytes and the initial congestion window is two
  /// segments.
  private func opened() -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    return c
  }
  private func ack(_ c: inout TcpConnection, _ ack: UInt32, at now: UInt64) {
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: ack, window: 60000))!, at: now) { _ in true })
  }
  func testPipelineSendsMultipleSegmentsWithinCwnd() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    // Congestion window starts at two 1460-byte segments. Of 6000 bytes,
    // exactly two full segments publish; the rest waits for acknowledgment.
    var written = 0
    while written < 6000 {
      let n = c.write(
        [UInt8](repeating: 7, count: min(1460, 6000 - written))[...], at: 2, emit: emit)
      if n == 0 { break }
      written += n
    }
    XCTAssertEqual(sent.count, 2)
    XCTAssertEqual(sent[0].payload.count, 1460)
    XCTAssertEqual(sent[1].payload.count, 1460)
    XCTAssertEqual(written, 2920)
    XCTAssertEqual(c.unacknowledged, 2920)
    XCTAssertFalse(c.pump(at: 4, emit: emit))
    XCTAssertEqual(sent.count, 2)
  }
  func testAcknowledgmentOpensCwndInSlowStart() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    // Buffer 12000 bytes one segment at a time: write, then pump publishes
    // it, until the congestion window closes.
    var buffered = 0
    while c.write([UInt8](repeating: 7, count: 1460)[...], at: 2, emit: emit) > 0 {
      buffered += 1460
    }
    XCTAssertEqual(buffered, 2920)
    // Acknowledge the first segment: slow start credits one segment per
    // acknowledged segment, doubling the window to four.
    ack(&c, 1001 + 1460, at: 10)
    // Output buffer currently holds the third segment (partially accepted);
    // drain the rest of 12000 total through write+pump cycling.
    var remaining = 12000 - buffered
    var accepted = 0
    while remaining > 0 {
      let n = c.write([UInt8](repeating: 7, count: min(1460, remaining))[...], at: 11, emit: emit)
      if n == 0 {
        guard c.pump(at: 11, emit: emit) else { break }
        continue
      }
      accepted += n
      remaining -= n
    }
    // Slow start credits one segment per acknowledged segment: the window
    // grows from two to three, so three segments end up outstanding.
    XCTAssertEqual(c.unacknowledged, 1460 * 3)
    XCTAssertGreaterThanOrEqual(sent.count, 3)
  }
  func testDuplicateAcksTriggerFastRetransmitOnce() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    var buffered = 0
    while c.write([UInt8](repeating: 7, count: 1460)[...], at: 2, emit: emit) > 0 {
      buffered += 1460
    }
    XCTAssertEqual(buffered, 2920)
    XCTAssertEqual(sent.count, 2)
    // Three duplicate acknowledgments of the oldest outstanding sequence.
    for i in 0..<3 {
      ack(&c, 1001, at: UInt64(10 + i))
    }
    let before = sent.count
    // The third one schedules exactly one fast retransmit of the oldest
    // flight; no duplicate retransmits follow without further evidence.
    XCTAssertTrue(c.pump(at: 20, emit: emit))
    XCTAssertEqual(sent.count, before + 1)
    XCTAssertEqual(sent.last?.sequence, 1001)
    XCTAssertEqual(sent.last?.payload.count, 1460)
    XCTAssertFalse(c.pump(at: 21, emit: emit))
    XCTAssertEqual(sent.count, before + 1)
  }
  func testTimeoutDropsWindowToOneSegment() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    var buffered = 0
    while c.write([UInt8](repeating: 7, count: 1460)[...], at: 2, emit: emit) > 0 {
      buffered += 1460
    }
    XCTAssertEqual(buffered, 2920)
    // Retransmission timeout at the first flight's deadline: resend oldest,
    // window collapses to one segment.
    XCTAssertTrue(c.pump(at: 1_000_000_004, emit: emit))
    XCTAssertEqual(sent.last?.sequence, 1001)
    // The cumulative acknowledgment regrows the window by one segment per
    // RFC 5681 slow start: two segments may now be outstanding.
    ack(&c, 1001 + 2920, at: 1_000_000_010)
    let drain = sent.count
    var accepted = 0
    for _ in 0..<8 {
      let n = c.write([UInt8](repeating: 7, count: 1460)[...], at: 1_000_000_011, emit: emit)
      if n == 0 { break }
      accepted += n
    }
    XCTAssertEqual(accepted, 2920)
    XCTAssertEqual(sent.count, drain + 2)
  }
  func testFastRecoveryEndsBeyondRecoveryPoint() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    var buffered = 0
    while c.write([UInt8](repeating: 7, count: 1460)[...], at: 2, emit: emit) > 0 {
      buffered += 1460
    }
    for i in 0..<3 { ack(&c, 1001, at: UInt64(10 + i)) }
    XCTAssertTrue(c.pump(at: 20, emit: emit))
    // Acknowledging everything past the recovery point ends recovery; the
    // pipe is empty and nothing remains to publish.
    ack(&c, 1001 + 2920, at: 30)
    XCTAssertEqual(c.unacknowledged, 0)
    XCTAssertFalse(c.pump(at: 31, emit: emit))
  }
}
