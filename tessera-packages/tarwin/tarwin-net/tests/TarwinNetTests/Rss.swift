import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class RssTests: XCTestCase {
  // Key bytes 0,1,2,...,39; vectors produced by the independent python
  // reference implementation of the Microsoft Toeplitz algorithm.
  private let key = RssKey((0..<40).map { UInt8($0) })!

  func testV4Vector() {
    let h = key.hash(
      source: [192, 0, 2, 1], destination: [192, 0, 2, 2], sourcePort: 1024, destinationPort: 80)
    XCTAssertEqual(h, 0x0256fd83)
  }

  func testV6Vector() {
    let src: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [1]
    let dst: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [2]
    let h = key.hash(source: src, destination: dst, sourcePort: 1024, destinationPort: 80)
    XCTAssertEqual(h, 0xe0b61d63)
  }

  func testDirectionality() {
    // Standard Toeplitz is directional: the reverse tuple hashes elsewhere.
    let reverse = key.hash(
      source: [192, 0, 2, 2], destination: [192, 0, 2, 1], sourcePort: 80, destinationPort: 1024)
    XCTAssertEqual(reverse, 0x532f0452)
  }

  func testQueueSelectionMasksLowBits() {
    let q4 = key.queue(
      of: 4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2], sourcePort: 1024,
      destinationPort: 80)
    XCTAssertEqual(q4, Int(0x0256fd83 & 3))
    let q16 = key.queue(
      of: 16, source: [192, 0, 2, 1], destination: [192, 0, 2, 2], sourcePort: 1024,
      destinationPort: 80)
    XCTAssertEqual(q16, Int(0x0256fd83 & 15))
  }

  func testRejectsMalformedInput() {
    XCTAssertNil(RssKey([1, 2, 3]))  // wrong key length
    XCTAssertNil(
      key.hash(source: [1, 2, 3], destination: [192, 0, 2, 2], sourcePort: 1, destinationPort: 2))
    XCTAssertNil(
      key.queue(
        of: 3, source: [192, 0, 2, 1], destination: [192, 0, 2, 2], sourcePort: 1,
        destinationPort: 2))  // non-power-of-two queue count
  }
}
