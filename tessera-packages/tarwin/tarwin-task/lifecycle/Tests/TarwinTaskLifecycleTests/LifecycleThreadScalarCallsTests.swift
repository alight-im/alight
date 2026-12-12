import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class ThreadScalarBoundaryContext {
  var currentEntries = 0
  var exitedCodes: [Int64] = []
  var idEntries: [(handle: UInt64, need: UInt64)] = []
}

extension ThreadScalarBoundaryContext: CurrentThreadContext {
  func withCaller<R>(
    _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
  ) -> R? {
    currentEntries += 1
    return nil
  }
}

extension ThreadScalarBoundaryContext: ThreadExitContext {
  func exitCurrentThread(code: Int64) {
    exitedCodes.append(code)
  }
}

extension ThreadScalarBoundaryContext: ThreadObjectContext {
  func withThread<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    idEntries.append((named, need))
    return .invalidHandle
  }
}

private func invokeThreadCurrent(
  _ calls: inout LifecycleThreadCurrentCalls<ThreadScalarBoundaryContext>,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.threadCurrent, words: $0) }
}

private func invokeThreadExit(
  _ calls: inout LifecycleThreadExitCalls<ThreadScalarBoundaryContext>,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.threadExit, words: $0) }
}

private func invokeThreadId(
  _ calls: inout LifecycleThreadObjectCalls<ThreadScalarBoundaryContext>,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.threadId, words: $0) }
}

final class LifecycleThreadScalarCallsTests: XCTestCase {
  func testThreadCurrentCanonicalWidthGatesContextEntry() {
    let base = ThreadScalarBoundaryContext()
    var calls = LifecycleThreadCurrentCalls(context: base)

    XCTAssertEqual(invokeThreadCurrent(&calls, []).code, 23)
    XCTAssertEqual(base.currentEntries, 1)

    let refused = invokeThreadCurrent(&calls, [0])
    XCTAssertEqual(refused.code, 1)
    XCTAssertEqual(base.currentEntries, 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadCurrent), 0)
  }

  func testThreadExitPreservesExactSignedCodeAndWidth() {
    let base = ThreadScalarBoundaryContext()
    var calls = LifecycleThreadExitCalls(context: base)

    for word in [UInt64(0), 1, UInt64(bitPattern: Int64.min), UInt64.max] {
      XCTAssertEqual(invokeThreadExit(&calls, [word]).status, 0)
    }
    XCTAssertEqual(base.exitedCodes, [0, 1, Int64.min, -1])

    for input in [[], [1, 2]] as [[UInt64]] {
      let refused = invokeThreadExit(&calls, input)
      XCTAssertEqual(refused.code, 1)
    }
    XCTAssertEqual(base.exitedCodes.count, 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadExit), 1)
  }

  func testThreadIdUsesCanonicalWidthAndForwardsOpaqueHandle() {
    let base = ThreadScalarBoundaryContext()
    var calls = LifecycleThreadObjectCalls(context: base)

    let result = invokeThreadId(&calls, [88])
    XCTAssertEqual(result.code, 2)
    XCTAssertEqual(base.idEntries.count, 1)
    XCTAssertEqual(base.idEntries[0].handle, 88)
    XCTAssertEqual(base.idEntries[0].need, 0)

    for input in [[], [88, 88]] as [[UInt64]] {
      let refused = invokeThreadId(&calls, input)
      XCTAssertEqual(refused.code, 1)
    }
    XCTAssertEqual(base.idEntries.count, 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadId), 1)
  }

  func testThreadIdZeroHandleRemainsObjectEvidence() {
    let base = ThreadScalarBoundaryContext()
    var calls = LifecycleThreadObjectCalls(context: base)

    let result = invokeThreadId(&calls, [0])

    XCTAssertEqual(result.code, 2)
    XCTAssertEqual(base.idEntries.count, 1)
    XCTAssertEqual(base.idEntries[0].handle, 0)
  }

  func testUnknownThreadScalarNumbersFailClosedBeforeContextEntry() {
    let base = ThreadScalarBoundaryContext()
    var current = LifecycleThreadCurrentCalls(context: base)
    var exit = LifecycleThreadExitCalls(context: base)
    var object = LifecycleThreadObjectCalls(context: base)

    let wrong: [UInt64] = [1]
    XCTAssertEqual(wrong.withUnsafeBufferPointer {
      current.invoke(number: 0xffff_ffff, words: $0)
    }.code, 10)
    XCTAssertEqual(wrong.withUnsafeBufferPointer {
      exit.invoke(number: 0xffff_ffff, words: $0)
    }.code, 10)
    XCTAssertEqual(wrong.withUnsafeBufferPointer {
      object.invoke(number: 0xffff_ffff, words: $0)
    }.code, 10)
    XCTAssertEqual(base.currentEntries, 0)
    XCTAssertTrue(base.exitedCodes.isEmpty)
    XCTAssertTrue(base.idEntries.isEmpty)
  }
}
