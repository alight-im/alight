import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// What a connection says of a segment travels with the segment (decision
/// NET-076), and the bytes it keeps for a withdrawn source or for the
/// unaccepted data of a Fast Open SYN are held where its rings hold them.
final class TcpEmissionTests: XCTestCase {
  private static func copy(_ bytes: PacketBytes) -> [UInt8] {
    (0..<bytes.count).map { bytes[$0] }
  }

  /// The connection's first payload byte has sequence number `UInt32.max`,
  /// so `n` acknowledged bytes are the acknowledgment number `n - 1`.
  private func opened(window: UInt16) -> TcpConnection {
    let syn = tcpSegment(wire(70, [], flags: 18, ack: UInt32.max, window: window))!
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

  private static func source(_ offset: Int) -> UInt8 { UInt8(truncatingIfNeeded: offset &* 5 &+ 3) }

  func testASegmentNamesTheSourceRangeThatFollowsItAndAControlSegmentNamesNone() {
    var c = opened(window: 8000)
    let sink = TcpReferenceSink()
    let range = TcpReference(source: 7, offset: 40, count: 300)
    var named: [TcpReference?] = []
    var following: [Int] = []
    XCTAssertTrue(
      c.writeReferenced(range, release: { sink.report(source: $0, delivered: $1) }, at: 2) { (segment: TcpEmission) in
        named.append(segment.reference)
        // What the packet's own length field counts beyond the bytes handed over.
        let total = Int(segment.wire[2]) << 8 | Int(segment.wire[3])
        following.append(total - segment.wire.count)
        return true
      })
    // The segment is headers; the whole range follows it.
    XCTAssertEqual(named, [range])
    XCTAssertEqual(following, [range.count])
    // What was said of that segment is not said of the next one.
    var reset: TcpEmission?
    XCTAssertTrue(
      c.reset(at: 3) { (segment: TcpEmission) in
        reset = segment
        return true
      })
    XCTAssertNil(reset?.reference)
    XCTAssertEqual(reset?.segmentBytes, 0)
    XCTAssertEqual(reset?.referenceChecksumPartial, false)
  }

  func testARefusedSegmentIsOfferedAgainWithTheSameRange() {
    var c = opened(window: 8000)
    let sink = TcpReferenceSink()
    let range = TcpReference(source: 9, offset: 0, count: 300)
    var offered: [TcpReference?] = []
    _ = c.writeReferenced(range, release: { sink.report(source: $0, delivered: $1) }, at: 2) { (segment: TcpEmission) in
      offered.append(segment.reference)
      return false
    }
    _ = c.pump(at: 3) { (segment: TcpEmission) in
      offered.append(segment.reference)
      return true
    }
    XCTAssertEqual(offered, [range, range])
  }

  func testAWithdrawnSourceIsReadIntoTheStreamAndSentAgainAsOwnedBytes() {
    var c = opened(window: 8000)
    let sink = TcpReferenceSink()
    let range = TcpReference(source: 7, offset: 40, count: 300)
    XCTAssertTrue(c.writeReferenced(range, release: { sink.report(source: $0, delivered: $1) }, at: 2) { (_: TcpEmission) in true })
    var reads: [(Int, Int)] = []
    XCTAssertTrue(
      c.adoptReferences(7) { (offset: Int, room: UnsafeMutableRawBufferPointer) in
        reads.append((offset, room.count))
        for index in 0..<room.count { room[index] = Self.source(offset + index) }
        return true
      })
    XCTAssertEqual(reads.map(\.1).reduce(0, +), 300)
    XCTAssertEqual(reads.map(\.0).min(), 40)
    XCTAssertEqual(sink.report(for: 7), false)
    // The retransmission carries the bytes itself and names no source.
    var again: [UInt8] = []
    var named = false
    _ = c.pump(at: 10_000_000_000) { (segment: TcpEmission) in
      named = named || segment.reference != nil
      again += tcpSegment(Self.copy(segment.wire)).map { Array($0.payload) } ?? []
      return true
    }
    XCTAssertFalse(named)
    XCTAssertEqual(again, (40..<340).map { Self.source($0) })
  }

  func testASourceThatCannotBeReadIsStillHeld() {
    var c = opened(window: 8000)
    let sink = TcpReferenceSink()
    let range = TcpReference(source: 7, offset: 0, count: 300)
    XCTAssertTrue(c.writeReferenced(range, release: { sink.report(source: $0, delivered: $1) }, at: 2) { (_: TcpEmission) in true })
    XCTAssertFalse(
      c.adoptReferences(7) { (_: Int, _: UnsafeMutableRawBufferPointer) in false })
    XCTAssertTrue(sink.isEmpty)
    var named: [TcpReference?] = []
    _ = c.pump(at: 10_000_000_000) { (segment: TcpEmission) in
      named.append(segment.reference)
      return true
    }
    XCTAssertEqual(named, [range])
  }

  /// The hold table is memory fixed at creation (decision NET-106): once
  /// every record is taken a further referenced write is refused — the
  /// caller copies instead — until a hold leaves, here by withdrawal.
  func testAFullReferenceHoldTableRefusesUntilAHoldLeaves() {
    var c = opened(window: 60_000)
    // Drain every referenced write into flights so the fixed output record
    // ring (NET-107) is not the limit being tested: the holds
    // themselves are the table under test here.
    c.corkSmallWrites = false
    let sink = TcpReferenceSink()
    let holds = TcpConnectionLayout.holdRecords
    for source in 1...UInt64(holds) {
      XCTAssertTrue(
        c.writeReferenced(
          TcpReference(source: source, offset: 0, count: 8),
          release: { sink.report(source: $0, delivered: $1) }, at: source + 1
        ) { (_: TcpEmission) in true },
        "referenced write \(source) refused before the table was full")
    }
    XCTAssertEqual(c.heldReferenceCount, holds)
    let extra = TcpReference(source: UInt64(holds) + 1, offset: 0, count: 8)
    XCTAssertFalse(
      c.writeReferenced(extra, release: { sink.report(source: $0, delivered: $1) }, at: UInt64(holds) + 2)
      { (_: TcpEmission) in true })
    // The oldest source leaves; its record is free for the write refused before.
    XCTAssertTrue(
      c.adoptReferences(1) { (_: Int, room: UnsafeMutableRawBufferPointer) in
        for index in 0..<room.count { room[index] = 0 }
        return true
      })
    XCTAssertEqual(sink.report(for: 1), false)
    XCTAssertTrue(
      c.writeReferenced(extra, release: { sink.report(source: $0, delivered: $1) }, at: UInt64(holds) + 3)
      { (_: TcpEmission) in true })
    XCTAssertEqual(c.heldReferenceCount, holds)
  }

  /// A SYN whose data the peer took only a part of: the rest stays in the
  /// flight and is sent, acknowledged in parts and sent again as the same
  /// bytes of the stream.
  func testUnacceptedFastOpenDataIsKeptInPlaceThroughPartialAcknowledgments() {
    let data = (0..<40).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 1) }
    var c = TcpConnection(
      path: TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 33092, remotePort: 80,
        mtu: 1500)!,
      initialSequence: 100, receiveBytes: 64)!
    XCTAssertTrue(
      c.connect(at: 0, fastOpen: .cookie((1...16).map(UInt8.init)), data: data[...]) { _ in true })
    let options: [UInt8] = [2, 4, 0, 100, 4, 2, 1, 1]
    // The peer acknowledges the SYN and thirteen bytes of its data.
    let accepted = 13
    let synAck = tcpSegment(
      wire(500, [], flags: 18, options: options, ack: 101 + UInt32(accepted), window: 64))!
    XCTAssertTrue(c.input(synAck, at: 1) { _ in true })
    XCTAssertEqual(c.fastOpenAcceptedBytes, accepted)
    XCTAssertEqual(Int(c.unacknowledged), data.count - accepted)
    var sent: [TcpSegment] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      sent.append(tcpSegment(bytes)!)
      return true
    }
    XCTAssertTrue(c.pump(at: 1, emit: emit))
    XCTAssertEqual(sent.last?.sequence, 101 + UInt32(accepted))
    XCTAssertEqual(sent.last.map { Array($0.payload) }, Array(data[accepted...]))
    // Seven more bytes are acknowledged; what is sent again starts after them.
    let more = accepted + 7
    let partial = tcpSegment(wire(501, [], flags: 16, ack: 101 + UInt32(more), window: 64))!
    XCTAssertTrue(c.input(partial, at: 2) { _ in true })
    XCTAssertEqual(Int(c.unacknowledged), data.count - more)
    sent = []
    _ = c.pump(at: 20_000_000_000, emit: emit)
    XCTAssertEqual(sent.first?.sequence, 101 + UInt32(more))
    XCTAssertEqual(sent.first.map { Array($0.payload) }, Array(data[more...]))
    // The last acknowledgment leaves nothing in flight.
    let last = tcpSegment(
      wire(501, [], flags: 16, ack: 101 + UInt32(data.count), window: 64))!
    XCTAssertTrue(c.input(last, at: 20_000_000_001) { _ in true })
    XCTAssertEqual(c.unacknowledged, 0)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds to withdraw a source the stream still refers to `bytes`
  /// bytes of, some sent and the rest waiting.
  private func withdraw(bytes: Int) -> UInt64 {
    var c = opened(window: 60_000)
    let sink = TcpReferenceSink()
    let range = TcpReference(source: 7, offset: 0, count: bytes)
    XCTAssertTrue(c.writeReferenced(range, release: { sink.report(source: $0, delivered: $1) }, at: 2) { (_: TcpEmission) in true })
    var read = 0
    let start = Self.nanoseconds()
    let adopted = c.adoptReferences(7) { (offset: Int, room: UnsafeMutableRawBufferPointer) in
      room.initializeMemory(as: UInt8.self, repeating: UInt8(truncatingIfNeeded: offset))
      read += room.count
      return true
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertTrue(adopted)
    XCTAssertEqual(read, bytes)
    XCTAssertEqual(sink.count, 1)
    return elapsed
  }

  func testWithdrawingASourceCostsTheBytesItHeldAndNotMoreAsTheyGrow() {
    _ = withdraw(bytes: 100_000)
    let few = (0..<5).map { _ in withdraw(bytes: 200_000) }.min()!
    // The fixed output byte ring is one MiB (NET-107). Keep the large
    // withdrawal inside it: a source whose unflown remainder owes more
    // memory than the ring has is refused rather than truncated, which
    // TcpOutputSlabTests covers exactly.
    let many = (0..<5).map { _ in withdraw(bytes: 800_000) }.min()!
    let small = Double(few) / 200_000
    let large = Double(many) / 800_000
    print("tcp withdraw: \(small) ns/byte over 200 KB, \(large) ns/byte over 800 KB")
    XCTAssertLessThan(large, small * 3, "withdrawal cost per byte grew: \(small) to \(large)")
  }
}
