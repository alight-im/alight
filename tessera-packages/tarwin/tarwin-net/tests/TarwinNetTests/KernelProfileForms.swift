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
