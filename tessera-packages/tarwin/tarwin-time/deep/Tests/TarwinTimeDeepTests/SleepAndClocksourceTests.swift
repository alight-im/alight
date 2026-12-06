import TarwinTime
import TarwinTimeDeep
import XCTest

private struct ExactOnlyHardware: CalibrationHardware {
  var counter: UInt64

  mutating func readCounter() -> UInt64? { counter }
  mutating func readReference() -> UInt64? { nil }
  mutating func wait(nanoseconds: UInt64) {}
}

final class DeepSleepAndClocksourceTests: XCTestCase {
  private func withLane<Result>(
    wakesSystem: Bool = true,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 32)
    var bootSlots = Array(repeating: TimerSlot(), count: 32)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard var lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage,
            identities: DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33)!,
            wakesSystem: wakesSystem)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  func testLaneSleepFoldUsesOnlyMarkedBootWakeSources() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 500, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1, wakeSource: false))
      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .admissible)

      let wake = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 1_000, clock: clock, counter: 0,
          tolerance: .strict, cookie: 2, wakeSource: true))
      folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .atBoot(1_000))
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .alarm(counter: 1_000, boot: 1_000))

      XCTAssertTrue(lane.setWakeSource(wake, false, clock: clock, counter: 0))
      folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
    }
  }

  func testLaneSleepFoldRefusesMonotonicWakeWithoutTreatingOrdinaryTimersAsAlarms() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1, wakeSource: false))
      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .admissible)

      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 200, clock: clock, counter: 0,
          tolerance: .strict, cookie: 2, wakeSource: true))
      folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .refuseMonotonicWakeSource)
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .refuseMonotonicWakeSource)
    }
  }

  func testLaneSleepFoldIgnoresComparatorCenterEvidenceFromExternalSources() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let external = try XCTUnwrap(lane.registerDeadlineSource(token: 99, domain: .boot))
      XCTAssertTrue(lane.publishDeadlineSource(external, publication: .windowEnd(10)))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 500, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1, wakeSource: false))

      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(lane.nextDeadline(at: now)?.boot, 10)
      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .admissible)
    }
  }

  func testSleepPlanProgramsOnlyAFutureWakeSourceWindow() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var owed = SystemSleepTimers()
    owed.includeTimerObjects(nextWakeBoot: 1_000, monotonicWakeSources: 0, at: now)
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: owed),
      .alarm(counter: 1_000, boot: 1_000))
  }

  func testSleepPlanRefusesAMonotonicWakeSourceAndAWakeAlreadyOwed() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    let now = try XCTUnwrap(clock.read(counter: 0))
    var monotonic = SystemSleepTimers()
    monotonic.includeTimerObjects(nextWakeBoot: nil, monotonicWakeSources: 1, at: now)
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: monotonic),
      .refuseMonotonicWakeSource)

    var due = SystemSleepTimers()
    due.includeTimerObjects(nextWakeBoot: 0, monotonicWakeSources: 0, at: now)
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: due),
      .wakeAlreadyDue(boot: 0))
  }

  func testSleepPlanWithoutAWakeSourceNeedsNoAlarm() throws {
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    XCTAssertEqual(
      deepSleepClockPlan(clock: clock, counter: 0, owed: SystemSleepTimers()),
      .noAlarm)
  }

  func testSleepElapsedUsesTheIndependentCounterFrequency() throws {
    XCTAssertEqual(deepSleepElapsedNS(ticks: 500_000_000, frequency: 1_000_000_000), 500_000_000)
    XCTAssertEqual(deepSleepElapsedNS(ticks: 1, frequency: 3), 333_333_333)
    XCTAssertNil(deepSleepElapsedNS(ticks: 1, frequency: 0))
  }

  func testDirectClockStartCalibratesThenTakesItsEpoch() throws {
    var hardware = ExactOnlyHardware(counter: 42)
    let started = deepClockStart(
      report: .exact(1_000_000_000), reference: nil, hardware: &hardware)
    switch started {
    case .failure(let failure): XCTFail("clock start failed: \(failure)")
    case .success(let start):
      XCTAssertEqual(start.frequency, 1_000_000_000)
      XCTAssertEqual(start.originCounter, 42)
      XCTAssertEqual(start.evidence, .reported)
      let time = try XCTUnwrap(start.clocks.read(counter: 42))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(time.boot, 0)
    }
  }

  func testClockStartHasNoClockWhenNothingStatesAFrequency() throws {
    var hardware = ExactOnlyHardware(counter: 0)
    switch deepClockStart(report: .none, reference: nil, hardware: &hardware) {
    case .failure(.calibration(.noFrequency)): break
    case .failure(let failure): XCTFail("wrong failure: \(failure)")
    case .success: XCTFail("accepted no frequency")
    }
  }

  func testCounterSynchronizationPolicyScalesWithTheCounter() throws {
    let fast = try XCTUnwrap(DeepCounterSynchronization(frequency: 1_000_000_000))
    let slow = try XCTUnwrap(DeepCounterSynchronization(frequency: 1_000_000))
    XCTAssertGreaterThan(fast.minimumTicks, slow.minimumTicks)
    XCTAssertGreaterThan(fast.maximumSpan, slow.maximumSpan)
    XCTAssertLessThanOrEqual(fast.minimumTicks, fast.maximumSpan)
    XCTAssertNil(DeepCounterSynchronization(frequency: 0))
  }
}
