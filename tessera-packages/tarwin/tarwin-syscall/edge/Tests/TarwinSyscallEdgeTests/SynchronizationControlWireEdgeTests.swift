import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class SynchronizationControlWireEdgeTests: XCTestCase {
  private func waiter(
    _ width: SyncWaitWidthControl = .bits32,
    object: Bool = false,
    matching: Bool = true
  ) -> SyncQueuedWaiterEvidence {
    SyncQueuedWaiterEvidence(width: width, objectWait: object, matchesSource: matching)
  }

  private func requeueEvidence(
    waiters: [SyncQueuedWaiterEvidence]
  ) -> SyncRequeueControlEvidence {
    SyncRequeueControlEvidence(
      sourcePin: .readable, targetPin: .readable,
      physicalKeysDistinct: true, targetNaturallyAligned64: true,
      targetOwner: 9191, waiters: waiters)
  }

  func testWakePinFaultPrecedesQueueEvidence() {
    let result = assessSyncWakeControlWire(
      count: 1, pin: .faulted, waiters: [waiter()])
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(result.steps, [.validateFixedOperands, .pinWaitWord])
    XCTAssertEqual(result.selected, [false])
  }

  func testWakeZeroCountStillPinsAndIdentifiesTheQueue() {
    let result = assessSyncWakeControlWire(
      count: 0, pin: .readable, waiters: [waiter()])
    XCTAssertEqual(result.outcome, .success(woken: 0))
    XCTAssertEqual(result.selected, [false])
    XCTAssertEqual(
      result.steps,
      [
        .validateFixedOperands, .pinWaitWord, .enterBucketCriticalSection,
        .selectExactFIFOWaiters, .leaveBucketCriticalSection, .unpinWaitWord,
      ])
  }

  func testWakeSelectsOnlyPhysicalWaitersInFIFOOrder() {
    let result = assessSyncWakeControlWire(
      count: 2,
      pin: .readable,
      waiters: [
        waiter(object: true),
        waiter(matching: false),
        waiter(),
        waiter(.bits64),
        waiter(),
      ])
    XCTAssertEqual(result.outcome, .success(woken: 2))
    XCTAssertEqual(result.selected, [false, false, true, true, false])
    XCTAssertEqual(
      result.steps.filter {
        if case .publishWakeup = $0 { return true }
        return false
      },
      [.publishWakeup(2), .publishWakeup(3)])
  }

  func testRequeuePinningIsSourceThenTargetWithReverseRelease() {
    var input = requeueEvidence(waiters: [waiter()])
    input.sourcePin = .faulted
    let source = assessSyncRequeueControlWire(
      wakeCount: 1, moveCount: 1, evidence: input)
    XCTAssertEqual(source.outcome, .refused(.invalidArgument))
    XCTAssertEqual(source.steps, [.validateFixedOperands, .pinSourceWord])

    input.sourcePin = .readable
    input.targetPin = .faulted
    let target = assessSyncRequeueControlWire(
      wakeCount: 1, moveCount: 1, evidence: input)
    XCTAssertEqual(target.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      target.steps,
      [.validateFixedOperands, .pinSourceWord, .pinTargetWord, .unpinSourceWord])
  }

  func testPhysicalAliasingIsAtomicQueueEvidence() {
    var input = requeueEvidence(waiters: [waiter()])
    input.physicalKeysDistinct = false
    let result = assessSyncRequeueControlWire(
      wakeCount: 1, moveCount: 1, evidence: input)
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(result.mutations, [.leftQueued])
    XCTAssertEqual(
      Array(result.steps.suffix(3)),
      [.leaveOrderedBucketCriticalSection, .unpinTargetWord, .unpinSourceWord])
    XCTAssertFalse(result.steps.contains(.validateExactMoveSelection))
  }

  func testRequeueValidationIgnoresObjectsAndWaitersOutsideExactMoveSelection() {
    let input = requeueEvidence(waiters: [
      waiter(.bits64, object: true),
      waiter(.bits64, matching: false),
      waiter(.bits64),
      waiter(.bits64),
    ])
    let result = assessSyncRequeueControlWire(
      wakeCount: 0, moveCount: 1, evidence: input)
    XCTAssertEqual(result.outcome, .success(woken: 0, moved: 1))
    XCTAssertEqual(
      result.validation,
      [.outsideSelection, .outsideSelection, .move, .outsideSelection])
    XCTAssertEqual(result.mutations[2], .moved(newOwner: 0))
    XCTAssertFalse(result.targetOwnerSampled)
  }

  func testIncompatibleWideMoveFailsBeforeAnyWakeOrMove() {
    var input = requeueEvidence(waiters: [
      waiter(), waiter(.bits64), waiter(.bits64),
    ])
    input.targetNaturallyAligned64 = false
    let result = assessSyncRequeueControlWire(
      wakeCount: 1, moveCount: 1, evidence: input)
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(result.validation, [.wake, .invalidWideMove, .outsideSelection])
    XCTAssertEqual(result.mutations, Array(repeating: .leftQueued, count: 3))
    XCTAssertFalse(result.steps.contains(.wakeSelectedFIFO))
    XCTAssertFalse(result.steps.contains(.moveSelectedFIFO))
  }

  func testWideWaitersOutsideTheExactMoveSelectionDoNotConstrainTargetWidth() {
    var input = requeueEvidence(waiters: [
      waiter(.bits64), waiter(), waiter(.bits64),
    ])
    input.targetNaturallyAligned64 = false
    let result = assessSyncRequeueControlWire(
      wakeCount: 1, moveCount: 1, evidence: input)
    XCTAssertEqual(result.outcome, .success(woken: 1, moved: 1))
    XCTAssertEqual(result.validation, [.wake, .move, .outsideSelection])
    XCTAssertEqual(result.mutations[0], .woken)
    XCTAssertEqual(result.mutations[1], .moved(newOwner: 9191))
    XCTAssertEqual(result.mutations[2], .leftQueued)
  }

  func testValidRequeueWakesBeforeMovingAndSamplesTargetOwnerOnce() {
    let input = requeueEvidence(waiters: [
      waiter(), waiter(), waiter(.bits64), waiter(),
    ])
    let result = assessSyncRequeueControlWire(
      wakeCount: 1, moveCount: 2, evidence: input)
    XCTAssertEqual(result.outcome, .success(woken: 1, moved: 2))
    XCTAssertEqual(result.mutations, [
      .woken, .moved(newOwner: 9191), .moved(newOwner: 0), .leftQueued,
    ])
    XCTAssertTrue(result.targetOwnerSampled)
    let wakeIndex = result.steps.firstIndex(of: .wakeSelectedFIFO)
    let sampleIndex = result.steps.firstIndex(of: .sampleTargetOwnerOnce)
    let moveIndex = result.steps.firstIndex(of: .moveSelectedFIFO)
    XCTAssertNotNil(wakeIndex)
    XCTAssertNotNil(sampleIndex)
    XCTAssertNotNil(moveIndex)
    if let wakeIndex, let sampleIndex, let moveIndex {
      XCTAssertLessThan(wakeIndex, sampleIndex)
      XCTAssertLessThan(sampleIndex, moveIndex)
    }
  }

  func testAllWideMovesNeverSampleTargetOwner() {
    let input = requeueEvidence(waiters: [waiter(.bits64), waiter(.bits64)])
    let result = assessSyncRequeueControlWire(
      wakeCount: 0, moveCount: 2, evidence: input)
    XCTAssertEqual(result.outcome, .success(woken: 0, moved: 2))
    XCTAssertFalse(result.targetOwnerSampled)
    XCTAssertFalse(result.steps.contains(.sampleTargetOwnerOnce))
    XCTAssertEqual(result.mutations, [
      .moved(newOwner: 0), .moved(newOwner: 0),
    ])
  }

  func testZeroMoveCountDoesNotSuppressTheLeadingWakeSelection() {
    let input = requeueEvidence(waiters: [waiter(), waiter()])
    let result = assessSyncRequeueControlWire(
      wakeCount: 2, moveCount: 0, evidence: input)
    XCTAssertEqual(result.outcome, .success(woken: 2, moved: 0))
    XCTAssertEqual(result.validation, [.wake, .wake])
    XCTAssertEqual(result.mutations, [.woken, .woken])
  }

  func testZeroCountsStillPinAndLockButPerformNoSelection() {
    let input = requeueEvidence(waiters: [waiter()])
    let result = assessSyncRequeueControlWire(
      wakeCount: 0, moveCount: 0, evidence: input)
    XCTAssertEqual(result.outcome, .success(woken: 0, moved: 0))
    XCTAssertEqual(result.validation, [.outsideSelection])
    XCTAssertEqual(result.mutations, [.leftQueued])
    XCTAssertTrue(result.steps.contains(.enterOrderedBucketCriticalSection))
    XCTAssertFalse(result.steps.contains(.wakeSelectedFIFO))
    XCTAssertFalse(result.steps.contains(.moveSelectedFIFO))
  }

  private func waitEvidence(
    mutate: (inout SyncWaitControlEvidence) -> Void = { _ in }
  ) -> SyncWaitControlEvidence {
    var input = SyncWaitControlEvidence(
      pin: .readable, loadedValue: 44, expected: 44,
      deadlineOpen: true, sleeperAndSerialAvailable: true,
      ticketSerial: 9)
    mutate(&input)
    return input
  }

  func testSyncWaitPinFaultHasNoPinReleaseOrQueueEvidence() {
    let result = assessSyncWaitControlWire(
      evidence: waitEvidence { $0.pin = .faulted })
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(result.steps, [.validateFixedOperands, .pinWaitWord])
  }

  func testSyncWaitMismatchPrecedesDeadlineEvidence() {
    let result = assessSyncWaitControlWire(
      evidence: waitEvidence {
        $0.loadedValue = 45
        $0.deadlineOpen = false
      })
    XCTAssertEqual(result.outcome, .refused(.badState))
    XCTAssertTrue(result.steps.contains(.atomicLoadExpectedWord))
    XCTAssertFalse(result.steps.contains(.sampleDeadlineInQueue))
    XCTAssertEqual(
      Array(result.steps.suffix(2)), [.leaveBucketCriticalSection, .unpinWaitWord])
  }

  func testSyncWaitDeadlinePrecedesSleeperEvidence() {
    let result = assessSyncWaitControlWire(
      evidence: waitEvidence {
        $0.deadlineOpen = false
        $0.sleeperAndSerialAvailable = false
      })
    XCTAssertEqual(result.outcome, .refused(.timeout))
    XCTAssertTrue(result.steps.contains(.sampleDeadlineInQueue))
    XCTAssertFalse(result.steps.contains(.claimSleeperSlotAndSerial))
  }

  func testSyncWaitBlockedPublicationIsOneAtomicQueueEdge() {
    let result = assessSyncWaitControlWire(evidence: waitEvidence())
    XCTAssertEqual(result.outcome, .blocked(ticketSerial: 9))
    XCTAssertEqual(
      result.steps,
      [
        .validateFixedOperands, .pinWaitWord, .enterBucketCriticalSection,
        .atomicLoadExpectedWord, .sampleDeadlineInQueue,
        .claimSleeperSlotAndSerial,
        .appendWaiterFIFO, .publishSchedulerBlock,
        .leaveBucketCriticalSection, .unpinWaitWord,
      ])
  }

  func testSyncWaitSleeperFailureLeavesNoPublishedWaiter() {
    let result = assessSyncWaitControlWire(
      evidence: waitEvidence { $0.sleeperAndSerialAvailable = false })
    XCTAssertEqual(result.outcome, .refused(.badState))
    XCTAssertTrue(result.steps.contains(.claimSleeperSlotAndSerial))
    XCTAssertFalse(result.steps.contains(.appendWaiterFIFO))
    XCTAssertFalse(result.steps.contains(.publishSchedulerBlock))
  }
}
