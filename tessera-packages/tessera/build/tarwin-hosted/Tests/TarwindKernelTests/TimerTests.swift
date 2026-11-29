import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class TimerTests: XCTestCase {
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

  /// Eight argument words: timerSetPeriodic carries a7.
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

  private func now(_ kernel: Tarwind) -> UInt64 {
    kernel.state.lock.withLock { kernel.state.now().monotonic }
  }

  /// Poll a condition on the live kernel worker for up to five seconds.
  private func eventually(_ body: () -> Bool) -> Bool {
    let limit = Date().addingTimeInterval(5)
    while Date() < limit {
      if body() { return true }
      Thread.sleep(forTimeInterval: 0.01)
    }
    return false
  }

  func testCreateValidatesClockAndMintsHandle() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "timer-create")
    for clock: UInt64 in [0, 1] {
      let created = call(kernel, process, TarwinCall.timerCreate, [clock])
      XCTAssertEqual(created.status, 0)
      XCTAssertNotEqual(created.first, 0)
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.timerCreate, [2]).code, 1)
  }

  func testCancelReportsArmedStateAndRejectsWrongType() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "timer-cancel")
    let timer = call(kernel, process, TarwinCall.timerCreate, [0]).first
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    XCTAssertNotEqual(timer, 0)
    XCTAssertNotEqual(port, 0)
    // Idle: success, was_armed = 0.
    let idle = call(kernel, process, TarwinCall.timerCancel, [timer])
    XCTAssertEqual(idle.status, 0)
    XCTAssertEqual(idle.first, 0)
    // Armed: cancellation reports was_armed = 1.
    let deadline = now(kernel) + 120_000_000
    XCTAssertEqual(call(kernel, process, TarwinCall.timerSet, [timer, deadline, 0, 0, port, 41]).status, 0)
    let armed = call(kernel, process, TarwinCall.timerCancel, [timer])
    XCTAssertEqual(armed.status, 0)
    XCTAssertEqual(armed.first, 1)
    // A port handle is the wrong type.
    XCTAssertEqual(call(kernel, process, TarwinCall.timerCancel, [port]).code, 3)
    // Cancellation completes the reserved in-port operation with the
    // Cancelled error: the operation lifecycle must close exactly once.
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 512
    XCTAssertTrue(eventually {
      self.call(kernel, process, TarwinCall.portWait, [port, output, 1, 0]).first == 1
    }, "cancellation must complete the reserved port operation")
    buffer.withUnsafeMutableBytes { bytes in
      let error = bytes.loadUnaligned(fromByteOffset: 512 + 8, as: UInt32.self)
      let key = bytes.loadUnaligned(fromByteOffset: 512, as: UInt64.self)
      XCTAssertEqual(error, 26, "cancelled timer operation completes with Cancelled")
      XCTAssertEqual(key, 41)
    }
  }

  func testOneShotFiresTimerCompletionIntoDestinationPort() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "timer-oneshot")
    let timer = call(kernel, process, TarwinCall.timerCreate, [0]).first
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let deadline = now(kernel) + 30_000_000
    XCTAssertEqual(call(kernel, process, TarwinCall.timerSet, [timer, deadline, 0, 0, port, 77]).status, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 512
    XCTAssertTrue(eventually {
      self.call(kernel, process, TarwinCall.portWait, [port, output, 1, 0]).first == 1
    }, "one-shot timer must complete into the destination port")
    buffer.withUnsafeMutableBytes { bytes in
      let key = bytes.loadUnaligned(fromByteOffset: 512, as: UInt64.self)
      let kind = bytes.loadUnaligned(fromByteOffset: 512 + 24, as: UInt32.self)
      let result0 = bytes.loadUnaligned(fromByteOffset: 512 + 32, as: UInt64.self)
      XCTAssertEqual(key, 77)
      XCTAssertEqual(kind, 2, "completion kind must be Timer")
      XCTAssertEqual(result0, 1, "one-shot fire carries result0 = 1")
    }
  }

  func testPeriodicFiresRepeatedly() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "timer-periodic")
    let timer = call(kernel, process, TarwinCall.timerCreate, [0]).first
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let first = now(kernel) + 20_000_000
    // [timer, first, period, slack, options, destination, key] — seven words.
    let armed = call(kernel, process, TarwinCall.timerSetPeriodic,
      [timer, first, 20_000_000, 0, 0, port, 88])
    XCTAssertEqual(armed.status, 0)
    // Drain completions until at least two expirations have been observed.
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 512
    var completions = 0
    XCTAssertTrue(eventually {
      completions += Int(self.call(kernel, process, TarwinCall.portWait, [port, output, 8, 0]).first)
      return completions >= 2
    }, "periodic timer must complete repeatedly")
  }

  func testWakeFlagRequiresPowerWakeEntitlement() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "timer-wake")
    let timer = call(kernel, process, TarwinCall.timerCreate, [0]).first
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let deadline = now(kernel) + 120_000_000
    // Wake without tessera.power.wake: notEntitled.
    XCTAssertEqual(call(kernel, process, TarwinCall.timerSet, [timer, deadline, 0, 1, port, 1]).code, 5)
    kernel.state.lock.withLock {
      kernel.state.processes[process]!.hasPowerWakeGrant = true
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.timerSet, [timer, deadline, 0, 1, port, 1]).status, 0)
    // Unknown option bits are invalidArgument regardless of entitlement.
    XCTAssertEqual(call(kernel, process, TarwinCall.timerSet, [timer, deadline, 0, 2, port, 1]).code, 1)
  }
}
