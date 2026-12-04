import TarwinSyscallEdge
import XCTest

final class ProcessThreadEdgeTests: XCTestCase {
  func testThreadStackAcceptsGuardBelowStackAtUserRangeBoundary() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      assessThreadStackMemory(
        stackBase: 0x11000, stackByteCount: 0x8000,
        guardByteCount: 0x10000, guardEnd: 0x11000, userRange: user),
      .valid)
  }

  func testThreadStackRefusesSmallGuardUnderflowAndOrderingViolations() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      assessThreadStackMemory(
        stackBase: 0x11000, stackByteCount: 0x8000,
        guardByteCount: 0x7fff, guardEnd: 0x11000, userRange: user),
      .refused(.guardTooSmall))
    XCTAssertEqual(
      assessThreadStackMemory(
        stackBase: 0x11000, stackByteCount: 0x8000,
        guardByteCount: 0x10000, guardEnd: 0x8000, userRange: user),
      .refused(.guardAddressUnderflow))
    XCTAssertEqual(
      assessThreadStackMemory(
        stackBase: 0x11000, stackByteCount: 0x8000,
        guardByteCount: 0x10000, guardEnd: 0x12000, userRange: user),
      .refused(.guardDoesNotEndBelowStack))
  }

  func testThreadStackRejectsEdgeCrossingWithoutIntegerOverflow() {
    let user: Range<UInt64> = 0x1000..<0x30000
    XCTAssertEqual(
      assessThreadStackMemory(
        stackBase: 0x20000, stackByteCount: UInt64.max - 0x10000,
        guardByteCount: 0x10000, guardEnd: 0x20000, userRange: user),
      .refused(.stackOutsideUserRange(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessThreadStackMemory(
        stackBase: 0, stackByteCount: 1,
        guardByteCount: 0x10000, guardEnd: 0, userRange: user),
      .refused(.guardAddressUnderflow))
  }

  func testShadowStackPayloadRoundsOneEighthUpAndAppliesFloor() {
    XCTAssertGreaterThanOrEqual(threadShadowStackPayloadByteCount(stackByteCount: 1), 1)
    XCTAssertEqual(
      threadShadowStackPayloadByteCount(stackByteCount: 128 * 1024 + 1) * 8 >= 128 * 1024 + 1,
      true)
    let small = threadShadowStackPayloadByteCount(stackByteCount: 1)
    let exactFloorSizedStack = threadShadowStackPayloadByteCount(stackByteCount: 128 * 1024)
    XCTAssertEqual(small, exactFloorSizedStack)
    XCTAssertEqual(threadShadowStackPayloadByteCount(stackByteCount: UInt64.max) >= UInt64.max / 8, true)
  }

  func testThreadStartAdmitsOnlyCreatedSuspendedState() {
    XCTAssertEqual(admitThreadStart(.suspended), .start)
    XCTAssertEqual(admitThreadStart(.running), .badState)
    XCTAssertEqual(admitThreadStart(.stopped), .badState)
    XCTAssertEqual(admitThreadStart(.exited), .badState)
  }

  func testTerminationExactlyOnceFirstCauseWinsEveryLaterCause() {
    var oracle = ProcessTerminationOracle()
    XCTAssertEqual(oracle.claim(.manageKill), .first(.manageKill))
    XCTAssertEqual(
      oracle.claim(.jetsam), .superseded(first: .manageKill, loser: .jetsam))
    XCTAssertEqual(
      oracle.claim(.lastThreadExit), .superseded(first: .manageKill, loser: .lastThreadExit))
    XCTAssertEqual(oracle.terminationCause, .manageKill)
    XCTAssertTrue(oracle.isTerminated)
  }

  func testTerminationCleanupPublishesResourcesBeforeObserversAndAccounting() {
    let plan = processTerminationPlan()
    XCTAssertEqual(
      plan,
      [.closeHandles, .releaseMemory, .notifyObservers, .updateJobAccounting])
    XCTAssertLessThan(
      plan.firstIndex(of: .releaseMemory)!, plan.firstIndex(of: .notifyObservers)!)
    XCTAssertLessThan(
      plan.firstIndex(of: .notifyObservers)!, plan.firstIndex(of: .updateJobAccounting)!)
  }

  func testFreezeHoldsReturnWithoutRewritingItAndTerminationWins() {
    XCTAssertEqual(
      admitReturnToUser(processTerminating: false, jobFrozen: false), .resumeUser)
    XCTAssertEqual(
      admitReturnToUser(processTerminating: false, jobFrozen: true), .holdAtFreezeGate)
    XCTAssertEqual(
      admitReturnToUser(processTerminating: true, jobFrozen: true), .terminateNoUserReturn)
  }

  func testLiveThreadCountIncludesSuspendedAndParkedThreadsUntilExit() {
    XCTAssertEqual(applyProcessThreadCount(0, event: .created), .threadCount(1))
    XCTAssertEqual(applyProcessThreadCount(2, event: .exited), .threadCount(1))
    XCTAssertEqual(applyProcessThreadCount(1, event: .exited), .lastThreadExited)
    XCTAssertEqual(applyProcessThreadCount(0, event: .exited), .invalidCountTransition)
  }
}
