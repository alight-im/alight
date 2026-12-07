/// What a machine says of its counter's frequency before anything is
/// measured (Tarwin.md section 17.1, "the firmware-reported frequency").
public enum CounterFrequencyReport: Equatable, Sendable {
  /// Nothing states the frequency.
  case none
  /// A frequency the counter is near and not held to: the processor's base
  /// frequency (CPUID leaf 16H), a frequency read from a power state.
  case nominal(UInt64)
  /// The counter's own frequency: `CNTFRQ_EL0`, the device tree's
  /// `timebase-frequency`, the crystal ratio of CPUID leaf 15H, a
  /// hypervisor's timing leaf.
  case exact(UInt64)
}

/// A second reference: a free-running count at a known frequency that wraps
/// at its width.
public struct ReferenceTimerDescription: Equatable, Sendable {
  public let frequency: UInt64
  public let bits: UInt64

  /// Nil for no frequency or a width outside 1...64.
  @_semantics("tarwin.context.any")
  public init?(frequency: UInt64, bits: UInt64) {
    guard frequency != 0, bits >= 1, bits <= 64 else { return nil }
    self.frequency = frequency
    self.bits = bits
  }

  /// The ACPI power-management timer: 3.579545 MHz, 32 bits wide when the
  /// fixed description table's flags have `TMR_VAL_EXT` (bit 8), else 24.
  @_semantics("tarwin.context.any")
  public static func acpiPowerTimer(fixedFlags: UInt32) -> Self {
    Self(unchecked: 3_579_545, bits: fixedFlags & (1 << 8) != 0 ? 32 : 24)
  }

  /// A high precision event timer from its capabilities register (offset
  /// 0): the main counter's period in femtoseconds in bits 63...32, which
  /// the specification bounds at 100 ns, and its width in bit 13. Nil for a
  /// period of zero or past the bound. The frequency is rounded to the
  /// nearest hertz, which is under a tenth of a part per million of any
  /// such timer.
  @_semantics("tarwin.context.any")
  public static func eventTimer(capabilities: UInt64) -> Self? {
    let period = capabilities >> 32
    guard period != 0, period <= 100_000_000 else { return nil }
    let femtosecondsPerSecond: UInt64 = 1_000_000_000_000_000
    return Self(
      unchecked: (femtosecondsPerSecond + period / 2) / period,
      bits: capabilities & (1 << 13) != 0 ? 64 : 32)
  }

  @_semantics("tarwin.context.any")
  private init(unchecked frequency: UInt64, bits: UInt64) {
    self.frequency = frequency
    self.bits = bits
  }
}

/// What a boot accepts as a calibration.
public struct CalibrationPolicy: Equatable, Sendable {
  /// The least time, on the second reference, one comparison covers.
  public var minimumNS: UInt64
  /// The longest a comparison is stretched to. A comparison whose reads
  /// took too long to show the tolerance (a reference whose every read
  /// traps to a hypervisor) is no evidence either way, and the next covers
  /// four times the time, up to this; a value under `minimumNS` stretches
  /// nothing. A comparison the reference contradicts is not stretched.
  public var maximumNS: UInt64
  /// How far the counter may be from the second reference, in parts per
  /// million of the time compared: the bound on a reported frequency's
  /// disagreement, and on a measured frequency's error. The default is the
  /// rate at which the time service may slew UTC (section 17.1).
  public var tolerancePPM: UInt64
  /// How far a measured frequency may be from a nominal report, in parts
  /// per million of the report.
  public var nominalTolerancePPM: UInt64
  /// How many comparisons are tried. An interrupt that falls inside one
  /// read of the reference widens what that comparison can show, and is no
  /// evidence for or against a frequency. A measurement needs two.
  public var windows: UInt64
  /// The most reads of the reference in one comparison of `minimumNS`, and
  /// in proportion for a stretched one; nil for twice the reads a wait
  /// that lasts what it is asked needs, and four. A port whose `wait`
  /// returns at once states the count: the time one comparison covers
  /// divided by the shortest time a read can take.
  public var maximumReads: UInt64?

  @_semantics("tarwin.context.any")
  public init(
    minimumNS: UInt64 = 50_000_000, tolerancePPM: UInt64 = 500,
    nominalTolerancePPM: UInt64 = 50_000, windows: UInt64 = 6, maximumReads: UInt64? = nil,
    maximumNS: UInt64 = 1_000_000_000
  ) {
    self.minimumNS = minimumNS
    self.maximumNS = maximumNS
    self.tolerancePPM = tolerancePPM
    self.nominalTolerancePPM = nominalTolerancePPM
    self.windows = windows
    self.maximumReads = maximumReads
  }
}

