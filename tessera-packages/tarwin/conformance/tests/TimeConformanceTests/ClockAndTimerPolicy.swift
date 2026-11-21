import TarwinTime
import Testing

// Section 34 conformance pins for clock and timer policy (section 17).
// These are hosted pure-policy pins over the time package's own arithmetic;
// they are not evidence of calibrated architectural counters, a published
// time page or native timer delivery, which the native acceptance cases
// still owe.

@Test func utcSlewNeverExceeds500PpmOfElapsedRealTime() {
  // Section 17.1: the time service slews UTC at most 500 ppm; 500 ppm of
  // elapsed time is exactly elapsed / 2000.
  #expect(utcSlewLimit(1_000, elapsed: 2_000_000) == 1_000)
  #expect(utcSlewLimit(1_000_000, elapsed: 2_000_000) == 1_000)
  #expect(utcSlewLimit(1_001, elapsed: 2_000_000) == 1_000)
  // A correction below the budget passes through undiminished; zero elapsed
  // time permits no slew at all.
  #expect(utcSlewLimit(999, elapsed: 2_000_000) == 999)
  #expect(utcSlewLimit(1, elapsed: 0) == 0)
  #expect(utcSlewLimit(UInt64.max, elapsed: UInt64.max) == UInt64.max / 2000)
}

@Test func timerSlackClassesAreSpecExact() {
  // Section 17.2.1: slack is up to 1 ms for UserInteractive, 5 ms for
  // Default, 10 percent of the interval up to 1 s for Background, in
  // nanoseconds.
  #expect(TimerTolerance.strict.limit(interval: 60_000_000_000) == 0)
  #expect(TimerTolerance.interactive.limit(interval: 1) == 1_000_000)
  #expect(TimerTolerance.interactive.limit(interval: 60_000_000_000) == 1_000_000)
  #expect(TimerTolerance.standard.limit(interval: 1) == 5_000_000)
  #expect(TimerTolerance.standard.limit(interval: 60_000_000_000) == 5_000_000)
  // Background: 10 percent of the interval, exactly, until the 1 s cap.
  #expect(TimerTolerance.background.limit(interval: 5_000_000_000) == 500_000_000)
  #expect(TimerTolerance.background.limit(interval: 10_000_000_000) == 1_000_000_000)
  #expect(TimerTolerance.background.limit(interval: 60_000_000_000) == 1_000_000_000)
  #expect(TimerTolerance.background.limit(interval: 100) == 10)
  #expect(TimerTolerance.background.limit(interval: 9) == 0)
}

@Test func coalescingNeverFiresEarlyOrPastSlack() {
  // Section 17.2.1: the kernel coalesces timers within their slack. A
  // programmed wakeup inside the window is reused; anything earlier than the
  // deadline or beyond the slack is not.
  #expect(coalesceDeadline(1_000, slack: 100, programmed: 1_050) == 1_050)
  #expect(coalesceDeadline(1_000, slack: 100, programmed: 1_100) == 1_100)
  #expect(coalesceDeadline(1_000, slack: 100, programmed: 1_101) == 1_000)
  #expect(coalesceDeadline(1_000, slack: 100, programmed: 999) == 1_000)
  #expect(coalesceDeadline(1_000, slack: 0, programmed: 1_000) == 1_000)
  #expect(coalesceDeadline(1_000, slack: 0, programmed: 1_001) == 1_000)
}

@Test func monotonicWakeSourceControlsSystemSleepAdmission() throws {
  // Section 17.2: a wake-source timer must not silently become deferred.
  // Monotonic stops while asleep, so the only exact implementation is sleep
  // refusal; Boot can instead carry the wake on the independent alarm.
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  var monotonicSlots = Array(repeating: TimerSlot(), count: 2)
  monotonicSlots.withUnsafeMutableBufferPointer { storage in
    guard var queue = OneShotTimers(
      storage: storage, identity: 1, domain: .monotonic, wakesSystem: true),
      let deferred = queue.arm(
        deadline: 1_000, at: now, tolerance: .strict, cookie: 1, wakeSource: false)
    else { Issue.record("timer setup refused"); return }
    #expect(queue.systemSleepAdmission == .admissible)
    let marked = queue.setWakeSource(deferred, true)
    #expect(marked)
    #expect(queue.systemSleepAdmission == .refuseMonotonicWakeSource)
    let cancelled = queue.cancel(deferred)
    #expect(cancelled)
    #expect(queue.systemSleepAdmission == .admissible)
  }
  var bootSlots = Array(repeating: TimerSlot(), count: 1)
  bootSlots.withUnsafeMutableBufferPointer { storage in
    guard var queue = OneShotTimers(
      storage: storage, identity: 2, domain: .boot, wakesSystem: true)
    else { Issue.record("boot queue refused"); return }
    #expect(queue.arm(
      deadline: 1_000, at: now, tolerance: .strict, cookie: 2, wakeSource: true) != nil)
    #expect(queue.systemSleepAdmission == .admissible)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(1_000))
  }
}

