import TarwinABI
import TarwinKernelCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class ThreadControlBoundaryContext {
  var replacements: [UInt64] = []
  var replacementResult = true
  var yields = 0
  var sleeps: [UInt64] = []
  var sleepResult = true
  var baseValue: UInt64 = 0x5000
}

extension ThreadControlBoundaryContext: ThreadControlContext {
  func yieldNow() { yields += 1 }

  func sleep(until deadline: UInt64) -> Bool {
    sleeps.append(deadline)
    return sleepResult
  }

  func tlsBase() -> UInt64 { baseValue }

  func setTlsBase(_ base: UInt64) { baseValue = base }

  func replaceTlsBase(_ base: UInt64) -> Bool {
    replacements.append(base)
    guard replacementResult else { return false }
    baseValue = base
    return true
  }
}

private func makeControlCalls(
  _ base: ThreadControlBoundaryContext
) -> ThreadControlCalls<LifecycleThreadControlContext<ThreadControlBoundaryContext>> {
  ThreadControlCalls(context: LifecycleThreadControlContext(base: base))
}

private func invokeControl(
  _ calls: inout ThreadControlCalls<LifecycleThreadControlContext<ThreadControlBoundaryContext>>,
  _ number: UInt64,
  _ input: [UInt64]
) -> CallResult {
  input.withUnsafeBufferPointer { buffer in
    calls.invoke(number: number, words: buffer)
  }
}

final class LifecycleThreadControlContextTests: XCTestCase {
  func testZeroReplacementThreadPointerIsMalformedBeforeDelegation() {
    let base = ThreadControlBoundaryContext()
    var calls = makeControlCalls(base)

    let result = invokeControl(&calls, TarwinCall.threadSetTlsBase, [0])

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(base.replacements.isEmpty)
  }

  func testMisalignedReplacementThreadPointerIsMalformedBeforeDelegation() {
    let base = ThreadControlBoundaryContext()
    var calls = makeControlCalls(base)

    let result = invokeControl(&calls, TarwinCall.threadSetTlsBase, [0x5040 + 8])

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(base.replacements.isEmpty)
  }

  func testAlignedReplacementThreadPointerReachesBaseVerbatim() {
    let base = ThreadControlBoundaryContext()
    var calls = makeControlCalls(base)

    let result = invokeControl(&calls, TarwinCall.threadSetTlsBase, [0x5040])

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(base.replacements, [0x5040])
    XCTAssertEqual(invokeControl(&calls, TarwinCall.threadTlsBase, []).first, 0x5040)
  }

  func testArchitecturalReplacementRefusalIsPreserved() {
    let base = ThreadControlBoundaryContext()
    base.replacementResult = false
    var calls = makeControlCalls(base)

    let result = invokeControl(&calls, TarwinCall.threadSetTlsBase, [0x5040])

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(base.replacements, [0x5040])
  }

  func testOtherCurrentThreadOperationsAreForwardedVerbatim() {
    let base = ThreadControlBoundaryContext()
    var calls = makeControlCalls(base)

    XCTAssertEqual(invokeControl(&calls, TarwinCall.threadYield, []).status, 0)
    XCTAssertEqual(base.yields, 1)
    XCTAssertEqual(invokeControl(&calls, TarwinCall.threadSleep, [123]).status, 0)
    XCTAssertEqual(base.sleeps, [123])
    base.sleepResult = false
    XCTAssertEqual(invokeControl(&calls, TarwinCall.threadSleep, [124]).code, 26)
  }
}
