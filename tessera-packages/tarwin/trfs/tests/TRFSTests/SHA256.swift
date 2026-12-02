import XCTest

@testable import TRFS

final class SHA256Tests: XCTestCase {
  private func digest(_ input: [UInt8], split: Int? = nil) -> [UInt8]? {
    var state = TrfsSHA256()
    let added: Bool = input.withUnsafeBytes { bytes in
      guard let split else { return state.add(bytes) }
      guard state.add(UnsafeRawBufferPointer(rebasing: bytes[..<split])) else { return false }
      return state.add(UnsafeRawBufferPointer(rebasing: bytes[split...]))
    }
    guard added, var out = state.finish() else { return nil }
    return withUnsafeBytes(of: &out) { Array($0) }
  }

  private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  func testFipsKnownAnswerVectors() {
    XCTAssertEqual(
      hex(digest([])!),
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    XCTAssertEqual(
      hex(digest(Array("abc".utf8))!),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    XCTAssertEqual(
      hex(digest(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))!),
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
  }

  func testEveryPaddingBoundaryAndStreamingSplitMatchesIndependentImplementation() {
    for length in [0, 1, 3, 54, 55, 56, 57, 63, 64, 65, 127, 128, 129, 4064, 4096] {
      var input = [UInt8](repeating: 0, count: length)
      for i in input.indices { input[i] = UInt8(truncatingIfNeeded: i * 131 + length * 17) }
      let expected = TestSHA256.hash(input)
      XCTAssertEqual(digest(input), expected, "length \(length)")
      for split in [0, 1, length / 2, max(0, length - 1), length] where split <= length {
        XCTAssertEqual(digest(input, split: split), expected, "length \(length), split \(split)")
      }
    }
  }

  func testFinishedDigestStateCannotBeExtendedOrFinishedTwice() {
    var state = TrfsSHA256()
    XCTAssertTrue(Array("abc".utf8).withUnsafeBytes { state.add($0) })
    XCTAssertNotNil(state.finish())
    XCTAssertNil(state.finish())
    XCTAssertFalse(Array("d".utf8).withUnsafeBytes { state.add($0) })
  }
}
