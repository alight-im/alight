import TarwinTime
import TarwinTimeDeep
import XCTest

private struct LaneFakeHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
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

final class DeepTimerLaneTests: XCTestCase {
  private func identities() -> DeepTimerLaneIdentities {
    DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33)!
  }

  private func withLane<Result>(
    wakesSystem: Bool = true,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 16)
    var bootSlots = Array(repeating: TimerSlot(), count: 16)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard var lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage, identities: identities(), wakesSystem: wakesSystem)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  func testArmsAcrossBothClocksAndProgramsTheEarlierWindowOnce() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let monotonic = try XCTUnwrap(
        lane.arm(
          on: .monotonic, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 101))
      let boot = try XCTUnwrap(
        lane.arm(
          on: .boot, deadline: 80, clock: clock, counter: 0,
          tolerance: .strict, cookie: 102))
      XCTAssertEqual(monotonic.domain, .monotonic)
      XCTAssertEqual(boot.domain, .boot)
      XCTAssertEqual(lane.timerCount, 2)

      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: lane.laneQueueSource(.boot), domain: .boot, windowEnd: 80,
          boot: 80, due: false))

      var hardware = LaneFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 80, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 80)
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 80, changed: false, uncertain: false))
      XCTAssertEqual(hardware.programs, 1)
    }
  }

  func testCancelAndRearmRepairTheCenterPublication() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let first = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 80, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      let second = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 120, clock: clock, counter: 0, tolerance: .strict, cookie: 2))

      var hardware = LaneFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 80, changed: true, uncertain: false))
      XCTAssertTrue(lane.cancel(first, clock: clock, counter: 0))
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 120, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 120)

      XCTAssertTrue(
        lane.rearm(second, deadline: 90, clock: clock, counter: 0, tolerance: .strict))
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 90, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 90)
    }
  }

  func testExpirationBatchDrainsTheEarlierClosedWindowAcrossClocks() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 10))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 90, clock: clock, counter: 0, tolerance: .strict, cookie: 20))

      var output = Array(repeating: DeepTimerExpiration(
        domain: .monotonic, expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 4)
      let drained = output.withUnsafeMutableBufferPointer { buffer in
        lane.takeExpirationBatch(clock: clock, counter: 100, into: buffer)
      }
      XCTAssertEqual(drained, 2)
      // Different clocks have no consumer-visible cross-clock firing order;
      // the lane alternates them so neither backlog can starve the other.
      XCTAssertEqual(output[0].domain, .monotonic)
      XCTAssertEqual(output[0].expiration.cookie, 10)
      XCTAssertEqual(output[1].domain, .boot)
      XCTAssertEqual(output[1].expiration.cookie, 20)
      XCTAssertEqual(lane.timerCount, 0)

      var hardware = LaneFakeHardware(counter: 100)
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .idle(cancelled: false, uncertain: false))
    }
  }

  func testComparatorInterruptDrainsOneBoundedBatchAndReprogramsTheNextWindow() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 10))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 200, clock: clock, counter: 0, tolerance: .strict, cookie: 20))

      var hardware = LaneFakeHardware(counter: 0)
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: false))
      hardware.counter = 100

      var output = Array(repeating: DeepTimerExpiration(
        domain: .monotonic, expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 2)
      let result = output.withUnsafeMutableBufferPointer { buffer in
        lane.serviceComparatorInterrupt(clock: clock, hardware: &hardware, into: buffer)
      }
      XCTAssertEqual(result.drained, 1)
      XCTAssertEqual(result.deadline?.source, lane.laneQueueSource(.monotonic))
      XCTAssertEqual(result.deadline?.windowEnd, 100)
      XCTAssertEqual(result.update, .armed(counter: 200, changed: true, uncertain: false))
      XCTAssertEqual(output[0].expiration.cookie, 10)
      XCTAssertEqual(hardware.programmed, 200)
      XCTAssertEqual(lane.programmedComparator, 200)
    }
  }

  func testPeriodicTimerCollapsesMissedPeriodsAndKeepsItsExactNextPhase() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.armPeriodic(
          on: .monotonic, first: 10, period: 20, clock: clock, counter: 0,
          tolerance: .strict, cookie: 77))

      var output = Array(repeating: DeepTimerExpiration(
        domain: .monotonic, expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 2)
      let drained = output.withUnsafeMutableBufferPointer { buffer in
        lane.takeExpirationBatch(clock: clock, counter: 65, into: buffer)
      }
      XCTAssertEqual(drained, 1)
      XCTAssertEqual(output[0].expiration.cookie, 77)
      XCTAssertEqual(output[0].expiration.expirations, 3)
      XCTAssertEqual(output[0].expiration.firedAt, 65)
      XCTAssertTrue(output[0].expiration.more)
      XCTAssertEqual(lane.timerCount, 1)

      let now = try XCTUnwrap(clock.read(counter: 65))
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: lane.laneQueueSource(.monotonic), domain: .monotonic,
          windowEnd: 70, boot: 70, due: false))
    }
  }

  func testSleepInclusionCarriesBootWakeAndRefusesMonotonicWakeSource() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let bootKey = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 500, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      XCTAssertTrue(lane.setWakeSource(bootKey, true, clock: clock, counter: 0))

      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .atBoot(500))
      XCTAssertEqual(folded.admission, .admissible)

      let monotonicKey = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 700, clock: clock, counter: 0, tolerance: .strict, cookie: 2))
      XCTAssertTrue(lane.setWakeSource(monotonicKey, true, clock: clock, counter: 0))
      folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .atBoot(500))
      XCTAssertEqual(folded.admission, .refuseMonotonicWakeSource)
    }
  }

  func testUnmarkedMonotonicTimerDoesNotProgramASystemWake() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 700, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      var folded = SystemSleepTimers()
      lane.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(folded.wake, .none)
      XCTAssertEqual(folded.admission, .admissible)
    }
  }

  func testSuspendedClockRefreshMarksEvidenceUnavailableAndResumeRepublishes() throws {
    try withLane { lane in
      var clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      XCTAssertFalse(lane.hasUnavailableDeadlineEvidence)

      XCTAssertTrue(clock.suspend(counter: 0))
      XCTAssertFalse(lane.refreshPublications(clock: clock, counter: 0))
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)

      XCTAssertTrue(clock.resume(counter: 20, sleepNS: 40))
      XCTAssertTrue(lane.refreshPublications(clock: clock, counter: 20))
      XCTAssertFalse(lane.hasUnavailableDeadlineEvidence)
      let now = try XCTUnwrap(clock.read(counter: 20))
      // Twenty counter ticks are twenty nanoseconds of Monotonic at this
      // frequency and the sleep added forty to Boot. The Monotonic window at
      // 100 is therefore due at Boot 140, not at the pre-sleep Boot 100.
      XCTAssertEqual(
        lane.nextDeadline(at: now),
        DeepNextDeadline(
          source: lane.laneQueueSource(.monotonic), domain: .monotonic,
          windowEnd: 100, boot: 140, due: false))
    }
  }

  func testAdditionalCenterSourcesShareTheSameComparator() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let source = try XCTUnwrap(lane.registerDeadlineSource(token: 99, domain: .monotonic))
      XCTAssertTrue(lane.publishDeadlineSource(source, publication: .windowEnd(60)))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 80, clock: clock, counter: 0, tolerance: .strict, cookie: 1))

      var hardware = LaneFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 60, changed: true, uncertain: false))
      XCTAssertTrue(lane.publishDeadlineSource(source, publication: .unavailable))
      XCTAssertTrue(lane.hasUnavailableDeadlineEvidence)
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 80, changed: true, uncertain: true))
      XCTAssertTrue(lane.unregisterDeadlineSource(source))
      XCTAssertFalse(lane.hasUnavailableDeadlineEvidence)
    }
  }

  func testLaneConstructionRejectsTooNarrowCenterAndInvalidIdentities() throws {
    XCTAssertNil(DeepTimerLaneIdentities(monotonicQueue: 0, bootQueue: 2, center: 3))
    XCTAssertNil(DeepTimerLaneIdentities(monotonicQueue: 1, bootQueue: 1, center: 3))
    var monotonicSlots = Array(repeating: TimerSlot(), count: 1)
    var bootSlots = Array(repeating: TimerSlot(), count: 1)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 1)
    monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          if let lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage, identities: identities(), wakesSystem: true)
          {
            _ = lane.timerCount
            XCTFail("lane accepted center storage too narrow for its two sources")
          }
        }
      }
    }
  }

  func testMutationAndReplanFormsProgramBeforeReturning() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = LaneFakeHardware()

      let first = lane.armAndReplan(
        on: .boot, deadline: 100, clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 1)
      XCTAssertNotNil(first.mutation)
      XCTAssertEqual(first.comparator, .armed(counter: 100, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 100)

      let second = lane.armAndReplan(
        on: .monotonic, deadline: 80, clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 2)
      XCTAssertNotNil(second.mutation)
      XCTAssertEqual(second.comparator, .armed(counter: 80, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 80)

      let cancelled = lane.cancelAndReplan(
        try XCTUnwrap(second.mutation), clock: clock, counter: 0, hardware: &hardware)
      XCTAssertTrue(cancelled.mutation)
      XCTAssertEqual(cancelled.comparator, .armed(counter: 100, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 100)

      let rearmed = lane.rearmAndReplan(
        try XCTUnwrap(first.mutation), deadline: 60, clock: clock, counter: 0,
        hardware: &hardware, tolerance: .strict)
      XCTAssertTrue(rearmed.mutation)
      XCTAssertEqual(rearmed.comparator, .armed(counter: 60, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 60)
    }
  }

  func testPeriodicAndExternalSourceMutationFormsReplanTheComparator() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = LaneFakeHardware()
      let periodic = lane.armPeriodicAndReplan(
        on: .monotonic, first: 100, period: 25, clock: clock, counter: 0,
        hardware: &hardware, tolerance: .strict, cookie: 7)
      XCTAssertNotNil(periodic.mutation)
      XCTAssertEqual(periodic.comparator, .armed(counter: 100, changed: true, uncertain: false))

      let rearmed = lane.rearmPeriodicAndReplan(
        try XCTUnwrap(periodic.mutation), first: 90, period: 30,
        clock: clock, counter: 0, hardware: &hardware, tolerance: .strict)
      XCTAssertTrue(rearmed.mutation)
      XCTAssertEqual(rearmed.comparator, .armed(counter: 90, changed: true, uncertain: false))

      let source = try XCTUnwrap(lane.registerDeadlineSource(token: 70, domain: .boot))
      let published = lane.publishDeadlineSourceAndReplan(
        source, publication: .windowEnd(70), clock: clock, hardware: &hardware)
      XCTAssertTrue(published.mutation)
      XCTAssertEqual(published.comparator, .armed(counter: 70, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 70)

      let withdrawn = lane.unregisterDeadlineSourceAndReplan(
        source, clock: clock, hardware: &hardware)
      XCTAssertTrue(withdrawn.mutation)
      XCTAssertEqual(withdrawn.comparator, .armed(counter: 90, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 90)
    }
  }

  /// Re-arming is the timer hot path after a caller changes a deadline. At
  /// full lane scale it must remain heap repair plus one source publication,
  /// never a scan of unrelated timer storage.
  func testFullLaneRearmPublicationBenchmark() throws {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 1_024)
    var bootSlots = Array(repeating: TimerSlot(), count: 1_024)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard var lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage, identities: identities(), wakesSystem: true)
          else {
            XCTFail("lane refused valid fixed storage")
            return
          }
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          var keys: [DeepTimerKey] = []
          for i in 0..<1_024 {
            let domain: DeepDeadlineDomain = i % 2 == 0 ? .monotonic : .boot
            let key = try XCTUnwrap(
              lane.arm(
                on: domain, deadline: 10_000 + UInt64(i) * 17, clock: clock, counter: 0,
                tolerance: .strict, cookie: UInt64(i + 1)))
            keys.append(key)
          }
          var generation = UInt64(0)
          measure {
            for (i, key) in keys.enumerated() {
              generation &+= 1
              XCTAssertTrue(
                lane.rearm(
                  key, deadline: 20_000 + generation * 13 + UInt64((i * 29) % 131),
                  clock: clock, counter: 0, tolerance: .strict))
            }
          }
          XCTAssertEqual(lane.timerCount, 1_024)
        }
      }
    }
  }

  /// Interrupt batching must stay bounded by the output batch, not by the
  /// backlog behind it. Each measured round drains 64 expired timers and
  /// replaces them, holding the lane at full scale; the measurement is of
  /// the real arm/drain composition an overloaded CPU repeats.
  func testFullLaneArmAndDrainBatchBenchmark() throws {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 1_024)
    var bootSlots = Array(repeating: TimerSlot(), count: 1_024)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 8)
    try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard var lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage, identities: identities(), wakesSystem: true)
          else {
            XCTFail("lane refused valid fixed storage")
            return
          }
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          for i in 0..<1_024 {
            let domain: DeepDeadlineDomain = i % 2 == 0 ? .monotonic : .boot
            _ = try XCTUnwrap(
              lane.arm(
                on: domain, deadline: 50, clock: clock, counter: 0,
                tolerance: .strict, cookie: UInt64(i + 1)))
          }
          var output = Array(repeating: DeepTimerExpiration(
            domain: .monotonic,
            expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
            count: 64)
          var cookie = UInt64(2_000)
          measure {
            let drained = output.withUnsafeMutableBufferPointer { buffer in
              lane.takeExpirationBatch(clock: clock, counter: 100, into: buffer)
            }
            XCTAssertEqual(drained, 64)
            for _ in 0..<64 {
              cookie &+= 1
              let domain: DeepDeadlineDomain = cookie % 2 == 0 ? .monotonic : .boot
              XCTAssertNotNil(
                lane.arm(
                  on: domain, deadline: 50, clock: clock, counter: 0,
                  tolerance: .strict, cookie: cookie))
            }
          }
          XCTAssertEqual(lane.timerCount, 1_024)
        }
      }
    }
  }
}
