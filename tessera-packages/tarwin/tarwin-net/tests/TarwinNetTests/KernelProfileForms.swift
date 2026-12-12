import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free forms (decision NET-036): packet views, addresses,
/// streaming digests and the deadline registry in owner-supplied storage.
final class KernelProfileFormTests: XCTestCase {
  private func withHeap<R>(capacity: Int, _ body: (TimerHeap) -> R) -> R {
    var words = [UInt64](repeating: 0, count: TimerHeap.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(TimerHeap(formatting: $0, capacity: capacity)!)
    }
  }

  private func drain(_ heap: TimerHeap, now: UInt64) -> [UInt64] {
    var out: [UInt64] = []
    while let id = heap.popDue(now: now) { out.append(id) }
    return out
  }

  // MARK: packet views

  func testPacketBytesSlicesAreBounded() {
    let bytes: [UInt8] = [1, 2, 3, 4, 0, 0]
    bytes.withPacketBytes { view in
      XCTAssertEqual(view.count, bytes.count)
      XCTAssertEqual(word(view, 0), 0x0102)
      XCTAssertEqual(long(view, 0), 0x0102_0304)
      XCTAssertNil(view.slice(4, 3))
      XCTAssertNil(view.slice(-1, 1))
      XCTAssertNil(view.suffix(from: 7))
      XCTAssertEqual(view.suffix(from: 6)?.count, 0)
      let tail = view.slice(2, 2)!
      XCTAssertEqual(tail[0], 3)
      XCTAssertEqual(tail[1], 4)
      XCTAssertTrue(view.isZero(4, 2))
      XCTAssertFalse(view.isZero(3, 2))
    }
  }

