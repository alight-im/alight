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
    var c = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3)!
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

}
