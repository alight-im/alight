import TarwinTime
import Testing

private func withTimers(
  _ domain: TimerDomain, wake: Bool = false, count: Int = 8, id: UInt64 = 1,
  _ body: (inout OneShotTimers) throws -> Void
) throws {
  var slots = Array(repeating: TimerSlot(), count: count)
  let binding: TimerClockBinding = switch domain {
  case .threadCpu: .thread(7)
  case .processCpu: .process(8)
  default: .system
  }
  try slots.withUnsafeMutableBufferPointer {
    guard var queue = OneShotTimers(
      storage: $0, identity: id, domain: domain, wakesSystem: wake, clockBinding: binding)
    else { Issue.record("queue refused"); return }
    try body(&queue)
  }
}

private func constructsQueue(
  storage: UnsafeMutableBufferPointer<TimerSlot>, domain: TimerDomain,
  binding: TimerClockBinding
) -> Bool {
  guard let queue = OneShotTimers(
    storage: storage, identity: 1, domain: domain, wakesSystem: false, clockBinding: binding)
  else { return false }
  _ = consume queue
  return true
}

@Test func cpuTimerQueuesRequireTheirMeasuredClockIdentity() throws {
  var slots = Array(repeating: TimerSlot(), count: 1)
  slots.withUnsafeMutableBufferPointer { storage in
    // A system-wide binding cannot interpret consumed thread or process CPU
    // time, and CPU-time bindings would make a system clock depend on one object.
    #expect(!constructsQueue(storage: storage, domain: .threadCpu, binding: .system))
    #expect(!constructsQueue(storage: storage, domain: .processCpu, binding: .thread(7)))
    #expect(!constructsQueue(storage: storage, domain: .boot, binding: .process(8)))
    #expect(!constructsQueue(storage: storage, domain: .threadCpu, binding: .thread(0)))

    guard let threadQueue = OneShotTimers(
      storage: storage, identity: 1, domain: .threadCpu, wakesSystem: false,
      clockBinding: .thread(7))
    else { Issue.record("valid thread CPU queue refused"); return }
    #expect(threadQueue.clockBinding == .thread(7))
  }
}

@Test func timerQueueRefusesBackingBeyondItsWidth() throws {
  var slots = Array(repeating: TimerSlot(), count: OneShotTimers.maximumSlots + 1)
  slots.withUnsafeMutableBufferPointer { storage in
    #expect(!constructsQueue(storage: storage, domain: .monotonic, binding: .system))
  }
}

@Test func indexedTimersStayOrderedAcrossCancelAndSlotReuse() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let origin = try #require(clock.read(counter: 0))
  try withTimers(.boot, count: 127) { queue in
    var seed: UInt64 = 71, cookie: UInt64 = 0
    func draw() -> UInt64 {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return seed >> 32
    }
    var pending: [UInt64: (key: TimerKey, start: UInt64, end: UInt64)] = [:]
    var stale: TimerKey?
    for now in UInt64(0)..<3000 {
      if now % 3 == 0, let i = pending.keys.sorted().first, let item = pending.removeValue(forKey: i) {
        #expect(queue.cancel(item.key) == true)
        stale = item.key
      }
      for _ in 0..<2 {
        let start = now + draw() % 100, slack = draw() % 23
        cookie += 1
        if let key = queue.arm(deadline: start, at: origin, tolerance: .standard, slack: slack, cookie: cookie) {
          pending[cookie] = (key, start, start + slack)
        } else { #expect(pending.count == 127) }
      }
      if let stale { #expect(queue.cancel(stale) == false) }
      if now % 7 == 0, let i = pending.keys.max(), let item = pending[i] {
        let start = now + draw() % 120, slack = draw() % 19
        #expect(queue.rearm(item.key, deadline: start, at: origin, tolerance: .interactive, slack: slack) == true)
        pending[i] = (item.key, start, start + slack)
      }
      let expected = pending.values.map(\.end).min().map { TimerWakePlan.atBoot(max(now,$0)) } ?? .none
      #expect(queue.nextWake(clock: clock, counter: now, preparingSleep: false) == expected)
      if now % 17 == 0 {
        let time = try #require(clock.read(counter: now))
        while let item = queue.takeDue(at: time) {
          let removed = pending.removeValue(forKey: item)
          let fired = try #require(removed)
          #expect(fired.start <= now)
        }
        #expect(pending.values.allSatisfy { $0.start > now })
      }
      #expect(queue.count == pending.count)
    }
  }
}

@Test func forEachActiveCookieVisitsExactlyTheOccupiedSlots() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withTimers(.boot, count: 4) { queue in
    func cookies() -> [UInt64] {
      var ids: [UInt64] = []
      queue.forEachActiveCookie { ids.append($0) }
      return ids.sorted()
    }
    #expect(cookies() == [])
    guard let first = queue.arm(deadline: 100, at: now, tolerance: .strict, cookie: 11),
      let second = queue.arm(deadline: 200, at: now, tolerance: .strict, cookie: 22)
    else { Issue.record("arm refused"); return }
    #expect(cookies() == [11, 22])
    let cancelledFirst = queue.cancel(first)
    #expect(cancelledFirst)
    #expect(cookies() == [22])
    let cancelledSecond = queue.cancel(second)
    #expect(cancelledSecond)
    #expect(cookies() == [])
  }
}

