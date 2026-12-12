import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class FileOpenEdgeTests: XCTestCase {
  private let openSuccessSteps: [FileOpenStep] = [
    .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
    .reserveCompletion, .selectBackingRoute, .proveOpenRights, .queryBackingMetadata,
    .inspectNodeShape, .createFileObject, .installFileHandle, .releaseFileObjectConstructionReference,
    .publishCompletion,
  ]

  func testFileOpenSuccessMintsModeRightsAndPublishesObjectBeforeCompletion() {
    let evidence = FileOpenMutableEvidence(handleInstallation: .installed(42))
    let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

    XCTAssertEqual(plan.outcome, .submitted(.opened(42)))
    XCTAssertEqual(plan.steps, openSuccessSteps)
    XCTAssertEqual(plan.mintedRights, fileOpenMintedRights(mode: FileOpenModeWire.read))
    XCTAssertTrue(plan.constructionReferenceReleased)
    XCTAssertFalse(plan.fileObjectDestroyed)
    XCTAssertFalse(plan.truncationPublished)
    XCTAssertEqual(
      fileOpenMintedRights(mode: FileOpenModeWire.read),
      (1 << 0) | (1 << 1) | (1 << 2) | (1 << 4) | (1 << 7) | (1 << 8))
  }

  func testFileOpenChangingModesMintWriteWithoutRead() {
    for mode in [FileOpenModeWire.write, FileOpenModeWire.append, FileOpenModeWire.truncate] {
      let rights = fileOpenMintedRights(mode: mode)
      XCTAssertEqual(rights & (1 << 3), 1 << 3)
      XCTAssertEqual(rights & (1 << 2), 0)
    }
    let both = fileOpenMintedRights(mode: FileOpenModeWire.read | FileOpenModeWire.write)
    XCTAssertEqual(both & (1 << 2), 1 << 2)
    XCTAssertEqual(both & (1 << 3), 1 << 3)
  }

  func testFileOpenPreflightNodePrecedesPortAndOperationEvidence() {
    let evidence = FileOpenMutableEvidence(
      preflightNode: .lackingRights, preflightPort: .missing,
      operationNode: .missing, reservationHasCapacity: false)
    let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.preflightNodeResolution])
  }

  func testFileOpenPreflightPortPrecedesOperationNodeResolution() {
    let evidence = FileOpenMutableEvidence(
      preflightPort: .wrongType, operationNode: .missing)
    let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.wrongType))
    XCTAssertEqual(plan.steps, [.preflightNodeResolution, .preflightPortResolution])
  }

  func testFileOpenOperationNodeCloseRaceIsStillSynchronous() {
    for (operationNode, error) in [
      (FileOpenOperationNodeEvidence.missing, SyscallErrorCode.invalidHandle),
      (FileOpenOperationNodeEvidence.wrongType, SyscallErrorCode.wrongType),
    ] {
      let evidence = FileOpenMutableEvidence(
        operationNode: operationNode, route: .stale, nodeRightsSufficient: false)
      let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(
        plan.steps,
        [.preflightNodeResolution, .preflightPortResolution, .operationNodeResolution])
    }
  }

  func testFileOpenZeroPortPassesPreflightButCannotReserveCompletion() {
    let evidence = FileOpenMutableEvidence(
      preflightPort: .zeroName, reservationPort: .zeroName)
    let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion,
      ])
  }

  func testFileOpenReservationCapacityPrecedesAllBackingAndObjectEvidence() {
    let evidence = FileOpenMutableEvidence(
      reservationHasCapacity: false, route: .stale, nodeRightsSufficient: false,
      backingError: 70, nodeShape: .directory)
    let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion,
      ])
  }

  func testFileOpenStaleBackingCompletesBeforeRightsAndMetadata() {
    let evidence = FileOpenMutableEvidence(
      route: .stale, nodeRightsSufficient: false, backingError: 70,
      nodeShape: .directory)
    let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

    XCTAssertEqual(plan.outcome, .submitted(.failed(2)))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion, .selectBackingRoute, .publishCompletion,
      ])
  }

  func testFileOpenRightsFailureIsCompletionEvidenceOnEitherRoute() {
    for route in [FileControlRouteEvidence.nativeVolume, .serverVolume] {
      let evidence = FileOpenMutableEvidence(
        route: route, nodeRightsSufficient: false, backingError: 70,
        nodeShape: .directory)
      let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.write, evidence: evidence)

      XCTAssertEqual(plan.outcome, .submitted(.failed(4)))
      XCTAssertEqual(
        plan.steps,
        [
          .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
          .reserveCompletion, .selectBackingRoute, .proveOpenRights, .publishCompletion,
        ])
    }
  }

  func testFileOpenBackingMetadataFailurePrecedesShapeAndTruncation() {
    let evidence = FileOpenMutableEvidence(
      backingError: 70, nodeShape: .directory, truncate: .failed(22))
    let plan = assessFileOpenMutableWire(
      mode: FileOpenModeWire.write | FileOpenModeWire.truncate, evidence: evidence)

    XCTAssertEqual(plan.outcome, .submitted(.failed(70)))
    XCTAssertEqual(
      plan.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion, .selectBackingRoute, .proveOpenRights, .queryBackingMetadata,
        .publishCompletion,
      ])
  }

  func testFileOpenDirectoryAndAbsentOrSymlinkShapesAreDistinctFailures() {
    for (shape, error) in [
      (FileOpenNodeShapeEvidence.directory, UInt32(41)),
      (FileOpenNodeShapeEvidence.absentOrSymlink, UInt32(20)),
    ] {
      let evidence = FileOpenMutableEvidence(nodeShape: shape, truncate: .failed(22))
      let plan = assessFileOpenMutableWire(
        mode: FileOpenModeWire.write | FileOpenModeWire.truncate, evidence: evidence)

      XCTAssertEqual(plan.outcome, .submitted(.failed(error)))
      XCTAssertEqual(
        plan.steps,
        [
          .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
          .reserveCompletion, .selectBackingRoute, .proveOpenRights, .queryBackingMetadata,
          .inspectNodeShape, .publishCompletion,
        ])
    }
  }

  func testFileOpenTruncationFailurePublishesNoMutationOrObject() {
    let evidence = FileOpenMutableEvidence(truncate: .failed(22))
    let plan = assessFileOpenMutableWire(
      mode: FileOpenModeWire.write | FileOpenModeWire.truncate, evidence: evidence)

    XCTAssertEqual(plan.outcome, .submitted(.failed(22)))
    XCTAssertFalse(plan.truncationPublished)
    XCTAssertNil(plan.mintedRights)
    XCTAssertFalse(plan.constructionReferenceReleased)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion, .selectBackingRoute, .proveOpenRights, .queryBackingMetadata,
        .inspectNodeShape, .truncateFile, .publishCompletion,
      ])
  }

  func testFileOpenSuccessfulTruncationSurvivesObjectCreationFailure() {
    let evidence = FileOpenMutableEvidence(
      truncate: .truncated, objectCreation: .exhaustedAfterReclaim)
    let plan = assessFileOpenMutableWire(
      mode: FileOpenModeWire.write | FileOpenModeWire.truncate, evidence: evidence)

    XCTAssertEqual(plan.outcome, .submitted(.failed(30)))
    XCTAssertTrue(plan.truncationPublished)
    XCTAssertNil(plan.mintedRights)
    XCTAssertFalse(plan.constructionReferenceReleased)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion, .selectBackingRoute, .proveOpenRights, .queryBackingMetadata,
        .inspectNodeShape, .truncateFile, .publishTruncationEvidence, .createFileObject,
        .reclaimFileObjectStorage, .retryFileObjectCreation, .publishCompletion,
      ])
  }

  func testFileOpenObjectCreationRetriesOnlyAfterFirstExhaustion() {
    let first = assessFileOpenMutableWire(
      mode: FileOpenModeWire.read,
      evidence: FileOpenMutableEvidence(objectCreation: .createdFirstAttempt))
    XCTAssertFalse(first.steps.contains(.reclaimFileObjectStorage))

    let retried = assessFileOpenMutableWire(
      mode: FileOpenModeWire.read,
      evidence: FileOpenMutableEvidence(objectCreation: .createdAfterReclaim))
    XCTAssertEqual(retried.outcome, .submitted(.opened(9)))
    XCTAssertEqual(
      retried.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion, .selectBackingRoute, .proveOpenRights, .queryBackingMetadata,
        .inspectNodeShape, .createFileObject, .reclaimFileObjectStorage,
        .retryFileObjectCreation, .installFileHandle, .releaseFileObjectConstructionReference,
        .publishCompletion,
      ])
  }

  func testFileOpenHandleInstallFailureStillPublishesTheFileObject() {
    for (installation, error) in [
      (FileOpenHandleInstallEvidence.tableFull, UInt32(30)),
      (FileOpenHandleInstallEvidence.invalidHandle, UInt32(2)),
      (FileOpenHandleInstallEvidence.accessDenied, UInt32(4)),
    ] {
      let evidence = FileOpenMutableEvidence(handleInstallation: installation)
      let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: evidence)

      XCTAssertEqual(plan.outcome, .submitted(.failed(error)))
      XCTAssertEqual(plan.mintedRights, fileOpenMintedRights(mode: FileOpenModeWire.read))
      XCTAssertTrue(plan.constructionReferenceReleased)
      XCTAssertTrue(plan.fileObjectDestroyed)
      XCTAssertEqual(plan.steps, openSuccessSteps)
    }
  }

  func testFileOpenServerBackingUsesTheSameOpenEvidenceOrder() {
    let evidence = FileOpenMutableEvidence(
      route: .serverVolume, truncate: .truncated,
      objectCreation: .createdAfterReclaim, handleInstallation: .installed(77))
    let plan = assessFileOpenMutableWire(
      mode: FileOpenModeWire.write | FileOpenModeWire.truncate | FileOpenModeWire.sync,
      evidence: evidence)

    XCTAssertEqual(plan.outcome, .submitted(.opened(77)))
    XCTAssertTrue(plan.truncationPublished)
    XCTAssertTrue(plan.constructionReferenceReleased)
    XCTAssertFalse(plan.fileObjectDestroyed)
    XCTAssertEqual(
      plan.steps,
      [
        .preflightNodeResolution, .preflightPortResolution, .operationNodeResolution,
        .reserveCompletion, .selectBackingRoute, .proveOpenRights, .queryBackingMetadata,
        .inspectNodeShape, .truncateFile, .publishTruncationEvidence, .createFileObject,
        .reclaimFileObjectStorage, .retryFileObjectCreation, .installFileHandle,
        .releaseFileObjectConstructionReference, .publishCompletion,
      ])
  }
}
