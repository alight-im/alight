import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A connection sends from views (decision NET-069): the payload is read
/// where the caller or a ring holds it and each segment is handed on as a
/// view of the room it was written in. The array forms are wrappers, so
/// both must put the same bytes on the wire.
final class TcpSendViewTests: XCTestCase {
  private static func copy(_ bytes: PacketBytes) -> [UInt8] {
    (0..<bytes.count).map { bytes[$0] }
  }

  /// The connection's first payload byte has sequence number `UInt32.max`,
  /// so `n` acknowledged bytes are the acknowledgment number `n - 1`.
  private func opened(window: UInt16, v6: Bool = false) -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, v6: v6, ack: UInt32.max, window: window))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: .max - 1, receiveBytes: 64, retries: 3, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    return c
  }

  func testPayloadSliceReadsAcrossBothPieces() {
    let a: [UInt8] = [1, 2, 3, 4, 5]
    let b: [UInt8] = [6, 7, 8]
    let whole = a + b
    a.withPacketBytes { first in
      b.withPacketBytes { second in
        let payload = TcpPayload(first, second)
        XCTAssertEqual(payload.count, whole.count)
        for start in 0...whole.count {
          for length in 0...(whole.count - start) {
            guard let part = payload.slice(start, length) else {
              XCTFail("slice \(start), \(length) lies inside the payload")
              continue
            }
            XCTAssertEqual(
              Self.copy(part.first) + Self.copy(part.second),
              Array(whole[start..<start + length]))
          }
        }
        XCTAssertNil(payload.slice(0, whole.count + 1))
        XCTAssertNil(payload.slice(whole.count + 1, 0))
        XCTAssertNil(payload.slice(-1, 1))
        XCTAssertNil(payload.slice(whole.count, 1))
      }
    }
    XCTAssertTrue(TcpPayload().isEmpty)
  }

  /// One exchange: writes that split into segments, queued output drained
  /// from the output ring, a retransmission read from the flight ring, a
  /// FIN and a reset.
  private func exchange(views: Bool, v6: Bool) -> [[UInt8]] {
    var c = opened(window: 8000, v6: v6)
    var sent: [[UInt8]] = []
    func arrays(_ wire: [UInt8]) -> Bool {
      sent.append(wire)
      return true
    }
    func viewed(_ segment: TcpEmission) -> Bool {
      sent.append(Self.copy(segment.wire))
      return true
    }
    func ack(_ seq: UInt32, at now: UInt64) {
      XCTAssertTrue(
        c.input(tcpSegment(wire(71, [], flags: 16, v6: v6, ack: seq, window: 8000))!, at: now) {
          _ in true
        })
    }
    let first = (0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
    let queued = (0..<700).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
    // A write takes at most one segment's worth, and the congestion
    // window holds the rest back until what was sent is acknowledged.
    var taken = 0
    var stalled = false
    while taken < first.count {
      let rest = first[taken...]
      let n =
        views
        ? rest.withPacketBytes { c.write($0, at: 2, emit: viewed) }
        : c.write(rest, at: 2, emit: arrays)
      if n == 0 {
        guard !stalled else { break }
        stalled = true
        ack(UInt32(taken) &- 1, at: 2)
        continue
      }
      stalled = false
      taken += n
    }
    XCTAssertEqual(taken, first.count)
    let buffered =
      views
      ? queued.withPacketBytes { c.writeBuffered($0, at: 4, emit: viewed) }
      : c.writeBuffered(queued[...], at: 4, emit: arrays)
    XCTAssertGreaterThan(buffered, 0)
    // Nothing more is acknowledged: the oldest flight is sent again, and
    // the queued bytes follow the acknowledgment that makes room.
    if views {
      _ = c.pump(at: 5, emit: viewed)
      _ = c.pump(at: 5_000_000_000, emit: viewed)
    } else {
      _ = c.pump(at: 5, emit: arrays)
      _ = c.pump(at: 5_000_000_000, emit: arrays)
    }
    ack(2999, at: 5_000_000_001)
    if views {
      _ = c.pump(at: 5_000_000_002, emit: viewed)
    } else {
      _ = c.pump(at: 5_000_000_002, emit: arrays)
    }
    // Everything on the wire so far is acknowledged, so the FIN may follow.
    let end = sent.compactMap { tcpSegment($0) }.map { Int($0.sequence &+ 1) + $0.payload.count }
      .max()!
    ack(UInt32(end) &- 1, at: 5_000_000_002)
    if views {
      _ = c.pump(at: 5_000_000_002, emit: viewed)
      _ = c.finish(at: 5_000_000_003, emit: viewed)
      _ = c.pump(at: 5_000_000_004, emit: viewed)
      XCTAssertTrue(c.reset(at: 5_000_000_005, emit: viewed))
    } else {
      _ = c.pump(at: 5_000_000_002, emit: arrays)
      _ = c.finish(at: 5_000_000_003, emit: arrays)
      _ = c.pump(at: 5_000_000_004, emit: arrays)
      XCTAssertTrue(c.reset(at: 5_000_000_005, emit: arrays))
    }
    return sent
  }

  func testViewAndArrayFormsPutTheSameSegmentsOnTheWire() {
    for v6 in [false, true] {
      let arrays = exchange(views: false, v6: v6)
      let views = exchange(views: true, v6: v6)
      XCTAssertEqual(views, arrays)
      // The exchange carried every byte of the writes and more: queued bytes
      // and a flight sent again.
      let payload = views.compactMap { tcpSegment($0) }.reduce(0) { $0 + $1.payload.count }
      XCTAssertGreaterThan(payload, 3000)
      XCTAssertTrue(views.contains { tcpSegment($0).map { $0.flags & 1 != 0 } ?? false })
      XCTAssertTrue(views.contains { tcpSegment($0).map { $0.flags & 4 != 0 } ?? false })
      for wire in views { XCTAssertNotNil(tcpSegment(wire), "every segment is valid on the wire") }
    }
  }

  func testRetransmissionReadsPayloadWhereTheFlightRingWrapped() {
    // Flights are acknowledged and new ones written until the ring's end
    // falls inside a flight; what is sent again must still be the bytes
    // that were written.
    var c = opened(window: 4000)
    var written: [UInt8] = []
    var last: TcpSegment?
    func emit(_ segment: TcpEmission) -> Bool {
      last = tcpSegment(Self.copy(segment.wire))
      return last != nil
    }
    var now: UInt64 = 2
    for round in 0..<40 {
      let chunk = (0..<500).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ round) }
      chunk.withPacketBytes { XCTAssertEqual(c.write($0, at: now, emit: emit), chunk.count) }
      written += chunk
      now += 1_000
      if round < 39 {
        XCTAssertTrue(
          c.input(
            tcpSegment(
              wire(71, [], flags: 16, ack: UInt32(written.count) &- 1, window: 4000))!, at: now
          ) { _ in true })
      }
    }
    last = nil
    _ = c.pump(at: now + 10_000_000_000, emit: emit)
    guard let again = last else { return XCTFail("the unacknowledged flight is sent again") }
    let start = Int(again.sequence &+ 1)
    XCTAssertEqual(start, written.count - 500)
    XCTAssertEqual(Array(again.payload), Array(written[start..<start + again.payload.count]))
    XCTAssertFalse(again.payload.isEmpty)
  }

  func testRefusedSegmentIsOfferedAgain() {
    var c = opened(window: 4000)
    let bytes: [UInt8] = [9, 8, 7, 6]
    var offered: [[UInt8]] = []
    let taken = bytes.withPacketBytes {
      c.write($0, at: 2) { (segment: TcpEmission) in
        offered.append(Self.copy(segment.wire))
        return false
      }
    }
    XCTAssertEqual(taken, 0)
    XCTAssertEqual(c.unacknowledged, 0)
    let again = bytes.withPacketBytes {
      c.write($0, at: 3) { (segment: TcpEmission) in
        offered.append(Self.copy(segment.wire))
        return true
      }
    }
    XCTAssertEqual(again, 4)
    XCTAssertEqual(offered.count, 2)
    XCTAssertEqual(offered.last.flatMap { tcpSegment($0) }.map { Array($0.payload) }, bytes)
    XCTAssertEqual(
      offered.first.flatMap { tcpSegment($0) }?.sequence,
      offered.last.flatMap { tcpSegment($0) }?.sequence)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for `rounds` sends of `bytes` each, every one acknowledged.
  private func measure(bytes: Int, rounds: Int) -> UInt64 {
    var c = opened(window: 60_000)
    let chunk = [UInt8](repeating: 0x5a, count: bytes)
    var sentBytes = 0
    var acknowledged: UInt32 = 0
    var now: UInt64 = 2
    let start = Self.nanoseconds()
    chunk.withPacketBytes { view in
      for _ in 0..<rounds {
        let n = c.write(view, at: now) { (segment: TcpEmission) in
          sentBytes += segment.wire.count
          return true
        }
        acknowledged &+= UInt32(n)
        now += 1_000
        let reply = wire(71, [], flags: 16, ack: acknowledged &- 1, window: 60_000)
        _ = c.input(tcpSegment(reply)!, at: now) { _ in true }
      }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(Int(acknowledged), bytes * rounds)
    XCTAssertGreaterThan(sentBytes, bytes * rounds)
    return elapsed
  }

  func testSendCostDoesNotGrowWithHowMuchWasSentBefore() {
    // The same segments late in a long connection cost what they cost
    // early: no send rereads what earlier sends left behind.
    _ = measure(bytes: 500, rounds: 200)
    let short = measure(bytes: 500, rounds: 2_000)
    let long = measure(bytes: 500, rounds: 20_000)
    let early = Double(short) / 2_000
    let late = Double(long) / 20_000
    print("tcp view send: \(early) ns/segment over 2000, \(late) ns/segment over 20000")
    XCTAssertLessThan(late, early * 3, "send cost grew with history: \(early) to \(late)")
  }
}
