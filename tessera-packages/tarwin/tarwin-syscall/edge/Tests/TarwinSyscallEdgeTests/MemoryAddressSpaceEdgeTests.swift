import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class MemoryAddressSpaceEdgeTests: XCTestCase {
  private func fragment(
    _ size: UInt64 = 4096,
    protection: MemoryProtectionWire = .readWrite,
    readRight: Bool = true,
    writeRight: Bool = true,
    executeRight: Bool = true,
    objectPresent: Bool = true,
    objectPermitsProtection: Bool = true
  ) -> MemoryRangeFragmentEvidence {
    MemoryRangeFragmentEvidence(
      size: size, protection: protection, readRight: readRight, writeRight: writeRight,
      executeRight: executeRight, objectPresent: objectPresent,
      objectPermitsProtection: objectPermitsProtection)
  }

  func testProtectValidatesWholeRangeThenRevokesOnlyLostAuthorities() {
    let plan = assessMemoryProtectWire(
      length: 8192, target: .read,
      evidence: MemoryProtectMutableEvidence(fragments: [
        fragment(4096, protection: .readWrite),
        fragment(4096, protection: .readExecute),
      ]))
    XCTAssertEqual(plan.outcome, .changed(revocation: .writeOrExecute))
    XCTAssertEqual(plan.translationsRevoked, .writeOrExecute)
    XCTAssertEqual(plan.splitRecordsOnFailure, 0)
    XCTAssertEqual(plan.steps, [
      .validateWholeRange, .selectTranslationRevocation,
      .revokeTranslations, .mutateProtection,
    ])
  }

  func testProtectStrengtheningOrUnchangedAccessHasNoRevocation() {
    let plan = assessMemoryProtectWire(
      length: 4096, target: .readWrite,
      evidence: MemoryProtectMutableEvidence(fragments: [fragment(4096, protection: .read)]))
    XCTAssertEqual(plan.outcome, .changed(revocation: nil))
    XCTAssertEqual(plan.steps, [.validateWholeRange, .selectTranslationRevocation, .mutateProtection])
  }

  func testProtectNoneUsesFullRevocationOnlyWhenAccessExisted() {
    let accessible = assessMemoryProtectWire(
      length: 4096, target: .none,
      evidence: MemoryProtectMutableEvidence(fragments: [fragment(4096, protection: .read)]))
    XCTAssertEqual(accessible.outcome, .changed(revocation: .all))

    let alreadyNone = assessMemoryProtectWire(
      length: 4096, target: .none,
      evidence: MemoryProtectMutableEvidence(fragments: [fragment(4096, protection: .none)]))
    XCTAssertEqual(alreadyNone.outcome, .changed(revocation: nil))
  }

  func testProtectHoleAndAuthorityValidationPrecedeAllMutation() {
    let hole = assessMemoryProtectWire(
      length: 8192, target: .read,
      evidence: MemoryProtectMutableEvidence(fragments: [fragment(4096)]))
    XCTAssertEqual(hole.outcome, .refused(.notFound))
    XCTAssertEqual(hole.steps, [.validateWholeRange])

    let noWrite = assessMemoryProtectWire(
      length: 4096, target: .readWrite,
      evidence: MemoryProtectMutableEvidence(fragments: [fragment(4096, writeRight: false)]))
    XCTAssertEqual(noWrite.outcome, .refused(.accessDenied))
    XCTAssertEqual(noWrite.steps, [.validateWholeRange])

    let missingObject = assessMemoryProtectWire(
      length: 4096, target: .read,
      evidence: MemoryProtectMutableEvidence(fragments: [fragment(4096, objectPresent: false)]))
    XCTAssertEqual(missingObject.outcome, .refused(.internal))

    let objectRefused = assessMemoryProtectWire(
      length: 4096, target: .readWrite,
      evidence: MemoryProtectMutableEvidence(fragments: [
        fragment(4096, objectPermitsProtection: false)
      ]))
    XCTAssertEqual(objectRefused.outcome, .refused(.accessDenied))
  }

  func testProtectRevocationFailureAndMutationCapacityKeepExactOrder() {
    let revoked = assessMemoryProtectWire(
      length: 4096, target: .read,
      evidence: MemoryProtectMutableEvidence(
        fragments: [fragment(4096, protection: .readWrite)], revocation: .failed))
    XCTAssertEqual(revoked.outcome, .refused(.outOfMemory))
    XCTAssertEqual(revoked.steps, [
      .validateWholeRange, .selectTranslationRevocation, .revokeTranslations,
    ])

    let capacity = assessMemoryProtectWire(
      length: 4096, target: .read,
      evidence: MemoryProtectMutableEvidence(
        fragments: [fragment(4096, protection: .readWrite)], mutation: .capacityUnavailable))
    XCTAssertEqual(capacity.outcome, .refused(.outOfMemory))
    XCTAssertEqual(capacity.translationsRevoked, .write)
    XCTAssertEqual(capacity.splitRecordsOnFailure, 0)
    XCTAssertEqual(capacity.steps, [
      .validateWholeRange, .selectTranslationRevocation,
      .revokeTranslations, .mutateProtection,
    ])
  }

  func testProtectSplitFailureKeepsRevocationAndCompletedFragmentation() {
    let plan = assessMemoryProtectWire(
      length: 8192, target: .read,
      evidence: MemoryProtectMutableEvidence(
        fragments: [fragment(8192, protection: .readWrite)],
        mutation: .splitIncomplete(completedSplits: 1)))

    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.translationsRevoked, .write)
    XCTAssertEqual(plan.splitRecordsOnFailure, 1)
  }

  func testUnmapRevokesBeforeMetadataAndCleansOnlyAfterSuccess() {
    let success = assessMemoryUnmapWire(
      revocation: .completed,
      transform: .transformed(removedMappings: 3, reservationSplit: true))
    XCTAssertEqual(success.outcome, .unmapped(removedMappings: 3, reservationSplit: true))
    XCTAssertEqual(success.steps, [
      .revokeTranslations, .transformMappingsAndReservations, .cleanupInternalObjects,
    ])
  }

  func testUnmapRevocationFailureDoesNotReachMetadata() {
    let plan = assessMemoryUnmapWire(
      revocation: .failed,
      transform: .transformed(removedMappings: 1, reservationSplit: false))
    XCTAssertEqual(plan.outcome, .refused(.outOfMemory, translationsRevoked: false))
    XCTAssertEqual(plan.steps, [.revokeTranslations])
  }

  func testUnmapMetadataFailureCannotRecallCompletedRevocation() {
    for transform in [
      MemoryUnmapTransformEvidence.spanningReservationPreflightUnavailable,
      .mappingSplitCapacityUnavailable,
    ] {
      let plan = assessMemoryUnmapWire(revocation: .completed, transform: transform)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument, translationsRevoked: true))
      XCTAssertEqual(plan.mutationDamage, .none)
      XCTAssertEqual(plan.steps, [.revokeTranslations, .transformMappingsAndReservations])
    }
  }

  func testUnmapFailureOwnsExactSplitAndRemovalDamage() {
    let split = assessMemoryUnmapWire(
      revocation: .completed,
      transform: .edgeSplitIncomplete(completedSplits: 1))
    XCTAssertEqual(split.outcome, .refused(.invalidArgument, translationsRevoked: true))
    XCTAssertEqual(split.mutationDamage, .splitOnly(1))

    let corrupt = assessMemoryUnmapWire(
      revocation: .completed,
      transform: .corruptPartialFragment(removedMappings: 2, completedSplits: 1))
    XCTAssertEqual(corrupt.outcome, .refused(.invalidArgument, translationsRevoked: true))
    XCTAssertEqual(corrupt.mutationDamage, .removedMappings(2, splitRecords: 1))

    let reservation = assessMemoryUnmapWire(
      revocation: .completed,
      transform: .reservationClaimFailedAfterUnmap(removedMappings: 3, completedSplits: 2))
    XCTAssertEqual(reservation.outcome, .refused(.invalidArgument, translationsRevoked: true))
    XCTAssertEqual(reservation.mutationDamage, .removedMappings(3, splitRecords: 2))
  }

  func testReservePlacementPrecedesFixedReservationInsertion() {
    let hinted = assessMemoryReserveWire(
      hint: 0x4000,
      placement: .fit(base: 0x8000, source: .hint), insertion: .inserted)
    XCTAssertEqual(hinted.outcome, .reserved(base: 0x8000, placement: .hint))
    XCTAssertEqual(hinted.steps, [.selectPlacement, .insertReservation])

    let drawn = assessMemoryReserveWire(
      hint: 0,
      placement: .fit(base: 0x2000, source: .drawn), insertion: .inserted)
    XCTAssertEqual(drawn.outcome, .reserved(base: 0x2000, placement: .drawn))

    let fallback = assessMemoryReserveWire(
      hint: 0,
      placement: .fit(base: 0x1000, source: .fallback), insertion: .inserted)
    XCTAssertEqual(fallback.outcome, .reserved(base: 0x1000, placement: .fallback))
  }

  func testReservePlacementFailureDoesNotConsumeInsertion() {
    for placement in [MemoryPlacementEvidence.noFit, .entropyUnavailable] {
      let plan = assessMemoryReserveWire(hint: 0, placement: placement, insertion: .refused)
      XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
      XCTAssertEqual(plan.steps, [.selectPlacement])
    }
  }

  func testReserveRejectsPlacementEvidenceInconsistentWithHintPath() {
    let wrongSource = assessMemoryReserveWire(
      hint: 0x4000,
      placement: .fit(base: 0x8000, source: .drawn), insertion: .inserted)
    XCTAssertEqual(wrongSource.outcome, .refused(.internal))
    XCTAssertEqual(wrongSource.steps, [.selectPlacement])

    let impossibleEntropy = assessMemoryReserveWire(
      hint: 0x4000, placement: .entropyUnavailable, insertion: .inserted)
    XCTAssertEqual(impossibleEntropy.outcome, .refused(.internal))
    XCTAssertEqual(impossibleEntropy.steps, [.selectPlacement])
  }

  func testReserveInsertionFailureIsAfterSelectedPlacement() {
    let plan = assessMemoryReserveWire(
      hint: 0x4000,
      placement: .fit(base: 0x8000, source: .hint), insertion: .refused)
    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(plan.steps, [.selectPlacement, .insertReservation])
  }

  func testQueryHoleNeverPublishesUserRecord() {
    let plan = assessMemoryQueryWire(space: .hole, copy: .faulted)
    XCTAssertEqual(plan.outcome, .refused(.notFound))
    XCTAssertEqual(plan.steps, [.queryAddressSpace])
  }

  func testQueryMappingAndReservationAnswersPublishCompleteRecord() {
    let mapping = MemoryQueryMappingEvidence(
      base: 0x4000, size: 8192, protection: .readWrite, options: 17,
      objectKoid: 99, objectOffset: 4096, committedBytes: 4096)
    let mappingPlan = assessMemoryQueryWire(space: .mapping(mapping), copy: .written)
    XCTAssertEqual(mappingPlan.outcome, .answered(.mapping(mapping)))
    XCTAssertEqual(mappingPlan.steps, [.queryAddressSpace, .publishFixedRecord])

    let reservationPlan = assessMemoryQueryWire(
      space: .reservation(base: 0x8000, size: 4096), copy: .written)
    XCTAssertEqual(reservationPlan.outcome, .answered(.reservation(base: 0x8000, size: 4096)))
  }

  func testQueryCopyFaultLeavesNoPartialRecord() {
    let mapping = MemoryQueryMappingEvidence(
      base: 0x4000, size: 4096, protection: .read, options: 0,
      objectKoid: 7, objectOffset: 0, committedBytes: 0)
    let plan = assessMemoryQueryWire(space: .mapping(mapping), copy: .faulted)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.queryAddressSpace, .publishFixedRecord])
  }
}
