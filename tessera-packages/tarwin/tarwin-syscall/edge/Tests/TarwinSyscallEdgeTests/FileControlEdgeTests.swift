import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class FileControlEdgeTests: XCTestCase {
  private func evidence(
    _ mutate: (inout FileControlMutableEvidence) -> Void = { _ in }
  ) -> FileControlMutableEvidence {
    var evidence = FileControlMutableEvidence()
    mutate(&evidence)
    return evidence
  }

  // MARK: - Submission-capability and reservation order

  func testFileControlPreflightFilePrecedesPortAndOperationEvidence() {
    for (evidenceValue, error) in [
      (FileControlObjectEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = assessFileControlWire(
        operation: .sync,
        evidence: evidence {
          $0.preflightFile = evidenceValue
          $0.preflightPort = .missing
          $0.operationFile = .missing
          $0.reservationHasCapacity = false
        })
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.preflightFileResolution])
    }
  }

  func testFileControlPreflightPortPrecedesBoundaryResolution() {
    for (port, error) in [
      (FileControlPortEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = assessFileControlWire(
        operation: .resize,
        evidence: evidence {
          $0.preflightPort = port
          $0.operationFile = .missing
          $0.reservationHasCapacity = false
        })
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.preflightFileResolution, .preflightPortResolution])
    }
  }

  func testFileControlOperationFileResolutionObservesCloseRace() {
    let plan = assessFileControlWire(
      operation: .allocate,
      evidence: evidence {
        $0.operationFile = .wrongType
        $0.reservationPort = .missing
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(plan.outcome, .refused(.wrongType))
    XCTAssertEqual(
      plan.steps,
      [.preflightFileResolution, .preflightPortResolution, .operationFileResolution])
  }

  func testFileControlReservationReresolvesPortBeforeCapacity() {
    for port in [FileControlPortEvidence.zeroName, .missing] {
      let missing = assessFileControlWire(
        operation: .sync,
        evidence: evidence {
          $0.reservationPort = port
          $0.reservationHasCapacity = false
        })
      XCTAssertEqual(missing.outcome, .refused(.invalidHandle))
      XCTAssertEqual(
        missing.steps,
        [
          .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
          .reserveCompletion,
        ])
    }

    let full = assessFileControlWire(
      operation: .sync,
      evidence: evidence { $0.reservationHasCapacity = false })
    XCTAssertEqual(full.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(
      full.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion,
      ])
  }

  func testFileControlZeroPortPassesPreflightButCannotReserveCompletion() {
    let plan = assessFileControlWire(
      operation: .sync,
      evidence: evidence {
        $0.preflightPort = .zeroName
        $0.reservationPort = .zeroName
      })
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion,
      ])
  }

  // MARK: - Lock ownership

  func testFileLockAcquisitionPublishesSuccessCompletionExactlyOnce() {
    let plan = assessFileControlWire(
      operation: .lock,
      evidence: evidence {
        $0.settleFile = .writebackFailed
        $0.route = .stale
        $0.backend = .failed(31)
        $0.lockStart = .acquired
      })
    XCTAssertEqual(plan.outcome, .submitted(.completion(.success)))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion, .admitFileLock, .publishCompletion,
      ])
  }

  func testFileLockAdmissionFailuresAreCompletionsNotSubmissionRefusals() {
    let full = assessFileControlWire(
      operation: .lock,
      evidence: evidence { $0.lockStart = .tableFull })
    XCTAssertEqual(
      full.outcome,
      .submitted(.completion(.failed(SyscallErrorCode.outOfMemory.rawValue))))

    let invalid = assessFileControlWire(
      operation: .lock,
      evidence: evidence { $0.lockStart = .invalid })
    XCTAssertEqual(
      invalid.outcome,
      .submitted(.completion(.failed(SyscallErrorCode.invalidArgument.rawValue))))
    XCTAssertEqual(full.steps, invalid.steps)
  }

  func testFileLockWaitingKeepsCompletionPendingWithoutCoherenceEvidence() {
    let plan = assessFileControlWire(
      operation: .lock,
      evidence: evidence {
        $0.settleFile = .writebackFailed
        $0.route = .stale
        $0.lockStart = .waiting
      })
    XCTAssertEqual(plan.outcome, .submitted(.pendingLock))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion, .admitFileLock, .leaveCompletionPending,
      ])
  }

  // MARK: - Clone ownership and close races

  func testFileClonePreflightOrderIncludesSourceThenRepeatedPort() {
    let plan = assessFileControlWire(
      operation: .clone,
      evidence: evidence {
        $0.preflightSource = .lackingRights
        $0.preflightSourcePort = .missing
        $0.operationFile = .missing
      })
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution,
        .preflightCloneSourceResolution,
      ])

    let port = assessFileControlWire(
      operation: .clone,
      evidence: evidence { $0.preflightSourcePort = .wrongType })
    XCTAssertEqual(port.outcome, .refused(.wrongType))
    XCTAssertEqual(
      port.steps,
      [
        .preflightFileResolution, .preflightPortResolution,
        .preflightCloneSourceResolution, .preflightClonePortResolution,
      ])
  }

  func testFileCloneSourceCloseRaceAfterReservationIsCompletionEvidence() {
    for (source, error) in [
      (FileControlObjectEvidence.missing, SyscallErrorCode.invalidHandle.rawValue),
      (.wrongType, SyscallErrorCode.wrongType.rawValue),
      (.lackingRights, SyscallErrorCode.accessDenied.rawValue),
    ] {
      let plan = assessFileControlWire(
        operation: .clone,
        evidence: evidence {
          $0.operationSource = source
          $0.settleFile = .writebackFailed
          $0.route = .stale
        })
      XCTAssertEqual(plan.outcome, .submitted(.completion(.failed(error))))
      XCTAssertEqual(
        plan.steps,
        [
          .preflightFileResolution, .preflightPortResolution,
          .preflightCloneSourceResolution, .preflightClonePortResolution,
          .operationFileResolution, .reserveCompletion,
          .operationCloneSourceResolution, .publishCompletion,
        ])
    }
  }

  func testFileCloneSameObjectUsesIdentityNotHandleName() {
    let plan = assessFileControlWire(
      operation: .clone,
      evidence: evidence { $0.sourceSameObject = true })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.completion(.failed(SyscallErrorCode.invalidArgument.rawValue))))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution,
        .preflightCloneSourceResolution, .preflightClonePortResolution,
        .operationFileResolution, .reserveCompletion,
        .operationCloneSourceResolution, .compareCloneObjectIdentity,
        .publishCompletion,
      ])
  }

  // MARK: - Coherence, backing route and completion ownership

  func testFileAllocatePunchZeroCombinationIsCompletionEvidenceAfterReservation() {
    let plan = assessFileControlWire(
      operation: .allocate,
      evidence: evidence {
        $0.allocatePunchZeroCombined = true
        $0.settleFile = .writebackFailed
        $0.route = .stale
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.completion(.failed(SyscallErrorCode.invalidArgument.rawValue))))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion, .validateControlCombination, .publishCompletion,
      ])
  }

  func testFileControlWritebackFailurePrecedesBackingRouteAndCompletesIoFailure() {
    let plan = assessFileControlWire(
      operation: .resize,
      evidence: evidence {
        $0.settleFile = .writebackFailed
        $0.route = .stale
        $0.backend = .failed(31)
      })
    XCTAssertEqual(plan.outcome, .submitted(.completion(.failed(70))))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion, .settleChangedMappings, .publishCompletion,
      ])
  }

  func testFileCloneSettlesDestinationAndSourceBeforeBackingOperation() {
    let plan = assessFileControlWire(
      operation: .clone,
      evidence: evidence {
        $0.settleFile = .settled
        $0.settleSource = .writebackFailed
        $0.backend = .failed(31)
      })
    XCTAssertEqual(plan.outcome, .submitted(.completion(.failed(70))))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution,
        .preflightCloneSourceResolution, .preflightClonePortResolution,
        .operationFileResolution, .reserveCompletion,
        .operationCloneSourceResolution, .compareCloneObjectIdentity,
        .settleChangedMappings, .publishCompletion,
      ])
  }

  func testFileControlStaleBackingIncarnationIsInvalidHandleCompletion() {
    let plan = assessFileControlWire(
      operation: .allocate,
      evidence: evidence {
        $0.route = .stale
        $0.backend = .failed(31)
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.completion(.failed(SyscallErrorCode.invalidHandle.rawValue))))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion, .validateControlCombination, .settleChangedMappings,
        .selectBackingRoute, .publishCompletion,
      ])
  }

  func testFileControlBackendSuccessAndErrorBothUseReservedCompletion() {
    let success = assessFileControlWire(operation: .sync, evidence: evidence())
    XCTAssertEqual(success.outcome, .submitted(.completion(.success)))
    XCTAssertEqual(
      success.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion, .settleChangedMappings, .selectBackingRoute,
        .performControlOperation, .publishCompletion,
      ])

    let failure = assessFileControlWire(
      operation: .resize,
      evidence: evidence {
        $0.route = .serverVolume
        $0.backend = .failed(31)
      })
    XCTAssertEqual(failure.outcome, .submitted(.completion(.failed(31))))
    XCTAssertEqual(failure.steps, success.steps)
  }

  // MARK: - File.unlock

  func testFileUnlockCloseRaceIsInvalidArgumentBeforeLockTableMutation() {
    let preflight = assessFileUnlockWire(
      preflightFile: .missing, operationFile: .wrongType, operationObject: .staleObject,
      unlock: .malformedRange)
    XCTAssertEqual(preflight.outcome, .refused(.invalidHandle))
    XCTAssertEqual(preflight.steps, [.preflightFileResolution])

    let resolved = assessFileUnlockWire(
      preflightFile: .present, operationFile: .wrongType, operationObject: .staleObject,
      unlock: .malformedRange)
    XCTAssertEqual(resolved.outcome, .refused(.wrongType))
    XCTAssertEqual(resolved.steps, [.preflightFileResolution, .operationFileResolution])

    let operation = assessFileUnlockWire(
      preflightFile: .present, operationFile: .present, operationObject: .staleObject,
      unlock: .malformedRange)
    XCTAssertEqual(operation.outcome, .refused(.invalidArgument))
    XCTAssertEqual(operation.steps, [.preflightFileResolution, .operationFileResolution])
  }

  func testFileUnlockMalformedAndSegmentCapacityAreSynchronousRefusals() {
    let malformed = assessFileUnlockWire(
      preflightFile: .present, operationFile: .present, operationObject: .sameObject, unlock: .malformedRange)
    XCTAssertEqual(malformed.outcome, .refused(.invalidArgument))

    let full = assessFileUnlockWire(
      preflightFile: .present, operationFile: .present, operationObject: .sameObject, unlock: .segmentTableFull)
    XCTAssertEqual(full.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(
      malformed.steps,
      [.preflightFileResolution, .operationFileResolution, .mutateLockTable])
    XCTAssertEqual(full.steps, malformed.steps)
  }

  func testFileUnlockFinishesExactlyTheWaitersItGrantedBeforeReturning() {
    let quiet = assessFileUnlockWire(
      preflightFile: .present, operationFile: .present, operationObject: .sameObject, unlock: .released(awakenedWaiters: 0))
    XCTAssertEqual(quiet.outcome, .released(awakenedWaiters: 0))
    XCTAssertEqual(
      quiet.steps,
      [.preflightFileResolution, .operationFileResolution, .mutateLockTable])

    let granting = assessFileUnlockWire(
      preflightFile: .present, operationFile: .present, operationObject: .sameObject, unlock: .released(awakenedWaiters: 2))
    XCTAssertEqual(granting.outcome, .released(awakenedWaiters: 2))
    XCTAssertEqual(
      granting.steps,
      [
        .preflightFileResolution, .operationFileResolution, .mutateLockTable,
        .finishAwakenedWaiters,
      ])
  }

  // MARK: - Waiting-lock cancellation

  func testFileLockCancellationAbsentRegistrationClaimsNothing() {
    let plan = assessFileLockCancellationWire(race: .absent)
    XCTAssertEqual(plan.outcome, .notFound)
    XCTAssertEqual(plan.steps, [.findExactWaitingRegistration])
  }

  func testFileLockCancellationPublishesCancelledOnlyWhenCancellationWins() {
    let cancelled = assessFileLockCancellationWire(race: .cancellationWon)
    XCTAssertEqual(cancelled.outcome, .completedCancelled)
    XCTAssertEqual(
      cancelled.steps,
      [.findExactWaitingRegistration, .claimLockTicketRace, .finishReservedCompletion])
  }

  func testFileLockGrantAheadOfCancellationPublishesSuccess() {
    let granted = assessFileLockCancellationWire(race: .grantWon)
    XCTAssertEqual(granted.outcome, .completedSuccess)
    XCTAssertEqual(
      granted.steps,
      [.findExactWaitingRegistration, .claimLockTicketRace, .finishReservedCompletion])
  }
}
