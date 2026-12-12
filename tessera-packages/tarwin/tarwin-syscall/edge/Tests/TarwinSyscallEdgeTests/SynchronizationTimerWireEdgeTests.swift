import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class SynchronizationTimerWireEdgeTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x9000

  func testSyncWait32RequiresNaturalNonzeroWordAndUInt32Expected() {
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits32, address: 0x2000, expected: 0xffff_ffff, deadline: 0,
        userRange: userRange),
      .valid(width: .bits32, expected: 0xffff_ffff, deadline: 0))
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits32, address: 0, expected: 0, deadline: .max, userRange: userRange),
      .refused(.nullWordAddress))
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits32, address: 0x2002, expected: 0, deadline: .max, userRange: userRange),
      .refused(.invalidWordSpan(.misaligned)))
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits32, address: 0x2000, expected: 0x1_0000_0000, deadline: .max,
        userRange: userRange),
      .refused(.expectedNotUInt32(0x1_0000_0000)))
  }

  func testSyncWaitWidthsAndSpanBoundaryAreExact() {
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits64, address: 0x2000, expected: .max, deadline: .max,
        userRange: userRange),
      .valid(width: .bits64, expected: .max, deadline: .max))
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits64, address: 0x2004, expected: 0, deadline: 0, userRange: userRange),
      .refused(.invalidWordSpan(.misaligned)))
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits64, address: 0x8ff8, expected: 0, deadline: 0, userRange: userRange),
      .valid(width: .bits64, expected: 0, deadline: 0))
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits64, address: 0x8ff8, expected: 0, deadline: 0,
        userRange: userRange.lowerBound..<0x8fff),
      .refused(.invalidWordSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessSyncWaitWire(
        width: .bits32, address: 0x0ffc, expected: 0, deadline: 0, userRange: userRange),
      .refused(.invalidWordSpan(.belowUserRange)))
  }

  func testSyncWakeCountWidthAndEmptySelection() {
    XCTAssertEqual(
      assessSyncWakeWire(address: 0x2000, countWord: 0, userRange: userRange),
      .valid(count: 0))
    XCTAssertEqual(
      assessSyncWakeWire(
        address: 0x2000, countWord: UInt64(UInt32.max), userRange: userRange),
      .valid(count: UInt32.max))
    XCTAssertEqual(
      assessSyncWakeWire(
        address: 0x2000, countWord: UInt64(UInt32.max) + 1, userRange: userRange),
      .refused(.countNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessSyncWakeWire(address: 0x2001, countWord: 1, userRange: userRange),
      .refused(.invalidWordSpan(.misaligned)))
    XCTAssertEqual(
      assessSyncWakeWire(address: 0, countWord: 1, userRange: userRange),
      .refused(.nullWordAddress))
  }

  func testSyncRequeueScalarShapeAndDistinctWords() {
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 0, targetAddress: 0x3000,
        moveCountWord: 0, userRange: userRange),
      .valid(wakeCount: 0, moveCount: 0))
    // Empty selections still identify their two queues: a bad target span is
    // malformed even though no waiter is sampled or moved.
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 0, targetAddress: 0x9000,
        moveCountWord: 0, userRange: userRange),
      .refused(.invalidTargetSpan(.startsAtOrAboveUserEnd)))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 1, targetAddress: 0x3000,
        moveCountWord: UInt64(UInt32.max), userRange: userRange),
      .valid(wakeCount: 1, moveCount: UInt32.max))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 1, targetAddress: 0x2000,
        moveCountWord: 1, userRange: userRange),
      .refused(.sameWaitWord(0x2000)))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: UInt64(UInt32.max) + 1,
        targetAddress: 0x3000, moveCountWord: 0, userRange: userRange),
      .refused(.wakeCountNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 0, targetAddress: 0x3000,
        moveCountWord: UInt64(UInt32.max) + 1, userRange: userRange),
      .refused(.moveCountNotUInt32(UInt64(UInt32.max) + 1)))
  }

  func testSyncRequeueIndependentSourceAndTargetSpans() {
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2002, wakeCountWord: 0, targetAddress: 0x3000,
        moveCountWord: 0, userRange: userRange),
      .refused(.invalidSourceSpan(.misaligned)))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 0, targetAddress: 0x3002,
        moveCountWord: 0, userRange: userRange),
      .refused(.invalidTargetSpan(.misaligned)))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 0, targetAddress: 0x8ffc,
        moveCountWord: 0, userRange: userRange),
      .valid(wakeCount: 0, moveCount: 0))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 0, targetAddress: 0x8ffe,
        moveCountWord: 0, userRange: userRange),
      .refused(.invalidTargetSpan(.misaligned)))
    XCTAssertEqual(
      assessSyncRequeueWire(
        sourceAddress: 0x2000, wakeCountWord: 0, targetAddress: 0x8ffd,
        moveCountWord: 0, userRange: userRange),
      .refused(.invalidTargetSpan(.misaligned)))
  }

  func testTimerCreateClockVocabularyIsClosed() {
    XCTAssertEqual(assessTimerCreateWire(clockWord: 0), .valid(.monotonic))
    XCTAssertEqual(assessTimerCreateWire(clockWord: 1), .valid(.boottime))
    XCTAssertEqual(assessTimerCreateWire(clockWord: 2), .refused(.unknownClock(2)))
    XCTAssertEqual(assessTimerCreateWire(clockWord: .max), .refused(.unknownClock(.max)))
  }

  func testTimerSetOptionsAreTheWakeBitOnly() {
    XCTAssertEqual(assessTimerSetWire(optionsWord: 0), .valid(wake: false))
    XCTAssertEqual(assessTimerSetWire(optionsWord: 1), .valid(wake: true))
    XCTAssertEqual(
      assessTimerSetWire(optionsWord: 2), .refused(.unknownOptions(2)))
    XCTAssertEqual(
      assessTimerSetWire(optionsWord: .max), .refused(.unknownOptions(.max)))
  }

  func testTimerPeriodicRequiresNonzeroPeriodAfterOptionValidation() {
    XCTAssertEqual(
      assessTimerSetPeriodicWire(period: 1, optionsWord: 0),
      .validPeriodic(wake: false, period: 1))
    XCTAssertEqual(
      assessTimerSetPeriodicWire(period: .max, optionsWord: 1),
      .validPeriodic(wake: true, period: .max))
    XCTAssertEqual(
      assessTimerSetPeriodicWire(period: 0, optionsWord: 0), .refused(.zeroPeriod))
    XCTAssertEqual(
      assessTimerSetPeriodicWire(period: 0, optionsWord: 2), .refused(.unknownOptions(2)))
  }

  func testRandomFillOutputIsExactlyThirtyTwoBytesInsideUserRange() {
    XCTAssertEqual(assessRandomFillWire(outputAddress: 0x2001, userRange: userRange), .valid)
    XCTAssertEqual(
      assessRandomFillWire(outputAddress: 0x8fe0, userRange: userRange), .valid)
    XCTAssertEqual(
      assessRandomFillWire(outputAddress: 0x8fe1, userRange: userRange),
      .invalidOutputSpan(.extendsBeyondUserEnd))
    XCTAssertEqual(
      assessRandomFillWire(outputAddress: 0x0fff, userRange: userRange),
      .invalidOutputSpan(.belowUserRange))
    XCTAssertEqual(
      assessRandomFillWire(outputAddress: 0x9000, userRange: userRange),
      .invalidOutputSpan(.startsAtOrAboveUserEnd))
  }
}
