import XCTest

@testable import TarwinPower

func withWakeAlarms<Result>(
  _ capacity: Int, _ body: (inout WakeAlarms) throws -> Result
) rethrows -> Result {
  var slots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: capacity)
  return try slots.withUnsafeMutableBufferPointer { buffer in
    var alarms = WakeAlarms(slots: buffer)!
    return try body(&alarms)
  }
}

final class WakeAlarmTests: XCTestCase {
  func testSchedulingIsAttributedOrderedAndWindowsAreProgrammed() {
    withWakeAlarms(3) { alarms in
      let a = alarms.schedule(process: 11, port: 101, key: 1, deadline: 100, tolerance: 100)
      let b = alarms.schedule(process: 12, port: 102, key: 2, deadline: 90, tolerance: 5)
      let c = alarms.schedule(process: 13, port: 103, key: 3, deadline: 80, tolerance: 1_000)
      XCTAssertNotEqual(a, 0)
      XCTAssertNotEqual(b, 0)
      XCTAssertNotEqual(c, 0)
      XCTAssertEqual(alarms.count, 3)
      XCTAssertEqual(alarms.nextDeadline, 80)
      XCTAssertEqual(alarms.nextWakeLimit, 95)
      XCTAssertEqual(alarms.alarm(id: a)?.process, 11)
      XCTAssertEqual(alarms.alarm(id: a)?.port, 101)
      XCTAssertEqual(alarms.alarm(id: a)?.key, 1)
      XCTAssertNil(alarms.takeDue(now: 79))
      XCTAssertEqual(alarms.takeDue(now: 80)?.id, c)
      XCTAssertEqual(alarms.nextDeadline, 90)
      XCTAssertEqual(alarms.nextWakeLimit, 95)
      XCTAssertEqual(alarms.takeDue(now: 95)?.id, b)
      XCTAssertEqual(alarms.takeDue(now: 199)?.id, a)
      XCTAssertNil(alarms.takeDue(now: .max))
      XCTAssertEqual(alarms.count, 0)
      XCTAssertNil(alarms.nextDeadline)
      XCTAssertNil(alarms.nextWakeLimit)
    }
  }

  func testTheUpcomingIdentifierIsTheOneTheNextScheduleReturns() {
    withWakeAlarms(3) { alarms in
      var seen: [UInt64] = []
      // Through fills, cancellations and reuse the prediction always holds,
      // and it names the slot the owner keeps its own storage under.
      for round in 0..<12 {
        let expected = alarms.upcomingID()
        XCTAssertNotEqual(expected, 0)
        XCTAssertEqual(alarms.upcomingID(), expected, "asking does not consume the identifier")
        let id = alarms.schedule(
          process: 1, port: 2, key: UInt64(round), deadline: UInt64(100 + round), tolerance: 0)
        XCTAssertEqual(id, expected)
        XCTAssertFalse(seen.contains(id), "an identifier is never issued twice")
        seen.append(id)
        let slot = WakeAlarms.slot(of: id, limit: alarms.limit)
        XCTAssertNotNil(slot)
        XCTAssertTrue((0..<alarms.limit).contains(slot ?? -1))
        if round % 3 != 0 { XCTAssertTrue(alarms.cancel(id)) }
        if alarms.count == alarms.limit {
          XCTAssertEqual(alarms.upcomingID(), 0, "a full registry has no next identifier")
          XCTAssertEqual(
            alarms.schedule(process: 1, port: 2, key: 0, deadline: 1, tolerance: 0), 0)
          XCTAssertTrue(alarms.cancel(id))
        }
      }
      // Two live alarms never share a slot.
      let a = alarms.schedule(process: 1, port: 2, key: 0, deadline: 1, tolerance: 0)
      let b = alarms.schedule(process: 1, port: 2, key: 0, deadline: 1, tolerance: 0)
      XCTAssertNotEqual(
        WakeAlarms.slot(of: a, limit: alarms.limit), WakeAlarms.slot(of: b, limit: alarms.limit))
      XCTAssertNil(WakeAlarms.slot(of: 0, limit: alarms.limit))
    }
  }