@Test func timerCapacityAndQoS() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withTimers(.boot, count: OneShotTimers.maximumSlots) { queue in
    for i in 1...OneShotTimers.maximumSlots {
      guard queue.arm(deadline: UInt64(i), at: now, tolerance: .strict, cookie: UInt64(i)) != nil
      else { Issue.record("refused within capacity"); return }
    }
    let full = queue.arm(
      deadline: 100, at: now, tolerance: .strict,
      cookie: UInt64(OneShotTimers.maximumSlots + 1))
    #expect(full == nil && queue.count == OneShotTimers.maximumSlots)
  }
  try withTimers(.monotonic, wake: true, count: 1) { queue in
    for (q,limit) in [(TimerTolerance.interactive, UInt64(1_000_000)), (.standard,5_000_000),
      (.background,1_000_000_000), (.strict,0)] {
      let start: UInt64 = 12_000_000_000
      let armed = queue.arm(deadline: start, at: now, tolerance: q, slack: .max, cookie: 3)
      let key = try #require(armed)
      #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: false) == .atBoot(start + limit))
      // Monotonic stops with the system, so sleep cannot make this timer
      // cross its deadline. Wake programming is separate from sleep admission:
      // it never programs the independent alarm for this clock.
      #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)
      #expect(queue.nextWake(clock: clock, counter: start, preparingSleep: true) == .none)
      try withTimers(.boot, id: 2) { other in
        _ = other.arm(deadline: 1, at: now, tolerance: .strict, cookie: 3)
        #expect(other.cancel(key) == false)
      }
      #expect(queue.cancel(key) == true)
    }
    _ = queue.arm(deadline: .max - 1, at: now, tolerance: .background, cookie: 7)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: false) == .atBoot(.max))
  }
}

@Test func differentClockDomainsAcrossSleep() throws {
  var clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 3))
  let now = try #require(clock.read(counter: 3))
  try withTimers(.boot, wake: true) { wake in
    try withTimers(.boot) { deferred in
      try withTimers(.monotonic) { active in
        _ = wake.arm(deadline: 100, at: now, tolerance: .strict, cookie: 71, wakeSource: true)
        _ = deferred.arm(deadline: 50, at: now, tolerance: .strict, cookie: 72)
        _ = active.arm(deadline: 80, at: now, tolerance: .strict, cookie: 73)
        #expect(deferred.nextWake(clock: clock, counter: 3, preparingSleep: true) == .none)
        #expect(wake.nextWake(clock: clock, counter: 3, preparingSleep: true) == .atBoot(100))
        #expect(clock.suspend(counter: 13) == true)
        #expect(clock.resume(counter: 0, sleepNS: 95) == true)
        let resumed = try #require(clock.read(counter: 0))
        #expect(wake.takeDue(at: resumed) == 71 && deferred.takeDue(at: resumed) == 72)
        #expect(active.takeDue(at: resumed) == nil)
        #expect(active.nextWake(clock: clock, counter: 0, preparingSleep: false) == .atBoot(175))
        #expect(clock.compareValue(forBoot: 175, counter: 0) == 70)
      }
    }
  }
}

