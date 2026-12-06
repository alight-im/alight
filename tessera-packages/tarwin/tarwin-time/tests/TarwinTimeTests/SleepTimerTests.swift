import TarwinTime
import XCTest

/// What the kernel's timer tables owe one system sleep, folded (Tarwin.md
/// section 17.2 rule 2).
final class SleepTimerTests: XCTestCase {
  private let second: UInt64 = 1_000_000_000

  /// Clocks 100 s after boot that slept 40 s of them.
  private func clocks() throws -> (SystemClocks, UInt64, SystemTime) {
    var clock = try XCTUnwrap(SystemClocks(frequency: second, counter: 0))
    XCTAssertTrue(clock.suspend(counter: 30 * second))
    XCTAssertTrue(clock.resume(counter: 70 * second, sleepNS: 40 * second))
    let counter = 100 * second
    let now = try XCTUnwrap(clock.read(counter: counter))
    XCTAssertEqual(now.boot - now.monotonic, 40 * second)
    return (clock, counter, now)
  }

  private func withQueue(
    _ domain: TimerDomain, identity: UInt64, capacity: Int = 8,
    _ body: (inout OneShotTimers) -> Void
  ) {
    var slots = Array(repeating: TimerSlot(), count: capacity)
    slots.withUnsafeMutableBufferPointer { storage in
      guard
        var queue = unsafe OneShotTimers(
          storage: storage, identity: identity, domain: domain, wakesSystem: true)
      else { return XCTFail("queue refused") }
      body(&queue)
    }
  }

  func testNothingArmedOwesASleepNothing() throws {
    let (clock, counter, now) = try clocks()
    var owed = SystemSleepTimers()
    withQueue(.boot, identity: 1) { owed.include($0, clock: clock, counter: counter) }
    owed.includeTimerObjects(nextWakeBoot: nil, monotonicWakeSources: 0, at: now)
    XCTAssertEqual(owed.wake, .none)
    XCTAssertEqual(owed.admission, .admissible)
  }

  func testTheAlarmIsTheEarliestWakeSourceOfAnyTable() throws {
    let (clock, counter, now) = try clocks()
    // Whichever table holds the earlier wake source, in either order of
    // inclusion, and a timer that is no wake source never moves the alarm.
    for (queueAt, objectsAt) in [(20, 50), (50, 20)] as [(UInt64, UInt64)] {
      for queueFirst in [true, false] {
        withQueue(.boot, identity: 2) { queue in
          XCTAssertNotNil(
            queue.arm(
              deadline: now.boot + queueAt * second, at: now, tolerance: .strict, cookie: 1,
              wakeSource: true))
          XCTAssertNotNil(
            queue.arm(
              deadline: now.boot + second, at: now, tolerance: .strict, cookie: 2,
              wakeSource: false))
          var owed = SystemSleepTimers()
          if queueFirst { owed.include(queue, clock: clock, counter: counter) }
          owed.includeTimerObjects(
            nextWakeBoot: now.boot + objectsAt * second, monotonicWakeSources: 0, at: now)
          if !queueFirst { owed.include(queue, clock: clock, counter: counter) }
          XCTAssertEqual(owed.wake, .atBoot(now.boot + 20 * second))
          XCTAssertEqual(owed.admission, .admissible)
        }
      }
    }
  }

  func testAMonotonicWakeSourceInAnyTableRefusesTheSleep() throws {
    let (clock, counter, now) = try clocks()
    var objects = SystemSleepTimers()
    objects.includeTimerObjects(nextWakeBoot: now.boot + second, monotonicWakeSources: 1, at: now)
    XCTAssertEqual(objects.admission, .refuseMonotonicWakeSource)
    // A later table with none does not lift the refusal.
    objects.includeTimerObjects(nextWakeBoot: nil, monotonicWakeSources: 0, at: now)
    XCTAssertEqual(objects.admission, .refuseMonotonicWakeSource)

    withQueue(.monotonic, identity: 3) { queue in
      XCTAssertNotNil(
        queue.arm(
          deadline: now.monotonic + second, at: now, tolerance: .strict, cookie: 1,
          wakeSource: true))
      var owed = SystemSleepTimers()
      owed.include(queue, clock: clock, counter: counter)
      XCTAssertEqual(owed.admission, .refuseMonotonicWakeSource)
    }
    // One that is no wake source is deferred and refuses nothing.
    withQueue(.monotonic, identity: 4) { queue in
      XCTAssertNotNil(
        queue.arm(
          deadline: now.monotonic + second, at: now, tolerance: .strict, cookie: 1,
          wakeSource: false))
      var owed = SystemSleepTimers()
      owed.include(queue, clock: clock, counter: counter)
      XCTAssertEqual(owed.admission, .admissible)
      XCTAssertEqual(owed.wake, .none)
    }
  }