  func testPacketWriterRefusesWhatDoesNotFit() {
    var storage = [UInt8](repeating: 0xee, count: 7)
    let written: Int = storage.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      XCTAssertTrue(writer.append(word: 0x0102))
      XCTAssertTrue(writer.append(long: 0x0304_0506))
      // A refused write leaves the cursor and the bytes alone.
      XCTAssertFalse(writer.append(word: 0x0708))
      XCTAssertFalse(writer.append(zeros: 2))
      XCTAssertTrue(writer.append(9))
      XCTAssertFalse(writer.append(10))
      return writer.count
    }
    XCTAssertEqual(written, 7)
    XCTAssertEqual(storage, [1, 2, 3, 4, 5, 6, 9])
  }

  func testPacketWriterPatchesAndCopies() {
    let address = NetAddress([203, 0, 113, 9])!
    var storage = [UInt8](repeating: 0, count: 12)
    storage.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      XCTAssertTrue(writer.append(zeros: 2))
      XCTAssertTrue(writer.append(address))
      [7, 8, 9].withPacketBytes { XCTAssertTrue(writer.append($0)) }
      // Longer than what remains: nothing is copied.
      [1, 2, 3, 4].withPacketBytes { XCTAssertFalse(writer.append($0)) }
      XCTAssertEqual(writer.remaining, 3)
      // A length field is patched once the body is known.
      writer.set(word: 0, UInt16(writer.count))
      XCTAssertEqual(word(writer.written, 0), 9)
      XCTAssertEqual(NetAddress(writer.written, at: 2, family: .v4), address)
      [0, 9, 203, 0, 113, 9, 7, 8, 9].withPacketBytes {
        XCTAssertTrue(writer.written.equals($0))
      }
      [0, 9, 203, 0, 113, 9, 7, 8, 8].withPacketBytes {
        XCTAssertFalse(writer.written.equals($0))
      }
    }
  }

  func testChecksumMatchesArrayForm() {
    var rng: UInt64 = 99
    for length in [0, 1, 2, 3, 20, 41, 1500] {
      let bytes = (0..<length).map { _ -> UInt8 in
        rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return UInt8(truncatingIfNeeded: rng >> 40)
      }
      // Oracle: the Internet checksum definition, summed over 16-bit words
      // with end-around carry.
      var oracle: UInt32 = 7
      var at = 0
      while at < length {
        let high = UInt32(bytes[at]) << 8
        let low = at + 1 < length ? UInt32(bytes[at + 1]) : 0
        oracle += high | low
        oracle = (oracle & 0xffff) + (oracle >> 16)
        at += 2
      }
      oracle = (oracle & 0xffff) + (oracle >> 16)
      let ours = bytes.withPacketBytes { sumBytes($0, 0, length, 7) }
      XCTAssertEqual((ours & 0xffff) + (ours >> 16), oracle, "length \(length)")
    }
  }

  // MARK: addresses

  func testAddressRoundTripsBothFamilies() {
    let v4: [UInt8] = [192, 0, 2, 33]
    let v6: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 11) + [7]
    XCTAssertEqual(NetAddress(v4)?.bytes, v4)
    XCTAssertEqual(NetAddress(v6)?.bytes, v6)
    XCTAssertEqual(NetAddress(v4)?.family, .v4)
    XCTAssertEqual(NetAddress(v6)?.family, .v6)
    XCTAssertNil(NetAddress([1, 2, 3]))
    XCTAssertNil(NetAddress([UInt8](repeating: 0, count: 15)))
    // An address is read from inside a packet without copying it out.
    let packet = [0xaa, 0xbb] + v6 + [0xcc]
    packet.withPacketBytes {
      XCTAssertEqual(NetAddress($0, at: 2, family: .v6), NetAddress(v6))
      XCTAssertNil(NetAddress($0, at: 4, family: .v6))
    }
    // The same four bytes are different addresses in the two families.
    XCTAssertNotEqual(NetAddress(v4), NetAddress(v4 + [UInt8](repeating: 0, count: 12)))
  }

  func testAddressClassification() {
    XCTAssertTrue(NetAddress([224, 0, 0, 1])!.isMulticast)
    XCTAssertFalse(NetAddress([223, 255, 255, 255])!.isMulticast)
    XCTAssertTrue(NetAddress([0xff, 2] + [UInt8](repeating: 0, count: 13) + [1])!.isMulticast)
    XCTAssertTrue(NetAddress([0xfe, 0x80] + [UInt8](repeating: 0, count: 13) + [1])!.isLinkLocalV6)
    XCTAssertFalse(NetAddress([0xfe, 0xc0] + [UInt8](repeating: 0, count: 14))!.isLinkLocalV6)
    XCTAssertTrue(NetAddress.unspecified(.v6).isUnspecified)
    XCTAssertTrue(NetAddress.unspecified(.v4).isUnspecified)
    XCTAssertFalse(NetAddress([0, 0, 0, 1])!.isUnspecified)
    let inner = NetAddress([198, 51, 100, 4])!
    XCTAssertEqual(inner.v4Mapped?.mappedV4, inner)
    XCTAssertEqual(
      inner.v4Mapped?.bytes, [UInt8](repeating: 0, count: 10) + [0xff, 0xff, 198, 51, 100, 4])
    XCTAssertNil(NetAddress([0x20, 1] + [UInt8](repeating: 0, count: 14))!.mappedV4)
  }

  // MARK: digests

  private func hex(_ digest: Sha256Digest) -> String {
    digest.bytes.map { byte in
      let digits = Array("0123456789abcdef")
      return String([digits[Int(byte >> 4)], digits[Int(byte & 15)]])
    }.joined()
  }

  func testSha256KnownAnswers() {
    // FIPS 180-4 examples.
    XCTAssertEqual(
      hex([UInt8]().withPacketBytes { sha256($0) }),
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    XCTAssertEqual(
      hex(Array("abc".utf8).withPacketBytes { sha256($0) }),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    XCTAssertEqual(
      hex(
        Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8).withPacketBytes {
          sha256($0)
        }),
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
  }

  func testSha256IsIndependentOfHowInputIsSplit() {
    let message = (0..<300).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
    let whole = message.withPacketBytes { sha256($0) }
    for cut in [0, 1, 55, 56, 63, 64, 65, 128, 299, 300] {
      var hash = Sha256()
      message.withPacketBytes {
        hash.update($0.slice(0, cut)!)
        hash.update($0.suffix(from: cut)!)
      }
      XCTAssertEqual(hash.finish(), whole, "cut \(cut)")
    }
    // The typed absorbers are the bytes they spell.
    var typed = Sha256()
    typed.update(word: 0x0102)
    typed.update(long: 0x0304_0506)
    typed.update(quad: 0x0708_090a_0b0c_0d0e)
    typed.update(NetAddress([192, 0, 2, 1])!)
    let spelled: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 192, 0, 2, 1]
    XCTAssertEqual(typed.finish(), spelled.withPacketBytes { sha256($0) })
  }

  func testHmacKnownAnswers() {
    func mac(_ key: [UInt8], _ message: [UInt8]) -> String {
      hex(key.withPacketBytes { k in message.withPacketBytes { hmacSha256(key: k, message: $0) } })
    }
    // RFC 4231 test cases 1, 2 and 6 (a key longer than one block).
    XCTAssertEqual(
      mac([UInt8](repeating: 0x0b, count: 20), Array("Hi There".utf8)),
      "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
    XCTAssertEqual(
      mac(Array("Jefe".utf8), Array("what do ya want for nothing?".utf8)),
      "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    XCTAssertEqual(
      mac(
        [UInt8](repeating: 0xaa, count: 131),
        Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)),
      "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
  }

  func testDigestAccessorsAgreeWithItsBytes() {
    let digest = Array("abc".utf8).withPacketBytes { sha256($0) }
    let bytes = digest.bytes
    XCTAssertEqual(digest.long(at: 4), bytes[4..<8].reduce(0) { $0 << 8 | UInt32($1) })
    XCTAssertEqual(digest.quad(at: 24), bytes[24..<32].reduce(0) { $0 << 8 | UInt64($1) })
    var out = [UInt8](repeating: 0, count: 20)
    out.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      XCTAssertFalse(digest.write(to: &writer))  // 32 bytes do not fit in 20
      XCTAssertEqual(writer.count, 0)
      XCTAssertTrue(digest.write(to: &writer, length: 20))
    }
    XCTAssertEqual(out, Array(bytes[0..<20]))
  }

  // MARK: flow keys and steering

  func testAddressFormsAgreeWithArrayForms() {
    let a: [UInt8] = [0x20, 1, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
    let b: [UInt8] = [0x20, 1, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [2]
    XCTAssertEqual(
      flowKey(
        source: NetAddress(a)!, destination: NetAddress(b)!, sourcePort: 40000,
        destinationPort: 443, transportProtocol: 6),
      flowKey(
        family: .v6, source: a, destination: b, sourcePort: 40000, destinationPort: 443,
        transportProtocol: 6))
    let key = RssKey((0..<40).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })!
    XCTAssertEqual(key.bytes, (0..<40).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
    XCTAssertEqual(
      key.hash(
        source: NetAddress(a)!, destination: NetAddress(b)!, sourcePort: 1, destinationPort: 2),
      key.hash(source: a, destination: b, sourcePort: 1, destinationPort: 2))
    // Mixed families have no tuple to hash.
    XCTAssertNil(
      key.hash(
        source: NetAddress(a)!, destination: NetAddress([10, 0, 0, 1])!, sourcePort: 1,
        destinationPort: 2))
  }

  func testRssMatchesPublishedVerificationVectors() {
    // Microsoft's RSS verification suite: the published key and IPv4/TCP
    // tuples with their expected hashes.
    let key = RssKey([
      0x6d, 0x5a, 0x56, 0xda, 0x25, 0x5b, 0x0e, 0xc2, 0x41, 0x67, 0x25, 0x3d, 0x43, 0xa3, 0x8f,
      0xb0, 0xd0, 0xca, 0x2b, 0xcb, 0xae, 0x7b, 0x30, 0xb4, 0x77, 0xcb, 0x2d, 0xa3, 0x80, 0x30,
      0xf2, 0x0c, 0x6a, 0x42, 0xb7, 0x3b, 0xbe, 0xac, 0x01, 0xfa,
    ])!
    XCTAssertEqual(
      key.hash(
        source: NetAddress([66, 9, 149, 187])!, destination: NetAddress([161, 142, 100, 80])!,
        sourcePort: 2794, destinationPort: 1766), 0x51cc_c178)
    XCTAssertEqual(
      key.hash(
        source: NetAddress([199, 92, 111, 2])!, destination: NetAddress([65, 69, 140, 83])!,
        sourcePort: 14230, destinationPort: 4739), 0xc626_b0ea)
  }

  // MARK: TCP wire forms

  /// An IPv6 TCP segment with the given option bytes (padded to a word) and
  /// payload, checksummed.
  private func v6Segment(flags: UInt8, options: [UInt8] = [], payload: [UInt8] = []) -> [UInt8] {
    let padded = options + [UInt8](repeating: 1, count: (4 - options.count % 4) % 4)
    let tcp = 20 + padded.count + payload.count
    var b = [UInt8](repeating: 0, count: 40)
    b[0] = 0x60
    b[4] = UInt8(tcp >> 8)
    b[5] = UInt8(tcp & 0xff)
    b[6] = 6
    b[7] = 64
    b[23] = 1
    b[39] = 2
    var header = [UInt8](repeating: 0, count: 20)
    header[0] = 0x30
    header[1] = 0x39  // source port 12345
    header[3] = 80
    header[7] = 100  // sequence
    header[11] = 7  // acknowledgment
    header[12] = UInt8((20 + padded.count) / 4) << 4
    header[13] = flags
    header[15] = 9  // window
    b += header + padded + payload
    var sum = sumBytes(b, 8, 32, 0) + UInt32(tcp) + 6
    sum = (sum & 0xffff) + (sum >> 16)
    let check = 0xffff ^ sumBytes(b, 40, tcp, sum)
    b[56] = UInt8(check >> 8)
    b[57] = UInt8(check & 0xff)
    return b
  }

  func testParsedSegmentNamesRangesOfItsPacket() {
    // SACK (two blocks), a multipath option and the payload.
    let sack: [UInt8] = [5, 18, 0, 0, 0, 10, 0, 0, 0, 20, 0, 0, 0, 30, 0, 0, 0, 40]
    let multipath: [UInt8] = [30, 4, 0x25, 0xaa]
    let packet = v6Segment(flags: 0x10, options: sack + multipath, payload: [9, 8, 7])
    packet.withPacketBytes { view in
      guard let segment = parseTcpSegment(view) else { return XCTFail("segment refused") }
      XCTAssertEqual(segment.source, NetAddress(Array(packet[8..<24])))
      XCTAssertEqual(segment.destination, NetAddress(Array(packet[24..<40])))
      XCTAssertEqual(segment.sourcePort, 12345)
      XCTAssertEqual(segment.sequence, 100)
      XCTAssertEqual(segment.options.sackCount, 2)
      XCTAssertEqual(segment.options.sack(1), SackBlock(left: 30, right: 40))
      XCTAssertEqual(segment.options.multipathCount, 1)
      let option = segment.options.multipathOption(0)
      XCTAssertEqual(option.subtype, 2)
      let body = view.slice(option.body.offset, option.body.count)!
      XCTAssertEqual(body.count, 2)
      XCTAssertEqual(body[0], 0x25)
      XCTAssertEqual(body[1], 0xaa)
      let payload = view.slice(segment.payload.offset, segment.payload.count)!
      XCTAssertEqual(payload.count, 3)
      XCTAssertEqual(payload[0], 9)
      XCTAssertEqual(payload[2], 7)
    }
    // The array form is the same parse.
    let array = tcpSegment(packet)
    XCTAssertEqual(array?.options.sacks.count, 2)
    XCTAssertEqual(array.map { Array($0.payload) }, [9, 8, 7])
    XCTAssertEqual(array?.options.multipath.first.map { Array($0.body) }, [0x25, 0xaa])
    // A corrupted byte fails the checksum in both.
    var corrupt = packet
    corrupt[corrupt.count - 1] ^= 1
    XCTAssertNil(tcpSegment(corrupt))
    XCTAssertNotNil(tcpSegment(corrupt, checksumValidated: true))
  }

  func testResetIsWrittenInPlaceAndAnswersItsCause() {
    let packet = v6Segment(flags: 0x02, payload: [1, 2])  // SYN with data
    let cause = packet.withPacketBytes { parseTcpSegment($0).map { TcpResetCause($0) } }!
    var room = [UInt8](repeating: 0xee, count: tcpResetLength(.v6) + 4)
    // One byte short: nothing is written.
    room.withUnsafeMutableBytes { raw in
      var short = PacketWriter(UnsafeMutableRawBufferPointer(rebasing: raw[0..<tcpResetLength(.v6) - 1]))
      XCTAssertFalse(writeTcpReset(cause, hops: 64, to: &short))
      XCTAssertEqual(short.count, 0)
    }
    XCTAssertEqual(room, [UInt8](repeating: 0xee, count: room.count))
    // Written after bytes already in the writer, it is a valid segment that
    // acknowledges the SYN and its data.
    let written: Int = room.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      XCTAssertTrue(writer.append(zeros: 4))
      XCTAssertTrue(writeTcpReset(cause, hops: 64, to: &writer))
      return writer.count
    }
    XCTAssertEqual(written, room.count)
    let reset = tcpSegment(Array(room[4...]))
    XCTAssertEqual(reset?.flags, 0x14)
    XCTAssertEqual(reset?.ack, 100 &+ 3)
    XCTAssertEqual(reset?.source, Array(packet[24..<40]))
    XCTAssertEqual(reset?.destinationPort, 12345)
    // A reset is never answered, and neither is anything at hop limit zero.
    let rst = v6Segment(flags: 0x04).withPacketBytes { parseTcpSegment($0).map { TcpResetCause($0) } }!
    room.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      XCTAssertFalse(writeTcpReset(rst, hops: 64, to: &writer))
      XCTAssertFalse(writeTcpReset(cause, hops: 0, to: &writer))
      XCTAssertEqual(writer.count, 0)
    }
  }

  func testRefusedTrainLeavesFrameUntouched() {
    // A frame whose stated length describes only the first segment.
    var train = v6Segment(flags: 0x10, payload: [1, 2, 3, 4])
    train += [5, 6, 7, 8]
    var frame = train
    XCTAssertTrue(frame.withUnsafeMutableBytes { restateTcpTrain($0, segmentSize: 4) })
    XCTAssertEqual(Int(word(frame, 4)), frame.count - 40)
    XCTAssertEqual(tcpSegment(frame, checksumValidated: true).map { Array($0.payload) }, [1, 2, 3, 4, 5, 6, 7, 8])
    // The same frame carrying FIN is not a train: every byte stays.
    var fin = v6Segment(flags: 0x11, payload: [1, 2, 3, 4]) + [5, 6, 7, 8]
    let before = fin
    XCTAssertFalse(fin.withUnsafeMutableBytes { restateTcpTrain($0, segmentSize: 4) })
    XCTAssertEqual(fin, before)
  }

  func testFastOpenCookieBindsClientKeyAndExpiry() {
    let client = NetAddress([192, 0, 2, 7])!
    let other = NetAddress([192, 0, 2, 8])!
    let key: [UInt8] = Array(1...32)
    let rotated: [UInt8] = Array(33...64)
    key.withPacketBytes { current in
      rotated.withPacketBytes { next in
        guard let cookie = TcpFastOpenCookie.issue(client: client, at: 1_000, lifetime: 500, key: current)
        else { return XCTFail("no cookie") }
        XCTAssertTrue(cookie.valid(client: client, at: 1_499, current: current, previous: nil))
        XCTAssertFalse(cookie.valid(client: client, at: 1_500, current: current, previous: nil))
        XCTAssertFalse(cookie.valid(client: other, at: 1_000, current: current, previous: nil))
        // After one rotation the old key still vouches; after two it does not.
        XCTAssertTrue(cookie.valid(client: client, at: 1_000, current: next, previous: current))
        XCTAssertFalse(cookie.valid(client: client, at: 1_000, current: next, previous: nil))
        // The wire form round-trips, and a forged expiry is refused.
        var wire = [UInt8](repeating: 0, count: TcpFastOpenCookie.byteCount)
        wire.withUnsafeMutableBytes {
          var writer = PacketWriter($0)
          XCTAssertTrue(cookie.write(to: &writer))
        }
        let again = wire.withPacketBytes { TcpFastOpenCookie($0) }
        XCTAssertEqual(again?.valid(client: client, at: 1_000, current: current, previous: nil), true)
        wire[7] ^= 0x40
        let forged = wire.withPacketBytes { TcpFastOpenCookie($0) }
        XCTAssertEqual(forged?.valid(client: client, at: 1_000, current: current, previous: nil), false)
        XCTAssertNil(TcpFastOpenCookie.issue(client: client, at: .max, lifetime: 1, key: current))
        XCTAssertNil(wire.withPacketBytes { TcpFastOpenCookie($0.slice(0, 15)!) })
      }
    }
    [UInt8]().withPacketBytes {
      XCTAssertNil(TcpFastOpenCookie.issue(client: client, at: 0, lifetime: 1, key: $0))
    }
  }

  /// Parsing a segment costs what its header costs when the checksum is
  /// offloaded: it must not grow with the payload it merely names.
  func testParseCostIsIndependentOfPayloadWhenChecksumIsOffloaded() {
    func perParse(payload: Int) -> Double {
      let packet = v6Segment(flags: 0x10, payload: [UInt8](repeating: 3, count: payload))
      let rounds = 200_000
      var best = UInt64.max
      var sink = 0
      packet.withPacketBytes { view in
        for _ in 0..<3 {
          let start = Self.nanoseconds()
          for _ in 0..<rounds {
            sink &+= parseTcpSegment(view, checksumValidated: true)?.payload.count ?? 0
          }
          best = min(best, Self.nanoseconds() - start)
        }
      }
      XCTAssertEqual(sink, payload * rounds * 3)
      return Double(best) / Double(rounds)
    }
    let small = perParse(payload: 64)
    let large = perParse(payload: 60_000)
    print("parseTcpSegment ns: 64-byte payload \(small), 60000-byte payload \(large)")
    XCTAssertLessThan(large, small * 4 + 500)
  }

  // MARK: datagram and ICMP output

  private let v4Path = IpPath(
    source: NetAddress([192, 0, 2, 1])!, destination: NetAddress([198, 51, 100, 9])!, hops: 64,
    mtu: 1500, dscp: 46)
  private let v6Path = IpPath(
    source: NetAddress([0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1])!,
    destination: NetAddress([0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [2])!,
    hops: 3, mtu: 1500)

  /// Run `write` over `room` bytes that start as 0xee and return the
  /// outcome with the storage as it was left.
  private func writing<R>(room: Int, _ write: (inout PacketWriter) -> R) -> (R, [UInt8], Int) {
    var bytes = [UInt8](repeating: 0xee, count: room)
    var count = 0
    let outcome: R = bytes.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      let outcome = write(&writer)
      count = writer.count
      return outcome
    }
    return (outcome, bytes, count)
  }

  func testWrittenDatagramIsWhatTheReceiverDecodes() {
    for path in [v4Path, v6Path] {
      for size in [0, 1, 2, 37, 1200] {
        let payload = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
        let headers = (path.source.isV6 ? 40 : 20) + 8
        let (outcome, bytes, count) = writing(room: headers + size) { writer in
          payload.withPacketBytes {
            writeUdpPacket(path, sourcePort: 4000, destinationPort: 53, payload: $0, to: &writer)
          }
        }
        XCTAssertEqual(outcome, .written)
        XCTAssertEqual(count, headers + size)
        guard case .accepted(let datagram) = decodeUdp(bytes) else {
          return XCTFail("the receiver refuses what was written (\(size) bytes)")
        }
        XCTAssertEqual(datagram.family, path.source.family)
        XCTAssertEqual(datagram.sourcePort, 4000)
        XCTAssertEqual(datagram.destinationPort, 53)
        XCTAssertEqual(datagram.length, size)
        XCTAssertEqual(Array(bytes[datagram.payload...]), payload)
        let addresses = path.source.isV6 ? 8 : 12
        XCTAssertEqual(
          Array(bytes[addresses..<addresses + 2 * path.source.count]),
          path.source.bytes + path.destination.bytes)
        // The header-only form over the same payload sum writes the same
        // header bytes.
        let (alone, header, _) = writing(room: headers) {
          writeUdpHeader(
            path, sourcePort: 4000, destinationPort: 53, payloadBytes: size,
            payloadChecksum: sumBytes(payload, 0, size, 0), checksumOffload: false, to: &$0)
        }
        XCTAssertEqual(alone, .written)
        XCTAssertEqual(header, Array(bytes[..<headers]))
      }
    }
  }

  func testDatagramRefusalsWriteNothing() {
    let payload = [UInt8](repeating: 5, count: 100)
    func attempt(_ path: IpPath, port: UInt16 = 53, room: Int = 200) -> (PacketWrite, [UInt8], Int) {
      writing(room: room) { writer in
        payload.withPacketBytes {
          writeUdpPacket(path, sourcePort: 1, destinationPort: port, payload: $0, to: &writer)
        }
      }
    }
    let untouched = [UInt8](repeating: 0xee, count: 200)
    let mixed = IpPath(source: v4Path.source, destination: v6Path.destination, hops: 64, mtu: 1500)
    let still = IpPath(source: v4Path.source, destination: v4Path.destination, hops: 0, mtu: 1500)
    let narrow = IpPath(source: v4Path.source, destination: v4Path.destination, hops: 64, mtu: 127)
    for (path, port, expected) in [
      (mixed, UInt16(53), PacketWrite.invalid), (still, 53, .invalid), (v4Path, 0, .invalid),
      (narrow, 53, .tooLarge),
    ] {
      let (outcome, bytes, count) = attempt(path, port: port)
      XCTAssertEqual(outcome, expected)
      XCTAssertEqual(count, 0)
      XCTAssertEqual(bytes, untouched)
    }
    // One byte short of the packet: refused for room, nothing written, even
    // though the headers alone would fit.
    let (outcome, bytes, count) = attempt(v4Path, room: 127)
    XCTAssertEqual(outcome, .noRoom)
    XCTAssertEqual(count, 0)
    XCTAssertEqual(bytes, [UInt8](repeating: 0xee, count: 127))
    // Without the payload sum a software checksum cannot be completed.
    let (blind, _, _) = writing(room: 28) {
      writeUdpHeader(
        v4Path, sourcePort: 1, destinationPort: 53, payloadBytes: 100, payloadChecksum: nil,
        checksumOffload: false, to: &$0)
    }
    XCTAssertEqual(blind, .invalid)
  }

  /// The partial checksum an offloading interface is handed plus the sum
  /// of the UDP header and payload is the full checksum, for every carry
  /// pattern of the pseudo-header sum.
  func testOffloadPartialCompletesToTheSoftwareChecksum() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 16
    }
    for round in 0..<2_000 {
      // Addresses of all ones in every other round drive the sum to carry.
      let high = round % 2 == 0 ? UInt64.max : next() << 16 | next()
      let path = IpPath(
        source: NetAddress(v6High: high, low: next() << 16 | next()),
        destination: NetAddress(v6High: next() << 16 | next(), low: high), hops: 1, mtu: 9000)
      let payload = (0..<Int(next() % 64)).map { _ in UInt8(truncatingIfNeeded: next()) }
      let sourcePort = UInt16(truncatingIfNeeded: next())
      func packet(offload: Bool) -> [UInt8] {
        writing(room: 48 + payload.count) { writer in
          payload.withPacketBytes {
            writeUdpPacket(
              path, sourcePort: sourcePort, destinationPort: 9, payload: $0,
              checksumOffload: offload, to: &writer)
          }
        }.1
      }
      var partial = packet(offload: true)
      // What the hardware does: sum the transport from the stored partial.
      let stored = word(partial, 46)
      partial[46] = 0
      partial[47] = 0
      let completed = 0xffff ^ sumBytes(partial, 40, 8 + payload.count, stored)
      partial[46] = UInt8(completed >> 8)
      partial[47] = UInt8(completed & 0xff)
      guard case .accepted = decodeUdp(partial) else {
        return XCTFail("completed partial checksum does not verify (round \(round))")
      }
      guard case .accepted = decodeUdp(packet(offload: false)) else {
        return XCTFail("software checksum does not verify (round \(round))")
      }
    }
  }

  func testRawAndIcmpPacketsCarryTheirPayloadUnderOneHeader() {
    let payload: [UInt8] = [1, 2, 3, 4, 5]
    let (outcome, raw, _) = writing(room: 25) { writer in
      payload.withPacketBytes {
        writeRawPacket(v4Path, transportProtocol: 253, payload: $0, to: &writer)
      }
    }
    XCTAssertEqual(outcome, .written)
    XCTAssertEqual(parseIpv4Packet(raw), .unfragmented(headerLength: 20, totalLength: 25))
    XCTAssertEqual(raw[9], 253)
    XCTAssertEqual(Array(raw[20...]), payload)
    // The kernel owns the ICMP checksum: whatever the endpoint put in
    // bytes 2-3, the message that leaves verifies.
    for path in [v4Path, v6Path] {
      let ip = path.source.isV6 ? 40 : 20
      let message: [UInt8] = [path.source.isV6 ? 128 : 8, 0, 0xde, 0xad, 0, 7, 0, 1, 9, 9, 9]
      let (sent, bytes, _) = writing(room: ip + message.count) { writer in
        message.withPacketBytes { writeIcmpPacket(path, message: $0, to: &writer) }
      }
      XCTAssertEqual(sent, .written)
      let echo = bytes[ip...].withPacketBytes {
        parseIcmpEcho($0, source: path.source, destination: path.destination)
      }
      XCTAssertEqual(echo?.request, true)
      XCTAssertEqual(echo?.identifier, 7)
      XCTAssertEqual(echo?.body, PacketRange(offset: 8, count: 3))
      // Under other addresses an ICMPv6 message no longer verifies; ICMPv4
      // does not cover them.
      let elsewhere = bytes[ip...].withPacketBytes {
        icmpChecksumValid($0, source: path.destination, destination: path.destination)
      }
      XCTAssertEqual(elsewhere, !path.source.isV6)
    }
    let (short, _, count) = writing(room: 64) { writer in
      [UInt8]([8, 0, 0]).withPacketBytes { writeIcmpPacket(v4Path, message: $0, to: &writer) }
    }
    XCTAssertEqual(short, .invalid)
    XCTAssertEqual(count, 0)
  }

  func testGeneratedEchoPacketIsCompleteOrUnwritten() {
    for path in [v4Path, v6Path] {
      let ip = path.source.isV6 ? 40 : 20
      let body = (0..<37).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
      let (written, bytes, count) = writing(room: ip + 8 + body.count) { writer in
        body.withPacketBytes {
          IcmpGeneration.writeEchoPacket(
            source: path.source, destination: path.destination, hops: 64, request: true,
            identifier: 0x5457, sequence: 19, body: $0, to: &writer)
        }
      }
      XCTAssertTrue(written)
      XCTAssertEqual(count, ip + 8 + body.count)
      XCTAssertEqual(Array(bytes[(ip + 8)..<count]), body)
      let echo = bytes[ip..<count].withPacketBytes {
        parseIcmpEcho($0, source: path.source, destination: path.destination)
      }
      XCTAssertEqual(echo?.request, true)
      XCTAssertEqual(echo?.identifier, 0x5457)
      XCTAssertEqual(echo?.sequence, 19)
      if !path.source.isV6 {
        XCTAssertEqual(sumBytes(Array(bytes[..<ip]), 0, ip, 0), 0xffff)
      }

      let (short, shortBytes, shortCount) = writing(room: count - 1) { writer in
        body.withPacketBytes {
          IcmpGeneration.writeEchoPacket(
            source: path.source, destination: path.destination, hops: 64, request: true,
            identifier: 0x5457, sequence: 19, body: $0, to: &writer)
        }
      }
      XCTAssertFalse(short)
      XCTAssertEqual(shortCount, 0)
      XCTAssertEqual(shortBytes, [UInt8](repeating: 0xee, count: count - 1))
    }
  }

  func testGeneratedErrorIsAttributedToTheOffendingFlow() {
    for path in [v4Path, v6Path] {
      let ip = path.source.isV6 ? 40 : 20
      let payload = [UInt8](repeating: 7, count: 300)
      let offending = writing(room: ip + 8 + 300) { writer in
        payload.withPacketBytes {
          writeUdpPacket(path, sourcePort: 4000, destinationPort: 53, payload: $0, to: &writer)
        }
      }.1
      let (owed, reply, count) = writing(room: 1280) { writer in
        offending.withPacketBytes {
          writeIcmpErrorPacket(offending: $0, kind: .portUnreachable, hops: 64, to: &writer)
        }
      }
      XCTAssertTrue(owed)
      // It travels back: from the offending packet's destination to its
      // source, and names the flow that caused it.
      let error = reply[ip..<count].withPacketBytes {
        parseIcmpError($0, source: path.destination, destination: path.source)
      }
      XCTAssertEqual(error?.kind, .portUnreachable)
      XCTAssertEqual(error?.originalSource, path.source)
      XCTAssertEqual(error?.originalDestination, path.destination)
      XCTAssertEqual(error?.originalProtocol, 17)
      XCTAssertEqual(error?.sourcePort, 4000)
      XCTAssertEqual(error?.destinationPort, 53)
      XCTAssertEqual(NetAddress(Array(reply[(ip - path.source.count)..<ip])), path.source)
      // Never an error about an error.
      let (again, _, written) = writing(room: 1280) { writer in
        reply[..<count].withPacketBytes {
          writeIcmpErrorPacket(offending: $0, kind: .portUnreachable, hops: 64, to: &writer)
        }
      }
      XCTAssertFalse(again)
      XCTAssertEqual(written, 0)
      // One byte short of the reply: nothing is written.
      let (fits, bytes, _) = writing(room: count - 1) { writer in
        offending.withPacketBytes {
          writeIcmpErrorPacket(offending: $0, kind: .portUnreachable, hops: 64, to: &writer)
        }
      }
      XCTAssertFalse(fits)
      XCTAssertEqual(bytes, [UInt8](repeating: 0xee, count: count - 1))
    }
    // An IPv6 packet to a multicast group has no lawful reply source unless
    // composition names one.
    let group = IpPath(
      source: v6Path.source, destination: NetAddress(v6High: 0xff02 << 48, low: 1), hops: 1,
      mtu: 1500)
    let toGroup = writing(room: 52) { writer in
      [UInt8]([1, 2, 3, 4]).withPacketBytes {
        writeUdpPacket(group, sourcePort: 1, destinationPort: 2, payload: $0, to: &writer)
      }
    }.1
    for (substitute, expected) in [(NetAddress?.none, false), (v6Path.destination, true)] {
      let (owed, _, _) = writing(room: 1280) { writer in
        toGroup.withPacketBytes {
          writeIcmp6ParameterProblem(
            offending: $0, code: 1, pointer: 40, hops: 64, source: substitute, to: &writer)
        }
      }
      XCTAssertEqual(owed, expected)
    }
  }

  func testSoftwareSegmentsReassembleToTheSuperframePayload() {
    let payload = (0..<3_001).map { UInt8(truncatingIfNeeded: $0 &* 31) }
    let superframe = v6Segment(flags: 0x18, payload: payload)
    superframe.withPacketBytes { view in
      guard let count = tcpSoftwareSegmentCount(view, segmentSize: 1_000) else {
        return XCTFail("not a superframe")
      }
      XCTAssertEqual(tcpSegmentationWireBytes(view, segmentSize: 1_000), 3_001 + count * 60)
      var joined: [UInt8] = []
      var expected: UInt32 = 100
      for index in 0..<count {
        let (written, bytes, length) = writing(room: 1_060) {
          writeTcpSoftwareSegment(view, segmentSize: 1_000, index: index, to: &$0)
        }
        XCTAssertTrue(written)
        // Each one is a wire segment in its own right, checksum included.
        guard let segment = tcpSegment(Array(bytes[..<length])) else {
          return XCTFail("segment \(index) does not parse")
        }
        XCTAssertEqual(segment.sequence, expected)
        expected &+= UInt32(segment.payload.count)
        joined += segment.payload
      }
      XCTAssertEqual(joined, payload)
      let (beyond, _, length) = writing(room: 1_060) {
        writeTcpSoftwareSegment(view, segmentSize: 1_000, index: count, to: &$0)
      }
      XCTAssertFalse(beyond)
      XCTAssertEqual(length, 0)
      // A frame whose payload fits one segment is not a superframe.
      XCTAssertNil(tcpSoftwareSegmentCount(view, segmentSize: 3_001))
    }
  }

  /// Header-only output must not cost more for a larger datagram, and
  /// whole-packet output must stay linear in the payload it copies.
  func testDatagramOutputCostScalesWithWhatItWrites() {
    func perPacket(_ size: Int, headerOnly: Bool) -> Double {
      let payload = [UInt8](repeating: 0x5a, count: size)
      var room = [UInt8](repeating: 0, count: 48 + size)
      let path = IpPath(
        source: v6Path.source, destination: v6Path.destination, hops: 64, mtu: 65_535)
      let rounds = headerOnly ? 200_000 : 2_000
      var best = UInt64.max
      var sink = 0
      payload.withPacketBytes { view in
        room.withUnsafeMutableBytes { raw in
          for _ in 0..<3 {
            let start = Self.nanoseconds()
            for _ in 0..<rounds {
              var writer = PacketWriter(raw)
              if headerOnly {
                _ = writeUdpHeader(
                  path, sourcePort: 9, destinationPort: 9, payloadBytes: size,
                  payloadChecksum: 0x1234, checksumOffload: false, to: &writer)
              } else {
                _ = writeUdpPacket(
                  path, sourcePort: 9, destinationPort: 9, payload: view, to: &writer)
              }
              sink &+= writer.count
            }
            best = min(best, Self.nanoseconds() - start)
          }
        }
      }
      XCTAssertEqual(sink, (headerOnly ? 48 : 48 + size) * rounds * 3)
      return Double(best) / Double(rounds)
    }
    let smallHeader = perPacket(64, headerOnly: true)
    let largeHeader = perPacket(60_000, headerOnly: true)
    let small = perPacket(1_000, headerOnly: false)
    let large = perPacket(60_000, headerOnly: false)
    print(
      "writeUdpHeader ns: 64-byte \(smallHeader), 60000-byte \(largeHeader); "
        + "writeUdpPacket ns/byte: 1000-byte \(small / 1_000), 60000-byte \(large / 60_000)")
    XCTAssertLessThan(largeHeader, smallHeader * 4 + 500)
    XCTAssertLessThan(large / 60_000, small / 1_000 * 4 + 50)
  }

  // MARK: deadline registry

  func testRegistryRefusesShortStorageAndForeignWords() {
    let needed = TimerHeap.storageWords(capacity: 8)!
    var short = [UInt64](repeating: 0, count: needed - 1)
    short.withUnsafeMutableBufferPointer { XCTAssertNil(TimerHeap(formatting: $0, capacity: 8)) }
    XCTAssertNil(TimerHeap.storageWords(capacity: 0))
    var garbage = [UInt64](repeating: .max, count: needed)
    garbage.withUnsafeMutableBufferPointer { XCTAssertNil(TimerHeap(attaching: $0)) }
    // A formatted registry is found again in the same words, with its
    // armings.
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer {
      XCTAssertTrue(TimerHeap(formatting: $0, capacity: 8)!.arm(4, at: 40))
    }
    words.withUnsafeMutableBufferPointer {
      let heap = TimerHeap(attaching: $0)
      XCTAssertEqual(heap?.count, 1)
      XCTAssertEqual(heap?.nextDeadline(), 40)
    }
  }

  func testFullRegistryRefusesNewIdsButMovesArmedOnes() {
    withHeap(capacity: 3) { heap in
      XCTAssertTrue(heap.arm(1, at: 10))
      XCTAssertTrue(heap.arm(2, at: 20))
      XCTAssertTrue(heap.arm(3, at: 30))
      XCTAssertFalse(heap.arm(4, at: 5))
      XCTAssertEqual(heap.nextDeadline(), 10)  // the refusal changed nothing
      XCTAssertTrue(heap.arm(3, at: 1))  // re-arming needs no room
      XCTAssertEqual(heap.popDue(now: 1), 3)
      XCTAssertTrue(heap.arm(4, at: 5))  // the freed place is usable
      XCTAssertEqual(drain(heap, now: 100), [4, 1, 2])
    }
  }

  func testMovePreservesFiringOrder() {
    withHeap(capacity: 4) { small in
      // Equal deadlines: arming order decides, and must survive the move.
      XCTAssertTrue(small.arm(9, at: 50))
      XCTAssertTrue(small.arm(3, at: 50))
      XCTAssertTrue(small.arm(7, at: 50))
      XCTAssertTrue(small.arm(1, at: 20))
      withHeap(capacity: 2) { tooSmall in
        XCTAssertFalse(small.move(into: tooSmall))
        XCTAssertEqual(small.count, 4)
      }
      withHeap(capacity: 16) { large in
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertNil(small.nextDeadline())
        // An arming made after the move still fires after the older ones.
        XCTAssertTrue(large.arm(5, at: 50))
        XCTAssertEqual(drain(large, now: 50), [1, 9, 3, 7, 5])
        // The emptied registry is usable again.
        XCTAssertTrue(small.arm(2, at: 1))
        XCTAssertEqual(small.popDue(now: 1), 2)
      }
    }
  }

  func testRegistryAgainstOracleUnderChurn() {
    // Ids collide heavily in a small index, so removal's gap closing is
    // exercised on long probe runs.
    withHeap(capacity: 64) { heap in
      var oracle: [UInt64: (deadline: UInt64, serial: Int)] = [:]
      var rng: UInt64 = 0x5eed
      func rand() -> UInt64 {
        rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return rng >> 33
      }
      var now: UInt64 = 0
      for step in 0..<20_000 {
        let id = rand() % 96
        switch rand() % 6 {
        case 0:
          heap.disarm(id)
          oracle[id] = nil
        case 1:
          now += rand() % 40
          let expected = oracle.filter { $0.value.deadline <= now }.sorted {
            ($0.value.deadline, $0.value.serial) < ($1.value.deadline, $1.value.serial)
          }.map { $0.key }
          XCTAssertEqual(drain(heap, now: now), expected)
          for id in expected { oracle[id] = nil }
        default:
          let deadline = now + rand() % 200
          let fits = oracle[id] != nil || oracle.count < 64
          XCTAssertEqual(heap.arm(id, at: deadline), fits)
          if fits { oracle[id] = (deadline, step) }
        }
        XCTAssertEqual(heap.count, oracle.count)
        XCTAssertEqual(heap.nextDeadline(), oracle.values.map { $0.deadline }.min())
      }
    }
  }

  // MARK: benchmark

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Arming, re-arming, disarming and expiry cost what a heap of that size
  /// costs: growing the registry a thousandfold must not grow the cost of
  /// one operation in proportion.
  func testRegistryOperationsScaleLogarithmically() {
    func perOperation(armed: Int) -> Double {
      withHeap(capacity: armed + 1) { heap in
        var rng: UInt64 = 1
        func rand() -> UInt64 {
          rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          return rng >> 33
        }
        for id in 0..<UInt64(armed) { XCTAssertTrue(heap.arm(id, at: 1_000_000 + rand() % 1_000_000)) }
        let operations = 200_000
        var best = UInt64.max
        for _ in 0..<3 {
          let start = Self.nanoseconds()
          for i in 0..<operations {
            let id = rand() % UInt64(armed)
            switch i & 3 {
            case 0, 1: _ = heap.arm(id, at: 1_000_000 + rand() % 1_000_000)  // retransmit re-arm
            case 2:
              heap.disarm(id)
              _ = heap.arm(id, at: 1_000_000 + rand() % 1_000_000)
            default:
              // Fire one timer and arm it again, as a pump cycle does.
              _ = heap.arm(id, at: 0)
              let fired = heap.popDue(now: 0)
              _ = heap.arm(fired ?? id, at: 1_000_000 + rand() % 1_000_000)
            }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(heap.count, armed)
        return Double(best) / Double(operations)
      }
    }
    let small = perOperation(armed: 1_000)
    let large = perOperation(armed: 1_000_000)
    print("TimerHeap ns/op: 1k armed \(small), 1M armed \(large)")
    // A scan would be a thousand times slower; a heap pays the deeper tree
    // and colder memory.
    XCTAssertLessThan(large, small * 60 + 2_000)
  }

  /// Digest throughput for the per-connection uses (sequence numbers,
  /// cookies, join authentication): cost grows with the bytes absorbed, not
  /// faster.
  func testDigestCostIsLinearInInput() {
    func perByte(_ length: Int) -> Double {
      let message = [UInt8](repeating: 0x5a, count: length)
      let rounds = max(1, 4_000_000 / length)
      var best = UInt64.max
      var sink: UInt32 = 0
      for _ in 0..<3 {
        let start = Self.nanoseconds()
        for _ in 0..<rounds { sink &+= message.withPacketBytes { sha256($0) }.long(at: 0) }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertNotEqual(sink, 1)
      return Double(best) / Double(rounds * length)
    }
    let short = perByte(1_024)
    let long = perByte(1_048_576)
    print("Sha256 ns/byte: 1 KiB \(short), 1 MiB \(long)")
    XCTAssertLessThan(long, short * 4 + 50)
  }
}
