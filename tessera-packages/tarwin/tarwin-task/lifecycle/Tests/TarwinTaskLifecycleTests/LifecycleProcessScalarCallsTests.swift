import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class ProcessScalarBoundaryContext {
  var currentEntries = 0
  var exitEntries = 0
  var controlEntries: [(handle: UInt64, need: UInt64)] = []
}

extension ProcessScalarBoundaryContext: CurrentProcessContext {
  func withCaller<R>(_ body: (inout ProcessExecution, borrowing JobTree) -> R) -> R? {
    currentEntries += 1
    return nil
  }
}

extension ProcessScalarBoundaryContext: ExitingProcessContext {
  func withExitingCaller(
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> Bool
  ) -> Bool? {
    exitEntries += 1
    return nil
  }
}

extension ProcessScalarBoundaryContext: ProcessControlContext {
  func withProcess<R>(
    named: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> R
  ) -> ObjectLookup<R> {
    controlEntries.append((named, need))
    return .invalidHandle
  }
}

private func invokeProcessCurrent(
  _ calls: inout LifecycleProcessCurrentCalls<ProcessScalarBoundaryContext>,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.processCurrent, words: $0) }
}

private func invokeProcessExit(
  _ calls: inout LifecycleProcessExitCalls<ProcessScalarBoundaryContext>,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.processExit, words: $0) }
}

private func invokeProcessControl(
  _ calls: inout LifecycleProcessControlCalls<ProcessScalarBoundaryContext>,
  _ number: UInt64,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
}

final class LifecycleProcessScalarCallsTests: XCTestCase {
  func testProcessCurrentCanonicalWidthGatesContextEntry() {
    let base = ProcessScalarBoundaryContext()
    var calls = LifecycleProcessCurrentCalls(context: base)

    XCTAssertEqual(invokeProcessCurrent(&calls, []).code, 23)
    XCTAssertEqual(base.currentEntries, 1)

    let refused = invokeProcessCurrent(&calls, [0])
    XCTAssertEqual(refused.code, 1)
    XCTAssertEqual(base.currentEntries, 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.processCurrent), 0)
  }

  func testProcessExitCanonicalWidthGatesContextEntry() {
    let base = ProcessScalarBoundaryContext()
    var calls = LifecycleProcessExitCalls(context: base)

    XCTAssertEqual(invokeProcessExit(&calls, [UInt64(bitPattern: Int64(-9))]).code, 23)
    XCTAssertEqual(base.exitEntries, 1)

    for input in [[], [1, 2]] as [[UInt64]] {
      let refused = invokeProcessExit(&calls, input)
      XCTAssertEqual(refused.code, 1)
    }
    XCTAssertEqual(base.exitEntries, 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.processExit), 1)
  }

  func testProcessControlOperationsUseCanonicalWidthAndForwardOpaqueHandle() {
    for number in [TarwinCall.processKill, TarwinCall.processSuspend, TarwinCall.processResume] {
      let base = ProcessScalarBoundaryContext()
      var calls = LifecycleProcessControlCalls(context: base)

      let result = invokeProcessControl(&calls, number, [77])
      XCTAssertEqual(result.code, 2)
      XCTAssertEqual(base.controlEntries.count, 1)
      XCTAssertEqual(base.controlEntries[0].handle, 77)
      XCTAssertEqual(base.controlEntries[0].need, TarwinRights.manage)

      for input in [[], [77, 77]] as [[UInt64]] {
        let refused = invokeProcessControl(&calls, number, input)
        XCTAssertEqual(refused.code, 1)
      }
      XCTAssertEqual(base.controlEntries.count, 1)
      XCTAssertEqual(calls.argumentCount(for: number), 1)
    }
  }

  func testProcessControlZeroHandleRemainsObjectEvidence() {
    let base = ProcessScalarBoundaryContext()
    var calls = LifecycleProcessControlCalls(context: base)

    let result = invokeProcessControl(&calls, TarwinCall.processKill, [0])

    XCTAssertEqual(result.code, 2)
    XCTAssertEqual(base.controlEntries.count, 1)
    XCTAssertEqual(base.controlEntries[0].handle, 0)
  }

  func testUnknownProcessControlNumberFailsClosedBeforeScalarUse() {
    let base = ProcessScalarBoundaryContext()
    var calls = LifecycleProcessControlCalls(context: base)

    let result = invokeProcessControl(&calls, 0xffff_ffff, [77])

    XCTAssertEqual(result.code, 10)
    XCTAssertTrue(base.controlEntries.isEmpty)
    XCTAssertNil(calls.argumentCount(for: 0xffff_ffff))
  }
}
