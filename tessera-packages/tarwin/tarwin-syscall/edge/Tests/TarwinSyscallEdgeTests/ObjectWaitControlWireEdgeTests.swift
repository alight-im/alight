import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ObjectWaitControlWireEdgeTests: XCTestCase {
  private func evidence() -> ObjectWaitBeginEvidence {
    ObjectWaitBeginEvidence(
      pinReserved: true,
      handle: .present(koid: 91),
      pinAttached: true,
      maskAdmittedForObjectKind: true,
      preQueueSignals: 0,
      firstQueueSignals: 0,
      deadlineOpen: true,
      sleeperAndSerialAvailable: true,
      republishedSignals: 0,
      ticketSerial: 17,
      revalidation: .exactGenerationStillNamesObjectWithWait)
  }

  private func begin(
    mask: UInt32 = 0x10,
    mutate: (inout ObjectWaitBeginEvidence) -> Void = { _ in }
  ) -> ObjectWaitBeginPlan {
    var input = evidence()
    mutate(&input)
    return assessObjectWaitBeginWire(mask: mask, evidence: input)
  }

  func testZeroMaskIsMalformedBeforePinReservation() {
    let result = begin(mask: 0) { $0.pinReserved = false }
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(result.steps, [.validateNonzeroMask])
  }

  func testPinReservationPrecedesHandleEvidence() {
    let result = begin {
      $0.pinReserved = false
      $0.handle = .missing
    }
    XCTAssertEqual(result.outcome, .refused(.badState))
    XCTAssertEqual(result.steps, [.validateNonzeroMask, .reserveExactHandlePin])
  }

  func testHandleAndAttachmentFailuresReleaseTheUnblockedPin() {
    for (handle, error) in [
      (ObjectWaitHandleEvidence.missing, SyscallErrorCode.invalidHandle),
      (.lackingRights, .accessDenied),
    ] {
      let result = begin { $0.handle = handle }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(2)), [.resolveObjectWithWait, .releaseUnblockedPin])
    }

    let attach = begin { $0.pinAttached = false }
    XCTAssertEqual(attach.outcome, .refused(.badState))
    XCTAssertEqual(
      Array(attach.steps.suffix(2)), [.attachObjectReferenceToPin, .releaseUnblockedPin])
  }

  func testKindSpecificMaskRefusalPrecedesSignalEvaluation() {
    let result = begin {
      $0.maskAdmittedForObjectKind = false
      $0.preQueueSignals = 0x10
    }
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertFalse(result.steps.contains(.sampleObjectSignalsBeforeQueue))
    XCTAssertEqual(
      Array(result.steps.suffix(2)), [.validateMaskAgainstObjectKind, .releaseUnblockedPin])
  }

  func testImmediatePreQueueSatisfactionReturnsThatExactSample() {
    let result = begin {
      $0.preQueueSignals = 0x30
      $0.firstQueueSignals = 0
    }
    XCTAssertEqual(result.outcome, .ready(signals: 0x30))
    XCTAssertFalse(result.steps.contains(.sampleObjectSignalsInQueue))
    XCTAssertEqual(result.steps.last, .releaseUnblockedPin)
  }

  func testFirstInQueueSampleClosesPublicationBeforeDeadlineEvidence() {
    let result = begin {
      $0.firstQueueSignals = 0x10
      $0.deadlineOpen = false
    }
    XCTAssertEqual(result.outcome, .ready(signals: 0x10))
    XCTAssertTrue(result.steps.contains(.sampleObjectSignalsInQueue))
    XCTAssertFalse(result.steps.contains(.inspectDeadline))
    XCTAssertFalse(result.steps.contains(.appendWaiter))
  }

  func testExpiredDeadlineReleasesPinWithoutAQueueSlot() {
    let result = begin { $0.deadlineOpen = false }
    XCTAssertEqual(result.outcome, .refused(.timeout))
    XCTAssertTrue(result.steps.contains(.inspectDeadline))
    XCTAssertFalse(result.steps.contains(.inspectSleeperAndSerial))
    XCTAssertEqual(result.steps.last, .releaseUnblockedPin)
  }

  func testSleeperFailureReleasesPinAfterDeadlineEvidence() {
    let result = begin { $0.sleeperAndSerialAvailable = false }
    XCTAssertEqual(result.outcome, .refused(.badState))
    XCTAssertEqual(
      Array(result.steps.suffix(2)), [.inspectSleeperAndSerial, .releaseUnblockedPin])
    XCTAssertFalse(result.steps.contains(.appendWaiter))
  }

  func testSecondQueueSampleRetractsBeforeReturningItsExactPublication() {
    let result = begin { $0.republishedSignals = 0x10 }
    XCTAssertEqual(result.outcome, .ready(signals: 0x10))
    XCTAssertEqual(
      Array(result.steps.suffix(3)),
      [
        .republishObjectSignalsInQueue, .retractUnpublishedWaiter,
        .releaseUnblockedPin,
      ])
    XCTAssertFalse(result.steps.contains(.publishSchedulerBlock))
  }

  func testBlockedWaitPublishesSchedulerBlockBeforeExactHandleRevalidation() {
    let result = begin()
    XCTAssertEqual(
      result.outcome, .blocked(ticketSerial: 17, cancellationPublishedBeforePark: false))
    XCTAssertEqual(
      Array(result.steps.suffix(3)),
      [
        .publishSchedulerBlock, .revalidateExactHandlePin,
      ].prependedForObjectWaitTest(with: .republishObjectSignalsInQueue))
    XCTAssertFalse(result.steps.contains(.releaseUnblockedPin))
  }

  func testFailedPublicationRevalidationCancelsTicketButBeginStillReturnsIt() {
    for revalidation in [
      ObjectWaitPinRevalidationEvidence.pinCancelled, .generationNoLongerExact,
    ] {
      let result = begin { $0.revalidation = revalidation }
      XCTAssertEqual(
        result.outcome, .blocked(ticketSerial: 17, cancellationPublishedBeforePark: true))
      XCTAssertEqual(
        Array(result.steps.suffix(3)),
        [
          .publishSchedulerBlock, .revalidateExactHandlePin,
          .publishWaitCancellation,
        ])
    }
  }

  func testTerminalCompletionReleasesPinBeforeMappingEveryReason() {
    for (end, outcome) in [
      (ObjectWaitEndEvidence.timeout, ObjectWaitCompletionOutcome.refused(.timeout)),
      (.cancelled, .refused(.cancelled)),
    ] {
      let result = assessObjectWaitCompletionWire(end: end, wakeSnapshot: 0x10)
      XCTAssertEqual(result.outcome, outcome)
      XCTAssertEqual(
        result.steps,
        [.consumeTerminalWaitEnd, .releaseExactObjectPin, .mapTerminalReason])
    }
  }

  func testWokenCompletionUsesTheRetainedPublicationNeverAResample() {
    let result = assessObjectWaitCompletionWire(end: .woken, wakeSnapshot: 0x30)
    XCTAssertEqual(result.outcome, .ready(signals: 0x30))
    XCTAssertEqual(
      result.steps,
      [
        .consumeTerminalWaitEnd, .releaseExactObjectPin, .mapTerminalReason,
        .readWakePublicationSnapshot,
      ])

    let missing = assessObjectWaitCompletionWire(end: .woken, wakeSnapshot: nil)
    XCTAssertEqual(missing.outcome, .refused(.badState))
  }
}

extension Array {
  fileprivate func prependedForObjectWaitTest(with element: Element) -> [Element] {
    [element] + self
  }
}