  func testCancellationGenerationsAndSaturation() {
    withWakeAlarms(1) { alarms in
      XCTAssertEqual(alarms.schedule(process: 0, port: 109, key: 9, deadline: 10, tolerance: 0), 0)
      XCTAssertEqual(alarms.schedule(process: 9, port: 0, key: 9, deadline: 10, tolerance: 0), 0)
      let first = alarms.schedule(process: 9, port: 109, key: 9, deadline: .max - 2, tolerance: 100)
      XCTAssertNotEqual(first, 0)
      XCTAssertEqual(alarms.alarm(id: first)?.latest, .max)
      XCTAssertEqual(alarms.schedule(process: 10, port: 110, key: 10, deadline: 1, tolerance: 0), 0)
      XCTAssertTrue(alarms.cancel(first))
      XCTAssertFalse(alarms.cancel(first))
      let recycled = alarms.schedule(process: 9, port: 109, key: 9, deadline: 3, tolerance: 0)
      XCTAssertNotEqual(recycled, 0)
      XCTAssertNotEqual(recycled, first)
      XCTAssertNil(alarms.alarm(id: first))
      XCTAssertFalse(alarms.cancel(first))
      XCTAssertEqual(alarms.takeDue(now: 3)?.id, recycled)
    }
  }

  func testDueBatchIsBoundedAndProcessDeathDoesNotCancelAWake() {
    withWakeAlarms(4) { alarms in
      var ids: [UInt64] = []
      for process in 1...4 {
        let id = alarms.schedule(
          process: UInt64(process), port: UInt64(process + 100), key: UInt64(process),
          deadline: 20, tolerance: 0)
        XCTAssertNotEqual(id, 0)
        ids.append(id)
      }
      var output = [WakeAlarm](repeating: WakeAlarm(id: 0, process: 0, port: 0, key: 0, deadline: 0, latest: 0), count: 2)
      let written = output.withUnsafeMutableBufferPointer { alarms.takeDueBatch(at: 20, into: $0) }
      XCTAssertEqual(written, 2)
      XCTAssertEqual(output.map(\.process), [1, 2])
      XCTAssertEqual(alarms.count, 2)
      // There is deliberately no dropProcess for these alarms: the wake must
      // survive the requester so it can resume or relaunch it. The remaining
      // wakes therefore still fire even if process teardown happened here.
      var rest: [WakeAlarm] = []
      while let alarm = alarms.takeDue(now: 20) { rest.append(alarm) }
      XCTAssertEqual(rest.map(\.process), [3, 4])
    }
  }

  func testPeriodicStandbyWakeKeepsIdentityCoalescesAndCancels() {
    withWakeAlarms(2) { alarms in
      XCTAssertEqual(
        alarms.schedulePeriodic(process: 1, port: 2, key: 3, deadline: 10, tolerance: 6, period: 0),
        0)
      let oneShot = alarms.schedule(process: 2, port: 3, key: 4, deadline: 50, tolerance: 0)
      let periodic = alarms.schedulePeriodic(
        process: 1, port: 2, key: 3, deadline: 10, tolerance: 6, period: 30)
      XCTAssertNotEqual(oneShot, 0)
      XCTAssertNotEqual(periodic, 0)
      XCTAssertEqual(alarms.count, 2)
      XCTAssertEqual(alarms.nextDeadline, 10)
      XCTAssertEqual(alarms.nextWakeLimit, 16)

      let first = alarms.takeDue(now: 20)
      XCTAssertEqual(first?.id, periodic)
      XCTAssertEqual(first?.deadline, 10)
      XCTAssertEqual(first?.period, 30)
      XCTAssertEqual(alarms.count, 2)
      XCTAssertEqual(alarms.alarm(id: periodic)?.deadline, 40)
      XCTAssertEqual(alarms.nextDeadline, 40)
      XCTAssertEqual(alarms.nextWakeLimit, 46)

      let second = alarms.takeDue(now: 45)
      XCTAssertEqual(second?.id, periodic)
      XCTAssertEqual(second?.deadline, 40)
      XCTAssertEqual(alarms.alarm(id: periodic)?.deadline, 70)
      XCTAssertEqual(alarms.nextDeadline, 50)
      XCTAssertEqual(alarms.takeDue(now: 50)?.id, oneShot)
      XCTAssertEqual(alarms.count, 1)

      // When the system stays asleep or the drain is delayed across several
      // periods, one maintenance wake coalesces them and the alarm resumes at
      // the next future period boundary with the same cancellation identity.
      let coalesced = alarms.takeDue(now: 215)
      XCTAssertEqual(coalesced?.id, periodic)
      XCTAssertEqual(coalesced?.deadline, 70)
      XCTAssertEqual(alarms.alarm(id: periodic)?.deadline, 220)
      XCTAssertEqual(alarms.nextWakeLimit, 226)
      XCTAssertTrue(alarms.cancel(periodic))
      XCTAssertFalse(alarms.cancel(periodic))
      XCTAssertEqual(alarms.count, 0)
    }
  }

