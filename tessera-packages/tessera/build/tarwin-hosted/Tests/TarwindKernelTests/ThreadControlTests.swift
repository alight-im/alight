import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class ThreadControlTests: XCTestCase {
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

  private func call(_ kernel: Tarwind, _ process: TarwindProcessID, _ thread: UInt64 = 0,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallResult {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]), threadID: thread)
    guard case .completed(let result) = kernel.gate.call(process: process, registers: &registers)
    else { XCTFail("call unexpectedly blocked"); return CallResult(status: .max) }
    return result
  }

  private func outcome(_ kernel: Tarwind, _ process: TarwindProcessID, _ thread: UInt64 = 0,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallOutcome {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]), threadID: thread)
    return kernel.gate.call(process: process, registers: &registers)
  }

  func testYieldSucceeds() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "thread-yield")
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadYield, []).code, 0)
  }

  func testTlsBaseRoundTripsPerThread() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "thread-tls")
    // Zero before any install, per thread identity.
    XCTAssertEqual(call(kernel, process, 7, TarwinCall.threadTlsBase, []).first, 0)
    XCTAssertEqual(call(kernel, process, 8, TarwinCall.threadTlsBase, []).first, 0)
    XCTAssertEqual(call(kernel, process, 7, TarwinCall.threadSetTlsBase, [0xfeedbeef]).code, 0)
    XCTAssertEqual(call(kernel, process, 7, TarwinCall.threadTlsBase, []).first, 0xfeedbeef)
    // Other threads are unaffected; the value is raw, never validated.
    XCTAssertEqual(call(kernel, process, 8, TarwinCall.threadTlsBase, []).first, 0)
    XCTAssertEqual(call(kernel, process, 8, TarwinCall.threadSetTlsBase, [1]).code, 0)
    XCTAssertEqual(call(kernel, process, 7, TarwinCall.threadTlsBase, []).first, 0xfeedbeef)
    XCTAssertEqual(call(kernel, process, 8, TarwinCall.threadTlsBase, []).first, 1)
  }

  func testSleepExpiredDeadlineCompletesImmediately() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "thread-sleeppast")
    // A deadline in the past is an already-arrived wake: success, no block.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSleep, [1]).code, 0)
  }

  func testSleepBlocksAndDeadlineCompletesOk() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "thread-sleep")
    let now = kernel.state.lock.withLock { kernel.state.now().monotonic }
    let deadline = now + 30_000_000
    // A future deadline parks the caller as a continuation.
    guard case .blocked(let continuation) = outcome(kernel, process, 9, TarwinCall.threadSleep, [deadline])
    else { return XCTFail("future sleep must block") }
    // The kernel worker services the timer; the completion is success, not
    // the Timeout error a wait would produce.
    let limit = Date().addingTimeInterval(5)
    var completed: CallResult?
    while Date() < limit {
      completed = kernel.state.lock.withLock { kernel.state.completions[continuation] }
      if completed != nil { break }
      Thread.sleep(forTimeInterval: 0.01)
    }
    XCTAssertEqual(completed?.status, 0, "sleep deadline completion must be Ok")
  }

}
