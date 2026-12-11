import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class ThreadManagementBoundaryContext {
  var operations: [(named: UInt64, need: UInt64, operation: ThreadOperation)] = []
  var outcome: ThreadApplyLookup = .applied(.ok)
}

extension ThreadManagementBoundaryContext: ThreadManagementContext {
  func applyThread(named: UInt64, need: UInt64, operation: ThreadOperation) -> ThreadApplyLookup {
    operations.append((named, need, operation))
    return outcome
  }
}

private func makeManagementCalls(
  _ context: ThreadManagementBoundaryContext
) -> LifecycleThreadManagementCalls<ThreadManagementBoundaryContext> {
  LifecycleThreadManagementCalls(context: context)
}

private func invokeManagement(
  _ calls: inout LifecycleThreadManagementCalls<ThreadManagementBoundaryContext>,
  _ number: UInt64,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { buffer in
    calls.invoke(number: number, words: buffer)
  }
}

final class LifecycleThreadManagementCallsTests: XCTestCase {
  func testZeroComputationRealtimeIsMalformedBeforeDelegation() {
    let context = ThreadManagementBoundaryContext()
    var calls = makeManagementCalls(context)
    let result = invokeManagement(&calls, TarwinCall.threadSetRealtime, [9, 100, 0, 100])
    XCTAssertEqual(result.status, syscallStatus(1, 1))
    XCTAssertTrue(context.operations.isEmpty)
  }

  func testZeroPeriodRealtimeIsMalformedBeforeDelegation() {
    let context = ThreadManagementBoundaryContext()
    var calls = makeManagementCalls(context)
    let result = invokeManagement(&calls, TarwinCall.threadSetRealtime, [9, 0, 0, 0])
    XCTAssertEqual(result.status, syscallStatus(1, 1))
    XCTAssertTrue(context.operations.isEmpty)
  }

  func testRealtimeOrderingViolationsAreMalformedBeforeDelegation() {
    let context = ThreadManagementBoundaryContext()
    var calls = makeManagementCalls(context)
    XCTAssertEqual(
      invokeManagement(&calls, TarwinCall.threadSetRealtime, [9, 100, 101, 101]).status,
      syscallStatus(1, 1))
    XCTAssertEqual(
      invokeManagement(&calls, TarwinCall.threadSetRealtime, [9, 100, 99, 101]).status,
      syscallStatus(1, 1))
    XCTAssertEqual(
      invokeManagement(&calls, TarwinCall.threadSetRealtime, [9, 100, 100, 99]).status,
      syscallStatus(1, 1))
    XCTAssertTrue(context.operations.isEmpty)
  }

  func testValidRealtimeReachesBoundaryVerbatim() {
    let context = ThreadManagementBoundaryContext()
    var calls = makeManagementCalls(context)
    let result = invokeManagement(&calls, TarwinCall.threadSetRealtime, [9, 100, 40, 60])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.operations.count, 1)
    XCTAssertEqual(context.operations[0].named, 9)
    XCTAssertEqual(context.operations[0].need, TarwinRights.manage)
    XCTAssertEqual(
      context.operations[0].operation,
      .setRealtime(period: 100, computation: 40, constraint: 60))
  }

  func testQosDomainAndWidthAreValidatedBeforeDelegation() {
    let context = ThreadManagementBoundaryContext()
    var calls = makeManagementCalls(context)
    XCTAssertEqual(invokeManagement(&calls, TarwinCall.threadSetQos, [7, 6]).status, syscallStatus(1, 1))
    XCTAssertEqual(
      invokeManagement(&calls, TarwinCall.threadSetQos, [7, UInt64(UInt32.max) + 1]).status,
      syscallStatus(1, 1))
    XCTAssertTrue(context.operations.isEmpty)

    XCTAssertEqual(invokeManagement(&calls, TarwinCall.threadSetQos, [7, 5]).status, 0)
    XCTAssertEqual(context.operations.count, 1)
    XCTAssertEqual(context.operations[0].operation, .setQos(5))
  }

  func testExactArgumentCountIsRequired() {
    let context = ThreadManagementBoundaryContext()
    var calls = makeManagementCalls(context)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadSetQos), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadSetRealtime), 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadKill), 1)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.threadId))
    XCTAssertEqual(invokeManagement(&calls, TarwinCall.threadSetRealtime, [9, 100, 40]).status, syscallStatus(1, 1))
    XCTAssertEqual(invokeManagement(&calls, TarwinCall.threadKill, []).status, syscallStatus(1, 1))
    XCTAssertEqual(invokeManagement(&calls, 0xffff, []).status, syscallStatus(10, 1))
    XCTAssertTrue(context.operations.isEmpty)
  }

  func testOutcomeMappingIsPreserved() {
    let context = ThreadManagementBoundaryContext()
    var calls = makeManagementCalls(context)
    for (outcome, code) in [
      (ThreadApplyLookup.applied(.denied), UInt32(4)),
      (.applied(.notEntitled), 5),
      (.applied(.badState), 23),
      (.applied(.unsupported), 10),
      (.invalidHandle, 2),
      (.wrongType, 3),
      (.accessDenied, 4),
    ] {
      context.outcome = outcome
      XCTAssertEqual(invokeManagement(&calls, TarwinCall.threadKill, [9]).status, syscallStatus(code, 1))
    }
  }
}
