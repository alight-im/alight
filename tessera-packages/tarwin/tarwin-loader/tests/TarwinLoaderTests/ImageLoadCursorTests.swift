import XCTest
@testable import TarwinLoader

final class ImageLoadCursorTests: XCTestCase {
  func testChecksAllSegmentsBeforeIteration() throws {
    var storage = [UInt8](repeating: 0, count: 12_289)
    func put(_ value: UInt64, at: Int, count: Int) {
      for i in 0..<count { storage[1 + at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(UInt64(ElfMachine.x64), at: 18, count: 2)
    for (h, offset, address, flags, size) in [
      (64, 4096, 0, 5, 4), (176, 8192, 8192, 6, 3),
    ] {
      put(1, at: h, count: 4)
      put(UInt64(flags), at: h + 4, count: 4)
      put(UInt64(offset), at: h + 8, count: 8)
      put(UInt64(address), at: h + 16, count: 8)
      put(UInt64(size), at: h + 32, count: 8)
      put(4096, at: h + 40, count: 8)
      put(4096, at: h + 48, count: 8)
    }
    put(4, at: 120, count: 4)
    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<232, loaderRecords: nil)
    let wrapping = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 4096)
    XCTAssertNil(ImageLoadCursor(image, file: wrapping, addressLimit: 16_384))
    XCTAssertNil(ImageRelroCursor(image, file: wrapping, addressLimit: 16_384))
    try storage.withUnsafeBytes { bytes in
      let file = UnsafeRawBufferPointer(rebasing: bytes[1...])
      var cursor = try XCTUnwrap(ImageLoadCursor(image, file: file, addressLimit: 16_384))
      let first = try XCTUnwrap(cursor.next())
      let second = try XCTUnwrap(cursor.next())
      XCTAssertEqual(first.fileOffset, 4096)
      XCTAssertEqual(first.fileBytes, 4)
      XCTAssertEqual(first.virtualAddress, 0)
      XCTAssertEqual(first.flags, 5)
      XCTAssertEqual(second.fileOffset, 8192)
      XCTAssertEqual(second.virtualAddress, 8192)
      XCTAssertEqual(second.fileBytes, 3)
      XCTAssertEqual(second.memoryBytes, 4096)
      XCTAssertEqual(second.flags, 6)
      XCTAssertNil(cursor.next())
    }
    put(7, at: 180, count: 4)
    storage.withUnsafeBytes { bytes in
      XCTAssertNil(ImageLoadCursor(image, file: .init(rebasing: bytes[1...]), addressLimit: 16_384))
    }
  }
}
