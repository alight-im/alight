import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class IpReassemblyTests: XCTestCase {
  private func route(_ v6: Bool, _ payloadSize: Int = 100) -> (UdpRoute, [UInt8]) {
    let route = UdpRoute(
      family: v6 ? .v6 : .v4,
      source: v6 ? [0x20, 1] + Array(repeating: 0, count: 13) + [1] : [192, 0, 2, 1],
      destination: v6 ? [0x20, 1] + Array(repeating: 0, count: 13) + [2] : [192, 0, 2, 2],
      sourcePort: 1234, destinationPort: 5678, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(
      route, (0..<payloadSize).map { UInt8(truncatingIfNeeded: $0) })
    else {
      fatalError()
    }
    return (route, packet)
  }

  private func fragment4(_ packet: [UInt8], sizes: [Int]) -> [[UInt8]] {
    var out: [[UInt8]] = []
    var offset = 0
    for (i, size) in sizes.enumerated() {
      var f = Array(packet[0..<20])
      let last = i == sizes.count - 1
      let end = last ? packet.count - 20 : offset + size
      f.append(contentsOf: packet[20 + offset..<20 + end])
      putWord(&f, 2, UInt32(f.count))
      putWord(&f, 6, UInt32((offset / 8) | (last ? 0x4000 : 0x6000)))
      putWord(&f, 10, 0)
      putWord(&f, 10, 0xffff ^ sumBytes(f, 0, 20, 0))
      out.append(f)
      offset = end
    }
    return out
  }

  /// Fragment a packet whose first eight option bytes are one copied and one
  /// uncopied four-byte option. RFC 791 copies only the copied option into
  /// non-first fragments, so those fragments have a smaller IHL.
  private func fragment4SelectiveOptions(_ packet: [UInt8], sizes: [Int]) -> [[UInt8]] {
    let originalHeaderLength = Int(packet[0] & 0x0f) * 4
    var out: [[UInt8]] = []
    var offset = 0
    for (i, size) in sizes.enumerated() {
      var header =
        i == 0
        ? Array(packet[0..<originalHeaderLength])
        : Array(packet[0..<20]) + Array(packet[20..<24])
      header[0] = 0x40 | UInt8(header.count / 4)
      let last = i == sizes.count - 1
      let end = last ? packet.count - originalHeaderLength : offset + size
      var f = header
      f.append(contentsOf: packet[originalHeaderLength + offset..<originalHeaderLength + end])
      putWord(&f, 2, UInt32(f.count))
      putWord(&f, 6, UInt32((offset / 8) | (last ? 0x4000 : 0x6000)))
      putWord(&f, 10, 0)
      putWord(&f, 10, 0xffff ^ sumBytes(f, 0, header.count, 0))
      out.append(f)
      offset = end
    }
    return out
  }

  private func fragment4Part(_ packet: [UInt8], start: Int, length: Int, more: Bool) -> [UInt8] {
    var f = Array(packet[0..<20])
    f.append(contentsOf: packet[20 + start..<20 + start + length])
    putWord(&f, 2, UInt32(f.count))
    putWord(&f, 6, UInt32((start / 8) | (more ? 0x2000 : 0)))
    putWord(&f, 10, 0)
    putWord(&f, 10, 0xffff ^ sumBytes(f, 0, 20, 0))
    return f
  }

  private func fragment6(_ packet: [UInt8], sizes: [Int], id: UInt32 = 0x12345678) -> [[UInt8]] {
    // RFC 8200's fragmentable part begins after the UDP header. The first
    // fragment carries that upper-layer header outside the fragmentable
    // bytes, as RFC 7112 requires; offsets in later fragments are relative
    // to the UDP payload alone.
    let fragmentable = Array(packet[48...])
    var out: [[UInt8]] = []
    var offset = 0
    for (i, size) in sizes.enumerated() {
      let last = i == sizes.count - 1
      let end = last ? fragmentable.count : offset + size
      let upperHeader = i == 0 ? Array(packet[40..<48]) : []
      var f = Array(packet[0..<40])
      f[6] = 44
      putWord(&f, 4, UInt32(8 + upperHeader.count + end - offset))
      f.append(17)
      f.append(0)
      let field = UInt32((offset / 8) << 3) | (last ? 0 : 1)
      f.append(UInt8(field >> 8))
      f.append(UInt8(field))
      for shift in [24, 16, 8, 0] { f.append(UInt8(truncatingIfNeeded: id >> shift)) }
      f.append(contentsOf: upperHeader)
      f.append(contentsOf: fragmentable[offset..<end])
      out.append(f)
      offset = end
    }
    return out
  }

  func testIpv4OutOfOrderFragmentsReassembleExactly() {
    let (_, packet) = route(false)
    let fragments = fragment4(packet, sizes: [32, 32])
    var r = IpReassembler()!
    XCTAssertEqual(r.input(fragments[1], at: 10), .fragment)
    XCTAssertEqual(r.input(fragments[0], at: 11), .complete(packet))
    XCTAssertEqual(r.datagrams, 0)
    XCTAssertEqual(r.bytesStored, 0)
    XCTAssertEqual(r.input(packet, at: 12), .notFragment)
  }

  func testIpv4SelectivelyCopiedOptionsReassembleFromFirstHeader() {
    let (_, plain) = route(false)
    // Option 133 has the copied bit set and option 5 does not. Both are
    // unknown, delivery-independent four-byte options, making the exact
    // original header eight bytes longer than the no-options header.
    var packet = Array(plain[0..<20])
    packet[0] = 0x47
    putWord(&packet, 2, UInt32(plain.count + 8))
    packet += [0x85, 4, 0xaa, 0xbb, 5, 4, 0xcc, 0xdd]
    packet += plain[20..<plain.count]
    putWord(&packet, 10, 0)
    putWord(&packet, 10, 0xffff ^ sumBytes(packet, 0, 28, 0))

    let fragments = fragment4SelectiveOptions(packet, sizes: [32, 32])
    XCTAssertEqual(fragments[0][0] & 0x0f, 7)
    XCTAssertEqual(fragments[1][0] & 0x0f, 6)
    var r = IpReassembler()!
    XCTAssertEqual(r.input(fragments[1], at: 10), .fragment)
    XCTAssertEqual(r.input(fragments[0], at: 11), .complete(packet))
    XCTAssertEqual(r.datagrams, 0)
    XCTAssertEqual(r.bytesStored, 0)
    r = IpReassembler()!
    XCTAssertEqual(r.input(fragments[0], at: 12), .fragment)
    XCTAssertEqual(r.input(fragments[1], at: 13), .complete(packet))
  }

  func testIpv4ExactDuplicateToleratedButDifferentOverlapKillsDatagram() {
    let (_, packet) = route(false)
    let fragments = fragment4(packet, sizes: [32, 32])
    var r = IpReassembler()!
    XCTAssertEqual(r.input(fragments[0], at: 10), .fragment)
    XCTAssertEqual(r.input(fragments[0], at: 11), .fragment)
    XCTAssertEqual(r.bytesStored, 32)
    let evil = fragment4Part(packet, start: 16, length: 32, more: true)
    XCTAssertEqual(r.input(evil, at: 12), .invalid)
    XCTAssertEqual(r.datagrams, 0)
    XCTAssertEqual(r.input(fragments[1], at: 13), .fragment)
    XCTAssertEqual(r.input(packet, at: 14), .notFragment)
  }

  func testIpv4RejectsMalformedAndExpiresByFirstDeadline() {
    let (_, packet) = route(false)
    var fragments = fragment4(packet, sizes: [32, 32])
    var r = IpReassembler(maxDatagrams: 1, maxBytes: 65_535, timeout: 10)!
    fragments[0][10] ^= 1
    XCTAssertEqual(r.input(fragments[0], at: 10), .invalid)
    var nonmultiple = fragment4(packet, sizes: [33, 31])
    nonmultiple[0][10] = 0
    putWord(&nonmultiple[0], 10, 0xffff ^ sumBytes(nonmultiple[0], 0, 20, 0))
    XCTAssertEqual(r.input(nonmultiple[0], at: 10), .invalid)
    let good = fragment4(packet, sizes: [32, 32])
    XCTAssertEqual(r.input(good[0], at: 10), .fragment)
    XCTAssertEqual(r.expire(at: 21), 1)
    XCTAssertEqual(r.datagrams, 0)
    XCTAssertEqual(r.input(good[1], at: 21), .fragment)
    XCTAssertEqual(r.datagrams, 1)
  }

  func testIpv6OutOfOrderFragmentsReassembleExactly() {
    let (_, packet) = route(true)
    let fragments = fragment6(packet, sizes: [32, 32])
    var r = IpReassembler()!
    XCTAssertEqual(r.input(fragments[1], at: 10), .fragment)
    XCTAssertEqual(r.input(fragments[0], at: 11), .complete(packet))
    XCTAssertEqual(r.input(packet, at: 12), .notFragment)
  }

  func testIpv6AtomicFragmentStripsFragmentHeader() {
    let (_, packet) = route(true, 3)
    let fragments = fragment6(packet, sizes: [3])
    var r = IpReassembler()!
    XCTAssertEqual(r.input(fragments[0], at: 10), .complete(packet))
  }

  func testIpv6SkippableOptionExtensionSurvivesFragmentReassembly() throws {
    let (_, udp) = route(true, 1300)
    var expected = Array(udp[0..<40])
    expected[6] = 60
    putWord(&expected, 4, UInt32(8 + udp.count - 40))
    // RFC 8200 action-00 unknown option (type 5, two nonzero bytes), then
    // Pad1 filler. Reassembly must preserve the header while transport demux
    // skips the unknown option rather than rejecting the datagram.
    expected += [17, 0, 5, 2, 0xaa, 0xbb, 0, 0]
    expected += udp[40..<udp.count]
    let plan = try XCTUnwrap(expected.withPacketBytes {
      IPv6FragmentationPlan(packet: $0, identification: 0x1234_5678, mtu: 1280)
    })
    XCTAssertEqual(plan.fragmentCount, 2)
    func write(_ index: Int) -> [UInt8] {
      var storage = [UInt8](repeating: 0, count: 1500)
      return expected.withPacketBytes { packet in
        storage.withUnsafeMutableBytes { raw in
          var writer = PacketWriter(raw)
          XCTAssertTrue(plan.write(fragment: index, from: packet, into: &writer))
          return Array(raw.prefix(writer.count))
        }
      }
    }
    let fragments = [write(0), write(1)]
    var r = IpReassembler()!
    XCTAssertEqual(r.input(fragments[1], at: 0), .fragment)
    XCTAssertEqual(r.input(fragments[0], at: 0), .complete(expected))
    guard case .accepted(let d) = decodeUdp(expected) else { return XCTFail() }
    XCTAssertEqual(d.length, 1300)
  }

  func testIpv6RejectsReservedAndDifferentOverlap() {
    let (_, packet) = route(true)
    let fragments = fragment6(packet, sizes: [32, 32])
    var reserved = fragments[0]
    reserved[43] |= 2
    var r = IpReassembler()!
    XCTAssertEqual(r.input(reserved, at: 10), .invalid)
    XCTAssertEqual(r.input(fragments[1], at: 10), .fragment)
    var evil = fragments[1]
    evil[52] ^= 1
    XCTAssertEqual(r.input(evil, at: 11), .invalid)
    XCTAssertEqual(r.datagrams, 0)
  }

  func testBoundsDoNotEvictOrCorruptExistingDatagrams() {
    let (_, first) = route(false)
    let (_, secondPacket) = route(true)
    let f4 = fragment4(first, sizes: [32, 32])
    let f6 = fragment6(secondPacket, sizes: [32, 32])
    var r = IpReassembler(maxDatagrams: 1, maxBytes: 65_535)!
    XCTAssertEqual(r.input(f4[0], at: 0), .fragment)
    XCTAssertEqual(r.input(f6[0], at: 0), .full)
    XCTAssertEqual(r.input(f4[1], at: 0), .complete(first))
  }

  func testByteBoundDoesNotMutateExistingDatagram() {
    let (_, small) = route(false, 40)
    let fragments = fragment4(small, sizes: [32, 0])
    let (_, other) = route(true)
    let otherFragments = fragment6(other, sizes: [32, 32])
    var r = IpReassembler(maxDatagrams: 2, maxBytes: 40)!
    XCTAssertEqual(r.input(fragments[0], at: 0), .fragment)
    XCTAssertEqual(r.bytesStored, 32)
    XCTAssertEqual(r.input(otherFragments[0], at: 0), .full)
    XCTAssertEqual(r.bytesStored, 32)
    XCTAssertEqual(r.input(fragments[1], at: 0), .complete(small))
    XCTAssertEqual(r.bytesStored, 0)
  }

  func testUdpInputDeliversOnlyReassembledDatagrams() {
    let (_, packet) = route(false, 80)
    let fragments = fragment4(packet, sizes: [32, 32])
    var input = UdpInput(reassembler: IpReassembler()!)
    var delivered: [[UInt8]] = []
    XCTAssertEqual(
      input.input(fragments[0], at: 0) {
        delivered.append($0)
        return .queued
      }, .reassembling)
    XCTAssertEqual(
      input.input(fragments[1], at: 0) {
        delivered.append($0)
        return .queued
      }, .queued)
    XCTAssertEqual(delivered, [packet])
    XCTAssertEqual(input.datagrams, 0)
  }
}
