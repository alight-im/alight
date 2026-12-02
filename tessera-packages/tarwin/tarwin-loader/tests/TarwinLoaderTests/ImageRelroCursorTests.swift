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
    func makeFile() -> [UInt8] {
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
      // Nonempty RELRO ranges are canonical: ascending and disjoint by image
      // address. These adjacent ranges cross the two loads in order.
      for (header, start, length) in [(176, 4096, 2048), (232, 6144, 4096)] {
        put(0x6474_e552, at: header, count: 4)
        put(UInt64(start), at: header + 8, count: 8)
        put(UInt64(start), at: header + 16, count: 8)
        put(UInt64(length), at: header + 32, count: 8)
        put(UInt64(length), at: header + 40, count: 8)
      }
      return file
    }
    func put(_ value: UInt64, in file: inout [UInt8], at: Int, count: Int) {
      for i in 0..<count { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }

    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<288, loaderRecords: nil)
    try makeFile().withUnsafeBytes { bytes in
      var cursor = try XCTUnwrap(ImageRelroCursor(image, file: bytes, addressLimit: 16_384))
      let first = try XCTUnwrap(cursor.next())
      XCTAssertEqual(first.address, 4096)
      XCTAssertEqual(first.memoryBytes, 2048)
      XCTAssertEqual(first.fileOffset, 4096)
      XCTAssertEqual(first.fileBytes, 2048)
      let second = try XCTUnwrap(cursor.next())
      XCTAssertEqual(second.address, 6144)
      XCTAssertEqual(second.memoryBytes, 4096)
      XCTAssertEqual(second.fileOffset, 6144)
      XCTAssertEqual(second.fileBytes, 4096)
      XCTAssertNil(cursor.next())
    }

    // The same two geometrically valid ranges in descending order are not
    // canonical Tessera-profile input; the loader rejects rather than sorting
    // or quadratically tolerating adversarial header order.
    var unordered = makeFile()
    put(6144, in: &unordered, at: 176 + 8, count: 8)
    put(6144, in: &unordered, at: 176 + 16, count: 8)
    put(4096, in: &unordered, at: 176 + 32, count: 8)
    put(4096, in: &unordered, at: 176 + 40, count: 8)
    put(4096, in: &unordered, at: 232 + 8, count: 8)
    put(4096, in: &unordered, at: 232 + 16, count: 8)
    put(2048, in: &unordered, at: 232 + 32, count: 8)
    put(2048, in: &unordered, at: 232 + 40, count: 8)
    unordered.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }

    var overlapping = makeFile()
    put(6143, in: &overlapping, at: 232 + 8, count: 8)
    put(6143, in: &overlapping, at: 232 + 16, count: 8)
    overlapping.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }

    var mismatchedFile = makeFile()
    put(4097, in: &mismatchedFile, at: 232 + 8, count: 8)
    mismatchedFile.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }

    var oversizedFilePrefix = makeFile()
    put(4097, in: &oversizedFilePrefix, at: 232 + 32, count: 8)
    oversizedFilePrefix.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }

    var emptyRange = makeFile()
    put(0, in: &emptyRange, at: 232 + 32, count: 8)
    put(0, in: &emptyRange, at: 232 + 40, count: 8)
    emptyRange.withUnsafeBytes {
      XCTAssertNotNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }

    var uncovered = makeFile()
    put(12_000, in: &uncovered, at: 232 + 8, count: 8)
    put(12_000, in: &uncovered, at: 232 + 16, count: 8)
    uncovered.withUnsafeBytes {
      XCTAssertNil(ImageRelroCursor(image, file: $0, addressLimit: 16_384))
    }
  }
}
