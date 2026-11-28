import TarwinSched
import TarwinSchedKernel
import TarwinTime
import TarwinTimeDeep
import XCTest

private struct CompositionHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var cancels = 0
  var refuses = false

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard !refuses else { return false }
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
    cancels += 1
  }
}

final class DeepTimerCompositionTests: XCTestCase {
  private func withLane<Result>(
    centerSlots count: Int = 8,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: count)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 41, bootQueue: 42, center: 43),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  func testPublicationKeepsTheSchedulerWindowInItsOwnMonotonicSource() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(80)))
      let result = programKernelSchedulerWake(
        lane: &lane, source: scheduler, schedulerWake: .atMonotonic(150),
        clock: clock, hardware: &hardware)

      XCTAssertEqual(result, .programmed(80))
      XCTAssertEqual(hardware.programmed, 80)
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: timerObjects, domain: .boot, windowEnd: 80, boot: 80, due: false))
    }
  }

  func testUnprovenSchedulerEvidenceForbidsDeepIdleEvenBehindAConcreteProgram() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let timerObjects = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(timerObjects, publication: .windowEnd(1_000)))
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .unavailable,
          clock: clock, hardware: &hardware),
        .programmed(0))
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
      XCTAssertEqual(hardware.programmed, 1_000)

      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .none,
          clock: clock, hardware: &hardware),
        .programmed(1_000))
      XCTAssertFalse(lane.hasUnavailableDeadlineEvidence)
      XCTAssertEqual(hardware.programmed, 1_000)
    }
  }

  func testWithdrawingEveryWindowDisarmsTheComparator() throws {
    try withLane { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .atMonotonic(120),
          clock: clock, hardware: &hardware),
        .programmed(120))
      XCTAssertEqual(hardware.programmed, 120)
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .none,
          clock: clock, hardware: &hardware),
        .programmed(nil))
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(hardware.cancels, 1)
    }
  }

  func testWrongSourceDomainAndHardwareRefusalDoNotPretendToProgram() throws {
    try withLane { lane in
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .boot))
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: wrong, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .refused)
      XCTAssertNil(hardware.programmed)

      hardware.refuses = true
      XCTAssertEqual(
        programKernelSchedulerWake(
          lane: &lane, source: scheduler, schedulerWake: .atMonotonic(100),
          clock: clock, hardware: &hardware),
        .refused)
      XCTAssertNil(hardware.programmed)
    }
  }

  /// Publish the scheduler's one coalesced source beside a full fixed center.
  /// The operation repairs indexed heaps only; it never scans timer-object or
  /// thread queues, so the measurement is a function of the fixed center
  /// capacity rather than system thread count.
  func testDeepPublicationBenchmarkBesideCenterSources() throws {
    try withLane(centerSlots: 64) { lane in
      let scheduler = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .monotonic))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      for token in UInt64(100)..<UInt64(160) {
        let domain: DeepDeadlineDomain = token & 1 == 0 ? .monotonic : .boot
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: token, domain: domain))
        XCTAssertTrue(
          lane.publishDeadlineSource(source, publication: .windowEnd(10_000 + token)))
      }

      measure {
        for iteration in UInt64(0)..<UInt64(1_024) {
          XCTAssertEqual(
            programKernelSchedulerWake(
              lane: &lane, source: scheduler,
              schedulerWake: .atMonotonic(20_000 + iteration), clock: clock,
              hardware: &hardware),
            .programmed(10_100))
        }
      }
    }
  }
}
