import TarwinTime

/// A calibrated architectural clocksource ready to become the kernel's
/// Monotonic/Boot clock. `originCounter` is read after calibration, so the
/// published epoch never includes time spent measuring the source.
public struct DeepClockStart {
  public let frequency: UInt64
  public let evidence: CalibratedCounter.Evidence
  public let reference: PlatformReferenceTimer?
  public let originCounter: UInt64
  public let clocks: SystemClocks

  @_semantics("tarwin.context.any")
  public init?(
    calibration: CalibratedCounter, reference: PlatformReferenceTimer?, originCounter: UInt64
  ) {
    guard let clocks = SystemClocks(frequency: calibration.frequency, counter: originCounter)
    else { return nil }
    frequency = calibration.frequency
    evidence = calibration.evidence
    self.reference = reference
    self.originCounter = originCounter
    self.clocks = clocks
  }
}

/// Why a boot clocksource did not become the kernel clock.
public enum DeepClockStartFailure: Error, Equatable, Sendable {
  case calibration(CalibrationFailure)
  case counterUnreadable
  case clockInvalid
}

@_semantics("tarwin.context.any")
private func deepClockStart(
  _ calibration: CalibratedCounter, reference: PlatformReferenceTimer?, counter: UInt64?
) -> Result<DeepClockStart, DeepClockStartFailure> {
  guard let counter else { return .failure(.counterUnreadable) }
  guard let start = DeepClockStart(
    calibration: calibration, reference: reference, originCounter: counter)
  else { return .failure(.clockInvalid) }
  return .success(start)
}

/// Calibrate the architectural counter directly through `hardware` and take
/// the clock epoch after the measurement. This is the device-tree and
/// firmware-flat path; ACPI compositions use the overload below so firmware's
/// tables choose the second reference.
@_semantics("tarwin.context.any")
public func deepClockStart<Hardware: CalibrationHardware & ~Copyable>(
  report: CounterFrequencyReport, reference: ReferenceTimerDescription?,
  policy: CalibrationPolicy = CalibrationPolicy(), hardware: inout Hardware
) -> Result<DeepClockStart, DeepClockStartFailure> {
  switch calibrateCounter(report: report, reference: reference, policy: policy, hardware: &hardware) {
  case .failure(let failure): return .failure(.calibration(failure))
  case .success(let calibration):
    return deepClockStart(calibration, reference: nil, counter: hardware.readCounter())
  }
}

/// Calibrate through the reference timers firmware's ACPI tables name, then
/// take the clock epoch on the same boot CPU. A malformed or unreadable ACPI
/// root is never treated as absence of a reference: `calibrateCounter` of
/// `tarwin-time` already fails closed in that case.
@_semantics("tarwin.context.any")
public func deepClockStart<Memory: FirmwareTableMemory & ~Copyable, Bus: PlatformTimerBus>(
  report: CounterFrequencyReport, acpiRootPointer: UInt64, memory: inout Memory,
  policy: CalibrationPolicy = CalibrationPolicy(), bus: inout Bus
) -> Result<DeepClockStart, DeepClockStartFailure> {
  switch calibrateCounter(
    report: report, acpiRootPointer: acpiRootPointer, memory: &memory, policy: policy, bus: &bus)
  {
  case .failure(let failure): return .failure(.calibration(failure))
  case .success(let platform):
    return deepClockStart(platform.counter, reference: platform.reference, counter: bus.readCounter())
  }
}

/// The rendezvous distances for admitting another CPU to the one counter
/// epoch. The peer must answer inside one centisecond of the counter and the
/// two samples must be at least one millisecond apart. These are evidence
/// windows, not timing guarantees: a machine that cannot answer inside them
/// is not admitted to the clock.
public struct DeepCounterSynchronization: Equatable, Sendable {
  public let minimumTicks: UInt64
  public let maximumSpan: UInt64

  @_semantics("tarwin.context.any")
  public init?(frequency: UInt64) {
    guard frequency != 0 else { return nil }
    minimumTicks = max(frequency / 1_000, 1)
    maximumSpan = max(frequency / 100, 1)
  }

  /// Run both rendezvous rounds of `CounterExchange` with this policy.
  /// Round ownership remains the composing kernel's: `firstRound` and
  /// `firstRound + 1` must not be in use by another check.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func check(
    exchange: borrowing CounterExchange, firstRound: UInt64,
    counter: () -> UInt64, waiting: () -> Bool
  ) -> CounterEpochVerdict {
    exchange.check(
      firstRound: firstRound, minimumTicks: minimumTicks, maximumSpan: maximumSpan,
      counter: counter, waiting: waiting)
  }
}
