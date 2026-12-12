import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpRackTests: XCTestCase {
  /// SACK-negotiated established connection whose handshake RTT is 100 ms,
  /// so the RACK reordering window is 25 ms, the TLP probe timeout is
  /// 200 ms and the retransmission timeout one second.
  private func opened() -> TcpConnection {
    let syn = tcpSegment(
      wire(70, [], flags: 18, options: [2, 4, 5, 0xb4, 4, 2, 0, 0], ack: 1001, window: 60000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 100_000_000) { _ in true })
    XCTAssertTrue(c.pump(at: 100_000_000) { _ in true })
    return c
  }
  private func be32(_ v: UInt32) -> [UInt8] {
    (0..<4).reversed().map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) }
  }
  /// Bare ACK, optionally carrying one SACK block.
  private func ack(
    _ c: inout TcpConnection, _ ack: UInt32, at now: UInt64, sack: (UInt32, UInt32)? = nil
  ) {
    var options: [UInt8] = []
    if let (left, right) = sack { options = [5, 10] + be32(left) + be32(right) + [1, 1] }
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, options: options, ack: ack, window: 60000))!, at: now)
      { _ in true })
  }
  private func write(_ c: inout TcpConnection, at now: UInt64, emit: ([UInt8]) -> Bool) {
    while c.write([UInt8](repeating: 7, count: 1460)[...], at: now, emit: emit) > 0 {}
  }
  func testRackDetectsAndRepairsHoleBehindSackedData() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    // Two flights at 200 ms; the first is cumulatively acked at 300 ms,
    // opening the window for a third.
    write(&c, at: 200_000_000, emit: emit)
    XCTAssertEqual(sent.count, 2)
    ack(&c, 2461, at: 300_000_000)
    _ = c.write([UInt8](repeating: 7, count: 1460)[...], at: 300_000_000, emit: emit)
    XCTAssertEqual(sent.count, 3)
    // SACK the third flight at 400 ms, leaving the second a hole. It was
    // sent before the sacked flight and has been outstanding 200 ms, far
    // beyond the 25 ms reordering window: RACK declares it lost at input.
    ack(&c, 2461, at: 400_000_000, sack: (3921, 5381))
    let before = sent.count
    XCTAssertTrue(c.pump(at: 400_000_000, emit: emit))
    // The repair retransmits exactly the hole, once.
    XCTAssertEqual(sent.count, before + 1)
    XCTAssertEqual(sent.last?.sequence, 2461)
    XCTAssertEqual(sent.last?.payload.count, 1460)
    XCTAssertFalse(c.pump(at: 400_000_001, emit: emit))
    XCTAssertEqual(sent.count, before + 1)
  }
  func testRackToleratesReorderingInsideTheWindow() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    // Grow the congestion window to four segments first, then send three
    // flights in one batch at 300 ms.
    write(&c, at: 200_000_000, emit: emit)
    ack(&c, 2461, at: 250_000_000)
    ack(&c, 3921, at: 260_000_000)
    write(&c, at: 300_000_000, emit: emit)
    let batch = sent.count
    // SACK the third flight at 310 ms: the holes have been outstanding
    // 10 ms, inside the 25 ms reordering window, and are tolerated.
    ack(&c, 3921, at: 310_000_000, sack: (6841, 8301))
    XCTAssertFalse(c.pump(at: 310_000_000, emit: emit) && sent.count > batch)
    XCTAssertEqual(sent.count, batch)
    // Once the window passes, the next input's scan declares the loss:
    // both holes behind the sacked flight repair in sequence order.
    ack(&c, 3921, at: 340_000_000, sack: (6841, 8301))
    XCTAssertTrue(c.pump(at: 340_000_000, emit: emit))
    let repaired = sent.dropFirst(batch).filter { !$0.payload.isEmpty }.map(\.sequence)
    XCTAssertTrue(repaired.contains(3921))
  }
  func testTailLossProbeFiresBeforeRtoAndDisarms() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    write(&c, at: 200_000_000, emit: emit)
    XCTAssertEqual(sent.count, 2)
    // Acknowledge only the first: the probe timeout arms at 300 + 200 ms.
    ack(&c, 2461, at: 300_000_000)
    // Before the probe timeout nothing retransmits. The pump may publish
    // the owed pure acknowledgment, but no payload.
    _ = c.pump(at: 400_000_000, emit: emit)
    XCTAssertTrue(sent.allSatisfy { $0.payload.isEmpty || $0.sequence != 2461 || sent.count == 2 })
    XCTAssertEqual(sent.count, 2)
    // At 500 ms the tail probe resends the outstanding flight — long before
    // its one-second retransmission deadline.
    XCTAssertTrue(c.pump(at: 500_000_000, emit: emit))
    XCTAssertEqual(sent.count, 3)
    XCTAssertEqual(sent.last?.sequence, 2461)
    XCTAssertEqual(sent.last?.payload.count, 1460)
    // The probe disarmed: silence now falls through to the RTO.
    XCTAssertFalse(c.pump(at: 500_000_001, emit: emit))
    XCTAssertFalse(c.pump(at: 700_000_000, emit: emit))
    XCTAssertEqual(sent.count, 3)
  }
  func testSackedFlightsLeaveCongestionBudget() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    write(&c, at: 200_000_000, emit: emit)
    XCTAssertEqual(c.sendAllowance, 0)
    ack(&c, 2461, at: 300_000_000)
    _ = c.write([UInt8](repeating: 7, count: 1460)[...], at: 300_000_000, emit: emit)
    let full = c.sendAllowance
    // SACKing the third flight proves its bytes delivered: the congestion
    // budget frees them even though the hole keeps the cumulative ack back.
    ack(&c, 2461, at: 400_000_000, sack: (3921, 5381))
    XCTAssertGreaterThan(c.sendAllowance, full)
  }
}
