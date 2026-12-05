import TarwinTime
import TarwinTimeDeep
import XCTest

private struct UTCFakeHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
  }
}

final class DeepUTCQueueTests: XCTestCase {
  private func withQueue<Result>(
    wakesSystem: Bool = true,
    _ body: (inout DeepUTCTimerQueue) throws -> Result
  ) throws -> Result {
    var slots = Array(repeating: TimerSlot(), count: 8)
    return try slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = DeepUTCTimerQueue(
        storage: storage, identity: 77, wakesSystem: wakesSystem)
      else {
        XCTFail("UTC queue refused valid fixed storage")
        throw XCTSkip("queue construction failed")
      }
      return try body(&queue)
    }
  }

  private func withLane<Result>(
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 11, bootQueue: 22, center: 33),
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

        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 9, domain: .boot))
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

  func testSplitComparatorInterruptRoutesAndDrainsUTCSourceBeforeReplan() throws {
    try withQueue { queue in
      try withLane { lane in
        let clock = try XCTUnwrap(SystemClocks(
          frequency: 1_000_000_000, counter: 0, utc: 10_000))
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 19))
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 12, domain: .boot))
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
        let source = try XCTUnwrap(lane.registerDeadlineSource(token: 13, domain: .boot))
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
}
