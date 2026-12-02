import TarwinTime
import Testing

private func testTime(monotonic: UInt64 = 0, boot: UInt64 = 0) -> SystemTime {
  SystemTime(monotonic: monotonic, boot: boot, utc: nil)
}

private func withPeriodicTimers(
  _ domain: TimerDomain, wake: Bool = false, count: Int = 8, id: UInt64 = 1,
  _ body: (inout OneShotTimers) throws -> Void
) throws {
  var slots = Array(repeating: TimerSlot(), count: count)
  try slots.withUnsafeMutableBufferPointer {
    guard var queue = OneShotTimers(storage: $0, identity: id, domain: domain, wakesSystem: wake)
    else { Issue.record("queue refused"); return }
    try body(&queue)
  }
}

@Test func periodicTimersKeepExactPhaseAndCoalesceMissedPeriods() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let initial = try #require(clock.read(counter: 0))
  try withPeriodicTimers(.boot) { queue in
    let armed = queue.armPeriodic(
      first: 100, period: 25, at: initial, tolerance: .strict, cookie: 71)
    let key = try #require(armed)
    #expect(queue.count == 1)
    #expect(queue.takeExpiration(at: testTime(boot:99)) == nil)

    let drainedFirst = queue.takeExpiration(at: testTime(boot:100))
    let first = try #require(drainedFirst)
    #expect(first == TimerExpiration(cookie: 71, expirations: 1, firedAt: 100, more: true))
    #expect(queue.count == 1)
    #expect(queue.takeExpiration(at: testTime(boot:124)) == nil)

    let drainedSecond = queue.takeExpiration(at: testTime(boot:125))
    let second = try #require(drainedSecond)
    #expect(second == TimerExpiration(cookie: 71, expirations: 1, firedAt: 125, more: true))

    // Phases at 150 and 175 both pass before the consumer drains. The packet
    // aggregates exactly those two expirations and the next phase remains 200;
    // it is not reanchored at the 176 delivery instant.
    let drainedLate = queue.takeExpiration(at: testTime(boot:176))
    let late = try #require(drainedLate)
    #expect(late == TimerExpiration(cookie: 71, expirations: 2, firedAt: 176, more: true))
    #expect(queue.takeExpiration(at: testTime(boot:199)) == nil)
    #expect(queue.cancel(key) == true)
    #expect(queue.count == 0)
  }
}

@Test func periodicSlackUsesThePeriodRatherThanTheFirstLeadTime() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withPeriodicTimers(.boot, wake: true, count: 1) { queue in
    let first: UInt64 = 12_000_000_000
    #expect(queue.armPeriodic(
      first: first, period: 100_000_000, at: now, tolerance: .background,
      slack: .max, cookie: 9, wakeSource: true) != nil)
    // Background tolerance is ten percent of the periodic interval, not ten
    // percent of the twelve-second first lead time.
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: false)
      == .atBoot(first + 10_000_000))
  }
}

@Test func periodicAutomaticRequeuePreservesKeyAndWakeMark() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withPeriodicTimers(.boot, wake: true, count: 2) { queue in
    let armed = queue.armPeriodic(
      first: 100, period: 40, at: now, tolerance: .strict, cookie: 17,
      wakeSource: true)
    let key = try #require(armed)
    #expect(queue.isWakeSource(key) == true)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(100))
    let drained = queue.takeExpiration(at: testTime(boot:100))
    let expiry = try #require(drained)
    #expect(expiry.more)
    #expect(queue.isWakeSource(key) == true)
    #expect(queue.nextWake(clock: clock, counter: 100, preparingSleep: true) == .atBoot(140))
    #expect(queue.rearm(key, deadline: 500, at: testTime(boot:100), tolerance: .strict) == true)
    #expect(queue.isWakeSource(key) == true)
    #expect(queue.takeExpiration(at: testTime(boot:500))
      == TimerExpiration(cookie: 17, expirations: 1, firedAt: 500, more: false))
    #expect(queue.count == 0)
  }
}

