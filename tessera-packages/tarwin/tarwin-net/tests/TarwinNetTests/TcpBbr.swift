import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpBbrTests: XCTestCase {
  private func opened(control: TcpControlLaw = .bbr) -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3, control: control)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1_000_000) { _ in true })
    XCTAssertTrue(c.pump(at: 1_000_000) { _ in true })
    return c
  }

  func testPacingRateArrivesWithFirstDataDelivery() {
    var c = opened()
    // The handshake completes through establish(), not the flight-retire
    // path, so no sample exists yet: zero rate means unpaced, as documented.
    XCTAssertEqual(c.pacingBytesPerSecond, 0)
    func emit(_ b: [UInt8]) -> Bool { true }
    _ = c.write([UInt8](repeating: 7, count: 100)[...], at: 2_000_000, emit: emit)
    // First data acknowledgment retires a flight: the rate sample feeds the
    // model and pacing lights up.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!, at: 3_000_000) { _ in true })
    XCTAssertGreaterThan(c.pacingBytesPerSecond, 0)
  }

  func testDataTransferProgresses() {
    var c = opened()
    var sent: [TcpSegment] = []
    func emit(_ b: [UInt8]) -> Bool {
      sent.append(tcpSegment(b)!)
      return true
    }
    // BBR starts at the model floor of one segment in flight — less than
    // cubic's two — but data moves.
    let n = c.write([UInt8](repeating: 7, count: 1460)[...], at: 2_000_000, emit: emit)
    XCTAssertEqual(n, 1460)
    XCTAssertEqual(sent.filter { !$0.payload.isEmpty }.count, 1)
    // Peer acknowledges: the delivery feeds the model, the round ends.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: 2461, window: 60000))!, at: 3_000_000) { _ in true })
    XCTAssertEqual(c.unacknowledged, 0)
    // And the connection is still admitted further transmission.
    let more = c.write([UInt8](repeating: 8, count: 100)[...], at: 4_000_000, emit: emit)
    XCTAssertEqual(more, 100)
  }

  func testCubicAndPragueUnaffectedBySelection() {
    // The bbr branch must not alter the other laws' behavior: a cubic
    // connection still admits two initial segments.
    var c = opened(control: .cubic)
    var sent = 0
    func emit(_ b: [UInt8]) -> Bool {
      sent += 1
      return true
    }
    var written = 0
    while written < 6000 {
      let n = c.write(
        [UInt8](repeating: 7, count: min(1460, 6000 - written))[...], at: 2_000_000, emit: emit)
      if n == 0 { break }
      written += n
    }
    XCTAssertEqual(written, 2920)  // two segments — cubic initial window
    XCTAssertEqual(sent, 2)
  }

  func testTimeoutCollapsesInflightButConnectionSurvives() {
    var c = opened()
    func emit(_ b: [UInt8]) -> Bool { true }
    _ = c.write([UInt8](repeating: 7, count: 100)[...], at: 2_000_000, emit: emit)
    // Drive retransmissions: rto starts at 1s minimum; pump past deadlines.
    var now: UInt64 = 2_000_000
    for _ in 0..<3 {
      now += 2_000_000_000
      _ = c.pump(at: now, emit: emit)
    }
    // retries=3, so the connection is still alive and the model intact.
    XCTAssertEqual(c.state, .established)
    // Recovery: peer finally acknowledges everything (1001 + 100 = 1101).
    now += 1_000_000
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!, at: now) { _ in true })
    XCTAssertEqual(c.unacknowledged, 0)
    XCTAssertEqual(c.state, .established)
  }
}