/// Why a counter was not accepted as a clock.
public enum CalibrationFailure: Error, Equatable, Sendable {
  /// Nothing states the counter's frequency and there is no second
  /// reference to measure it against.
  case noFrequency
  /// The counter or the second reference could not be read or followed.
  case referenceUnreadable
  /// The second reference contradicts the report, or no comparison within
  /// the policy's bound could be completed.
  case notCorroborated
  /// The policy asks for a comparison that proves nothing.
  case policy
}

/// A counter's frequency and what stands behind it.
public struct CalibratedCounter: Equatable, Sendable {
  public enum Evidence: Equatable, Sendable {
    /// The exact report alone: the machine has no second reference.
    case reported
    /// The exact report, which the second reference agrees with.
    case corroborated
    /// Measured against the second reference; the frequency is within this
    /// many hertz of the reference's own account.
    case measured(uncertaintyHz: UInt64)
  }
  public let frequency: UInt64
  public let evidence: Evidence

  @_semantics("tarwin.context.any")
  public init(frequency: UInt64, evidence: Evidence) {
    self.frequency = frequency
    self.evidence = evidence
  }
}

/// The time hardware a boot calibration reads, on the boot CPU with
/// interrupts as the port leaves them. Nothing here sleeps: the calibration
/// runs before there is a scheduler to sleep on.
public protocol CalibrationHardware: ~Copyable {
  /// The architectural counter; nil when it cannot be read here.
  @_semantics("tarwin.context.any")
  mutating func readCounter() -> UInt64?
  /// The second reference's count; nil when it cannot be read.
  @_semantics("tarwin.context.any")
  mutating func readReference() -> UInt64?
  /// Lets about this much time pass. It may return sooner, or at once: a
  /// wait is no evidence, only fewer reads.
  @_semantics("tarwin.context.any")
  mutating func wait(nanoseconds: UInt64)
}

/// A range of frequencies a comparison allows.
struct FrequencyBracket {
  var low, high: UInt64
}

/// One comparison: the counter and the reference read together at its two
/// ends, at least the policy's minimum apart on the reference.
struct CalibrationWindow {
  var first, last: CounterCrossStamp
  var resolutionNS: UInt64

  /// The frequencies under which the counter's ticks between the two reads
  /// of the reference fit the reference's time between them: the fewest
  /// ticks over the longest time to the most ticks over the shortest, with
  /// one count of the reference unresolved at each end. Nil when the reads
  /// leave no such range.
  @_semantics("tarwin.context.any")
  var bracket: FrequencyBracket? {
    let interval = last.referenceNS - first.referenceNS
    let (unresolved, overflow) = resolutionNS.multipliedReportingOverflow(by: 2)
    guard !overflow, interval > unresolved, interval <= .max - unresolved,
      last.before > first.after
    else { return nil }
    let low = counterDuration(last.before - first.after, frequency: interval + unresolved)
    let high = counterDuration(last.after - first.before, frequency: interval - unresolved)
    guard low.valid, high.valid, low.ns != 0, high.ns < .max else { return nil }
    return FrequencyBracket(low: low.ns, high: high.ns + 1)
  }
}

/// `value` × `ppm` / 10^6, rounded down, saturating.
@_semantics("tarwin.context.any")
func partsPerMillion(_ value: UInt64, _ ppm: UInt64) -> UInt64 {
  let million: UInt64 = 1_000_000
  let whole = (value / million).multipliedReportingOverflow(by: ppm)
  let part = (value % million).multipliedReportingOverflow(by: ppm)
  guard !whole.overflow, !part.overflow else { return .max }
  let sum = whole.partialValue.addingReportingOverflow(part.partialValue / million)
  return sum.overflow ? .max : sum.partialValue
}

