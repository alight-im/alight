import TarwinTime
import TarwinTimeDeep
import XCTest

private struct UTCFakeHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var programs = 0

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programs += 1
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
  }
}

final class DeepUTCQueueTests: XCTestCase {
  private func withQueue<Result>(
    identity: UInt64 = 77, capacity: Int = 8, wakesSystem: Bool = true,
    _ body: (inout DeepUTCTimerQueue) throws -> Result
  ) throws -> Result {
    var slots = Array(repeating: TimerSlot(), count: capacity)
    return try slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = DeepUTCTimerQueue(
        storage: storage, identity: identity, wakesSystem: wakesSystem)
      else {
        XCTFail("UTC queue refused valid fixed storage")
        throw XCTSkip("queue construction failed")
      }
      return try body(&queue)
    }
  }

  private func withLane<Result>(
    identityBase: UInt64 = 11, centerCapacity: Int = 4,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: centerCapacity)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: identityBase, bootQueue: identityBase + 11,
            center: identityBase + 22),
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

  func testUTCIsRequiredBeforeAWallClockTimerCanArm() throws {
    try withQueue { queue in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertNil(
        queue.arm(deadlineUTC: 10_000, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1))
      XCTAssertEqual(queue.publication(clock: clock, counter: 0), .none)
    }
  }

  func testEarliestUTCWindowProjectsToBootWithoutRewritingTheDeadline() throws {
    try withQueue { queue in
      var clock = try XCTUnwrap(SystemClocks(
        frequency: 1_000_000_000, counter: 0, utc: 10_000))
      _ = try XCTUnwrap(
        queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 9))
      XCTAssertEqual(queue.count, 1)
      XCTAssertEqual(queue.publication(clock: clock, counter: 0), .windowEnd(100))

      XCTAssertTrue(clock.stepUTC(to: 20_000, counter: 0))
      XCTAssertEqual(queue.publication(clock: clock, counter: 0), .windowEnd(0))

      XCTAssertTrue(clock.stepUTC(to: 5_000, counter: 0))
      XCTAssertEqual(queue.publication(clock: clock, counter: 0), .windowEnd(5_100))

      var expirations = Array(repeating: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false), count: 2)
      let drained = expirations.withUnsafeMutableBufferPointer { output in
        queue.takeExpirationBatch(clock: clock, counter: 5_100, into: output)
      }
      XCTAssertEqual(drained, 1)
      XCTAssertEqual(expirations[0].cookie, 9)
      XCTAssertEqual(expirations[0].firedAt, 10_100)
      XCTAssertFalse(expirations[0].more)
      XCTAssertEqual(queue.count, 0)
    }
  }

  func testPublicationFeedsABootCenterSourceAndTracksClockSteps() throws {
    try withQueue { queue in
      try withLane { lane in
        var clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 3))
        let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 8, domain: .monotonic))
        XCTAssertEqual(lane.deadlineSourceDomain(wrong), .monotonic)
        XCTAssertFalse(queue.publish(into: &lane, key: wrong, clock: clock, counter: 0))

        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        XCTAssertEqual(lane.deadlineSourceDomain(source), .boot)
        XCTAssertTrue(queue.publish(into: &lane, key: source, clock: clock, counter: 0))

        let now = try XCTUnwrap(clock.read(counter: 0))
        XCTAssertEqual(
          lane.nextDeadline(at: now),
          DeepNextDeadline(
            source: source, domain: .boot, windowEnd: 100, boot: 100, due: false))

        XCTAssertTrue(clock.stepUTC(to: 5_000, counter: 0))
        XCTAssertTrue(queue.publish(into: &lane, key: source, clock: clock, counter: 0))
        XCTAssertEqual(
          lane.nextDeadline(at: now),
          DeepNextDeadline(
            source: source, domain: .boot, windowEnd: 5_100, boot: 5_100, due: false))
      }
    }
  }

  /// A live Boot registration is not projection evidence for this queue
  /// unless its token is the queue's construction identity. Publication
  /// fails closed before another owner's registration can carry this
  /// queue's Boot window.
  func testPublicationRejectsRegistrationTokenMismatch() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 3))
        let wrongOwner = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .boot))
        XCTAssertFalse(queue.publish(into: &lane, key: wrongOwner, clock: clock, counter: 0))
      }
    }
  }

  func testUTCWakeSourceFoldsIntoSystemSleepAdmission() throws {
    try withQueue { queue in
      let clock = try XCTUnwrap(SystemClocks(
        frequency: 1_000_000_000, counter: 0, utc: 10_000))
      let key = try XCTUnwrap(
        queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 5))
      XCTAssertTrue(queue.setWakeSource(key, true))

      var folded = SystemSleepTimers()
      queue.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(
        deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
        .alarm(counter: 100, boot: 100))
    }
  }

  func testUnmarkedUTCWakeTimerDoesNotWakeAndWrongCapabilityCannotMark() throws {
    try withQueue { queue in
      let clock = try XCTUnwrap(SystemClocks(
        frequency: 1_000_000_000, counter: 0, utc: 10_000))
      _ = try XCTUnwrap(
        queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 5))
      var folded = SystemSleepTimers()
      queue.includeSleepTimers(in: &folded, clock: clock, counter: 0)
      XCTAssertEqual(deepSleepClockPlan(clock: clock, counter: 0, owed: folded), .noAlarm)
    }

    try withQueue(wakesSystem: false) { queue in
      let clock = try XCTUnwrap(SystemClocks(
        frequency: 1_000_000_000, counter: 0, utc: 10_000))
      XCTAssertNil(
        queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 5, wakeSource: true))
    }
  }

  /// Typed UTC sleep evidence comes from owner-authenticated wake marks.
  /// An earlier ordinary UTC timer does not set the alarm; the earliest
  /// marked wake source does, with exact UTC-to-Boot window conversion, and
  /// the folded evidence drives the independent-alarm plan.
  func testTypedUTCSleepEvidenceUsesOnlyExactWakeMarks() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 41, wakeSource: false))
        XCTAssertEqual(
          queue.nextWakeForSystemSleep(registeredIn: lane, key: source, clock: clock, counter: 0),
          TimerWakePlan.none)
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_300, clock: clock, counter: 0,
            tolerance: .strict, cookie: 42, wakeSource: true))

        XCTAssertEqual(queue.systemSleepAdmission(registeredIn: lane, key: source), .admissible)
        XCTAssertEqual(
          queue.nextWakeForSystemSleep(registeredIn: lane, key: source, clock: clock, counter: 0),
          .atBoot(300))

        var folded = SystemSleepTimers()
        XCTAssertTrue(
          queue.includeSleepTimers(
            in: &folded, registeredIn: lane, key: source, clock: clock, counter: 0))
        XCTAssertEqual(folded.wake, .atBoot(300))
        XCTAssertEqual(folded.admission, .admissible)
        XCTAssertEqual(
          deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
          .alarm(counter: 300, boot: 300))
      }
    }
  }

  /// A live registration is not sleep ownership evidence merely because it
  /// has the same Boot projection domain. Token or clock-meaning mismatch is
  /// nil evidence rather than an empty queue, and the typed fold is
  /// fail-closed unavailable wake evidence even when the foreign queue
  /// really contains a wake source.
  func testTypedUTCSleepEvidenceOwnershipMismatchIsFailClosed() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let wrongToken = try XCTUnwrap(lane.registerDeadlineSource(token: 999, domain: .boot))
        let wrongDomain = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .monotonic))
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_200, clock: clock, counter: 0,
            tolerance: .strict, cookie: 43, wakeSource: true))

        XCTAssertNil(queue.systemSleepAdmission(registeredIn: lane, key: wrongToken))
        XCTAssertNil(
          queue.nextWakeForSystemSleep(registeredIn: lane, key: wrongToken, clock: clock, counter: 0))
        XCTAssertNil(queue.systemSleepAdmission(registeredIn: lane, key: wrongDomain))

        var folded = SystemSleepTimers()
        XCTAssertFalse(
          queue.includeSleepTimers(
            in: &folded, registeredIn: lane, key: wrongToken, clock: clock, counter: 0))
        XCTAssertEqual(folded.wake, .unavailable)
        XCTAssertEqual(folded.admission, .admissible)
        XCTAssertEqual(
          deepSleepClockPlan(clock: clock, counter: 0, owed: folded),
          .wakeUnavailable)

        var domainFolded = SystemSleepTimers()
        XCTAssertFalse(
          queue.includeSleepTimers(
            in: &domainFolded, registeredIn: lane, key: wrongDomain, clock: clock, counter: 0))
        XCTAssertEqual(domainFolded.wake, .unavailable)
      }
    }
  }

  /// UTC audit visits exactly the active wall-clock timer set. Cancellation
  /// removes the cookie and empty pinned backing capacity is never exposed.
  func testActiveCookieAuditVisitsExactlyTheLiveUTCTimers() throws {
    try withQueue { queue in
      let clock = try XCTUnwrap(SystemClocks(
        frequency: 1_000_000_000, counter: 0, utc: 10_000))
      let cancelled = try XCTUnwrap(
        queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 31))
      _ = try XCTUnwrap(
        queue.arm(deadlineUTC: 10_200, clock: clock, counter: 0,
          tolerance: .strict, cookie: 32))
      _ = try XCTUnwrap(
        queue.arm(deadlineUTC: 10_300, clock: clock, counter: 0,
          tolerance: .strict, cookie: 33))
      XCTAssertTrue(queue.cancel(cancelled))

      var cookies: [UInt64] = []
      queue.forEachActiveCookie { cookies.append($0) }
      XCTAssertEqual(cookies.sorted(), [32, 33])
    }
  }

  func testSplitComparatorInterruptRoutesAndDrainsUTCSourceBeforeReplan() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 19))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        XCTAssertTrue(queue.publish(into: &lane, key: source, clock: clock, counter: 0))

        var hardware = UTCFakeHardware()
        XCTAssertEqual(
          lane.replanComparator(clock: clock, hardware: &hardware),
          .armed(counter: 100, changed: true, uncertain: false))
        hardware.counter = 100

        var laneOutput = Array(repeating: DeepTimerExpiration(
          domain: .boot,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
          count: 1)
        let batch = laneOutput.withUnsafeMutableBufferPointer { output in
          lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: output)
        }
        XCTAssertEqual(batch.drained, 0)
        XCTAssertEqual(batch.counter, 100)
        XCTAssertEqual(batch.deadline?.source, source)
        XCTAssertEqual(batch.deadline?.due, true)

        var utcOutput = Array(repeating:
          TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false), count: 1)
        let drained = utcOutput.withUnsafeMutableBufferPointer { output in
          queue.takeExpirationBatchAndPublish(
            into: &lane, key: source, clock: clock, counter: batch.counter, output: output)
        }
        XCTAssertEqual(drained, 1)
        XCTAssertEqual(utcOutput[0].cookie, 19)
        XCTAssertEqual(utcOutput[0].firedAt, 10_100)

        XCTAssertEqual(
          lane.finishComparatorInterrupt(clock: clock, hardware: &hardware),
          .idle(cancelled: false, uncertain: false))
        XCTAssertNil(lane.programmedComparator)
      }
    }
  }

  /// UTC migration is ownership transfer, not cancellation and re-arming.
  /// The destination receives the original key evidence, exact wake mark,
  /// explicit coalescing width and wall-clock periodic phase.
  func testUTCMigrationPreservesExactArmingAndKeyEvidence() throws {
    try withQueue(identity: 71) { source in
      try withQueue(identity: 72) { destination in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let oneShot = try XCTUnwrap(
          source.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .standard, slack: 40, cookie: 9))
        let periodic = try XCTUnwrap(
          source.armPeriodic(firstUTC: 10_200, period: 30, clock: clock, counter: 0,
            tolerance: .strict, cookie: 10, wakeSource: true))
        XCTAssertTrue(source.isWakeSource(periodic))

        let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 4)
        defer { entries.deallocate() }
        let batch = unsafe destination.migrateTimers(from: &source, into: entries)
        XCTAssertEqual(batch, DeepUTCTimerMigrationBatch(moved: 2, remaining: 0, refused: false))
        XCTAssertTrue(batch.complete)
        XCTAssertEqual(entries[0].cookie, 9)
        XCTAssertEqual(entries[0].source, oneShot)
        XCTAssertEqual(entries[1].cookie, 10)
        XCTAssertEqual(entries[1].source, periodic)
        XCTAssertNotEqual(entries[0].destination, oneShot)
        XCTAssertEqual(source.count, 0)
        XCTAssertEqual(destination.count, 2)
        XCTAssertFalse(source.cancel(oneShot))
        XCTAssertTrue(destination.isWakeSource(entries[1].destination))

        // Explicit width 40 survives exactly. Recomputing standard slack
        // would publish a later window end than UTC 10,140 (Boot 140).
        XCTAssertEqual(destination.publication(clock: clock, counter: 0), .windowEnd(140))

        var expirations = Array(repeating:
          TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false), count: 2)
        let drainedOneShot = expirations.withUnsafeMutableBufferPointer { output in
          destination.takeExpirationBatch(clock: clock, counter: 100, into: output)
        }
        XCTAssertEqual(drainedOneShot, 1)
        XCTAssertEqual(expirations[0].cookie, 9)
        XCTAssertEqual(expirations[0].firedAt, 10_100)
        XCTAssertFalse(expirations[0].more)

        // The periodic phase remains firstUTC + n * period. At UTC 10,235
        // the expired shots are 10,200 and 10,230, and the timer remains
        // armed for 10,260 rather than reanchoring at the migration or drain.
        let drainedPeriodic = expirations.withUnsafeMutableBufferPointer { output in
          destination.takeExpirationBatch(clock: clock, counter: 235, into: output)
        }
        XCTAssertEqual(drainedPeriodic, 1)
        XCTAssertEqual(expirations[0].cookie, 10)
        XCTAssertEqual(expirations[0].expirations, 2)
        XCTAssertEqual(expirations[0].firedAt, 10_235)
        XCTAssertTrue(expirations[0].more)
      }
    }
  }

  /// A small caller-provided UTC migration batch is continuation evidence,
  /// not refusal. Repeating the bounded operation drains the finite source in
  /// exact UTC deadline order.
  func testUTCMigrationBatchCanContinueWithoutRefusal() throws {
    try withQueue(identity: 71) { source in
      try withQueue(identity: 72) { destination in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        var keys: [TimerKey] = []
        for (deadline, cookie) in [(10_300, 3), (10_100, 1), (10_200, 2)] as [(UInt64, UInt64)] {
          keys.append(try XCTUnwrap(
            source.arm(deadlineUTC: deadline, clock: clock, counter: 0,
              tolerance: .strict, cookie: cookie)))
        }
        let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 2)
        defer { entries.deallocate() }

        let first = unsafe destination.migrateTimers(from: &source, into: entries)
        XCTAssertEqual(first, DeepUTCTimerMigrationBatch(moved: 2, remaining: 1, refused: false))
        XCTAssertFalse(first.complete)
        XCTAssertEqual(entries[0].source, keys[1])
        XCTAssertEqual(entries[0].cookie, 1)
        XCTAssertEqual(entries[1].source, keys[2])
        XCTAssertEqual(entries[1].cookie, 2)

        let second = unsafe destination.migrateTimers(from: &source, into: entries)
        XCTAssertEqual(second, DeepUTCTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertTrue(second.complete)
        XCTAssertEqual(entries[0].source, keys[0])
        XCTAssertEqual(entries[0].cookie, 3)
      }
    }
  }

  /// Wake capability is part of UTC migration compatibility. Refusal happens
  /// before destructive export, so the source timer remains live under its
  /// original key rather than being dropped or stripped of its mark.
  func testUTCWakeIncapableDestinationRefusesMigrationNondestructively() throws {
    try withQueue(identity: 71) { source in
      try withQueue(identity: 72, wakesSystem: false) { destination in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let key = try XCTUnwrap(
          source.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 9, wakeSource: true))
        let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
        defer { entries.deallocate() }

        let batch = unsafe destination.migrateTimers(from: &source, into: entries)
        XCTAssertEqual(batch, DeepUTCTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
        XCTAssertEqual(source.count, 1)
        XCTAssertEqual(destination.count, 0)
        XCTAssertTrue(source.isWakeSource(key))
        XCTAssertTrue(source.cancel(key))
      }
    }
  }

  /// The composed CPU-migration form republishes both lane centers in the
  /// same operation and programs only the destination comparator. The source
  /// center loses the UTC projection while the destination center gains the
  /// exact Boot window for the unmoved wall-clock deadline.
  func testUTCMigrationRepublishesLanesAndReplansDestination() throws {
    try withQueue(identity: 71) { sourceQueue in
      try withQueue(identity: 72) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            let oldKey = try XCTUnwrap(
              sourceQueue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
                tolerance: .strict, cookie: 19))
            let sourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let destinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            XCTAssertTrue(
              sourceQueue.publish(
                into: &sourceLane, key: sourceRegistration, clock: clock, counter: 0))

            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 2)
            defer { entries.deallocate() }
            var hardware = UTCFakeHardware()
            let migrated = unsafe destinationQueue.migrateTimersAndReplan(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: sourceRegistration,
              into: &destinationLane, key: destinationRegistration,
              clock: clock, counter: 0, hardware: &hardware, output: entries)

            XCTAssertEqual(
              migrated.mutation,
              DeepUTCTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
            XCTAssertEqual(
              migrated.comparator, .armed(counter: 100, changed: true, uncertain: false))
            XCTAssertEqual(hardware.programmed, 100)
            XCTAssertEqual(entries[0].source, oldKey)
            XCTAssertFalse(sourceQueue.cancel(oldKey))

            let now = try XCTUnwrap(clock.read(counter: 0))
            XCTAssertNil(sourceLane.nextDeadline(at: now))
            XCTAssertEqual(
              destinationLane.nextDeadline(at: now),
              DeepNextDeadline(
                source: destinationRegistration, domain: .boot,
                windowEnd: 100, boot: 100, due: false))
          }
        }
      }
    }
  }

  /// Foreign-CPU migration carries comparator evidence for both lane owners
  /// after both Boot projections have moved. The source already programs an
  /// earlier window than the timer left behind, so it needs no kick; the
  /// empty destination needs the migrated window programmed. Neither owner
  /// comparator is written by the migrating CPU.
  func testUTCRemoteMigrationCarriesSourceAndDestinationKickEvidence() throws {
    try withQueue(identity: 71) { sourceQueue in
      try withQueue(identity: 72) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            let sourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let destinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            var hardware = UTCFakeHardware()
            let first = try XCTUnwrap(sourceQueue.armAndReplan(
              into: &sourceLane, key: sourceRegistration,
              deadlineUTC: 10_100, clock: clock, counter: 0,
              hardware: &hardware, tolerance: .interactive, slack: 10,
              cookie: 19).mutation)
            _ = try XCTUnwrap(sourceQueue.arm(
              deadlineUTC: 10_300, clock: clock, counter: 0,
              tolerance: .strict, cookie: 20))
            XCTAssertEqual(hardware.programmed, 110)
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }

            let migrated = unsafe destinationQueue.migrateTimersAndRemoteNeed(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: sourceRegistration,
              into: &destinationLane, key: destinationRegistration,
              clock: clock, counter: 0, output: entries)

            XCTAssertEqual(
              migrated.batch,
              DeepUTCTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
            XCTAssertEqual(
              migrated.sourceNeed,
              DeepRemoteComparatorNeed(action: .none, uncertain: false))
            XCTAssertEqual(
              migrated.destinationNeed,
              DeepRemoteComparatorNeed(action: .program(counter: 110), uncertain: false))
            XCTAssertEqual(entries[0].source, first)
            XCTAssertEqual(sourceQueue.count, 1)
            XCTAssertEqual(destinationQueue.count, 1)
          }
        }
      }
    }
  }

  /// Source-owner UTC migration retires the stale exported wall-clock window
  /// from the source comparator before returning and carries exact foreign
  /// destination kick evidence. UTC deadlines themselves are unchanged; only
  /// their Boot projections move between lane owners.
  func testUTCSourceMigrationRepairsSourceAndCarriesDestinationKick() throws {
    try withQueue(identity: 71) { sourceQueue in
      try withQueue(identity: 72) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            let sourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let destinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            var hardware = UTCFakeHardware()
            let first = try XCTUnwrap(sourceQueue.armAndReplan(
              into: &sourceLane, key: sourceRegistration,
              deadlineUTC: 10_100, clock: clock, counter: 0,
              hardware: &hardware, tolerance: .interactive, slack: 10,
              cookie: 29).mutation)
            _ = try XCTUnwrap(sourceQueue.arm(
              deadlineUTC: 10_300, clock: clock, counter: 0,
              tolerance: .strict, cookie: 30))
            XCTAssertEqual(hardware.programmed, 110)
            hardware.programs = 0
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }

            let migrated = unsafe destinationQueue.migrateTimersAndReplanSource(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: sourceRegistration,
              into: &destinationLane, key: destinationRegistration,
              clock: clock, counter: 0, hardware: &hardware, output: entries)

            XCTAssertEqual(
              migrated.batch,
              DeepUTCTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
            XCTAssertEqual(
              migrated.comparator,
              .armed(counter: 300, changed: true, uncertain: false))
            XCTAssertEqual(
              migrated.destinationNeed,
              DeepRemoteComparatorNeed(action: .program(counter: 110), uncertain: false))
            XCTAssertEqual(hardware.programmed, 300)
            XCTAssertEqual(hardware.programs, 1)
            XCTAssertEqual(entries[0].source, first)
            XCTAssertEqual(sourceQueue.count, 1)
            XCTAssertEqual(destinationQueue.count, 1)
          }
        }
      }
    }
  }

  /// A source-registration mismatch cannot move UTC ownership, but the
  /// serialized source-owner pass still repairs the unchanged source center
  /// when hardware evidence was lost. No destination kick is invented.
  func testUTCSourceMigrationRefusalRepairsUnchangedSourceCenter() throws {
    try withQueue(identity: 71) { sourceQueue in
      try withQueue(identity: 72) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            let sourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 999, domain: .boot))
            let destinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            XCTAssertNotNil(sourceQueue.arm(
              deadlineUTC: 10_300, clock: clock, counter: 0,
              tolerance: .strict, cookie: 31))
            XCTAssertTrue(sourceLane.publishDeadlineSource(
              sourceRegistration,
              publication: sourceQueue.publication(clock: clock, counter: 0)))
            sourceLane.noteComparatorHardwareLost()
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }
            var hardware = UTCFakeHardware()

            let migrated = unsafe destinationQueue.migrateTimersAndReplanSource(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: sourceRegistration,
              into: &destinationLane, key: destinationRegistration,
              clock: clock, counter: 0, hardware: &hardware, output: entries)

            XCTAssertEqual(
              migrated.batch,
              DeepUTCTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
            XCTAssertEqual(
              migrated.comparator,
              .armed(counter: 300, changed: true, uncertain: false))
            XCTAssertNil(migrated.destinationNeed)
            XCTAssertEqual(hardware.programmed, 300)
            XCTAssertEqual(sourceQueue.count, 1)
            XCTAssertEqual(destinationQueue.count, 0)
          }
        }
      }
    }
  }

  /// A wrong-domain destination registration is detected before destructive
  /// export. The UTC source queue remains the owner of its live timer.
  func testUTCMigrationRejectsWrongLaneDomainNondestructively() throws {
    try withQueue(identity: 71) { sourceQueue in
      try withQueue(identity: 72) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            let key = try XCTUnwrap(
              sourceQueue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
                tolerance: .strict, cookie: 23))
            let sourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let wrongDestination = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .monotonic))
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }

            let batch = unsafe destinationQueue.migrateTimersAndPublish(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: sourceRegistration,
              into: &destinationLane, key: wrongDestination,
              clock: clock, counter: 0, output: entries)
            XCTAssertEqual(batch, DeepUTCTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
            XCTAssertEqual(sourceQueue.count, 1)
            XCTAssertEqual(destinationQueue.count, 0)
            XCTAssertTrue(sourceQueue.cancel(key))
          }
        }
      }
    }
  }

  /// A live registration whose token does not name the exact UTC queue is
  /// not ownership evidence. The composed migration refuses before export,
  /// leaving the source timer under its original queue even though both
  /// registrations are Boot-domain sources.
  func testUTCMigrationRejectsRegistrationTokenMismatchBeforeAnyExport() throws {
    try withQueue(identity: 71) { sourceQueue in
      try withQueue(identity: 72) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            _ = try XCTUnwrap(
              sourceQueue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
                tolerance: .strict, cookie: 29))
            let wrongSource = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 7, domain: .boot))
            let destinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }

            let batch = unsafe destinationQueue.migrateTimersAndPublish(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: wrongSource,
              into: &destinationLane, key: destinationRegistration,
              clock: clock, counter: 0, output: entries)
            XCTAssertEqual(batch, DeepUTCTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
          }
        }
      }
    }
  }

  /// Foreign-CPU UTC migration is bulk queue movement plus two fixed-center
  /// evidence samples. At full-queue scale those samples must not introduce a
  /// scan of unrelated lane state; each measured round moves 1,024 exact UTC
  /// armings across and back with both projections republished.
  func testUTCQueueRemoteMigrationBenchmark() throws {
    try withQueue(identity: 71, capacity: 1_024) { sourceQueue in
      try withQueue(identity: 72, capacity: 1_024) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            let sourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let destinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            for index in 0..<1_024 {
              XCTAssertNotNil(sourceQueue.arm(
                deadlineUTC: 20_000 + UInt64(index) * 17,
                clock: clock, counter: 0, tolerance: .strict,
                cookie: UInt64(index + 1)))
            }
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(
              capacity: 1_024)
            defer { entries.deallocate() }
            withUnsafeMutablePointer(to: &sourceLane) { sourceLanePointer in
              withUnsafeMutablePointer(to: &destinationLane) { destinationLanePointer in
                withUnsafeMutablePointer(to: &sourceQueue) { sourcePointer in
                  withUnsafeMutablePointer(to: &destinationQueue) { destinationPointer in
                    measure {
                      let forward = unsafe destinationPointer.pointee.migrateTimersAndRemoteNeed(
                        from: &sourcePointer.pointee,
                        sourceLane: &sourceLanePointer.pointee,
                        sourceKey: sourceRegistration,
                        into: &destinationLanePointer.pointee,
                        key: destinationRegistration,
                        clock: clock, counter: 0, output: entries)
                      let backward = unsafe sourcePointer.pointee.migrateTimersAndRemoteNeed(
                        from: &destinationPointer.pointee,
                        sourceLane: &destinationLanePointer.pointee,
                        sourceKey: destinationRegistration,
                        into: &sourceLanePointer.pointee,
                        key: sourceRegistration,
                        clock: clock, counter: 0, output: entries)
                      XCTAssertEqual(forward.batch.moved, 1_024)
                      XCTAssertEqual(backward.batch.moved, 1_024)
                    }
                  }
                }
              }
            }
            XCTAssertEqual(sourceQueue.count, 1_024)
            XCTAssertEqual(destinationQueue.count, 0)
          }
        }
      }
    }
  }

  /// UTC CPU-offline migration is a bulk operation whose cost remains the
  /// heap removal and insertion of the timers actually moved, never a scan of
  /// unrelated queue state. Each measured round moves a full queue across and
  /// back, keeping both directions at scale.
  func testUTCQueueRoundTripMigrationBenchmark() throws {
    try withQueue(identity: 71, capacity: 1_024) { source in
      try withQueue(identity: 72, capacity: 1_024) { destination in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        for i in 0..<1_024 {
          XCTAssertNotNil(
            source.arm(deadlineUTC: 20_000 + UInt64(i) * 17, clock: clock, counter: 0,
              tolerance: .strict, cookie: UInt64(i + 1)))
        }
        let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1_024)
        defer { entries.deallocate() }
        withUnsafeMutablePointer(to: &source) { sourcePointer in
          withUnsafeMutablePointer(to: &destination) { destinationPointer in
            measure {
              let forward = unsafe destinationPointer.pointee.migrateTimers(
                from: &sourcePointer.pointee, into: entries)
              let backward = unsafe sourcePointer.pointee.migrateTimers(
                from: &destinationPointer.pointee, into: entries)
              XCTAssertEqual(forward.moved, 1_024)
              XCTAssertEqual(backward.moved, 1_024)
            }
          }
        }
        XCTAssertEqual(source.count, 1_024)
        XCTAssertEqual(destination.count, 0)
      }
    }
  }

  /// The complete CPU-offline UTC evacuation composition remains bulk work in
  /// the number of timers moved. Preflight, projection republication and
  /// source withdrawal are constant machine-owner work around the same heap
  /// migration measured above; they never scan unrelated center or queue
  /// capacity. Each measured round evacuates a full queue in both directions
  /// and re-registers the empty destination-side source exactly as CPU
  /// readmission would before the next offline transition.
  func testUTCOfflineEvacuationRoundTripBenchmark() throws {
    try withQueue(identity: 71, capacity: 1_024) { sourceQueue in
      try withQueue(identity: 72, capacity: 1_024) { destinationQueue in
        try withLane(identityBase: 11, centerCapacity: 160) { sourceLane in
          try withLane(identityBase: 101, centerCapacity: 160) { destinationLane in
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))
            for index in 0..<1_024 {
              XCTAssertNotNil(
                sourceQueue.arm(
                  deadlineUTC: 20_000 + UInt64(index) * 17, clock: clock, counter: 0,
                  tolerance: .strict, cookie: UInt64(index + 1)))
            }
            var sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
              token: 71, domain: .boot))
            var destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
              token: 72, domain: .boot))
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(
              capacity: 1_024)
            defer { entries.deallocate() }

            withUnsafeMutablePointer(to: &sourceQueue) { sourceQueuePointer in
              withUnsafeMutablePointer(to: &destinationQueue) { destinationQueuePointer in
                withUnsafeMutablePointer(to: &sourceLane) { sourceLanePointer in
                  withUnsafeMutablePointer(to: &destinationLane) { destinationLanePointer in
                    measure {
                      guard let forwardPlan = DeepUTCOfflineEvacuationPlan(
                        sourceKey: sourceKey, destinationKey: destinationKey,
                        sourceQueueIdentity: 71, destinationQueueIdentity: 72)
                      else {
                        XCTFail("valid UTC queue identities refused an evacuation plan")
                        return
                      }
                      let forwardPreflight = unsafe forwardPlan.preflight(
                        sourceQueue: sourceQueuePointer.pointee,
                        destinationQueue: destinationQueuePointer.pointee,
                        sourceLane: sourceLanePointer.pointee,
                        destinationLane: destinationLanePointer.pointee,
                        output: entries)
                      XCTAssertEqual(forwardPreflight, .ready)
                      let forward = unsafe forwardPlan.evacuate(
                        sourceQueue: &sourceQueuePointer.pointee,
                        destinationQueue: &destinationQueuePointer.pointee,
                        sourceLane: &sourceLanePointer.pointee,
                        destinationLane: &destinationLanePointer.pointee,
                        clock: clock, counter: 0,
                        output: entries)
                      guard case .complete(let forwardBatch) = forward else {
                        XCTFail("forward UTC evacuation failed: \(forward)")
                        return
                      }
                      XCTAssertEqual(forwardBatch.moved, 1_024)

                      guard let returningSourceKey = sourceLanePointer.pointee
                        .registerDeadlineSource(token: 71, domain: .boot)
                      else {
                        XCTFail("source lane could not register the returning queue")
                        return
                      }
                      guard let backwardPlan = DeepUTCOfflineEvacuationPlan(
                        sourceKey: destinationKey, destinationKey: returningSourceKey,
                        sourceQueueIdentity: 72, destinationQueueIdentity: 71)
                      else {
                        XCTFail("valid UTC queue identities refused a return evacuation plan")
                        return
                      }
                      let backwardPreflight = unsafe backwardPlan.preflight(
                        sourceQueue: destinationQueuePointer.pointee,
                        destinationQueue: sourceQueuePointer.pointee,
                        sourceLane: destinationLanePointer.pointee,
                        destinationLane: sourceLanePointer.pointee,
                        output: entries)
                      XCTAssertEqual(backwardPreflight, .ready)
                      let backward = unsafe backwardPlan.evacuate(
                        sourceQueue: &destinationQueuePointer.pointee,
                        destinationQueue: &sourceQueuePointer.pointee,
                        sourceLane: &destinationLanePointer.pointee,
                        destinationLane: &sourceLanePointer.pointee,
                        clock: clock, counter: 0,
                        output: entries)
                      guard case .complete(let backwardBatch) = backward else {
                        XCTFail("backward UTC evacuation failed: \(backward)")
                        return
                      }
                      XCTAssertEqual(backwardBatch.moved, 1_024)

                      guard let nextDestinationKey = destinationLanePointer.pointee
                        .registerDeadlineSource(token: 72, domain: .boot)
                      else {
                        XCTFail("destination lane could not register the next queue")
                        return
                      }
                      sourceKey = returningSourceKey
                      destinationKey = nextDestinationKey
                    }
                  }
                }
              }
            }
            XCTAssertEqual(sourceQueue.count, 1_024)
            XCTAssertEqual(destinationQueue.count, 0)
          }
        }
      }
    }
  }

  /// CPU-offline evacuation is ownership transfer, so live Boot-domain
  /// registrations are not enough: preflight distinguishes a wrong presented
  /// queue from a registration whose token does not name the bound queue,
  /// and zero cannot be a queue identity.
  func testUTCOfflinePreflightRequiresExactQueueAndTokenIdentity() throws {
    try withQueue(identity: 71) { sourceQueue in
      try withQueue(identity: 72) { destinationQueue in
        try withLane(identityBase: 11) { sourceLane in
          try withLane(identityBase: 44) { destinationLane in
            let sourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let destinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            let wrongSourceRegistration = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 7, domain: .boot))
            let wrongDestinationRegistration = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 8, domain: .boot))
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }

            XCTAssertNil(DeepUTCOfflineEvacuationPlan(
              sourceKey: sourceRegistration, destinationKey: destinationRegistration,
              sourceQueueIdentity: 0, destinationQueueIdentity: 72))
            let plan = try XCTUnwrap(DeepUTCOfflineEvacuationPlan(
              sourceKey: sourceRegistration, destinationKey: destinationRegistration,
              sourceQueueIdentity: 71, destinationQueueIdentity: 72))
            XCTAssertEqual(
              unsafe plan.preflight(
                sourceQueue: sourceQueue, destinationQueue: destinationQueue,
                sourceLane: sourceLane, destinationLane: destinationLane,
                output: entries),
              .ready)

            let wrongQueuePlan = try XCTUnwrap(DeepUTCOfflineEvacuationPlan(
              sourceKey: sourceRegistration, destinationKey: destinationRegistration,
              sourceQueueIdentity: 70, destinationQueueIdentity: 72))
            XCTAssertEqual(
              unsafe wrongQueuePlan.preflight(
                sourceQueue: sourceQueue, destinationQueue: destinationQueue,
                sourceLane: sourceLane, destinationLane: destinationLane,
                output: entries),
              .sourceQueueIdentityMismatch)

            let wrongDestinationPlan = try XCTUnwrap(DeepUTCOfflineEvacuationPlan(
              sourceKey: sourceRegistration, destinationKey: destinationRegistration,
              sourceQueueIdentity: 71, destinationQueueIdentity: 70))
            XCTAssertEqual(
              unsafe wrongDestinationPlan.preflight(
                sourceQueue: sourceQueue, destinationQueue: destinationQueue,
                sourceLane: sourceLane, destinationLane: destinationLane,
                output: entries),
              .destinationQueueIdentityMismatch)

            let wrongSourceTokenPlan = try XCTUnwrap(DeepUTCOfflineEvacuationPlan(
              sourceKey: wrongSourceRegistration, destinationKey: destinationRegistration,
              sourceQueueIdentity: 71, destinationQueueIdentity: 72))
            XCTAssertEqual(
              unsafe wrongSourceTokenPlan.preflight(
                sourceQueue: sourceQueue, destinationQueue: destinationQueue,
                sourceLane: sourceLane, destinationLane: destinationLane,
                output: entries),
              .sourceRegistrationTokenMismatch)

            let wrongDestinationTokenPlan = try XCTUnwrap(DeepUTCOfflineEvacuationPlan(
              sourceKey: sourceRegistration, destinationKey: wrongDestinationRegistration,
              sourceQueueIdentity: 71, destinationQueueIdentity: 72))
            XCTAssertEqual(
              unsafe wrongDestinationTokenPlan.preflight(
                sourceQueue: sourceQueue, destinationQueue: destinationQueue,
                sourceLane: sourceLane, destinationLane: destinationLane,
                output: entries),
              .destinationRegistrationTokenMismatch)
          }
        }
      }
    }
  }

  /// An owning-CPU UTC wake-mark mutation republishes the exact UTC-to-Boot
  /// projection before returning. A matching comparator program is not
  /// rewritten, but lost hardware evidence is repaired in the same operation.
  func testUTCOwnerWakeMarkRepublishesAndRepairsComparator() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        var hardware = UTCFakeHardware()
        let armed = queue.armAndReplan(
          into: &lane, key: source, deadlineUTC: 10_500, clock: clock, counter: 0,
          hardware: &hardware, tolerance: .strict, cookie: 47)
        let timer = try XCTUnwrap(armed.mutation)
        XCTAssertEqual(hardware.programmed, 500)
        XCTAssertEqual(hardware.programs, 1)

        let marked = queue.setWakeSourceAndReplan(
          into: &lane, key: source, timer, true, clock: clock, counter: 0,
          hardware: &hardware)
        XCTAssertTrue(marked.mutation)
        XCTAssertEqual(marked.comparator, .armed(counter: 500, changed: false, uncertain: false))
        XCTAssertTrue(queue.isWakeSource(timer))
        XCTAssertEqual(hardware.programs, 1)

        lane.noteComparatorHardwareLost()
        let unmarked = queue.setWakeSourceAndReplan(
          into: &lane, key: source, timer, false, clock: clock, counter: 0,
          hardware: &hardware)
        XCTAssertTrue(unmarked.mutation)
        XCTAssertEqual(unmarked.comparator, .armed(counter: 500, changed: true, uncertain: false))
        XCTAssertFalse(queue.isWakeSource(timer))
        XCTAssertEqual(hardware.programmed, 500)
        XCTAssertEqual(hardware.programs, 2)

        XCTAssertTrue(queue.cancel(timer))
        let missing = queue.setWakeSourceAndReplan(
          into: &lane, key: source, timer, true, clock: clock, counter: 0,
          hardware: &hardware)
        XCTAssertFalse(missing.mutation)
        XCTAssertNil(missing.comparator)
        XCTAssertEqual(hardware.programs, 2)
      }
    }
  }

  /// UTC wake-mark mutation validates the live Boot registration before it
  /// changes sleep policy. A token mismatch cannot use another owner's lane
  /// registration as projection evidence.
  func testUTCOwnerWakeMarkRejectsRegistrationMismatchBeforeMutation() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let wrongOwner = try XCTUnwrap(lane.registerDeadlineSource(token: 7, domain: .boot))
        var hardware = UTCFakeHardware()
        let timer = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_500, clock: clock, counter: 0,
            tolerance: .strict, cookie: 48))

        let refused = queue.setWakeSourceAndReplan(
          into: &lane, key: wrongOwner, timer, true, clock: clock, counter: 0,
          hardware: &hardware)
        XCTAssertFalse(refused.mutation)
        XCTAssertNil(refused.comparator)
        XCTAssertFalse(queue.isWakeSource(timer))
        XCTAssertNil(hardware.programmed)
      }
    }
  }

  /// A remote UTC arm publishes its Boot projection and returns the exact
  /// owner-kick evidence from the same serialized center state.
  func testUTCRemoteArmPublishesProjectedKickEvidence() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        XCTAssertNotNil(
          lane.arm(on: .boot, deadline: 1_000, clock: clock, counter: 0,
            tolerance: .strict, cookie: 90))
        var hardware = UTCFakeHardware()
        XCTAssertEqual(
          lane.replanComparator(clock: clock, hardware: &hardware),
          .armed(counter: 1_000, changed: true, uncertain: false))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))

        let result = queue.armAndRemoteNeed(
          into: &lane, key: source, deadlineUTC: 10_500, clock: clock, counter: 0,
          tolerance: .strict, cookie: 41)

        XCTAssertNotNil(result.mutation)
        XCTAssertEqual(
          result.need,
          DeepRemoteComparatorNeed(
            action: .reprogramEarlier(counter: 500, programmed: 1_000), uncertain: false))
        let now = try XCTUnwrap(clock.read(counter: 0))
        XCTAssertEqual(
          lane.nextDeadline(at: now),
          DeepNextDeadline(
            source: source, domain: .boot, windowEnd: 500, boot: 500, due: false))
      }
    }
  }

  /// Every remote UTC mutation shape carries the same serialized evidence;
  /// refusal after key reuse mutates nothing and has no evidence.
  func testUTCRemoteMutationFormsAndRefusalEvidence() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        let armed = queue.armAndRemoteNeed(
          into: &lane, key: source, deadlineUTC: 11_000, clock: clock, counter: 0,
          tolerance: .strict, cookie: 42)
        let timer = try XCTUnwrap(armed.mutation)
        XCTAssertEqual(
          armed.need,
          DeepRemoteComparatorNeed(action: .program(counter: 1_000), uncertain: false))
        var hardware = UTCFakeHardware()
        XCTAssertEqual(
          lane.replanComparator(clock: clock, hardware: &hardware),
          .armed(counter: 1_000, changed: true, uncertain: false))

        let rearmed = queue.rearmAndRemoteNeed(
          into: &lane, key: source, timer, deadlineUTC: 10_700,
          clock: clock, counter: 0, tolerance: .strict)
        XCTAssertTrue(rearmed.mutation)
        XCTAssertEqual(
          rearmed.need,
          DeepRemoteComparatorNeed(
            action: .reprogramEarlier(counter: 700, programmed: 1_000), uncertain: false))
        _ = lane.replanComparator(clock: clock, hardware: &hardware)

        let periodic = queue.rearmPeriodicAndRemoteNeed(
          into: &lane, key: source, timer, firstUTC: 10_900, period: 100,
          clock: clock, counter: 0, tolerance: .strict)
        XCTAssertTrue(periodic.mutation)
        XCTAssertEqual(periodic.need?.action, DeepRemoteComparatorAction.none)

        let marked = queue.setWakeSourceAndRemoteNeed(
          into: &lane, key: source, timer, true, clock: clock, counter: 0)
        XCTAssertTrue(marked.mutation)
        XCTAssertEqual(marked.need?.action, DeepRemoteComparatorAction.none)

        let periodicArm = queue.armPeriodicAndRemoteNeed(
          into: &lane, key: source, firstUTC: 10_600, period: 200,
          clock: clock, counter: 0, tolerance: .strict, cookie: 43)
        XCTAssertNotNil(periodicArm.mutation)
        XCTAssertEqual(
          periodicArm.need,
          DeepRemoteComparatorNeed(
            action: .reprogramEarlier(counter: 600, programmed: 700), uncertain: false))
        XCTAssertEqual(
          lane.replanComparator(clock: clock, hardware: &hardware),
          .armed(counter: 600, changed: true, uncertain: false))

        let cancelled = queue.cancelAndRemoteNeed(
          into: &lane, key: source, timer, clock: clock, counter: 0)
        XCTAssertTrue(cancelled.mutation)
        XCTAssertEqual(cancelled.need?.action, DeepRemoteComparatorAction.none)
        let stale = queue.cancelAndRemoteNeed(
          into: &lane, key: source, timer, clock: clock, counter: 0)
        XCTAssertFalse(stale.mutation)
        XCTAssertNil(stale.need)
      }
    }
  }

  /// Registration validation happens before a remote queue mutation. A
  /// wrong-domain key leaves the UTC queue empty and produces no kick.
  func testUTCRemoteMutationRejectsWrongRegistrationBeforeMutation() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 42, domain: .monotonic))
        let result = queue.armAndRemoteNeed(
          into: &lane, key: wrong, deadlineUTC: 10_500, clock: clock, counter: 0,
          tolerance: .strict, cookie: 44)
        XCTAssertNil(result.mutation)
        XCTAssertNil(result.need)
        XCTAssertEqual(queue.count, 0)
      }
    }
  }

  /// A clock that cannot be sampled after a successful remote cancellation
  /// is fail-closed owner evidence, never silent completion.
  func testUTCRemoteCancellationPublishesUnreadableClockUncertainty() throws {
    try withQueue { queue in
      try withLane { lane in
        var clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        let timer = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_500, clock: clock, counter: 0,
            tolerance: .strict, cookie: 45))
        XCTAssertNotNil(
          queue.arm(deadlineUTC: 10_600, clock: clock, counter: 0,
            tolerance: .strict, cookie: 46))
        XCTAssertTrue(clock.suspend(counter: 0))

        let result = queue.cancelAndRemoteNeed(
          into: &lane, key: source, timer, clock: clock, counter: 0)

        XCTAssertTrue(result.mutation)
        XCTAssertEqual(
          result.need,
          DeepRemoteComparatorNeed(action: .clockUnreadable, uncertain: true))
      }
    }
  }

  /// Remote mutation evidence remains a root-window projection plus a center
  /// root and compare-word check at a full UTC queue; it never scans the
  /// timer slots behind the already-coalesced root.
  func testUTCRemoteMutationEvidenceBenchmark() throws {
    try withQueue(capacity: 1_024) { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        var markedTimer: TimerKey?
        for i in 0..<1_024 {
          let key = try XCTUnwrap(
            queue.arm(deadlineUTC: 20_000 + UInt64(i) * 17, clock: clock, counter: 0,
              tolerance: .strict, cookie: UInt64(i + 1)))
          if i == 0 { markedTimer = key }
        }
        let timer = try XCTUnwrap(markedTimer)
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        var marked = false
        var failed = false
        let expected = DeepRemoteComparatorAction.program(counter: 10_000)
        withUnsafeMutablePointer(to: &queue) { queuePointer in
          withUnsafeMutablePointer(to: &lane) { lanePointer in
            measure {
              for _ in 0..<512 {
                marked.toggle()
                let result = queuePointer.pointee.setWakeSourceAndRemoteNeed(
                  into: &lanePointer.pointee, key: source, timer, marked,
                  clock: clock, counter: 0)
                if !result.mutation || result.need?.action != expected { failed = true }
              }
            }
          }
        }
        XCTAssertFalse(failed)
      }
    }
  }

  /// Projection is one root-window conversion. It is constant in the number
  /// of armed UTC timers because the indexed queue has already coalesced
  /// them; interrupt and idle paths never scan the timer objects.
  func testUTCPublicationBenchmark() throws {
    try withQueue { queue in
      let clock = try XCTUnwrap(SystemClocks(
        frequency: 1_000_000_000, counter: 0, utc: 10_000))
      for i in 0..<8 {
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 20_000 + UInt64(i), clock: clock, counter: 0,
            tolerance: .strict, cookie: UInt64(i + 1)))
      }
      var observed = UInt64(0)
      withUnsafeMutablePointer(to: &queue) { queuePointer in
        measure {
          for _ in 0..<1_024 {
            if case .windowEnd(let boot) = queuePointer.pointee.publication(clock: clock, counter: 0) {
              observed &+= boot
            }
          }
        }
      }
      XCTAssertNotEqual(observed, 0)
    }
  }

  /// The split-interrupt drain is one bounded queue root operation plus one
  /// center republication. A periodic timer keeps the queue nonempty so the
  /// measurement is the steady interrupt path rather than allocation or
  /// rearming test scaffolding.
  func testUTCDrainAndPublishBenchmark() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        _ = try XCTUnwrap(
          queue.armPeriodic(firstUTC: 10_001, period: 1, clock: clock, counter: 0,
            tolerance: .strict, cookie: 31))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        XCTAssertTrue(queue.publish(into: &lane, key: source, clock: clock, counter: 0))
        var expirations = Array(repeating:
          TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false), count: 1)
        var counter = UInt64(1)
        var observed = 0
        withUnsafeMutablePointer(to: &queue) { queuePointer in
          withUnsafeMutablePointer(to: &lane) { lanePointer in
            measure {
              for _ in 0..<1_024 {
                let drained = expirations.withUnsafeMutableBufferPointer { output in
                  queuePointer.pointee.takeExpirationBatchAndPublish(
                    into: &lanePointer.pointee, key: source, clock: clock, counter: counter,
                    output: output)
                }
                observed += drained ?? 0
                counter &+= 1
              }
            }
          }
        }
        XCTAssertGreaterThan(observed, 0)
      }
    }
  }

  /// UTC active-cookie audit is proportional to live timers at queue scale.
  /// Each measured iteration visits all 1,024 active armings and verifies
  /// the complete audit count rather than a constant restatement.
  func testUTCActiveCookieAuditBenchmark() throws {
    try withQueue(capacity: 1_024) { queue in
      let clock = try XCTUnwrap(SystemClocks(
        frequency: 1_000_000_000, counter: 0, utc: 10_000))
      for index in 0..<1_024 {
        XCTAssertNotNil(
          queue.arm(
            deadlineUTC: 20_000 + UInt64(index) * 11,
            clock: clock, counter: 0, tolerance: .strict,
            cookie: UInt64(index + 1)))
      }
      withUnsafeMutablePointer(to: &queue) { queuePointer in
        let queueAddress = UnsafeMutableRawPointer(queuePointer)
        measure {
          let auditQueue = unsafe queueAddress.assumingMemoryBound(to: DeepUTCTimerQueue.self)
          var seen = 0
          auditQueue.pointee.forEachActiveCookie { _ in seen += 1 }
          XCTAssertEqual(seen, 1_024)
        }
      }
    }
  }

}
