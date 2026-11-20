import TarwinSched
import XCTest

/// Class mutation on live threads: realtime admission and revocation with the
/// reservation total repaid exactly, admission failure atomic, and runnable
/// threads arming their first budget in place.
final class ReclassifyTests: XCTestCase {
  func testPreflightMatchesAdmissionWithoutChangingReservations() {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.canReclassify(1, qos: SchedClass.utility, now: 0))
    XCTAssertFalse(cpu.canReclassify(99, qos: SchedClass.utility, now: 0))
    XCTAssertFalse(cpu.canReclassify(1, qos: SchedClass.deadline, now: 0))
    XCTAssertFalse(cpu.canReclassifyDeadline(
      1, budget: 950, period: 1_000, deadline: 1_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(cpu.deadlineUsedPpb, 0)
    XCTAssertTrue(cpu.canReclassifyDeadline(
      1, budget: 400, period: 1_000, deadline: 1_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 500_000_000, entitled: true))
    XCTAssertEqual(cpu.deadlineUsedPpb, 0)
    XCTAssertTrue(cpu.reclassifyDeadline(
      1, budget: 400, period: 1_000, deadline: 1_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 500_000_000, entitled: true))
    XCTAssertTrue(cpu.canReclassifyDeadline(
      1, budget: 300, period: 1_000, deadline: 1_000, now: 0,
      jobUsedPpb: 100_000_000, jobLimitPpb: 500_000_000, entitled: true))
    XCTAssertFalse(cpu.canReclassifyDeadline(
      1, budget: 450, period: 1_000, deadline: 1_000, now: 0,
      jobUsedPpb: 100_000_000, jobLimitPpb: 500_000_000, entitled: true))
    XCTAssertEqual(cpu.deadlineUsedPpb, 400_000_000)
  }

  func testDeadlineAdmissionOutranksInteractiveAndRepaysOnRevocation() throws {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    // Promote thread 2 to realtime: it outranks the incumbent interactive.
    XCTAssertTrue(cpu.reclassifyDeadline(
      2, budget: 100_000, period: 1_000_000, deadline: 500_000, now: 10,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertGreaterThan(cpu.deadlineUsedPpb, 0)
    XCTAssertEqual(cpu.select(now: 10, yield: true), 2)
    // Revocation repays the reservation exactly and drops the thread back.
    XCTAssertTrue(cpu.reclassify(2, qos: SchedClass.normal, now: 20))
    XCTAssertEqual(cpu.deadlineUsedPpb, 0)
  }

  func testDeadlineAdmissionFailureIsAtomic() throws {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(cpu.wake(1, now: 0))
    // Over-subscribed request: budget beyond the deadline is no reservation
    // at all, and an unentitled request refuses even a valid one.
    XCTAssertFalse(cpu.reclassifyDeadline(
      1, budget: 600_000, period: 1_000_000, deadline: 500_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertFalse(cpu.reclassifyDeadline(
      1, budget: 100_000, period: 1_000_000, deadline: 500_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false))
    XCTAssertEqual(cpu.deadlineUsedPpb, 0)
    // The failed admissions changed nothing: a valid admission still succeeds.
    XCTAssertTrue(cpu.reclassifyDeadline(
      1, budget: 100_000, period: 1_000_000, deadline: 500_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  }

  func testDeadlineReadmissionNetsTheReplacedReservation() throws {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.reclassifyDeadline(
      1, budget: 800_000, period: 1_000_000, deadline: 800_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    let held = cpu.deadlineUsedPpb
    XCTAssertGreaterThan(held, 0)
    // Re-admitting a smaller policy judges against the total net of the
    // reservation being replaced; it must not count twice.
    XCTAssertTrue(cpu.reclassifyDeadline(
      1, budget: 100_000, period: 1_000_000, deadline: 500_000, now: 10,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertLessThan(cpu.deadlineUsedPpb, held)
  }

  func testReclassifyRefusesDeadlineClassAndUnknownThreads() throws {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal))
    // The realtime transition belongs to reclassifyDeadline alone.
    XCTAssertFalse(cpu.reclassify(1, qos: SchedClass.deadline, now: 0))
    XCTAssertFalse(cpu.reclassify(99, qos: SchedClass.utility, now: 0))
    XCTAssertFalse(cpu.reclassifyDeadline(
      99, budget: 100_000, period: 1_000_000, deadline: 500_000, now: 0,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  }

  func testReclassifyMovesWeightBetweenClasses() throws {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    // Normal outranks background while both are ready.
    XCTAssertEqual(cpu.select(now: 0), 2)
    // Promoting the background thread past the incumbent flips the choice.
    XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.interactive, now: 10))
    XCTAssertEqual(cpu.select(now: 10, yield: true), 1)
  }

  func testClassChangeUsesDestinationClock() {
    for inherited in [false, true] {
      var cpu = BootstrapCPU(now: 0)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background, slice: 1_000_000))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 1)
      for step in 1...20 {
        XCTAssertEqual(cpu.select(now: UInt64(step) * 1_000_000), 1)
      }
      XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.interactive, slice: 1_000_000))
      XCTAssertTrue(cpu.wake(2, now: 20_000_000))
      XCTAssertEqual(cpu.select(now: 20_000_000), 2)
      if inherited {
        XCTAssertTrue(cpu.propagateQoS(1, to: SchedClass.interactive, now: 20_000_000))
      } else {
        XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.interactive, now: 20_000_000))
      }
      XCTAssertEqual(cpu.select(now: 20_000_000), 1)
    }
  }

  func testClassChangeDoesNotGrantAStaleClockWindfall() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.interactive, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    for step in 1...20 {
      XCTAssertEqual(cpu.select(now: UInt64(step) * 1_000_000), 2)
    }
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(1, now: 20_000_000))
    XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.interactive, now: 20_000_000))
    XCTAssertEqual(cpu.select(now: 20_000_000), 1)
    XCTAssertEqual(cpu.select(now: 21_000_000), 2)
  }

  func testSleepingThreadChangesClockBeforeWake() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    for step in 1...20 {
      XCTAssertEqual(cpu.select(now: UInt64(step) * 1_000_000), 1)
    }
    XCTAssertTrue(cpu.sleep(1, now: 20_000_000))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.interactive, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(2, now: 20_000_000))
    XCTAssertEqual(cpu.select(now: 20_000_000), 2)
    XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.interactive, now: 20_000_000))
    XCTAssertTrue(cpu.wake(1, now: 20_000_000))
    XCTAssertEqual(cpu.select(now: 20_000_000), 1)
  }

  func testDeadlineRoundTripRebasesBothClassTransitions() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    for step in 1...20 {
      XCTAssertEqual(cpu.select(now: UInt64(step) * 1_000_000), 1)
    }
    XCTAssertTrue(cpu.reclassifyDeadline(
      1, budget: 2_000_000, period: 10_000_000, deadline: 8_000_000, now: 20_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(2, now: 20_000_000))
    XCTAssertEqual(cpu.select(now: 20_000_000), 1)
    XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.normal, now: 21_000_000))
    XCTAssertEqual(cpu.select(now: 21_000_000), 1)
  }

  func testDeadlineReadmissionCannotReplenishConsumedBudget() {
    for demote in [false, true] {
      var cpu = BootstrapCPU(now: 0)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive, slice: 1_000_000))
      XCTAssertTrue(cpu.createDeadline(
        id: 2, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
        slice: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)
      XCTAssertEqual(cpu.select(now: 2_000_000), 1)
      if demote {
        XCTAssertTrue(cpu.reclassify(2, qos: SchedClass.normal, now: 2_000_000))
      }
      XCTAssertTrue(cpu.reclassifyDeadline(
        2, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000, now: 2_000_000,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
      XCTAssertEqual(cpu.select(now: 2_000_000), 1)
      XCTAssertEqual(cpu.select(now: 10_000_000), 2)
    }
  }

  func testDeadlineBudgetReductionRetainsPriorConsumption() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive, slice: 1_000_000))
    XCTAssertTrue(cpu.createDeadline(
      id: 2, budget: 4_000_000, period: 10_000_000, deadline: 10_000_000,
      slice: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertTrue(cpu.reclassifyDeadline(
      2, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000, now: 3_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(cpu.select(now: 3_000_000), 1)
    XCTAssertTrue(cpu.reclassifyDeadline(
      2, budget: 4_000_000, period: 10_000_000, deadline: 10_000_000, now: 3_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(cpu.select(now: 3_000_000), 2)
    XCTAssertEqual(cpu.nextSliceEnd(now: 3_000_000), 4_000_000)
    XCTAssertEqual(cpu.select(now: 4_000_000), 1)
  }

  func testPeriodChangeRequiresPriorReservationToExpire() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.createDeadline(
      id: 1, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    XCTAssertFalse(cpu.canReclassifyDeadline(
      1, budget: 500_000, period: 1_000_000, deadline: 1_000_000, now: 2_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertFalse(cpu.reclassifyDeadline(
      1, budget: 500_000, period: 1_000_000, deadline: 1_000_000, now: 2_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.normal, now: 2_000_000))
    XCTAssertFalse(cpu.canReclassifyDeadline(
      1, budget: 500_000, period: 1_000_000, deadline: 1_000_000, now: 2_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.canReclassifyDeadline(
      1, budget: 500_000, period: 1_000_000, deadline: 1_000_000, now: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.reclassifyDeadline(
      1, budget: 500_000, period: 1_000_000, deadline: 1_000_000, now: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  }

  func testRevokedDeadlineCooldownSurvivesMigration() {
    var source = BootstrapCPU(now: 0, identity: 1)
    var destination = BootstrapCPU(now: 0, identity: 2)
    XCTAssertTrue(source.createDeadline(
      id: 1, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(source.wake(1, now: 0))
    XCTAssertEqual(source.select(now: 0), 1)
    XCTAssertTrue(source.sleep(1, now: 2_000_000))
    XCTAssertTrue(source.reclassify(1, qos: SchedClass.normal, now: 2_000_000))

    guard let migration = source.migrationSnapshot(1, now: 2_000_000) else {
      return XCTFail("revoked realtime thread must remain migratable")
    }
    XCTAssertEqual(migration.realtimeReservationPpb, 0)
    XCTAssertTrue(destination.canImportMigration(
      migration, now: 2_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000,
      entitled: true))
    XCTAssertTrue(source.exportMigration(migration, now: 2_000_000))
    XCTAssertTrue(destination.importMigration(
      migration, now: 2_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000,
      entitled: true))

    XCTAssertFalse(destination.canReclassifyDeadline(
      1, budget: 500_000, period: 1_000_000, deadline: 1_000_000, now: 2_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(destination.canReclassifyDeadline(
      1, budget: 500_000, period: 1_000_000, deadline: 1_000_000, now: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  }
}
