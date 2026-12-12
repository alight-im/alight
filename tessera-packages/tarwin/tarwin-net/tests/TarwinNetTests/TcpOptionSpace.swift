import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The inline option room of a segment and the helpers that fill it
/// (decision NET-068), checked against the package's own parsers and the
/// one-piece forms they extend.
final class TcpOptionSpaceTests: XCTestCase {
  /// What `body` leaves in a fresh option space of `limit` bytes.
  private func composed(limit: Int = 40, _ body: (inout PacketWriter) -> Void) -> [UInt8] {
    var space = TcpOptionSpace()
    return space.compose(limit: limit) {
      body(&$0)
      return $0.count
    } then: { held in (0..<held.count).map { held[$0] } }
  }

  /// The multipath option bodies a segment carrying `options` parses to,
  /// each without its subtype's framing stripped: the bytes after the length.
  private func multipathBodies(_ options: [UInt8]) throws -> [[UInt8]] {
    let path = try XCTUnwrap(
      TcpPath(
        local: NetAddress(v4: 0x0a00_0002), remote: NetAddress(v4: 0x0a00_0001), localPort: 4000,
        remotePort: 4242, mtu: 1500))
    let packet = path.encode(1, 2, 16, 1024, options, [], ae: false)
    let segment = try XCTUnwrap(tcpSegment(packet))
    return segment.options.multipath.map { Array($0.body) }
  }

  /// A body of `count` bytes counting up from `first`.
  private func body(_ count: Int, first: UInt8 = 1) -> (inout PacketWriter) -> Bool {
    { writer in
      for offset in 0..<count where !writer.append(first &+ UInt8(offset)) { return false }
      return true
    }
  }

  func testAMultipathOptionParsesBackWithItsBody() throws {
    for count in [1, 2, 10, 18, 38] {
      var outcome = TcpOptionWrite.absent
      let bytes = composed { outcome = writeMultipathOption(to: &$0, self.body(count)) }
      XCTAssertEqual(outcome, .written)
      XCTAssertEqual(try multipathBodies(bytes), [(0..<count).map { 1 &+ UInt8($0) }])
      XCTAssertEqual(bytes.count, count + 2)
    }
  }

  func testAnOptionThatDoesNotFitOrDoesNotExistLeavesTheWriterAlone() {
    var tight = TcpOptionWrite.written
    var missing = TcpOptionWrite.written
    var failed = TcpOptionWrite.written
    var tooLong = TcpOptionWrite.written
    let bytes = composed(limit: 12) { writer in
      _ = writer.append(long: 0x0101_0101)
      tight = writeMultipathOption(to: &writer, self.body(7))
      missing = writeMultipathOption(to: &writer) { _ in true }
      failed = writeMultipathOption(to: &writer) { $0.append(9) && false }
      tooLong = writeMultipathOption(to: &writer, self.body(39))
    }
    XCTAssertEqual(tight, .noRoom)
    XCTAssertEqual(missing, .absent)
    XCTAssertEqual(failed, .absent)
    XCTAssertEqual(tooLong, .absent, "a body no header can carry is no option")
    XCTAssertEqual(bytes, [1, 1, 1, 1])
  }

  func testComposeKeepsOnlyWhatTheBodyReportsWithinItsLimit() {
    var space = TcpOptionSpace()
    var refused = false
    let kept = space.compose(limit: 6) { writer in
      _ = writer.append(long: 0x0a0b_0c0d)
      let early = writer.count
      _ = writer.append(word: 0x0e0f)
      refused = !writer.append(0x10)
      return early
    } then: { held in (0..<held.count).map { held[$0] } }
    XCTAssertTrue(refused, "the room reached past its limit")
    XCTAssertEqual(kept, [0x0a, 0x0b, 0x0c, 0x0d])
    // A second use starts over.
    XCTAssertEqual(composed { _ = $0.append(7) }, [7])
    XCTAssertEqual(composed(limit: 400) { _ = $0.append(zeros: 41) }, [])
    XCTAssertEqual(composed(limit: -3) { _ = $0.append(7) }, [])
  }

  func testPaddingReachesAWordWithOptionsTheParserSkips() throws {
    for count in 1...12 {
      var padded = false
      let bytes = composed { writer in
        _ = writeMultipathOption(to: &writer, self.body(count))
        padded = padTcpOptions(&writer)
      }
      XCTAssertTrue(padded)
      XCTAssertEqual(bytes.count % 4, 0)
      XCTAssertLessThan(bytes.count - (count + 2), 4)
      XCTAssertEqual(try multipathBodies(bytes), [(0..<count).map { 1 &+ UInt8($0) }])
    }
    var padded = true
    let bytes = composed(limit: 5) { writer in
      _ = writer.append(long: 0x0101_0101)
      _ = writer.append(1)
      padded = padTcpOptions(&writer)
    }
    XCTAssertFalse(padded)
    XCTAssertEqual(bytes.count, 5, "refused padding wrote")
  }

