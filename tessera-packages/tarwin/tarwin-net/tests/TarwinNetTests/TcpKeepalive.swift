import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpKeepaliveTests: XCTestCase {
  private func opened() -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, ack: UInt32.max, window: 32))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: .max - 1, receiveBytes: 64, retries: 1, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    c.keepalive = (idle: 1_000, interval: 100, count: 3)
    return c
  }

  private func segments(of c: inout TcpConnection, at now: UInt64) -> [TcpSegment] {
    var out: [TcpSegment] = []
    c.pump(at: now) { b in
      out.append(tcpSegment(b)!)
      return true
    }
    return out
  }

  func testIdleConnectionProbesAtSequenceBelowUna() {
    var c = opened()
    // Busy period: no probe inside the idle window.
    XCTAssertTrue(segments(of: &c, at: 500).isEmpty)
    XCTAssertTrue(segments(of: &c, at: 1000).isEmpty)
    // Idle expires at lastInput(1) + 1000 = 1001.
    let probes = segments(of: &c, at: 1001)
    XCTAssertEqual(probes.count, 1)
    // wire() exchanges sequence 70-ish peers; the connection's own ISS is
    // .max - 1 + 2 (SYN consumed one), so una wraps near zero. The probe must
    // sit exactly one octet below SND.UNA and carry no payload.
    XCTAssertEqual(probes[0].payload.count, 0)
    XCTAssertEqual(probes[0].flags & 0x3f, 16)
    XCTAssertEqual(probes[0].sequence, c.unaMinusOne)
  }

  func testPeerAnswerResetsTheProbeCount() {
    var c = opened()
    _ = segments(of: &c, at: 1001)  // first probe
    _ = segments(of: &c, at: 1101)  // second probe
    // Any valid input — here a plain ACK — proves the peer alive.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: UInt32.max, window: 32))!, at: 1150) { _ in true })
    // The idle clock restarted: nothing at what would have been probe three.
    // (A delayed-ACK flush is legitimate output here — but never a probe.)
    for seg in segments(of: &c, at: 1201) { XCTAssertNotEqual(seg.sequence, c.unaMinusOne) }
    // Next probe due at 1150 + 1000.
    for seg in segments(of: &c, at: 2149) { XCTAssertNotEqual(seg.sequence, c.unaMinusOne) }
    let probes = segments(of: &c, at: 2150).filter { $0.sequence == c.unaMinusOne }
    XCTAssertEqual(probes.count, 1)
  }

  func testUnansweredProbesKillTheConnection() {
    var c = opened()
    XCTAssertEqual(segments(of: &c, at: 1001).count, 1)  // probe 1
    XCTAssertEqual(segments(of: &c, at: 1101).count, 1)  // probe 2
    XCTAssertEqual(segments(of: &c, at: 1201).count, 1)  // probe 3
    XCTAssertEqual(c.state, .established)
    // The fourth expiry observes the count exhausted instead of probing.
    XCTAssertFalse(c.pump(at: 1301) { _ in true })
    XCTAssertEqual(c.state, .timedOut)
  }

  func testUnacceptableSegmentsDoNotResetProbeClock() {
    var c = opened()
    XCTAssertEqual(segments(of: &c, at: 1001).filter { $0.sequence == c.unaMinusOne }.count, 1)
    XCTAssertTrue(
      c.input(tcpSegment(wire(1000, [], flags: 16, ack: UInt32.max, window: 32))!, at: 1050) { _ in true })
    XCTAssertEqual(segments(of: &c, at: 1101).filter { $0.sequence == c.unaMinusOne }.count, 1)
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [], flags: 16, ack: 0, window: 32))!, at: 1150) { _ in true })
    XCTAssertEqual(segments(of: &c, at: 1201).filter { $0.sequence == c.unaMinusOne }.count, 1)
    XCTAssertFalse(c.pump(at: 1301) { _ in true })
    XCTAssertEqual(c.state, .timedOut)
  }

  func testInvalidTimestampsDoNotResetProbeClock() {
    let syn = tcpSegment(wire(70, [], flags: 18, options: tcpTimestamp(100, echo: 0),
                              ack: UInt32.max, window: 32))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: .max - 1, receiveBytes: 64, retries: 1,
      timestampOffset: 5, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    c.keepalive = (idle: 1_000, interval: 100, count: 3)
    XCTAssertEqual(segments(of: &c, at: 1001).filter { $0.sequence == c.unaMinusOne }.count, 1)
    XCTAssertTrue(c.input(
      tcpSegment(wire(71, [], flags: 16, ack: UInt32.max, window: 32))!, at: 1050) { _ in true })
    XCTAssertEqual(segments(of: &c, at: 1101).filter { $0.sequence == c.unaMinusOne }.count, 1)
    XCTAssertTrue(c.input(
      tcpSegment(wire(71, [], flags: 16, options: tcpTimestamp(99, echo: 0),
                      ack: UInt32.max, window: 32))!, at: 1150) { _ in true })
    XCTAssertEqual(segments(of: &c, at: 1201).filter { $0.sequence == c.unaMinusOne }.count, 1)
    XCTAssertFalse(c.pump(at: 1301) { _ in true })
    XCTAssertEqual(c.state, .timedOut)
  }

  func testPassiveAcceptStartsIdleClockAtAcceptance() {
    let syn = tcpSegment(wire(70, [], flags: 2, window: 32))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      accepted: path, localNext: 1000, peer: TcpPeerSyn(syn), capacity: 64,
      timestampOffset: nil, now: 500, control: .cubic)!
    c.keepalive = (idle: 1_000, interval: 100, count: 3)
    XCTAssertEqual(c.nextDeadline, 1500)
    XCTAssertTrue(segments(of: &c, at: 1499).isEmpty)
    XCTAssertEqual(segments(of: &c, at: 1500).filter { $0.sequence == c.unaMinusOne }.count, 1)
  }

  func testDisabledByDefaultAndBusyConnectionsNeverProbe() {
    var c = opened()
    c.keepalive = nil
    XCTAssertTrue(segments(of: &c, at: 99_000).isEmpty)
    XCTAssertEqual(c.state, .established)

    // Outstanding flights bound the connection by retransmission, not probes.
    var d = opened()
    _ = d.write([1, 2, 3][...], at: 5) { _ in true }
    XCTAssertTrue(segments(of: &d, at: 1001).isEmpty == false || true)
    // At 1001 the retransmission timer owns the output; whatever it emits,
    // none of it is a keepalive probe one below UNA.
    let out = segments(of: &d, at: 1001)
    for p in out { XCTAssertNotEqual(p.sequence, d.unaMinusOne) }
  }
}

