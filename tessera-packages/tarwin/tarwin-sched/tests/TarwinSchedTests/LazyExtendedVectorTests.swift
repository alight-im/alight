import TarwinSched
import TarwinTime
import XCTest

final class LazyExtendedVectorTests: XCTestCase {

  func testFirstUseEnablesOnceAndOnlyUsedUnitsEnterSaveMask() {
    var state = LazyExtendedVectorState()
    XCTAssertEqual(state.saveMask, 0)
    XCTAssertFalse(state.uses(.sve))

    XCTAssertTrue(state.noteFirstUse(.sve))
    XCTAssertTrue(state.uses(.sve))
    XCTAssertEqual(state.saveMask, ExtendedVectorUnit.sve.bit)

    XCTAssertFalse(state.noteFirstUse(.sve))
    XCTAssertEqual(state.saveMask, ExtendedVectorUnit.sve.bit)

    XCTAssertTrue(state.noteFirstUse(.amx))
    XCTAssertEqual(state.saveMask, ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit)
    XCTAssertFalse(state.uses(.sme))
  }

  func testTimerToleranceFollowsSpecifiedQoSBands() {
    XCTAssertEqual(timerTolerance(forSchedulingClass: SchedClass.deadline).limit(interval: 10_000_000), 0)
    XCTAssertEqual(timerTolerance(forSchedulingClass: SchedClass.interactive).limit(interval: 10_000_000), 1_000_000)
    XCTAssertEqual(timerTolerance(forSchedulingClass: SchedClass.initiated).limit(interval: 10_000_000), 5_000_000)
    XCTAssertEqual(timerTolerance(forSchedulingClass: SchedClass.normal).limit(interval: 10_000_000), 5_000_000)
    XCTAssertEqual(timerTolerance(forSchedulingClass: SchedClass.utility).limit(interval: 10_000_000), 5_000_000)
    XCTAssertEqual(timerTolerance(forSchedulingClass: SchedClass.background).limit(interval: 20_000_000_000), 1_000_000_000)
    XCTAssertEqual(timerTolerance(forSchedulingClass: SchedClass.background).limit(interval: 1_000_000), 100_000)
  }
}
