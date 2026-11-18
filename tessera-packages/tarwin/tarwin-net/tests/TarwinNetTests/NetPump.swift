import XCTest

@testable import TarwinNet

private final class BoxSink {
  var packets: [NetEgress] = []
  func publish(_ e: NetEgress) -> Bool {
    packets.append(e)
    return true
  }
}

final class NetPumpTests: XCTestCase {
  /// wire() emits source 192.0.2.1:80 -> destination 192.0.2.2:0x8144, so the
  /// connection under test is the mirror of that tuple.
  private func connection() -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3)!
  }

  private func established(_ pump: NetPump, _ id: UInt64) {
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    // Peer SYN/ACK: peer ISS 70, ack 1001 covers our SYN.
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testPumpEmitsWithFlowIdentityAndPacingMetadata() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    let sink = BoxSink()
    _ = pump.write(id, [1, 2, 3][...], at: 12) { e in sink.publish(e) }
    XCTAssertFalse(sink.packets.isEmpty)
    XCTAssertEqual(sink.packets[0].connection, id)
    XCTAssertNotEqual(sink.packets[0].flow, 0)
    XCTAssertEqual(sink.packets[0].notBefore, 12)  // unpaced: depart at now
    XCTAssertFalse(sink.packets[0].background)
  }

  func testPacingSpacesDepartures() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    pump.setRate(id, bytesPerSecond: 1_000_000_000)  // 1 byte/ns
    let sink = BoxSink()
    _ = pump.write(id, [1][...], at: 20) { e in sink.publish(e) }
    _ = pump.write(id, [2][...], at: 21) { e in sink.publish(e) }
    XCTAssertEqual(sink.packets.count, 2)
    // Every egress routes through the pacer: the second write's departure
    // is the first departure plus the first packet's wire-time, not `now`.
    let first = sink.packets[0], second = sink.packets[1]
    XCTAssertEqual(first.notBefore, 20)
    XCTAssertEqual(second.notBefore, 20 + UInt64(first.bytes.count))
  }

  func testTimerExpiryPumpsDueConnection() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    // SYN unacknowledged: RTO armed.
    XCTAssertNotNil(pump.nextDeadline())
    let sink = BoxSink()
    pump.expire(at: 2_000_000_000) { e in sink.publish(e) }
    XCTAssertFalse(sink.packets.isEmpty)  // retransmitted SYN
    XCTAssertNotNil(pump.nextDeadline())  // rearmed with backoff
  }

  func testInputRoutesByReversedTuple() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 5))
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testInputToUnknownTupleRoutesNowhere() {
    let pump = NetPump(capacity: 4)  // empty table
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertFalse(pump.input(syn, at: 5))
  }

  func testRemoveCleansTimersAndPacers() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    XCTAssertNotNil(pump.nextDeadline())
    pump.remove(id)
    XCTAssertNil(pump.nextDeadline())
    let sink = BoxSink()
    pump.expire(at: .max) { e in sink.publish(e) }
    XCTAssertTrue(sink.packets.isEmpty)
  }

  func testBackgroundAttributionFlowsToEgress() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection(), background: true)!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    let sink = BoxSink()
    pump.expire(at: 2_000_000_000) { e in sink.publish(e) }
    XCTAssertEqual(sink.packets.first?.background, true)
  }
}
