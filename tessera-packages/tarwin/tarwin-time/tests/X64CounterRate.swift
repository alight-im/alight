// The rate of the time-stamp counter for the x64 probes that run on a real
// local APIC (Tarwin section 17.1): what the machine reports, corroborated
// against the chipset's power-management timer. The probe's reset code
// supplies the three port and CPUID routines.
import TarwinTime

@_extern(c, "tarwin_x64_tsc_ticks")
private func ticks() -> UInt64
@_extern(c, "timer_probe_cpuid")
func cpuid(_ leaf: UInt32, _ subleaf: UInt32, _ register: UInt32) -> UInt32
@_extern(c, "timer_probe_pm_enable")
func enablePowerTimer()
@_extern(c, "timer_probe_pm")
private func powerTimer() -> UInt32

/// The frequency the machine itself reports for the TSC: the crystal ratio
/// of CPUID leaf 15H, or the hypervisor timing leaf (kHz). Nothing is
/// measured here; a machine that reports neither has no rate to corroborate.
func advertisedHz() -> UInt64? {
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
/// more often than its 4.6 s wrap.
struct PowerTimerClock {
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
func corroborate(_ hz: UInt64, _ reference: inout PowerTimerClock) -> BootCounterRate? {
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
