import TarwinArchHostedMachine
import TarwinTime

/// What a boot accepts as corroboration of the counter's frequency.
public struct HostedCalibrationPolicy: Sendable {
  /// The least time, on the second reference, the comparison covers.
  public var minimumNS: UInt64
  /// How far the counter at the reported frequency may be from the second
  /// reference, in parts per million of the time compared. The default is
  /// the rate at which the time service may slew UTC (section 17.1): a
  /// counter further off than that is one the service could not hold to
  /// real time.
  public var tolerancePPM: UInt64

  public init(minimumNS: UInt64 = 50_000_000, tolerancePPM: UInt64 = 500) {
    self.minimumNS = minimumNS
    self.tolerancePPM = tolerancePPM
  }
}

/// Why a machine's counter was not accepted as a clock.
public enum HostedTimeFailure: Error, Equatable, Sendable {
  /// The caller executes for no CPU of the machine.
  case notOnCPU
  /// Firmware reports no frequency for the counter.
  case noReportedFrequency
  /// The second reference could not be read, or cannot be followed.
  case referenceUnreadable
  /// The counter at the reported frequency disagrees with the second
  /// reference, or the comparison could not be completed.
  case notCorroborated
  /// The policy asks for a comparison that proves nothing.
  case policy
  /// The time page could not be made or published.
  case timePage
}

extension HostedMachine {
  /// Lets `ticks` of the counter pass on the calling CPU by spinning. On a
  /// machine with a manual counter nothing here moves it; such a machine's
  /// owner passes its own wait to the calibration.
  public func spinCounter(for ticks: UInt64) {
    let (end, overflow) = counter().addingReportingOverflow(ticks)
    guard !overflow else { return }
    while counter() < end { hostedSpinPause() }
  }

  /// The boot calibration of section 17.1: the counter's frequency as
  /// firmware reports it, accepted only when the second reference agrees
  /// over the whole interval the counter may have covered, where the
  /// machine has a second reference. The frequency is never derived from
  /// the measurement. Called on the boot CPU before any clock is published.
  ///
  /// `wait` lets that many counter ticks pass; it is called a bounded
  /// number of times, each for less than a wrap of the reference.
  public func bootCounterFrequency(
    policy: HostedCalibrationPolicy = HostedCalibrationPolicy(),
    wait: (UInt64) -> Void
  ) -> Result<UInt64, HostedTimeFailure> {
    guard currentCPU != nil else { return .failure(.notOnCPU) }
    guard let reported = advertisedCounterFrequency else { return .failure(.noReportedFrequency) }
    guard let timer = referenceTimer else { return .success(reported) }
    guard policy.minimumNS != 0, policy.tolerancePPM < 1_000_000 else { return .failure(.policy) }

    func read() -> (before: UInt64, count: UInt64, after: UInt64)? {
      guard let before = readCounter(), let count = readReferenceTimer(), let after = readCounter()
      else { return nil }
      return (before, count, after)
    }
    guard let start = read(),
      var reference = ReferenceCounter(
        frequency: timer.frequency, bits: UInt64(timer.bits), first: start.count),
      let first = CounterCrossStamp(before: start.before, referenceNS: 0, after: start.after)
    else { return .failure(.referenceUnreadable) }

    // A quarter of a wrap between reads, so a read that comes late still
    // comes before the reference wraps; the step is counted in counter
    // ticks at the reported frequency, which is all a boot has.
    let quarterWrap = (reference.wrapNS ?? .max) / 4
    let stepNS = min(policy.minimumNS, quarterWrap)
    guard stepNS != 0, let step = deadlineTicks(stepNS, frequency: reported), step != 0 else {
      return .failure(.referenceUnreadable)
    }
    // Twice the reads an honest counter needs, and a few: a counter far
    // faster than reported ends the loop by the bound, not by the reference.
    let (reads, overflow) = (policy.minimumNS / stepNS).multipliedReportingOverflow(by: 2)
    guard !overflow, reads <= 1 << 20 else { return .failure(.policy) }
    var last = first
    var remaining = reads + 4
    while last.referenceNS < policy.minimumNS {
      guard remaining != 0 else { return .failure(.notCorroborated) }
      remaining -= 1
      wait(step)
      guard let next = read(), let ns = reference.advance(to: next.count),
        let stamp = CounterCrossStamp(before: next.before, referenceNS: ns, after: next.after)
      else { return .failure(.referenceUnreadable) }
      last = stamp
    }
    // The reference resolves one count at each end; the rest of the budget
    // is the tolerance over the time compared.
    let (scaled, scaledOverflow) = last.referenceNS.multipliedReportingOverflow(by: policy.tolerancePPM)
    guard !scaledOverflow else { return .failure(.policy) }
    let budget = scaled / 1_000_000 + 2 * reference.resolutionNS
    guard
      let rate = BootCounterRate(
        advertisedHz: reported, first: first, last: last, minimumNS: policy.minimumNS,
        maximumErrorNS: budget)
    else { return .failure(.notCorroborated) }
    return .success(rate.frequency)
  }
}
