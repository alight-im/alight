import TarwinNetIPv6
import XCTest
@testable import TarwinNet

private func hexBytes(_ s: String) -> [UInt8] {
  var out: [UInt8] = []
  var i = s.startIndex
  while i < s.endIndex {
    let j = s.index(i, offsetBy: 2)
    out.append(UInt8(s[i..<j], radix: 16)!)
    i = j
  }
  return out
}

private let v6src = hexBytes("fe800000000000000000000000000099")
private let v6dst = hexBytes("20010db8000000000000000000000001")

final class IcmpTests: XCTestCase {

  // Independent vectors computed with python3 (struct + manual one's complement).

  func testV4PortUnreachable() {
    let b = hexBytes(
      "0303ed1b0000000045000020000000004011aecb0a000001c00002010fa00035000c0000")
    let r = icmpError(b, v6: false)
    XCTAssertNotNil(r)
    XCTAssertEqual(r?.error.kind, .portUnreachable)
    XCTAssertEqual(r?.error.family, .v4)
    XCTAssertEqual(r?.error.originalProtocol, 17)
    XCTAssertEqual(r?.error.originalSource, [10, 0, 0, 1])
    XCTAssertEqual(r?.error.originalDestination, [192, 0, 2, 1])
    XCTAssertEqual(r?.error.sourcePort, 4000)
    XCTAssertEqual(r?.error.destinationPort, 53)
    XCTAssertEqual(r?.embedded, 28)
  }

  func testV4FragmentationNeededMtu() {
    let b = hexBytes(
      "0304e7a20000057845000020000000004011aecb0a000001c00002010fa00035000c0000")
    let r = icmpError(b, v6: false)
    XCTAssertEqual(r?.error.kind, .fragmentationNeeded(mtu: 1400))
  }

  func testV4BadChecksumRejected() {
    var b = hexBytes(
      "0303ed1b0000000045000020000000004011aecb0a000001c00002010fa00035000c0000")
    b[10] ^= 1
    XCTAssertNil(icmpError(b, v6: false))
  }

  func testV4NonErrorTypeRejected() {
    let echo = hexBytes("0800a1f41234000568656c6c6f")
    XCTAssertNil(icmpError(echo, v6: false))
  }

  func testV4EmbeddedNonFirstFragmentHasNoPorts() {
    // Rewrite the embedded v4 header with fragment offset 1, re-checksum the message.
    var b = hexBytes(
      "0303ed1b0000000045000020000000004011aecb0a000001c00002010fa00035000c0000")
    b[8 + 6] = 0x20  // fragment offset bits 0x2000 >> 8 — MF set, offset 0 still first;
    // set a nonzero offset instead:
    b[8 + 6] = 0x00
    b[8 + 7] = 0x01
    // Recompute ICMP checksum.
    b[2] = 0
    b[3] = 0
    var sum = 0
    for i in stride(from: 0, to: b.count - b.count % 2, by: 2) {
      sum += Int(b[i]) << 8 | Int(b[i + 1])
    }
    if b.count % 2 == 1 { sum += Int(b[b.count - 1]) << 8 }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let c = 0xffff - sum
    b[2] = UInt8(c >> 8)
    b[3] = UInt8(c & 0xff)
    let r = icmpError(b, v6: false)
    XCTAssertNotNil(r)
    XCTAssertEqual(r?.error.originalProtocol, 17)
    XCTAssertNil(r?.error.sourcePort)
    XCTAssertNil(r?.error.destinationPort)
  }

  func testV6PacketTooBig() {
    let b = hexBytes(
      "0200848f00000500600000000014064020010db8000000000000000000000001"
        + "20010db8000000000000000000000002138801bb00000001000000005010200000000000")
    let r = icmpError(b, v6: true, v6Source: v6src, v6Destination: v6dst)
    XCTAssertNotNil(r)
    XCTAssertEqual(r?.error.kind, .fragmentationNeeded(mtu: 1280))
    XCTAssertEqual(r?.error.originalProtocol, 6)
    XCTAssertEqual(r?.error.sourcePort, 5000)
    XCTAssertEqual(r?.error.destinationPort, 443)
  }

