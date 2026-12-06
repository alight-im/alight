@testable import TarwinKernelCalls
import XCTest

final class WireDecodingTests: XCTestCase {
  func testWireWordsDecodeLittleEndianAtByteOffsets() {
    let bytes: [UInt8] = [
      0xff, 0x78, 0x56, 0x34, 0x12, 0xbc, 0x9a, 0xf0,
      0xde, 0xef, 0xbe, 0xad, 0xde, 0x11, 0x22, 0x33,
    ]
    bytes.withUnsafeBufferPointer { buffer in
      let raw = UnsafeRawBufferPointer(buffer)
      XCTAssertEqual(wireUInt64(raw, at: 1), 0xdef0_9abc_1234_5678)
      XCTAssertEqual(wireUInt32(raw, at: 9), 0xdead_beef)
      XCTAssertEqual(wireUInt32(raw, at: 12), 0x3322_11de)
    }
  }

  func testCopiedUTF8ValidationAcceptsScalarsAndRejectsMalformedEncodings() {
    for bytes in [
      [UInt8](),
      Array("plain ascii".utf8),
      Array("héllo".utf8),
      Array("τessera".utf8),
      Array("􀀀 boundary".utf8),
    ] {
      bytes.withUnsafeBufferPointer { XCTAssertTrue(validCopiedUTF8(UnsafeRawBufferPointer($0))) }
    }
    for bytes in [
      [UInt8(0x80)],
      [UInt8(0xc0), 0x80],  // overlong NUL
      [UInt8(0xc2)],
      [UInt8(0xe0), 0x80, 0x80],  // overlong three-byte form
      [UInt8(0xed), 0xa0, 0x80],  // UTF-16 surrogate half
      [UInt8(0xf4), 0x90, 0x80, 0x80],  // above U+10FFFF
      [UInt8(0xf5), 0x80, 0x80, 0x80],
      [UInt8(0x61), 0xe2, 0x28, 0xa1],
    ] {
      bytes.withUnsafeBufferPointer { XCTAssertFalse(validCopiedUTF8(UnsafeRawBufferPointer($0))) }
    }
  }

  func testStartupEntryValidationAtFullCapAndReservedBoundaries() {
    func putTag(_ tag: UInt32, _ bytes: inout [UInt8], _ index: Int) {
      let at = index * 16
      for byte in 0..<4 { bytes[at + byte] = UInt8(truncatingIfNeeded: tag >> (byte * 8)) }
    }
    var bytes = [UInt8](repeating: 0, count: 256 * 16)
    for index in 0..<256 { putTag(UInt32(4096 + index), &bytes, index) }
    bytes.withUnsafeBufferPointer { buffer in
      let raw = UnsafeRawBufferPointer(buffer)
      XCTAssertTrue(validParentStartupEntries(raw))
      XCTAssertFalse(validParentStartupEntries(UnsafeRawBufferPointer(rebasing: raw[..<17])))
    }
    // Decision EX-127: every fixed tag but the three standard streams is the
    // Launcher's to mint, the executable's included.
    for tag in [UInt32(0), 1, 2, 8, 12, 14, 15, 4095] {
      putTag(tag, &bytes, 255)
      bytes.withUnsafeBufferPointer {
        XCTAssertFalse(validParentStartupEntries(UnsafeRawBufferPointer($0)))
      }
    }
    for tag in [UInt32(9), 10, 11] {
      putTag(tag, &bytes, 255)
      bytes.withUnsafeBufferPointer {
        XCTAssertTrue(validParentStartupEntries(UnsafeRawBufferPointer($0)))
      }
    }
  }
}
