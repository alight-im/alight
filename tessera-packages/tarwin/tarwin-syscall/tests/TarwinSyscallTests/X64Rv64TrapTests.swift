import TarwinABI
import TarwinSyscall
import XCTest

private struct Recorder: CallProvider {
  var entered = 0
  func argumentCount(for number: UInt64) -> UInt32? { 2 }
  mutating func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    entered += 1
    return CallResult(status: 0, detail: number, first: words[0], second: words[1])
  }
}

final class X64Rv64TrapTests: XCTestCase {
  func testX64RegisterOrderResultsAndOrigin() {
    var provider = Recorder()
    var scratch = [UInt64](repeating: 0, count: 8)
    var frame = X64SyscallFrame()
    frame.rax = TarwinCall.handleInfo
    frame.rcx = 0x1002
    frame.rdi = 10
    frame.rsi = 20
    frame.rdx = 30
    frame.rbx = 99
    scratch.withUnsafeMutableBufferPointer { s in
      XCTAssertEqual(
        dispatchX64Syscall(
          frame: &frame, libraryCode: 0x1000..<0x1002, userRange: 0..<0, scratch: s,
          provider: &provider), .resumeUser)
    }
    XCTAssertEqual(provider.entered, 1)
    XCTAssertEqual(frame.rax, 0)
    XCTAssertEqual(frame.rdx, TarwinCall.handleInfo)
    XCTAssertEqual(frame.rsi, 10)
    XCTAssertEqual(frame.rdi, 20)
    XCTAssertEqual(frame.rbx, 99)
    frame.rcx = 0x1006
    scratch.withUnsafeMutableBufferPointer { s in
      XCTAssertEqual(
        dispatchX64Syscall(
          frame: &frame, libraryCode: 0x1000..<0x1002, userRange: 0..<0, scratch: s,
          provider: &provider), .terminateBadOrigin)
    }
    XCTAssertEqual(provider.entered, 1)
  }

  func testRv64CauseRegisterOrderResultsAndOrigin() {
    var provider = Recorder()
    var regs = [UInt64](repeating: 0, count: 32)
    var scratch = [UInt64](repeating: 0, count: 8)
    regs[17] = TarwinCall.handleInfo
    regs[10] = 10
    regs[11] = 20
    regs[5] = 99
    regs.withUnsafeMutableBufferPointer { g in
      scratch.withUnsafeMutableBufferPointer { s in
        XCTAssertEqual(
          dispatchRv64EL0(
            scause: 8, sstatus: 0, sepc: 0x1000, gprs: g, libraryCode: 0x1000..<0x1004,
            userRange: 0..<0, scratch: s, provider: &provider), .resumeUser)
      }
    }
    XCTAssertEqual(provider.entered, 1)
    XCTAssertEqual(regs[10], 0)
    XCTAssertEqual(regs[11], TarwinCall.handleInfo)
    XCTAssertEqual(regs[12], 10)
    XCTAssertEqual(regs[13], 20)
    XCTAssertEqual(regs[5], 99)
    regs[10] = 10
    regs[11] = 20
    regs.withUnsafeMutableBufferPointer { g in
      scratch.withUnsafeMutableBufferPointer { s in
        XCTAssertEqual(
          dispatchRv64EL0(
            scause: 8, sstatus: 0, sepc: 0x1004, gprs: g, libraryCode: 0x1000..<0x1004,
            userRange: 0..<0, scratch: s, provider: &provider), .terminateBadOrigin)
        XCTAssertEqual(
          dispatchRv64EL0(
            scause: 2, sstatus: 0, sepc: 0x1000, gprs: g, libraryCode: 0x1000..<0x1004,
            userRange: 0..<0, scratch: s, provider: &provider), .otherSynchronousException)
      }
    }
    XCTAssertEqual(provider.entered, 1)
  }
}
