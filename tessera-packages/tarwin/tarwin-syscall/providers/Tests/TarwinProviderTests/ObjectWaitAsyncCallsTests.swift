import XCTest
import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

private final class WaitAsyncFixture: ObjectWaitAsyncContext {
  var outcome = ObjectWaitAsyncOutcome.armed
  var source: UInt64?
  var signals: UInt32?
  var mode: SignalWaitMode?
  var port: UInt64?
  var key: UInt64?
  var arms = 0

  func armObjectWait(
    source: UInt64, signals: UInt32, mode: SignalWaitMode,
    port: UInt64, key: UInt64
  ) -> ObjectWaitAsyncOutcome {
    arms += 1
    self.source = source
    self.signals = signals
    self.mode = mode
    self.port = port
    self.key = key
    return outcome
  }
}

final class ObjectWaitAsyncCallsTests: XCTestCase {
  private func invoke(
    _ calls: inout ObjectWaitAsyncCalls<WaitAsyncFixture>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }

  func testWireShapeAndExactArgumentsReachAtomicArmBoundary() {
    let fixture = WaitAsyncFixture()
    var calls = ObjectWaitAsyncCalls(context: fixture)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.objectWaitAsync), 5)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.objectWait))
    var scratch = [UInt64](repeating: 0, count: 1)
    scratch.withUnsafeMutableBufferPointer {
      XCTAssertFalse(calls.copyUserWords(from: 0x1000, into: $0))
    }

    for (wire, mode) in [(UInt64(0), SignalWaitMode.once), (1, SignalWaitMode.repeating), (2, SignalWaitMode.edge)] {
      fixture.arms = 0
      let result = invoke(&calls, TarwinCall.objectWaitAsync, [11, 0x8100_0005, wire, 17, 0xfeed])
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(fixture.arms, 1)
      XCTAssertEqual(fixture.source, 11)
      XCTAssertEqual(fixture.signals, 0x8100_0005)
      XCTAssertEqual(fixture.mode, mode)
      XCTAssertEqual(fixture.port, 17)
      XCTAssertEqual(fixture.key, 0xfeed)
    }
  }

  func testMalformedMaskAndOptionsFailBeforeArming() {
    let fixture = WaitAsyncFixture()
    var calls = ObjectWaitAsyncCalls(context: fixture)
    let invalid: [[UInt64]] = [
      [11, 0, 0, 17, 1],
      [11, UInt64(UInt32.max) + 1, 0, 17, 1],
      [11, 1, 3, 17, 1],
      [11, 1, UInt64(UInt32.max) + 1, 17, 1],
    ]
    for words in invalid {
      XCTAssertEqual(invoke(&calls, TarwinCall.objectWaitAsync, words).code, 1)
    }
    XCTAssertEqual(fixture.arms, 0)
    XCTAssertEqual(invoke(&calls, TarwinCall.objectWaitAsync, [11, 1, 0, 17]).code, 1)
    XCTAssertEqual(invoke(&calls, TarwinCall.objectSignal, [11, 1, 0, 17, 1]).code, 10)
    XCTAssertEqual(fixture.arms, 0)
  }

  func testSubmissionValidationBenchmarkAtHandleScale() {
    // Arming is a hot object operation even though readiness is asynchronous.
    // The syscall boundary has no input-dependent scan: validation and dispatch
    // stay constant-time while the object layer's own 65,536-observer benchmark
    // covers observer-population scaling.
    let fixture = WaitAsyncFixture()
    var calls = ObjectWaitAsyncCalls(context: fixture)
    let words: [UInt64] = [11, 0x8100_0005, 1, 17, 0xfeed]
    measure {
      for _ in 0..<4096 {
        let result = words.withUnsafeBufferPointer {
          calls.invoke(number: TarwinCall.objectWaitAsync, words: $0)
        }
        if result.status != 0 {
          XCTFail("valid waitAsync submission failed")
          return
        }
      }
    }
  }

  func testOutcomeMappingPreservesHandleRightsTypeAndCapacityErrors() {
    let fixture = WaitAsyncFixture()
    var calls = ObjectWaitAsyncCalls(context: fixture)
    let cases: [(ObjectWaitAsyncOutcome, UInt32)] = [
      (.invalidArgument, 1),
      (.invalidHandle, 2),
      (.wrongType, 3),
      (.accessDenied, 4),
      (.outOfMemory, 30),
    ]
    for (outcome, code) in cases {
      fixture.outcome = outcome
      XCTAssertEqual(invoke(&calls, TarwinCall.objectWaitAsync, [11, 1, 0, 17, 1]).code, code)
    }
    fixture.outcome = .armed
    XCTAssertEqual(invoke(&calls, TarwinCall.objectWaitAsync, [11, 1, 0, 17, 1]).status, 0)
    XCTAssertEqual(fixture.arms, cases.count + 1)
  }
}
