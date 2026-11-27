import GuestPlatform
import GuestSuite
import TarwinTime

// Native evidence for Tarwin §17: the architectural counter as the guest
// machine exposes it, a time page published and read while that counter runs,
// timer coalescing by the end of the slack window, and delivery through the
// machine's own deadline timer rather than a simulated clock.

private let timeMillisecond: UInt64 = 1_000_000
private let timeSecond: UInt64 = 1_000_000_000

private func busyUntil(_ instant: UInt64) {
  while guestBootNanoseconds() < instant {}
}

private func measuredTimeBehavior(
  _ context: inout CaseContext, behavior: StaticString,
  _ body: (inout CaseContext) -> Bool
) {
  let outer = context.capture
  context.capture = Capture()
  let completed = body(&context)
  let failed = context.failed
  let raw = context.capture
  context.capture = outer
  context.capture.text("tarwin-time-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  let outcome: StaticString
  if completed {
    outcome = failed ? "completed-failed" : "completed-passed"
  } else {
    outcome = failed ? "failed-incomplete" : "incomplete"
  }
  context.capture.text("time-behavior")
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\ttarwin-time-health\n")
  context.capture.text(raw.bytes)
}

private func clockPageCase(_ context: inout CaseContext) -> Bool {
  guard guestLowPowerPrepare() else {
    context.fail("the machine has no architectural counter and deadline timer")
    return false
  }
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { page.deallocate() }
  guard let writer = TimePageWriter(freshPage: page),
    let reader = TimePageReader(page: UnsafeRawBufferPointer(page))
  else {
    context.fail("the time page refused a fresh aligned page")
    return false
  }

  guard var clocks = SystemClocks(frequency: timeSecond, counter: 0) else {
    context.fail("the machine counter could not be described")
    return false
  }
  guard context.expect(writer.publish(clocks), "the initial clock publication completed") else {
    return false
  }
  guard let first = reader.read(counter: { guestBootNanoseconds() }) else {
    context.fail("the time page gave no first reading")
    return false
  }
  let readAt = guestBootNanoseconds()
  context.expect(
    first.monotonic <= readAt && first.boot == first.monotonic,
    "Monotonic and Boot start together on the running counter")
  context.expect(first.utc == nil, "UTC is absent before the time service sets it")
  context.capture.note("first-monotonic-ns", first.monotonic)

  // Step UTC as the time service does at boot, publish first and read the
  // shared page afterwards. The reader sees a running wall clock, not a step
  // replayed from stale parameters.
  let utcZero: UInt64 = 1_800_000_000 &* timeSecond
  let stepCounter = guestBootNanoseconds()
  guard context.expect(clocks.stepUTC(to: utcZero, counter: stepCounter), "the boot UTC step was accepted"),
    context.expect(writer.publish(clocks), "the UTC step publication completed"),
    let stepped = reader.read(counter: { guestBootNanoseconds() }),
    let utc = stepped.utc
  else {
    context.fail("the published step gave no UTC reading")
    return false
  }
  context.expect(
    utc >= utcZero && utc &- utcZero < 100 &* timeMillisecond,
    "UTC runs from the stepped instant without a second step")
  context.expect(
    stepped.boot == stepped.monotonic && stepped.monotonic >= first.monotonic,
    "the UTC step did not move Monotonic or Boot")
  context.capture.note("utc-after-step-ns", utc &- utcZero)

  // A positive slew is published through the same page and never steps the
  // clock at the instant it is requested. QEMU timing is not exact enough to
  // measure the rate; the native evidence here is that the parameters a user
  // reader consumes are the ones just published on the running counter.
  let slewCounter = guestBootNanoseconds()
  guard context.expect(clocks.slewUTC(by: 2_000, counter: slewCounter), "a UTC slew was accepted"),
    context.expect(writer.publish(clocks), "the UTC slew publication completed"),
    let slewed = reader.read(counter: { guestBootNanoseconds() }),
    let slewedUTC = slewed.utc
  else {
    context.fail("the published slew gave no UTC reading")
    return false
  }
  context.expect(
    slewedUTC >= utc && slewedUTC &- utc < 100 &* timeMillisecond,
    "a slew keeps UTC continuous and running")
  context.capture.note("utc-slewed-delta-ns", slewedUTC &- utc)
  return true
}

private func timerDeliveryCase(_ context: inout CaseContext) -> Bool {
  guard guestLowPowerPrepare() else {
    context.fail("the machine has no architectural counter and deadline timer")
    return false
  }
  let storage = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 4)
  storage.initialize(repeating: TimerSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var timers = OneShotTimers(
    storage: storage, identity: 17, domain: .boot, wakesSystem: true)
  else {
    context.fail("the Boot timer queue refused its storage")
    return false
  }
  guard let clocks = SystemClocks(
    frequency: timeSecond, counter: 0)
  else {
    context.fail("the machine counter could not be described")
    return false
  }

  // Two Default-class timers whose windows overlap. The kernel programs one
  // wake at the first window's end, not one wake per timer and never one
  // before either deadline (§17.2.1). The deadlines are long enough that
  // emulator jitter cannot be mistaken for an early fire.
  let started = guestBootNanoseconds()
  let firstDeadline = started &+ 40 &* timeMillisecond
  let secondDeadline = started &+ 42 &* timeMillisecond
  guard let reading = clocks.read(counter: started) else {
    context.fail("the Boot clock gave no reading for arming")
    return false
  }
  guard let first = timers.arm(
    deadline: firstDeadline, at: reading, tolerance: .standard, cookie: 1, wakeSource: true),
    let second = timers.arm(
      deadline: secondDeadline, at: reading, tolerance: .standard, cookie: 2, wakeSource: true)
  else {
    context.fail("the coalesced timers did not arm")
    return false
  }
  let expectedWake = firstDeadline &+ 5 &* timeMillisecond
  let plan = timers.nextWake(clock: clocks, counter: guestBootNanoseconds(), preparingSleep: false)
  context.expect(plan == .atBoot(expectedWake), "the next wake is the first closing slack window")
  guard case .atBoot(let instant) = plan else { return false }

  // Until the first deadline the queue must deliver nothing. Then program
  // the architectural comparator once and wait for its interrupt.
  busyUntil(firstDeadline &- 2 &* timeMillisecond)
  if let early = clocks.read(counter: guestBootNanoseconds()) {
    context.expect(timers.takeExpiration(at: early) == nil, "no timer fires before its deadline")
  }
  guestWakeAlarmProgram(atBoot: instant)
  var woke: UInt64?
  let giveUp = guestBootNanoseconds() &+ 250 &* timeMillisecond
  while guestBootNanoseconds() < giveUp {
    guestIdleWait()
    if guestWakeInterruptTake() == .timer {
      woke = guestBootNanoseconds()
      break
    }
  }
  guestWakeAlarmCancel()
  guard let fired = woke else {
    context.fail("the architectural deadline timer did not interrupt")
    return false
  }
  context.expect(fired >= firstDeadline, "the comparator did not fire before the first deadline")
  context.expect(
    fired <= expectedWake &+ 100 &* timeMillisecond,
    "the comparator fired at the coalesced window within the emulator's execution bound")
  context.capture.note("timer-wake-late-ns", fired &- min(fired, expectedWake))

  // At the coalesced wake both deadlines have passed; one drain delivers the
  // two timers in deadline order. Their keys still cancel nothing afterwards:
  // a one-shot arming is consumed exactly once.
  guard let delivery = clocks.read(counter: fired) else {
    context.fail("the Boot clock gave no reading at the timer interrupt")
    return false
  }
  var cookies: [UInt64] = []
  while let expiry = timers.takeExpiration(at: delivery) { cookies.append(expiry.cookie) }
  context.expect(cookies == [1, 2], "both coalesced timers fired once in deadline order")
  context.expect(!timers.cancel(first) && !timers.cancel(second), "fired one-shot timers are gone")
  return true
}

func timeCases() -> [GuestCase] {
  [
    GuestCase("time.clock-page") { context in
      measuredTimeBehavior(&context, behavior: "clock-page", clockPageCase)
    },
    GuestCase("time.timer-deadlines") { context in
      measuredTimeBehavior(&context, behavior: "timer-deadlines", timerDeliveryCase)
    },
  ]
}
