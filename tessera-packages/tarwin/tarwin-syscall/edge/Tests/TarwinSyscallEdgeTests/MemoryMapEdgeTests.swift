import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class MemoryMapEdgeTests: XCTestCase {
  private func facts(
    fixed: Bool = false,
    privateCopy: Bool = false,
    protection: MemoryProtectionWire = .readWrite
  ) -> MemoryMapWireFacts {
    MemoryMapWireFacts(
      protection: protection,
      fixed: fixed,
      privateCopy: privateCopy,
      guardBelow: false,
      guardAbove: false,
      hugePages: false,
      requiresReadRight: protection != .none,
      requiresWriteRight: protection == .readWrite && !privateCopy,
      requiresExecuteRight: protection == .readExecute)
  }

  private let allRights: UInt64 = 0xffff_ffff

  private func sharedMemory(
    behavior: MemoryMapMemoryObjectEvidence = MemoryMapMemoryObjectEvidence()
  ) -> MemoryMapMutableEvidence {
    .memory(objectAlive: true, rights: allRights, behavior: behavior)
  }

  private func file(
    behavior: MemoryMapFileEvidence = MemoryMapFileEvidence()
  ) -> MemoryMapMutableEvidence {
    .file(rights: allRights, behavior: behavior)
  }

  private func assess(
    facts: MemoryMapWireFacts? = nil,
    hint: UInt64 = 0x4000,
    evidence: MemoryMapMutableEvidence
  ) -> MemoryMapPlan {
    assessMemoryMapMutableWire(
      facts: facts ?? self.facts(), objectOffset: 0, length: 4096, hint: hint,
      machinePageSize: 4096, evidence: evidence)
  }

  func testMemoryAbsenceAndAccessDenialNeverFallThroughToFile() {
    let missing = assess(evidence: .missing)
    XCTAssertEqual(missing.outcome, .refused(.invalidHandle))
    XCTAssertEqual(missing.steps, [.cleanupRetiredInternalObjects, .resolveMemorySource])

    let denied = assess(evidence: .memoryAccessDenied)
    XCTAssertEqual(denied.outcome, .refused(.accessDenied))
    XCTAssertEqual(denied.steps, [.cleanupRetiredInternalObjects, .resolveMemorySource])
  }

  func testMemoryTypeMismatchResolvesFileBeforeTypeOrBackingFailure() {
    let wrongType = assess(evidence: .wrongType)
    XCTAssertEqual(wrongType.outcome, .refused(.wrongType))
    XCTAssertEqual(wrongType.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
    ])

    let unavailable = assess(evidence: .fileBackingUnavailable)
    XCTAssertEqual(unavailable.outcome, .refused(.internal))
    XCTAssertEqual(unavailable.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
      .acquireFileBacking,
    ])
  }

  func testSharedMemoryMapOrdersProtectionPlacementAccountingAndInsertion() {
    let plan = assess(evidence: sharedMemory())

    XCTAssertEqual(
      plan.outcome,
      .mapped(base: 0x8000, readRight: true, writeRight: true, executeRight: true))
    XCTAssertEqual(plan.backingConsumption, .none)
    XCTAssertEqual(plan.internalOwnership, .none)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource,
      .validateObjectExtent, .validateObjectProtection, .selectPlacement,
      .reserveMappingAccounting, .placeMapping, .noteSharedMapping,
    ])
  }

  func testSharedMemoryProtectionFailurePrecedesPlacementAndAllocation() {
    let behavior = MemoryMapMemoryObjectEvidence(objectPermitsProtection: false)
    let plan = assess(evidence: sharedMemory(behavior: behavior))

    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource,
      .validateObjectExtent, .validateObjectProtection,
    ])
  }

  func testSharedFixedInsertionFailureRollsBackOnlyMappingAccounting() {
    let behavior = MemoryMapMemoryObjectEvidence(
      dynamicPlacement: nil, mappingPlacementSucceeds: false)
    let plan = assess(
      facts: facts(fixed: true), evidence: sharedMemory(behavior: behavior))

    XCTAssertEqual(plan.outcome, .refused(.alreadyExists))
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource,
      .validateObjectExtent, .validateObjectProtection, .selectPlacement,
      .reserveMappingAccounting, .placeMapping, .rollbackMappingAccounting,
    ])
  }

  func testDynamicPlacementFailureConsumesNoMappingAccounting() {
    let behavior = MemoryMapMemoryObjectEvidence(
      dynamicPlacement: .fit(base: 0x8000, source: .drawn))
    let inconsistent = assess(evidence: sharedMemory(behavior: behavior))
    XCTAssertEqual(inconsistent.outcome, .refused(.internal))

    let noFit = MemoryMapMemoryObjectEvidence(dynamicPlacement: .noFit)
    let plan = assess(evidence: sharedMemory(behavior: noFit))
    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource,
      .validateObjectExtent, .validateObjectProtection, .selectPlacement,
    ])
  }

  func testPrivateMemoryMapRevokesWritableTranslationsBeforeCloneAndPublication() {
    let plan = assess(facts: facts(privateCopy: true), evidence: sharedMemory())

    XCTAssertEqual(
      plan.outcome,
      .mapped(base: 0x8000, readRight: true, writeRight: true, executeRight: true))
    XCTAssertEqual(plan.internalOwnership, .published(queryKoid: 11, noCommit: false))
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource,
      .validateObjectExtent, .selectPlacement, .reservePrivateInternalSlot,
      .inspectPrivateParentGeometry, .revokeWritableTranslations,
      .cloneSourceObject, .validateNewObjectProtection,
      .reserveMappingAccounting, .placeMapping, .publishInternalObjectRecord,
    ])
  }

  func testPrivateCloneFailureLeavesSourceObjectUntouched() {
    let behavior = MemoryMapMemoryObjectEvidence(privateCloneCreated: false)
    let plan = assess(
      facts: facts(privateCopy: true), evidence: sharedMemory(behavior: behavior))

    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertFalse(plan.unpublishedObjectRetained)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource,
      .validateObjectExtent, .selectPlacement, .reservePrivateInternalSlot,
      .inspectPrivateParentGeometry, .revokeWritableTranslations,
      .cloneSourceObject,
    ])
  }

  func testNewObjectPublicationFailureOwnsRollbackAndRetainedCleanup() {
    var publication = MemoryMapPublicationEvidence()
    publication.internalRecordPublished = false
    publication.rollbackMappingCompletes = false
    publication.disposal = .retainedForCleanup
    let behavior = MemoryMapMemoryObjectEvidence(publication: publication)
    let plan = assess(
      facts: facts(privateCopy: true), evidence: sharedMemory(behavior: behavior))

    XCTAssertEqual(plan.outcome, .refused(.internal))
    XCTAssertTrue(plan.failedMappingRetained)
    XCTAssertTrue(plan.unpublishedObjectRetained)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource,
      .validateObjectExtent, .selectPlacement, .reservePrivateInternalSlot,
      .inspectPrivateParentGeometry, .revokeWritableTranslations,
      .cloneSourceObject, .validateNewObjectProtection,
      .reserveMappingAccounting, .placeMapping, .publishInternalObjectRecord,
      .rollbackMapping, .rollbackMappingAccounting, .discardUnpublishedObject,
      .retainUnpublishedObjectForCleanup,
    ])
  }

  func testSharedFileMapPublishesBackingOnlyAfterInternalRecord() {
    let plan = assess(evidence: file())

    XCTAssertEqual(
      plan.outcome,
      .mapped(base: 0x8000, readRight: true, writeRight: true, executeRight: true))
    XCTAssertEqual(plan.backingConsumption, .publishedInMapping)
    XCTAssertEqual(plan.internalOwnership, .published(queryKoid: 21, noCommit: false))
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
      .acquireFileBacking, .validateFileBackingGeometry, .selectPlacement,
      .reserveFileInternalSlots, .createFileObject, .validateNewObjectProtection,
      .reserveMappingAccounting, .placeMapping, .publishInternalObjectRecord,
    ])
  }

  func testFileGeometryFailureReleasesBackingBeforePlacement() {
    let behavior = MemoryMapFileEvidence(backingSize: 4096)
    let plan = assessMemoryMapMutableWire(
      facts: facts(), objectOffset: 4096, length: 4096, hint: 0x4000,
      machinePageSize: 4096, evidence: file(behavior: behavior))

    XCTAssertEqual(plan.outcome, .refused(.outOfRange))
    XCTAssertEqual(plan.backingConsumption, .released)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
      .acquireFileBacking, .validateFileBackingGeometry, .releaseFileBacking,
    ])
  }

  func testFileSlotFailureReleasesBackingBeforeObjectCreation() {
    let behavior = MemoryMapFileEvidence(internalSlotsAvailable: 0)
    let plan = assess(evidence: file(behavior: behavior))

    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.backingConsumption, .released)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
      .acquireFileBacking, .validateFileBackingGeometry, .selectPlacement,
      .reserveFileInternalSlots, .releaseFileBacking,
    ])
  }

  func testPrivateFileCloneFailureDisposesFileObjectAndBackingExactly() {
    let behavior = MemoryMapFileEvidence(
      privateCloneCreated: false,
      fileObjectDisposal: .retainedForCleanup)
    let plan = assess(
      facts: facts(privateCopy: true), evidence: file(behavior: behavior))

    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.backingConsumption, .retainedUnpublished)
    XCTAssertTrue(plan.unpublishedObjectRetained)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
      .acquireFileBacking, .validateFileBackingGeometry, .selectPlacement,
      .reserveFileInternalSlots, .createFileObject, .cloneFileObject,
      .discardUnpublishedObject, .retainUnpublishedObjectForCleanup,
    ])
  }

  func testPrivateFileSuccessfulCloneDestroysParentBeforePublication() {
    let plan = assess(facts: facts(privateCopy: true), evidence: file())

    XCTAssertEqual(
      plan.outcome,
      .mapped(base: 0x8000, readRight: true, writeRight: true, executeRight: true))
    XCTAssertEqual(plan.backingConsumption, .publishedInMapping)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
      .acquireFileBacking, .validateFileBackingGeometry, .selectPlacement,
      .reserveFileInternalSlots, .createFileObject, .cloneFileObject,
      .destroyFileParent, .validateNewObjectProtection,
      .reserveMappingAccounting, .placeMapping, .publishInternalObjectRecord,
    ])
  }
  func testPrivateFileParentCleanupOutcomeOwnsBackingConsumption() {
    var behavior = MemoryMapFileEvidence(privateParentDestroyed: false)
    behavior.privateParentCleanup = .cloneReclaimedParentRetained
    let retained = assess(facts: facts(privateCopy: true), evidence: file(behavior: behavior))
    XCTAssertEqual(retained.outcome, .refused(.internal))
    XCTAssertEqual(retained.backingConsumption, .retainedUnpublished)
    XCTAssertTrue(retained.unpublishedObjectRetained)

    behavior.privateParentCleanup = .bothReclaimed
    let reclaimed = assess(facts: facts(privateCopy: true), evidence: file(behavior: behavior))
    XCTAssertEqual(reclaimed.outcome, .refused(.internal))
    XCTAssertEqual(reclaimed.backingConsumption, .released)
    XCTAssertFalse(reclaimed.unpublishedObjectRetained)
  }

  func testFileDynamicPlacementFailureReleasesBackingBeforeInternalSlots() {
    var behavior = MemoryMapFileEvidence(dynamicPlacement: .noFit)
    behavior.internalSlotsAvailable = 0
    let plan = assess(evidence: file(behavior: behavior))
    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.backingConsumption, .released)
    XCTAssertEqual(plan.steps, [
      .cleanupRetiredInternalObjects, .resolveMemorySource, .resolveFileSource,
      .acquireFileBacking, .validateFileBackingGeometry, .selectPlacement,
      .releaseFileBacking,
    ])
  }

}