@Test func armingCanSwitchBetweenOneShotAndPeriodicWithoutChangingIdentity() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withPeriodicTimers(.boot, count: 1) { queue in
    let armed = queue.arm(deadline: 100, at: now, tolerance: .strict, cookie: 31)
    let key = try #require(armed)
    #expect(queue.rearmPeriodic(
      key, first: 200, period: 50, at: now, tolerance: .strict) == true)
    #expect(queue.takeExpiration(at: testTime(boot:250))
      == TimerExpiration(cookie: 31, expirations: 2, firedAt: 250, more: true))
    #expect(queue.rearm(key, deadline: 400, at: testTime(boot:250), tolerance: .strict) == true)
    #expect(queue.takeExpiration(at: testTime(boot:400))
      == TimerExpiration(cookie: 31, expirations: 1, firedAt: 400, more: false))
    #expect(queue.count == 0)
    #expect(queue.armPeriodic(
      first: 10, period: 0, at: now, tolerance: .strict, cookie: 32) == nil)
  }
}

@Test func bootPeriodicCatchupAfterSleepDoesNotAdvanceMonotonicTime() throws {
  var clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let initial = try #require(clock.read(counter: 0))
  try withPeriodicTimers(.boot, wake: true, count: 1) { boot in
    try withPeriodicTimers(.monotonic, count: 1, id: 2) { monotonic in
      #expect(boot.armPeriodic(
        first: 100, period: 50, at: initial, tolerance: .strict, cookie: 41,
        wakeSource: true) != nil)
      #expect(monotonic.armPeriodic(
        first: 100, period: 50, at: initial, tolerance: .strict, cookie: 42) != nil)
      #expect(clock.suspend(counter: 0) == true)
      #expect(clock.resume(counter: 0, sleepNS: 235) == true)
      let resumed = try #require(clock.read(counter: 0))
      #expect(resumed.boot == 235 && resumed.monotonic == 0)
      // Boot deadlines at 100, 150 and 200 expire after the deferred queue is
      // drained; 250 remains future. Monotonic time did not advance across the
      // same sleep, so its first phase is not due.
      #expect(boot.takeExpiration(at: resumed)
        == TimerExpiration(cookie: 41, expirations: 3, firedAt: 235, more: true))
      #expect(monotonic.takeExpiration(at: resumed) == nil)
      #expect(monotonic.takeExpiration(at: testTime(monotonic: 100, boot: 235))
        == TimerExpiration(cookie: 42, expirations: 1, firedAt: 100, more: true))
    }
  }
}

@Test func periodicBatchIsBoundedAndLeavesLaterExpiriesArmed() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withPeriodicTimers(.boot, count: 3) { queue in
    #expect(queue.armPeriodic(first: 100, period: 100, at: now, tolerance: .strict, cookie: 51) != nil)
    #expect(queue.armPeriodic(first: 110, period: 100, at: now, tolerance: .strict, cookie: 52) != nil)
    #expect(queue.armPeriodic(first: 120, period: 100, at: now, tolerance: .strict, cookie: 53) != nil)
    var output = Array(repeating: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false), count: 2)
    let written = output.withUnsafeMutableBufferPointer {
      queue.takeExpirationBatch(at: testTime(boot:500), into: $0)
    }
    #expect(written == 2)
    #expect(output[0].cookie == 51 && output[0].expirations == 5 && output[0].more)
    #expect(output[1].cookie == 52 && output[1].expirations == 4 && output[1].more)
    #expect(queue.count == 3)
    let drainedLast = queue.takeExpiration(at: testTime(boot:500))
    let last = try #require(drainedLast)
    #expect(last.cookie == 53 && last.expirations == 4 && last.more)
    #expect(queue.takeExpiration(at: testTime(boot:500)) == nil)
    #expect(queue.count == 3)
  }
}

@Test func periodicExpiryAtTheEndOfRepresentableTimeCannotLivelock() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withPeriodicTimers(.boot, count: 1) { queue in
    #expect(queue.armPeriodic(
      first: UInt64.max - 2, period: 2, at: now, tolerance: .strict, cookie: 61) != nil)
    let drained = queue.takeExpiration(at: testTime(boot:UInt64.max))
    let expiry = try #require(drained)
    // The final representable tick is the last expiry. Another phase would
    // have no representable deadline, so this packet is terminal rather than
    // a permanently due zero-time timer.
    #expect(expiry.cookie == 61 && expiry.expirations == 2 && !expiry.more)
    #expect(queue.count == 0)
  }
}
