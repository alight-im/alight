import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class SyncWaitTests: XCTestCase {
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
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]))
    guard case .completed(let result) = kernel.gate.call(process: process, registers: &registers)
    else { XCTFail("call unexpectedly blocked"); return CallResult(status: .max) }
    return result
  }

  private func outcome(_ kernel: Tarwind, _ process: TarwindProcessID,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallOutcome {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]))
    return kernel.gate.call(process: process, registers: &registers)
  }

  private let page: UInt64 = 16384

  /// A memory object mapped read-write into the process's user space with
  /// the first 8 bytes of content set. Returns (memory handle, mapped base).
  private func mappedWord(_ kernel: Tarwind, _ process: TarwindProcessID,
    value: UInt64 = 0, offsetInPage: UInt64 = 0) throws -> (UInt64, UInt64) {
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertNotEqual(memory, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    buffer.withUnsafeMutableBytes { bytes in
      for i in 0..<8 { bytes[i] = UInt8((value >> UInt64(i * 8)) & 0xff) }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, offsetInPage, buffer.address, 8]).code, 0)
    let mapped = call(kernel, process, TarwinCall.memoryMap,
      [memory, 0, page, 3, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.code, 0)
    XCTAssertNotEqual(mapped.first, 0)
    return (memory, mapped.first + offsetInPage)
  }

  func testWaitMismatchIsBadState() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "sync-mismatch")
    let (_, address) = try mappedWord(kernel, process, value: 7)
    // The backing holds 7; expecting anything else is BadState, never a block.
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait32, [address, 3, .max]).code, 23)
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait64, [address, 3, .max]).code, 23)
  }

  func testWaitValidation() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "sync-validation")
    let (_, address) = try mappedWord(kernel, process)
    // Misaligned for the width.
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait32, [address + 1, 0, .max]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait64, [address + 4, 0, .max]).code, 1)
    // Zero address and unmapped space fault before any queue is consulted.
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait32, [0, 0, .max]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait32, [UInt64(1) << 40, 0, .max]).code, 1)
    // A 32-bit expected value must fit 32 bits.
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait32, [address, UInt64(1) << 32, .max]).code, 1)
  }

  func testExpiredDeadlineIsImmediateTimeout() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "sync-timeout")
    let (_, address) = try mappedWord(kernel, process, value: 0)
    // Matching value, deadline already in the past: never blocks.
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait32, [address, 0, 1]).code, 25)
  }

  func testBlockThenWakeConnectsOnBackingKey() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "sync-wake")
    let (_, address) = try mappedWord(kernel, process, value: 0)
    // A matching wait with no deadline blocks; the split-wait design returns
    // the continuation instead of parking the harness caller.
    guard case .blocked = outcome(kernel, process, TarwinCall.syncWait32, [address, 0, .max])
    else { return XCTFail("matching wait must block") }
    // Wake resolves the same backing key exactly once: one waiter woken.
    let woken = call(kernel, process, TarwinCall.syncWake, [address, 1])
    XCTAssertEqual(woken.code, 0)
    XCTAssertEqual(woken.first, 1)
    // Nobody left: a second wake finds no waiters.
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWake, [address, 1]).first, 0)
  }

  func testWakeAcrossMappingsOfOneObject() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "sync-crossmap")
    let (memory, address) = try mappedWord(kernel, process, value: 0)
    // Map the same object a second time: the waiter sleeps on the first
    // mapping's address, the wake lands through the second mapping's.
    let second = call(kernel, process, TarwinCall.memoryMap,
      [memory, 0, page, 3, 0, UInt64(2) << 43])
    XCTAssertEqual(second.code, 0)
    guard case .blocked = outcome(kernel, process, TarwinCall.syncWait32, [address, 0, .max])
    else { return XCTFail("matching wait must block") }
    let woken = call(kernel, process, TarwinCall.syncWake, [second.first, 1])
    XCTAssertEqual(woken.first, 1, "same backing object must key both mappings identically")
  }

  func testRequeueMovesWaitersToTarget() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "sync-requeue")
    let (_, source) = try mappedWord(kernel, process, value: 0)
    let (_, target) = try mappedWord(kernel, process, value: 0)
    guard case .blocked = outcome(kernel, process, TarwinCall.syncWait32, [source, 0, .max])
    else { return XCTFail("matching wait must block") }
    // Wake zero, move one: the waiter now sleeps on the target key.
    let moved = call(kernel, process, TarwinCall.syncRequeue, [source, 0, target, 1])
    XCTAssertEqual(moved.code, 0)
    XCTAssertEqual(moved.first, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWake, [source, 1]).first, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWake, [target, 1]).first, 1)
  }

  func testWait64MatchesWideWords() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "sync-wide")
    let wide: UInt64 = 0xfedc_ba98_7654_3210
    let (_, address) = try mappedWord(kernel, process, value: wide)
    // Mismatched high bits are visible through the full 64-bit compare.
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWait64, [address, wide &+ 1, .max]).code, 23)
    // An exact match blocks exactly like the 32-bit path.
    guard case .blocked = outcome(kernel, process, TarwinCall.syncWait64, [address, wide, .max])
    else { return XCTFail("matching wait must block") }
    XCTAssertEqual(call(kernel, process, TarwinCall.syncWake, [address, 1]).first, 1)
  }
}