  /// A required or optional option of `count` body bytes placed after
  /// `stamp` bytes of timestamps and `later` bytes of other options.
  private func placed(stamp: Int, later: Int, body count: Int, limit: Int, required: Bool) -> (
    TcpOptionWrite, [UInt8]
  ) {
    var outcome = TcpOptionWrite.absent
    let bytes = composed { writer in
      _ = self.body(stamp, first: 0x40)(&writer)
      let stamped = writer
      _ = self.body(later, first: 0x80)(&writer)
      outcome = placeMultipathOption(&writer, keeping: stamped, limit: limit, required: required) {
        count == 0 ? .absent : writeMultipathOption(to: &$0, self.body(count))
      }
    }
    return (outcome, bytes)
  }

  func testAnOptionThatFitsFollowsTheOthersAndOneThatDoesNotDisplacesThem() {
    let stamp = (0..<12).map { 0x40 + UInt8($0) }
    let later = (0..<10).map { 0x80 + UInt8($0) }
    func option(_ count: Int) -> [UInt8] { [30, UInt8(count + 2)] + (0..<count).map { 1 + UInt8($0) } }

    var (outcome, bytes) = placed(stamp: 12, later: 10, body: 16, limit: 40, required: false)
    XCTAssertEqual(outcome, .written)
    XCTAssertEqual(bytes, stamp + later + option(16))

    (outcome, bytes) = placed(stamp: 12, later: 10, body: 18, limit: 40, required: false)
    XCTAssertEqual(outcome, .written)
    XCTAssertEqual(bytes, stamp + option(18), "the later options were kept over the mapping")

    // The segment's own limit can be under the header's.
    (outcome, bytes) = placed(stamp: 12, later: 10, body: 18, limit: 28, required: false)
    XCTAssertEqual(outcome, .noRoom)
    XCTAssertEqual(bytes, stamp)
    (outcome, bytes) = placed(stamp: 12, later: 10, body: 18, limit: 28, required: true)
    XCTAssertEqual(outcome, .written)
    XCTAssertEqual(bytes, stamp + option(18))

    // Nothing reaches past the header.
    (outcome, bytes) = placed(stamp: 12, later: 10, body: 30, limit: 40, required: true)
    XCTAssertEqual(outcome, .noRoom)
    XCTAssertEqual(bytes, stamp)

    (outcome, bytes) = placed(stamp: 12, later: 10, body: 0, limit: 40, required: true)
    XCTAssertEqual(outcome, .absent)
    XCTAssertEqual(bytes, stamp + later, "an absent option displaced the others")
  }

  /// The two-piece checksum for `payload` cut at `cut`.
  private func split(_ payload: [UInt8], at cut: Int, dsn: UInt64, ssn: UInt32) -> UInt16 {
    Array(payload[..<cut]).withPacketBytes { first in
      Array(payload[cut...]).withPacketBytes { second in
        mpDssChecksum(
          dsn: dsn, subflowSequence: ssn, dataLevelLength: UInt16(payload.count), payload: first,
          second)
      }
    }
  }

  func testAPayloadInTwoPiecesSumsLikeTheWholeWhereverItIsCut() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 24
    }
    for length in [1, 2, 3, 7, 64, 255, 1_461] {
      // Bytes of all ones make every carry the folding has to take.
      for fill in [nil, UInt8(0xff)] as [UInt8?] {
        let payload = (0..<length).map { _ in fill ?? UInt8(truncatingIfNeeded: next()) }
        let dsn = next() << 20 | next()
        let ssn = UInt32(truncatingIfNeeded: next())
        let whole = payload.withPacketBytes {
          mpDssChecksum(
            dsn: dsn, subflowSequence: ssn, dataLevelLength: UInt16(length), payload: $0)
        }
        for cut in 0...length {
          XCTAssertEqual(
            split(payload, at: cut, dsn: dsn, ssn: ssn), whole, "length \(length) cut at \(cut)")
        }
      }
    }
  }

  /// Where the measured sums go, so the measured work is not optimized away.
  private var sink: UInt16 = 0

  /// Nanoseconds a byte to checksum `bytes` of payload cut in the middle.
  private func cost(bytes: Int, iterations: Int) -> Double {
    let payload = (0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31) }
    var folded: UInt16 = 0
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      for round in 0..<iterations {
        folded ^= split(payload, at: bytes / 2 + (round & 1), dsn: UInt64(round), ssn: 1)
      }
    }
    sink ^= folded
    let nanoseconds =
      Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
    return nanoseconds / Double(bytes * iterations)
  }

  func testTheTwoPieceChecksumCostsThePayloadsBytes() {
    let small = cost(bytes: 1_440, iterations: 2_000)
    let large = cost(bytes: 46_080, iterations: 60)
    print("dss checksum in two pieces: \(small) ns/byte at 1440, \(large) ns/byte at 46080")
    XCTAssertLessThan(large, small * 3, "cost a byte grew with the payload: \(small) to \(large)")
  }
}
