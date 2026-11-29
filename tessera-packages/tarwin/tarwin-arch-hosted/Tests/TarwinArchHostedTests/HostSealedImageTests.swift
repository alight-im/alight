#if os(macOS) && arch(arm64)
import Darwin
import TarwinArchHosted
import XCTest

final class HostSealedImageTests: XCTestCase {
  private var page: UInt64 {
    let value = sysconf(Int32(_SC_PAGESIZE))
    XCTAssertGreaterThan(value, 0)
    return UInt64(value)
  }

  private func allocateInput(_ bytes: [UInt8]) -> UnsafeMutableRawBufferPointer {
    let input = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 16)
    for (index, byte) in bytes.enumerated() { input[index] = byte }
    return input
  }

  func testSealedImageExecutesAndCannotBecomeWritable() throws {
    // mov x0, #42; ret, in aarch64 little-endian instruction bytes.
    let input = allocateInput([0x40, 0x05, 0x80, 0xd2, 0xc0, 0x03, 0x5f, 0xd6])
    defer { input.deallocate() }
    let image = try HostMemory.sealedImage(bytes: page, contents: UnsafeRawBufferPointer(input))
    XCTAssertEqual(image.bytes, page)
    XCTAssertEqual(image.maximumAccess, [.read, .execute])
    XCTAssertThrowsError(try { _ = try image.map() }())

    let mapping = try image.map(access: [.read, .execute])
    typealias EntryPoint = @convention(c) () -> UInt64
    let entry = unsafeBitCast(mapping.address, to: EntryPoint.self)
    XCTAssertEqual(entry(), 42)

    let writable = mach_vm_protect(mach_task_self_, mapping.address, mach_vm_size_t(mapping.bytes), 0,
      VM_PROT_READ | VM_PROT_WRITE)
    XCTAssertNotEqual(writable, KERN_SUCCESS)
    XCTAssertEqual(entry(), 42)
  }

  func testSealedImageZeroFillsDeclaredMemoryAndPagePadding() throws {
    let input = allocateInput([0x5a])
    defer { input.deallocate() }
    let image = try HostMemory.sealedImage(bytes: page + 4, contents: UnsafeRawBufferPointer(input))
    XCTAssertEqual(image.bytes, page * 2)
    let mapping = try image.map(access: [.read, .execute])
    XCTAssertEqual(mapping.buffer[0], 0x5a)
    XCTAssertEqual(mapping.buffer[1], 0)
    XCTAssertEqual(mapping.buffer[Int(page)], 0)
    XCTAssertEqual(mapping.buffer[Int(page) + 4], 0)
  }

  func testSealedImageRejectsAnEmptyImage() {
    XCTAssertThrowsError(try {
      _ = try HostMemory.sealedImage(contents: UnsafeRawBufferPointer(start: nil, count: 0))
    }()) { error in
      XCTAssertTrue(error is HostError)
    }
  }

  func testSealedImageRejectsContentsPastTheDeclaredMemory() throws {
    let input = allocateInput([1, 2])
    defer { input.deallocate() }
    XCTAssertThrowsError(try {
      _ = try HostMemory.sealedImage(bytes: 1, contents: UnsafeRawBufferPointer(input))
    }())
  }
}
#endif