  func testV6TimeExceededIsNotV4Unreachable() {
    // v6 type 3 is time-exceeded; a family-blind decoder would misread it as
    // v4 destination-unreachable code 0. The family comes from the caller.
    let b = hexBytes(
      "0300888f00000000600000000014064020010db8000000000000000000000001"
        + "20010db8000000000000000000000002138801bb00000001000000005010200000000000")
    let r = icmpError(b, v6: true, v6Source: v6src, v6Destination: v6dst)
    XCTAssertEqual(r?.error.kind, .timeExceeded)
  }

  func testV6ChecksumRequiresCorrectPseudoHeader() {
    let b = hexBytes(
      "0200848f00000500600000000014064020010db8000000000000000000000001"
        + "20010db8000000000000000000000002138801bb00000001000000005010200000000000")
    var wrong = v6dst
    wrong[15] ^= 1
    XCTAssertNil(icmpError(b, v6: true, v6Source: v6src, v6Destination: wrong))
  }

  func testEchoDecode() {
    let b = hexBytes("0800a1f41234000568656c6c6f")
    let e = icmpEcho(b, v6: false)
    XCTAssertNotNil(e)
    XCTAssertEqual(e?.request, true)
    XCTAssertEqual(e?.identifier, 0x1234)
    XCTAssertEqual(e?.sequence, 5)
    XCTAssertEqual(Array(e!.body), Array("hello".utf8))
  }

  func testEchoRoundTripBothFamilies() {
    var buf = [UInt8](repeating: 0, count: 64)
    let body = ArraySlice("xyzzy".utf8.map { $0 })
    let n = icmpEchoEncode(
      &buf, at: 0, v6: false, request: true, identifier: 7, sequence: 9, body: body)
    let d = icmpEcho(Array(buf[0..<n]), v6: false)
    XCTAssertEqual(d?.identifier, 7)
    XCTAssertEqual(d?.sequence, 9)
    XCTAssertEqual(Array(d!.body), Array(body))

    var buf6 = [UInt8](repeating: 0, count: 64)
    let n6 = icmpEchoEncode(
      &buf6, at: 0, v6: true, request: false, identifier: 7, sequence: 9, body: body,
      v6Source: v6src, v6Destination: v6dst)
    let d6 = icmpEcho(
      Array(buf6[0..<n6]), v6: true, v6Source: v6src, v6Destination: v6dst)
    XCTAssertNotNil(d6)
    XCTAssertEqual(d6?.request, false)
  }

  func testErrorEncodeDecodeRoundTripV4() {
    // Build an original v4/UDP packet, embed it, decode it back.
    var orig = [UInt8](repeating: 0, count: 28)
    orig[0] = 0x45
    orig[9] = 17
    orig[12] = 10; orig[13] = 0; orig[14] = 0; orig[15] = 2
    orig[16] = 192; orig[17] = 0; orig[18] = 2; orig[19] = 9
    orig[20] = 0x0f; orig[21] = 0xa0  // source port 4000
    orig[22] = 0x00; orig[23] = 0x35  // destination port 53
    var buf = [UInt8](repeating: 0, count: 128)
    let n = icmpErrorEncode(&buf, at: 0, v6: false, kind: .portUnreachable, original: orig[...])
    XCTAssertNotNil(n)
    let r = icmpError(Array(buf[0..<n!]), v6: false)
    XCTAssertEqual(r?.error.kind, .portUnreachable)
    XCTAssertEqual(r?.error.sourcePort, 4000)
    XCTAssertEqual(r?.error.destinationPort, 53)
  }

  func testErrorDecodeV4TcpCarriesQuotedSequence() {
    var orig = [UInt8](repeating: 0, count: 28)
    orig[0] = 0x45
    orig[9] = 6
    orig[12] = 10; orig[13] = 0; orig[14] = 0; orig[15] = 2
    orig[16] = 192; orig[17] = 0; orig[18] = 2; orig[19] = 9
    orig[20] = 0x0f; orig[21] = 0xa0
    orig[22] = 0x01; orig[23] = 0xbb
    orig[24] = 0xde; orig[25] = 0xad; orig[26] = 0xbe; orig[27] = 0xef
    var buf = [UInt8](repeating: 0, count: 128)
    let n = icmpErrorEncode(&buf, at: 0, v6: false, kind: .timeExceeded, original: orig[...])
    XCTAssertNotNil(n)
    let decoded = icmpError(Array(buf[0..<n!]), v6: false)
    XCTAssertEqual(decoded?.error.originalProtocol, 6)
    XCTAssertEqual(decoded?.error.tcpSequence, 0xdead_beef)
  }

