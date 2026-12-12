import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ObjectWaitAsyncControlWireEdgeTests: XCTestCase {
  private func evidence() -> ObjectWaitAsyncArmEvidence {
    ObjectWaitAsyncArmEvidence(
      object: .present(koid: 91),
      maskAdmittedForObjectKind: true,
      port: .present(koid: 77),
      registration: .registered,
      route: .admitted,
      exactGenerationStillPublished: true,
      observerSlotAndSerialAvailable: true,
      portCompletionReservationAvailable: true,
      currentSignals: 0)
  }

  private func arm(
    mask: UInt32 = 0x10,
    mode: ObjectWaitAsyncWireMode = .once,
    mutate: (inout ObjectWaitAsyncArmEvidence) -> Void = { _ in }
  ) -> ObjectWaitAsyncArmPlan {
    var input = evidence()
    mutate(&input)
    return assessObjectWaitAsyncArmWire(
      mask: mask, mode: mode, portToken: 7700, key: 44, evidence: input)
  }

  private func observer(
    mode: ObjectWaitAsyncWireMode = .repeating,
    mask: UInt32 = 0x10,
    observed: UInt32 = 0,
    pending: UInt32 = 0,
    inFlight: Bool = false,
    armed: Bool = true,
    portToken: UInt64 = 7700,
    key: UInt64 = 44
  ) -> ObjectWaitAsyncObserverWireState {
    ObjectWaitAsyncObserverWireState(
      mode: mode, mask: mask, observed: observed, pending: pending,
      completionInFlight: inFlight, armed: armed,
      portToken: portToken, key: key)
  }

  func testObjectCapabilityRefusalsPrecedeDestinationPortEvidence() {
    for (object, error) in [
      (ObjectWaitAsyncObjectEvidence.missing, SyscallErrorCode.invalidHandle),
      (.lackingWait, .accessDenied),
    ] {
      let result = arm {
        $0.object = object
        $0.port = .missing
      }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(result.steps, [.validateFixedMaskAndOption, .resolveObjectWithWait])
      XCTAssertNil(result.observer)
    }
  }

  func testObjectKindMaskRefusalPrecedesDestinationPortEvidence() {
    let result = arm {
      $0.maskAdmittedForObjectKind = false
      $0.port = .missing
    }
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      result.steps,
      [.validateFixedMaskAndOption, .resolveObjectWithWait, .validateMaskAgainstObjectKind])
  }

  func testDestinationPortAuthorityIsExactBeforeObjectMachinery() {
    for (port, error) in [
      (ObjectWaitAsyncPortEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingWrite, .accessDenied),
    ] {
      let result = arm {
        $0.port = port
        $0.registration = .missingObjectRegistration
      }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        result.steps,
        [
          .validateFixedMaskAndOption, .resolveObjectWithWait,
          .validateMaskAgainstObjectKind, .resolveDestinationPortWithWrite,
        ])
    }
  }

  func testObserverRegistrationCorruptionReleasesThePortPinBeforeTheObjectLock() {
    for registration in [
      ObjectWaitAsyncRegistrationEvidence.missingObjectRegistration,
      .mismatchedObjectRegistration,
    ] {
      let result = arm { $0.registration = registration }
      XCTAssertEqual(result.outcome, .refused(.internal))
      XCTAssertEqual(
        Array(result.steps.suffix(3)),
        [.selectRegisteredObjectObserverState, .unpinDestinationPort].prependedForWaitAsyncTest(
          with: .pinDestinationPort))
      XCTAssertFalse(result.steps.contains(.enterExactObjectLock))
      XCTAssertFalse(result.steps.contains(.reserveExactRevocationRoute))
    }
  }

  func testMissingRouterIsDiscoveredInsideTheObjectLockWithoutRouteEvidence() {
    let result = arm { $0.registration = .missingRouter }
    XCTAssertEqual(result.outcome, .refused(.internal))
    XCTAssertEqual(
      Array(result.steps.suffix(5)),
      [
        .pinDestinationPort, .selectRegisteredObjectObserverState,
        .enterExactObjectLock, .leaveExactObjectLock, .unpinDestinationPort,
      ])
    XCTAssertFalse(result.steps.contains(.reserveExactRevocationRoute))
  }

  func testRouteCapacityIsOutOfMemoryAndConsumesNoObserverOrPortStorage() {
    let result = arm { $0.route = .capacity }
    XCTAssertEqual(result.outcome, .refused(.outOfMemory))
    XCTAssertTrue(result.steps.contains(.reserveExactRevocationRoute))
    XCTAssertFalse(result.steps.contains(.rollbackRevocationRoute))
    XCTAssertFalse(result.steps.contains(.inspectObserverSlotAndSerial))
    XCTAssertFalse(result.steps.contains(.reservePortCompletion))
    XCTAssertEqual(
      Array(result.steps.suffix(2)), [.leaveExactObjectLock, .unpinDestinationPort])
  }

  func testRevocationRouteCorruptionIsInternalBeforeGenerationEvidence() {
    for route in [ObjectWaitAsyncRouteEvidence.objectMismatch, .invalid] {
      let result = arm {
        $0.route = route
        $0.exactGenerationStillPublished = false
      }
      XCTAssertEqual(result.outcome, .refused(.internal))
      XCTAssertFalse(result.steps.contains(.revalidateExactHandleGeneration))
    }
  }

  func testCloseBeforePublicationRollsBackRouteBeforeUnlockAndUnpin() {
    let result = arm { $0.exactGenerationStillPublished = false }
    XCTAssertEqual(result.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      Array(result.steps.suffix(4)),
      [
        .rollbackRevocationRoute, .leaveExactObjectLock,
        .unpinDestinationPort,
      ].prependedForWaitAsyncTest(with: .revalidateExactHandleGeneration))
    XCTAssertFalse(result.steps.contains(.inspectObserverSlotAndSerial))
  }

  func testObserverCapacityRollbackLeavesPortCompletionUntouched() {
    let result = arm { $0.observerSlotAndSerialAvailable = false }
    XCTAssertEqual(result.outcome, .refused(.outOfMemory))
    XCTAssertTrue(result.steps.contains(.inspectObserverSlotAndSerial))
    XCTAssertFalse(result.steps.contains(.reservePortCompletion))
    XCTAssertEqual(
      Array(result.steps.suffix(3)),
      [.rollbackRevocationRoute, .leaveExactObjectLock, .unpinDestinationPort])
  }

  func testPortReservationCapacityRollbackLeavesNoHalfPublishedObserver() {
    let result = arm { $0.portCompletionReservationAvailable = false }
    XCTAssertEqual(result.outcome, .refused(.outOfMemory))
    XCTAssertTrue(result.steps.contains(.reservePortCompletion))
    XCTAssertFalse(result.steps.contains(.publishObserver))
    XCTAssertEqual(
      Array(result.steps.suffix(3)),
      [.rollbackRevocationRoute, .leaveExactObjectLock, .unpinDestinationPort])
  }

  func testZeroMaskIsValidAndOccupiesACancellableObserver() {
    let result = arm(mask: 0, mode: .repeating) { $0.currentSignals = 0xffff_ffff }
    XCTAssertEqual(result.outcome, .armed(deliveredSignals: nil))
    XCTAssertNotNil(result.observer)
    XCTAssertEqual(result.observer?.mask, 0)
    XCTAssertEqual(result.observer?.armed, true)
    XCTAssertEqual(result.observer?.completionInFlight, false)
  }

  func testUnsatisfiedOnceAndEdgeArmWithoutDelivery() {
    for mode in [ObjectWaitAsyncWireMode.once, .edge] {
      let result = arm(mode: mode) { $0.currentSignals = 0x10 }
      XCTAssertEqual(result.outcome, .armed(deliveredSignals: nil))
      XCTAssertEqual(result.observer?.mode, mode)
      XCTAssertEqual(result.observer?.completionInFlight, false)
      if mode == .edge {
        XCTAssertEqual(result.observer?.observed, 0x10)
      } else {
        XCTAssertEqual(result.observer?.observed, 0)
      }
    }
  }

  func testImmediatelySatisfiedOnceSettlesRouteBeforeDeliveryAndUnpins() {
    let result = arm(mode: .once) { $0.currentSignals = 0x30 }
    XCTAssertEqual(result.outcome, .completed(signals: 0x30))
    XCTAssertNil(result.observer)
    XCTAssertEqual(
      Array(result.steps.suffix(6)),
      [
        .removeSatisfiedOnceObserver, .settleTerminalObserverRoute,
        .deliverArmCompletion, .leaveExactObjectLock, .unpinDestinationPort,
      ].prependedForWaitAsyncTest(with: .sampleObjectSignalsAtArm))
  }

  func testImmediatelySatisfiedRepeatStaysArmedWithOneCompletionInFlight() {
    let result = arm(mode: .repeating) { $0.currentSignals = 0x30 }
    XCTAssertEqual(result.outcome, .armed(deliveredSignals: 0x30))
    XCTAssertEqual(result.observer?.armed, true)
    XCTAssertEqual(result.observer?.completionInFlight, true)
    XCTAssertFalse(result.steps.contains(.settleTerminalObserverRoute))
    XCTAssertFalse(result.steps.contains(.unpinDestinationPort))
  }

  func testPublicationVisitsObserversInArmingOrderAndTerminatesOnce() {
    let first = observer(mode: .once, mask: 0x10, portToken: 1, key: 10)
    let second = observer(mode: .repeating, mask: 0x10, portToken: 2, key: 20)
    let result = assessObjectWaitAsyncPublicationWire(
      observers: [first, second], publishedSignals: 0x10)
    XCTAssertEqual(result.completions.map(\.observerIndex), [0, 1])
    XCTAssertEqual(result.completions.map(\.signals), [0x10, 0x10])
    XCTAssertEqual(result.completions.map(\.terminal), [true, false])
    XCTAssertFalse(result.observers[0].armed)
    XCTAssertTrue(result.observers[1].armed)
    XCTAssertTrue(result.observers[1].completionInFlight)
  }

  func testRepeatingPublicationIsConsumptionGated() {
    let state = observer(mode: .repeating, inFlight: true)
    let result = assessObjectWaitAsyncPublicationWire(
      observers: [state], publishedSignals: 0x10)
    XCTAssertTrue(result.completions.isEmpty)
    XCTAssertTrue(result.observers[0].completionInFlight)
  }

  func testEdgePublicationReportsOnlyRisesAndAccumulatesBehindTheGate() {
    let state = observer(mode: .edge, mask: 0x33, observed: 0x01, inFlight: true)
    let result = assessObjectWaitAsyncPublicationWire(
      observers: [state], publishedSignals: 0x03)
    XCTAssertTrue(result.completions.isEmpty)
    XCTAssertEqual(result.observers[0].pending, 0x02)
    XCTAssertEqual(result.observers[0].observed, 0x03)
    XCTAssertTrue(result.steps.contains(.accumulatePendingEdge(0)))

    let cleared = assessObjectWaitAsyncPublicationWire(
      observers: result.observers, publishedSignals: 0x01)
    XCTAssertEqual(cleared.observers[0].pending, 0x02)
    XCTAssertEqual(cleared.observers[0].observed, 0x01)
  }

  func testEdgeAcknowledgementPublishesExactlyThePendingUnion() {
    let state = observer(mode: .edge, mask: 0x33, observed: 0x01, pending: 0x22, inFlight: true)
    let result = assessObjectWaitAsyncCompletionTakenWire(
      observer: state, currentSignals: 0, observerIndex: 3)
    XCTAssertEqual(result.outcome, .acknowledged(delivered: true))
    XCTAssertEqual(result.completion?.signals, 0x22)
    XCTAssertEqual(result.completion?.observerIndex, 3)
    XCTAssertEqual(result.completion?.terminal, false)
    XCTAssertEqual(result.observer.pending, 0)
    XCTAssertTrue(result.observer.completionInFlight)
  }

  func testRepeatingAcknowledgementReevaluatesTheLiveLevel() {
    let state = observer(mode: .repeating, mask: 0x30, inFlight: true)
    let clear = assessObjectWaitAsyncCompletionTakenWire(
      observer: state, currentSignals: 0x01)
    XCTAssertEqual(clear.outcome, .acknowledged(delivered: false))
    XCTAssertNil(clear.completion)
    XCTAssertFalse(clear.observer.completionInFlight)

    let asserted = assessObjectWaitAsyncCompletionTakenWire(
      observer: state, currentSignals: 0x20)
    XCTAssertEqual(asserted.outcome, .acknowledged(delivered: true))
    XCTAssertEqual(asserted.completion?.signals, 0x20)
    XCTAssertTrue(asserted.observer.completionInFlight)
  }

  func testStaleAcknowledgementsMutateNothing() {
    for state in [
      observer(mode: .once, inFlight: true),
      observer(mode: .repeating, inFlight: false),
      observer(mode: .repeating, inFlight: true, armed: false),
    ] {
      let result = assessObjectWaitAsyncCompletionTakenWire(
        observer: state, currentSignals: 0xffff_ffff)
      XCTAssertEqual(result.outcome, .stale)
      XCTAssertEqual(result.observer, state)
      XCTAssertNil(result.completion)
      XCTAssertEqual(result.steps, [.validateLiveCompletionInFlight])
    }
  }

  func testCancellationWithoutCompletionUsesTheReservedPortCompletionAsCancelled() {
    let result = assessObjectWaitAsyncCancellationWire(
      observer: observer(mode: .repeating, inFlight: false))
    XCTAssertTrue(result.cancellationCompletion)
    XCTAssertEqual(
      result.steps,
      [
        .cancelExactObserver, .settleObserverRevocationRoute,
        .releasePortReservationAsCancellation, .unpinDestinationPort,
      ])
    XCTAssertFalse(result.observer.armed)
  }

  func testCancellationWithCompletionInFlightNeverSynthesizesADuplicateTerminalPacket() {
    let result = assessObjectWaitAsyncCancellationWire(
      observer: observer(mode: .edge, pending: 0x20, inFlight: true))
    XCTAssertFalse(result.cancellationCompletion)
    XCTAssertEqual(
      result.steps,
      [
        .cancelExactObserver, .settleObserverRevocationRoute,
        .keepInFlightCompletionAsTerminalEvidence, .unpinDestinationPort,
      ])
    XCTAssertFalse(result.observer.armed)
    XCTAssertFalse(result.observer.completionInFlight)
  }
}

extension Array {
  fileprivate func prependedForWaitAsyncTest(with element: Element) -> [Element] {
    [element] + self
  }
}
