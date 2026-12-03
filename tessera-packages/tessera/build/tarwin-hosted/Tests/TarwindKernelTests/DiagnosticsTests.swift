import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class DiagnosticsTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private func boot() throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: directory.appendingPathComponent("disk").path,
      systemImagePath: directory.appendingPathComponent("system").path,
      panicRecordPath: "panic", taskExecutablePath: "task"), host: RecordingHost())
  }

  private func call(_ kernel: Tarwind, _ process: TarwindProcessID,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallResult {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 8 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5], words[6], words[7]))
    guard case .completed(let result) = kernel.gate.call(process: process, registers: &registers)
    else { XCTFail("call unexpectedly blocked"); return CallResult(status: .max) }
    return result
  }

  func testRandomFillProducesDistinctBytes() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "random-fill")
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    XCTAssertEqual(call(kernel, process, TarwinCall.randomFill, [buffer.address, 256]).status, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.randomFill, [buffer.address + 256, 256]).status, 0)
    var zeroes = 0
    var identical = true
    buffer.withUnsafeMutableBytes { bytes in
      for i in 0..<256 {
        if bytes[i] == 0 { zeroes += 1 }
        if bytes[i] != bytes[256 + i] { identical = false }
      }
    }
    XCTAssertFalse(identical, "two fills must differ")
    XCTAssertLessThan(zeroes, 32, "CSPRNG output is not zero-dominated")
    // Out-of-range targets are invalid; zero count is a no-op success.
    XCTAssertEqual(call(kernel, process, TarwinCall.randomFill, [16, 64]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.randomFill, [buffer.address, 0]).status, 0)
  }

  func testSystemInfoMachineAndBackendTopics() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "system-info")
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    // Machine: 64 bytes, version 1.
    let machine = call(kernel, process, TarwinCall.systemInfo, [1, 1, buffer.address, 64])
    XCTAssertEqual(machine.status, 0)
    XCTAssertEqual(machine.first, 64)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self), 16384, "page size")
      XCTAssertGreaterThan(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self), 0, "cpu count")
      XCTAssertGreaterThan(bytes.loadUnaligned(fromByteOffset: 16, as: UInt64.self), 0, "memory")
    }
    // Backend: Linux kind 0, KERNEL_RIGHTS capability bit set.
    XCTAssertEqual(call(kernel, process, TarwinCall.systemInfo, [2, 1, buffer.address, 32]).status, 0)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self), 0, "Linux backend")
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 16, as: UInt64.self) & 1, 1)
    }
    // Limits: spec-mandated handle ceiling.
    XCTAssertEqual(call(kernel, process, TarwinCall.systemInfo, [4, 1, buffer.address, 96]).status, 0)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self), 65536)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 68, as: UInt32.self), 4096)
    }
    // Session: process identity is the caller's own object koid.
    XCTAssertEqual(call(kernel, process, TarwinCall.systemInfo, [5, 1, buffer.address, 32]).status, 0)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertNotEqual(bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self), 0, "processId")
    }
    // Validation: bad topic/version, short buffer reports the required size.
    XCTAssertEqual(call(kernel, process, TarwinCall.systemInfo, [6, 1, buffer.address, 32]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.systemInfo, [1, 2, buffer.address, 64]).code, 1)
    let short = call(kernel, process, TarwinCall.systemInfo, [1, 1, buffer.address, 8])
    XCTAssertEqual(short.code, 7)
    XCTAssertEqual(short.detail, 64)
  }

  func testLogWriteAppendsValidatedRecords() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "log-write")
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    buffer.withUnsafeMutableBytes { bytes in
      for (i, byte) in "sys".utf8.enumerated() { bytes[i] = byte }
    }
    let subsystem = buffer.address
    let message = buffer.address + 64
    buffer.withUnsafeMutableBytes { bytes in
      for (i, byte) in "hello".utf8.enumerated() { bytes[64 + i] = byte }
    }
    // level, subsys ptr/len, category ptr/len, message ptr/len.
    XCTAssertEqual(call(kernel, process, TarwinCall.logWrite,
      [2, subsystem, 3, 0, 0, message, 5]).status, 0)
    XCTAssertEqual(kernel.state.lock.withLock { kernel.state.logRing.count }, 1)
    // Bad level and oversized pieces are invalid.
    XCTAssertEqual(call(kernel, process, TarwinCall.logWrite, [7, subsystem, 3, 0, 0, message, 5]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.logWrite, [2, subsystem, 65, 0, 0, message, 5]).code, 1)
    XCTAssertEqual(kernel.state.lock.withLock { kernel.state.logRing.count }, 1)
  }
}
