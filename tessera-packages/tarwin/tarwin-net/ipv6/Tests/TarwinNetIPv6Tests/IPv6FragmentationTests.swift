import XCTest

@testable import TarwinNetIPv6

private func fragmentSourcePacket(next: UInt8, payload: [UInt8]) -> [UInt8] {
  var packet: [UInt8] = [0x60, 0, 0, 0, 0, 0, next, 64]
  packet += NetAddress(v6High: 0x2001_0db8_0000_0000, low: 11).bytes
  packet += NetAddress(v6High: 0x2001_0db8_0000_0000, low: 22).bytes
  packet += payload
  putWord(&packet, 4, UInt32(payload.count))
  return packet
}

private func fragmentBytes(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 5) }
}

private func udpPacket(data: [UInt8]) -> [UInt8] {
  fragmentSourcePacket(next: 17, payload: [0x13, 0x88, 0x01, 0xbb, 0, 0, 0, 0] + data)
}

private func writtenFragment(
  _ plan: IPv6FragmentationPlan, _ index: Int, packet: [UInt8], room: Int = 1500
) -> [UInt8]? {
  var storage = [UInt8](repeating: 0, count: room)
  return packet.withPacketBytes { packetView in
    storage.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      guard plan.write(fragment: index, from: packetView, into: &writer) else { return nil }
      return Array(raw.prefix(writer.count))
    }
  }
}

private final class FragmentReassembly {
  let storage: UnsafeMutableBufferPointer<UInt64>
  let output: UnsafeMutableRawBufferPointer
  let core: IpReassembly
  var datagram: [UInt8] = []

  init() {
    storage = .allocate(capacity: IpReassembly.storageWords(maxDatagrams: 4)!)
    output = .allocate(byteCount: IpReassembly.largestDatagram, alignment: 8)
    core = IpReassembly(formatting: storage, maxDatagrams: 4, key: (3, 5))!
  }

  deinit {
    storage.deallocate()
    output.deallocate()
  }

  @discardableResult
  func input(_ packet: [UInt8]) -> IpFragmentVerdict {
    var writer = PacketWriter(output)
    let verdict = packet.withPacketBytes { core.input($0, at: 0, into: &writer) }
    datagram = Array(writer.written.base)
    return verdict
  }
}

