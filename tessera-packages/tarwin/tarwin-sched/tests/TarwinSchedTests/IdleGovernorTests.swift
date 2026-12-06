import TarwinSched
import TarwinTime
import XCTest

private final class IdleMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

private final class StatefulIdleMachine: SchedulerMachine {
  var plainEntries = 0
  var states: [Int?] = []

  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() { plainEntries += 1 }
  func enterIdle(state: Int?) { states.append(state) }
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

private func idlePolicy(interactive: UInt64 = 20, background: UInt64 = 1_000) -> IdleLatencyPolicy {
  IdleLatencyPolicy(
    background: background, utility: 500, normal: 200, initiated: 100,
    interactive: interactive, deadline: 5)
}

private func idleStates() -> [IdleState] {
  [
    IdleState(power: 2, entryLatency: 1, exitLatency: 10, targetResidency: 0),
    IdleState(power: 1, entryLatency: 1, exitLatency: 30, targetResidency: 0),
  ]
}

final class IdleGovernorTests: XCTestCase {
  func testTightestResidentEffectiveClassControlsSelection() {
    let states = idleStates()

    var backgroundOnly = SchedulerHeart(now: 0, identity: 1, machine: IdleMachine())
    XCTAssertTrue(backgroundOnly.create(id: 1, qos: SchedClass.background))
    states.withUnsafeBufferPointer { buffer in
      let plan = prepareIdleGovernor(
        heart: &backgroundOnly, now: 100, nextWakeAt: 10_100, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertEqual(plan.state, 1)
      XCTAssertEqual(plan.predictedIdleNS, 10_000)
      XCTAssertEqual(plan.wakeLatencyToleranceNS, 1_000)
    }

    var mixed = SchedulerHeart(now: 0, identity: 1, machine: IdleMachine())
    XCTAssertTrue(mixed.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(mixed.create(id: 2, qos: SchedClass.interactive))
    states.withUnsafeBufferPointer { buffer in
      let plan = prepareIdleGovernor(
        heart: &mixed, now: 100, nextWakeAt: 10_100, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertEqual(plan.state, 0)
      XCTAssertEqual(plan.wakeLatencyToleranceNS, 20)
    }
  }

  func testEmptyResidentMixIsUnboundedAndPastWakePredictsZero() {
    let states = idleStates()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: IdleMachine())
    states.withUnsafeBufferPointer { buffer in
      let open = prepareIdleGovernor(
        heart: &heart, now: 100, nextWakeAt: nil, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertEqual(open.state, 1)
      XCTAssertEqual(open.predictedIdleNS, .max)
      XCTAssertEqual(open.wakeLatencyToleranceNS, .max)

      let past = prepareIdleGovernor(
        heart: &heart, now: 100, nextWakeAt: 100, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertNil(past.state)
      XCTAssertEqual(past.predictedIdleNS, 0)
    }
  }

  func testDeadlineClassUsesItsOwnTighterTolerance() {
    let states = idleStates()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: IdleMachine())
    XCTAssertTrue(heart.createDeadline(
      id: 3, budget: 1_000, period: 10_000, deadline: 10_000,
      jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    states.withUnsafeBufferPointer { buffer in
      let plan = prepareIdleGovernor(
        heart: &heart, now: 100, nextWakeAt: 10_100, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertEqual(plan.wakeLatencyToleranceNS, 5)
      XCTAssertNil(plan.state)
    }
  }

  func testCompletedIdleResidenciesShapeLaterStateSelection() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: IdleMachine())
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(heart.blockRunning(now: 10), .enteredIdle(from: 7))
    XCTAssertEqual(heart.wake(7, now: 110), .leftIdle(to: 7))
    XCTAssertEqual(heart.idlePredictor.completedIntervals, 1)
    XCTAssertEqual(heart.blockRunning(now: 120), .enteredIdle(from: 7))

    let states = [
      IdleState(power: 2, entryLatency: 1, exitLatency: 10, targetResidency: 0),
      IdleState(power: 1, entryLatency: 1, exitLatency: 10, targetResidency: 500),
    ]
    states.withUnsafeBufferPointer { buffer in
      let learned = prepareIdleGovernor(
        heart: &heart, now: 120, nextWakeAt: 1_120, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertEqual(learned.predictedIdleNS, 100)
      XCTAssertEqual(learned.state, 0)

      let capped = prepareIdleGovernor(
        heart: &heart, now: 120, nextWakeAt: 150, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertEqual(capped.predictedIdleNS, 30)
    }

    XCTAssertEqual(heart.wake(7, now: 130), .leftIdle(to: 7))
    XCTAssertEqual(heart.blockRunning(now: 140), .enteredIdle(from: 7))
    states.withUnsafeBufferPointer { buffer in
      let shortened = prepareIdleGovernor(
        heart: &heart, now: 140, nextWakeAt: nil, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertLessThan(shortened.predictedIdleNS, 100)
      XCTAssertEqual(shortened.state, 0)
    }
  }

  func testStatefulMachineReceivesArmedStateOnlyOnce() {
    let machine = StatefulIdleMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 9, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(9, now: 0), .leftIdle(to: 9))

    let states = idleStates()
    states.withUnsafeBufferPointer { buffer in
      let plan = prepareIdleGovernor(
        heart: &heart, now: 10, nextWakeAt: 1_000, states: buffer,
        latencyPolicy: idlePolicy())
      XCTAssertEqual(plan.state, 0)
    }
    XCTAssertEqual(heart.blockRunning(now: 20), .enteredIdle(from: 9))
    XCTAssertEqual(machine.plainEntries, 0)
    XCTAssertEqual(machine.states.count, 1)
    XCTAssertEqual(machine.states[0], 0)

    XCTAssertEqual(heart.wake(9, now: 30), .leftIdle(to: 9))
    XCTAssertEqual(heart.blockRunning(now: 40), .enteredIdle(from: 9))
    XCTAssertEqual(machine.states.count, 2)
    XCTAssertNil(machine.states[1])
  }

  func testTimerWakeConvertsAcrossSleepOffsetAndCombinesWithSchedulerWake() throws {
    var clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    XCTAssertTrue(clock.suspend(counter: 100))
    XCTAssertTrue(clock.resume(counter: 100, sleepNS: 50))
    let time = try XCTUnwrap(clock.read(counter: 200))
    XCTAssertEqual(time.monotonic, 200)
    XCTAssertEqual(time.boot, 250)

    XCTAssertEqual(
      monotonicWakeProgramming(.atBoot(300), at: time), .atMonotonic(250))
    XCTAssertEqual(
      monotonicWakeProgramming(.atBoot(200), at: time), .atMonotonic(200))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 400, timerWake: .atBoot(300), at: time),
      .atMonotonic(250))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 100, timerWake: .atBoot(300), at: time),
      .atMonotonic(100))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 100, timerWake: .unavailable, at: time),
      .unavailable)
  }