/// The boot calibration of section 17.1, on the boot CPU before any clock is
/// published.
///
/// An exact report is the frequency, and is never corrected by a
/// measurement: with a second reference it is accepted only when the
/// reference agrees over the whole interval the counter may have covered,
/// and with none it is accepted as it is. A machine that states no exact
/// frequency is measured against its second reference: the frequency is the
/// middle of what two comparisons both allow, each of them narrower than the
/// tolerance, and within the nominal tolerance of a nominal report. A
/// machine with neither has no clock.
@_semantics("tarwin.context.any")
public func calibrateCounter<Hardware: CalibrationHardware & ~Copyable>(
  report: CounterFrequencyReport, reference: ReferenceTimerDescription?,
  policy: CalibrationPolicy = CalibrationPolicy(), hardware: inout Hardware
) -> Result<CalibratedCounter, CalibrationFailure> {
  var exact: UInt64? = nil
  var nominal: UInt64? = nil
  switch report {
  case .none: break
  case .nominal(let hz): if hz != 0 { nominal = hz }
  case .exact(let hz): if hz != 0 { exact = hz }
  }
  guard let reference else {
    guard let exact else { return .failure(.noFrequency) }
    return .success(CalibratedCounter(frequency: exact, evidence: .reported))
  }
  guard policy.minimumNS != 0, policy.tolerancePPM < 1_000_000, policy.windows != 0,
    policy.windows <= 1 << 10, policy.nominalTolerancePPM < 1_000_000
  else { return .failure(.policy) }

  // A quarter of a wrap between reads, so a read that comes late still
  // comes before the reference wraps.
  guard
    let unwrapped = ReferenceCounter(
      frequency: reference.frequency, bits: reference.bits, first: 0)
  else { return .failure(.referenceUnreadable) }
  let quarterWrap = (unwrapped.wrapNS ?? .max) / 4
  guard quarterWrap != 0 else { return .failure(.referenceUnreadable) }
  let longestNS = max(policy.minimumNS, policy.maximumNS)

  var agreed: FrequencyBracket? = nil
  var window: UInt64 = 0
  // What the next comparison covers.
  var nextNS = policy.minimumNS
  while window < policy.windows {
    window += 1
    let spanNS = nextNS
    let stepNS = min(spanNS, quarterWrap)
    let reads: UInt64
    if let stated = policy.maximumReads {
      let scaled = stated.multipliedReportingOverflow(by: spanNS / policy.minimumNS)
      reads = scaled.overflow ? .max : scaled.partialValue
    } else {
      let (twice, overflow) = (spanNS / stepNS).multipliedReportingOverflow(by: 2)
      guard !overflow, twice <= 1 << 20 else { return .failure(.policy) }
      reads = twice + 4
    }
    let stretchedNS = spanNS > longestNS / 4 ? longestNS : spanNS * 4
    // One comparison.
    guard let before = hardware.readCounter(), let count = hardware.readReference(),
      let after = hardware.readCounter(),
      var follower = ReferenceCounter(
        frequency: reference.frequency, bits: reference.bits, first: count),
      let first = CounterCrossStamp(before: before, referenceNS: 0, after: after)
    else { return .failure(.referenceUnreadable) }
    var last = first
    var remaining = reads
    while last.referenceNS < spanNS, remaining != 0 {
      remaining -= 1
      hardware.wait(nanoseconds: stepNS)
      guard let before = hardware.readCounter(), let count = hardware.readReference(),
        let after = hardware.readCounter(), let ns = follower.advance(to: count),
        let stamp = CounterCrossStamp(before: before, referenceNS: ns, after: after)
      else { return .failure(.referenceUnreadable) }
      last = stamp
    }
    // A counter far faster than waited for, or a reference that stands
    // still, ends the comparison by the bound and shows nothing.
    guard last.referenceNS >= spanNS else { continue }
    let compared = CalibrationWindow(first: first, last: last, resolutionNS: follower.resolutionNS)

    if let exact {
      // The reference resolves one count at each end; the rest of the
      // budget is the tolerance over the time compared.
      let budget = partsPerMillion(last.referenceNS, policy.tolerancePPM)
        .addingReportingOverflow(2 * follower.resolutionNS)
      guard !budget.overflow else { return .failure(.policy) }
      if BootCounterRate(
        advertisedHz: exact, first: first, last: last, minimumNS: spanNS,
        maximumErrorNS: budget.partialValue) != nil
      {
        return .success(CalibratedCounter(frequency: exact, evidence: .corroborated))
      }
      // Reads too slow to show the tolerance leave the report inside what
      // the comparison allows; a longer one can still decide.
      if let allowed = compared.bracket {
        let slack = partsPerMillion(exact, policy.tolerancePPM)
        if exact >= allowed.low - min(allowed.low, slack), exact - min(exact, slack) <= allowed.high {
          nextNS = stretchedNS
        }
      }
      continue
    }

    // Measuring: a comparison counts when it is narrower than the
    // tolerance, and two that count must allow a common frequency.
    guard let found = compared.bracket else { continue }
    guard found.high - found.low <= partsPerMillion(found.low, policy.tolerancePPM) else {
      nextNS = stretchedNS
      continue
    }
    guard let earlier = agreed else {
      agreed = found
      continue
    }
    let low = max(earlier.low, found.low), high = min(earlier.high, found.high)
    guard low <= high else {
      agreed = found
      continue
    }
    let frequency = low + (high - low) / 2
    if let nominal {
      let off = frequency > nominal ? frequency - nominal : nominal - frequency
      guard off <= partsPerMillion(nominal, policy.nominalTolerancePPM) else {
        return .failure(.notCorroborated)
      }
    }
    return .success(
      CalibratedCounter(
        frequency: frequency, evidence: .measured(uncertaintyHz: high - frequency)))
  }
  return .failure(.notCorroborated)
}

