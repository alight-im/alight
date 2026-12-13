import TarwinSched
import XCTest

private final class Machine: SchedulerMachine {
  enum Event: Equatable {
    case save(UInt64), restore(UInt64), fpSave(UInt64, Int), fpRestore(UInt64, Int), idle
  }
  var events: [Event] = []
  func save(thread: UInt64) { events.append(.save(thread)) }
  func restore(thread: UInt64) { events.append(.restore(thread)) }
  func saveUserFPForKernel(thread: UInt64, depth: Int) { events.append(.fpSave(thread, depth)) }
  func restoreUserFPForKernel(thread: UInt64, depth: Int) { events.append(.fpRestore(thread, depth)) }
  func enterIdle() { events.append(.idle) }
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

private final class AccountingMachine: SchedulerMachine {
  enum Event: Equatable {
    case save(UInt64), restore(UInt64), idle
    case endCPU(executing: UInt64, charging: UInt64)
    case beginCPU(executing: UInt64, charging: UInt64)
  }
  var events: [Event] = []
  func save(thread: UInt64) { events.append(.save(thread)) }
  func restore(thread: UInt64) { events.append(.restore(thread)) }
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() { events.append(.idle) }
  func endCPUAccounting(executing: UInt64, charging: UInt64) {
    events.append(.endCPU(executing: executing, charging: charging))
  }
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    events.append(.beginCPU(executing: executing, charging: charging))
  }
}

final class SchedulerHeartTests: XCTestCase {