  func testCPUTimerCheckpointUsesEarliestContinuousExecutionTime() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let time = try XCTUnwrap(clock.read(counter: 200))
    XCTAssertEqual(
      monotonicCheckpointForCPUAccounting(now: 200, consumedCPU: 50, checkpoint: 90), 240)
    XCTAssertEqual(
      monotonicCheckpointForCPUAccounting(now: 200, consumedCPU: 90, checkpoint: 90), 200)
    XCTAssertEqual(
      monotonicCheckpointForCPUAccounting(
        now: 200, consumedCPU: 50, checkpoint: 90, concurrentConsumers: 2), 220)
    XCTAssertEqual(
      monotonicCheckpointForCPUAccounting(
        now: 200, consumedCPU: 50, checkpoint: 91, concurrentConsumers: 2), 221)
    XCTAssertNil(
      monotonicCheckpointForCPUAccounting(
        now: 200, consumedCPU: 50, checkpoint: 90, concurrentConsumers: 0))
    XCTAssertNil(monotonicCheckpointForCPUAccounting(now: .max - 10, consumedCPU: 0, checkpoint: 20))

    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 400, timerWake: .none, at: time,
        cpuTimeConsumed: 50, cpuAccountingCheckpoint: 90),
      .atMonotonic(240))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 400, timerWake: .none, at: time,
        cpuTimeConsumed: 50, cpuAccountingCheckpoint: 90, concurrentCPUTimeConsumers: 2),
      .atMonotonic(220))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 200, timerWake: .none, at: time,
        cpuTimeConsumed: 50, cpuAccountingCheckpoint: 90),
      .atMonotonic(200))
    // With no executing consumer the CPU clock is stopped. No architectural
    // wake is useful; the transition that starts a consumer recomputes it.
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        cpuTimeConsumed: 50, cpuAccountingCheckpoint: 90, concurrentCPUTimeConsumers: 0),
      .none)
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 200, timerWake: .none, at: time,
        cpuTimeConsumed: 50, cpuAccountingCheckpoint: 90, concurrentCPUTimeConsumers: 0),
      .atMonotonic(200))
    // A stopped CPU clock cannot advance, but a checkpoint it has already
    // crossed is due now and must not wait for a future consumer transition.
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        cpuTimeConsumed: 90, cpuAccountingCheckpoint: 90, concurrentCPUTimeConsumers: 0),
      .atMonotonic(200))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: 300, timerWake: .none, at: time,
        cpuTimeConsumed: 100, cpuAccountingCheckpoint: 90, concurrentCPUTimeConsumers: 0),
      .atMonotonic(200))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        cpuTimeConsumed: nil, cpuAccountingCheckpoint: 90),
      .unavailable)
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        cpuTimeConsumed: nil, cpuAccountingCheckpoint: nil),
      .none)
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        processCPUAccounting: ProcessCPUAccountingSample(nanoseconds: 50, activeConsumers: 2),
        cpuAccountingCheckpoint: 90),
      .atMonotonic(220))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        processCPUAccounting: ProcessCPUAccountingSample(nanoseconds: 50, activeConsumers: 0),
        cpuAccountingCheckpoint: 90),
      .none)
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        processCPUAccounting: ProcessCPUAccountingSample(nanoseconds: 90, activeConsumers: 0),
        cpuAccountingCheckpoint: 90),
      .atMonotonic(200))
    XCTAssertEqual(
      combinedWakeProgramming(
        schedulerSliceEnd: nil, timerWake: .none, at: time,
        processCPUAccounting: nil, cpuAccountingCheckpoint: 90),
      .unavailable)
  }

  func testIdleGovernorUsesComposedTimerWakeAndUnavailableFailsClosed() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let time = try XCTUnwrap(clock.read(counter: 200))
    let states = idleStates()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: IdleMachine())

    states.withUnsafeBufferPointer { buffer in
      let composed = prepareIdleGovernor(
        heart: &heart, now: 200, timerWake: .atBoot(300), time: time,
        states: buffer, latencyPolicy: idlePolicy())
      XCTAssertEqual(composed.wake, .atMonotonic(300))
      XCTAssertEqual(composed.governor.wakeAt, 300)
      XCTAssertEqual(composed.governor.predictedIdleNS, 100)
      XCTAssertEqual(composed.governor.state, 1)

      let unavailable = prepareIdleGovernor(
        heart: &heart, now: 200, timerWake: .unavailable, time: time,
        states: buffer, latencyPolicy: idlePolicy())
      XCTAssertEqual(unavailable.wake, .unavailable)
      XCTAssertEqual(unavailable.governor.predictedIdleNS, 0)
      XCTAssertNil(unavailable.governor.state)

      let open = prepareIdleGovernor(
        heart: &heart, now: 200, timerWake: .none, time: time,
        states: buffer, latencyPolicy: idlePolicy())
      XCTAssertEqual(open.wake, .none)
      XCTAssertEqual(open.governor.predictedIdleNS, .max)
      XCTAssertEqual(open.governor.state, 1)
    }
  }

  func testIdlePredictorExactLearningAndPerCPUIndependence() {
    var predictor = SchedulerIdlePredictor()
    XCTAssertNil(predictor.historyEstimateNS)
    predictor.recordIdleResidency(100)
    predictor.recordIdleResidency(101)
    XCTAssertEqual(predictor.historyEstimateNS, 101)
    predictor.recordIdleResidency(0)
    XCTAssertEqual(predictor.historyEstimateNS, 76)
    XCTAssertEqual(predictor.predictedIdleDuration(now: 10, nextWakeAt: 60), 50)
    XCTAssertEqual(predictor.predictedIdleDuration(now: 60, nextWakeAt: 60), 0)

    var first = SchedulerHeart(now: 0, identity: 1, machine: IdleMachine())
    var second = SchedulerHeart(now: 0, identity: 2, machine: IdleMachine())
    XCTAssertTrue(first.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(second.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(first.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(second.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(first.blockRunning(now: 10), .enteredIdle(from: 1))
    XCTAssertEqual(first.wake(1, now: 20), .leftIdle(to: 1))
    XCTAssertEqual(first.idlePredictor.completedIntervals, 1)
    XCTAssertEqual(second.idlePredictor.completedIntervals, 0)
    XCTAssertEqual(first.predictedIdleDuration(now: 20, nextWakeAt: nil), 10)
    XCTAssertEqual(second.predictedIdleDuration(now: 20, nextWakeAt: nil), .max)
  }

  func testIdleStateSelectionRejectsLatencyOverflowAndBreaksEqualPowerTowardFastWake() {
    let shallow = IdleState(power: 10, entryLatency: 5, exitLatency: 5, targetResidency: 20)
    let deep = IdleState(power: 1, entryLatency: 30, exitLatency: 20, targetResidency: 80)
    let overflowing = IdleState(power: 0, entryLatency: .max, exitLatency: 1, targetResidency: 0)
    [shallow, deep, overflowing].withUnsafeBufferPointer { states in
      XCTAssertEqual(selectIdleState(states, predictedIdleNS: 100, wakeLatencyToleranceNS: 60), 1)
      XCTAssertEqual(selectIdleState(states, predictedIdleNS: 79, wakeLatencyToleranceNS: 60), 0)
      XCTAssertEqual(selectIdleState(states, predictedIdleNS: 100, wakeLatencyToleranceNS: 49), 0)
      XCTAssertNil(selectIdleState(states, predictedIdleNS: 19, wakeLatencyToleranceNS: 60))
    }

    let slowWake = IdleState(power: 7, entryLatency: 10, exitLatency: 20, targetResidency: 30)
    let fastWake = IdleState(power: 7, entryLatency: 10, exitLatency: 10, targetResidency: 30)
    let fastEntry = IdleState(power: 7, entryLatency: 5, exitLatency: 10, targetResidency: 30)
    [slowWake, fastWake].withUnsafeBufferPointer { states in
      XCTAssertEqual(selectIdleState(states, predictedIdleNS: 100, wakeLatencyToleranceNS: 100), 1)
    }
    [fastWake, fastEntry].withUnsafeBufferPointer { states in
      XCTAssertEqual(selectIdleState(states, predictedIdleNS: 100, wakeLatencyToleranceNS: 100), 1)
    }
  }

}
