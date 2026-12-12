import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class MemoryPurgeEdgeTests: XCTestCase {
  private func assess(
    _ direction: MemoryPurgeDirection,
    evidence: MemoryPurgeEvidence = MemoryPurgeEvidence()
  ) -> MemoryPurgePlan {
    assessMemoryPurgeWire(direction: direction, evidence: evidence)
  }

  func testResolutionPrecedesDiscardableAndObjectShape() {
    for (resolution, error) in [
      (MemoryObjectResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
      (.present(objectAlive: false, rights: 0), .internal),
    ] {
      let plan = assess(.lock, evidence: MemoryPurgeEvidence(
        resolution: resolution,
        discardableCreationState: false,
        object: .unsupportedKind))
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.resolveMemoryObject])
    }
  }

  func testNondiscardableObjectStopsBeforePurgeableShapeInspection() {
    let plan = assess(.unlock, evidence: MemoryPurgeEvidence(
      discardableCreationState: false,
      object: .unsupportedKind))
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [
      .resolveMemoryObject, .validateDiscardableCreationState,
    ])
  }

  func testUnsupportedAndMissingObjectRecordsAreBadState() {
    for object in [MemoryPurgeObjectEvidence.unsupportedKind, .missingRecord] {
      let plan = assess(.lock, evidence: MemoryPurgeEvidence(object: object))
      XCTAssertEqual(plan.outcome, .refused(.badState))
      XCTAssertEqual(plan.steps, [
        .resolveMemoryObject, .validateDiscardableCreationState, .inspectPurgeableObject,
      ])
    }
  }

  func testLockUnlinksBeforeConsumingLossEpochAndReportsSurvival() {
    for (lost, survived) in [(false, true), (true, false)] {
      let plan = assess(.lock, evidence: MemoryPurgeEvidence(
        object: .purgeable(backingPresent: true, contentsLost: lost)))
      XCTAssertEqual(plan.outcome, .locked(contentsSurvived: survived))
      XCTAssertEqual(plan.steps, [
        .resolveMemoryObject, .validateDiscardableCreationState, .inspectPurgeableObject,
        .unlinkVolatileMembership, .consumeAndClearLossEpoch,
      ])
      XCTAssertFalse(plan.volatileReclaimListed)
      XCTAssertTrue(plan.lossEpochConsumed)
    }
  }

  func testUnlockMarksBeforeBackingScanAndLinksOnlyBackedObjects() {
    let backed = assess(.unlock, evidence: MemoryPurgeEvidence(
      object: .purgeable(backingPresent: true, contentsLost: true)))
    XCTAssertEqual(backed.outcome, .unlocked)
    XCTAssertEqual(backed.steps, [
      .resolveMemoryObject, .validateDiscardableCreationState, .inspectPurgeableObject,
      .markVolatile, .scanWholeObjectBacking, .linkVolatileMembership,
    ])
    XCTAssertTrue(backed.volatileReclaimListed)
    XCTAssertFalse(backed.lossEpochConsumed)

    let empty = assess(.unlock, evidence: MemoryPurgeEvidence(
      object: .purgeable(backingPresent: false, contentsLost: false)))
    XCTAssertEqual(empty.outcome, .unlocked)
    XCTAssertFalse(empty.steps.contains(.linkVolatileMembership))
    XCTAssertFalse(empty.volatileReclaimListed)
  }
  func testSealedBackingDoesNotEnterMembershipButExistingMembershipSurvivesLinkNoop() {
    let sealed = assess(.unlock, evidence: MemoryPurgeEvidence(
      object: .purgeable(backingPresent: true, contentsLost: false),
      objectSealed: true))
    XCTAssertEqual(sealed.outcome, .unlocked)
    XCTAssertTrue(sealed.steps.contains(.scanWholeObjectBacking))
    XCTAssertFalse(sealed.volatileReclaimListed)

    let alreadyLinked = assess(.unlock, evidence: MemoryPurgeEvidence(
      object: .purgeable(backingPresent: false, contentsLost: false),
      alreadyVolatileLinked: true))
    XCTAssertEqual(alreadyLinked.outcome, .unlocked)
    XCTAssertTrue(alreadyLinked.volatileReclaimListed)
  }

}
