import TarwinSched
import XCTest

private final class Machine: SchedulerMachine {
  enum Event: Equatable {
    case save(UInt64), restore(UInt64), idle
  }
  var events: [Event] = []
  func save(thread: UInt64) { events.append(.save(thread)) }
  func restore(thread: UInt64) { events.append(.restore(thread)) }
  func enterIdle() { events.append(.idle) }
}

final class SchedulerHeartTests: XCTestCase {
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
    XCTAssertEqual(heart.dispatch(now: 100_000_000), .switched(from: 2, to: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 100_000_000), 103_000_000)
    heart.machine.events.removeAll()
    XCTAssertEqual(heart.wake(3, now: 101_000_000), .switched(from: 1, to: 3))
    XCTAssertEqual(heart.machine.events, [.save(1), .restore(3)])
    // Deadline precedence interrupts, rather than cancels, the owed quantum.
    XCTAssertEqual(heart.dispatch(now: 102_000_000), .switched(from: 3, to: 1))
    guard case .switched(from: 1, to: _) = heart.dispatch(now: 104_000_000) else {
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
    XCTAssertEqual(heart.nextSliceEnd(now: 100_000_000), 105_000_000)
    XCTAssertEqual(heart.dispatch(now: 105_000_000), .switched(from: 1, to: 2))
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
}