@Test func timerWakeRecalculatesAfterUtcSlewAndStep() throws {
  var clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  try withTimers(.utc, wake: true) { queue in
    let unsynced = try #require(clock.read(counter: 0))
    let key = queue.arm(deadline: 1, at: unsynced, tolerance: .strict, cookie: 99)
    #expect(key == nil)
    #expect(clock.stepUTC(to: 1_000, counter: 0) == true)
    let t = try #require(clock.read(counter: 0))
    _ = queue.arm(deadline: 21_000, at: t, tolerance: .strict, cookie: 99, wakeSource: true)
    for (shift, target) in [(Int64(80), UInt64(19_991)), (-80,20_010), (1,19_999)] {
      #expect(clock.slewUTC(by: shift, counter: 0) == true)
      #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(target))
      let early = try #require(clock.read(counter: target - 1))
      #expect(queue.takeDue(at: early) == nil)
    }
    #expect(clock.stepUTC(to: 22_000, counter: 110) == true)
    #expect(queue.nextWake(clock: clock, counter: 110, preparingSleep: true) == .atBoot(110))
    let stepped = try #require(clock.read(counter: 110))
    #expect(queue.takeDue(at: stepped) == 99)
    #expect(queue.takeDue(at: stepped) == nil)
  }
}

@Test func monotonicTimersDoNotProgramSystemSleepWake() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withTimers(.monotonic, wake: true, count: 1) { queue in
    #expect(queue.arm(deadline: 1_000, at: now, tolerance: .strict, cookie: 77) != nil)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: false) == .atBoot(1_000))
    // While awake the per-CPU comparator still uses the Monotonic deadline.
    // The independent sleep alarm is never programmed for that clock; explicit
    // wake-source marks instead refuse entry through systemSleepAdmission.
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)
    #expect(queue.nextWake(clock: clock, counter: 1_100, preparingSleep: true) == .none)
  }

  try withTimers(.boot, wake: true, count: 1) { queue in
    #expect(queue.arm(deadline: 1_000, at: now, tolerance: .strict, cookie: 88, wakeSource: true) != nil)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(1_000))
  }
}

@Test func monotonicWakeSourceRefusesSystemSleepAdmission() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withTimers(.monotonic, wake: true, count: 2) { queue in
    #expect(queue.systemSleepAdmission == .admissible)
    guard let deferred = queue.arm(
      deadline: 1_000, at: now, tolerance: .strict, cookie: 77, wakeSource: false),
      let alarm = queue.arm(
        deadline: 2_000, at: now, tolerance: .strict, cookie: 78, wakeSource: true)
    else { Issue.record("arm refused"); return }
    #expect(queue.systemSleepAdmission == .refuseMonotonicWakeSource)
    // Awake programming is unchanged: the refusal is for system sleep, not
    // for the per-CPU architectural comparator that can fire while running.
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: false) == .atBoot(1_000))
    let clearedAlarm = queue.setWakeSource(alarm, false)
    #expect(clearedAlarm)
    #expect(queue.systemSleepAdmission == .admissible)
    let markedDeferred = queue.setWakeSource(deferred, true)
    #expect(markedDeferred)
    #expect(queue.systemSleepAdmission == .refuseMonotonicWakeSource)
    let cancelledDeferred = queue.cancel(deferred)
    #expect(cancelledDeferred)
    #expect(queue.systemSleepAdmission == .admissible)
  }

  // Boot and UTC wake sources can be carried by the independent wake alarm,
  // so they do not refuse sleep; they program it instead.
  try withTimers(.boot, wake: true, count: 1) { queue in
    #expect(queue.arm(
      deadline: 1_000, at: now, tolerance: .strict, cookie: 88, wakeSource: true) != nil)
    #expect(queue.systemSleepAdmission == .admissible)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(1_000))
  }
}

