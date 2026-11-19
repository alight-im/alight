import XCTest
@testable import TarwinLoader

final class ImageRelroCursorTests: XCTestCase {
  func testRealELFLoadAndRelroGeometry() throws {
    let url = try XCTUnwrap(Bundle.module.url(
      forResource: "dispatch-fields-aarch64", withExtension: "elf", subdirectory: "Fixtures"))
    let file = Array(try Data(contentsOf: url))
    try file.withUnsafeBytes { bytes in
      let image = try XCTUnwrap(inspectLayout(
        bytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true))
      var loads = try XCTUnwrap(ImageLoadCursor(image, file: bytes, addressLimit: 1 << 32))
      XCTAssertEqual(loads.next()?.virtualAddress, 0x4000)
      XCTAssertEqual(loads.next()?.virtualAddress, 0x8000)
      XCTAssertEqual(loads.next()?.virtualAddress, 0xc000)
      XCTAssertNil(loads.next())
      var relro = try XCTUnwrap(ImageRelroCursor(image, file: bytes, addressLimit: 1 << 32))
      let range = try XCTUnwrap(relro.next())
      XCTAssertEqual(range.address, 0x8000)
      XCTAssertEqual(range.fileOffset, 0x8000)
      XCTAssertEqual(range.memoryBytes, 0x38)
      XCTAssertEqual(range.fileBytes, 0x38)
      XCTAssertNil(relro.next())
    }
  }

  func testValidatesEveryRelroRangeAgainstLoadMappings() throws {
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
    for (header, start, length) in [(176, 6144, 4096), (232, 4096, 2048)] {
      put(0x6474_e552, at: header, count: 4)
      put(UInt64(start), at: header + 8, count: 8)
      put(UInt64(start), at: header + 16, count: 8)
      put(UInt64(length), at: header + 32, count: 8)
      put(UInt64(length), at: header + 40, count: 8)
    }
    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<288, loaderRecords: nil)
    try file.withUnsafeBytes { bytes in
      var cursor = try XCTUnwrap(ImageRelroCursor(image, file: bytes, addressLimit: 16_384))
      let first = try XCTUnwrap(cursor.next())
      XCTAssertEqual(first.address, 6144)
      XCTAssertEqual(first.memoryBytes, 4096)
      XCTAssertEqual(first.fileOffset, 6144)
      XCTAssertEqual(first.fileBytes, 4096)
      XCTAssertEqual(cursor.next()?.address, 4096)
      XCTAssertNil(cursor.next())
    }
    put(4097, at: 240, count: 8)
    file.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }
    put(4096, at: 232 + 16, count: 8)
    put(2049, at: 232 + 32, count: 8)
    file.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }
    put(0, at: 232 + 32, count: 8)
    file.withUnsafeBytes {
      XCTAssertNotNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }
    put(4096, at: 240, count: 8)
    put(12_000, at: 232 + 16, count: 8)
    file.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }
  }
}
