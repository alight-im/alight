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
    capacity: Int = 16, wakesSystem: Bool = true,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: capacity)
    var bootSlots = Array(repeating: TimerSlot(), count: capacity)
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

  private func withTwoLanes<Result>(
    capacity: Int = 16, destinationWakesSystem: Bool = true,
    _ body: (inout DeepTimerLane, inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var sourceMonotonic = Array(repeating: TimerSlot(), count: capacity)
    var sourceBoot = Array(repeating: TimerSlot(), count: capacity)
    var sourceCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    var destinationMonotonic = Array(repeating: TimerSlot(), count: capacity)
    var destinationBoot = Array(repeating: TimerSlot(), count: capacity)
    var destinationCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    return try sourceMonotonic.withUnsafeMutableBufferPointer { sourceMonotonicStorage in
      try sourceBoot.withUnsafeMutableBufferPointer { sourceBootStorage in
        try sourceCenter.withUnsafeMutableBufferPointer { sourceCenterStorage in
          try destinationMonotonic.withUnsafeMutableBufferPointer { destinationMonotonicStorage in
            try destinationBoot.withUnsafeMutableBufferPointer { destinationBootStorage in
              try destinationCenter.withUnsafeMutableBufferPointer { destinationCenterStorage in
                guard var source = DeepTimerLane(
                  monotonicStorage: sourceMonotonicStorage, bootStorage: sourceBootStorage,
                  centerStorage: sourceCenterStorage,
                  identities: DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33)!,
                  wakesSystem: true),
                  var destination = DeepTimerLane(
                    monotonicStorage: destinationMonotonicStorage, bootStorage: destinationBootStorage,
                    centerStorage: destinationCenterStorage,
                    identities: DeepTimerLaneIdentities(monotonicQueue: 44, bootQueue: 55, center: 66)!,
                    wakesSystem: destinationWakesSystem)
                else {
                  XCTFail("lane pair refused valid fixed storage")
                  throw XCTSkip("lane construction failed")
                }
                return try body(&source, &destination)
              }
            }
          }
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

  /// Lane-owned audit visits the live prefix of each clock domain exactly
  /// once and preserves domain identity. Cancellation removes the cookie
  /// without scanning or exposing empty pinned backing slots.
  func testActiveCookieAuditVisitsExactlyTheLiveLaneTimers() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let monotonic = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 11))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 200, clock: clock, counter: 0,
          tolerance: .strict, cookie: 12))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 150, clock: clock, counter: 0,
          tolerance: .strict, cookie: 21))
      XCTAssertTrue(lane.cancel(monotonic, clock: clock, counter: 0))

      var monotonicCookies: [UInt64] = []
      var bootCookies: [UInt64] = []
      lane.forEachActiveCookie { domain, cookie in
        switch domain {
        case .monotonic: monotonicCookies.append(cookie)
        case .boot: bootCookies.append(cookie)
        }
      }
      XCTAssertEqual(monotonicCookies, [12])
      XCTAssertEqual(bootCookies, [21])

      var perDomain: [UInt64] = []
      lane.forEachActiveCookie(on: .boot) { perDomain.append($0) }
      XCTAssertEqual(perDomain, [21])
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

  func testWakeMarkMutationDoesNotRewriteAnUnchangedComparatorButRepairsLoss() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = LaneFakeHardware()
      let armed = lane.armAndReplan(
        on: .boot, deadline: 100, clock: clock, counter: 0, hardware: &hardware,
        tolerance: .strict, cookie: 1)
      let key = try XCTUnwrap(armed.mutation)
      hardware.programs = 0

      let marked = lane.setWakeSourceAndReplan(
        key, true, clock: clock, counter: 0, hardware: &hardware)
      XCTAssertTrue(marked.mutation)
      XCTAssertEqual(marked.comparator, .armed(counter: 100, changed: false, uncertain: false))
      XCTAssertEqual(hardware.programs, 0)
      XCTAssertTrue(lane.isWakeSource(key))

      lane.noteComparatorHardwareLost()
      let unmarked = lane.setWakeSourceAndReplan(
        key, false, clock: clock, counter: 0, hardware: &hardware)
      XCTAssertTrue(unmarked.mutation)
      XCTAssertEqual(unmarked.comparator, .armed(counter: 100, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programs, 1)
      XCTAssertEqual(hardware.programmed, 100)
      XCTAssertFalse(lane.isWakeSource(key))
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

  /// Migration is ownership transfer, not cancellation and re-arming. The
  /// destination receives the original key evidence, exact wake mark,
  /// explicit coalescing width and periodic phase; the comparator is
  /// reprogrammed in the same serialized mutation.
  func testMigrationPreservesExactTimersAndKeyEvidence() throws {
    try withTwoLanes { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let monotonic = try XCTUnwrap(
        source.arm(
          on: .monotonic, deadline: 300, clock: clock, counter: 0,
          tolerance: .strict, cookie: 10))
      let periodic = try XCTUnwrap(
        source.armPeriodic(
          on: .boot, first: 100, period: 40, clock: clock, counter: 0,
          tolerance: .background, slack: 2, cookie: 20, wakeSource: true))
      XCTAssertTrue(source.isWakeSource(periodic))

      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 4)
      defer { entries.deallocate() }
      var hardware = LaneFakeHardware()
      let migrated = unsafe destination.migrateTimersAndReplan(
        from: &source, clock: clock, counter: 0, hardware: &hardware, into: entries)

      XCTAssertEqual(migrated.mutation, DeepTimerMigrationBatch(moved: 2, remaining: 0, refused: false))
      XCTAssertEqual(migrated.comparator, .armed(counter: 102, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 102)
      XCTAssertEqual(source.timerCount, 0)
      XCTAssertEqual(destination.timerCount, 2)
      XCTAssertEqual(entries[0].domain, .monotonic)
      XCTAssertEqual(entries[0].cookie, 10)
      XCTAssertEqual(entries[0].source, monotonic)
      XCTAssertEqual(entries[1].domain, .boot)
      XCTAssertEqual(entries[1].cookie, 20)
      XCTAssertEqual(entries[1].source, periodic)
      XCTAssertFalse(source.cancel(monotonic, clock: clock, counter: 0))
      XCTAssertTrue(destination.isWakeSource(entries[1].destination))

      var expirations = Array(
        repeating: DeepTimerExpiration(
          domain: .boot,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 4)
      let drainedAtPeriod = expirations.withUnsafeMutableBufferPointer { buffer in
        destination.takeExpirationBatch(clock: clock, counter: 100, into: buffer)
      }
      XCTAssertEqual(drainedAtPeriod, 1)
      XCTAssertEqual(expirations[0].expiration.cookie, 20)
      XCTAssertEqual(expirations[0].expiration.expirations, 1)
      XCTAssertEqual(expirations[0].expiration.firedAt, 100)
      XCTAssertTrue(expirations[0].expiration.more)

      let drainedAtOneShot = expirations.withUnsafeMutableBufferPointer { buffer in
        destination.takeExpirationBatch(clock: clock, counter: 300, into: buffer)
      }
      XCTAssertEqual(drainedAtOneShot, 2)
      XCTAssertEqual(expirations[0].expiration.cookie, 10)
      XCTAssertEqual(expirations[0].expiration.firedAt, 300)
      XCTAssertEqual(expirations[1].expiration.cookie, 20)
      XCTAssertEqual(expirations[1].expiration.expirations, 5)
      XCTAssertEqual(expirations[1].expiration.firedAt, 300)
    }
  }

  /// Foreign-CPU lane migration carries independent source and destination
  /// owner evidence sampled only after both centers have been republished.
  /// The source's existing earlier program makes its remaining later window
  /// harmless, while the destination must repair its comparator for the
  /// migrated earlier window. No hardware is written by the migrating CPU.
  func testRemoteMigrationCarriesSourceAndDestinationKickEvidence() throws {
    try withTwoLanes { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let first = try XCTUnwrap(
        source.arm(
          on: .boot, deadline: 200, clock: clock, counter: 0,
          tolerance: .strict, cookie: 21))
      _ = try XCTUnwrap(
        source.arm(
          on: .boot, deadline: 300, clock: clock, counter: 0,
          tolerance: .strict, cookie: 22))
      _ = try XCTUnwrap(
        destination.arm(
          on: .boot, deadline: 400, clock: clock, counter: 0,
          tolerance: .strict, cookie: 23))
      var sourceHardware = LaneFakeHardware()
      var destinationHardware = LaneFakeHardware()
      XCTAssertEqual(
        source.replanComparator(clock: clock, hardware: &sourceHardware),
        .armed(counter: 200, changed: true, uncertain: false))
      XCTAssertEqual(
        destination.replanComparator(clock: clock, hardware: &destinationHardware),
        .armed(counter: 400, changed: true, uncertain: false))
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = unsafe destination.migrateTimersAndRemoteNeed(
        from: &source, clock: clock, counter: 0, into: entries)

      XCTAssertEqual(
        migrated.batch,
        DeepTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(
        migrated.sourceNeed,
        DeepRemoteComparatorNeed(action: .none, uncertain: false))
      XCTAssertEqual(
        migrated.destinationNeed,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 200, programmed: 400), uncertain: false))
      XCTAssertEqual(entries[0].source, first)
      XCTAssertEqual(entries[0].cookie, 21)
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 2)
      XCTAssertEqual(sourceHardware.programs, 1)
      XCTAssertEqual(destinationHardware.programs, 1)
    }
  }

  /// Source-owner lane migration repairs the source comparator before
  /// returning and carries the foreign destination owner's kick evidence in
  /// the same serialized operation. The exported earliest window is replaced
  /// by the source's remaining later window; destination hardware remains
  /// untouched because only its owner may write it.
  func testSourceMigrationRepairsSourceAndCarriesDestinationKickEvidence() throws {
    try withTwoLanes { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let first = try XCTUnwrap(
        source.arm(
          on: .boot, deadline: 200, clock: clock, counter: 0,
          tolerance: .strict, cookie: 41))
      _ = try XCTUnwrap(
        source.arm(
          on: .boot, deadline: 300, clock: clock, counter: 0,
          tolerance: .strict, cookie: 42))
      _ = try XCTUnwrap(
        destination.arm(
          on: .boot, deadline: 400, clock: clock, counter: 0,
          tolerance: .strict, cookie: 43))
      var sourceHardware = LaneFakeHardware()
      var destinationHardware = LaneFakeHardware()
      XCTAssertEqual(
        source.replanComparator(clock: clock, hardware: &sourceHardware),
        .armed(counter: 200, changed: true, uncertain: false))
      XCTAssertEqual(
        destination.replanComparator(clock: clock, hardware: &destinationHardware),
        .armed(counter: 400, changed: true, uncertain: false))
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = unsafe destination.migrateTimersAndReplanSource(
        from: &source, clock: clock, counter: 0, hardware: &sourceHardware,
        into: entries)

      XCTAssertEqual(
        migrated.batch,
        DeepTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
      XCTAssertEqual(
        migrated.comparator,
        .armed(counter: 300, changed: true, uncertain: false))
      XCTAssertEqual(
        migrated.destinationNeed,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 200, programmed: 400), uncertain: false))
      XCTAssertEqual(entries[0].source, first)
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 2)
      XCTAssertEqual(sourceHardware.programmed, 300)
      XCTAssertEqual(sourceHardware.programs, 2)
      XCTAssertEqual(destinationHardware.programmed, 400)
      XCTAssertEqual(destinationHardware.programs, 1)
    }
  }

  /// Refusal before the first destructive export changes neither center and
  /// therefore fabricates no owner-kick evidence. The exact ownership and
  /// wake mark remain behind the source key.
  func testRemoteMigrationRefusalBeforeMovementHasNoKickEvidence() throws {
    try withTwoLanes(destinationWakesSystem: false) { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let key = try XCTUnwrap(
        source.arm(
          on: .boot, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 31, wakeSource: true))
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let migrated = unsafe destination.migrateTimersAndRemoteNeed(
        from: &source, clock: clock, counter: 0, into: entries)

      XCTAssertEqual(
        migrated.batch,
        DeepTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
      XCTAssertNil(migrated.sourceNeed)
      XCTAssertNil(migrated.destinationNeed)
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 0)
      XCTAssertTrue(source.isWakeSource(key))
      XCTAssertTrue(source.cancel(key, clock: clock, counter: 0))
    }
  }

  /// A small caller-provided migration batch is continuation evidence, not
  /// refusal. Repeating the bounded operation drains the finite source lane.
  func testMigrationBatchCanContinueWithoutRefusal() throws {
    try withTwoLanes { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var keys: [DeepTimerKey] = []
      for (deadline, cookie) in [(300, 3), (100, 1), (200, 2)] as [(UInt64, UInt64)] {
        keys.append(try XCTUnwrap(
          source.arm(
            on: .monotonic, deadline: deadline, clock: clock, counter: 0,
            tolerance: .strict, cookie: cookie)))
      }
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 2)
      defer { entries.deallocate() }

      let first = unsafe destination.migrateTimers(
        from: &source, clock: clock, counter: 0, into: entries)
      XCTAssertEqual(first, DeepTimerMigrationBatch(moved: 2, remaining: 1, refused: false))
      XCTAssertEqual(entries[0].source, keys[1])
      XCTAssertEqual(entries[0].cookie, 1)
      XCTAssertEqual(entries[1].source, keys[2])
      XCTAssertEqual(entries[1].cookie, 2)

      let second = unsafe destination.migrateTimers(
        from: &source, clock: clock, counter: 0, into: entries)
      XCTAssertEqual(second, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
      XCTAssertEqual(entries[0].source, keys[0])
      XCTAssertEqual(entries[0].cookie, 3)
      XCTAssertTrue(second.complete)
    }
  }

  /// Wake capability is part of migration compatibility. Refusal happens
  /// before destructive export, so the source timer remains live under its
  /// original key rather than being silently dropped or stripped of its mark.
  func testWakeIncapableDestinationRefusesMigrationNondestructively() throws {
    try withTwoLanes(destinationWakesSystem: false) { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let key = try XCTUnwrap(
        source.arm(
          on: .boot, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 9, wakeSource: true))
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
      defer { entries.deallocate() }

      let batch = unsafe destination.migrateTimers(
        from: &source, clock: clock, counter: 0, into: entries)
      XCTAssertEqual(batch, DeepTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 0)
      XCTAssertTrue(source.isWakeSource(key))
      XCTAssertTrue(source.cancel(key, clock: clock, counter: 0))
    }
  }

  /// Migration is a bulk CPU-offline operation, so its cost must remain the
  /// heap removal/insertion of the timers actually moved rather than a scan
  /// of unrelated lane state. Each measured round moves a full lane across
  /// and back, keeping both directions at scale.
  func testFullLaneRoundTripMigrationBenchmark() throws {
    try withTwoLanes(capacity: 1_024) { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      for i in 0..<1_024 {
        let domain: DeepDeadlineDomain = i % 2 == 0 ? .monotonic : .boot
        XCTAssertNotNil(
          source.arm(
            on: domain, deadline: 10_000 + UInt64(i) * 17, clock: clock, counter: 0,
            tolerance: .strict, cookie: UInt64(i + 1)))
      }
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1_024)
      defer { entries.deallocate() }
      withUnsafeMutablePointer(to: &source) { sourcePointer in
        withUnsafeMutablePointer(to: &destination) { destinationPointer in
          measure {
            let forward = unsafe destinationPointer.pointee.migrateTimers(
              from: &sourcePointer.pointee, clock: clock, counter: 0, into: entries)
            let backward = unsafe sourcePointer.pointee.migrateTimers(
              from: &destinationPointer.pointee, clock: clock, counter: 0, into: entries)
            XCTAssertEqual(forward.moved, 1_024)
            XCTAssertEqual(backward.moved, 1_024)
          }
        }
      }
      XCTAssertEqual(source.timerCount, 1_024)
      XCTAssertEqual(destination.timerCount, 0)
    }
  }

  /// Foreign-CPU migration evidence adds only two fixed center/comparator
  /// samples to bulk heap motion. Each measured round moves 1,024 exact
  /// timers in both directions and samples both owner decisions each way,
  /// proving the evidence boundary does not scan unrelated lane state.
  func testFullLaneRemoteMigrationBenchmark() throws {
    try withTwoLanes(capacity: 1_024) { source, destination in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      for i in 0..<1_024 {
        let domain: DeepDeadlineDomain = i % 2 == 0 ? .monotonic : .boot
        XCTAssertNotNil(
          source.arm(
            on: domain, deadline: 10_000 + UInt64(i) * 17, clock: clock, counter: 0,
            tolerance: .strict, cookie: UInt64(i + 1)))
      }
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1_024)
      defer { entries.deallocate() }
      withUnsafeMutablePointer(to: &source) { sourcePointer in
        withUnsafeMutablePointer(to: &destination) { destinationPointer in
          measure {
            let forward = unsafe destinationPointer.pointee.migrateTimersAndRemoteNeed(
              from: &sourcePointer.pointee, clock: clock, counter: 0, into: entries)
            let backward = unsafe sourcePointer.pointee.migrateTimersAndRemoteNeed(
              from: &destinationPointer.pointee, clock: clock, counter: 0, into: entries)
            XCTAssertEqual(forward.batch.moved, 1_024)
            XCTAssertEqual(backward.batch.moved, 1_024)
            XCTAssertNotNil(forward.sourceNeed)
            XCTAssertNotNil(forward.destinationNeed)
            XCTAssertNotNil(backward.sourceNeed)
            XCTAssertNotNil(backward.destinationNeed)
          }
        }
      }
      XCTAssertEqual(source.timerCount, 1_024)
      XCTAssertEqual(destination.timerCount, 0)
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
          withUnsafeMutablePointer(to: &lane) { lanePointer in
            measure {
              for (i, key) in keys.enumerated() {
                generation &+= 1
                XCTAssertTrue(
                  lanePointer.pointee.rearm(
                    key, deadline: 20_000 + generation * 13 + UInt64((i * 29) % 131),
                    clock: clock, counter: 0, tolerance: .strict))
              }
            }
          }
          XCTAssertEqual(lane.timerCount, 1_024)
        }
      }
    }
  }

  /// Active-cookie audit at full lane scale touches exactly the live heap
  /// entries. Each measured iteration audits 1,024 lane-owned timers split
  /// across both clock domains and asserts the complete count behaviorally.
  func testFullLaneActiveCookieAuditBenchmark() throws {
    try withLane(capacity: 512) { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      for i in 0..<1_024 {
        let domain: DeepDeadlineDomain = i % 2 == 0 ? .monotonic : .boot
        XCTAssertNotNil(
          lane.arm(
            on: domain, deadline: 10_000 + UInt64(i) * 17, clock: clock, counter: 0,
            tolerance: .strict, cookie: UInt64(i + 1)))
      }
      withUnsafeMutablePointer(to: &lane) { lanePointer in
        measure {
          var seen = 0
          lanePointer.pointee.forEachActiveCookie { _, _ in seen += 1 }
          XCTAssertEqual(seen, 1_024)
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
          withUnsafeMutablePointer(to: &lane) { lanePointer in
            measure {
              let drained = output.withUnsafeMutableBufferPointer { buffer in
                lanePointer.pointee.takeExpirationBatch(clock: clock, counter: 100, into: buffer)
              }
              XCTAssertEqual(drained, 64)
              for _ in 0..<64 {
                cookie &+= 1
                let domain: DeepDeadlineDomain = cookie % 2 == 0 ? .monotonic : .boot
                XCTAssertNotNil(
                  lanePointer.pointee.arm(
                    on: domain, deadline: 50, clock: clock, counter: 0,
                    tolerance: .strict, cookie: cookie))
              }
            }
          }
          XCTAssertEqual(lane.timerCount, 1_024)
        }
      }
    }
  }
}