@Test func cpuClockTimersConsumeOnlyMeasuredCPUtime() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let system = try #require(clock.read(counter: 0))
  try withTimers(.threadCpu, count: 4) { queue in
    #expect(queue.arm(
      deadline: 10, at: system, tolerance: .strict, cookie: 99) == nil)
    let start = system.withCPUTime(thread: 100)
    let first = queue.arm(
      deadline: 250, at: start, tolerance: .standard, slack: 100, cookie: 11)
    let second = queue.arm(
      deadline: 300, at: start, tolerance: .standard, slack: 25, cookie: 22)
    #expect(first != nil && second != nil)
    // The earliest closing window is the second timer's 325; delivering then
    // also covers the first timer's 250...350 window.
    #expect(queue.nextCPUAccountingCheckpoint(at: start) == 325)

    let wallOnly = SystemTime(monotonic: 60_000_000_000, boot: 60_000_000_000, utc: nil)
    #expect(queue.takeDue(at: wallOnly) == nil)
    let before = system.withCPUTime(thread: 249)
    #expect(queue.takeDue(at: before) == nil)
    #expect(queue.nextCPUAccountingCheckpoint(at: before) == 325)
    #expect(queue.takeDue(at: system.withCPUTime(thread: 250)) == 11)
    #expect(queue.takeDue(at: system.withCPUTime(thread: 299)) == nil)
    #expect(queue.takeDue(at: system.withCPUTime(thread: 300)) == 22)
    #expect(queue.nextCPUAccountingCheckpoint(at: system.withCPUTime(thread: 300)) == nil)
  }

  try withTimers(.processCpu, wake: true, count: 1) { queue in
    let start = system.withCPUTime(process: 500)
    #expect(queue.arm(deadline: 800, at: start, tolerance: .strict, cookie: 33) != nil)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)
    #expect(queue.takeDue(at: system.withCPUTime(process: 799)) == nil)
    #expect(queue.takeDue(at: system.withCPUTime(process: 800)) == 33)
  }

  try withTimers(.threadCpu, wake: true, count: 1) { queue in
    let start = system.withCPUTime(thread: 500)
    #expect(queue.arm(deadline: 500, at: start, tolerance: .strict, cookie: 44) != nil)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)
  }
}

@Test func processCPUTimerUsesProcessAccountingClock() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let system = try #require(clock.read(counter: 0))
  var laneStorage = [CPUTimeLane()]
  try laneStorage.withUnsafeMutableBufferPointer { lanes in
    guard var processClock = ProcessCPUTime(id: 7, frequency: 1_000_000_000, lanes: lanes),
      var thread = ThreadCPUTime(id: 71, process: 7)
    else { Issue.record("CPU clock refused"); return }
    let run = try #require(processClock.begin(&thread, on: 0, counter: 1_000))
    #expect(processClock.end(run, thread: &thread, counter: 1_250))
    let consumed = try #require(processClock.processNanoseconds { cpu in
      cpu == 0 ? 1_250 : nil
    })
    #expect(consumed == 250)
    try withTimers(.processCpu, count: 1) { queue in
      let sample = system.withCPUTime(process: consumed)
      #expect(queue.arm(deadline: 250, at: sample, tolerance: .strict, cookie: 55) != nil)
      #expect(queue.takeDue(at: sample) == 55)
    }
  }
}

