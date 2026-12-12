import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class TimerControlWireEdgeTests: XCTestCase {
  private func createEvidence(
    mutate: (inout TimerCreateControlEvidence) -> Void = { _ in }
  ) -> TimerCreateControlEvidence {
    var input = TimerCreateControlEvidence(
      firstPool: .created, registrationAvailable: true,
      handleInstalled: true, handle: 44)
    mutate(&input)
    return input
  }

  func testCreateQuotaIsFinalWithoutReclaimRetry() {
    let result = assessTimerCreateControlWire(
      evidence: createEvidence { $0.firstPool = .quotaExceeded })
    XCTAssertEqual(result.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(result.steps, [
      .validateClock, .settleDestroyedTimers, .chargeProcessAndTakeObject,
    ])
  }

  func testCreatePoolExhaustionRunsExactlyTwoEpochsBeforeOneRetry() {
    let result = assessTimerCreateControlWire(
      evidence: createEvidence {
        $0.firstPool = .exhausted
        $0.retryPool = .created
      })
    XCTAssertEqual(result.outcome, .created(handle: 44))
    XCTAssertEqual(
      Array(result.steps.prefix(6)),
      [
        .validateClock, .settleDestroyedTimers, .chargeProcessAndTakeObject,
        .runReclaimEpoch(1), .runReclaimEpoch(2), .retryObjectCreation,
      ])
  }

  func testCreateRetryExhaustionIsOutOfMemory() {
    let result = assessTimerCreateControlWire(
      evidence: createEvidence {
        $0.firstPool = .exhausted
        $0.retryPool = .exhausted
      })
    XCTAssertEqual(result.outcome, .refused(.outOfMemory))
    XCTAssertFalse(result.steps.contains(.enterTableAndShardLocks))
  }

  func testCreateRegistrationFailureDestroysTheUnpublishedTimer() {
    let result = assessTimerCreateControlWire(
      evidence: createEvidence { $0.registrationAvailable = false })
    XCTAssertEqual(result.outcome, .refused(.outOfMemory))
    XCTAssertTrue(result.steps.contains(.dropCreatorReference))
    XCTAssertTrue(result.steps.contains(.destroyUnpublishedTimer))
    XCTAssertFalse(result.steps.contains(.freeTimerRegistration))
  }

  func testCreateHandleFailureFreesRegistrationBeforeDestroyingObject() {
    let result = assessTimerCreateControlWire(
      evidence: createEvidence { $0.handleInstalled = false })
    XCTAssertEqual(result.outcome, .refused(.tooManyHandles))
    let freeIndex = result.steps.firstIndex(of: .freeTimerRegistration)
    let destroyIndex = result.steps.firstIndex(of: .destroyUnpublishedTimer)
    XCTAssertNotNil(freeIndex)
    XCTAssertNotNil(destroyIndex)
    if let freeIndex, let destroyIndex {
      XCTAssertLessThan(freeIndex, destroyIndex)
    }
  }

  private func armEvidence(
    mutate: (inout TimerArmControlEvidence) -> Void = { _ in }
  ) -> TimerArmControlEvidence {
    var input = TimerArmControlEvidence(
      wakeEntitled: true,
      timer: .present(koid: 10), timerRegistered: true,
      destination: .present(koid: 20), priorArming: false,
      portReachable: true, portReservationAvailable: true)
    mutate(&input)
    return input
  }

  private func arm(
    wake: Bool = false,
    first: UInt64 = 1_000,
    period: UInt64 = 0,
    slack: UInt64 = 900_000,
    schedulingClass: UInt8? = nil,
    now: UInt64 = 100,
    mutate: (inout TimerArmControlEvidence) -> Void = { _ in }
  ) -> TimerArmControlPlan {
    assessTimerArmControlWire(
      wake: wake, first: first, period: period, statedSlack: slack,
      schedulingClass: schedulingClass, now: now,
      evidence: armEvidence(mutate: mutate))
  }

  func testUncoveredWakeSourceRefusesBeforeTimerEvidence() {
    let result = arm(wake: true) {
      $0.wakeEntitled = false
      $0.timer = .wrongType
    }
    XCTAssertEqual(result.outcome, .refused(.notEntitled, replacedPrior: false))
    XCTAssertTrue(result.steps.contains(.proveWakeEntitlement))
    XCTAssertFalse(result.steps.contains(.resolveTimerWithWrite))
  }

  func testTimerAuthorityPrecedesRegistrationAndDestinationEvidence() {
    let result = arm {
      $0.timer = .lackingWrite
      $0.timerRegistered = false
      $0.destination = .wrongType
    }
    XCTAssertEqual(result.outcome, .refused(.accessDenied, replacedPrior: false))
    XCTAssertFalse(result.steps.contains(.proveTimerRegistration))
    XCTAssertFalse(result.steps.contains(.resolveDestinationPortWithWrite))
  }

  func testUnregisteredTimerIsInvalidBeforeDestinationEvidence() {
    let result = arm {
      $0.timerRegistered = false
      $0.destination = .missing
    }
    XCTAssertEqual(result.outcome, .refused(.invalidHandle, replacedPrior: false))
    XCTAssertTrue(result.steps.contains(.proveTimerRegistration))
    XCTAssertFalse(result.steps.contains(.resolveDestinationPortWithWrite))
  }

  func testDeadlineClassForcesZeroSlack() {
    let result = arm(
      first: 10_000, period: 0, slack: 9_999,
      schedulingClass: 6, now: 1_000)
    XCTAssertEqual(
      result.outcome,
      .armed(effectiveSlack: 0, windowEnd: 10_000, replacedPrior: false))
  }

  func testBackgroundSlackCapIsTheSmallerOfTenPercentAndOneSecond() {
    let long = arm(
      first: 30_000_000_000, period: 20_000_000_000,
      slack: 2_000_000_000, schedulingClass: 1, now: 0)
    XCTAssertEqual(
      long.outcome,
      .armed(
        effectiveSlack: 1_000_000_000,
        windowEnd: 31_000_000_000, replacedPrior: false))
    let short = arm(
      first: 1_100_000, period: 1_000_000,
      slack: 500_000, schedulingClass: 1, now: 0)
    XCTAssertEqual(
      short.outcome,
      .armed(
        effectiveSlack: 100_000,
        windowEnd: 1_200_000, replacedPrior: false))
  }

  func testUnknownSchedulingClassUsesTheFixedStandardCap() {
    let result = arm(
      first: 50, period: 0, slack: 8_000_000,
      schedulingClass: 99, now: 100)
    XCTAssertEqual(
      result.outcome,
      .armed(effectiveSlack: 5_000_000, windowEnd: 5_000_050, replacedPrior: false))
  }

  func testWindowEndSaturatesAtUInt64Maximum() {
    let result = arm(
      first: UInt64.max - 10, slack: 1_000,
      schedulingClass: nil, now: 0)
    XCTAssertEqual(
      result.outcome,
      .armed(
        effectiveSlack: 1_000, windowEnd: UInt64.max,
        replacedPrior: false))
  }

  func testReplacementCancelsPriorBeforeReservingTheNewCompletion() {
    let result = arm { $0.priorArming = true }
    XCTAssertEqual(
      result.outcome,
      .armed(effectiveSlack: 900_000, windowEnd: 901_000, replacedPrior: true))
    let disarm = result.steps.firstIndex(of: .disarmPriorArming)
    let cancel = result.steps.firstIndex(of: .completePriorArmingCancelled)
    let reserve = result.steps.firstIndex(of: .reserveDestinationCompletion)
    XCTAssertNotNil(disarm)
    XCTAssertNotNil(cancel)
    XCTAssertNotNil(reserve)
    if let disarm, let cancel, let reserve {
      XCTAssertLessThan(disarm, cancel)
      XCTAssertLessThan(cancel, reserve)
    }
  }

  func testReservationFailureDoesNotRestoreTheReplacedArming() {
    let result = arm {
      $0.priorArming = true
      $0.portReservationAvailable = false
    }
    XCTAssertEqual(result.outcome, .refused(.outOfMemory, replacedPrior: true))
    XCTAssertTrue(result.steps.contains(.completePriorArmingCancelled))
    XCTAssertFalse(result.steps.contains(.publishNewArming))
  }

  func testCancelIdleTimerSucceedsWithoutCompletionEvidence() {
    let result = assessTimerCancelControlWire(
      timer: .present(koid: 10), registered: true, pendingArming: false)
    XCTAssertEqual(result.outcome, .success(cancelled: false))
    XCTAssertEqual(result.steps, [
      .resolveTimerWithWrite, .proveTimerRegistration, .inspectPendingArming,
    ])
  }

  func testCancelPendingTimerPublishesItsOneCancelledCompletion() {
    let result = assessTimerCancelControlWire(
      timer: .present(koid: 10), registered: true, pendingArming: true)
    XCTAssertEqual(result.outcome, .success(cancelled: true))
    XCTAssertEqual(result.steps, [
      .resolveTimerWithWrite, .proveTimerRegistration, .inspectPendingArming,
      .disarmPendingArming, .completeCancelledTimer,
    ])
  }

  func testCancelExactHandleRefusalsPrecedeRegistration() {
    let cases: [(TimerControlHandleEvidence, SyscallErrorCode)] = [
      (.missing, .invalidHandle),
      (.wrongType, .wrongType),
      (.lackingWrite, .accessDenied),
    ]
    for (handle, error) in cases {
      let result = assessTimerCancelControlWire(
        timer: handle, registered: false, pendingArming: true)
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(result.steps, [.resolveTimerWithWrite])
    }
  }
}
