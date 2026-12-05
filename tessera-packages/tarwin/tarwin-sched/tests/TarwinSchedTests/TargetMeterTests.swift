import TarwinSched
import XCTest

private final class MeasureMachine: SchedulerMachine, SchedulerTargetClock {
  var measures: [SchedulerMeasure] = []
  var log: [String] = []
  /// The clock advances by this much each time a frame is restored, so a
  /// reading after the restore differs from the scheduler's own time.
  var restoreCost: UInt64 = 0
  var clock: UInt64 = 0
  var process: [UInt64: UInt64] = [:]
  /// Off for a benchmark, which would otherwise time the growing lists.
  var keepsLog = true
  func save(thread: UInt64) {}
  func restore(thread: UInt64) { clock += restoreCost }
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    if keepsLog { log.append("begin \(executing)") }
  }
  func schedulerMeasure(_ measure: SchedulerMeasure) {
    guard keepsLog else { return }
    measures.append(measure)
    log.append("measure")
  }
  func monotonicNow() -> UInt64 { clock }
  func sharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { process[from] == process[to] }
}

private final class MeterStorage {
  private let words = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: SchedulerTargetMeter.storageWords)
  let meter: SchedulerTargetMeter
  init() {
    // Garbage first: composing must not depend on what the storage held.
    words.initialize(repeating: 0xA5A5_A5A5_A5A5_A5A5)
    meter = SchedulerTargetMeter(storage: words)!
  }
  deinit { words.deallocate() }
}

/// Section 12.11: the scheduler reports each wake-up's way to the CPU, and
/// the meter turns the reports into the figures the targets are stated in.
final class TargetMeterTests: XCTestCase {
  func testAWakeUpIsMeasuredOnceWhenTheThreadFirstRuns() {
    let machine = MeasureMachine()
    var heart = SchedulerHeart(now: 0, identity: 4, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.normal))

    // Running at once: measured at the wake-up's own switch, after the
    // incoming accounting run is open.
    XCTAssertEqual(heart.wake(2, now: 100), .leftIdle(to: 2))
    XCTAssertEqual(machine.measures, [
      .wakeToRunning(cpu: 4, thread: 2, qos: SchedClass.normal, wokenAt: 100, selectedAt: 100)
    ])
    XCTAssertEqual(machine.log, ["begin 2", "measure"])

    // A wake-up that does not win the CPU is measured when it does.
    machine.measures.removeAll()
    XCTAssertEqual(heart.wake(3, now: 150), .unchanged(thread: 2))
    XCTAssertTrue(machine.measures.isEmpty)
    XCTAssertEqual(heart.blockRunning(now: 400), .switched(from: 2, to: 3))
    XCTAssertEqual(machine.measures, [
      .wakeToRunning(cpu: 4, thread: 3, qos: SchedClass.normal, wokenAt: 150, selectedAt: 400)
    ])

