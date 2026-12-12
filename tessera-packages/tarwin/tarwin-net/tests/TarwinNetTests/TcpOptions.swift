import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpOptionsTests: XCTestCase {
  /// Established connection, large peer window, no timestamps — mirror of
  /// the pipeline harness.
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

  func testCorkedWriteHoldsThenFlushesAt200ms() {
    var c = opened()
    var sent = 0
    func emit(_ b: [UInt8]) -> Bool {
      sent += 1
      return true
    }
    // flags 2 (more coming) on a fresh buffer: the 200 ms cork arms.
    c.enqueueOutput([UInt8](repeating: 7, count: 100), flags: 2, at: 10)
    XCTAssertFalse(c.pump(at: 10, emit: emit))
    XCTAssertEqual(sent, 0)
    XCTAssertTrue(c.pump(at: 10 + 200_000_000, emit: emit))
    XCTAssertEqual(sent, 1)
  }

  func testNoDelayDisablesTheCork() {
    var c = opened()
    c.corkSmallWrites = false
    var sent = 0
    func emit(_ b: [UInt8]) -> Bool {
      sent += 1
      return true
    }
    c.enqueueOutput([UInt8](repeating: 7, count: 100), flags: 2, at: 10)
    // Same shaped write, but pump-eligible immediately.
    XCTAssertTrue(c.pump(at: 10, emit: emit))
    XCTAssertEqual(sent, 1)
  }

  func testDefaultIsCorked() {
    let c = opened()
    XCTAssertTrue(c.corkSmallWrites)
  }
  func testSendBufferCapsFreshAdmissionWithoutDroppingAcceptedBytes() {
    var c = opened()
    func emit(_ b: [UInt8]) -> Bool { true }
    XCTAssertEqual(c.writeBuffered([UInt8](repeating: 7, count: 100)[...], at: 2, emit: emit), 100)
    XCTAssertTrue(c.setSendBufferLimit(50))
    // The 100 bytes already owned by TCP are not dropped by the shrink, but
    // they occupy the whole budget until acknowledged.
    XCTAssertEqual(c.writeBuffered([9][...], at: 3, emit: emit), 0)
    XCTAssertEqual(c.unacknowledged, 100)
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!, at: 4) { _ in true })
    XCTAssertEqual(c.writeBuffered([UInt8](repeating: 8, count: 30)[...], at: 5, emit: emit), 30)
    // With 30 bytes in flight and a 50-byte budget, a larger buffered write
    // admits exactly the remaining memory prefix even though Nagle holds its
    // emission. Endpoint acceptance and wire emission are separate facts.
    XCTAssertEqual(c.writeBuffered([UInt8](repeating: 9, count: 30)[...], at: 6, emit: emit), 20)
    XCTAssertEqual(c.sendBufferedBytes, 50)
    XCTAssertEqual(c.outputRoom, 0)
  }

  func testInvalidAndZeroSendBufferLimitsAreExact() {
    var c = opened()
    XCTAssertFalse(c.setSendBufferLimit(16 * 1024 * 1024 + 1))
    XCTAssertTrue(c.setSendBufferLimit(0))
    func emit(_ b: [UInt8]) -> Bool { true }
    XCTAssertEqual(c.write([1][...], at: 2, emit: emit), 0)
    XCTAssertEqual(c.writableBytes, 0)
    XCTAssertEqual(c.outputRoom, 0)
  }

  // MARK: - TcpUserTimeout (RFC 5482)

  func testUserTimeoutKillsConnectionWithUnacknowledgedData() {
    var c = opened()
    c.userTimeout = 5_000_000_000  // 5 s
    var sent = 0
    func emit(_ b: [UInt8]) -> Bool {
      sent += 1
      return true
    }
    // Write at t=2: data outstanding since t=2.
    XCTAssertEqual(c.write([UInt8](repeating: 7, count: 100)[...], at: 2, emit: emit), 100)
    // Just before the ceiling: alive.
    XCTAssertFalse(c.state == .timedOut)
    _ = c.pump(at: 2 + 4_999_999_999, emit: emit)
    XCTAssertNotEqual(c.state, .timedOut)
    // At the ceiling: dead, timed out — ahead of the retry budget.
    _ = c.pump(at: 2 + 5_000_000_000, emit: emit)
    XCTAssertEqual(c.state, .timedOut)
  }

  func testAcknowledgedDataEscapesTheTimeout() {
    var c = opened()
    c.userTimeout = 5_000_000_000
    func emit(_ b: [UInt8]) -> Bool { true }
    XCTAssertEqual(c.write([UInt8](repeating: 7, count: 100)[...], at: 2, emit: emit), 100)
    // Peer acknowledges everything (1001 + 100 bytes = 1101) well before the ceiling.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!, at: 3) { _ in true })
    // Nothing outstanding: the ceiling never applies.
    _ = c.pump(at: 2 + 6_000_000_000, emit: emit)
    XCTAssertNotEqual(c.state, .timedOut)
    XCTAssertEqual(c.state, .established)
  }

  func testNoTimeoutByDefault() {
    var c = opened()
    XCTAssertNil(c.userTimeout)
    func emit(_ b: [UInt8]) -> Bool { true }
    XCTAssertEqual(c.write([UInt8](repeating: 7, count: 100)[...], at: 2, emit: emit), 100)
    // Far beyond any plausible ceiling, but inside the retry budget's
    // patience: the connection is still alive.
    _ = c.pump(at: 2 + 1_000_000_000, emit: emit)
    XCTAssertNotEqual(c.state, .timedOut)
  }

  // MARK: - EndpointInfo byte counters

  func testByteCountersTrackApplicationPayload() {
    var c = opened()
    XCTAssertEqual(c.bytesSent, 0)
    XCTAssertEqual(c.bytesReceived, 0)
    func emit(_ b: [UInt8]) -> Bool { true }
    // Direct write path counts the accepted prefix.
    XCTAssertEqual(c.write([UInt8](repeating: 7, count: 100)[...], at: 2, emit: emit), 100)
    XCTAssertEqual(c.bytesSent, 100)
    // Buffered commit path counts too.
    c.enqueueOutput([UInt8](repeating: 8, count: 50), flags: 0, at: 3)
    XCTAssertEqual(c.bytesSent, 150)
    // Inbound payload delivered through read counts on the receive side.
    // Peer sequence 71 (post-SYN); 40 bytes of payload.
    let data = tcpSegment(wire(71, [UInt8](repeating: 9, count: 40), flags: 16, ack: 1101, window: 60000))!
    XCTAssertTrue(c.input(data, at: 4) { _ in true })
    var total = 0
    let n = c.read(upTo: 4096) { bytes in
      total += bytes.count
      return true
    }
    XCTAssertEqual(n, 40)
    XCTAssertEqual(c.bytesReceived, 40)
  }

  func testUnreadsOrDiscardedInputDoesNotCount() {
    var c = opened()
    func emit(_ b: [UInt8]) -> Bool { true }
    // Input that is never read counts nothing.
    let data = tcpSegment(wire(71, [UInt8](repeating: 9, count: 30), flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(data, at: 4) { _ in true })
    XCTAssertEqual(c.bytesReceived, 0)
    _ = emit
  }

}