  func testInterleavedPeriodicRearmsPreserveHeapOrderAndIdentities() {
    withWakeAlarms(4) { alarms in
      let inputs: [(deadline: UInt64, period: UInt64)] = [(3, 7), (4, 11), (5, 13), (6, 17)]
      var expected: [UInt64: UInt64] = [:]
      var periods: [UInt64: UInt64] = [:]
      var ids: [UInt64] = []
      for (index, input) in inputs.enumerated() {
        let id = alarms.schedulePeriodic(
          process: UInt64(index + 1), port: 2, key: UInt64(index),
          deadline: input.deadline, tolerance: 2, period: input.period)
        XCTAssertNotEqual(id, 0)
        ids.append(id)
        expected[id] = input.deadline
        periods[id] = input.period
      }

      for now in UInt64(1)...400 {
        if now == 150 {
          XCTAssertTrue(alarms.cancel(ids[2]))
          expected.removeValue(forKey: ids[2])
          periods.removeValue(forKey: ids[2])
        }
        var deliveries = 0
        while let due = alarms.takeDue(now: now) {
          deliveries += 1
          XCTAssertLessThan(deliveries, 8)
          XCTAssertEqual(due.deadline, expected[due.id])
          guard let period = periods[due.id] else {
            XCTFail("missing periodic expectation")
            return
          }
          let elapsed = now - due.deadline
          expected[due.id] = due.deadline + (elapsed / period + 1) * period
        }
        XCTAssertEqual(alarms.nextDeadline, expected.values.min())
      }
      XCTAssertEqual(alarms.count, 3)
      XCTAssertNil(alarms.alarm(id: ids[2]))
      for index in [0, 1, 3] { XCTAssertNotNil(alarms.alarm(id: ids[index])) }
    }
  }

  func testPeriodicWakeAtRepresentableTimeLimitCannotDrainForever() {
    withWakeAlarms(1) { alarms in
      let periodic = alarms.schedulePeriodic(
        process: 1, port: 2, key: 3, deadline: .max - 1, tolerance: 4, period: .max)
      XCTAssertNotEqual(periodic, 0)
      XCTAssertEqual(alarms.takeDue(now: .max - 1)?.deadline, .max - 1)
      XCTAssertEqual(alarms.alarm(id: periodic)?.deadline, .max)
      XCTAssertEqual(alarms.count, 1)
      XCTAssertEqual(alarms.takeDue(now: .max)?.deadline, .max)
      XCTAssertEqual(alarms.count, 0)
      XCTAssertNil(alarms.alarm(id: periodic))

      let unit = alarms.schedulePeriodic(
        process: 1, port: 2, key: 4, deadline: 0, tolerance: 0, period: 1)
      XCTAssertNotEqual(unit, 0)
      XCTAssertEqual(alarms.takeDue(now: .max)?.id, unit)
      XCTAssertEqual(alarms.count, 0)
      XCTAssertNil(alarms.alarm(id: unit))
    }
  }

  func testHeapRemainsOrderedAcrossInterleavedSchedulesAndCancels() {
    withWakeAlarms(32) { alarms in
      var live: [UInt64: UInt64] = [:]
      for step in 0..<240 {
        let deadline = UInt64((step * 37 + 11) % 101)
        if step % 5 == 4, let victim = live.keys.sorted().first {
          XCTAssertTrue(alarms.cancel(victim))
          live.removeValue(forKey: victim)
        } else {
          let id = alarms.schedule(
            process: UInt64(step % 7 + 1), port: UInt64(step % 5 + 1), key: UInt64(step),
            deadline: deadline, tolerance: UInt64(step % 13))
          XCTAssertNotEqual(id, 0)
          live[id] = deadline
        }
        if let next = alarms.nextDeadline {
          XCTAssertEqual(next, live.values.min())
        }
        if step % 17 == 16 {
          let now: UInt64 = step % 2 == 0 ? 50 : 101
          var previous: UInt64 = 0
          var first = true
          while let alarm = alarms.takeDue(now: now) {
            XCTAssertTrue(first || alarm.deadline >= previous)
            first = false
            previous = alarm.deadline
            live.removeValue(forKey: alarm.id)
          }
        }
      }
      var previous: UInt64 = 0
      var first = true
      while let alarm = alarms.takeDue(now: 101) {
        XCTAssertTrue(first || alarm.deadline >= previous)
        first = false
        previous = alarm.deadline
        live.removeValue(forKey: alarm.id)
      }
      XCTAssertTrue(live.isEmpty)
    }
  }
}
