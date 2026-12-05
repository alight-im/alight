import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

private struct ExactTrapProvider: CallProvider {
  var arity: UInt32? = 1
  var invoked = 0

  func argumentCount(for number: UInt64) -> UInt32? { arity }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    return CallResult(detail: 0xdd00, first: words[0] + 1, second: words[0] + 2)
  }
}

final class ExactTrapTests: XCTestCase {
  func testArm64ExactEntryWritesOnlyResultRegisters() {
    var provider = ExactTrapProvider()
    var registers = [UInt64](repeating: 0x5000, count: 31)
    var scratch = [UInt64](repeating: 0, count: 8)
    registers[0] = 11
    registers[4] = 44
    registers[16] = TarwinCall.handleClose
    registers[30] = 0xfeed
    let esr = (UInt64(0x15) << 26) | (1 << 25)
    let outcome = registers.withUnsafeMutableBufferPointer { gprs in
      scratch.withUnsafeMutableBufferPointer { buffer in
        dispatchExactArm64EL0(
          esr: esr, spsr: 0, elr: 0x1004, gprs: gprs,
          libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
          scratch: buffer, provider: &provider)
      }
    }
    XCTAssertEqual(outcome, .resumeEL0)
    XCTAssertEqual(provider.invoked, 1)
    XCTAssertEqual(registers[0], 0)
    XCTAssertEqual(registers[1], 0xdd00)
    XCTAssertEqual(registers[2], 12)
    XCTAssertEqual(registers[3], 13)
    XCTAssertEqual(registers[4], 44)
    XCTAssertEqual(registers[16], TarwinCall.handleClose)
    XCTAssertEqual(registers[30], 0xfeed)
  }

  func testArm64NonzeroImmediateIsNotAnAbiCallButOriginStillDecidesBadTrap() {
    var provider = ExactTrapProvider()
    var registers = [UInt64](repeating: 0, count: 31)
    var scratch = [UInt64](repeating: 0, count: 8)
    registers[16] = TarwinCall.handleClose
    let esr = (UInt64(0x15) << 26) | (1 << 25) | 1
    let outcomes = registers.withUnsafeMutableBufferPointer { gprs in
      scratch.withUnsafeMutableBufferPointer { buffer in
        (
          dispatchExactArm64EL0(
            esr: esr, spsr: 0, elr: 0x1004, gprs: gprs,
            libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
            scratch: buffer, provider: &provider),
          dispatchExactArm64EL0(
            esr: esr, spsr: 0, elr: 0x9004, gprs: gprs,
            libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
            scratch: buffer, provider: &provider)
        )
      }
    }
    XCTAssertEqual(outcomes.0, .otherSynchronousException)
    XCTAssertEqual(outcomes.1, .terminateBadOrigin)
    XCTAssertEqual(provider.invoked, 0)
  }

  func testX64ExactEntryWritesOnlyResultRegisters() {
    var provider = ExactTrapProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    var frame = X64SyscallFrame()
    frame.rax = TarwinCall.handleClose
    frame.rcx = 0x1002
    frame.rdi = 7
    frame.rbx = 0xb000
    frame.rbp = 0xbeef
    frame.r12 = 0x1200
    frame.r15 = 0x1500
    let outcome = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchExactX64Syscall(
        frame: &frame, libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
        scratch: buffer, provider: &provider)
    }
    XCTAssertEqual(outcome, .resumeUser)
    XCTAssertEqual(provider.invoked, 1)
    XCTAssertEqual(frame.rax, 0)
    XCTAssertEqual(frame.rdx, 0xdd00)
    XCTAssertEqual(frame.rsi, 8)
    XCTAssertEqual(frame.rdi, 9)
    XCTAssertEqual(frame.rbx, 0xb000)
    XCTAssertEqual(frame.rbp, 0xbeef)
    XCTAssertEqual(frame.r12, 0x1200)
    XCTAssertEqual(frame.r15, 0x1500)
  }

  func testX64ExactEntryKeepsUnassignedAndUnprovidedErrorsDistinct() {
    var provider = ExactTrapProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    var frame = X64SyscallFrame()
    frame.rcx = 0x1002
    frame.rax = 0
    let unassigned = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchExactX64Syscall(
        frame: &frame, libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
        scratch: buffer, provider: &provider)
    }
    XCTAssertEqual(unassigned, .resumeUser)
    XCTAssertEqual(frame.rax, UInt64(SyscallErrorCode.invalidArgument.rawValue)
      | (UInt64(SyscallSubsystem.kernel.rawValue) << 32))

    provider.arity = nil
    frame.rax = TarwinCall.handleClose
    let missing = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchExactX64Syscall(
        frame: &frame, libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
        scratch: buffer, provider: &provider)
    }
    XCTAssertEqual(missing, .resumeUser)
    XCTAssertEqual(frame.rax, UInt64(SyscallErrorCode.unsupported.rawValue)
      | (UInt64(SyscallSubsystem.kernel.rawValue) << 32))
    XCTAssertEqual(provider.invoked, 0)
  }

  func testRv64ExactEntryWritesOnlyResultRegistersAndRestoresZeroRegister() {
    var provider = ExactTrapProvider()
    var registers = [UInt64](repeating: 0x6000, count: 32)
    var scratch = [UInt64](repeating: 0, count: 8)
    registers[0] = 0xffff
    registers[10] = 21
    registers[14] = 44
    registers[17] = TarwinCall.handleClose
    registers[31] = 0x3100
    let outcome = registers.withUnsafeMutableBufferPointer { gprs in
      scratch.withUnsafeMutableBufferPointer { buffer in
        dispatchExactRv64EL0(
          scause: 8, sstatus: 0, sepc: 0x1000, gprs: gprs,
          libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
          scratch: buffer, provider: &provider)
      }
    }
    XCTAssertEqual(outcome, .resumeUser)
    XCTAssertEqual(provider.invoked, 1)
    XCTAssertEqual(registers[0], 0)
    XCTAssertEqual(registers[10], 0)
    XCTAssertEqual(registers[11], 0xdd00)
    XCTAssertEqual(registers[12], 22)
    XCTAssertEqual(registers[13], 23)
    XCTAssertEqual(registers[14], 44)
    XCTAssertEqual(registers[17], TarwinCall.handleClose)
    XCTAssertEqual(registers[31], 0x3100)
  }

  func testTrapEntryRejectsMalformedKernelFrameWithoutTouchingProvider() {
    var provider = ExactTrapProvider()
    var short = [UInt64](repeating: 0, count: 30)
    var scratch = [UInt64](repeating: 0, count: 8)
    let outcome = short.withUnsafeMutableBufferPointer { gprs in
      scratch.withUnsafeMutableBufferPointer { buffer in
        dispatchExactArm64EL0(
          esr: (UInt64(0x15) << 26) | (1 << 25), spsr: 0, elr: 0x1004,
          gprs: gprs, libraryCode: 0x1000..<0x1008, userRange: 0x2000..<0x3000,
          scratch: buffer, provider: &provider)
      }
    }
    XCTAssertEqual(outcome, .invalidKernelFrame)
    XCTAssertEqual(provider.invoked, 0)
  }
}