  func testAWakeAlreadyOwedIsPlannedForThePresent() throws {
    let (_, _, now) = try clocks()
    var owed = SystemSleepTimers()
    owed.includeTimerObjects(nextWakeBoot: now.boot - second, monotonicWakeSources: 0, at: now)
    XCTAssertEqual(owed.wake, .atBoot(now.boot))
  }

  func testPrecomputedOwnerEvidenceFoldsLikeAQueue() throws {
    let (_, _, now) = try clocks()
    var owed = SystemSleepTimers()
    owed.include(wakePlan: .atBoot(now.boot + 9 * second), admission: .admissible)
    owed.include(wakePlan: .atBoot(now.boot + 4 * second), admission: .admissible)
    XCTAssertEqual(owed.wake, .atBoot(now.boot + 4 * second))
    XCTAssertEqual(owed.admission, .admissible)

    owed.include(wakePlan: .none, admission: .refuseMonotonicWakeSource)
    XCTAssertEqual(owed.admission, .refuseMonotonicWakeSource)
    owed.include(wakePlan: .unavailable, admission: .admissible)
    XCTAssertEqual(owed.wake, .unavailable)
    owed.include(wakePlan: .atBoot(now.boot), admission: .admissible)
    XCTAssertEqual(owed.wake, .unavailable)
  }

  func testAnAlarmThatCannotBePlannedIsNotDropped() throws {
    let (clock, counter, now) = try clocks()
    // A UTC wake source with no UTC to read it on.
    withQueue(.utc, identity: 5) { queue in
      let wall = SystemTime(monotonic: now.monotonic, boot: now.boot, utc: 500 * second)
      XCTAssertNotNil(
        queue.arm(
          deadline: 600 * second, at: wall, tolerance: .strict, cookie: 1, wakeSource: true))
      var owed = SystemSleepTimers()
      owed.include(queue, clock: clock, counter: counter)
      owed.includeTimerObjects(nextWakeBoot: now.boot + second, monotonicWakeSources: 0, at: now)
      XCTAssertEqual(owed.wake, .unavailable)
    }
  }

  func testARunningCPUIsProgrammedFromAMonotonicDeadline() throws {
    let (_, _, now) = try clocks()
    XCTAssertEqual(TimerWakePlan.atMonotonic(nil, at: now), TimerWakePlan.none)
    XCTAssertEqual(
      TimerWakePlan.atMonotonic(now.monotonic + 7 * second, at: now),
      .atBoot(now.boot + 7 * second))
    XCTAssertEqual(TimerWakePlan.atMonotonic(now.monotonic - 1, at: now), .atBoot(now.boot))
    XCTAssertEqual(TimerWakePlan.atMonotonic(.max, at: now), .unavailable)
  }

  /// The fold over full queues of every system clock: three heap-root reads
  /// and a table's two words, whatever is armed.
  func testFullTablesSleepFoldBenchmark() throws {
    let (clock, counter, now) = try clocks()
    // Reference-type boxes: the escaping `measure` closure may not capture
    // the noncopyable queues themselves.
    var bootSlots = Array(repeating: TimerSlot(), count: 4_096)
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4_096)
    bootSlots.withUnsafeMutableBufferPointer { bootStorage in
      monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
        let bootBox = QueueBox(storage: bootStorage, identity: 6, domain: .boot)
        let monotonicBox = QueueBox(storage: monotonicStorage, identity: 7, domain: .monotonic)
        for i in 0..<4_096 {
          XCTAssertNotNil(
            bootBox.queue.arm(
              deadline: now.boot + second + UInt64(i) * 1_507, at: now, tolerance: .strict,
              cookie: UInt64(i + 1), wakeSource: i % 2 == 0))
          XCTAssertNotNil(
            monotonicBox.queue.arm(
              deadline: now.monotonic + second + UInt64(i) * 1_307, at: now, tolerance: .strict,
              cookie: UInt64(i + 1), wakeSource: false))
        }
        var owed = SystemSleepTimers()
        measure {
          for _ in 0..<1_024 {
            owed = SystemSleepTimers()
            owed.include(bootBox.queue, clock: clock, counter: counter)
            owed.include(monotonicBox.queue, clock: clock, counter: counter)
            owed.includeTimerObjects(
              nextWakeBoot: now.boot + 2 * second, monotonicWakeSources: 0, at: now)
          }
        }
        XCTAssertEqual(owed.wake, .atBoot(now.boot + second))
        XCTAssertEqual(owed.admission, .admissible)
      }
    }
  }
}
