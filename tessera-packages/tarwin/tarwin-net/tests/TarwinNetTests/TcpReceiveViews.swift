import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// A connection receives from views (decision NET-070): a segment is taken
/// as a `TcpArrival`, its payload and option bodies read where they lie in
/// the packet, and a reader is shown the received bytes where the ring
/// holds them. The array forms are wrappers, so both must behave alike.
final class TcpReceiveViewTests: XCTestCase {
  private static func copy(_ bytes: PacketBytes) -> [UInt8] {
    (0..<bytes.count).map { bytes[$0] }
  }

  private func opened(v6: Bool) -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, v6: v6, ack: UInt32.max, window: 8000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: .max - 1, receiveBytes: 64, retries: 3, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { (_: [UInt8]) in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { (_: [UInt8]) in true })
    return c
  }

  func testArrivalReadsPayloadAndOptionBodiesWhereTheyLie() {
    // MP_CAPABLE (subtype 0) and a Fast Open cookie on a SYN with payload.
    let options: [UInt8] =
      [30, 12, 0x01, 0x81, 1, 2, 3, 4, 5, 6, 7, 8] + [34, 10, 9, 8, 7, 6, 5, 4, 3, 2] + [1, 1]
    for v6 in [false, true] {
      let packet = wire(900, [41, 42, 43], flags: 2, options: options, v6: v6)
      let array = tcpSegment(packet)!
      packet.withPacketBytes { bytes in
        let parsed = parseTcpSegment(bytes)!
        let arrival = TcpArrival(parsed, of: bytes, coalescedSegments: 3)!
        XCTAssertEqual(Self.copy(arrival.payload), Array(array.payload))
        XCTAssertEqual(arrival.sequence, array.sequence)
        XCTAssertEqual(arrival.flags, array.flags)
        XCTAssertEqual(arrival.coalescedSegments, 3)
        XCTAssertEqual(arrival.options.multipathCount, array.options.multipath.count)
        for (index, option) in array.options.multipath.enumerated() {
          XCTAssertEqual(Self.copy(arrival.multipathBody(index)), Array(option.body))
          XCTAssertEqual(arrival.multipath(option.subtype).map(Self.copy), Array(option.body))
        }
        XCTAssertNil(arrival.multipath(2))
        XCTAssertEqual(arrival.fastOpenCookie.map(Self.copy), array.options.fastOpenCookie)
        XCTAssertNotNil(arrival.fastOpenCookie)
        // A segment names ranges of the packet it was parsed from; another,
        // shorter packet is refused instead of read out of bounds.
        XCTAssertNil(TcpArrival(parsed, of: bytes.slice(0, bytes.count - 1)!))
        XCTAssertNil(TcpArrival(parsed, of: bytes.slice(0, 30)!))
      }
    }
  }

  /// One exchange: in-order data, a segment ahead of a hole, the hole
  /// filled, reads that move the ring's head so later bytes cross its end,
  /// a refused segment, a duplicate and a FIN. Returns what the reader
  /// saw and every segment the connection sent.
  private func exchange(views: Bool, v6: Bool) -> (read: [UInt8], peeked: [UInt8], sent: [[UInt8]]) {
    var c = opened(v6: v6)
    var sent: [[UInt8]] = []
    var read: [UInt8] = []
    var peeked: [UInt8] = []
    var now: UInt64 = 2
    func deliver(_ seq: UInt32, _ data: [UInt8], flags: UInt8 = 16, admit: Bool = true) {
      let packet = wire(seq, data, flags: flags, v6: v6, ack: UInt32.max, window: 8000)
      now += 1_000
      let taken: Bool
      if views {
        taken = packet.withPacketBytes { bytes in
          let arrival = TcpArrival(parseTcpSegment(bytes)!, of: bytes)!
          return c.input(arrival, at: now, admit: { (_: TcpArrival) in admit })
        }
      } else {
        taken = c.input(tcpSegment(packet)!, at: now) { _ in admit }
      }
      XCTAssertEqual(taken, admit)
      _ = c.pump(at: now) { (wire: [UInt8]) in
        sent.append(wire)
        return true
      }
    }
    func take(_ limit: Int) {
      if views {
        _ = c.peek(upTo: limit) { (piece: PacketBytes) in peeked += Self.copy(piece) }
        _ = c.read(upTo: limit) { (piece: PacketBytes) in
          read += Self.copy(piece)
          return true
        }
      } else {
        _ = c.peek(upTo: limit) { (piece: ArraySlice<UInt8>) in peeked += piece }
        _ = c.read(upTo: limit) { (piece: ArraySlice<UInt8>) in
          read += piece
          return true
        }
      }
      now += 1_000
      _ = c.pump(at: now) { (wire: [UInt8]) in
        sent.append(wire)
        return true
      }
    }
    func bytes(_ from: Int, _ count: Int) -> [UInt8] {
      (from..<from + count).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 5) }
    }
    deliver(71, bytes(0, 20))
    deliver(71 + 30, bytes(30, 10))  // ahead of a hole
    deliver(71 + 20, bytes(20, 10), admit: false)  // refused: changes nothing
    deliver(71 + 20, bytes(20, 10))  // fills the hole
    take(25)
    deliver(71 + 40, bytes(40, 24))
    take(30)
    deliver(71 + 64, bytes(64, 40))  // crosses the ring's end
    deliver(71 + 64, bytes(64, 40))  // duplicate
    take(1000)
    deliver(71 + 104, bytes(104, 7), flags: 17)
    take(1000)
    XCTAssertTrue(c.endOfInput)
    XCTAssertEqual(read, bytes(0, 111))
    return (read, peeked, sent)
  }

  func testViewAndArrayFormsReceiveAlike() {
    for v6 in [false, true] {
      let arrays = exchange(views: false, v6: v6)
      let views = exchange(views: true, v6: v6)
      XCTAssertEqual(views.read, arrays.read)
      XCTAssertEqual(views.peeked, arrays.peeked)
      XCTAssertEqual(views.peeked, views.read)
      XCTAssertEqual(views.sent, arrays.sent)
      XCTAssertFalse(views.sent.isEmpty)
    }
  }

  func testReadableBytesAreShownInTwoPiecesAcrossTheRingsEnd() {
    var w = TcpReceiveWindow(next: 100, capacity: 16, sackNegotiated: false)!
    func receive(_ seq: UInt32, _ values: [UInt8]) {
      values.withPacketBytes { XCTAssertTrue(w.receive(sequence: seq, flags: 16, payload: $0)) }
    }
    receive(100, Array(0..<12))
    XCTAssertEqual(w.read(upTo: 10, view: { _ in true }), 10)
    receive(112, Array(12..<24))
    for limit in [0, 1, 6, 7, 14, 100] {
      let expected = Array(UInt8(10)..<UInt8(10 + min(limit, 14)))
      w.withReadable(upTo: limit) { first, second in
        XCTAssertEqual(Self.copy(first) + Self.copy(second), expected)
        // Six bytes lie before the ring's end; the rest wrapped.
        XCTAssertEqual(first.count, min(limit, 6))
      }
      var peeked: [UInt8] = []
      XCTAssertEqual(w.peek(upTo: limit, view: { peeked += Self.copy($0) }), expected.count)
      XCTAssertEqual(peeked, expected)
    }
    // Showing takes nothing.
    XCTAssertEqual(w.readable, 14)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for `rounds` segments of `bytes` each, taken as views and
  /// read as views, every one acknowledged by the connection.
  private func measure(bytes: Int, rounds: Int) -> UInt64 {
    var c = opened(v6: false)
    let chunk = [UInt8](repeating: 0x5a, count: bytes)
    var sequence: UInt32 = 71
    var taken = 0
    var now: UInt64 = 2
    var elapsed: UInt64 = 0
    for _ in 0..<rounds {
      let packet = wire(sequence, chunk, ack: UInt32.max, window: 8000)
      now += 1_000
      let start = Self.nanoseconds()
      packet.withPacketBytes { view in
        let arrival = TcpArrival(parseTcpSegment(view)!, of: view)!
        _ = c.input(arrival, at: now, admit: { (_: TcpArrival) in true })
      }
      taken += c.read(upTo: bytes) { (piece: PacketBytes) in piece.count > 0 }
      _ = c.pump(at: now) { (_: TcpEmission) in true }
      elapsed += Self.nanoseconds() - start
      sequence &+= UInt32(bytes)
    }
    XCTAssertEqual(taken, bytes * rounds)
    return elapsed
  }

  func testReceiveCostDoesNotGrowWithHowMuchWasReceivedBefore() {
    // A segment late in a long connection costs what one costs early: no
    // arrival rereads what earlier ones delivered.
    _ = measure(bytes: 48, rounds: 200)
    let short = measure(bytes: 48, rounds: 2_000)
    let long = measure(bytes: 48, rounds: 20_000)
    let early = Double(short) / 2_000
    let late = Double(long) / 20_000
    print("tcp view receive: \(early) ns/segment over 2000, \(late) ns/segment over 20000")
    XCTAssertLessThan(late, early * 3, "receive cost grew with history: \(early) to \(late)")
  }
}
