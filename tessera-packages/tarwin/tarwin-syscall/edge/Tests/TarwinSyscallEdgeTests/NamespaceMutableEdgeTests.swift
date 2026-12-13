import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class NamespaceMutableEdgeTests: XCTestCase {
  private func path(_ string: String) -> [UInt8] { Array(string.utf8) }

  private let lookupSuccessSteps: [NamespacePathStep] = [
    .preflightNodeResolution, .preflightPortResolution, .copySourcePath,
    .validateSourceSyntax, .enforceComponentTraverse, .capRequestedRights,
    .reserveCompletion, .forwardToService,
  ]

  // MARK: - Path syntax

  func testPathSyntaxAcceptsOrdinaryAndEmptyLookupPaths() {
    XCTAssertEqual(assessNamespacePathSyntax(path("a/b/c"), singleComponent: false), .valid)
    XCTAssertEqual(assessNamespacePathSyntax([], singleComponent: false), .valid)
    XCTAssertEqual(assessNamespacePathSyntax(path("name"), singleComponent: true), .valid)
  }

  func testPathSyntaxRefusesSeparatorsControlsAndDotComponentsAtTheirOffset() {
    XCTAssertEqual(
      assessNamespacePathSyntax(path("/a"), singleComponent: false), .invalid(offset: 0))
    XCTAssertEqual(
      assessNamespacePathSyntax(path("a/"), singleComponent: false), .invalid(offset: 1))
    XCTAssertEqual(
      assessNamespacePathSyntax(path("a//b"), singleComponent: false), .invalid(offset: 2))
    XCTAssertEqual(
      assessNamespacePathSyntax(path("a/./b"), singleComponent: false), .invalid(offset: 2))
    XCTAssertEqual(
      assessNamespacePathSyntax(path("a/../b"), singleComponent: false), .invalid(offset: 2))
    XCTAssertEqual(
      assessNamespacePathSyntax(path("a/b"), singleComponent: true), .invalid(offset: 1))
    XCTAssertEqual(
      assessNamespacePathSyntax([0x61, 0x03, 0x62], singleComponent: false),
      .invalid(offset: 1))
    XCTAssertEqual(assessNamespacePathSyntax([], singleComponent: true), .empty)
  }

  func testPathSyntaxRefusesMalformedUtf8AtItsFirstByte() {
    XCTAssertEqual(
      assessNamespacePathSyntax([0x61, 0x80], singleComponent: false), .invalid(offset: 1))
    XCTAssertEqual(
      assessNamespacePathSyntax([0xC0, 0xAF], singleComponent: false), .invalid(offset: 0))
    XCTAssertEqual(
      assessNamespacePathSyntax([0xE0, 0x80, 0x80], singleComponent: false),
      .invalid(offset: 0))
    XCTAssertEqual(
      assessNamespacePathSyntax([0xED, 0xA0, 0x80], singleComponent: false),
      .invalid(offset: 0))
    XCTAssertEqual(
      assessNamespacePathSyntax([0xF4, 0x90, 0x80, 0x80], singleComponent: false),
      .invalid(offset: 0))
    XCTAssertEqual(
      assessNamespacePathSyntax([0xC2], singleComponent: false), .invalid(offset: 0))
    XCTAssertEqual(
      assessNamespacePathSyntax(path("a/€"), singleComponent: false), .valid)
  }

  func testPathSyntaxCapsComponentsAndWholePaths() {
    let longComponent = [UInt8](repeating: 0x61, count: 256)
    XCTAssertEqual(assessNamespacePathSyntax(longComponent, singleComponent: true), .tooLong)
    let maxComponent = [UInt8](repeating: 0x61, count: 255)
    XCTAssertEqual(assessNamespacePathSyntax(maxComponent, singleComponent: true), .valid)
    let longPath = [UInt8](repeating: 0x61, count: 4097)
    XCTAssertEqual(assessNamespacePathSyntax(longPath, singleComponent: false), .tooLong)
  }

  // MARK: - Asynchronous path operations

  func testLookupSuccessForwardsWithCappedRightsAfterEveryProof() {
    let evidence = NamespacePathMutableEvidence(baseRights: 0x0fff)
    let plan = assessNamespacePathMutableWire(
      operation: .lookup, requestedRights: 0xffff, sourcePath: path("a/b"),
      evidence: evidence)

    XCTAssertEqual(plan.outcome, .forwarded)
    XCTAssertEqual(plan.steps, lookupSuccessSteps)
    XCTAssertEqual(plan.forwardedRights, 0x0fff)
    XCTAssertFalse(plan.reservationReleased)
  }

  func testLookupSameRightsResolveToExactlyTheBaseRights() {
    let evidence = NamespacePathMutableEvidence(baseRights: 0x4421)
    let plan = assessNamespacePathMutableWire(
      operation: .lookup, requestedRights: UInt64.max, sourcePath: path("a"),
      evidence: evidence)

    XCTAssertEqual(plan.forwardedRights, 0x4421)
  }

  func testCapabilityProofsPrecedeAnyUserMemoryInspection() {
    let evidence = NamespacePathMutableEvidence(
      preflightNode: .lackingRights, preflightPort: .missing, pathCopy: .faulted)
    let plan = assessNamespacePathMutableWire(
      operation: .create, requestedRights: 0xffff, sourcePath: path("x"),
      evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.preflightNodeResolution])
  }

  func testRenameProvesBothDirectoriesBeforeUserMemory() {
    let evidence = NamespacePathMutableEvidence(
      preflightDestination: .lackingRights, pathCopy: .faulted)
    let plan = assessNamespacePathMutableWire(
      operation: .rename, requestedRights: 0, sourcePath: path("a"),
      destinationPath: path("b"), evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      plan.steps, [.preflightNodeResolution, .preflightDestinationResolution])
  }

  func testCopyFaultIsRefusedBeforeSyntaxValidation() {
    let evidence = NamespacePathMutableEvidence(pathCopy: .faulted)
    let plan = assessNamespacePathMutableWire(
      operation: .delete, requestedRights: 0, sourcePath: path("/bad"),
      evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      plan.steps,
      [.preflightNodeResolution, .preflightPortResolution, .copySourcePath])
  }

  func testInvalidPathCarriesTheOffendingByteOffset() {
    let evidence = NamespacePathMutableEvidence()
    let plan = assessNamespacePathMutableWire(
      operation: .lookup, requestedRights: 0, sourcePath: path("a/../b"),
      evidence: evidence)

    XCTAssertEqual(plan.outcome, .refusedAtOffset(.invalidPath, 2))
  }

  func testTraverseRefusalFollowsSyntaxValidationInPathOrder() {
    for (traverse, error) in [
      (NamespaceTraverseEvidence.accessDenied(component: 1), SyscallErrorCode.accessDenied),
      (NamespaceTraverseEvidence.notDirectory(component: 0), SyscallErrorCode.notDirectory),
    ] {
      let evidence = NamespacePathMutableEvidence(traverse: traverse)
      let plan = assessNamespacePathMutableWire(
        operation: .lookup, requestedRights: 0, sourcePath: path("a/b/c"),
        evidence: evidence)

      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(
        plan.steps,
        [
          .preflightNodeResolution, .preflightPortResolution, .copySourcePath,
          .validateSourceSyntax, .enforceComponentTraverse,
        ])
    }
  }

  func testReservationExhaustionIsRefusedBeforeForwarding() {
    let evidence = NamespacePathMutableEvidence(
      reservationHasCapacity: false, forward: .serviceGone)
    let plan = assessNamespacePathMutableWire(
      operation: .create, requestedRights: 0xffff, sourcePath: path("x"),
      evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.quotaExceeded))
    XCTAssertFalse(plan.steps.contains(.forwardToService))
  }

  func testFailedForwardReleasesTheReservationExactlyOnce() {
    for (forward, error) in [
      (NamespaceForwardEvidence.channelFull, SyscallErrorCode.outOfMemory),
      (NamespaceForwardEvidence.serviceGone, SyscallErrorCode.peerClosed),
    ] {
      let evidence = NamespacePathMutableEvidence(forward: forward)
      let plan = assessNamespacePathMutableWire(
        operation: .delete, requestedRights: 0, sourcePath: path("x"),
        evidence: evidence)

      XCTAssertEqual(plan.outcome, .forwardingRefused(error))
      XCTAssertTrue(plan.reservationReleased)
      XCTAssertEqual(plan.steps.last, .releaseReservation)
    }
  }

  func testAcceptedForwardNeverReleasesTheReservation() {
    let evidence = NamespacePathMutableEvidence()
    let plan = assessNamespacePathMutableWire(
      operation: .create, requestedRights: 0xffff, sourcePath: path("x"),
      evidence: evidence)

    XCTAssertEqual(plan.outcome, .forwarded)
    XCTAssertFalse(plan.reservationReleased)
    XCTAssertFalse(plan.steps.contains(.releaseReservation))
  }

  // MARK: - Node.watch

  func testNodeWatchSuccessMintsTheWatchRightsSynchronously() {
    let evidence = NamespaceWatchMutableEvidence(installation: .installed(11))
    let plan = assessNodeWatchMutableWire(evidence: evidence)

    XCTAssertEqual(plan.outcome, .watching(11))
    XCTAssertEqual(plan.mintedRights, namespaceWatchMintedRights)
    XCTAssertEqual(
      namespaceWatchMintedRights, (1 << 7) | (1 << 8) | (1 << 2) | (1 << 0) | (1 << 1))
    XCTAssertTrue(plan.constructionReferenceReleased)
    XCTAssertFalse(plan.watchObjectDestroyed)
    XCTAssertEqual(
      plan.steps,
      [
        .resolveNode, .proveTypeDependentRights, .createWatchObject,
        .installWatchHandle, .releaseConstructionReference,
      ])
  }

  func testNodeWatchTypeDependentRightsPrecedeObjectCreation() {
    for rights in [
      NamespaceWatchRightsEvidence.recursionNotTraversable,
      NamespaceWatchRightsEvidence.entriesNotReadable,
    ] {
      let evidence = NamespaceWatchMutableEvidence(
        node: .present, rights: rights, creation: .exhaustedAfterReclaim)
      let plan = assessNodeWatchMutableWire(evidence: evidence)

      XCTAssertEqual(plan.outcome, .refused(.accessDenied))
      XCTAssertEqual(plan.steps, [.resolveNode, .proveTypeDependentRights])
    }
  }

  func testNodeWatchCreationReclaimsAndRetriesBeforeRefusing() {
    let evidence = NamespaceWatchMutableEvidence(creation: .exhaustedAfterReclaim)
    let plan = assessNodeWatchMutableWire(evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveNode, .proveTypeDependentRights, .createWatchObject,
        .reclaimWatchObjectStorage, .retryWatchObjectCreation,
      ])
  }

  func testNodeWatchInstallationFailureDestroysTheMintedObject() {
    let evidence = NamespaceWatchMutableEvidence(installation: .tableFull)
    let plan = assessNodeWatchMutableWire(evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertTrue(plan.constructionReferenceReleased)
    XCTAssertTrue(plan.watchObjectDestroyed)
  }

  // MARK: - Watch.read

  func testWatchReadDrainsWholeRecordsInFifoOrder() {
    let evidence = NamespaceWatchReadMutableEvidence(
      queue: NamespaceWatchQueueEvidence(eventBytes: [16, 24, 32]))
    let plan = assessWatchReadMutableWire(outBytes: 4096, evidence: evidence)

    XCTAssertEqual(plan.outcome, .drained(bytesWritten: 72))
    XCTAssertEqual(plan.eventsTaken, 3)
    XCTAssertEqual(plan.eventsLeft, 0)
    XCTAssertFalse(plan.readableAfter)
  }

  func testWatchReadStopsAtTheFirstRecordThatDoesNotFitWhole() {
    let evidence = NamespaceWatchReadMutableEvidence(
      queue: NamespaceWatchQueueEvidence(eventBytes: [16, 24, 32]))
    let plan = assessWatchReadMutableWire(outBytes: 30, evidence: evidence)

    XCTAssertEqual(plan.outcome, .drained(bytesWritten: 16))
    XCTAssertEqual(plan.eventsTaken, 1)
    XCTAssertEqual(plan.eventsLeft, 2)
    XCTAssertTrue(plan.readableAfter)
  }

  func testWatchReadEmptyQueueIsZeroBytesNotAnError() {
    let evidence = NamespaceWatchReadMutableEvidence()
    let plan = assessWatchReadMutableWire(outBytes: 4096, evidence: evidence)

    XCTAssertEqual(plan.outcome, .drained(bytesWritten: 0))
    XCTAssertFalse(plan.readableAfter)
  }

  func testWatchReadResolutionPrecedesOutputPinning() {
    let evidence = NamespaceWatchReadMutableEvidence(
      watch: .lackingRights, output: .faulted)
    let plan = assessWatchReadMutableWire(outBytes: 4096, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [.resolveWatch])
  }

  func testWatchReadOutputFaultIsRefusedBeforeAnyDrain() {
    let evidence = NamespaceWatchReadMutableEvidence(
      output: .faulted, queue: NamespaceWatchQueueEvidence(eventBytes: [16]))
    let plan = assessWatchReadMutableWire(outBytes: 4096, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.resolveWatch, .pinOutputSpan])
  }
}