    // Preempted and resumed: the thread did not wake again.
    machine.measures.removeAll()
    XCTAssertEqual(heart.wake(1, now: 500), .switched(from: 3, to: 1))
    XCTAssertEqual(heart.blockRunning(now: 600), .switched(from: 1, to: 3))
    XCTAssertEqual(machine.measures, [
      .wakeToRunning(cpu: 4, thread: 1, qos: SchedClass.interactive, wokenAt: 500, selectedAt: 500)
    ])
  }

  func testAWakeUpOwedEarlierIsMeasuredFromWhenItWasOwed() {
    let machine = MeasureMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    // A timer due at 900 that fired at 1,000.
    XCTAssertEqual(heart.wake(1, now: 1_000, owedAt: 900), .leftIdle(to: 1))
    // An instant after the wake-up is not when it was owed.
    XCTAssertEqual(heart.blockRunning(now: 1_100), .enteredIdle(from: 1))
    XCTAssertEqual(heart.wake(2, now: 2_000, owedAt: 5_000), .leftIdle(to: 2))
    XCTAssertEqual(machine.measures, [
      .wakeToRunning(cpu: 1, thread: 1, qos: SchedClass.interactive, wokenAt: 900, selectedAt: 1_000),
      .wakeToRunning(cpu: 1, thread: 2, qos: SchedClass.interactive, wokenAt: 2_000, selectedAt: 2_000),
    ])
  }

  func testADeadlineReleaseIsMeasuredInTheDeadlineClass() {
    let machine = MeasureMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.createDeadline(
      id: 2, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    machine.measures.removeAll()
    XCTAssertEqual(heart.wake(2, now: 50, owedAt: 40), .switched(from: 1, to: 2))
    XCTAssertEqual(machine.measures, [
      .wakeToRunning(cpu: 1, thread: 2, qos: SchedClass.deadline, wokenAt: 40, selectedAt: 50)
    ])
  }

  func testAPendingWakeUpTravelsWithAMigration() throws {
    let sourceMachine = MeasureMachine()
    let destinationMachine = MeasureMachine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: sourceMachine)
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(source.create(id: 2, qos: SchedClass.interactive))
    XCTAssertEqual(source.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.wake(2, now: 300), .unchanged(thread: 1))

    let migration = try XCTUnwrap(source.migrationSnapshot(2, now: 700))
    XCTAssertTrue(source.exportMigration(migration, now: 700))
    XCTAssertEqual(
      destination.importMigration(
        migration, now: 700, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true,
        arrivingFrom: 1),
      .leftIdle(to: 2))
    XCTAssertEqual(destinationMachine.measures, [
      .wakeToRunning(cpu: 2, thread: 2, qos: SchedClass.interactive, wokenAt: 300, selectedAt: 700)
    ])
  }

  func testAReceiverTakenOffItsWaitWakes() throws {
    let machine = MeasureMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let waiting = try XCTUnwrap(heart.waitForService(9, now: 10))
    machine.measures.removeAll()
    XCTAssertNotNil(heart.withdraw(waiting.receiver, now: 80))
    XCTAssertEqual(machine.measures, [
      .wakeToRunning(cpu: 1, thread: 1, qos: SchedClass.interactive, wokenAt: 80, selectedAt: 80)
    ])
  }

  func testAPercentileIsNeverBelowTheTrueOneAndCloseAboveIt() {
    let storage = MeterStorage()
    var generator = SystemRandomNumberGenerator()
    var values: [UInt64] = []
    for _ in 0..<20_000 {
      // Spread over every magnitude the distribution resolves.
      let bits = UInt64.random(in: 0...31, using: &generator)
      values.append(UInt64.random(in: 0..<(1 << bits), using: &generator))
    }
    for value in values { storage.meter.recordWake(qos: SchedClass.interactive, nanoseconds: value) }
    values.sort()
    for (numerator, denominator) in [(1, 2), (9, 10), (99, 100), (999, 1000), (1, 1)] as [(UInt32, UInt32)] {
      let rank = (values.count * Int(numerator) + Int(denominator) - 1) / Int(denominator)
      let exact = values[rank - 1]
      let answer = storage.meter.interactiveWake.percentile(numerator, in: denominator)!
      XCTAssertGreaterThanOrEqual(answer, exact)
      XCTAssertLessThanOrEqual(answer, exact + exact / 16)
    }
    XCTAssertEqual(storage.meter.interactiveWake.longest, values.last)
    XCTAssertEqual(storage.meter.interactiveWake.count, UInt64(values.count))
  }

  func testDurationsBeyondTheRangeAreAnsweredWithTheLongest() {
    let storage = MeterStorage()
    XCTAssertNil(storage.meter.deadlineRelease.percentile(99, in: 100))
    storage.meter.recordWake(qos: SchedClass.deadline, nanoseconds: 7)
    storage.meter.recordWake(qos: SchedClass.deadline, nanoseconds: 1 << 40)
    XCTAssertEqual(storage.meter.deadlineRelease.percentile(1, in: 2), 7)
    XCTAssertEqual(storage.meter.deadlineRelease.percentile(1, in: 1), 1 << 40)
    XCTAssertNil(storage.meter.deadlineRelease.percentile(0, in: 100))
    XCTAssertNil(storage.meter.deadlineRelease.percentile(101, in: 100))
  }

  func testAddingMetersGivesTheFiguresOfOneMeterThatSawEverything() {
    let a = MeterStorage(), b = MeterStorage(), whole = MeterStorage()
    var generator = SystemRandomNumberGenerator()
    for i in 0..<5_000 {
      let value = UInt64.random(in: 0..<200_000, using: &generator)
      let qos = i % 3 == 0 ? SchedClass.deadline : SchedClass.interactive
      (i % 2 == 0 ? a : b).meter.recordWake(qos: qos, nanoseconds: value)
      whole.meter.recordWake(qos: qos, nanoseconds: value)
      (i % 2 == 0 ? a : b).meter.recordSwitch(withinProcess: i % 5 != 0, nanoseconds: value / 100)
      whole.meter.recordSwitch(withinProcess: i % 5 != 0, nanoseconds: value / 100)
    }
    a.meter.add(b.meter)
    XCTAssertEqual(a.meter.report(), whole.meter.report())
  }

  func testOnlyClassesWithATargetAreRecorded() {
    let storage = MeterStorage()
    for qos in [SchedClass.background, SchedClass.utility, SchedClass.normal, SchedClass.initiated] {
      storage.meter.recordWake(qos: qos, nanoseconds: 10)
    }
    let report = storage.meter.report()
    XCTAssertEqual(report.interactiveWakeSamples, 0)
    XCTAssertEqual(report.deadlineReleaseSamples, 0)
  }

  func testATargetIsMetOnlyByAMeasurementWithinIt() {
    let storage = MeterStorage()
    let targets = SchedulerTargets(
      interactiveWake: 1_000, deadlineRelease: 500, switchWithinProcess: 100,
      switchBetweenProcesses: 200)
    // Nothing measured: nothing met.
    XCTAssertEqual(
      storage.meter.report().misses(of: targets),
      [.interactiveWake, .deadlineRelease, .switchWithinProcess, .switchBetweenProcesses])

    // 99 wake-ups in 100 within the target meet a 99th-percentile target;
    // one release in 100 beyond it misses a 99.9th-percentile one.
    for i in 0..<100 {
      storage.meter.recordWake(qos: SchedClass.interactive, nanoseconds: i == 0 ? 90_000 : 800)
      storage.meter.recordWake(qos: SchedClass.deadline, nanoseconds: i == 0 ? 90_000 : 400)
    }
    storage.meter.recordSwitch(withinProcess: true, nanoseconds: 90)
    storage.meter.recordSwitch(withinProcess: false, nanoseconds: 150)
    storage.meter.recordSwitch(withinProcess: false, nanoseconds: 300)
    XCTAssertEqual(
      storage.meter.report().misses(of: targets),
      [.deadlineRelease, .switchBetweenProcesses])
  }

  func testTheMeteringMachineTimesWakeUpsAndSwitchesOnItsClock() {
    let storage = MeterStorage()
    let inner = MeasureMachine()
    inner.process = [1: 10, 2: 10, 3: 20]
    inner.restoreCost = 30
    var heart = SchedulerHeart(
      now: 0, identity: 1,
      machine: SchedulerTargetMachine(machine: inner, clock: inner, meter: storage.meter))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.interactive))

    // From idle: a wake-up, but no thread switch. The wake-up ends when the
    // frame is restored, 30 after the scheduler chose at 1,000.
    inner.clock = 1_000
    XCTAssertEqual(heart.wake(1, now: 1_000), .leftIdle(to: 1))
    var report = storage.meter.report()
    XCTAssertEqual(report.interactiveWakeSamples, 1)
    XCTAssertEqual(report.interactiveWake99, 30)
    XCTAssertEqual(report.switchesWithinProcess + report.switchesBetweenProcesses, 0)

    // Threads 1 and 2 share a process; 3 is in another.
    XCTAssertEqual(heart.wake(2, now: 1_030), .unchanged(thread: 1))
    XCTAssertEqual(heart.wake(3, now: 1_030), .unchanged(thread: 1))
    inner.clock = 2_000
    XCTAssertEqual(heart.blockRunning(now: 2_000), .switched(from: 1, to: 2))
    inner.clock = 3_000
    XCTAssertEqual(heart.blockRunning(now: 3_000), .switched(from: 2, to: 3))
    report = storage.meter.report()
    XCTAssertEqual(report.switchesWithinProcess, 1)
    XCTAssertEqual(report.switchWithinProcessMean, 30)
    XCTAssertEqual(report.switchesBetweenProcesses, 1)
    XCTAssertEqual(report.switchBetweenProcessesMean, 30)
    XCTAssertEqual(report.interactiveWakeSamples, 3)
    XCTAssertEqual(storage.meter.interactiveWake.longest, 3_030 - 1_030)

    // Into idle: not a thread switch. The wrapped machine saw every measure.
    XCTAssertEqual(heart.blockRunning(now: 4_000), .enteredIdle(from: 3))
    XCTAssertEqual(storage.meter.report().switchesBetweenProcesses, 1)
    XCTAssertEqual(inner.measures.count, 3)
  }

  func testAMeanIsRoundedUpAndZeroDurationsAreCounted() {
    let storage = MeterStorage()
    storage.meter.recordSwitch(withinProcess: true, nanoseconds: 0)
    XCTAssertEqual(storage.meter.report().switchWithinProcessMean, 0)
    storage.meter.recordSwitch(withinProcess: true, nanoseconds: 0)
    storage.meter.recordSwitch(withinProcess: true, nanoseconds: 1)
    XCTAssertEqual(storage.meter.report().switchWithinProcessMean, 1)
    XCTAssertEqual(storage.meter.report().switchesWithinProcess, 3)
  }

  /// Recording costs the same however many durations a meter already holds,
  /// and a report reads a fixed number of buckets: the meter is a set of
  /// counters, never a list of samples. Sixteen million durations first,
  /// then the measured recording and reporting.
  func testRecordingAndReportingBenchmarkAfterMillionsOfSamples() {
    let storage = MeterStorage()
    var value: UInt64 = 1
    for _ in 0..<(1 << 24) {
      value = value &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      storage.meter.recordWake(qos: SchedClass.interactive, nanoseconds: value >> 40)
    }
    var missed: UInt8 = 0
    measureOperations {
      for round in 0..<4_096 {
        value = value &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        storage.meter.recordWake(qos: SchedClass.interactive, nanoseconds: value >> 40)
        storage.meter.recordSwitch(withinProcess: round & 1 == 0, nanoseconds: value >> 52)
        if round & 63 == 0 { missed |= storage.meter.report().misses(of: .specified).rawValue }
      }
    }
    XCTAssertEqual(storage.meter.report().interactiveWakeSamples, (1 << 24) + 10 * 4_096)
    XCTAssertNotEqual(missed, 0)
  }

  /// What the measure costs the scheduler: a wake-up and the switch to the
  /// woken thread through the metering machine, at a full resident set.
  func testMeteredWakeAndSwitchBenchmarkAtFullResidentSet() {
    let storage = MeterStorage()
    let inner = MeasureMachine()
    var heart = SchedulerHeart(
      now: 0, identity: 1,
      machine: SchedulerTargetMachine(machine: inner, clock: inner, meter: storage.meter))
    inner.keepsLog = false
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: id == 1 ? SchedClass.interactive : SchedClass.normal))
      if id != 1 { XCTAssertNotNil(heart.wake(id, now: 0)) }
    }
    var now: UInt64 = 1_000
    var woken: UInt64 = 0
    measureOperations {
      for _ in 0..<1_024 {
        now += 1_000
        inner.clock = now
        if heart.wake(1, now: now) != nil, heart.running == 1 { woken += 1 }
        now += 1_000
        inner.clock = now
        _ = heart.block(1, now: now)
      }
    }
    XCTAssertEqual(storage.meter.report().interactiveWakeSamples, woken)
    XCTAssertEqual(woken, 10 * 1_024)
  }
}