@Test func deadlineTicksAreTheEarliestTickReachingTheDeadline() {
  // Section 17.2.3: deadline timers are programmed on the architectural
  // comparator, so the conversion must round up, never down — a rounded-down
  // comparator fires before its deadline.
  // A 24 MHz generic counter: exactly one second is exactly 24,000,000 ticks.
  #expect(deadlineTicks(1_000_000_000, frequency: 24_000_000) == 24_000_000)
  // One nanosecond needs the first tick even though that tick is 41.6 ns.
  #expect(deadlineTicks(1, frequency: 24_000_000) == 1)
  // 41 ns is still within the first tick; 42 ns needs the second.
  #expect(deadlineTicks(41, frequency: 24_000_000) == 1)
  #expect(deadlineTicks(42, frequency: 24_000_000) == 2)
  #expect(deadlineTicks(0, frequency: 24_000_000) == 0)
  // A zero frequency is no clock, and unrepresentable deadlines refuse
  // rather than wrapping into the past.
  #expect(deadlineTicks(1, frequency: 0) == nil)
  // A 292-year nanosecond deadline at 24 MHz is still representable; the
  // refusal boundary is an arithmetic overflow of the tick product, not a
  // large input.
  #expect(deadlineTicks(UInt64.max, frequency: 24_000_000) != nil)
  #expect(deadlineTicks(UInt64.max, frequency: UInt64.max) == nil)
}

@Test func counterDurationConversionIsExact() {
  // The time page arithmetic the clocks share: whole seconds convert
  // exactly, fractions truncate toward zero nanoseconds, and a zero
  // frequency or unrepresentable result is invalid rather than approximate.
  let second = counterDuration(24_000_000, frequency: 24_000_000)
  #expect(second.valid)
  #expect(second.ns == 1_000_000_000)
  let oneTick = counterDuration(1, frequency: 24_000_000)
  #expect(oneTick.valid)
  #expect(oneTick.ns == 41)  // floor(1e9 / 24e6)
  #expect(!counterDuration(1, frequency: 0).valid)
  let overflow = counterDuration(.max, frequency: 1)
  #expect(!overflow.valid)
}

private func timerQueueConstructs(
  storage: UnsafeMutableBufferPointer<TimerSlot>, domain: TimerDomain,
  binding: TimerClockBinding
) -> Bool {
  guard let queue = OneShotTimers(
    storage: storage, identity: 1, domain: domain, wakesSystem: false, clockBinding: binding)
  else { return false }
  _ = consume queue
  return true
}

@Test func cpuClockTimerQueuesAreBoundToExactlyOneMeasuredIdentity() {
  // Sections 17.1 and 17.2 put ThreadCpu and ProcessCpu clocks in the timer
  // contract. A queue measuring consumed CPU time is meaningful only for the
  // one thread or process whose clock it follows; system clocks have no such
  // object identity. Construction refuses mismatches rather than allowing a
  // deadline on one CPU clock to be sampled from another.
  var slots = Array(repeating: TimerSlot(), count: 1)
  slots.withUnsafeMutableBufferPointer { storage in
    #expect(timerQueueConstructs(storage: storage, domain: .monotonic, binding: .system))
    #expect(timerQueueConstructs(storage: storage, domain: .threadCpu, binding: .thread(11)))
    #expect(timerQueueConstructs(storage: storage, domain: .processCpu, binding: .process(12)))
    #expect(!timerQueueConstructs(storage: storage, domain: .threadCpu, binding: .system))
    #expect(!timerQueueConstructs(storage: storage, domain: .threadCpu, binding: .thread(0)))
    #expect(!timerQueueConstructs(storage: storage, domain: .processCpu, binding: .thread(11)))
    #expect(!timerQueueConstructs(storage: storage, domain: .utc, binding: .process(12)))
  }
}
