import XCTest

@testable import TarwinNet

final class TcpDeadlineTests: XCTestCase {
  private func opened() -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, ack: UInt32.max, window: 32))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: .max - 1, receiveBytes: 64, retries: 1, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    return c
  }

  func testIdleEstablishedHasNoDeadline() {
    let c = opened()
    // SYN/ACK acknowledged our SYN implicitly; nothing outstanding, no cork,
    // no timers. Actually the handshake SYN flight may still be outstanding
    // until the peer ACKs — here the wire ack (.max) covers it, so nil.
    XCTAssertNil(c.nextDeadline)
  }

  func testUnacknowledgedWriteArmsRtoDeadline() {
    var c = opened()
    _ = c.write([1, 2, 3][...], at: 100) { _ in true }
    let d = c.nextDeadline
    XCTAssertNotNil(d)
    XCTAssertGreaterThan(d ?? 0, 100)  // RTO is in the future
    // Before the deadline no amount of waiting changes it.
    XCTAssertEqual(c.nextDeadline, d)
  }

  func testAcknowledgedWriteClearsDeadline() {
    var c = opened()
    _ = c.write([1, 2, 3][...], at: 100) { _ in true }
    XCTAssertNotNil(c.nextDeadline)
    // ACK covering the data: una wrapped to .max after the handshake, so
    // the three bytes occupy .max, 0, 1 and the covering ACK is 2.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: 2, window: 32))!, at: 200) { _ in true })
    XCTAssertNil(c.nextDeadline)
  }

  func testCorkedOutputArmsCorkDeadline() {
    var c = opened()
    // More-flag cork: partial payload held for at most 200 ms.
    c.enqueueOutput([9, 9], flags: 2, at: 500)
    let d = c.nextDeadline
    XCTAssertNotNil(d)
    XCTAssertLessThanOrEqual(d ?? .max, 500 + 200_000_000)
  }

  func testKeepaliveArmsIdleDeadline() {
    var c = opened()
    XCTAssertNil(c.nextDeadline)
    c.keepalive = (idle: 1_000, interval: 100, count: 3)
    // lastInput was 1 (the handshake SYN/ACK); idle deadline 1 + 1000.
    XCTAssertEqual(c.nextDeadline, 1001)
  }

  func testTimeWaitArmsExpiry() {
    var c = opened()
    // Close dance (mirroring TcpConnectionTests): our FIN at sequence .max
    // consumes one position, so the covering peer ACK is 0 after the wrap.
    XCTAssertTrue(c.finish(at: 10) { _ in true })
    XCTAssertEqual(c.state, .finWait1)
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 17, ack: UInt32.max, window: 32))!, at: 11) {
        _ in true
      })
    XCTAssertEqual(c.state, .closing)
    XCTAssertTrue(
      c.input(tcpSegment(wire(72, [], flags: 16, ack: 0, window: 32))!, at: 12) { _ in true })
    XCTAssertEqual(c.state, .timeWait)
    XCTAssertEqual(c.nextDeadline, 12 + 120_000_000_000)
  }
}
