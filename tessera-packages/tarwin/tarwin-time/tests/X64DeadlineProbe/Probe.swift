import TarwinTime

@_extern(c, "tarwin_x64_tsc_ticks")
private func ticks() -> UInt64
@_extern(c, "timer_probe_apic")
private func enableDeadlineLVT() -> UInt64
@_extern(c, "timer_probe_wait")
private func waitForIRQ()
@_extern(c, "timer_probe_count")
private func delivered() -> UInt64
@_extern(c, "timer_probe_delivered")
private func deliveredTicks() -> UInt64
@_extern(c, "timer_probe_armed")
private func armedCompare() -> UInt64

@_cdecl("timer_probe")
public func test() -> UInt32 {
  // Section 5.1: x2APIC and an invariant TSC with TSC-deadline mode are
  // mandatory. Nothing is programmed on a CPU that lacks one of them.
  let features = cpuid(1, 0, 2)
  guard features & (1 << 21) != 0, features & (1 << 24) != 0 else { return 6 }
  #if !CORROBORATED_TSC
    guard cpuid(0x8000_0000, 0, 0) >= 0x8000_0007, cpuid(0x8000_0007, 0, 3) & (1 << 8) != 0
    else { return 7 }
  #endif
  guard let reported = advertisedHz() else { return 8 }
  #if WRONG_RATE
    let hz = reported * 2
  #else
    let hz = reported
  #endif
  enablePowerTimer()
  var reference = PowerTimerClock()
  guard let rate = corroborate(hz, &reference) else { return 9 }
  guard enableDeadlineLVT() == 1, armedCompare() == 0,
    let clock = SystemClocks(frequency: rate.frequency, counter: ticks()) else { return 1 }
  // Arm, cancel and replace: the original deadline must not interrupt, and
  // the disarm encoding is never accepted as a deadline.
  let ns: UInt64 = 8_000_000
  guard setX64TscDeadline(ns / 2, clock: clock), armedCompare() != 0,
    setX64TscDeadline(nil, clock: clock), armedCompare() == 0,
    !setX64TscCompare(0), armedCompare() == 0,
    setX64TscDeadline(ns, clock: clock), armedCompare() != 0 else { return 2 }
  waitForIRQ()
  guard delivered() == 1, let first = clock.read(counter: deliveredTicks()),
    first.monotonic >= ns, armedCompare() == 0 else { return 3 }
  guard checkSlice(frequency: rate.frequency, counter: ticks, set: setX64TscCompare,
    wait: waitForIRQ, stopped: { armedCompare() == 0 }), delivered() == 2 else { return 4 }
  guard checkCoalescedIRQ(clock: clock, frequency: rate.frequency, counter: ticks,
    set: setX64TscCompare, wait: waitForIRQ, stopped: { armedCompare() == 0 }),
    delivered() == 3 else { return 5 }
  // The rate held for the whole run, which is what the deadlines relied on.
  guard corroborate(rate.frequency, &reference) != nil else { return 10 }
  return 0
}
