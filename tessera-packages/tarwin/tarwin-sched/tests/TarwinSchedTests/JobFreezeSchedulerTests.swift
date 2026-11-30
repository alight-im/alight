import TarwinSched
import XCTest

private final class FreezeMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

final class JobFreezeSchedulerTests: XCTestCase {
  func testStoppedThreadCannotDispatchUntilReleased() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: FreezeMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    XCTAssertEqual(heart.stopAtUserReturn(1, now: 10), .enteredIdle(from: 1))
    XCTAssertEqual(heart.isStoppedAtUserReturn(1), true)
    XCTAssertEqual(heart.runnableLoad, 0)
    XCTAssertEqual(heart.dispatch(now: 20), .remainedIdle)

    XCTAssertEqual(heart.releaseFromUserReturnStop(1, now: 30), .leftIdle(to: 1))
    XCTAssertEqual(heart.isStoppedAtUserReturn(1), false)
    XCTAssertEqual(heart.runnableLoad, 1)
  }

  func testStateUserReturnStopMutatesWithoutMachineSwitch() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: FreezeMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    XCTAssertTrue(heart.stateUserReturnStop(1, stopped: true, now: 10))
    XCTAssertEqual(heart.isStoppedAtUserReturn(1), true)
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(heart.dispatch(now: 10), .enteredIdle(from: 1))

    XCTAssertTrue(heart.stateUserReturnStop(1, stopped: false, now: 20))
    XCTAssertEqual(heart.running, 0)
    XCTAssertEqual(heart.dispatch(now: 20), .leftIdle(to: 1))
  }

  func testMigrationPreservesUserReturnStopAndPullSkipsFrozenWork() {
    var source = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(source.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(source.wake(7, now: 0))
    XCTAssertTrue(source.setStoppedAtUserReturn(7, stopped: true, now: 0))
    XCTAssertEqual(source.runnableLoad, 0)
    XCTAssertNil(source.readyMigrationCandidate(now: 0))

    guard let migration = source.migrationSnapshot(7, now: 0) else {
      XCTFail("missing migration snapshot")
      return
    }
    XCTAssertTrue(migration.isStoppedAtUserReturn)

    var destination = BootstrapCPU(now: 0, identity: 2)
    XCTAssertTrue(destination.canImportMigration(
      migration, now: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertTrue(source.exportMigration(migration, now: 0))
    XCTAssertTrue(destination.importMigration(
      migration, now: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertEqual(destination.isStoppedAtUserReturn(7), true)
    XCTAssertEqual(destination.runnableLoad, 0)
    XCTAssertNil(destination.readyMigrationCandidate(now: 0))
  }

  func testHigherClassReadyThreadCannotBypassFreezeVeto() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: FreezeMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.stopAtUserReturn(1, now: 0), .unchanged(thread: 2))
    XCTAssertEqual(heart.wake(1, now: 10), .unchanged(thread: 2))
    XCTAssertEqual(heart.running, 2)
    // A frozen competitor cannot win a future dispatch and must not program
    // an immediate timer storm; its release is the operation that redispatches.
    XCTAssertNil(heart.nextSliceEnd(now: 10))
  }
}
