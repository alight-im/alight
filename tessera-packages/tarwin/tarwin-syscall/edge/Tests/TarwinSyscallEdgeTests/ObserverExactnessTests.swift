import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

private struct ObservedResult: Equatable {
  var status: UInt64
  var detail: UInt64
  var first: UInt64
  var second: UInt64

  init(_ result: CallResult) {
    status = result.status
    detail = result.detail
    first = result.first
    second = result.second
  }
}

private enum ObservedCallEvent: Equatable {
  case entered(number: UInt64, words: [UInt64])
  case exited(number: UInt64, words: [UInt64], result: ObservedResult)
}

private struct RecordingObserver: CallObserver {
  var events: [ObservedCallEvent] = []

  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    events.append(.entered(number: number, words: Array(words)))
  }

  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    events.append(.exited(number: number, words: Array(words), result: ObservedResult(result)))
  }
}

private struct ObservedProvider: CallProvider {
  var arity: UInt32?
  var copySucceeds = true
  var invoked = 0
  var result = CallResult()

  func argumentCount(for number: UInt64) -> UInt32? { arity }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard copySucceeds else { return false }
    for index in destination.indices { destination[index] = 0x9000 + UInt64(index) }
    return true
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    return result
  }
}

final class ObserverExactnessTests: XCTestCase {
  private func observe(
    number: UInt64,
    provider: inout ObservedProvider,
    registers: CallRegisters = CallRegisters(),
    scratchCount: Int = 16,
    savedPC: UInt64 = 0x802,
    userRange: Range<UInt64> = 0x1000..<0x2000
  ) -> (DispatchResult, [ObservedCallEvent]) {
    var scratch = [UInt64](repeating: 0, count: scratchCount)
    var observer = RecordingObserver()
    let outcome = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchExactCall(
        isa: .x64, savedPC: savedPC, libraryCode: 0x800..<0x900,
        userRange: userRange, number: number, registers: registers,
        scratch: buffer, provider: &provider, observer: &observer)
    }
    return (outcome, observer.events)
  }

  func testSuccessfulTailIsObservedAsLogicalWordsNotTailAddress() {
    var provider = ObservedProvider(arity: 7)
    let registers = CallRegisters(1, 2, 3, 4, 5, 0x1000)
    let (outcome, events) = observe(
      number: TarwinCall.handleCloseMany, provider: &provider, registers: registers)
    guard case .returned(let result) = outcome else {
      return XCTFail("the exact dispatch did not return")
    }
    let words: [UInt64] = [1, 2, 3, 4, 5, 0x9000, 0x9001]
    XCTAssertEqual(events, [
      .entered(number: TarwinCall.handleCloseMany, words: words),
      .exited(number: TarwinCall.handleCloseMany, words: words, result: ObservedResult(result)),
    ])
    XCTAssertEqual(provider.invoked, 1)
  }

  func testMalformedAndFaultingTailsReportOnlyDirectWordsBeforeTheFailure() {
    var provider = ObservedProvider(arity: 7)
    let registers = CallRegisters(1, 2, 3, 4, 5, 0x1004)
    let malformed = observe(
      number: TarwinCall.handleCloseMany, provider: &provider, registers: registers)
    let direct: [UInt64] = [1, 2, 3, 4, 5]
    XCTAssertEqual(malformed.1, [
      .entered(number: TarwinCall.handleCloseMany, words: direct),
      .exited(
        number: TarwinCall.handleCloseMany, words: direct,
        result: ObservedResult(kernelErrorResult(.invalidArgument))),
    ])
    XCTAssertEqual(provider.invoked, 0)

    provider.copySucceeds = false
    let faulted = observe(
      number: TarwinCall.handleCloseMany, provider: &provider,
      registers: CallRegisters(1, 2, 3, 4, 5, 0x1000))
    XCTAssertEqual(faulted.1, malformed.1)
    XCTAssertEqual(provider.invoked, 0)
  }

  func testRefusalsBeforeAHandlerAreObservedWithNoArgumentWords() {
    var provider = ObservedProvider(arity: 1)
    let unassigned = observe(number: 0, provider: &provider)
    XCTAssertEqual(unassigned.1, [
      .entered(number: 0, words: []),
      .exited(number: 0, words: [], result: ObservedResult(kernelErrorResult(.invalidArgument))),
    ])

    provider.arity = nil
    let unprovided = observe(number: TarwinCall.handleClose, provider: &provider)
    XCTAssertEqual(unprovided.1, [
      .entered(number: TarwinCall.handleClose, words: []),
      .exited(
        number: TarwinCall.handleClose, words: [],
        result: ObservedResult(kernelErrorResult(.unsupported))),
    ])

    provider.arity = 2
    let shortScratch = observe(
      number: TarwinCall.handleDuplicate, provider: &provider, scratchCount: 1)
    XCTAssertEqual(shortScratch.1, [
      .entered(number: TarwinCall.handleDuplicate, words: []),
      .exited(
        number: TarwinCall.handleDuplicate, words: [],
        result: ObservedResult(kernelErrorResult(.internal))),
    ])
    XCTAssertEqual(provider.invoked, 0)
  }

  func testBadOriginIsNotACallAndSuccessfulTerminalExitIsStillObserved() {
    var provider = ObservedProvider(arity: 1)
    let outside = observe(
      number: TarwinCall.handleClose, provider: &provider, savedPC: 0x1002)
    guard case .terminateBadOrigin = outside.0 else {
      return XCTFail("a syscall outside LibTessera was not terminal")
    }
    XCTAssertEqual(outside.1, [])

    let exited = observe(number: TarwinCall.threadExit, provider: &provider)
    guard case .stopCaller = exited.0 else {
      return XCTFail("successful Thread.exit resumed its caller")
    }
    XCTAssertEqual(exited.1, [
      .entered(number: TarwinCall.threadExit, words: [0]),
      .exited(number: TarwinCall.threadExit, words: [0], result: ObservedResult(CallResult())),
    ])
  }
}
