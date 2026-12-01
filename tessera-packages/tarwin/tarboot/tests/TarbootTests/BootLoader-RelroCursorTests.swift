import XCTest
@testable import Tarboot

final class BootLoaderRelroCursorTests: XCTestCase {
  private func makeFile() -> [UInt8] {
    var file = [UInt8](repeating: 0, count: 12_288)
    func put(_ value: UInt64, at: Int, count: Int) {
      for i in 0..<count { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(UInt64(ElfMachine.x64), at: 18, count: 2)
    for (header, start) in [(64, 4096), (120, 8192)] {
      put(1, at: header, count: 4)
      put(6, at: header + 4, count: 4)
      put(UInt64(start), at: header + 8, count: 8)
      put(UInt64(start), at: header + 16, count: 8)
      put(4096, at: header + 32, count: 8)
      put(4096, at: header + 40, count: 8)
      put(4096, at: header + 48, count: 8)
    }
    // Canonical adjacent ranges cross the two ordered loads.
    for (header, start, length) in [(176, 4096, 2048), (232, 6144, 4096)] {
      put(0x6474_e552, at: header, count: 4)
      put(UInt64(start), at: header + 8, count: 8)
      put(UInt64(start), at: header + 16, count: 8)
      put(UInt64(length), at: header + 32, count: 8)
      put(UInt64(length), at: header + 40, count: 8)
    }
    return file
  }

  private func put(_ value: UInt64, in file: inout [UInt8], at: Int, count: Int = 8) {
    for i in 0..<count { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }

  func testCanonicalAdjacentRelroRangesAreAcceptedAndUnorderedOnesRefused() throws {
    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<288, loaderRecords: nil)
    try makeFile().withUnsafeBytes { bytes in
      var cursor = try XCTUnwrap(ImageRelroCursor(image, file: bytes, addressLimit: 16_384))
      XCTAssertEqual(cursor.next()?.address, 4096)
      XCTAssertEqual(cursor.next()?.address, 6144)
      XCTAssertNil(cursor.next())
    }

    var unordered = makeFile()
    put(6144, in: &unordered, at: 176 + 8)
    put(6144, in: &unordered, at: 176 + 16)
    put(4096, in: &unordered, at: 176 + 32)
    put(4096, in: &unordered, at: 176 + 40)
    put(4096, in: &unordered, at: 232 + 8)
    put(4096, in: &unordered, at: 232 + 16)
    put(2048, in: &unordered, at: 232 + 32)
    put(2048, in: &unordered, at: 232 + 40)
    unordered.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }
  }
}
