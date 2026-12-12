import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class DatagramTests: XCTestCase {
  func testIpv4OddDatagramIncludesPseudoHeaderAndExcludesPadding() {
    var packet: [UInt8] = [
      0x45, 0, 0, 31, 0, 0, 0x40, 0, 64, 17, 0x4e, 0x97, 192, 0, 2, 1, 198, 51, 100, 2,
      4, 210, 0x16, 46, 0, 11, 0x34, 0x3e, 97, 98, 99, 0, 0,
    ]
    switch decodeUdp(packet) {
    case .accepted(let d):
      XCTAssertTrue(d.destinationPort == 5678 && d.payload == 28 && d.length == 3)
    default: XCTAssertTrue(false)
    }
    packet[30] = 0
    XCTAssertTrue(decodeUdp(packet) == UdpDecode.invalid)
    packet[26] = 0
    packet[27] = 0
    switch decodeUdp(packet) {
    case .accepted(_): break
    default: XCTAssertTrue(false)
    }
    packet[10] = 0
    XCTAssertTrue(decodeUdp(packet) == UdpDecode.invalid)
  }

  func testIpv6RequiresChecksum() {
    var packet: [UInt8] = [
      96, 0, 0, 0, 0, 8, 17, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 2, 0, 8, 0, 0,
    ]
    XCTAssertTrue(decodeUdp(packet) == UdpDecode.invalid)
    packet[46] = 0xff
    packet[47] = 0xd9
    switch decodeUdp(packet) {
    case .accepted(let d): XCTAssertTrue(d.family == IpFamily.v6 && d.length == 0)
    default: XCTAssertTrue(false)
    }
    packet[6] = 44
    XCTAssertTrue(decodeUdp(packet) == UdpDecode.fragment)
  }

  // Darwin sendmsg(::1) with IPV6_HOPOPTS and IPV6_DSTOPTS. Captured on lo0;
  // the receiving kernel delivered "Tarwin-UDP6" and tcpdump verified the checksum.
  private var darwinUDP: [UInt8] {
    [
      0x60, 6, 2, 0, 0, 35, 0, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 60, 0, 1, 4, 0, 0, 0, 0, 17, 0, 0, 0, 1, 2, 0,
      0,
      0xfc, 0xe5, 0xd0, 0xfd, 0, 19, 0x59, 0xf6, 84, 97, 114, 119, 105, 110, 45, 85, 68, 80, 54,
    ]
  }

  func testDarwinPaddingHeadersPreserveUpperLayerChecksumAndOffsets() {
    for first: UInt8 in [0, 60, 17] {
      var ip = darwinUDP
      if first != 0 {
        let skip = first == 60 ? 8 : 16
        ip.removeSubrange(40..<40 + skip)
        ip[5] -= UInt8(skip)
        ip[6] = first
      }
      ip += [0xab, 0xcd]  // Link padding must not reach the endpoint.
      guard case .accepted(let d) = decodeUdp(ip) else { return XCTFail("header \(first)") }
      XCTAssertEqual(d.family, .v6)
      XCTAssertEqual(d.sourcePort, 64741)
      XCTAssertEqual(d.destinationPort, 53501)
      XCTAssertEqual(ip[d.payload..<d.payload + d.length], ArraySlice("Tarwin-UDP6".utf8))
    }
  }

  func testIPv6ExtensionHeadersFollowRfc8200SkipAndValidation() {
    func check(_ at: Int, _ value: UInt8, _ expected: UdpDecode) {
      var ip = darwinUDP
      ip[at] = value
      XCTAssertEqual(decodeUdp(ip), expected)
    }
    check(5, 1, .invalid)
    check(41, 255, .invalid)
    check(43, 5, .invalid)
    check(44, 1, .invalid)
    // Option type 5 has action bits 00: a host that does not implement it
    // skips it and still delivers the transport payload (RFC 8200 §4.2).
    var skippable = darwinUDP
    skippable[42] = 5
    guard case .accepted = decodeUdp(skippable) else {
      return XCTFail("skippable unknown option blocked delivery")
    }
    // Action bits 01/10/11 require discard; demux must not reinterpret the
    // packet as ordinary transport bytes.
    check(42, 0x40, .unsupported)
    check(42, 0x80, .unsupported)
    check(42, 0xc0, .unsupported)
    check(40, 0, .invalid)
    // A second Destination Options header is legal in any position
    // (RFC 8200 §4.1), so the datagram behind two of them is delivered.
    var twice = darwinUDP
    twice[6] = 60
    guard case .accepted = decodeUdp(twice) else {
      return XCTFail("repeated destination options blocked delivery")
    }
    // A Routing header that runs past the payload is malformed.
    check(48, 43, .invalid)
    check(48, 44, .fragment)
    check(48, 50, .unsupported)
    check(64, 0, .invalid)
    var ip = darwinUDP
    ip[52...55] = [0, 0, 0, 1]  // PadN missing its length at end of header.
    XCTAssertEqual(decodeUdp(ip), .invalid)
    ip = darwinUDP
    ip[62...63] = [0, 0]
    XCTAssertEqual(decodeUdp(ip), .invalid)
  }

  private func udp4WithOptions(_ options: [UInt8]) -> [UInt8] {
    var packet: [UInt8] = [
      0x45, 0, 0, 31, 0, 0, 0x40, 0, 64, 17, 0x4e, 0x97, 192, 0, 2, 1, 198, 51, 100, 2,
      4, 210, 0x16, 46, 0, 11, 0x34, 0x3e, 97, 98, 99, 0, 0,
    ]
    precondition(options.count % 4 == 0)
    packet[0] = 0x40 | UInt8(5 + options.count / 4)
    let total = Int(word(packet, 2)) + options.count
    packet[2] = UInt8(total >> 8)
    packet[3] = UInt8(truncatingIfNeeded: total)
    packet.insert(contentsOf: options, at: 20)
    packet[10] = 0
    packet[11] = 0
    let headerLength = Int(packet[0] & 15) * 4
    let checksum = 0xffff ^ sumBytes(packet, 0, headerLength, 0)
    packet[10] = UInt8(checksum >> 8)
    packet[11] = UInt8(truncatingIfNeeded: checksum)
    return packet
  }

  func testIpv4OptionsAreFramedSkippedAndSourceRoutesBounded() {
    // RFC 1122 §3.2.1.8: options unknown to the transport are skipped, not
    // delivery blockers. NOP/NOP/END padding is exactly framed.
    let optionCases: [[UInt8]] = [[1, 1, 0, 0], [30, 4, 0xaa, 0xbb]]
    for options in optionCases {
      switch decodeUdp(udp4WithOptions(options)) {
      case .accepted(let datagram):
        XCTAssertEqual(datagram.payload, 32)
        XCTAssertEqual(datagram.length, 3)
      default:
        XCTFail("valid IPv4 options \(options) blocked UDP delivery")
      }
    }
    // A TLV claiming bytes beyond the header is malformed.
    XCTAssertEqual(decodeUdp(udp4WithOptions([30, 8, 0, 0])), .invalid)
    // A completed strict source route is at its final destination and may be
    // delivered; an incomplete one is a forwarding instruction outside this
    // host stack's profile.
    let complete: [UInt8] = [137, 7, 8, 10, 0, 0, 1, 0]
    guard case .accepted = decodeUdp(udp4WithOptions(complete)) else {
      return XCTFail("completed source route was not accepted at final destination")
    }
    let incomplete: [UInt8] = [137, 7, 4, 10, 0, 0, 1, 0]
    XCTAssertEqual(decodeUdp(udp4WithOptions(incomplete)), .unsupported)
    let unalignedPointer: [UInt8] = [137, 7, 5, 10, 0, 0, 1, 0]
    XCTAssertEqual(decodeUdp(udp4WithOptions(unalignedPointer)), .invalid)
  }

  func testBackgroundYieldsOnlyWhenCongestedAndPacedTrafficWaits() {
    let heads = [
      FlowHead(notBefore: 0, background: true, finish: 1, ordinal: 0),
      FlowHead(notBefore: 0, background: false, finish: 9, ordinal: 1),
      FlowHead(notBefore: 7, background: false, finish: 3, ordinal: 2),
    ]
    XCTAssertTrue(nextFlow(heads, 1, false) == 0)
    XCTAssertTrue(nextFlow(heads, 1, true) == 1)
    XCTAssertTrue(nextFlow(heads, 7, true) == 2)
    XCTAssertTrue(flowFinish(30, 90, 64) == 154)
  }
}
