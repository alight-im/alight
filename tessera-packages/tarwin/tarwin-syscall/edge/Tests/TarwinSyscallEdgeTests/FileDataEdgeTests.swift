import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class FileDataEdgeTests: XCTestCase {
  private func evidence(
    _ mutate: (inout FileDataMutableEvidence) -> Void = { _ in }
  ) -> FileDataMutableEvidence {
    var evidence = FileDataMutableEvidence()
    mutate(&evidence)
    return evidence
  }

  private let reservationPrefix: [FileDataStep] = [
    .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
    .reserveCompletion,
  ]

  private let backingPrefix: [FileDataStep] = [
    .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
    .reserveCompletion, .settleChangedMappings, .selectBackingRoute,
  ]

  // MARK: - Capability and completion-reservation ownership

  func testFileDataPreflightFilePrecedesPortAndOperationEvidence() {
    let plan = assessFileDataWire(
      operation: .read,
      evidence: evidence {
        $0.preflightFile = .lackingRights
        $0.preflightPort = .missing
        $0.operationFile = .missing
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.preflightFileResolution])
  }

  func testFileDataPreflightPortAndCloseRacePrecedeReservation() {
    let port = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.preflightPort = .wrongType
        $0.operationFile = .missing
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(port.outcome, .refused(.wrongType))
    XCTAssertEqual(port.steps, [.preflightFileResolution, .preflightPortResolution])

    let operation = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.operationFile = .missing
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(operation.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      operation.steps,
      [.preflightFileResolution, .preflightPortResolution, .operationFileResolution])
  }

  func testFileDataZeroPortPassesPreflightButCannotReserveCompletion() {
    let plan = assessFileDataWire(
      operation: .read,
      evidence: evidence {
        $0.preflightPort = .zeroName
        $0.reservationPort = .zeroName
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(plan.steps, reservationPrefix)
  }

  func testFileDataReservationCapacityIsTheSubmissionBoundary() {
    let plan = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.reservationHasCapacity = false
        $0.settleFile = .writebackFailed
        $0.route = .stale
        $0.writeScatter = .copyFailed
      })
    XCTAssertEqual(plan.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(plan.steps, reservationPrefix)
  }

  // MARK: - Coherence and backing incarnation order

  func testFileDataWritebackFailurePrecedesRouteAndScatterMemory() {
    let plan = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.settleFile = .writebackFailed
        $0.route = .stale
        $0.writeScatter = .copyFailed
      })
    XCTAssertEqual(plan.outcome, .submitted(.failed(70)))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .reserveCompletion, .settleChangedMappings, .publishCompletion,
      ])
  }

  func testFileDataStaleBackingPrecedesScatterListAndPayloadMemory() {
    let write = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.route = .stale
        $0.writeScatter = .copyFailed
      })
    XCTAssertEqual(
      write.outcome,
      .submitted(.failed(SyscallErrorCode.invalidHandle.rawValue)))
    XCTAssertEqual(write.steps, backingPrefix + [.publishCompletion])

    let read = assessFileDataWire(
      operation: .read,
      evidence: evidence {
        $0.route = .stale
        $0.readScatter = .entryCopyFailed
      })
    XCTAssertEqual(read.outcome, write.outcome)
    XCTAssertEqual(read.steps, write.steps)
  }

  // MARK: - Write scatter-list ownership

  func testFileWriteScatterListCopyFailureIsCompletionEvidenceBeforeEntryValidation() {
    for failure in [FileWriteScatterEvidence.scratchTooSmall, .copyFailed] {
      let plan = assessFileDataWire(
        operation: .write,
        evidence: evidence {
          $0.writeScatter = failure
          $0.transfer = .failed(.init(error: 31))
        })
      XCTAssertEqual(
        plan.outcome,
        .submitted(.failed(SyscallErrorCode.invalidArgument.rawValue)))
      XCTAssertEqual(plan.steps, backingPrefix + [.copyWriteScatterList, .publishCompletion])
    }
  }

  func testFileWriteCopiedEntriesValidateBeforePayloadTransfer() {
    let invalid = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.writeScatter = .entryOutsideUserRange
        $0.transfer = .failed(.init(error: 31))
      })
    XCTAssertEqual(
      invalid.outcome,
      .submitted(.failed(SyscallErrorCode.invalidArgument.rawValue)))
    XCTAssertEqual(
      invalid.steps,
      backingPrefix + [
        .copyWriteScatterList, .validateWriteScatterEntries, .publishCompletion,
      ])

    for overflow in [FileWriteScatterEvidence.totalOverflow, .totalBeyondIntMax] {
      let plan = assessFileDataWire(
        operation: .write,
        evidence: evidence { $0.writeScatter = overflow })
      XCTAssertEqual(
        plan.outcome,
        .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
      XCTAssertEqual(plan.steps, invalid.steps)
    }
  }

  func testServerWriteHasNoNativeIntMaxTotalEdge() {
    let plan = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.route = .serverVolume
        $0.writeScatter = .totalBeyondIntMax
        $0.transfer = .short(3)
      })
    XCTAssertEqual(plan.outcome, .submitted(.transferred(3)))
    XCTAssertTrue(plan.steps.contains(.transferScatterData))
  }

  func testFileWritePositionIsProvedBeforePayloadWhenTheWriteHasBytes() {
    let plan = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.position = .outOfRange
        $0.transfer = .failed(.init(error: 1, source: .userMemory))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .copyWriteScatterList, .validateWriteScatterEntries, .validateWritePosition,
        .publishCompletion,
      ])
  }

  func testFileWriteZeroLengthPositionRuleDependsOnBackingRoute() {
    let native = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.requestedBytes = 0
        $0.position = .outOfRange
      })
    XCTAssertEqual(native.outcome, .submitted(.transferred(0)))
    XCTAssertFalse(native.steps.contains(.validateWritePosition))

    let server = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.route = .serverVolume
        $0.requestedBytes = 0
        $0.position = .outOfRange
      })
    XCTAssertEqual(
      server.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertTrue(server.steps.contains(.validateWritePosition))
  }

  // MARK: - Atomic append ownership

  func testServerAppendCapacityIsProvedBeforePayloadGathering() {
    let plan = assessFileDataWire(
      operation: .appendWrite,
      evidence: evidence {
        $0.route = .serverVolume
        $0.append = .exceedsAtomicCapacity
        $0.transfer = .failed(.init(error: 1, source: .userMemory))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .copyWriteScatterList, .validateWriteScatterEntries,
        .proveServerAppendAtomicCapacity, .publishCompletion,
      ])
  }

  func testServerAppendGatherFailurePrecedesEndPositionAndWireWrite() {
    let plan = assessFileDataWire(
      operation: .appendWrite,
      evidence: evidence {
        $0.route = .serverVolume
        $0.append = .gatherFailed
        $0.position = .outOfRange
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.invalidArgument.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .copyWriteScatterList, .validateWriteScatterEntries,
        .proveServerAppendAtomicCapacity, .gatherServerAppendPayload,
        .publishCompletion,
      ])
  }

  func testServerAppendPositionIsValidatedOnlyAfterWholePayloadGather() {
    let plan = assessFileDataWire(
      operation: .appendWrite,
      evidence: evidence {
        $0.route = .serverVolume
        $0.position = .outOfRange
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .copyWriteScatterList, .validateWriteScatterEntries,
        .proveServerAppendAtomicCapacity, .gatherServerAppendPayload,
        .validateWritePosition, .publishCompletion,
      ])
  }

  func testNativeAppendHasNoServerGatherAndValidatesPositionBeforeTransfer() {
    let plan = assessFileDataWire(
      operation: .appendWrite,
      evidence: evidence {
        $0.append = .exceedsAtomicCapacity
        $0.position = .outOfRange
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .copyWriteScatterList, .validateWriteScatterEntries, .validateWritePosition,
        .publishCompletion,
      ])
    XCTAssertFalse(plan.steps.contains(.proveServerAppendAtomicCapacity))
    XCTAssertFalse(plan.steps.contains(.gatherServerAppendPayload))
  }

  // MARK: - Transfer outcome ownership

  func testFileDataCompleteAndShortTransfersPublishByteCounts() {
    let complete = assessFileDataWire(
      operation: .read,
      evidence: evidence { $0.requestedBytes = 128 })
    XCTAssertEqual(complete.outcome, .submitted(.transferred(128)))

    let short = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.route = .serverVolume
        $0.requestedBytes = 128
        $0.transfer = .short(17)
      })
    XCTAssertEqual(short.outcome, .submitted(.transferred(17)))
    XCTAssertEqual(
      short.steps,
      backingPrefix + [
        .copyWriteScatterList, .validateWriteScatterEntries, .validateWritePosition,
        .transferScatterData, .publishCompletion,
      ])
  }

  func testFileReadMalformedEntryDiscardsEvenEarlierTransferredBytes() {
    for failure in [FileReadScatterEvidence.entryCopyFailed, .entryOutsideUserRange] {
      let plan = assessFileDataWire(
        operation: .read,
        evidence: evidence {
          $0.readScatter = failure
          $0.transfer = .failed(.init(error: 70, bytesBeforeFailure: 64))
        })
      XCTAssertEqual(
        plan.outcome,
        .submitted(.failed(SyscallErrorCode.invalidArgument.rawValue)))
      XCTAssertEqual(plan.steps, backingPrefix + [.transferScatterData, .publishCompletion])
    }
  }

  func testFileDataUserMemoryFailureIsInvalidArgumentRatherThanBackingError() {
    let plan = assessFileDataWire(
      operation: .read,
      evidence: evidence {
        $0.transfer = .failed(.init(error: 70, source: .userMemory))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.invalidArgument.rawValue)))
  }

  func testFileReadTransferFailureNeverBecomesPartialSuccess() {
    let plan = assessFileDataWire(
      operation: .read,
      evidence: evidence {
        $0.transfer = .failed(.init(error: 70, bytesBeforeFailure: 64))
      })
    XCTAssertEqual(plan.outcome, .submitted(.failed(70)))
  }

  func testServerPositionalWriteFailureAfterBytesPublishesThePartialCount() {
    let plan = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.route = .serverVolume
        $0.transfer = .failed(.init(error: 31, bytesBeforeFailure: 19))
      })
    XCTAssertEqual(plan.outcome, .submitted(.transferred(19)))
  }

  func testNativeWriteFailurePublishesNoPartialCount() {
    let plan = assessFileDataWire(
      operation: .write,
      evidence: evidence {
        $0.transfer = .failed(.init(error: 1, source: .userMemory))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.invalidArgument.rawValue)))
  }

  func testServerAppendFailureIsOneAtomicErrorRatherThanPartialWrite() {
    let plan = assessFileDataWire(
      operation: .appendWrite,
      evidence: evidence {
        $0.route = .serverVolume
        $0.transfer = .failed(.init(error: 31))
      })
    XCTAssertEqual(plan.outcome, .submitted(.failed(31)))
    XCTAssertTrue(plan.steps.contains(.gatherServerAppendPayload))
  }
}
