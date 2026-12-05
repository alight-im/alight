import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

private struct EdgeProvider: CallProvider {
  var arity: UInt32?
  var copySucceeds = true
  var invoked = 0
  var copyCalls = 0
  var received: [UInt64] = []

  func argumentCount(for number: UInt64) -> UInt32? { arity }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    copyCalls += 1
    guard copySucceeds else { return false }
    for index in destination.indices { destination[index] = 0x9000 + UInt64(index) }
    return true
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    received = Array(words)
    return CallResult()
  }
}

final class ExactDispatchTests: XCTestCase {
  private func dispatch(
    number: UInt64, provider: inout EdgeProvider, isa: CallISA = .x64,
    registers: CallRegisters = CallRegisters(), scratchCount: Int = 16,
    userRange: Range<UInt64> = 0x1000..<0x1010
  ) -> DispatchResult {
    var scratch = [UInt64](repeating: 0xa5, count: scratchCount)
    return scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchExactCall(
        isa: isa, savedPC: isa == .rv64 ? 0x800 : (isa == .x64 ? 0x802 : 0x804),
        libraryCode: 0x800..<0x900, userRange: userRange, number: number,
        registers: registers, scratch: buffer, provider: &provider)
    }
  }

  private func returnedCode(_ outcome: DispatchResult) -> UInt32? {
    guard case .returned(let result) = outcome else { return nil }
    return result.code
  }

  func testUnassignedAndUnprovidedNumbersHaveDistinctExactErrors() {
    var provider = EdgeProvider(arity: 1)
    let unassigned = dispatch(number: 0, provider: &provider)
    XCTAssertEqual(returnedCode(unassigned), SyscallErrorCode.invalidArgument.rawValue)

    provider.arity = nil
    let missing = dispatch(number: TarwinCall.handleClose, provider: &provider)
    XCTAssertEqual(returnedCode(missing), SyscallErrorCode.unsupported.rawValue)
    XCTAssertEqual(provider.invoked, 0)
  }

  func testTailAtExactEndOfUserRangeIsAccepted() {
    var provider = EdgeProvider(arity: UInt32(CallISA.x64.argumentCount + 1))
    let registers = CallRegisters(1, 2, 3, 4, 5, 0x1000)
    let outcome = dispatch(
      number: TarwinCall.handleCloseMany, provider: &provider, registers: registers)
    XCTAssertEqual(returnedCode(outcome), SyscallErrorCode.ok.rawValue)
    XCTAssertEqual(provider.copyCalls, 1)
    XCTAssertEqual(provider.invoked, 1)
    XCTAssertEqual(provider.received, [1, 2, 3, 4, 5, 0x9000, 0x9001])
  }

  func testMalformedOrFaultingTailIsInvalidArgumentBeforeInvocation() {
    var provider = EdgeProvider(arity: UInt32(CallISA.x64.argumentCount + 1))
    let badEnd = dispatch(
      number: TarwinCall.handleCloseMany, provider: &provider,
      registers: CallRegisters(1, 2, 3, 4, 5, 0x1008))
    XCTAssertEqual(returnedCode(badEnd), SyscallErrorCode.invalidArgument.rawValue)
    XCTAssertEqual(provider.copyCalls, 0)
    XCTAssertEqual(provider.invoked, 0)

    provider.copySucceeds = false
    let faulted = dispatch(
      number: TarwinCall.handleCloseMany, provider: &provider,
      registers: CallRegisters(1, 2, 3, 4, 5, 0x1000))
    XCTAssertEqual(returnedCode(faulted), SyscallErrorCode.invalidArgument.rawValue)
    XCTAssertEqual(provider.copyCalls, 1)
    XCTAssertEqual(provider.invoked, 0)
  }

  func testShortScratchIsInternalNotUserInput() {
    var provider = EdgeProvider(arity: 2)
    let outcome = dispatch(
      number: TarwinCall.handleDuplicate, provider: &provider, scratchCount: 1)
    XCTAssertEqual(returnedCode(outcome), SyscallErrorCode.internal.rawValue)
    XCTAssertEqual(provider.invoked, 0)
  }

  func testSuccessfulProcessExitStopsCallerAndErrorReturns() {
    var provider = EdgeProvider(arity: 1)
    let outcome = dispatch(number: TarwinCall.processExit, provider: &provider)
    guard case .stopCaller = outcome else {
      return XCTFail("successful Process.exit resumed its caller")
    }

    struct FailingExit: CallProvider {
      func argumentCount(for number: UInt64) -> UInt32? { 1 }
      mutating func copyUserWords(
        from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
      ) -> Bool { false }
      mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
        kernelErrorResult(.invalidArgument)
      }
    }
    var failing = FailingExit()
    var scratch = [UInt64](repeating: 0, count: 2)
    let returned = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchExactCall(
        isa: .aarch64, savedPC: 0x804, libraryCode: 0x800..<0x900,
        userRange: 0x1000..<0x2000, number: TarwinCall.processExit,
        registers: CallRegisters(7), scratch: buffer, provider: &failing)
    }
    XCTAssertEqual(returnedCode(returned), SyscallErrorCode.invalidArgument.rawValue)
  }

  func testSuccessfulThreadExitStopsCallerLikeEveryNoReturnCall() {
    var provider = EdgeProvider(arity: 1)
    let outcome = dispatch(number: TarwinCall.threadExit, provider: &provider)
    guard case .stopCaller = outcome else {
      return XCTFail("successful Thread.exit resumed its caller")
    }
    XCTAssertEqual(provider.invoked, 1)
  }

  func testBadOriginTerminatesWithoutProviderOrResult() {
    var provider = EdgeProvider(arity: 1)
    var scratch = [UInt64](repeating: 0, count: 2)
    let outcome = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchExactCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x800..<0x900,
        userRange: 0x1000..<0x2000, number: TarwinCall.handleClose,
        registers: CallRegisters(1), scratch: buffer, provider: &provider)
    }
    guard case .terminateBadOrigin = outcome else {
      return XCTFail("a syscall outside LibTessera was not terminal")
    }
    XCTAssertEqual(provider.invoked, 0)
  }
}
