import XCTest

@testable import TarwinLoader

final class TLSTemplateTests: XCTestCase {
  func testTemplateInitializationAndMalformedHeaders() throws {
    var file = [UInt8](repeating: 0, count: 320)
    func put(_ value: UInt64, at: Int, count: Int) {
      for byte in 0..<count {
        file[at + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
      }
    }
    let header = 120
    // Header zero is a PT_LOAD whose file and image displacement both place
    // the template initializer at file offset 208.
    put(1, at: 64, count: 4)
    put(6, at: 68, count: 4)
    put(64, at: 72, count: 8)
    put(0x1000, at: 80, count: 8)
    put(192, at: 96, count: 8)
    put(192, at: 104, count: 8)
    put(4096, at: 112, count: 8)
    put(7, at: header, count: 4)
    put(208, at: header + 8, count: 8)
    put(0x1090, at: header + 16, count: 8)
    put(4, at: header + 32, count: 8)
    put(8, at: header + 40, count: 8)
    put(16, at: header + 48, count: 8)
    file[208..<212] = [1, 2, 3, 4]
    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<232, loaderRecords: nil)
    func inspect() -> ImageTLS? {
      file.withUnsafeBytes { inspectImageTLS(image, file: $0) }
    }
    guard case .template(let template) = try XCTUnwrap(inspect()) else {
      return XCTFail("expected TLS template")
    }
    XCTAssertEqual(template.fileRange, 208..<212)
    XCTAssertEqual(template.imageAddress, 0x1090)
    XCTAssertEqual(template.memoryBytes, 8)
    XCTAssertEqual(template.alignment, 16)
    var shared = [UInt8](arrayLiteral: 1, 2, 3, 4, 5, 6, 7, 8)
    let original = shared
    XCTAssertFalse(shared.withUnsafeMutableBytes { buffer in
      initializeTLSBlock(
        template, initializer: .init(rebasing: buffer[..<4]), memory: buffer)
    })
    XCTAssertEqual(shared, original)
    let relocated = [UInt8](arrayLiteral: 5, 6, 7, 8)
    var memory = [UInt8](repeating: 0xa5, count: 12)
    XCTAssertTrue(relocated.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes { initializeTLSBlock(template, initializer: bytes, memory: $0) }
    })
    XCTAssertEqual(memory, [5, 6, 7, 8, 0, 0, 0, 0, 0xa5, 0xa5, 0xa5, 0xa5])
    var small = [UInt8](repeating: 0xa5, count: 7)
    XCTAssertFalse(relocated.withUnsafeBytes { bytes in
      small.withUnsafeMutableBytes { initializeTLSBlock(template, initializer: bytes, memory: $0) }
    })
    XCTAssertEqual(small, [UInt8](repeating: 0xa5, count: 7))
    XCTAssertFalse(relocated.withUnsafeBytes { bytes in
      memory.withUnsafeMutableBytes {
        initializeTLSBlock(template, initializer: .init(rebasing: bytes[..<3]), memory: $0)
      }
    })
    XCTAssertEqual(memory, [5, 6, 7, 8, 0, 0, 0, 0, 0xa5, 0xa5, 0xa5, 0xa5])

    put(0, at: header + 32, count: 8)
    guard case .template(let zeroTemplate) = try XCTUnwrap(inspect()) else {
      return XCTFail("expected zero-initialized TLS template")
    }
    XCTAssertTrue(memory.withUnsafeMutableBytes {
      initializeTLSBlock(zeroTemplate, initializer: .init(start: nil, count: 0), memory: $0)
    })
    XCTAssertEqual(memory, [0, 0, 0, 0, 0, 0, 0, 0, 0xa5, 0xa5, 0xa5, 0xa5])
    put(4, at: header + 32, count: 8)
    file[176..<232] = file[120..<176]
    XCTAssertNil(inspect(), "duplicate TLS headers")
    file[176..<232] = [UInt8](repeating: 0, count: 56)[...]
    put(0, at: header + 48, count: 8)
    guard case .template(let unaligned) = try XCTUnwrap(inspect()) else {
      return XCTFail("expected unaligned TLS template")
    }
    XCTAssertEqual(unaligned.alignment, 1)
    put(3, at: header + 48, count: 8)
    XCTAssertNil(inspect(), "invalid block alignment")
    put(16, at: header + 48, count: 8)
    put(209, at: header + 8, count: 8)
    XCTAssertNil(inspect(), "incongruent TLS offsets")
    put(208, at: header + 8, count: 8)
    put(3, at: header + 40, count: 8)
    XCTAssertNil(inspect(), "initializer exceeds memory size")
    put(0, at: header, count: 4)
    guard case .absent = try XCTUnwrap(inspect()) else {
      return XCTFail("expected absent TLS template")
    }
  }
}
