import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class MemoryCachePolicyEdgeTests: XCTestCase {
  private func assess(
    policy: MemoryCachePolicyWire = .uncached,
    evidence: MemoryCachePolicyEvidence = MemoryCachePolicyEvidence()
  ) -> MemoryCachePolicyPlan {
    assessMemoryCachePolicyWire(policy: policy, evidence: evidence)
  }

  func testDriverEntitlementPrecedesObjectResolution() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      callerHasDriverEntitlement: false,
      resolution: .missing))
    XCTAssertEqual(plan.outcome, .refused(.notEntitled))
    XCTAssertEqual(plan.steps, [.validateDriverEntitlement])
    XCTAssertNil(plan.objectVisits)
  }

  func testHandleResolutionUsesMemoryObjectOrder() {
    for (resolution, error) in [
      (MemoryObjectResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
      (.present(objectAlive: false, rights: 0), .internal),
    ] {
      let plan = assess(evidence: MemoryCachePolicyEvidence(resolution: resolution))
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.validateDriverEntitlement, .resolveMemoryObject])
    }
  }

  func testDeviceOnlyPolicyProvesDeviceMemoryBeforeDomainResolution() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      deviceMemory: false,
      domainPages: nil))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [
      .validateDriverEntitlement, .resolveMemoryObject, .validateDeviceMemoryNeed,
    ])
    XCTAssertNil(plan.domainPages)
  }

  func testOrdinaryPolicySkipsDeviceCheckButStillRequiresDomain() {
    let plan = assess(
      policy: .writeCombining,
      evidence: MemoryCachePolicyEvidence(deviceMemory: false, domainPages: nil))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [
      .validateDriverEntitlement, .resolveMemoryObject, .resolveCachePolicyDomain,
    ])
  }

  func testNonzeroDomainRevocationPrecedesMutationAndFailureIsOutOfMemory() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      domainPages: 7,
      revocation: .failed))
    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.steps, [
      .validateDriverEntitlement, .resolveMemoryObject, .validateDeviceMemoryNeed,
      .resolveCachePolicyDomain, .revokeDomainTranslations,
    ])
    XCTAssertNil(plan.objectVisits)
    XCTAssertEqual(plan.domainPages, 7)
  }

  func testZeroPageDomainDoesNotRevoke() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      domainPages: 0,
      revocation: .failed,
      currentPolicy: .uncached))
    XCTAssertEqual(plan.outcome, .applied(policy: .uncached))
    XCTAssertFalse(plan.steps.contains(.revokeDomainTranslations))
    XCTAssertTrue(plan.generationAdvanced)
  }

  func testMMIOWriteBackRefusalPublishesOwnerVisitBeforeSharedWalk() {
    let plan = assess(
      policy: .writeBack,
      evidence: MemoryCachePolicyEvidence(
        currentPolicy: .device,
        sharedViews: [MemoryCachePolicySharedViewEvidence()]))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.objectVisits, 1)
    XCTAssertEqual(plan.sharedViewCount, 0)
    XCTAssertFalse(plan.steps.contains(.validateSharedViewChain))
  }

  func testSharedChainValidationCountsTheCorruptEntry() {
    var corrupt = MemoryCachePolicySharedViewEvidence()
    corrupt.ownerMatches = false
    let plan = assess(evidence: MemoryCachePolicyEvidence(sharedViews: [
      MemoryCachePolicySharedViewEvidence(), corrupt,
    ]))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.objectVisits, 3)
    XCTAssertEqual(plan.sharedViewCount, 1)
    XCTAssertTrue(plan.steps.contains(.validateSharedViewChain))
  }

  func testSealedSharedViewCountsAndStopsTheChain() {
    var sealed = MemoryCachePolicySharedViewEvidence()
    sealed.sealed = true
    let plan = assess(evidence: MemoryCachePolicyEvidence(sharedViews: [
      MemoryCachePolicySharedViewEvidence(), sealed, MemoryCachePolicySharedViewEvidence(),
    ]))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.objectVisits, 3)
    XCTAssertEqual(plan.sharedViewCount, 1)
  }

  func testUnchangedPolicyBypassesFileBackingAndSeparationButAdvancesGeneration() {
    let plan = assess(
      policy: .uncached,
      evidence: MemoryCachePolicyEvidence(
        currentPolicy: .uncached,
        ownerFileBacked: true,
        ownerIsContiguous: true,
        separationScan: .failed(.fileLeasePresent(page: 0))))
    XCTAssertEqual(plan.outcome, .applied(policy: .uncached))
    XCTAssertFalse(plan.policyChanged)
    XCTAssertTrue(plan.generationAdvanced)
    XCTAssertFalse(plan.steps.contains(.scanCopyOnWritePages))
    XCTAssertEqual(plan.damage, .none)
  }

  func testChangedFileBackedPolicyStopsBeforePageScan() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      currentPolicy: .writeCombining,
      ownerFileBacked: true,
      separationScan: .failed(.fileLeasePresent(page: 0))))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertTrue(plan.policyChanged)
    XCTAssertFalse(plan.steps.contains(.scanCopyOnWritePages))
    XCTAssertFalse(plan.generationAdvanced)
  }

  func testSeparationScanFailureHasNoCopyDamage() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      currentPolicy: .writeCombining,
      separationScan: .failed(.pinnedFrame(page: 3))))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertTrue(plan.steps.contains(.scanCopyOnWritePages))
    XCTAssertFalse(plan.steps.contains(.compareSeparationCopyNeed))
    XCTAssertEqual(plan.damage, .none)
    XCTAssertFalse(plan.generationAdvanced)
  }

  func testInsufficientFreePagesIsPreflightBeforeCopying() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      currentPolicy: .writeCombining,
      separationScan: .completed(sharedCopiesRequired: 2),
      freeOrdinaryPages: 1,
      copyAllocation: .allocationFailed(completedCopies: 1)))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertTrue(plan.steps.contains(.compareSeparationCopyNeed))
    XCTAssertFalse(plan.steps.contains(.separateCopyOnWriteFrames))
    XCTAssertEqual(plan.damage, .none)
  }

  func testAllocationFailureLeavesExactCompletedSeparationPrefix() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      currentPolicy: .writeCombining,
      separationScan: .completed(sharedCopiesRequired: 3),
      freeOrdinaryPages: 3,
      copyAllocation: .allocationFailed(completedCopies: 2)))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.damage, .separatedCopyOnWriteFrames(2))
    XCTAssertFalse(plan.generationAdvanced)
    XCTAssertFalse(plan.steps.contains(.mutateOwnerCachePolicy))
  }

  func testSuccessMutatesOwnerThenSharedViewsAndAdvancesGeneration() {
    let plan = assess(evidence: MemoryCachePolicyEvidence(
      currentPolicy: .writeCombining,
      sharedViews: [MemoryCachePolicySharedViewEvidence(), MemoryCachePolicySharedViewEvidence()],
      separationScan: .completed(sharedCopiesRequired: 2),
      freeOrdinaryPages: 2))
    XCTAssertEqual(plan.outcome, .applied(policy: .uncached))
    XCTAssertEqual(plan.objectVisits, 3)
    XCTAssertEqual(plan.sharedViewCount, 2)
    XCTAssertTrue(plan.policyChanged)
    XCTAssertTrue(plan.generationAdvanced)
    XCTAssertEqual(plan.damage, .none)
    XCTAssertEqual(plan.steps, [
      .validateDriverEntitlement, .resolveMemoryObject, .validateDeviceMemoryNeed,
      .resolveCachePolicyDomain, .revokeDomainTranslations, .validateOwnerMutation,
      .validateSharedViewChain, .scanCopyOnWritePages, .compareSeparationCopyNeed,
      .separateCopyOnWriteFrames, .mutateOwnerCachePolicy, .mutateSharedViewCachePolicies,
    ])
  }
}