/// What an x64 processor states of its time-stamp counter's frequency, from
/// the CPUID registers a port read. A leaf the processor does not have is
/// passed as zeros.
///
/// - `ratio`: EAX, EBX and ECX of leaf 15H (denominator, numerator and the
///   crystal's hertz). The counter's frequency is exact where all three are
///   stated.
/// - `hypervisorKHz`: EAX of leaf 4000_0010H, the counter's frequency in
///   kilohertz, where a hypervisor is present and has the leaf.
/// - `baseMHz`: the low 16 bits of EAX of leaf 16H, the processor's base
///   frequency, which the counter is near and not held to.
@_semantics("tarwin.context.any")
public func x64CounterFrequencyReport(
  ratio: (denominator: UInt32, numerator: UInt32, crystalHz: UInt32),
  hypervisorKHz: UInt32, baseMHz: UInt32
) -> CounterFrequencyReport {
  if ratio.denominator != 0, ratio.numerator != 0, ratio.crystalHz != 0 {
    // 32 bits by 32 bits fits 64.
    return .exact(UInt64(ratio.crystalHz) * UInt64(ratio.numerator) / UInt64(ratio.denominator))
  }
  if hypervisorKHz != 0 { return .exact(UInt64(hypervisorKHz) * 1_000) }
  let base = UInt64(baseMHz & 0xffff)
  return base != 0 ? .nominal(base * 1_000_000) : .none
}

/// Read and decode the x64 CPUID frequency evidence on the current CPU.
/// This composition owns the leaf-presence rules the individual decoder
/// deliberately leaves to a port: leaves 1, 15H and 16H exist only when the
/// maximum basic leaf covers them, and hypervisor timing leaf 4000_0010H is
/// read only when CPUID leaf 1 reports a hypervisor and the hypervisor's own
/// maximum leaf covers it. Unsupported leaves are exactly the zero inputs of
/// the decoder rather than accidental reads of architecturally meaningless
/// CPUID state.
///
/// Execute with migration excluded if the frequency will be attributed to a
/// particular CPU. CPUID is a read-only architectural instruction, but its
/// results are per-CPU evidence; boot calibration and cross-CPU rendezvous
/// remain separate operations.
@_semantics("tarwin.context.any")
public func x64CounterFrequencyReport(cpuid: (UInt32) -> X64CpuidLeaf) -> CounterFrequencyReport {
  let maximumBasic = cpuid(0).eax
  var ratio = (denominator: UInt32(0), numerator: UInt32(0), crystalHz: UInt32(0))
  if maximumBasic >= 0x15 {
    let leaf = cpuid(0x15)
    ratio = (denominator: leaf.eax, numerator: leaf.ebx, crystalHz: leaf.ecx)
  }
  var hypervisorKHz = UInt32(0)
  if maximumBasic >= 1, cpuid(1).ecx & (1 << 31) != 0,
    cpuid(0x4000_0000).eax >= 0x4000_0010
  {
    hypervisorKHz = cpuid(0x4000_0010).eax
  }
  let baseMHz = maximumBasic >= 0x16 ? cpuid(0x16).eax : 0
  return x64CounterFrequencyReport(
    ratio: ratio, hypervisorKHz: hypervisorKHz, baseMHz: baseMHz)
}
