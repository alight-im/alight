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
}