final class NamespaceOutputMutableEdgeTests: XCTestCase {
  private let infoSuccessSteps: [NamespaceOutputStep] = [
    .preflightNodeResolution, .preflightPortResolution, .settleUserSpan,
    .reserveCompletion, .forwardToService,
  ]

  func testOutputOperationsForwardAfterProofsSpanAndReservation() {
    for operation in [
      NamespaceOutputOperation.list, .info, .displayPath, .setAttributes,
    ] {
      let plan = assessNamespaceOutputMutableWire(
        operation: operation, evidence: NamespaceOutputMutableEvidence())

      XCTAssertEqual(plan.outcome, .forwarded)
      XCTAssertEqual(plan.steps, infoSuccessSteps)
      XCTAssertFalse(plan.reservationReleased)
    }
  }

  func testNodeProofPrecedesPortAndSpanEvidence() {
    let evidence = NamespaceOutputMutableEvidence(
      preflightNode: .wrongType, preflightPort: .missing, span: .faulted)
    let plan = assessNamespaceOutputMutableWire(operation: .info, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.wrongType))
    XCTAssertEqual(plan.steps, [.preflightNodeResolution])
  }

  func testSpanFaultIsRefusedBeforeReservation() {
    let evidence = NamespaceOutputMutableEvidence(
      span: .faulted, reservationHasCapacity: false)
    let plan = assessNamespaceOutputMutableWire(operation: .list, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      plan.steps,
      [.preflightNodeResolution, .preflightPortResolution, .settleUserSpan])
  }

  func testSharedContainerOpenPreflightsOnlyThePort() {
    let evidence = NamespaceOutputMutableEvidence(
      preflightNode: .missing, preflightPort: .present)
    let plan = assessNamespaceOutputMutableWire(
      operation: .sharedContainerOpen, evidence: evidence)

    XCTAssertEqual(plan.outcome, .forwarded)
    XCTAssertFalse(plan.steps.contains(.preflightNodeResolution))
  }

  func testSharedContainerEntitlementFollowsTheIdCopy() {
    let evidence = NamespaceOutputMutableEvidence(entitlement: .notEntitled)
    let plan = assessNamespaceOutputMutableWire(
      operation: .sharedContainerOpen, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.notEntitled))
    XCTAssertEqual(
      plan.steps, [.preflightPortResolution, .settleUserSpan, .proveEntitlement])
  }

  func testFailedForwardReleasesTheReservationExactlyOnce() {
    for (forward, error) in [
      (NamespaceForwardEvidence.channelFull, SyscallErrorCode.outOfMemory),
      (NamespaceForwardEvidence.serviceGone, SyscallErrorCode.peerClosed),
    ] {
      let evidence = NamespaceOutputMutableEvidence(forward: forward)
      let plan = assessNamespaceOutputMutableWire(operation: .displayPath, evidence: evidence)

      XCTAssertEqual(plan.outcome, .forwardingRefused(error))
      XCTAssertTrue(plan.reservationReleased)
      XCTAssertEqual(plan.steps.last, .releaseReservation)
    }
  }

  func testReservationExhaustionPrecedesForwarding() {
    let evidence = NamespaceOutputMutableEvidence(
      reservationHasCapacity: false, forward: .serviceGone)
    let plan = assessNamespaceOutputMutableWire(operation: .setAttributes, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.quotaExceeded))
    XCTAssertFalse(plan.steps.contains(.forwardToService))
  }
}
