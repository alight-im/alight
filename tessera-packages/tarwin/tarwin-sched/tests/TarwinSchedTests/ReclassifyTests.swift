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
}
