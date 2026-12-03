import TarwinTime

@_extern(c, "tarwin_x64_tsc_ticks")
private func ticks() -> UInt64
@_extern(c, "timer_probe_cpuid")
private func cpuid(_ leaf: UInt32, _ subleaf: UInt32, _ register: UInt32) -> UInt32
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
@_extern(c, "timer_probe_pm_enable")
private func enablePowerTimer()
@_extern(c, "timer_probe_pm")
private func powerTimer() -> UInt32

/// The frequency the machine itself reports for the TSC: the crystal ratio
/// of CPUID leaf 15H, or the hypervisor timing leaf (kHz). Nothing is
/// measured here; a machine that reports neither has no rate to corroborate.
private func advertisedHz() -> UInt64? {
  if cpuid(0, 0, 0) >= 0x15 {
    let denominator = UInt64(cpuid(0x15, 0, 0)), numerator = UInt64(cpuid(0x15, 0, 1))
    let crystal = UInt64(cpuid(0x15, 0, 2))
    if denominator != 0, numerator != 0, crystal != 0 { return crystal * numerator / denominator }
  }
  guard cpuid(1, 0, 2) & (1 << 31) != 0, cpuid(0x4000_0000, 0, 0) >= 0x4000_0010 else { return nil }
  let khz = UInt64(cpuid(0x4000_0010, 0, 0))
  return khz == 0 ? nil : khz * 1000
}

/// The power-management timer extended past its 24 bits. It must be sampled
/// more often than its 4.6 s wrap; every wait below is far shorter.
private struct PowerTimerClock {
  var last: UInt32
  var total: UInt64 = 0
  init() { last = powerTimer() }
  mutating func stamp() -> CounterCrossStamp? {
    let before = ticks()
    let now = powerTimer()
    let after = ticks()
    total += UInt64((now &- last) & 0xff_ffff)
    last = now
    let ns = counterDuration(total, frequency: 3_579_545)
    return ns.valid ? CounterCrossStamp(before: before, referenceNS: ns.ns, after: after) : nil
  }
}

/// Section 17.1's second reference. The window and its error bound absorb the
/// reference's 279 ns resolution and the cost of a trapped port read, and
/// still reject a rate that is off by more than one percent. A bounded number
/// of windows is tried, because a cross-stamp split by host preemption proves
/// nothing either way.
private func corroborate(_ hz: UInt64, _ reference: inout PowerTimerClock) -> BootCounterRate? {
  for _ in 0..<8 {
    guard let first = reference.stamp() else { return nil }
    var last = first
    while last.referenceNS - first.referenceNS < 50_000_000 {
      guard let next = reference.stamp() else { return nil }
      last = next
    }
    if let rate = BootCounterRate(advertisedHz: hz, first: first, last: last,
      minimumNS: 50_000_000, maximumErrorNS: 500_000) { return rate }
  }
  return nil
}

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
