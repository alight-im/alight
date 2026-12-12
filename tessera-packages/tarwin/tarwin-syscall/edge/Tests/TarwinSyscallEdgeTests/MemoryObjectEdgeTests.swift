import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class MemoryObjectEdgeTests: XCTestCase {
  private func live(rights: UInt64 = 0xffff_ffff) -> MemoryObjectResolutionEvidence {
    .present(objectAlive: true, rights: rights)
  }

  func testCreateReclaimsBeforeSpendingBindingAndPublishesMintedHandle() {
    let evidence = MemoryObjectCreateEvidence(mint: .minted(handle: 77))
    let plan = assessMemoryObjectCreateWire(
      contiguous: false, discardable: false, evidence: evidence)

    XCTAssertEqual(plan.outcome, .created(handle: 77))
    XCTAssertEqual(plan.steps, [
      .reclaimRetiredObjects, .reserveBinding, .createObject,
      .attachObject, .mintHandle, .publishBinding,
    ])
  }

  func testCreateContiguousEntitlementPrecedesAllAllocationWork() {
    var evidence = MemoryObjectCreateEvidence()
    evidence.callerHasDriverEntitlement = false
    let plan = assessMemoryObjectCreateWire(
      contiguous: true, discardable: false, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.notEntitled))
    XCTAssertEqual(plan.steps, [.validateContiguousEntitlement])
  }

  func testCreateConstructionFailureCancelsOnlyEmptyReservation() {
    var evidence = MemoryObjectCreateEvidence()
    evidence.objectCreated = false
    let plan = assessMemoryObjectCreateWire(
      contiguous: false, discardable: false, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.steps, [
      .reclaimRetiredObjects, .reserveBinding, .createObject,
      .cancelEmptyReservation,
    ])
  }

  func testCreatePublicationFailureDiscardsMintThenAbandonsAndReclaimsBinding() {
    let evidence = MemoryObjectCreateEvidence(
      discardableMarkingSucceeds: true,
      mint: .minted(handle: 9),
      publication: .failed(discardMintedHandle: true))
    let plan = assessMemoryObjectCreateWire(
      contiguous: false, discardable: true, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.internal))
    XCTAssertEqual(plan.steps, [
      .reclaimRetiredObjects, .reserveBinding, .createObject,
      .attachObject, .markDiscardable, .mintHandle, .publishBinding,
      .discardMintedHandle, .abandonUnpublishedBinding,
      .reclaimAbandonedObjects,
    ])
  }

  func testCreatePublicationFailureRetainsBindingWhenMintDiscardFails() {
    let evidence = MemoryObjectCreateEvidence(
      mint: .minted(handle: 9),
      publication: .failed(discardMintedHandle: false))
    let plan = assessMemoryObjectCreateWire(
      contiguous: false, discardable: false, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.internal))
    XCTAssertEqual(plan.steps, [
      .reclaimRetiredObjects, .reserveBinding, .createObject,
      .attachObject, .mintHandle, .publishBinding, .discardMintedHandle,
    ])
  }

  func testResizeInspectsTruncationConflictsOnlyForShrinkAndRefusesBusy() {
    var evidence = MemoryObjectResizeEvidence()
    evidence.truncationConflict = .mappedRange
    let shrink = assessMemoryObjectResizeWire(shrinks: true, evidence: evidence)

    XCTAssertEqual(shrink.outcome, .refused(.busy))
    XCTAssertEqual(shrink.steps, [
      .resolveMemoryObject, .validateResizableObject,
      .validateMachineGeometry, .inspectTruncationConflicts,
    ])

    let growth = assessMemoryObjectResizeWire(shrinks: false, evidence: evidence)
    XCTAssertEqual(growth.outcome, .resized)
    XCTAssertEqual(growth.steps, [
      .resolveMemoryObject, .validateResizableObject,
      .validateMachineGeometry, .resizeObject,
    ])
  }

  func testResizeSharedSliceConflictIsTheLaterBusyEdge() {
    let evidence = MemoryObjectResizeEvidence(truncationConflict: .sharedSlice)
    let plan = assessMemoryObjectResizeWire(shrinks: true, evidence: evidence)

    XCTAssertEqual(plan.outcome, .refused(.busy))
    XCTAssertEqual(plan.steps, [
      .resolveMemoryObject, .validateResizableObject,
      .validateMachineGeometry, .inspectTruncationConflicts,
    ])
  }

  func testResizeRefusesHandleUnresizableObjectAndMachineGeometryBeforeMutation() {
    let missing = assessMemoryObjectResizeWire(
      shrinks: false,
      evidence: MemoryObjectResizeEvidence(resolution: .missing))
    XCTAssertEqual(missing.outcome, .refused(.invalidHandle))
    XCTAssertEqual(missing.steps, [.resolveMemoryObject])

    var fixed = MemoryObjectResizeEvidence()
    fixed.resizable = false
    let unresizable = assessMemoryObjectResizeWire(shrinks: false, evidence: fixed)
    XCTAssertEqual(unresizable.outcome, .refused(.invalidArgument))
    XCTAssertEqual(unresizable.steps, [
      .resolveMemoryObject, .validateResizableObject,
    ])

    fixed.resizable = true
    fixed.pagesRepresentable = false
    let unrepresentable = assessMemoryObjectResizeWire(shrinks: false, evidence: fixed)
    XCTAssertEqual(unrepresentable.outcome, .refused(.invalidArgument))
    XCTAssertEqual(unrepresentable.steps, [
      .resolveMemoryObject, .validateResizableObject,
      .validateMachineGeometry,
    ])
  }

  func testCopyOnWriteSliceRevokesWritableTranslationsBeforeChildConstruction() {
    var evidence = MemoryObjectSliceEvidence(
      resolution: live(rights: 0xffff_ffff),
      writableTranslationRevocation: .failed)
    let failed = assessMemoryObjectSliceWire(copyOnWrite: true, evidence: evidence)

    XCTAssertEqual(failed.outcome, .refused(.outOfMemory))
    XCTAssertEqual(failed.steps, [
      .resolveParentObject, .validateWindowExtent, .cleanupRetiredObjects,
      .reserveChildBinding, .revokeWritableTranslations,
      .cancelEmptyReservation,
    ])

    evidence.writableTranslationRevocation = .completed
    let completed = assessMemoryObjectSliceWire(copyOnWrite: true, evidence: evidence)
    XCTAssertEqual(
      completed.outcome, .sliced(handle: 2, rights: 0x7df, inheritedOptions: 0))
    XCTAssertEqual(completed.steps, [
      .resolveParentObject, .validateWindowExtent, .cleanupRetiredObjects,
      .reserveChildBinding, .revokeWritableTranslations, .createChildObject,
      .attachChildObject, .mintChildHandle, .publishChildBinding,
    ])
  }

  func testSharedSliceHasNoRevocationAndInheritsExactRightsAndOptions() {
    let parentRights: UInt64 = 0x7df | 0x8000_0000_0000_0000
    let evidence = MemoryObjectSliceEvidence(
      resolution: live(rights: parentRights),
      parentOptions: 0x1f,
      mint: .minted(handle: 44))
    let plan = assessMemoryObjectSliceWire(copyOnWrite: false, evidence: evidence)

    XCTAssertEqual(
      plan.outcome,
      .sliced(handle: 44, rights: 0x7df, inheritedOptions: 0x16))
    XCTAssertEqual(plan.steps, [
      .resolveParentObject, .validateWindowExtent, .cleanupRetiredObjects,
      .reserveChildBinding, .createChildObject, .attachChildObject,
      .mintChildHandle, .publishChildBinding,
    ])
  }

  func testCopyOnWriteSliceDoesNotInheritContiguousButDoesInheritBackingOptions() {
    let evidence = MemoryObjectSliceEvidence(
      resolution: live(), parentOptions: 0x1f, mint: .minted(handle: 45))
    let plan = assessMemoryObjectSliceWire(copyOnWrite: true, evidence: evidence)

    XCTAssertEqual(
      plan.outcome,
      .sliced(handle: 45, rights: 0x7df, inheritedOptions: 0x14))
  }

  func testSliceValidationPrecedesStorageAndPublicationFailureOrdersRollback() {
    var evidence = MemoryObjectSliceEvidence()
    evidence.extentContained = false
    let extent = assessMemoryObjectSliceWire(copyOnWrite: false, evidence: evidence)
    XCTAssertEqual(extent.outcome, .refused(.outOfRange))
    XCTAssertEqual(extent.steps, [.resolveParentObject, .validateWindowExtent])

    evidence.extentContained = true
    evidence.mint = .minted(handle: 19)
    evidence.publication = .failed(discardMintedHandle: true)
    let publish = assessMemoryObjectSliceWire(copyOnWrite: false, evidence: evidence)
    XCTAssertEqual(publish.outcome, .refused(.internal))
    XCTAssertEqual(publish.steps, [
      .resolveParentObject, .validateWindowExtent, .cleanupRetiredObjects,
      .reserveChildBinding, .createChildObject, .attachChildObject,
      .mintChildHandle, .publishChildBinding, .discardMintedHandle,
      .abandonUnpublishedBinding, .reclaimAbandonedObjects,
    ])
  }

  func testMemoryWriteCopiesUserBytesBeforeBackingMutationAndOwnsPartialPrefix() {
    let chunks = [
      MemoryObjectCopyChunkEvidence(),
      MemoryObjectCopyChunkEvidence(userCopySucceeds: true, backingSucceeds: false),
      MemoryObjectCopyChunkEvidence(),
    ]
    let evidence = MemoryObjectCopyEvidence(resolution: live(), chunks: chunks)
    let plan = assessMemoryObjectCopyWire(direction: .write, length: 1025, evidence: evidence)

    XCTAssertEqual(
      plan.outcome,
      .refused(error: .unsupported, completedBytes: 512, stage: .backing(chunk: 1)))
    XCTAssertEqual(plan.steps, [
      .resolveMemoryObject, .validateObjectExtent,
      .validateWriteBackingPermission, .copyChunk(0), .copyChunk(1),
    ])
  }

  func testMemoryReadReversesTheTwoHalvesOfEachCopyChunk() {
    let chunks = [MemoryObjectCopyChunkEvidence(userCopySucceeds: false, backingSucceeds: false)]
    let evidence = MemoryObjectCopyEvidence(resolution: live(), chunks: chunks)

    let write = assessMemoryObjectCopyWire(direction: .write, length: 512, evidence: evidence)
    XCTAssertEqual(
      write.outcome,
      .refused(error: .invalidArgument, completedBytes: 0, stage: .userMemory(chunk: 0)))

    let read = assessMemoryObjectCopyWire(direction: .read, length: 512, evidence: evidence)
    XCTAssertEqual(
      read.outcome,
      .refused(error: .unsupported, completedBytes: 0, stage: .backing(chunk: 0)))
    XCTAssertEqual(read.steps, [
      .resolveMemoryObject, .validateObjectExtent, .copyChunk(0),
    ])
  }

  func testMemoryCopyValidationPrecedesDataAndZeroLengthWriteSkipsBackingPermission() {
    var evidence = MemoryObjectCopyEvidence(
      resolution: live(), extentContained: false, objectWritable: false)
    let extent = assessMemoryObjectCopyWire(direction: .write, length: 1, evidence: evidence)
    XCTAssertEqual(
      extent.outcome,
      .refused(error: .outOfRange, completedBytes: 0, stage: .objectExtent))

    evidence.extentContained = true
    let zero = assessMemoryObjectCopyWire(direction: .write, length: 0, evidence: evidence)
    XCTAssertEqual(zero.outcome, .copied(byteCount: 0))
    XCTAssertEqual(zero.steps, [.resolveMemoryObject, .validateObjectExtent])

    let nonzero = assessMemoryObjectCopyWire(direction: .write, length: 1, evidence: evidence)
    XCTAssertEqual(
      nonzero.outcome,
      .refused(error: .accessDenied, completedBytes: 0, stage: .writePermission))
  }
}