  func testErrorEncodeDecodeRoundTripV6TooBig() {
    var orig = [UInt8](repeating: 0, count: 48)
    orig[0] = 0x60
    orig[6] = 6
    for i in 0..<16 { orig[8 + i] = v6dst[i]; orig[24 + i] = v6src[i] }
    orig[40] = 0x13; orig[41] = 0x88  // source port 5000
    orig[42] = 0x01; orig[43] = 0xbb  // destination port 443
    orig[44] = 0x12; orig[45] = 0x34; orig[46] = 0x56; orig[47] = 0x78
    var buf = [UInt8](repeating: 0, count: 256)
    let n = icmpErrorEncode(
      &buf, at: 0, v6: true, kind: .fragmentationNeeded(mtu: 1280), original: orig[...],
      v6Source: v6src, v6Destination: v6dst)
    XCTAssertNotNil(n)
    let r = icmpError(
      Array(buf[0..<n!]), v6: true, v6Source: v6src, v6Destination: v6dst)
    XCTAssertEqual(r?.error.kind, .fragmentationNeeded(mtu: 1280))
    XCTAssertEqual(r?.error.sourcePort, 5000)
    XCTAssertEqual(r?.error.tcpSequence, 0x1234_5678)
  }

  func testV6EmbeddedExtensionHeadersStillYieldPorts() {
    // Original: TCP packet with one Destination Options header. ICMP errors
    // are evidence about a packet already sent, so extension bytes must be
    // walked structurally to recover the transport tuple rather than treated
    // as an end-host acceptance decision.
    var original: [UInt8] = [0x60, 0, 0, 0, 0, 28, 60, 64]
    for i in 0..<16 { original.append(v6dst[i]) }
    for i in 0..<16 { original.append(v6src[i]) }
    original += [6, 0, 1, 4, 0, 0, 0, 0]  // next TCP, PadN(4)
    original += [0x13, 0x88, 0x01, 0xbb]  // TCP ports 5000 -> 443
    original += [0xaa, 0xbb, 0xcc, 0xdd]  // TCP sequence
    var buf = [UInt8](repeating: 0, count: 256)
    let n = icmpErrorEncode(
      &buf, at: 0, v6: true, kind: .fragmentationNeeded(mtu: 1280),
      original: original[...], v6Source: v6src, v6Destination: v6dst)
    XCTAssertNotNil(n)
    let decoded = icmpError(
      Array(buf[0..<n!]), v6: true, v6Source: v6src, v6Destination: v6dst)
    XCTAssertEqual(decoded?.error.originalProtocol, 6)
    XCTAssertEqual(decoded?.error.sourcePort, 5000)
    XCTAssertEqual(decoded?.error.destinationPort, 443)
    XCTAssertEqual(decoded?.error.tcpSequence, 0xaabb_ccdd)
  }

  func testV6EmbeddedNonFirstFragmentKeepsProtocolButNoPorts() {
    var original: [UInt8] = [0x60, 0, 0, 0, 0, 16, 44, 64]
    for i in 0..<16 { original.append(v6dst[i]) }
    for i in 0..<16 { original.append(v6src[i]) }
    original += [17, 0, 0, 8, 0, 0, 0, 1]  // UDP, fragment offset 8 bytes
    original += [0, 0, 0, 0, 0, 0, 0, 0]  // fragment body, never ports
    var buf = [UInt8](repeating: 0, count: 256)
    let n = icmpErrorEncode(
      &buf, at: 0, v6: true, kind: .timeExceeded,
      original: original[...], v6Source: v6src, v6Destination: v6dst)
    XCTAssertNotNil(n)
    let decoded = icmpError(
      Array(buf[0..<n!]), v6: true, v6Source: v6src, v6Destination: v6dst)
    XCTAssertEqual(decoded?.error.originalProtocol, 17)
    XCTAssertNil(decoded?.error.sourcePort)
    XCTAssertNil(decoded?.error.destinationPort)
  }

  func testTruncatedBodiesRejected() {
    XCTAssertNil(icmpError([3, 3, 0, 0], v6: false))
    XCTAssertNil(icmpEcho([8, 0, 0, 0, 0, 1], v6: false))
    // Error header valid but embedded original truncated below one IP header.
    let b = hexBytes("0303ed1b0000000045000020000000004011aecb0a000001c00002010fa00035000c0000")
    XCTAssertNil(icmpError(Array(b[0..<20]), v6: false))
  }
}
