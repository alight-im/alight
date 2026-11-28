import TarwinSyscallEdge
import XCTest

private func vectorIssue(
  _ before: [UInt8], _ after: [UInt8]
) -> VectorFramePreservationIssue? {
  before.withUnsafeBytes { old in
    after.withUnsafeBytes { new in
      vectorFramePreservationIssue(before: old, after: new)
    }
  }
}

final class VectorStateEdgeTests: XCTestCase {
  func testSyscallVectorFrameIsExactOpaqueByteEquality() {
    let before = (0..<128).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
    XCTAssertNil(vectorIssue(before, before))

    var changed = before
    changed[17] ^= 0x80
    changed[19] ^= 1
    XCTAssertEqual(
      vectorIssue(before, changed),
      .byteMutated(offset: 17, before: before[17], after: changed[17]))
    XCTAssertEqual(
      vectorIssue(before, Array(before.dropLast())),
      .frameLengthChanged(before: 128, after: 127))
  }

  func testFirstUseOfEachExtendedUnitTrapsExactlyOncePerThread() {
    var state = ThreadExtendedVectorState()
    XCTAssertEqual(state.use(.sve), .trapToEnable)
    XCTAssertEqual(state.use(.sve), .executeWithoutTrap)
    XCTAssertEqual(state.use(.amx), .trapToEnable)
    XCTAssertEqual(state.use(.sme), .trapToEnable)
    XCTAssertEqual(state.use(.amx), .executeWithoutTrap)
    XCTAssertTrue(state.isSavedAtThreadSwitch(.sve))
    XCTAssertTrue(state.isSavedAtThreadSwitch(.sme))
    XCTAssertTrue(state.isSavedAtThreadSwitch(.amx))
    XCTAssertEqual(state.usedUnitMask, ExtendedVectorUnit.allMask)
  }

  func testLazySwitchPlanSavesOrdinaryStateAndOnlyUsedExtendedUnits() {
    var state = ThreadExtendedVectorState()
    let emptyPlan = ThreadVectorSwitchPlan(threadState: state)
    XCTAssertTrue(emptyPlan.savesOrdinaryState)
    XCTAssertFalse(emptyPlan.saves(.sve))
    XCTAssertFalse(emptyPlan.saves(.sme))
    XCTAssertFalse(emptyPlan.saves(.amx))

    _ = state.use(.sme)
    let plan = ThreadVectorSwitchPlan(threadState: state)
    XCTAssertFalse(plan.saves(.sve))
    XCTAssertTrue(plan.saves(.sme))
    XCTAssertFalse(plan.saves(.amx))
    XCTAssertNil(vectorSwitchPlanIssue(expectedThreadState: state, produced: plan))
    XCTAssertEqual(state.maskForMigration(), state.usedUnitMask)
  }

  func testSwitchPlanConformanceDropsNoUsedUnitAndSavesNoUnusedUnit() {
    var state = ThreadExtendedVectorState()
    _ = state.use(.sve)
    XCTAssertEqual(
      vectorSwitchPlanIssue(
        expectedThreadState: state,
        produced: ThreadVectorSwitchPlan(
          savesOrdinaryState: false, extendedUnitMask: ExtendedVectorUnit.sve.bit)),
      .ordinaryStateOmitted)
    XCTAssertEqual(
      vectorSwitchPlanIssue(
        expectedThreadState: state,
        produced: ThreadVectorSwitchPlan(savesOrdinaryState: true, extendedUnitMask: 0)),
      .usedUnitOmitted(.sve))
    XCTAssertEqual(
      vectorSwitchPlanIssue(
        expectedThreadState: state,
        produced: ThreadVectorSwitchPlan(
          savesOrdinaryState: true,
          extendedUnitMask: ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit)),
      .unusedUnitSaved(.amx))
    XCTAssertEqual(
      vectorSwitchPlanIssue(
        expectedThreadState: state,
        produced: ThreadVectorSwitchPlan(savesOrdinaryState: true, extendedUnitMask: 0x80)),
      .unknownExtendedBits(0x80))
    XCTAssertFalse(ThreadExtendedVectorState.exactUsedUnitMask(0x80))
    XCTAssertTrue(ThreadExtendedVectorState.exactUsedUnitMask(ExtendedVectorUnit.allMask))
  }
}
