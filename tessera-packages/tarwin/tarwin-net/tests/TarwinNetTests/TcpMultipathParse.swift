import TarwinNetIPv6
import XCTest
@testable import TarwinNet

final class TcpMultipathParseTests: XCTestCase {
  private func synWithMpCapable() -> [UInt8] {
    // SYN with MP_CAPABLE (kind 30, len 4, subtype 0, version 1, flags HMAC)
    var b = [UInt8](repeating: 0, count: 44)
    b[0] = 0x45
    b[2] = 0; b[3] = 44
    b[6] = 0x40; b[8] = 64; b[9] = 6
    b[12] = 10; b[13] = 0; b[14] = 0; b[15] = 2
    b[16] = 10; b[17] = 0; b[18] = 0; b[19] = 1
    b[20] = 0x13; b[21] = 0x88
    b[22] = 0x27; b[23] = 0x0f
    b[32] = 0x60  // header 24 bytes
    b[33] = 0x02  // SYN
    b[34] = 0x10; b[35] = 0
    // options at 40..44: kind 30 len 4, subtype 0 | version 1, flags 0x01
    b[40] = 30; b[41] = 4; b[42] = 0x01; b[43] = 0x01
    // tcp checksum
    var sum: UInt32 = 0
    var i = 20
    while i + 1 < 44 { sum += UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
    sum += 0x0a00 + 0x0002 + 0x0a00 + 0x0001 + 6 + 24
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    b[36] = UInt8(check >> 8); b[37] = UInt8(check & 0xff)
    // ip checksum
    var ipSum: UInt32 = 0
    i = 0
    while i + 1 < 20 { ipSum += UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
    while ipSum >> 16 != 0 { ipSum = (ipSum & 0xffff) + (ipSum >> 16) }
    let ipCheck = 0xffff ^ ipSum
    b[10] = UInt8(ipCheck >> 8); b[11] = UInt8(ipCheck & 0xff)
    return b
  }

  func testMpCapableParsedFromSyn() {
    guard let segment = tcpSegment(synWithMpCapable()) else { return XCTFail("decode failed") }
    XCTAssertEqual(segment.options.multipath.count, 1)
    XCTAssertEqual(segment.options.multipath[0].subtype, 0)
    // body feeds MpCapable.decode directly
    let capable = MpCapable.decode(segment.options.multipath[0].body)
    XCTAssertNotNil(capable)
    XCTAssertEqual(capable?.version, 1)
    XCTAssertEqual(capable?.flags, MpCapable.flagHmacSha256)
  }

  func testNonMultipathSegmentsParseEmpty() {
    var bytes = synWithMpCapable()
    bytes[40] = 1; bytes[41] = 1; bytes[42] = 1; bytes[43] = 0  // NOPs + EOL
    // recompute checksum
    bytes[36] = 0; bytes[37] = 0
    var sum: UInt32 = 0
    var i = 20
    while i + 1 < 44 { sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1]); i += 2 }
    sum += 0x0a00 + 0x0002 + 0x0a00 + 0x0001 + 6 + 24
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    bytes[36] = UInt8(check >> 8); bytes[37] = UInt8(check & 0xff)
    guard let segment = tcpSegment(bytes) else { return XCTFail("decode failed") }
    XCTAssertTrue(segment.options.multipath.isEmpty)
  }

  func testTruncatedMultipathOptionRejectsPacket() {
    var bytes = synWithMpCapable()
    bytes[41] = 2  // len 2: no room for subtype octet
    bytes[36] = 0; bytes[37] = 0
    var sum: UInt32 = 0
    var i = 20
    while i + 1 < 44 { sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1]); i += 2 }
    sum += 0x0a00 + 0x0002 + 0x0a00 + 0x0001 + 6 + 24
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    bytes[36] = UInt8(check >> 8); bytes[37] = UInt8(check & 0xff)
    XCTAssertNil(tcpSegment(bytes))
  }
}