final class IPv6FragmentationTests: XCTestCase {
  func testUDPFragmentsCarryTheUpperHeaderOnlyInFirstAndReassemble() throws {
    let data = fragmentBytes(2000)
    let original = udpPacket(data: data)
    let plan = try XCTUnwrap(original.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 0x1234_5678, mtu: 1280)
    })
    XCTAssertEqual(plan.perFragmentPayloadBytes, 0)
    XCTAssertEqual(plan.headerChainPayloadBytes, 8)
    XCTAssertEqual(plan.fragmentableBytes, 2000)
    XCTAssertEqual(plan.firstMaximumFragmentBytes, 1224)
    XCTAssertEqual(plan.maximumFragmentBytes, 1232)
    XCTAssertEqual(plan.fragmentCount, 2)
    let firstPiece = try XCTUnwrap(plan.fragment(0))
    XCTAssertEqual(firstPiece.offset, 0)
    XCTAssertEqual(firstPiece.bytes, 1224)
    XCTAssertTrue(firstPiece.more)
    let secondPiece = try XCTUnwrap(plan.fragment(1))
    XCTAssertEqual(secondPiece.offset, 1224)
    XCTAssertEqual(secondPiece.bytes, 776)
    XCTAssertFalse(secondPiece.more)
    XCTAssertNil(plan.fragment(2))

    let first = try XCTUnwrap(writtenFragment(plan, 0, packet: original))
    let second = try XCTUnwrap(writtenFragment(plan, 1, packet: original))
    XCTAssertEqual(first.count, 1280)
    XCTAssertEqual(second.count, 824)
    XCTAssertEqual(first[6], 44)
    XCTAssertEqual(word(first, 4), 1240)
    XCTAssertEqual(word(second, 4), 784)
    XCTAssertEqual(first[40], 17)
    XCTAssertEqual(first[41], 0)
    XCTAssertEqual(word(first, 42), 1)
    XCTAssertEqual(word(second, 42), UInt32(1224))
    XCTAssertEqual(long32FragmentTest(first, 44), 0x1234_5678)
    XCTAssertEqual(long32FragmentTest(second, 44), 0x1234_5678)
    // The UDP header follows the first Fragment header but is not part of
    // the fragmentable data: the first data byte is data[0], while the
    // second fragment starts at data[1224].
    XCTAssertEqual(Array(first[48..<56]), Array(original[40..<48]))
    XCTAssertEqual(Array(first[56...]), Array(data[0..<1224]))
    XCTAssertEqual(Array(second[48...]), Array(data[1224...]))

    let cache = FragmentReassembly()
    XCTAssertEqual(cache.input(second), .fragment)
    XCTAssertEqual(cache.input(first), .complete)
    XCTAssertEqual(cache.datagram, original)
  }

  func testPerFragmentHopByHopAndFirstOnlyUDPHeaderAreSeparated() throws {
    // One eight-byte Hop-by-Hop header whose options are Pad1 bytes. It is
    // per-fragment en-route evidence; the UDP header is first-fragment-only
    // header-chain evidence.
    let hopByHop: [UInt8] = [17, 0, 0, 0, 0, 0, 0, 0]
    let data = fragmentBytes(2000)
    let original = fragmentSourcePacket(
      next: 0, payload: hopByHop + [0x13, 0x88, 0x01, 0xbb, 0, 0, 0, 0] + data)
    let plan = try XCTUnwrap(original.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 9, mtu: 1280)
    })
    XCTAssertEqual(plan.perFragmentPayloadBytes, 8)
    XCTAssertEqual(plan.headerChainPayloadBytes, 16)
    XCTAssertEqual(plan.firstMaximumFragmentBytes, 1216)
    XCTAssertEqual(plan.maximumFragmentBytes, 1224)
    XCTAssertEqual(plan.fragmentCount, 2)
    let first = try XCTUnwrap(writtenFragment(plan, 0, packet: original))
    let second = try XCTUnwrap(writtenFragment(plan, 1, packet: original))
    XCTAssertEqual(first.count, 1280)
    XCTAssertEqual(Array(first[40..<48]), [44] + hopByHop[1...])
    XCTAssertEqual(first[48], 17)
    XCTAssertEqual(Array(first[56..<64]), Array(original[48..<56]))
    XCTAssertEqual(Array(first[64...]), Array(data[0..<1216]))
    XCTAssertEqual(Array(second[40..<48]), [44] + hopByHop[1...])
    XCTAssertEqual(second[48], 17)
    XCTAssertEqual(Array(second[56...]), Array(data[1216...]))

    let cache = FragmentReassembly()
    XCTAssertEqual(cache.input(first), .fragment)
    XCTAssertEqual(cache.input(second), .complete)
    XCTAssertEqual(cache.datagram, original)
  }

  func testAtomicSmallPacketUnsupportedProtocolAndBadTCPHeaderAreRefused() throws {
    let small = udpPacket(data: fragmentBytes(64))
    XCTAssertNil(small.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 1, mtu: 1280)
    })
    let icmp = fragmentSourcePacket(next: 58, payload: fragmentBytes(2000))
    XCTAssertNil(icmp.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 1, mtu: 1280)
    })
    var tcp = fragmentSourcePacket(next: 6, payload: fragmentBytes(2000))
    tcp[52] = 0x10  // A four-word TCP header cannot carry the required twenty bytes.
    XCTAssertNil(tcp.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 1, mtu: 1280)
    })
  }

  func testAtomicFragmentIsReassembledIndependentlyOfTheCache() throws {
    let original = udpPacket(data: fragmentBytes(32))
    let fragmentHeader: [UInt8] = [17, 0, 0, 0, 0x12, 0x34, 0x56, 0x78]
    let atomic = fragmentSourcePacket(next: 44, payload: fragmentHeader + Array(original[40...]))
    let cache = FragmentReassembly()
    XCTAssertEqual(cache.input(atomic), .complete)
    XCTAssertEqual(cache.datagram, original)
    XCTAssertEqual(cache.core.datagrams, 0)
    XCTAssertEqual(cache.core.bytesStored, 0)
  }

  func testFirstFragmentMustContainTheWholeUpperLayerHeader() throws {
    let original = udpPacket(data: fragmentBytes(2000))
    let plan = try XCTUnwrap(original.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 1, mtu: 1280)
    })
    let first = try XCTUnwrap(writtenFragment(plan, 0, packet: original))
    // Fixed header, fragment header and only half the UDP header. The
    // payload length is honest, so the failure is RFC 7112 header-chain
    // evidence rather than packet truncation.
    var truncated = Array(first.prefix(40 + 8 + 4))
    putWord(&truncated, 4, UInt32(truncated.count - 40))
    let cache = FragmentReassembly()
    XCTAssertEqual(cache.input(truncated), .invalid)

    var unsupported = first
    unsupported[40] = 99
    XCTAssertEqual(cache.input(unsupported), .unsupported)
  }

  func testShortWriterChangesNothing() throws {
    let original = udpPacket(data: fragmentBytes(2000))
    let plan = try XCTUnwrap(original.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 1, mtu: 1280)
    })
    var storage = [UInt8](repeating: 0xcc, count: 1279)
    let written = original.withPacketBytes { packetView in
      storage.withUnsafeMutableBytes { raw in
        var writer = PacketWriter(raw)
        return plan.write(fragment: 0, from: packetView, into: &writer)
      }
    }
    XCTAssertFalse(written)
    XCTAssertEqual(storage, [UInt8](repeating: 0xcc, count: 1279))
  }
}

private func long32FragmentTest(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  word(bytes, at) << 16 | word(bytes, at + 2)
}
