import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import XCTest

final class RestartableBlockingTests: XCTestCase {
  func testAlreadySatisfiedConditionNeverPublishesAWaiter() {
    XCTAssertEqual(
      admitBlockingPublication(conditionSatisfied: true), .finishBeforePublish)
    XCTAssertEqual(
      admitBlockingPublication(conditionSatisfied: false), .publishWaiterAndRecheck)

    var oracle = RestartableBlockingOracle(primitive: .objectWait)
    XCTAssertEqual(oracle.begin(conditionSatisfied: true), .finishBeforePublish)
    XCTAssertEqual(oracle.phase, .finished)
    XCTAssertEqual(
      oracle.afterPublication(conditionSatisfied: false, parkEnd: .pending),
      .ignoredAfterFinish)
  }

  func testPostPublicationRecheckClaimsAConditionThatBecameTrueBeforeSleep() {
    XCTAssertEqual(
      decideBlockingPostPublication(conditionSatisfied: true, parkEnd: .pending),
      .claimCompletionThenUnlink)
    XCTAssertEqual(
      decideBlockingPostPublication(conditionSatisfied: false, parkEnd: .pending), .sleep)

    var oracle = RestartableBlockingOracle(primitive: .portWait)
    XCTAssertEqual(oracle.begin(conditionSatisfied: false), .publishWaiterAndRecheck)
    XCTAssertEqual(
      oracle.afterPublication(conditionSatisfied: true, parkEnd: .pending),
      .claimCompletionThenUnlink)
    oracle.finish()
    XCTAssertEqual(
      oracle.afterPublication(conditionSatisfied: true, parkEnd: .pending),
      .ignoredAfterFinish)
  }

  func testTerminalEventThatRacedPublicationWinsOverCondition() {
    for end in [SyscallParkEnd.completed, .timeout, .cancelled, .terminated] {
      XCTAssertEqual(
        decideBlockingPostPublication(conditionSatisfied: true, parkEnd: end),
        .useTerminal(end))
      XCTAssertEqual(
        restartableBlockingEventEffect(
          primitive: .objectWait, event: .objectCompletion, parkEnd: end,
          conditionSatisfied: true),
        .useExistingTerminal(end))
    }
  }

  func testSpuriousWaitOnAddressWakeMayFinishButObjectWaitRevalidates() {
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .waitOnAddress, event: .spuriousSchedulerWake, parkEnd: .pending,
        conditionSatisfied: false),
      .finishSuccess)
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .objectWait, event: .spuriousSchedulerWake, parkEnd: .pending,
        conditionSatisfied: false),
      .remainParked)
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .objectWait, event: .spuriousSchedulerWake, parkEnd: .pending,
        conditionSatisfied: true),
      .finishWithOperationResult)
  }

  func testSleepDeadlineRevalidationDoesNotBecomeATimeout() {
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .threadSleep, event: .deadline, parkEnd: .pending,
        deadline: 100, now: 100),
      .finishSuccess)
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .threadSleep, event: .spuriousSchedulerWake, parkEnd: .pending,
        deadline: 100, now: 99),
      .remainParked)
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .portWait, event: .deadline, parkEnd: .pending,
        deadline: 100, now: 100),
      .finishTimeout)
  }

  func testFreezeNeverEndsParkAndTerminationNeverReturnsAResult() {
    for primitive in [
      SyscallBlockingPrimitive.threadSleep, .waitOnAddress, .portWait,
      .objectWait, .portEnter, .serviceReceive, .virtualCpuRun, .fenceWait,
    ] {
      XCTAssertEqual(
        restartableBlockingEventEffect(
          primitive: primitive, event: .freeze, parkEnd: .pending),
        .remainParked)
      XCTAssertEqual(
        restartableBlockingEventEffect(
          primitive: primitive, event: .terminateProcess, parkEnd: .pending),
        .terminateNoResult)
    }
  }

  func testOnlyPrimitivesWithCancellationContractsFinishCancelled() {
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .virtualCpuRun, event: .explicitCancel, parkEnd: .pending),
      .finishCancelledRun)
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .fenceWait, event: .explicitCancel, parkEnd: .pending),
      .finishCancelled)
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .threadSleep, event: .explicitCancel, parkEnd: .pending),
      .notApplicable)
  }

  func testBlockingChannelCallEndsOnReplyDeadlineAndCancellation() {
    // The reply or the peer's close is the operation's own result.
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .channelCall, event: .objectCompletion, parkEnd: .pending,
        conditionSatisfied: true),
      .finishWithOperationResult)
    // A passed deadline finishes the call as Timeout while no reply stands.
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .channelCall, event: .deadline, parkEnd: .pending),
      .finishTimeout)
    // Cancellation is part of this primitive's contract.
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .channelCall, event: .explicitCancel, parkEnd: .pending),
      .finishCancelled)
    // A wake without a reason re-collects: with a reply at the head the call
    // completes, otherwise it stays parked.
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .channelCall, event: .spuriousSchedulerWake, parkEnd: .pending,
        conditionSatisfied: true),
      .finishWithOperationResult)
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .channelCall, event: .spuriousSchedulerWake, parkEnd: .pending,
        conditionSatisfied: false),
      .remainParked)
    // A completion that already claimed the exactly-once token wins over
    // every later event, cancellation included.
    XCTAssertEqual(
      restartableBlockingEventEffect(
        primitive: .channelCall, event: .explicitCancel, parkEnd: .completed),
      .useExistingTerminal(.completed))
  }
}
