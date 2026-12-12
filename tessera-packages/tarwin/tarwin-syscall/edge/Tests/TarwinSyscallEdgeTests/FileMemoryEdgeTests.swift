import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class FileMemoryEdgeTests: XCTestCase {
  private func evidence(
    _ mutate: (inout FileMemoryMutableEvidence) -> Void = { _ in }
  ) -> FileMemoryMutableEvidence {
    var evidence = FileMemoryMutableEvidence()
    mutate(&evidence)
    return evidence
  }

  private let memoryResolutionPrefix: [FileMemoryStep] = [
    .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
    .validateMemoryIntervalArithmetic, .resolveMemoryObject,
  ]

  private let reservationPrefix: [FileMemoryStep] = [
    .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
    .validateMemoryIntervalArithmetic, .resolveMemoryObject, .reserveCompletion,
  ]

  private let backingPrefix: [FileMemoryStep] = [
    .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
    .validateMemoryIntervalArithmetic, .resolveMemoryObject, .reserveCompletion,
    .settleChangedMappings, .selectBackingRoute,
  ]

  // MARK: - Capability, memory interval and completion-reservation ownership

  func testFileMemoryPreflightFilePrecedesPortAndAllMemoryEvidence() {
    let plan = assessFileMemoryWire(
      operation: .read,
      evidence: evidence {
        $0.preflightFile = .lackingRights
        $0.preflightPort = .missing
        $0.operationFile = .missing
        $0.memoryIntervalOverflows = true
        $0.memoryObject = .missing
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.preflightFileResolution])
  }

  func testFileMemoryPreflightPortAndFileCloseRacePrecedeMemoryResolution() {
    let port = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.preflightPort = .wrongType
        $0.memoryIntervalOverflows = true
        $0.memoryObject = .missing
      })
    XCTAssertEqual(port.outcome, .refused(.wrongType))
    XCTAssertEqual(port.steps, [.preflightFileResolution, .preflightPortResolution])

    let operation = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.operationFile = .missing
        $0.memoryIntervalOverflows = true
        $0.memoryObject = .missing
      })
    XCTAssertEqual(operation.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      operation.steps,
      [.preflightFileResolution, .preflightPortResolution, .operationFileResolution])
  }

  func testFileMemoryIntervalOverflowPrecedesMemoryObjectEvidence() {
    let plan = assessFileMemoryWire(
      operation: .read,
      evidence: evidence {
        $0.memoryIntervalOverflows = true
        $0.memoryObject = .missing
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(plan.outcome, .refused(.outOfRange))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightFileResolution, .preflightPortResolution, .operationFileResolution,
        .validateMemoryIntervalArithmetic,
      ])
  }

  func testFileMemoryObjectResolutionUsesDirectionalRightsBeforeReservation() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.memoryObject = .lackingRights
        $0.reservationPort = .missing
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, memoryResolutionPrefix)
    XCTAssertFalse(plan.steps.contains(.releaseMemoryObjectPin))
  }

  func testFileMemoryZeroPortPassesPreflightButCannotReserveCompletion() {
    let plan = assessFileMemoryWire(
      operation: .read,
      evidence: evidence {
        $0.preflightPort = .zeroName
        $0.reservationPort = .zeroName
        $0.reservationHasCapacity = false
      })
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(plan.steps, reservationPrefix + [.releaseMemoryObjectPin])
  }

  func testFileMemoryReservationCapacityIsSubmissionBoundaryAndReleasesPin() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.reservationHasCapacity = false
        $0.settleFile = .writebackFailed
        $0.route = .stale
        $0.lengthBeyondIntMax = true
      })
    XCTAssertEqual(plan.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(plan.steps, reservationPrefix + [.releaseMemoryObjectPin])
  }

  // MARK: - Coherence and backing incarnation order

  func testFileMemoryWritebackFailurePrecedesRouteAndMemoryBytes() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.settleFile = .writebackFailed
        $0.route = .stale
        $0.lengthBeyondIntMax = true
        $0.transfer = .failed(.init(error: 1, source: .memoryObject))
      })
    XCTAssertEqual(plan.outcome, .submitted(.failed(70)))
    XCTAssertEqual(plan.steps, reservationPrefix + [.settleChangedMappings, .publishCompletion, .releaseMemoryObjectPin])
  }

  func testFileMemoryStaleBackingPrecedesLengthPositionAndMemoryBytes() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.route = .stale
        $0.lengthBeyondIntMax = true
        $0.position = .outOfRange
        $0.transfer = .failed(.init(error: 1, source: .memoryObject))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.invalidHandle.rawValue)))
    XCTAssertEqual(plan.steps, backingPrefix + [.publishCompletion, .releaseMemoryObjectPin])
  }

  // MARK: - Native write geometry

  func testNativeFileMemoryWriteLengthIsRepresentableBeforePositionOrMemoryBytes() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.lengthBeyondIntMax = true
        $0.position = .outOfRange
        $0.transfer = .failed(.init(error: 1, source: .memoryObject))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .validateNativeWriteLength, .publishCompletion, .releaseMemoryObjectPin,
      ])
  }

  func testServerFileMemoryWriteHasNoNativeIntMaxLengthEdge() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.route = .serverVolume
        $0.lengthBeyondIntMax = true
        $0.transfer = .short(3)
      })
    XCTAssertEqual(plan.outcome, .submitted(.transferred(3)))
    XCTAssertFalse(plan.steps.contains(.validateNativeWriteLength))
  }

  func testNativeFileMemoryWritePositionIsProvedBeforeMemoryBytes() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.position = .outOfRange
        $0.transfer = .failed(.init(error: 1, source: .memoryObject))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .validateNativeWriteLength, .validateWritePosition, .publishCompletion,
        .releaseMemoryObjectPin,
      ])
  }

  func testFileMemoryZeroLengthWritePositionRuleDependsOnBackingRoute() {
    let native = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.requestedBytes = 0
        $0.position = .outOfRange
      })
    XCTAssertEqual(native.outcome, .submitted(.transferred(0)))
    XCTAssertFalse(native.steps.contains(.validateWritePosition))

    let server = assessFileMemoryWire(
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

  func testServerMemoryAppendCapacityIsProvedBeforePayloadGathering() {
    let plan = assessFileMemoryWire(
      operation: .appendWrite,
      evidence: evidence {
        $0.route = .serverVolume
        $0.append = .exceedsAtomicCapacity
        $0.transfer = .failed(.init(error: 1, source: .memoryObject))
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .proveServerAppendAtomicCapacity, .publishCompletion, .releaseMemoryObjectPin,
      ])
  }

  func testServerMemoryAppendGatherFailurePrecedesEndPositionAndWireWrite() {
    let plan = assessFileMemoryWire(
      operation: .appendWrite,
      evidence: evidence {
        $0.route = .serverVolume
        $0.append = .gatherFailed
        $0.position = .outOfRange
      })
    XCTAssertEqual(
      plan.outcome,
      .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    XCTAssertEqual(
      plan.steps,
      backingPrefix + [
        .proveServerAppendAtomicCapacity, .gatherServerAppendPayload,
        .publishCompletion, .releaseMemoryObjectPin,
      ])
  }

  func testServerMemoryAppendPositionIsValidatedOnlyAfterWholePayloadGather() {
    let plan = assessFileMemoryWire(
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
        .proveServerAppendAtomicCapacity, .gatherServerAppendPayload,
        .validateWritePosition, .publishCompletion, .releaseMemoryObjectPin,
      ])
  }

  func testNativeMemoryAppendHasNoServerGatherAndValidatesPositionBeforeTransfer() {
    let plan = assessFileMemoryWire(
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
        .validateNativeWriteLength, .validateWritePosition, .publishCompletion,
        .releaseMemoryObjectPin,
      ])
    XCTAssertFalse(plan.steps.contains(.proveServerAppendAtomicCapacity))
    XCTAssertFalse(plan.steps.contains(.gatherServerAppendPayload))
  }

  // MARK: - Transfer outcome ownership

  func testFileMemoryCompleteAndShortTransfersPublishByteCounts() {
    let complete = assessFileMemoryWire(
      operation: .read,
      evidence: evidence { $0.requestedBytes = 128 })
    XCTAssertEqual(complete.outcome, .submitted(.transferred(128)))
    XCTAssertEqual(
      complete.steps,
      backingPrefix + [
        .transferMemoryData, .publishCompletion, .releaseMemoryObjectPin,
      ])

    let short = assessFileMemoryWire(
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
        .validateWritePosition, .transferMemoryData, .publishCompletion,
        .releaseMemoryObjectPin,
      ])
  }

  func testFileMemoryObjectAccessFailureIsOutOfRangeRatherThanBackingError() {
    for operation in [FileMemoryOperation.read, .write, .appendWrite] {
      let plan = assessFileMemoryWire(
        operation: operation,
        evidence: evidence {
          $0.transfer = .failed(.init(error: 70, source: .memoryObject))
        })
      XCTAssertEqual(
        plan.outcome,
        .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
    }
  }

  func testFileMemoryReadFailureNeverBecomesPartialSuccess() {
    for source in [FileMemoryTransferFailureSource.memoryObject, .backing] {
      let plan = assessFileMemoryWire(
        operation: .read,
        evidence: evidence {
          $0.transfer = .failed(.init(error: 70, bytesBeforeFailure: 64, source: source))
        })
      if source == .memoryObject {
        XCTAssertEqual(
          plan.outcome,
          .submitted(.failed(SyscallErrorCode.outOfRange.rawValue)))
      } else {
        XCTAssertEqual(plan.outcome, .submitted(.failed(70)))
      }
    }
  }

  func testServerPositionalMemoryWriteCanReportAlreadySuccessfulBytes() {
    let memoryFailure = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.route = .serverVolume
        $0.transfer = .failed(.init(error: 1, bytesBeforeFailure: 64, source: .memoryObject))
      })
    XCTAssertEqual(memoryFailure.outcome, .submitted(.transferred(64)))

    let backingFailure = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.route = .serverVolume
        $0.transfer = .failed(.init(error: 70, bytesBeforeFailure: 32, source: .backing))
      })
    XCTAssertEqual(backingFailure.outcome, .submitted(.transferred(32)))
  }

  func testNativeMemoryWriteFailureReportsNoPartialPrefix() {
    let plan = assessFileMemoryWire(
      operation: .write,
      evidence: evidence {
        $0.transfer = .failed(.init(error: 70, bytesBeforeFailure: 64, source: .backing))
      })
    XCTAssertEqual(plan.outcome, .submitted(.failed(70)))
  }

  // MARK: - File.info mutable edge

  private func infoEvidence(
    _ mutate: (inout FileInfoMutableEvidence) -> Void = { _ in }
  ) -> FileInfoMutableEvidence {
    var evidence = FileInfoMutableEvidence()
    mutate(&evidence)
    return evidence
  }

  func testFileInfoPreflightAndCloseRacePrecedeBackingEvidence() {
    let preflight = assessFileInfoMutableWire(
      evidence: infoEvidence {
        $0.preflightFile = .wrongType
        $0.operationFile = .missing
        $0.backing = .stale
      })
    XCTAssertEqual(preflight.outcome, .refused(.wrongType))
    XCTAssertEqual(preflight.steps, [.preflightFileResolution])

    let operation = assessFileInfoMutableWire(
      evidence: infoEvidence {
        $0.operationFile = .missing
        $0.backing = .stale
      })
    XCTAssertEqual(operation.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      operation.steps, [.preflightFileResolution, .operationFileResolution])
  }

  func testFileInfoStaleBackingAndMetadataFailureAreInlineErrors() {
    let stale = assessFileInfoMutableWire(
      evidence: infoEvidence {
        $0.backing = .stale
        $0.metadata = .backingFailed
      })
    XCTAssertEqual(stale.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      stale.steps,
      [.preflightFileResolution, .operationFileResolution, .selectBackingRoute])

    for backing in [FileInfoBackingEvidence.nativeVolume, .serverVolume] {
      let failed = assessFileInfoMutableWire(
        evidence: infoEvidence {
          $0.backing = backing
          $0.metadata = .backingFailed
        })
      XCTAssertEqual(failed.outcome, .refused(.internal))
      XCTAssertEqual(
        failed.steps,
        [
          .preflightFileResolution, .operationFileResolution, .selectBackingRoute,
          .queryFileMetadata,
        ])
    }
  }

  func testFileInfoNativeAllocationIsExactEvidenceNotRoundedSubstitute() {
    let native = assessFileInfoMutableWire(
      evidence: infoEvidence { $0.nativeAllocation = .unavailable })
    XCTAssertEqual(native.outcome, .refused(.internal))
    XCTAssertEqual(
      native.steps,
      [
        .preflightFileResolution, .operationFileResolution, .selectBackingRoute,
        .queryFileMetadata, .measureNativeAllocation,
      ])

    let server = assessFileInfoMutableWire(
      evidence: infoEvidence {
        $0.backing = .serverVolume
        $0.nativeAllocation = .unavailable
      })
    XCTAssertEqual(server.outcome, .written)
    XCTAssertFalse(server.steps.contains(.measureNativeAllocation))
  }

  func testFileInfoConstructsWholeRecordBeforeFaultRecoverableCopyOut() {
    let faulted = assessFileInfoMutableWire(
      evidence: infoEvidence { $0.copyOut = .faulted })
    XCTAssertEqual(faulted.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      faulted.steps,
      [
        .preflightFileResolution, .operationFileResolution, .selectBackingRoute,
        .queryFileMetadata, .measureNativeAllocation, .constructInfoRecord,
        .copyOutInfoRecord,
      ])

    let written = assessFileInfoMutableWire(evidence: infoEvidence())
    XCTAssertEqual(written.outcome, .written)
    XCTAssertEqual(written.steps, faulted.steps)
  }
}
