import XCTest

@testable import TarwinLoader

final class ImageInstallationTests: XCTestCase {
  func testInstallsFileBytesAndZeroesBSSAndHolesAtomically() {
    var file = [UInt8](repeating: 0, count: 0x3000)
    func put(_ value: UInt64, at offset: Int, count: Int) {
      for byte in 0..<count {
        file[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
      }
    }
    put(UInt64(ElfMachine.x64), at: 18, count: 2)
    func segment(_ at: Int, flags: UInt64, offset: UInt64, address: UInt64,
      fileSize: UInt64, memorySize: UInt64
    ) {
      put(1, at: at, count: 4)
      put(flags, at: at + 4, count: 4)
      put(offset, at: at + 8, count: 8)
      put(address, at: at + 16, count: 8)
      put(fileSize, at: at + 32, count: 8)
      put(memorySize, at: at + 40, count: 8)
      put(0x1000, at: at + 48, count: 8)
    }
    segment(64, flags: 5, offset: 0x1000, address: 0, fileSize: 5, memorySize: 0x1000)
    segment(120, flags: 6, offset: 0x2000, address: 0x2000, fileSize: 3, memorySize: 0x1000)
    file[0x1000..<0x1005] = [1, 2, 3, 4, 5]
    file[0x2000..<0x2003] = [6, 7, 8]
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<176,
      loaderRecords: nil)
    var shared = file + [UInt8](repeating: 0xa5, count: 0x4000)
    let original = shared
    XCTAssertFalse(shared.withUnsafeMutableBytes { bytes in
      installImageSegments(
        image, file: UnsafeRawBufferPointer(rebasing: bytes[..<0x3000]),
        memory: .init(rebasing: bytes[0x1000..<0x5000]))
    })
    XCTAssertEqual(shared, original)
    var memory = [UInt8](repeating: 0xa5, count: 0x4000)
    func validate() -> Bool {
      file.withUnsafeBytes { bytes in
        memory.withUnsafeMutableBytes { validateImageSegmentInstallation(image, file: bytes, memory: $0) }
      }
    }
    func install() -> Bool {
      file.withUnsafeBytes { bytes in
        memory.withUnsafeMutableBytes { installImageSegments(image, file: bytes, memory: $0) }
      }
    }
    XCTAssertTrue(validate())
    XCTAssertTrue(install())
    var expected = [UInt8](repeating: 0, count: memory.count)
    expected[0..<5] = [1, 2, 3, 4, 5]
    expected[0x2000..<0x2003] = [6, 7, 8]
    XCTAssertEqual(memory, expected)

    memory = [UInt8](repeating: 0xa5, count: memory.count)
    let before = memory
    put(0x3000, at: 120 + 8, count: 8)
    XCTAssertFalse(validate())
    XCTAssertFalse(install(), "late file extent exceeds the source")
    XCTAssertEqual(memory, before)
    put(0x2000, at: 120 + 8, count: 8)
    put(0x2001, at: 120 + 40, count: 8)
    XCTAssertFalse(validate())
    XCTAssertFalse(install(), "late memory extent exceeds the reservation")
    XCTAssertEqual(memory, before)
    put(0x1000, at: 120 + 40, count: 8)
    put(7, at: 120 + 4, count: 4)
    XCTAssertFalse(validate())
    XCTAssertFalse(install(), "writable executable loads are refused")
    XCTAssertEqual(memory, before)
    put(6, at: 120 + 4, count: 4)
    put(0, at: 120 + 32, count: 8)
    XCTAssertTrue(validate())
    XCTAssertTrue(install(), "a BSS-only load is zero-filled")
    expected[0x2000..<0x2003] = [0, 0, 0]
    XCTAssertEqual(memory, expected)
  }
}
