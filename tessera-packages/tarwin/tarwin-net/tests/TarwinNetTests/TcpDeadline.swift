import TarwinNetIPv6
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

  func testDelayedAcknowledgementWaitsForDeadlineAndPublishesOnceDue() {
    var c = opened()
    c.delayedAcknowledgementDelay = 1_000
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [9], flags: 16, ack: UInt32.max, window: 32))!, at: 100) {
        _ in true
      })
    XCTAssertFalse(
      c.pump(at: 100) { _ in
        XCTFail("lone in-order segment acknowledged immediately")
        return true
      })
    XCTAssertEqual(c.nextDeadline, 1100)
    XCTAssertFalse(c.pump(at: 1099) { _ in true })
    // A full transmit ring must not drop the obligation: the retry is due
    // without waiting for unrelated input or retransmission pressure.
    XCTAssertFalse(c.pump(at: 1100) { _ in false })
    XCTAssertEqual(c.nextDeadline, 1100)
    var acks: [UInt32] = []
    XCTAssertTrue(
      c.pump(at: 1100) { bytes in
        if let segment = tcpSegment(bytes) { acks.append(segment.ack) }
        return true
      })
    XCTAssertEqual(acks, [72])
    XCTAssertFalse(c.pump(at: 1100) { _ in true })
  }

  func testSecondContiguousPayloadSegmentBypassesDelayedAcknowledgement() {
    var c = opened()
    c.delayedAcknowledgementDelay = 1_000
    for (sequence, now) in [(UInt32(71), UInt64(100)), (UInt32(72), UInt64(101))] {
      XCTAssertTrue(
        c.input(tcpSegment(wire(sequence, [9], flags: 16, ack: UInt32.max, window: 32))!, at: now) {
          _ in true
        })
    }
    var acks: [UInt32] = []
    XCTAssertTrue(
      c.pump(at: 101) { bytes in
        if let segment = tcpSegment(bytes) { acks.append(segment.ack) }
        return true
      })
    XCTAssertEqual(acks, [73])
  }

  func testOutOfOrderInputBypassesDelayedAcknowledgement() {
    var c = opened()
    c.delayedAcknowledgementDelay = 1_000
    XCTAssertTrue(
      c.input(tcpSegment(wire(73, [9], flags: 16, ack: UInt32.max, window: 32))!, at: 100) {
        _ in true
      })
    var acks: [UInt32] = []
    XCTAssertTrue(
      c.pump(at: 100) { bytes in
        if let segment = tcpSegment(bytes) { acks.append(segment.ack) }
        return true
      })
    XCTAssertEqual(acks, [71])
  }

  func testDataReplyPiggybacksAndCancelsDelayedAcknowledgement() {
    var c = opened()
    c.delayedAcknowledgementDelay = 1_000
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [9], flags: 16, ack: UInt32.max, window: 32))!, at: 100) {
        _ in true
      })
    var replies: [TcpSegment] = []
    XCTAssertEqual(
      c.write([7][...], at: 101) { bytes in
        if let segment = tcpSegment(bytes) { replies.append(segment) }
        return true
      }, 1)
    XCTAssertEqual(replies.last?.ack, 72)
    XCTAssertFalse(
      c.pump(at: 1100) { _ in
        XCTFail("pure ACK emitted after a data reply already piggybacked it")
        return true
      })
  }

  func testDuplicateInOrderPayloadBypassesDelayedAcknowledgement() {
    var c = opened()
    c.delayedAcknowledgementDelay = 1_000
    let segment = tcpSegment(wire(71, [9], flags: 16, ack: UInt32.max, window: 32))!
    XCTAssertTrue(c.input(segment, at: 100) { _ in true })
    XCTAssertTrue(c.input(segment, at: 101) { _ in true })
    var acks: [UInt32] = []
    XCTAssertTrue(
      c.pump(at: 101) { bytes in
        if let segment = tcpSegment(bytes) { acks.append(segment.ack) }
        return true
      })
    XCTAssertEqual(acks.last, 72)
  }

  func testDelayConfigurationIsStrictlyBelowRfcCeiling() {
    var c = opened()
    c.delayedAcknowledgementDelay = .max
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [9], flags: 16, ack: UInt32.max, window: 32))!, at: 100) {
        _ in true
      })
    XCTAssertLessThan(c.nextDeadline ?? .max, 100 + 500_000_000)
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
