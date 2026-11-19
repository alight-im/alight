import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class WaitAsyncTests: XCTestCase {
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

  private func drain(_ kernel: Tarwind, _ process: TarwindProcessID,
    _ port: UInt64, _ output: UInt64, _ capacity: UInt64 = 8) -> UInt64 {
    call(kernel, process, TarwinCall.portWait, [port, output, capacity, 0]).first
  }

  /// SIGNALED is bit 0 of the user-writable signal mask in every Tessera
  /// object; bit 1 is a user bit events carry.
  private func makeEvent(_ kernel: Tarwind, _ process: TarwindProcessID) -> UInt64 {
    let created = call(kernel, process, TarwinCall.eventCreate, [0])
    XCTAssertEqual(created.status, 0)
    return created.first
  }

  func testOnceDeliversSignalCompletionAndDisarms() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "waitasync-once")
    let event = makeEvent(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    // handle, signals, options(once=0), port, key
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 0, port, 51]).status, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 512
    XCTAssertEqual(drain(kernel, process, port, output), 0, "no completion before the signal")
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    XCTAssertEqual(drain(kernel, process, port, output), 1)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 512, as: UInt64.self), 51)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 512 + 24, as: UInt32.self), 1, "kind Signal")
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 512 + 32, as: UInt64.self), 0x1000000)
    }
    // Once disarms: a second assert delivers nothing.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0, 0x1000000]).status, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    XCTAssertEqual(drain(kernel, process, port, output), 0)
  }

  func testRepeatRearmsUntilCancelled() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "waitasync-repeat")
    let event = makeEvent(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 1, port, 52]).status, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 512
    // Two assert/clear cycles produce two deliveries. Clear before draining:
    // a still-asserted level re-fires on every consumption, by design.
    for _ in 0..<2 {
      XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0, 0x1000000]).status, 0)
      XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
      XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0, 0x1000000]).status, 0)
      XCTAssertEqual(drain(kernel, process, port, output), 1)
    }
    // portCancel withdraws the waiter synchronously and completes the
    // reserved operation with Cancelled. Drain it, then nothing more arrives.
    XCTAssertEqual(call(kernel, process, TarwinCall.portCancel, [port, 52]).status, 0)
    _ = drain(kernel, process, port, output)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    XCTAssertEqual(drain(kernel, process, port, output), 0, "cancelled repeat waiter must not fire")
  }

  func testEdgeReportsOnlyTransitions() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "waitasync-edge")
    let event = makeEvent(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 2, port, 53]).status, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 512
    // Repeatedly setting an already-set bit is not a transition.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    let first = drain(kernel, process, port, output)
    XCTAssertEqual(first, 1, "the 0→1 transition fires")
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    XCTAssertEqual(drain(kernel, process, port, output), 0, "re-asserting a set bit is no transition")
    // Clearing then asserting is a fresh transition.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0, 0x1000000]).status, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    XCTAssertEqual(drain(kernel, process, port, output), 1)
  }

  func testValidationAndAlreadyAssertedSignals() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "waitasync-validation")
    let event = makeEvent(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    // Zero mask and unknown mode are invalid; bad handle and wrong-type port fail.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0, 0, port, 1]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 7, port, 1]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [9999, 0x1000000, 0, port, 1]).code, 2)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 0, event, 1]).code, 3)
    // An already-asserted signal completes immediately at arm time.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 0, port, 54]).status, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    XCTAssertEqual(drain(kernel, process, port, buffer.address + 512), 1)
  }

  func testSourceDestructionCancelsWaiter() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "waitasync-destroy")
    let event = makeEvent(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 1, port, 55]).status, 0)
    // Closing the last handle destroys the event; the armed waiter completes
    // with Cancelled rather than leaking.
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [event]).status, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 512
    XCTAssertEqual(drain(kernel, process, port, output), 1)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 512 + 8, as: UInt32.self), 26)
    }
  }

  func testDestinationPortDestructionDisarmsWaiter() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "waitasync-portclose")
    let event = makeEvent(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.objectWaitAsync, [event, 0x1000000, 1, port, 56]).status, 0)
    // Destroying the destination port disarms the waiter instead of leaking
    // the observer slot behind a dead port.
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [port]).status, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSignal, [event, 0x1000000, 0]).status, 0)
    let disarmed = kernel.state.lock.withLock {
      kernel.state.signalRegistry.pointee.count
    }
    XCTAssertEqual(disarmed, 0, "waiter must be withdrawn when its destination port dies")
  }
}
