import TarwinABI
import TarwinSyscall
import XCTest

private struct Report: Equatable {
  var exit: Bool
  var number: UInt64
  var words: [UInt64]
  var status: UInt64 = 0
  var first: UInt64 = 0
}

private struct Recorder: CallObserver {
  var reports: [Report] = []
  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    reports.append(Report(exit: false, number: number, words: Array(words)))
  }
  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    reports.append(
      Report(
        exit: true, number: number, words: Array(words), status: result.status,
        first: result.first))
  }
}

private struct Provider: CallProvider {
  var tailReadable = true
  var invoked = 0
  /// What the observer had been told when the handler ran.

  func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.handleClose: 1
    case TarwinCall.handleCloseMany: 8
    case TarwinCall.processExit, TarwinCall.threadExit: 1
    default: nil
    }
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard tailReadable else { return false }
    for index in destination.indices { destination[index] = address + UInt64(index) }
    return true
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    return CallResult(first: words[0] + 1)
  }
}

/// Sections 27.3 and 28.2: the system-call hook site reports entry and exit
/// with the call number, the arguments and the result.
final class CallObserverTests: XCTestCase {
  private func dispatch(
    isa: CallISA = .x64, savedPC: UInt64 = 0x1002, number: UInt64, registers: CallRegisters,
    provider: inout Provider, observer: inout Recorder
  ) -> DispatchResult {
    var scratch = [UInt64](repeating: 0, count: 8)
    return scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchCall(
        isa: isa, savedPC: savedPC, libraryCode: 0x1000..<0x2000,
        userRange: 0x1_0000..<0x2_0000, number: number, registers: registers, scratch: buffer,
        provider: &provider, observer: &observer)
    }
  }

  func testEntryAndExitCarryNumberArgumentsAndResult() {
    var provider = Provider()
    var observer = Recorder()
    let outcome = dispatch(
      number: TarwinCall.handleClose, registers: CallRegisters(41, 99), provider: &provider,
      observer: &observer)
    guard case .returned(let result) = outcome else { return XCTFail("call did not return") }
    XCTAssertEqual(result.first, 42)
    XCTAssertEqual(
      observer.reports,
      [
        Report(exit: false, number: TarwinCall.handleClose, words: [41]),
        Report(exit: true, number: TarwinCall.handleClose, words: [41], first: 42),
      ])
  }

  func testArgumentsPassedInTheTailAreReportedInLogicalOrder() {
    var provider = Provider()
    var observer = Recorder()
    _ = dispatch(
      number: TarwinCall.handleCloseMany, registers: CallRegisters(1, 2, 3, 4, 5, 0x1_0008),
      provider: &provider, observer: &observer)
    let words: [UInt64] = [1, 2, 3, 4, 5, 0x1_0008, 0x1_0009, 0x1_000a]
    XCTAssertEqual(observer.reports.map(\.words), [words, words])
    XCTAssertEqual(observer.reports.map(\.exit), [false, true])
  }

  func testCallsRefusedBeforeAHandlerAreReportedWithTheirStatus() {
    var provider = Provider()
    var observer = Recorder()
    // A number no provider owns: no argument is known.
    guard
      case .returned(let unknown) = dispatch(
        number: TarwinCall.handleDuplicate, registers: CallRegisters(7), provider: &provider,
        observer: &observer)
    else { return XCTFail("refusal did not return") }
    // A tail the kernel cannot read: the register-passed words are known.
    provider.tailReadable = false
    guard
      case .returned(let faulted) = dispatch(
        number: TarwinCall.handleCloseMany, registers: CallRegisters(1, 2, 3, 4, 5, 0x1_0008),
        provider: &provider, observer: &observer)
    else { return XCTFail("refusal did not return") }
    XCTAssertEqual(provider.invoked, 0)
    XCTAssertNotEqual(unknown.status, 0)
    XCTAssertNotEqual(faulted.status, 0)
    XCTAssertEqual(
      observer.reports,
      [
        Report(exit: false, number: TarwinCall.handleDuplicate, words: []),
        Report(
          exit: true, number: TarwinCall.handleDuplicate, words: [], status: unknown.status),
        Report(exit: false, number: TarwinCall.handleCloseMany, words: [1, 2, 3, 4, 5]),
        Report(
          exit: true, number: TarwinCall.handleCloseMany, words: [1, 2, 3, 4, 5],
          status: faulted.status),
      ])
  }

  func testACallFromOutsideLibTesseraIsNotReported() {
    var provider = Provider()
    var observer = Recorder()
    let outcome = dispatch(
      savedPC: 0x3002, number: TarwinCall.handleClose, registers: CallRegisters(1),
      provider: &provider, observer: &observer)
    guard case .terminateBadOrigin = outcome else { return XCTFail("origin was accepted") }
    XCTAssertEqual(observer.reports, [])
    XCTAssertEqual(provider.invoked, 0)
  }

  func testAnAcceptedProcessExitIsReportedBeforeTheCallerStops() {
    var provider = Provider()
    var observer = Recorder()
    let outcome = dispatch(
      number: TarwinCall.processExit, registers: CallRegisters(3), provider: &provider,
      observer: &observer)
    guard case .stopCaller = outcome else { return XCTFail("exit did not stop the caller") }
    XCTAssertEqual(observer.reports.map(\.exit), [false, true])
    XCTAssertEqual(observer.reports.map(\.number), [TarwinCall.processExit, TarwinCall.processExit])
  }

  /// A thread exit is terminal in the same way a process exit is: the trap
  /// path must switch away rather than write a success reply into a thread
  /// that no longer runs. The observer still sees the completed call first.
  func testAnAcceptedThreadExitIsReportedBeforeTheCallerStops() {
    var provider = Provider()
    var observer = Recorder()
    let outcome = dispatch(
      number: TarwinCall.threadExit, registers: CallRegisters(3), provider: &provider,
      observer: &observer)
    guard case .stopCaller = outcome else { return XCTFail("thread exit did not stop the caller") }
    XCTAssertEqual(observer.reports.map(\.number), [TarwinCall.threadExit, TarwinCall.threadExit])
  }

  func testEveryArchitectureEntryReportsItsCall() {
    var provider = Provider()
    var scratch = [UInt64](repeating: 0, count: 8)
    scratch.withUnsafeMutableBufferPointer { buffer in
      var arm = Recorder()
      var gprs = [UInt64](repeating: 0, count: 31)
      gprs[0] = 10
      gprs[16] = TarwinCall.handleClose
      let armOutcome = gprs.withUnsafeMutableBufferPointer {
        dispatchArm64EL0(
          esr: 0x15 << 26 | 1 << 25, spsr: 0, elr: 0x1004, gprs: $0,
          libraryCode: 0x1000..<0x2000, userRange: 0x1_0000..<0x2_0000, scratch: buffer,
          provider: &provider, observer: &arm)
      }
      XCTAssertEqual(armOutcome, .resumeEL0)

      var x64 = Recorder()
      var frame = X64SyscallFrame()
      frame.rax = TarwinCall.handleClose
      frame.rdi = 10
      frame.rcx = 0x1002
      let x64Outcome = dispatchX64Syscall(
        frame: &frame, libraryCode: 0x1000..<0x2000, userRange: 0x1_0000..<0x2_0000,
        scratch: buffer, provider: &provider, observer: &x64)
      XCTAssertEqual(x64Outcome, .resumeUser)

      var rv = Recorder()
      var registers = [UInt64](repeating: 0, count: 32)
      registers[10] = 10
      registers[17] = TarwinCall.handleClose
      let rvOutcome = registers.withUnsafeMutableBufferPointer {
        dispatchRv64EL0(
          scause: 8, sstatus: 0, sepc: 0x1000, gprs: $0, libraryCode: 0x1000..<0x2000,
          userRange: 0x1_0000..<0x2_0000, scratch: buffer, provider: &provider, observer: &rv)
      }
      XCTAssertEqual(rvOutcome, .resumeUser)

      let expected = [
        Report(exit: false, number: TarwinCall.handleClose, words: [10]),
        Report(exit: true, number: TarwinCall.handleClose, words: [10], first: 11),
      ]
      XCTAssertEqual(arm.reports, expected)
      XCTAssertEqual(x64.reports, expected)
      XCTAssertEqual(rv.reports, expected)
    }
  }
}