@Test func wakeSourceMarksArePerTimerAndIndexed() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withTimers(.boot, wake: true, count: 6) { queue in
    guard let deferred = queue.arm(
      deadline: 50, at: now, tolerance: .strict, cookie: 1, wakeSource: false),
      let alarm = queue.arm(
        deadline: 100, at: now, tolerance: .strict, cookie: 2, wakeSource: true),
      let legacyDefault = queue.arm(deadline: 150, at: now, tolerance: .strict, cookie: 3)
    else { Issue.record("arm refused"); return }

    // A wake-capable queue does not mark a newly armed timer by default:
    // only the explicit TimerOptions.Wake mark may wake the system.
    #expect(queue.isWakeSource(deferred) == false)
    #expect(queue.isWakeSource(alarm) == true)
    #expect(queue.isWakeSource(legacyDefault) == false)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: false) == .atBoot(50))
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(100))

    #expect(queue.setWakeSource(deferred, true) == true)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(50))
    #expect(queue.setWakeSource(alarm, false) == true)
    #expect(queue.setWakeSource(deferred, false) == true)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)

    // Rearm preserves an unmentioned mark and the wake heap follows the new
    // closing window; explicitly clearing it leaves no wake-source timer.
    #expect(queue.setWakeSource(legacyDefault, true) == true)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(150))
    #expect(queue.rearm(
      legacyDefault, deadline: 80, at: now, tolerance: .strict) == true)
    #expect(queue.isWakeSource(legacyDefault) == true)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(80))
    #expect(queue.rearm(
      legacyDefault, deadline: 200, at: now, tolerance: .strict, wakeSource: false) == true)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)

    #expect(queue.rearm(deferred, deadline: 70, at: now, tolerance: .strict, wakeSource: true) == true)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .atBoot(70))
    #expect(queue.cancel(deferred) == true)
    #expect(queue.isWakeSource(deferred) == false)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)
  }

  try withTimers(.boot, wake: false, count: 1) { queue in
    #expect(queue.arm(
      deadline: 10, at: now, tolerance: .strict, cookie: 4, wakeSource: true) == nil)
    guard let deferred = queue.arm(
      deadline: 10, at: now, tolerance: .strict, cookie: 5, wakeSource: false)
    else { Issue.record("deferred arm refused"); return }
    #expect(queue.isWakeSource(deferred) == false)
    #expect(queue.setWakeSource(deferred, true) == false)
    #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true) == .none)
  }
}

@Test func wakeSourceHeapSurvivesRearmCancelAndSlotReuse() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let now = try #require(clock.read(counter: 0))
  try withTimers(.boot, wake: true, count: 37) { queue in
    var seed: UInt64 = 19
    func draw() -> UInt64 {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return seed >> 32
    }
    var pending: [UInt64: (key: TimerKey, end: UInt64, wake: Bool)] = [:]
    var cookie: UInt64 = 0
    for round in UInt64(0)..<900 {
      if round % 5 == 0, let victim = pending.keys.sorted().first,
        let item = pending.removeValue(forKey: victim)
      {
        #expect(queue.cancel(item.key) == true)
      }
      if round % 7 == 0, let victim = pending.keys.max(), let item = pending[victim] {
        let deadline = round + 1 + draw() % 180
        let slack = draw() % 17
        let mark: Bool? = draw() % 3 == 0 ? nil : draw() % 2 == 0
        #expect(queue.rearm(
          item.key, deadline: deadline, at: now, tolerance: .standard,
          slack: slack, wakeSource: mark) == true)
        pending[victim] = (
          item.key, deadline + slack,
          mark ?? item.wake)
      }
      cookie += 1
      let deadline = round + 1 + draw() % 200
      let slack = draw() % 23
      let marked = draw() % 2 == 0
      if let key = queue.arm(
        deadline: deadline, at: now, tolerance: .standard, slack: slack,
        cookie: cookie, wakeSource: marked)
      {
        pending[cookie] = (key, deadline + slack, marked)
      } else {
        #expect(pending.count == 37)
      }
      let expected = pending.values.filter(\.wake).map(\.end).min()
      #expect(queue.nextWake(clock: clock, counter: 0, preparingSleep: true)
        == (expected.map { TimerWakePlan.atBoot($0) } ?? .none))
      #expect(queue.count == pending.count)
    }
  }
}

@Test func coalescedBatchDrainIsBoundedAndOrdered() throws {
  let clock = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
  let origin = try #require(clock.read(counter: 0))
  try withTimers(.boot) { queue in
    _ = queue.arm(deadline: 20, at: origin, tolerance: .strict, cookie: 22)
    _ = queue.arm(deadline: 10, at: origin, tolerance: .strict, cookie: 11)
    let due = try #require(clock.read(counter: 20))
    var one = [UInt64(0)]
    #expect(one.withUnsafeMutableBufferPointer {
      queue.takeDueBatch(at: due, into: $0)
    } == 1)
    #expect(one == [11])
    #expect(queue.count == 1)
    var two = [UInt64(0), 0]
    #expect(two.withUnsafeMutableBufferPointer {
      queue.takeDueBatch(at: due, into: $0)
    } == 1)
    #expect(two[0] == 22)
    #expect(queue.count == 0)
  }
}

