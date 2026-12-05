import TarwinPowerKernel
import TarwinTime
import TarwinTimeDeep
import XCTest

private struct CompositionHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?
  var programs = 0
  var cancels = 0
  var refuses = false

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard !refuses else { return false }
    programmed = counter
    programs += 1
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
    cancels += 1
  }
}

final class PowerDeepTimerCompositionTests: XCTestCase {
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
          guard
            let identities = DeepTimerLaneIdentities(
              monotonicQueue: 51, bootQueue: 52, center: 53),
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

  func testRegistrationAndProgrammingKeepThePowerDeadlineOnBoot() throws {
    try withLane { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(lane.deadlineSourceDomain(power), .boot)
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 700, clock: clock, hardware: &hardware),
        .armed(counter: 700, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 700)

      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(source: power, domain: .boot, windowEnd: 700, boot: 700, due: false))
    }
  }

  func testIndependentPowerAndThermalSourcesShareOneComparatorInDeadlineOrder() throws {
    try withLane { lane in
      let service = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let thermal = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 92))
      XCTAssertNotEqual(service, thermal)
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: service, deadline: 900, clock: clock, hardware: &hardware),
        .armed(counter: 900, changed: true, uncertain: false))
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: thermal, deadline: 400, clock: clock, hardware: &hardware),
        .armed(counter: 400, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 400)

      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: thermal, deadline: .max, clock: clock, hardware: &hardware),
        .armed(counter: 900, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 900)
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: service, deadline: .max, clock: clock, hardware: &hardware),
        .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testPublicationOnlyDefersTheComparatorWriteInsideASplitInterrupt() throws {
    try withLane { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let other = try XCTUnwrap(lane.registerDeadlineSource(token: 92, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertTrue(lane.publishDeadlineSource(other, publication: .windowEnd(500)))
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 100, clock: clock, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: false))
      hardware.counter = 150

      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .boot,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)
      let batch = output.withUnsafeMutableBufferPointer { buffer in
        unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: buffer)
      }
      XCTAssertEqual(batch.deadline?.source, power)
      XCTAssertEqual(batch.deadline?.due, true)

      let programs = hardware.programs
      XCTAssertTrue(publishKernelPowerDeadline(lane: &lane, source: power, deadline: .max))
      XCTAssertEqual(hardware.programs, programs, "the middle of a split interrupt only republishes")
      XCTAssertEqual(
        lane.finishComparatorInterrupt(clock: clock, hardware: &hardware),
        .armed(counter: 500, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programs, programs + 1)
      XCTAssertEqual(hardware.programmed, 500)
    }
  }

  func testWrongOrReusedRegistrationsFailClosedWithoutTouchingHardware() throws {
    try withLane { lane in
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 90, domain: .monotonic))
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()

      XCTAssertFalse(publishKernelPowerDeadline(lane: &lane, source: wrong, deadline: 100))
      XCTAssertNil(
        programKernelPowerDeadline(
          lane: &lane, source: wrong, deadline: 100, clock: clock, hardware: &hardware))
      XCTAssertNil(hardware.programmed)

      XCTAssertTrue(lane.unregisterDeadlineSource(power))
      XCTAssertFalse(publishKernelPowerDeadline(lane: &lane, source: power, deadline: 100))
      XCTAssertNil(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 100, clock: clock, hardware: &hardware))
      XCTAssertNil(hardware.programmed)
    }
  }

  func testDueAndRefusedProgrammingAreReportedRatherThanDropped() throws {
    try withLane { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware(counter: 200)

      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 100, clock: clock, hardware: &hardware),
        .fireNow)
      XCTAssertNil(hardware.programmed)

      hardware.counter = 0
      hardware.refuses = true
      XCTAssertEqual(
        programKernelPowerDeadline(
          lane: &lane, source: power, deadline: 300, clock: clock, hardware: &hardware),
        .programmingRefused(counter: 300))
      XCTAssertNil(hardware.programmed)
    }
  }

  /// Republishing one power source beside a full fixed center repairs indexed
  /// heaps only; it never scans the lock, alarm or sensor tables behind the
  /// deadline the power space already coalesced.
  func testDeepPowerPublicationBenchmarkBesideCenterSources() throws {
    try withLane(centerSlots: 64) { lane in
      let power = try XCTUnwrap(registerKernelPowerDeadlineSource(lane: &lane, token: 91))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CompositionHardware()
      for token in UInt64(100)..<UInt64(160) {
        let domain: DeepDeadlineDomain = token & 1 == 0 ? .monotonic : .boot
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: token, domain: domain))
        XCTAssertTrue(lane.publishDeadlineSource(source, publication: .windowEnd(10_000 + token)))
      }

      withUnsafeMutablePointer(to: &lane) { lanePointer in
        measure {
          for iteration in UInt64(0)..<UInt64(1_024) {
            guard
              case .armed(counter: 10_100, changed: _, uncertain: false)? = programKernelPowerDeadline(
                lane: &lanePointer.pointee, source: power, deadline: 20_000 + iteration,
                clock: clock, hardware: &hardware)
            else {
              XCTFail("a full center stopped the power publication reaching the comparator")
              return
            }
          }
        }
      }
    }
  }
}
