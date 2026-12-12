import XCTest

@testable import TarwinNetIPv6

/// IPv4 header validation: exact option framing, END/NOP layout, the
/// source-route forwarding exclusion and fragment classification.
final class IPv4PacketTests: XCTestCase {
  /// One IPv4 header plus payload, checksummed. `options` is written after
  /// the fixed twenty bytes and zero-padded to a four-byte boundary.
  private func packet(
    totalLength: Int? = nil, options: [UInt8] = [], checksum: Bool = true,
    flagsFragment: UInt16 = 0, version: UInt8 = 4, payload: Int = 8
  ) -> [UInt8] {
    let padding = (4 - options.count % 4) % 4
    let headerLength = 20 + options.count + padding
    var bytes = [UInt8](repeating: 0, count: max(headerLength + payload, headerLength))
    bytes[0] = version << 4 | UInt8(headerLength / 4)
    let total = totalLength ?? headerLength + payload
    bytes[2] = UInt8(total >> 8)
    bytes[3] = UInt8(total & 0xff)
    bytes[6] = UInt8(flagsFragment >> 8)
    bytes[7] = UInt8(flagsFragment & 0xff)
    for (i, byte) in options.enumerated() { bytes[20 + i] = byte }
    if checksum {
      // The header words must sum to 0xffff once the field is written.
      var sum: UInt32 = 0
      for i in stride(from: 0, to: headerLength, by: 2) {
        if i == 10 { continue }
        sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
      }
      while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
      let field = UInt16(~sum & 0xffff)
      bytes[10] = UInt8(field >> 8)
      bytes[11] = UInt8(field & 0xff)
    }
    return bytes
  }

  private func parse(_ bytes: [UInt8]) -> Ipv4Packet {
    bytes.withPacketBytes { parseIpv4Packet($0) }
  }

  func testPlainHeaderIsUnfragmented() {
    let bytes = packet()
    XCTAssertEqual(
      parse(bytes), .unfragmented(headerLength: 20, totalLength: bytes.count))
  }

  func testVersionAndLengthBounds() {
    XCTAssertEqual(parse(packet(version: 6)), .invalid)
    // A total length beyond the bytes present cannot be input.
    XCTAssertEqual(parse(packet(totalLength: 65_000)), .invalid)
    // A total length below the header length is malformed.
    XCTAssertEqual(parse(packet(totalLength: 10)), .invalid)
  }

  func testDamagedChecksumIsInvalid() {
    var bytes = packet()
    bytes[4] ^= 0x01
    XCTAssertEqual(parse(bytes), .invalid)
  }

  func testReservedFlagSetIsInvalid() {
    XCTAssertEqual(parse(packet(flagsFragment: 0x8000)), .invalid)
  }

  func testMoreFragmentsClassifies() {
    let bytes = packet(flagsFragment: 0x2000)
    XCTAssertEqual(parse(bytes), .fragment(headerLength: 20, totalLength: bytes.count))
  }

  func testNonzeroOffsetClassifies() {
    let bytes = packet(flagsFragment: 0x00b8)
    XCTAssertEqual(parse(bytes), .fragment(headerLength: 20, totalLength: bytes.count))
  }

  func testNopAndEndPaddingIsAccepted() {
    // NOP NOP END then zero padding to the boundary.
    let bytes = packet(options: [1, 1, 0])
    XCTAssertEqual(
      parse(bytes), .unfragmented(headerLength: 24, totalLength: bytes.count))
  }

  func testUnknownOptionIsSkippedByFraming() {
    // A copy/class/number byte of 30 with length 4: unknown, skipped whole.
    let bytes = packet(options: [30, 4, 0xaa, 0xbb, 0])
    XCTAssertEqual(
      parse(bytes), .unfragmented(headerLength: 28, totalLength: bytes.count))
  }

  func testTruncatedOptionLengthIsInvalid() {
    // Length 6 reaches past the header's option end.
    XCTAssertEqual(parse(packet(options: [30, 6, 0xaa])), .invalid)
    // Length below 2 cannot frame.
    XCTAssertEqual(parse(packet(options: [30, 1, 0xaa, 0xbb])), .invalid)
    // A copied option type whose length byte is absent is malformed.
    XCTAssertEqual(parse(packet(options: [30, 0, 0])), .invalid)
  }

  func testCompleteLooseSourceRouteIsAccepted() {
    // Loose source route (131), length 7: pointer 8 has passed the final
    // hop (pointer > length), so delivery at the final destination stands.
    let bytes = packet(options: [131, 7, 8, 10, 0, 0, 1, 0])
    XCTAssertEqual(
      parse(bytes), .unfragmented(headerLength: 28, totalLength: bytes.count))
  }

  func testIncompleteLooseSourceRouteIsUnsupported() {
    // Pointer 4 still names the first hop: forwarding instruction.
    XCTAssertEqual(parse(packet(options: [131, 7, 4, 10, 0, 0, 1, 0])), .unsupported)
  }

  func testIncompleteStrictSourceRouteIsUnsupported() {
    XCTAssertEqual(parse(packet(options: [137, 7, 4, 10, 0, 0, 1, 0])), .unsupported)
  }

  func testCompleteStrictSourceRouteIsAccepted() {
    let bytes = packet(options: [137, 7, 8, 10, 0, 0, 1, 0])
    XCTAssertEqual(
      parse(bytes), .unfragmented(headerLength: 28, totalLength: bytes.count))
  }

  func testMalformedSourceRouteFramingIsInvalid() {
    // Length must be at least 7 with the hop area a whole number of
    // addresses, and the pointer aligned to the hop layout.
    XCTAssertEqual(parse(packet(options: [131, 3, 4, 0])), .invalid)
    XCTAssertEqual(parse(packet(options: [131, 8, 4, 10, 0, 0, 1, 0, 0])), .invalid)
    XCTAssertEqual(parse(packet(options: [131, 7, 5, 10, 0, 0, 1, 0])), .invalid)
  }

  func testEndOfOptionsStopsParsing() {
    // After END, bytes that would be malformed options are padding.
    let bytes = packet(options: [0, 131, 7, 4])
    XCTAssertEqual(
      parse(bytes), .unfragmented(headerLength: 24, totalLength: bytes.count))
  }

  func testPacketShorterThanHeaderIsInvalid() {
    XCTAssertEqual(parse([UInt8](repeating: 0, count: 10)), .invalid)
    // Version 4 with fewer than twenty bytes of header length.
    var short = packet()
    short[0] = 4 << 4 | 4
    XCTAssertEqual(parse(short), .invalid)
  }
}