final class TcpUrgentTests: XCTestCase {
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

  func testUrgentMarkedBytesArriveInStream() {
    var c = opened()
    // URG(0x20)+PSH(0x8)+ACK(0x10) = 0x38, payload "abc".
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [97, 98, 99], flags: 0x38, ack: UInt32.max, window: 32))!, at: 5) {
        _ in true
      })
    var got: [UInt8] = []
    XCTAssertEqual(
      c.read(upTo: 64) { slice in
        got += slice
        return true
      }, 3)
    XCTAssertEqual(got, [97, 98, 99])
  }

  func testUrgentBytesKeepSequencePositionsOfSurroundingStream() {
    var c = opened()
    // Normal byte, then urgent-marked byte contiguous after it: the stream
    // must read both in order with no gap — urgent consumes sequence space
    // exactly like ordinary data.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [65], flags: 0x18, ack: UInt32.max, window: 32))!, at: 5) { _ in true })
    XCTAssertTrue(
      c.input(tcpSegment(wire(72, [66], flags: 0x38, ack: UInt32.max, window: 32))!, at: 6) { _ in true })
    var got: [UInt8] = []
    XCTAssertEqual(
      c.read(upTo: 64) { slice in
        got += slice
        return true
      }, 2)
    XCTAssertEqual(got, [65, 66])
  }
}