  func testKernelFloatingPointBracketForwardsLiveUserThread() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))

    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(heart.kernelFloatingPointDepth, 1)
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 0), .completed(.unchanged(thread: 7)))
    XCTAssertEqual(heart.kernelFloatingPointDepth, 0)
    XCTAssertEqual(machine.events.filter {
      if case .fpSave = $0 { return true }
      if case .fpRestore = $0 { return true }
      return false
    }, [.fpSave(7, 0), .fpRestore(7, 0)])
  }

  func testKernelFloatingPointNestingUsesStrictLIFOFrames() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    machine.events.removeAll()

    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(heart.kernelFloatingPointDepth, 2)
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 1), .nested(depth: 1))
    XCTAssertEqual(heart.kernelFloatingPointDepth, 1)
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 2), .completed(.unchanged(thread: 7)))
    XCTAssertEqual(heart.kernelFloatingPointDepth, 0)
    XCTAssertEqual(machine.events, [
      .fpSave(7, 0), .fpSave(7, 1), .fpRestore(7, 1), .fpRestore(7, 0),
    ])
  }

  func testKernelFloatingPointDefersPreemptionUntilUserStateIsLive() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 8, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    machine.events.removeAll()

    XCTAssertTrue(heart.enterKernelFloatingPoint())
    // The wake is not lost: its run-queue mutation is complete, but selection
    // and accounting ownership cannot move while the machine still executes
    // thread 7 with kernel FP state in live registers.
    XCTAssertEqual(heart.wake(8, now: 1), .unchanged(thread: 7))
    XCTAssertEqual(machine.events, [.fpSave(7, 0)])

    XCTAssertEqual(
      heart.leaveKernelFloatingPoint(now: 2), .completed(.switched(from: 7, to: 8)))
    // The user-state restore strictly precedes the eager machine-frame save;
    // kernel registers therefore cannot leak into thread 7's user frame.
    XCTAssertEqual(machine.events, [
      .fpSave(7, 0), .fpRestore(7, 0), .save(7), .restore(8),
    ])
  }

  func testKernelFloatingPointNestedInterruptPreemptionDefersOnlyToOuterExit() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 8, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    machine.events.removeAll()

    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(heart.wake(8, now: 1), .unchanged(thread: 7))
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 2), .nested(depth: 1))
    XCTAssertEqual(machine.events, [.fpSave(7, 0), .fpSave(7, 1), .fpRestore(7, 1)])
    XCTAssertEqual(
      heart.leaveKernelFloatingPoint(now: 3), .completed(.switched(from: 7, to: 8)))
    XCTAssertEqual(machine.events, [
      .fpSave(7, 0), .fpSave(7, 1), .fpRestore(7, 1),
      .fpRestore(7, 0), .save(7), .restore(8),
    ])
  }

  func testKernelFloatingPointDepthOverflowAndUnpairedLeaveFailClosed() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    for _ in 0..<SchedulerHeart<Machine>.maximumKernelFloatingPointDepth {
      XCTAssertTrue(heart.enterKernelFloatingPoint())
    }
    XCTAssertFalse(heart.enterKernelFloatingPoint())
    XCTAssertEqual(heart.kernelFloatingPointDepth, SchedulerHeart<Machine>.maximumKernelFloatingPointDepth)

    for depth in stride(from: SchedulerHeart<Machine>.maximumKernelFloatingPointDepth - 1, through: 1, by: -1) {
      XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 0), .nested(depth: depth))
    }
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 0), .completed(.remainedIdle))
    XCTAssertEqual(heart.kernelFloatingPointDepth, 0)
    XCTAssertNil(heart.leaveKernelFloatingPoint(now: 0))

    let saves = machine.events.compactMap { event -> Int? in
      guard case .fpSave(_, let depth) = event else { return nil }
      return depth
    }
    let restores = machine.events.compactMap { event -> Int? in
      guard case .fpRestore(_, let depth) = event else { return nil }
      return depth
    }
    XCTAssertEqual(saves, Array(0..<SchedulerHeart<Machine>.maximumKernelFloatingPointDepth))
    XCTAssertEqual(restores, Array(stride(
      from: SchedulerHeart<Machine>.maximumKernelFloatingPointDepth - 1, through: 0, by: -1)))
  }

  func testBlockingMachineTransitionsAreRejectedInsideKernelFloatingPoint() throws {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: Machine())
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertNil(heart.blockRunning(now: 1))
    XCTAssertNil(heart.remove(7, now: 1))
    XCTAssertEqual(heart.running, 7)
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 2), .completed(.unchanged(thread: 7)))
    XCTAssertEqual(heart.blockRunning(now: 3), .enteredIdle(from: 7))
  }

  func testRunningEffectiveClassFollowsDeadlineBudgetAndWorkIntervalBoost() throws {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: Machine())
    XCTAssertTrue(heart.createDeadline(
      id: 7, budget: 10, period: 100, deadline: 100,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(heart.runningEffectiveClass(now: 0), SchedClass.deadline)
    XCTAssertEqual(heart.runningEffectiveClass(now: 10), SchedClass.interactive)

    XCTAssertTrue(heart.propagateWorkIntervalBoost(7, enabled: true, now: 10))
    XCTAssertEqual(heart.runningEffectiveClass(now: 10), SchedClass.interactive)
    XCTAssertEqual(heart.runningEffectiveClass(now: 100), SchedClass.deadline)
  }

  func testUtilizationSampleCountsExecutionAcrossIdleAndRemoval() throws {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: Machine())
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 10), .leftIdle(to: 7))

    let first = try XCTUnwrap(heart.utilizationSample(now: 110))
    XCTAssertEqual(first, SchedulerCPUUtilizationSample(at: 110, executionNS: 100))
    XCTAssertEqual(heart.blockRunning(now: 110), .enteredIdle(from: 7))

    let idle = try XCTUnwrap(heart.utilizationSample(now: 500))
    XCTAssertEqual(idle.executionNS, 100)
    XCTAssertEqual(idle.windowSince(first)?.busyNS, 0)
    XCTAssertEqual(idle.windowSince(first)?.elapsedNS, 390)

    XCTAssertEqual(heart.wake(7, now: 500), .leftIdle(to: 7))
    let second = try XCTUnwrap(heart.utilizationSample(now: 550))
    XCTAssertEqual(second.executionNS, 150)
    XCTAssertEqual(second.windowSince(first)?.busyNS, 50)
    XCTAssertEqual(second.windowSince(first)?.elapsedNS, 440)
    XCTAssertNil(first.windowSince(second))

    XCTAssertEqual(heart.blockRunning(now: 550), .enteredIdle(from: 7))
    XCTAssertEqual(heart.remove(7, now: 550), .remainedIdle)
    let afterRemoval = try XCTUnwrap(heart.utilizationSample(now: 700))
    XCTAssertEqual(afterRemoval.executionNS, 150)
    XCTAssertEqual(afterRemoval.windowSince(second)?.busyNS, 0)
    XCTAssertNil(heart.utilizationSample(now: 699))
  }

  func testCPUAccountingHooksEncloseMachineSwitchInOrder() throws {
    let machine = AccountingMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))

    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(machine.events, [.restore(1), .beginCPU(executing: 1, charging: 1)])

    machine.events.removeAll()
    XCTAssertEqual(heart.wake(2, now: 1), .switched(from: 1, to: 2))
    XCTAssertEqual(machine.events, [
      .endCPU(executing: 1, charging: 1), .save(1),
      .restore(2), .beginCPU(executing: 2, charging: 2),
    ])

    XCTAssertEqual(heart.remove(1, now: 2), .unchanged(thread: 2))
    machine.events.removeAll()
    XCTAssertEqual(heart.blockRunning(now: 2), .enteredIdle(from: 2))
    XCTAssertEqual(machine.events, [
      .endCPU(executing: 2, charging: 2), .save(2), .idle,
    ])
  }

  func testCPUAccountingChargesDonatedServiceToCallerAtExactSwitch() throws {
    let machine = AccountingMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    machine.events.removeAll()
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 10) { true })
    XCTAssertEqual(heart.runningEffectiveClass(now: 10), SchedClass.normal)
    XCTAssertEqual(machine.events, [
      .endCPU(executing: 1, charging: 1), .save(1),
      .restore(2), .beginCPU(executing: 2, charging: 1),
    ])

    machine.events.removeAll()
    XCTAssertTrue(heart.reply(loan, now: 20) { true })
    XCTAssertEqual(machine.events, [
      .endCPU(executing: 2, charging: 1), .save(2),
      .restore(1), .beginCPU(executing: 1, charging: 1),
    ])
  }

  func testWorkIntervalBoostImmediatelyPreemptsLowerClassIncumbent() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .switched(from: 1, to: 2))

    XCTAssertTrue(heart.propagateWorkIntervalBoost(1, enabled: true, now: 1))
    XCTAssertEqual(heart.running, 1)
    XCTAssertTrue(heart.propagateWorkIntervalBoost(1, enabled: false, now: 2))
    XCTAssertEqual(heart.running, 2)
  }

  func testReadyMigrationCandidateUsesDispatchOrderAndSkipsRunningThread() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(3, now: 0), .leftIdle(to: 3))
    XCTAssertEqual(heart.wake(2, now: 0), .switched(from: 3, to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .switched(from: 2, to: 1))
    XCTAssertEqual(heart.readyMigrationCandidate(now: 1), 2)
    XCTAssertEqual(heart.migrationSnapshot(2, now: 1)?.thread, 2)
  }

  func testReadyMigrationCandidateSkipsThermallyRestrictedWork() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .unchanged(thread: 1))
    XCTAssertEqual(heart.applyThermalThrottlePolicy(
      ThermalThrottlePolicy(windowNS: 100, backgroundCapPpb: 0), now: 10),
      .enteredIdle(from: 1))
    XCTAssertNil(heart.readyMigrationCandidate(now: 10))
  }

  func testWorkIntervalBoostIsIndependentAndMigratesWithReadyThread() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(3, now: 0), .switched(from: 2, to: 3))
    XCTAssertEqual(heart.wake(1, now: 0), .switched(from: 3, to: 1))
    XCTAssertEqual(heart.readyMigrationCandidate(now: 1), 3)

    XCTAssertTrue(heart.propagateWorkIntervalBoost(2, enabled: true, now: 1))
    XCTAssertEqual(heart.readyMigrationCandidate(now: 1), 2)
    XCTAssertTrue(heart.propagateQoS(2, to: SchedClass.initiated, now: 1))
    XCTAssertTrue(heart.propagateWorkIntervalBoost(2, enabled: false, now: 1))
    XCTAssertEqual(heart.readyMigrationCandidate(now: 1), 2)
    XCTAssertTrue(heart.propagateQoS(2, to: nil, now: 1))
    XCTAssertEqual(heart.readyMigrationCandidate(now: 1), 3)

    XCTAssertTrue(heart.propagateWorkIntervalBoost(2, enabled: true, now: 1))
    XCTAssertEqual(heart.readyMigrationCandidate(now: 1), 2)
    guard let migration = heart.migrationSnapshot(2, now: 1) else { return XCTFail() }
    XCTAssertTrue(heart.exportMigration(migration, now: 1))
    let destinationMachine = Machine()
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertEqual(destination.importMigration(
      migration, now: 1, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true),
      .leftIdle(to: 2))
  }

  func testPullReadyMigrationMovesDispatchOrderedWorkToIdleCPU() throws {
    let sourceMachine = Machine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: sourceMachine)
    let destinationMachine = Machine()
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(source.create(id: 2, qos: SchedClass.normal))
    XCTAssertTrue(source.create(id: 3, qos: SchedClass.background))
    XCTAssertEqual(source.wake(3, now: 0), .leftIdle(to: 3))
    XCTAssertEqual(source.wake(2, now: 0), .switched(from: 3, to: 2))
    XCTAssertEqual(source.wake(1, now: 0), .switched(from: 2, to: 1))

    XCTAssertEqual(destination.pullReadyMigration(
      from: &source, now: 10, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true),
      .leftIdle(to: 2))
    XCTAssertEqual(destination.running, 2)
    XCTAssertNil(source.serviceTime(2, now: 10))
    XCTAssertEqual(source.readyMigrationCandidate(now: 10), 3)

    let busyMachine = Machine()
    var busy = SchedulerHeart(now: 0, identity: 3, machine: busyMachine)
    XCTAssertTrue(busy.create(id: 9, qos: SchedClass.interactive))
    XCTAssertEqual(busy.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertNil(busy.pullReadyMigration(
      from: &source, now: 10, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(source.readyMigrationCandidate(now: 10), 3)
  }

  func testMigrationMovesReadyThreadAndRejectsDuplicateImport() throws {
    let sourceMachine = Machine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: sourceMachine)
    let destinationMachine = Machine()
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(source.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(source.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(source.wake(1, now: 0), .switched(from: 2, to: 1))

    let migration = try XCTUnwrap(source.migrationSnapshot(2, now: 10))
    XCTAssertTrue(migration.isReady)
    XCTAssertEqual(migration.schedulingClass, SchedClass.background)
    XCTAssertEqual(migration.realtimeReservationPpb, 0)
    XCTAssertTrue(destination.canImportMigration(
      migration, now: 10, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(source.exportMigration(migration, now: 10))
    XCTAssertNil(source.serviceTime(2, now: 10))
    XCTAssertFalse(source.exportMigration(migration, now: 10))

    XCTAssertEqual(destination.importMigration(
      migration, now: 10, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true),
      .leftIdle(to: 2))
    XCTAssertEqual(destination.running, 2)
    XCTAssertEqual(destination.serviceTime(2, now: 10), 0)
    XCTAssertNil(destination.importMigration(
      migration, now: 10, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  }

  func testMigrationPreservesStarvationAgeAcrossCPUs() throws {
    let sourceMachine = Machine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: sourceMachine)
    let destinationMachine = Machine()
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(source.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(source.wake(1, now: 0), .switched(from: 2, to: 1))
    let migration = try XCTUnwrap(source.migrationSnapshot(2, now: 10))
    XCTAssertTrue(source.exportMigration(migration, now: 10))

    XCTAssertTrue(destination.create(id: 9, qos: SchedClass.interactive))
    XCTAssertEqual(destination.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertEqual(destination.importMigration(
      migration, now: 101_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true),
      .switched(from: 9, to: 2))
  }

  func testMigrationPreservesSleepingDeadlineBudgetAndReservation() throws {
    let sourceMachine = Machine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: sourceMachine)
    let destinationMachine = Machine()
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertTrue(source.createDeadline(
      id: 1, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    let reservation = reservationPpb(2_000_000, 10_000_000, 10_000_000)
    XCTAssertEqual(source.cpu.deadlineUsedPpb, reservation)
    XCTAssertEqual(source.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.blockRunning(now: 1_000_000), .enteredIdle(from: 1))

    let migration = try XCTUnwrap(source.migrationSnapshot(1, now: 1_000_000))
    XCTAssertFalse(migration.isReady)
    XCTAssertEqual(migration.schedulingClass, SchedClass.deadline)
    XCTAssertEqual(migration.realtimeReservationPpb, reservation)
    XCTAssertFalse(destination.canImportMigration(
      migration, now: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 0, entitled: true))
    XCTAssertFalse(destination.canImportMigration(
      migration, now: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false))
    XCTAssertTrue(destination.canImportMigration(
      migration, now: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(source.exportMigration(migration, now: 1_000_000))
    XCTAssertEqual(source.cpu.deadlineUsedPpb, 0)

    XCTAssertEqual(destination.importMigration(
      migration, now: 1_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true), .remainedIdle)
    XCTAssertEqual(destination.cpu.deadlineUsedPpb, reservation)
    XCTAssertEqual(destination.wake(1, now: 1_000_000), .leftIdle(to: 1))
    XCTAssertEqual(destination.serviceTime(1, now: 1_000_000), 1_000_000)
    XCTAssertEqual(destination.nextSliceEnd(now: 1_000_000), 2_000_000)
  }

  func testMigrationRejectsRunningThreadAndStaleSnapshot() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .switched(from: 2, to: 1))
    XCTAssertNil(heart.migrationSnapshot(1, now: 0))

    let stale = try XCTUnwrap(heart.migrationSnapshot(2, now: 0))
    XCTAssertEqual(heart.dispatch(now: 10), .unchanged(thread: 1))
    XCTAssertFalse(heart.exportMigration(stale, now: 10))
    let fresh = try XCTUnwrap(heart.migrationSnapshot(2, now: 10))
    XCTAssertTrue(heart.exportMigration(fresh, now: 10))
  }

  func testDirectServiceCallAndReplySwitchMachineContexts() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(waiting.transition, .enteredIdle(from: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    machine.events.removeAll()
    XCTAssertNil(heart.call(10, waiting: waiting.receiver, now: 100) { false })
    XCTAssertEqual(machine.events, [])
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })
    XCTAssertEqual(heart.running, 2)
    XCTAssertEqual(machine.events, [.save(1), .restore(2)])
    XCTAssertEqual(heart.serviceTime(1, now: 200), 200)
    XCTAssertEqual(heart.serviceTime(2, now: 200), 0)

    machine.events.removeAll()
    XCTAssertFalse(heart.reply(loan, now: 200) { false })
    XCTAssertEqual(machine.events, [])
    XCTAssertTrue(heart.reply(loan, now: 200) { true })
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(machine.events, [.save(2), .restore(1)])
    XCTAssertFalse(heart.reply(loan, now: 200) { true })
  }

  /// A server that replies and waits in one operation is parked for its
  /// service when the caller runs again: the next call switches straight to
  /// it, it was never runnable in between, and the token it parked under
  /// before is spent.
  func testReplyAndWaitLeavesTheServerParkedForTheNextCall() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })

    machine.events.removeAll()
    guard case .failed = heart.replyAndWait(loan, now: 200, deliver: { false }) else {
      return XCTFail("a failed delivery changed the run queue")
    }
    XCTAssertEqual(heart.running, 2)
    XCTAssertEqual(machine.events, [])
    guard case .parked(let again) = heart.replyAndWait(loan, now: 200, deliver: { true }) else {
      return XCTFail("the server was not parked")
    }
    XCTAssertEqual(again.service, 10)
    XCTAssertEqual(again.thread, 2)
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(machine.events, [.save(2), .restore(1)])
    // The server has the higher class: had the reply made it runnable, a
    // selection would run it. It is parked, so the caller stays.
    XCTAssertEqual(heart.dispatch(now: 300), .unchanged(thread: 1))
    XCTAssertFalse(heart.reply(loan, now: 300) { true })
    XCTAssertFalse(heart.revoke(loan, now: 300))
    XCTAssertNil(heart.call(10, waiting: waiting.receiver, now: 300) { true })

    machine.events.removeAll()
    let second = try XCTUnwrap(heart.call(10, waiting: again, now: 400) { true })
    XCTAssertEqual(heart.running, 2)
    XCTAssertEqual(machine.events, [.save(1), .restore(2)])
    XCTAssertTrue(heart.reply(second, now: 500) { true })
    // Runnable now, in its own higher class: it is the one selected.
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(heart.dispatch(now: 500), .switched(from: 1, to: 2))
    // The caller was charged for both services; the server for neither.
    XCTAssertEqual(heart.serviceTime(2, now: 500), 0)
  }

  /// A parked-again server leaves its wait as any receiver does.
  func testAServerParkedByReplyAndWaitCanBeWithdrawn() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })
    guard case .parked(let again) = heart.replyAndWait(loan, now: 200, deliver: { true }) else {
      return XCTFail("the server was not parked")
    }
    XCTAssertNil(heart.withdraw(waiting.receiver, now: 300))
    XCTAssertEqual(heart.withdraw(again, now: 300), .switched(from: 1, to: 2))
    XCTAssertNil(heart.withdraw(again, now: 300))
  }

  func testDirectReplySchedulesImmediateDeadlinePreemption() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.createDeadline(
      id: 2, budget: 1_000_000, period: 10_000_000, deadline: 2_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })
    XCTAssertTrue(heart.reply(loan, now: 200) { true })
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(heart.nextSliceEnd(now: 200), 200)
    XCTAssertEqual(heart.dispatch(now: 200), .switched(from: 1, to: 2))
  }

  func testDirectReplySchedulesEarlierSameClassDeadline() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.createDeadline(
      id: 1, budget: 1_000_000, period: 20_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(heart.createDeadline(
      id: 2, budget: 1_000_000, period: 10_000_000, deadline: 2_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })
    XCTAssertTrue(heart.reply(loan, now: 200) { true })
    XCTAssertEqual(heart.nextSliceEnd(now: 200), 200)
    XCTAssertEqual(heart.dispatch(now: 200), .switched(from: 1, to: 2))
  }

  func testDirectReplySchedulesEarlierEligibleVirtualDeadline() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal, priority: -16, slice: 20_000_000))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal, priority: 15, slice: 1_000_000))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })
    XCTAssertTrue(heart.reply(loan, now: 200) { true })
    XCTAssertEqual(heart.nextSliceEnd(now: 200), 200)
    XCTAssertEqual(heart.dispatch(now: 200), .switched(from: 1, to: 2))
  }

  func testIneligibleEarlierVirtualDeadlinePreemptsAtEligibilityBoundary() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal, priority: -16, slice: 20_000_000))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal, priority: 15, slice: 1_000_000))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .switched(from: 1, to: 2))

    XCTAssertEqual(heart.dispatch(now: 1_000_000), .switched(from: 2, to: 1))
    // Thread 2 finished a one-millisecond, weight-32 request 531,250/33
    // virtual nanoseconds ahead of the class clock's exact rational position.
    // With both runnable weights in the class clock denominator, eligibility
    // returns after exactly 31,250 real nanoseconds; its 1,062,500 ns virtual
    // deadline then beats thread 1's. Carried fractions make probing one
    // nanosecond early cost no virtual time.
    XCTAssertEqual(heart.nextSliceEnd(now: 1_000_000), 1_031_250)
    XCTAssertEqual(heart.dispatch(now: 1_031_249), .unchanged(thread: 1))
    XCTAssertEqual(heart.dispatch(now: 1_031_250), .switched(from: 1, to: 2))
  }

  func testRevokingPreemptedServiceDoesNotSwitchCurrentThread() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 10) { true })
    XCTAssertEqual(heart.wake(3, now: 20), .switched(from: 2, to: 3))

    machine.events.removeAll()
    XCTAssertTrue(heart.revoke(loan, now: 30))
    XCTAssertEqual(machine.events, [])
    XCTAssertEqual(heart.running, 3)
    XCTAssertEqual(heart.blockRunning(now: 30), .switched(from: 3, to: 1))
    XCTAssertEqual(machine.events, [.save(3), .restore(1)])
  }

  func testRevokingPreemptedServiceDispatchesHigherClassServer() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 10) { true })
    XCTAssertEqual(heart.wake(3, now: 20), .switched(from: 2, to: 3))

    machine.events.removeAll()
    XCTAssertTrue(heart.revoke(loan, now: 30))
    XCTAssertEqual(heart.running, 2)
    XCTAssertEqual(machine.events, [.save(3), .restore(2)])
    XCTAssertEqual(heart.serviceTime(1, now: 40), 20)
    XCTAssertEqual(heart.serviceTime(2, now: 40), 10)
    XCTAssertFalse(heart.reply(loan, now: 40) { true })
  }

  func testRevokingRunningServiceCanRetainItsMachineContext() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 10) { true })

    machine.events.removeAll()
    XCTAssertTrue(heart.revoke(loan, now: 20))
    XCTAssertEqual(heart.running, 2)
    XCTAssertEqual(machine.events, [])
    XCTAssertEqual(heart.serviceTime(1, now: 30), 20)
    XCTAssertEqual(heart.serviceTime(2, now: 30), 10)
  }

  func testInheritedQoSChangesImmediatelyRedispatch() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .switched(from: 2, to: 1))
    machine.events.removeAll()
    XCTAssertTrue(heart.propagateQoS(2, to: SchedClass.interactive, now: 10))
    XCTAssertEqual(heart.running, 2)
    XCTAssertEqual(machine.events, [.save(1), .restore(2)])
    machine.events.removeAll()
    XCTAssertFalse(heart.propagateQoS(2, to: SchedClass.deadline, now: 20))
    XCTAssertEqual(machine.events, [])
    XCTAssertTrue(heart.propagateQoS(2, to: nil, now: 20))
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(machine.events, [.save(2), .restore(1)])
  }

  /// Effective-class reporting separates the frequency input edge from exact
  /// inherited wait state: inheritance hidden below the thread's own class is
  /// recorded, but it is not an effective-class change.
  func testInheritanceReportsOnlyEffectiveClassChanges() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    var change = heart.inheritClassReportingEffectiveChange(
      1, SchedClass.utility, now: 1)
    XCTAssertTrue(change.applied)
    XCTAssertFalse(change.effectiveChanged)
    XCTAssertEqual(heart.effectiveClass(of: 1, now: 1), SchedClass.normal)

    change = heart.inheritClassReportingEffectiveChange(
      1, SchedClass.interactive, now: 2)
    XCTAssertTrue(change.applied)
    XCTAssertTrue(change.effectiveChanged)
    XCTAssertEqual(heart.effectiveClass(of: 1, now: 2), SchedClass.interactive)

    change = heart.inheritClassReportingEffectiveChange(
      1, SchedClass.interactive, now: 3)
    XCTAssertTrue(change.applied)
    XCTAssertFalse(change.effectiveChanged)

    change = heart.inheritClassReportingEffectiveChange(1, nil, now: 4)
    XCTAssertTrue(change.applied)
    XCTAssertTrue(change.effectiveChanged)
    XCTAssertEqual(heart.effectiveClass(of: 1, now: 4), SchedClass.normal)
  }

  /// An inherited class and a withdrawn receiver can be recorded without a
  /// selection: the running thread stays until the next dispatch.
  func testClassAndReceiverChangesCanWaitForTheNextDispatch() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .switched(from: 2, to: 1))
    machine.events.removeAll()
    XCTAssertTrue(heart.inheritClass(2, SchedClass.interactive, now: 10))
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(machine.events, [])
    // What the owner was given is unchanged by what it is lent.
    XCTAssertEqual(heart.ownClass(of: 2), SchedClass.background)
    XCTAssertNil(heart.ownClass(of: 9))
    XCTAssertEqual(heart.dispatch(now: 10), .switched(from: 1, to: 2))
    XCTAssertTrue(heart.inheritClass(2, nil, now: 20))
    XCTAssertEqual(heart.running, 2)
    XCTAssertEqual(heart.dispatch(now: 20), .switched(from: 2, to: 1))

    XCTAssertEqual(heart.wake(3, now: 20), .switched(from: 1, to: 3))
    let waiting = try XCTUnwrap(heart.waitForService(9, now: 30))
    XCTAssertEqual(heart.running, 1)
    machine.events.removeAll()
    XCTAssertTrue(heart.makeReceiverReady(waiting.receiver, now: 40))
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(machine.events, [])
    XCTAssertFalse(heart.makeReceiverReady(waiting.receiver, now: 40))
    XCTAssertEqual(heart.dispatch(now: 40), .switched(from: 1, to: 3))
  }

  func testBlockedServiceResumesOnDonatedContext() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })
    XCTAssertEqual(heart.blockRunning(now: 200), .enteredIdle(from: 2))
    XCTAssertNil(heart.wake(1, now: 300))
    XCTAssertEqual(heart.serviceTime(1, now: 300), 200)
    XCTAssertEqual(heart.wake(2, now: 500), .leftIdle(to: 2))
    XCTAssertEqual(heart.serviceTime(1, now: 600), 300)
    XCTAssertEqual(heart.serviceTime(2, now: 600), 0)
    XCTAssertTrue(heart.reply(loan, now: 600) { true })
    XCTAssertEqual(heart.running, 1)
  }

  func testRevokingBlockedServiceWakesCallerButNotServer() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 100) { true })
    XCTAssertEqual(heart.blockRunning(now: 200), .enteredIdle(from: 2))
    machine.events.removeAll()
    XCTAssertTrue(heart.revoke(loan, now: 300))
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(machine.events, [.restore(1)])
    XCTAssertFalse(heart.reply(loan, now: 300) { true })
    XCTAssertEqual(heart.blockRunning(now: 300), .enteredIdle(from: 1))
    XCTAssertEqual(heart.wake(2, now: 400), .leftIdle(to: 2))
  }

  func testBlockedDeadlineDonationKeepsItsRemainingBudget() throws {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.createDeadline(
      id: 1, budget: 2_000_000, period: 10_000_000, deadline: 8_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 0) { true })
    XCTAssertEqual(heart.blockRunning(now: 1_000_000), .enteredIdle(from: 2))
    XCTAssertEqual(heart.wake(3, now: 1_000_000), .leftIdle(to: 3))
    XCTAssertEqual(heart.wake(2, now: 5_000_000), .switched(from: 3, to: 2))
    XCTAssertEqual(heart.nextSliceEnd(now: 5_000_000), 6_000_000)
    XCTAssertEqual(heart.serviceTime(1, now: 5_000_000), 1_000_000)
    XCTAssertTrue(heart.reply(loan, now: 5_000_000) { true })
  }

  func testDispatchSavesOutgoingBeforeRestoringIncoming() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.machine.events, [.restore(1)])

    heart.machine.events.removeAll()
    XCTAssertEqual(heart.wake(2, now: 10), .switched(from: 1, to: 2))
    XCTAssertEqual(heart.machine.events, [.save(1), .restore(2)])

    heart.machine.events.removeAll()
    XCTAssertEqual(heart.dispatch(now: 11), .unchanged(thread: 2))
    XCTAssertEqual(heart.machine.events, [])
  }

  func testBlockingLastThreadEntersIdleAndWakeLeavesIdle() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    heart.machine.events.removeAll()

    XCTAssertEqual(heart.blockRunning(now: 20), .enteredIdle(from: 7))
    XCTAssertEqual(heart.machine.events, [.save(7), .idle])
    XCTAssertEqual(heart.dispatch(now: 21), .remainedIdle)

    heart.machine.events.removeAll()
    XCTAssertEqual(heart.wake(7, now: 22), .leftIdle(to: 7))
    XCTAssertEqual(heart.machine.events, [.restore(7)])
  }

  func testPreemptionPolicyComesFromRunQueueNotMachine() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal, slice: 1_000_000))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal, slice: 1_000_000))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 1), .unchanged(thread: 1))

    heart.machine.events.removeAll()
    XCTAssertEqual(heart.dispatch(now: 1_000_001), .switched(from: 1, to: 2))
    XCTAssertEqual(heart.machine.events, [.save(1), .restore(2)])
    XCTAssertEqual(heart.nextSliceEnd(now: 1_000_001), 2_000_001)
  }

  func testBlockingReadyThreadDoesNotSwitchTheIncumbent() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 1), .unchanged(thread: 1))
    heart.machine.events.removeAll()
    XCTAssertEqual(heart.block(2, now: 2), .unchanged(thread: 1))
    XCTAssertEqual(heart.machine.events, [])
    XCTAssertEqual(heart.dispatch(now: 3), .unchanged(thread: 1))
  }

  func testInvalidWakeAndBlockedStatesDoNotSwitch() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertNil(heart.wake(99, now: 0))
    XCTAssertNil(heart.blockRunning(now: 0))
    XCTAssertEqual(heart.machine.events, [])
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertNil(heart.wake(1, now: 1))
    XCTAssertEqual(heart.machine.events, [.restore(1)])
  }

  func testDeadlineWakePreemptsStarvationQuantum() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(heart.createDeadline(
      id: 3, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .switched(from: 1, to: 2))
    XCTAssertEqual(heart.dispatch(now: 100_000_001), .switched(from: 2, to: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 100_000_001), 103_000_001)
    heart.machine.events.removeAll()
    XCTAssertEqual(heart.wake(3, now: 101_000_000), .switched(from: 1, to: 3))
    XCTAssertEqual(heart.machine.events, [.save(1), .restore(3)])
    // Deadline precedence interrupts, rather than cancels, the owed quantum.
    XCTAssertEqual(heart.dispatch(now: 102_000_000), .switched(from: 3, to: 1))
    guard case .switched(from: 1, to: _) = heart.dispatch(now: 104_000_001) else {
      return XCTFail("the completed starvation quantum must yield to a higher class")
    }
  }

  func testDeadlineTimerChargesElapsedService() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.createDeadline(
      id: 2, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .unchanged(thread: 2))
    XCTAssertEqual(heart.nextSliceEnd(now: 1_000_000), 2_000_000)
    XCTAssertEqual(heart.dispatch(now: 2_000_000), .switched(from: 2, to: 1))
  }

  func testLoneDeadlineSchedulesBudgetAndReplenishmentEvents() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.createDeadline(
      id: 1, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 0), 2_000_000)
    XCTAssertEqual(heart.dispatch(now: 2_000_000), .unchanged(thread: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 2_000_000), 10_000_000)
    XCTAssertEqual(heart.dispatch(now: 10_000_000), .unchanged(thread: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 10_000_000), 12_000_000)
    XCTAssertTrue(heart.reclassify(1, qos: SchedClass.normal, now: 10_000_000))
    XCTAssertNil(heart.nextSliceEnd(now: 10_000_000))
  }

  func testThrottledDeadlineReleasesBeforeIncumbentSliceEnds() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.createDeadline(
      id: 2, budget: 1_000_000, period: 3_000_000, deadline: 3_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .unchanged(thread: 2))
    XCTAssertEqual(heart.dispatch(now: 1_000_000), .switched(from: 2, to: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 1_000_000), 3_000_000)
    XCTAssertEqual(heart.dispatch(now: 3_000_000), .switched(from: 1, to: 2))
  }

  func testDeadlineAccountingAcrossManyPeriods() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.createDeadline(
      id: 2, budget: 4, period: 10, deadline: 10,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .unchanged(thread: 2))

    let now: UInt64 = 1_000_000_000_007
    XCTAssertEqual(heart.serviceTime(2, now: now), now)
    XCTAssertEqual(heart.dispatch(now: now), .switched(from: 2, to: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: now), now + 3)
    XCTAssertEqual(heart.dispatch(now: now + 3), .switched(from: 1, to: 2))
    XCTAssertEqual(heart.nextSliceEnd(now: now + 3), now + 7)
  }

  func testStarvationBoundInterruptsAnUnexpiredSlice() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive, slice: 20_000_000))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 5_000_000), .unchanged(thread: 1))
    for tick: UInt64 in [20, 40, 60, 80, 100] {
      XCTAssertEqual(heart.dispatch(now: tick * 1_000_000), .unchanged(thread: 1))
    }
    XCTAssertEqual(heart.nextSliceEnd(now: 100_000_000), 105_000_001)
    XCTAssertEqual(heart.dispatch(now: 105_000_001), .switched(from: 1, to: 2))
  }

  func testStarvationTimerDoesNotPreemptDeadlineBudget() {
    let machine = Machine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.createDeadline(
      id: 1, budget: 500_000_000, period: 1_000_000_000, deadline: 1_000_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .unchanged(thread: 1))
    XCTAssertEqual(heart.dispatch(now: 100_000_000), .unchanged(thread: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 100_000_000), 103_000_000)
  }

  func testPullReadyMigrationKeepsClusterDeadlineLedgerConsistent() throws {
    let sourceMachine = Machine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: sourceMachine)
    let destinationMachine = Machine()
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertTrue(source.createDeadline(
      id: 1, budget: 2_000_000, period: 10_000_000, deadline: 5_000_000,
      jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertTrue(source.createDeadline(
      id: 2, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 200_000_000, jobLimitPpb: .max, entitled: true))
    XCTAssertEqual(source.wake(1, now: 0), .leftIdle(to: 1))
    _ = source.wake(2, now: 0)
    XCTAssertEqual(source.readyMigrationCandidate(now: 1), 2)

    var storage = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 2)
    storage.withUnsafeMutableBufferPointer { buffer in
      var ledger = DeadlineClusterLedger(storage: buffer)
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.addCluster(1, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.admit(
        200_000_001, into: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      let reservation = reservationPpb(2_000_000, 10_000_000, 10_000_000)
      XCTAssertTrue(ledger.admit(
        reservation, into: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      let sourceBefore = ledger.usedPpb(of: 0)

      // Destination cluster full to its 90% cap: nothing migrates.
      XCTAssertTrue(ledger.admit(
        900_000_000, into: 1, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertNil(destination.pullReadyMigration(
        from: &source, now: 1, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
        ledger: &ledger, sourceCluster: 0, destinationCluster: 1))
      XCTAssertEqual(ledger.usedPpb(of: 0), sourceBefore)
      XCTAssertEqual(ledger.usedPpb(of: 1), 900_000_000)
      XCTAssertEqual(source.readyMigrationCandidate(now: 1), 2)

      // Releasing one reservation at the destination opens exactly enough
      // room for the migrating thread.
      XCTAssertTrue(ledger.release(700_000_000, from: 1))
      XCTAssertEqual(destination.pullReadyMigration(
        from: &source, now: 1, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
        ledger: &ledger, sourceCluster: 0, destinationCluster: 1),
        .leftIdle(to: 2))
      XCTAssertEqual(ledger.usedPpb(of: 0), sourceBefore.map { $0 - reservation })
      XCTAssertEqual(ledger.usedPpb(of: 1), 200_000_000 + reservation)
      XCTAssertNil(source.readyMigrationCandidate(now: 1))
      XCTAssertEqual(destination.cpu.deadlineUsedPpb, reservation)
    }
  }
}
