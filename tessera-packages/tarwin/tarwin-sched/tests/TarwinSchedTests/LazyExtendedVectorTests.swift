import TarwinSched
import TarwinTime
import XCTest

private final class VectorMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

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

  func testFirstUseMaskBelongsToRunningMachineThreadAndSurvivesMigration() throws {
    var source = SchedulerHeart(now: 0, identity: 1, machine: VectorMachine())
    var destination = SchedulerHeart(now: 0, identity: 2, machine: VectorMachine())
    XCTAssertTrue(source.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(source.create(id: 8, qos: SchedClass.normal))
    XCTAssertEqual(source.wake(7, now: 0), .leftIdle(to: 7))

    XCTAssertNil(source.noteExtendedVectorFirstUse(.sve, thread: 8, now: 0))
    XCTAssertEqual(source.noteExtendedVectorFirstUse(.sve, thread: 7, now: 0), true)
    XCTAssertEqual(source.noteExtendedVectorFirstUse(.sve, thread: 7, now: 1), false)
    XCTAssertEqual(source.noteExtendedVectorFirstUse(.amx, thread: 7, now: 1), true)
    XCTAssertEqual(
      source.extendedVectorSaveMask(of: 7),
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit)
    XCTAssertEqual(source.extendedVectorSaveMask(of: 8), 0)

    XCTAssertEqual(source.blockRunning(now: 2), .enteredIdle(from: 7))
    let migration = try XCTUnwrap(source.migrationSnapshot(7, now: 2))
    XCTAssertEqual(
      migration.extendedVectorSaveMask,
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit)
    XCTAssertTrue(destination.canImportMigration(
      migration, now: 2, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(source.exportMigration(migration, now: 2))
    XCTAssertNil(source.extendedVectorSaveMask(of: 7))
    XCTAssertEqual(destination.importMigration(
      migration, now: 2, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true),
      .remainedIdle)
    XCTAssertEqual(
      destination.extendedVectorSaveMask(of: 7),
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit)
  }

  func testDonatedServiceRecordsVectorUseOnServerNotChargingCaller() throws {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: VectorMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(9, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(9, waiting: waiting.receiver, now: 1) { true })

    XCTAssertEqual(heart.noteExtendedVectorFirstUse(.sme, thread: 1, now: 2), nil)
    XCTAssertEqual(heart.noteExtendedVectorFirstUse(.sme, thread: 2, now: 2), true)
    XCTAssertTrue(heart.reply(loan, now: 3) { true })
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 2), ExtendedVectorUnit.sme.bit)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 1), 0)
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
