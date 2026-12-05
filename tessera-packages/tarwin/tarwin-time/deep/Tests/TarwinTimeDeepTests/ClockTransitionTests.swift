import TarwinTime
import TarwinTimeDeep
import XCTest

private final class TransitionInterruptRecorder {
  var events: [String] = []
  let ticket: UInt64 = 91

  func mask() -> UInt64 {
    events.append("mask")
    return ticket
  }

  func restore(_ ticket: UInt64) {
    events.append("restore(\(ticket))")
  }
}

private struct TransitionHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var programs = 0
  var cancels = 0
  var recorder: TransitionInterruptRecorder?

  mutating func readCounter() -> UInt64 {
    recorder?.events.append("read")
    return counter
  }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    recorder?.events.append("program(\(counter))")
    programmed = counter
    programs += 1
    return true
  }

  mutating func cancelDeadline() {
    recorder?.events.append("cancel")
    programmed = nil
    cancels += 1
  }
}

final class DeepClockTransitionTests: XCTestCase {
  private func withClockAndLane<Result>(
    _ body: (inout DeepTimePageClock, inout DeepTimerLane, inout TransitionHardware) throws -> Result
  ) throws -> Result {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    let start = DeepClockStart(
      calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
      reference: nil, originCounter: 0)
    guard let start,
      var clock = DeepTimePageClock(
        freshPage: bytes, start: start, clockResource: 7, powerResource: 9,
        verificationCounter: 0)
    else {
      XCTFail("time page clock refused valid storage")
      throw XCTSkip("clock construction failed")
    }

    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 101, bootQueue: 202, center: 303),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("lane refused valid storage")
            throw XCTSkip("lane construction failed")
          }
          var hardware = TransitionHardware()
          return try body(&clock, &lane, &hardware)
        }
      }
    }
  }

  func testUTCStepPublishesBeforeLaneRefreshAndReprogramsBootDeadline() throws {
    try withClockAndLane { clock, lane, hardware in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 100, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 44))

      let result = deepStepUTCAndRefreshLane(
        to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7)
      XCTAssertEqual(
        result,
        .applied(DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .armed(counter: 100, changed: true, uncertain: false))))
      XCTAssertEqual(hardware.programmed, 100)
      XCTAssertEqual(hardware.programs, 1)
      XCTAssertEqual(clock.read(counter: { 0 })?.utc, 10_000)
    }
  }

  func testUTCStepWithWrongResourceLeavesComparatorUnprogrammed() throws {
    try withClockAndLane { clock, lane, hardware in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 100, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 44))

      XCTAssertEqual(
        deepStepUTCAndRefreshLane(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9),
        .rejected)
      XCTAssertNil(hardware.programmed)
      XCTAssertNil(clock.read(counter: { 0 })?.utc)
    }
  }

  func testSlewAndLeapAreAppliedAsPublishedClockTransitions() throws {
    try withClockAndLane { clock, lane, hardware in
      XCTAssertEqual(
        deepStepUTCAndRefreshLane(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7),
        .applied(DeepLaneClockRefresh(
          publicationsCurrent: true, comparator: .idle(cancelled: false, uncertain: false))))

      XCTAssertEqual(
        deepSlewUTCAndRefreshLane(
          by: 1_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7),
        .applied(DeepLaneClockRefresh(
          publicationsCurrent: true, comparator: .idle(cancelled: false, uncertain: false))))
      XCTAssertEqual(
        deepLeapUTCAndRefreshLane(
          .insertion, startingAtBoot: 1_000_000, clock: &clock, lane: &lane,
          hardware: &hardware, authorizedBy: 7),
        .applied(DeepLaneClockRefresh(
          publicationsCurrent: true, comparator: .idle(cancelled: false, uncertain: false))))
      XCTAssertNotNil(clock.read(counter: { 0 })?.utc)
    }
  }

  func testSuspendDisarmsAndResumeRepublishesInTheNewCounterEpoch() throws {
    try withClockAndLane { clock, lane, hardware in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 88))
      XCTAssertEqual(
        lane.replanComparator(clock: clocks, hardware: &hardware),
        .armed(counter: 2_000, changed: true, uncertain: false))

      XCTAssertEqual(
        deepSuspendClockAndLane(
          clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9),
        .suspended(comparatorDisarmed: true))
      XCTAssertNil(hardware.programmed)
      XCTAssertEqual(hardware.cancels, 1)
      XCTAssertNil(clock.read(counter: { 0 }))

      hardware.counter = 200
      XCTAssertEqual(
        deepResumeClockAndLane(
          sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 9),
        .resumed(DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .armed(counter: 1_200, changed: true, uncertain: false))))
      XCTAssertEqual(hardware.programmed, 1_200)

      let time = try XCTUnwrap(clock.read(counter: { 200 }))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(time.boot, 1_000)
    }
  }

  func testSuspendAndResumeRequireThePowerResource() throws {
    try withClockAndLane { clock, lane, hardware in
      XCTAssertEqual(
        deepSuspendClockAndLane(
          clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7),
        .rejected)
      XCTAssertEqual(
        deepResumeClockAndLane(
          sleptNS: 10, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7),
        .rejected)
    }
  }

  func testUTCStepInterruptFormMasksPublicationRefreshAndProgram() throws {
    try withClockAndLane { clock, lane, hardware in
      let recorder = TransitionInterruptRecorder()
      hardware.recorder = recorder
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 100, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 44))

      let result = deepStepUTCAndRefreshLaneInterrupts(
        to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertEqual(
        result,
        .applied(DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .armed(counter: 100, changed: true, uncertain: false))))
      XCTAssertEqual(
        recorder.events,
        ["mask", "read", "read", "read", "program(100)", "restore(91)"])
    }
  }

  func testAwakeInterruptFormsRestoreExactlyOnceWhenRejected() throws {
    try withClockAndLane { clock, lane, hardware in
      let recorder = TransitionInterruptRecorder()
      hardware.recorder = recorder
      XCTAssertEqual(
        deepStepUTCAndRefreshLaneInterrupts(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9,
          mask: recorder.mask, restore: recorder.restore),
        .rejected)
      XCTAssertEqual(recorder.events, ["mask", "read", "restore(91)"])

      recorder.events.removeAll()
      XCTAssertEqual(
        deepSlewUTCAndRefreshLaneInterrupts(
          by: 100, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9,
          mask: recorder.mask, restore: recorder.restore),
        .rejected)
      XCTAssertEqual(recorder.events, ["mask", "read", "restore(91)"])

      recorder.events.removeAll()
      XCTAssertEqual(
        deepLeapUTCAndRefreshLaneInterrupts(
          .insertion, startingAtBoot: 1_000, clock: &clock, lane: &lane,
          hardware: &hardware, authorizedBy: 9,
          mask: recorder.mask, restore: recorder.restore),
        .rejected)
      XCTAssertEqual(recorder.events, ["mask", "read", "restore(91)"])
    }
  }

  func testDirectRefreshInterruptFormMasksTheComparatorProgram() throws {
    try withClockAndLane { clock, lane, hardware in
      let recorder = TransitionInterruptRecorder()
      hardware.recorder = recorder
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 300, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 45))

      let refresh = deepRefreshLaneAfterClockPublicationInterrupts(
        clock: clock, lane: &lane, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertEqual(
        refresh,
        DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .armed(counter: 300, changed: true, uncertain: false)))
      XCTAssertEqual(
        recorder.events, ["mask", "read", "read", "program(300)", "restore(91)"])
    }
  }

  func testSuspendAndResumeInterruptFormsKeepHardwareInsideTheMask() throws {
    try withClockAndLane { clock, lane, hardware in
      let recorder = TransitionInterruptRecorder()
      hardware.recorder = recorder
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 2_000, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 88))
      XCTAssertEqual(
        lane.replanComparator(clock: clocks, hardware: &hardware),
        .armed(counter: 2_000, changed: true, uncertain: false))
      recorder.events.removeAll()

      XCTAssertEqual(
        deepSuspendClockAndLaneInterrupts(
          clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9,
          mask: recorder.mask, restore: recorder.restore),
        .suspended(comparatorDisarmed: true))
      XCTAssertEqual(recorder.events, ["mask", "read", "cancel", "restore(91)"])

      hardware.counter = 200
      recorder.events.removeAll()
      XCTAssertEqual(
        deepResumeClockAndLaneInterrupts(
          sleptNS: 1_000, clock: &clock, lane: &lane, hardware: &hardware,
          authorizedBy: 9, mask: recorder.mask, restore: recorder.restore),
        .resumed(DeepLaneClockRefresh(
          publicationsCurrent: true,
          comparator: .armed(counter: 1_200, changed: true, uncertain: false))))
      XCTAssertEqual(
        recorder.events,
        ["mask", "read", "read", "read", "program(1200)", "restore(91)"])
    }
  }

  /// Clock-transition propagation is a bounded publication of the lane's two
  /// queue roots plus one comparator comparison. It never scans timers, even
  /// when the lane's queues are full.
  func testLaneRefreshBenchmark() throws {
    try withClockAndLane { clock, lane, hardware in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      for i in 0..<8 {
        _ = try XCTUnwrap(
          lane.arm(on: .boot, deadline: 10_000 + UInt64(i), clock: clocks, counter: 0,
            tolerance: .strict, cookie: UInt64(i + 1)))
      }
      var observed = 0
      withUnsafeMutablePointer(to: &clock) { clockPointer in
        withUnsafeMutablePointer(to: &lane) { lanePointer in
          measure {
            for _ in 0..<1_024 {
              if let refresh = deepRefreshLaneAfterClockPublication(
                clock: clockPointer.pointee, lane: &lanePointer.pointee, hardware: &hardware),
                case .armed(_, let changed, _) = refresh.comparator
              {
                observed &+= changed ? 1 : 0
              }
            }
          }
        }
      }
      XCTAssertLessThanOrEqual(observed, 1)
      XCTAssertNotNil(hardware.programmed)
    }
  }
}
