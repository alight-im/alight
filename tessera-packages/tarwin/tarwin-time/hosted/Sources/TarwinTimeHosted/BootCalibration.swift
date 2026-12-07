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
  /// Firmware reports no frequency for the counter and the machine has no
  /// second reference to measure it against.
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
  /// The machine's second reference in the form the time package's
  /// calibration and clock-start compositions consume.
  var referenceTimerDescription: ReferenceTimerDescription? {
    referenceTimer.flatMap {
      ReferenceTimerDescription(frequency: $0.frequency, bits: UInt64($0.bits))
    }
  }

  /// Lets `ticks` of the counter pass on the calling CPU by spinning. On a
  /// machine with a manual counter nothing here moves it; such a machine's
  /// owner passes its own wait to the calibration.
  public func spinCounter(for ticks: UInt64) {
    let (end, overflow) = counter().addingReportingOverflow(ticks)
    guard !overflow else { return }
    while counter() < end { hostedSpinPause() }
  }

  /// The boot calibration of section 17.1 (`calibrateCounter`) on this
  /// machine's time hardware: the counter's frequency as firmware reports
  /// it, accepted only when the second reference agrees, where the machine
  /// has one; measured against that reference where firmware reports
  /// nothing. Called on the boot CPU before any clock is published.
  ///
  /// `wait` lets that many counter ticks pass; it is called a bounded
  /// number of times, each for less than a wrap of the reference.
  public func bootCounterFrequency(
    policy: HostedCalibrationPolicy = HostedCalibrationPolicy(),
    wait: (UInt64) -> Void
  ) -> Result<UInt64, HostedTimeFailure> {
    bootCounter(policy: policy, wait: wait).map(\.frequency)
  }

  /// `bootCounterFrequency` with what stands behind the frequency.
  public func bootCounter(
    policy: HostedCalibrationPolicy = HostedCalibrationPolicy(),
    wait: (UInt64) -> Void
  ) -> Result<CalibratedCounter, HostedTimeFailure> {
    guard currentCPU != nil else { return .failure(.notOnCPU) }
    let reported = advertisedCounterFrequency
    // The wait is counted in counter ticks: at the reported frequency, or,
    // for a machine that reports none, at the one the host gave it. A wait
    // is not evidence.
    let result = withoutActuallyEscaping(wait) { wait in
      var hardware = Hardware(
        machine: self, waitFrequency: reported ?? counterFrequency, wait: wait)
      return calibrateCounter(
        report: reported.map { .exact($0) } ?? .none,
        reference: referenceTimerDescription,
        policy: CalibrationPolicy(minimumNS: policy.minimumNS, tolerancePPM: policy.tolerancePPM),
        hardware: &hardware)
    }
    return result.mapError { failure in
      switch failure {
      case .noFrequency: .noReportedFrequency
      case .referenceUnreadable: .referenceUnreadable
      case .notCorroborated: .notCorroborated
      case .policy: .policy
      }
    }
  }
}

private struct Hardware: CalibrationHardware, ~Copyable {
  let machine: HostedMachine
  let waitFrequency: UInt64
  let wait: (UInt64) -> Void

  mutating func readCounter() -> UInt64? { machine.readCounter() }
  mutating func readReference() -> UInt64? { machine.readReferenceTimer() }
  mutating func wait(nanoseconds: UInt64) {
    if let ticks = deadlineTicks(nanoseconds, frequency: waitFrequency), ticks != 0 { wait(ticks) }
  }
}
