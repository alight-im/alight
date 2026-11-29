import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class MemoryObjectTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private var diskPath: String { directory.appendingPathComponent("disk").path }

  private func boot() throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: diskPath,
      systemImagePath: directory.appendingPathComponent("system").path,
      panicRecordPath: "panic", taskExecutablePath: "task"), host: RecordingHost())
  }

  private func call(_ kernel: Tarwind, _ process: TarwindProcessID,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallResult {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]))
    guard case .completed(let result) = kernel.gate.call(process: process, registers: &registers)
    else { XCTFail("call unexpectedly blocked"); return CallResult(status: .max) }
    return result
  }

  private let page: UInt64 = 16384

  func testCreateValidatesWireShape() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-wire")
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [0, 0]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [4096, 0]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [page, 0x20]).code, 1)
    // Every non-contiguous option bit is valid; contiguous backing is honest
    // OutOfMemory in the hosted harness, which wires no contiguous reserve.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [page, 0x1d]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [page, 0x2]).code, 30)
    let created = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(created.code, 0)
    XCTAssertNotEqual(created.first, 0)
  }

  func testCreateBeyondObjectCapacityFails() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-capacity")
    let oversize = page * 1025
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [oversize, 0]).code, 30)
  }

  func testWriteThenReadRoundTrips() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-roundtrip")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertNotEqual(memory, 0)
    let source = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let target = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    source.withUnsafeMutableBytes { bytes in
      for i in 0..<4096 { bytes[i] = UInt8(i % 251) }
    }
    target.withUnsafeMutableBytes { bytes in
      for i in 0..<4096 { bytes[i] = 0 }
    }
    // Byte-granular: an unaligned offset inside the object is valid.
    let written = call(kernel, process, TarwinCall.memoryWrite,
      [memory, 137, source.address, 4096])
    XCTAssertEqual(written.code, 0)
    let read = call(kernel, process, TarwinCall.memoryRead,
      [memory, 137, target.address, 4096])
    XCTAssertEqual(read.code, 0)
    target.withUnsafeMutableBytes { bytes in
      for i in 0..<4096 { XCTAssertEqual(bytes[i], UInt8(i % 251), "byte \(i)") }
    }
    // Untouched object bytes are zero.
    let zero = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    zero.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0xff } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, 0, zero.address, 64]).code, 0)
    zero.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0) }
    }
  }

  func testReadWriteRangesAndRights() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-range")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    // Beyond the object end is OutOfRange; exactly at the end is valid.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page - 4095, buffer.address, 4096]).code, 6)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page - 4096, buffer.address, 4096]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [memory, page, buffer.address, 1]).code, 6)
    // Zero-length copies at the boundary succeed without touching memory.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, page, buffer.address, 0]).code, 0)
    // A port handle is the wrong type.
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [port, 0, buffer.address, 1]).code, 3)
    // A closed handle dies.
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [memory]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, 0, buffer.address, 1]).code, 2)
  }

  func testResizeGrowsAndShrinks() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-resize")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 1]).first
    XCTAssertNotEqual(memory, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    buffer.withUnsafeMutableBytes { bytes in for i in 0..<4096 { bytes[i] = 0xAB } }
    // Growth makes the new range writable; shrinking discards it.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [memory, page * 2]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page, buffer.address, 4096]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [memory, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page, buffer.address, 4096]).code, 6)
    // Unaligned resize is a wire-shape failure.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [memory, 4096]).code, 1)
    // A non-resizable object refuses resize.
    let fixed = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [fixed, page * 2]).code, 1)
  }

  func testSharedSliceSeesParentWritesBothWays() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-shared")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page * 2, 0]).first
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, page, page, 0]).first
    XCTAssertNotEqual(slice, 0)
    let write = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    let read = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x11 } }
    // Parent write at the window base is visible through the slice at offset 0.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [parent, page, write.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x11) }
    }
    // Slice writes reach the parent object.
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x22 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [slice, 0, write.address, 64]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [parent, page, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x22) }
    }
    // The slice range is exactly its window.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, page, read.address, 1]).code, 6)
  }

  func testCopyOnWriteSliceDivergesFromParent() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-cow")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page * 2, 0]).first
    let write = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    let read = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x33 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [parent, page, write.address, 64]).code, 0)
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, page, page, 1]).first
    XCTAssertNotEqual(slice, 0)
    // Pre-slice content is visible through the copy-on-write slice.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x33) }
    }
    // Writes through the slice are private: the parent keeps its bytes.
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x44 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [slice, 0, write.address, 64]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [parent, page, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x33) }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x44) }
    }
  }

  func testSharedSliceOutlivesParentHandle() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-lifetime")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 0]).first
    let write = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 32))
    let read = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 32))
    write.withUnsafeMutableBytes { bytes in for i in 0..<32 { bytes[i] = 0x55 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [parent, 0, write.address, 32]).code, 0)
    // Closing the parent handle must not destroy the backing the slice shares.
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [parent]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 32]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<32 { XCTAssertEqual(bytes[i], 0x55) }
    }
    // Closing the slice then destroys the backing for real; reuse is dead.
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [slice]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 32]).code, 2)
  }

  func testSliceIsNeverResizable() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-slice-resize")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 1]).first
    // Even at window offset zero a slice is a window, not the object: resize
    // through it must not reach the parent's storage.
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 0]).first
    XCTAssertNotEqual(slice, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [slice, page * 2]).code, 1)
    // The parent itself remains resizable.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [parent, page * 2]).code, 0)
  }

  func testSliceOutOfRangeParent() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-slice-range")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 0, 0, 0]).code, 6)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, page, page, 0]).code, 6)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 0, page * 2, 0]).code, 6)
    // Unaligned slice geometry is a wire-shape failure.
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 1, page, 0]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 2]).code, 1)
  }
}
