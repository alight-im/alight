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

/// The x64 boot-clock epoch together with the logical CPU on which CPUID,
/// calibration and the post-calibration origin sample were executed. The CPU
/// is part of the evidence because x64 clock start is a current-CPU
/// architectural operation; without carrying it, machine admission would have
/// to trust a separately stated boot-CPU number.
public struct DeepX64ClockStart {
  public let clock: DeepClockStart
  public let cpu: UInt64

  @_semantics("tarwin.context.any")
  public var frequency: UInt64 { clock.frequency }
  @_semantics("tarwin.context.any")
  public var evidence: CalibratedCounter.Evidence { clock.evidence }
  @_semantics("tarwin.context.any")
  public var reference: PlatformReferenceTimer? { clock.reference }
  @_semantics("tarwin.context.any")
  public var originCounter: UInt64 { clock.originCounter }
  @_semantics("tarwin.context.any")
  public var clocks: SystemClocks { clock.clocks }

  @_semantics("tarwin.context.any")
  public init(clock: DeepClockStart, cpu: UInt64) {
    self.clock = clock
    self.cpu = cpu
  }
}

/// Why the x64 boot clock epoch was not constructed.
public enum DeepX64ClockStartFailure: Error, Equatable, Sendable {
  /// The architecture could not establish which logical CPU was executing.
  case cpuUnavailable
  /// The operation was invoked for one CPU while executing on another.
  case wrongCPU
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

/// The complete x64 boot-clock start of section 17.1: decode the current
/// CPU's CPUID frequency evidence, corroborate or measure it against the
/// second reference that firmware's ACPI tables name, and only then take the
/// origin counter of the published clock epoch.
///
/// The ordering is part of the clock contract. Exact current-CPU evidence
/// is established before any CPUID, firmware or counter access and again
/// before the epoch sample; a foreign or unknown first CPU therefore leaves
/// all three untouched, and a migration detected after calibration leaves the
/// epoch unsampled. CPUID evidence is never
/// decoded by a caller and passed onward as an unproven report, calibration
/// time is not included in Monotonic or Boot because the epoch is sampled
/// after calibration, and a malformed ACPI root remains a boot refusal even
/// when exact CPUID evidence exists. Run with migration excluded until the
/// returned epoch has been attributed to the machine's admission table;
/// synchronization of every other CPU remains the separate rendezvous proof.
@_semantics("tarwin.context.any")
public func deepX64ClockStart<Memory: FirmwareTableMemory & ~Copyable, Bus: PlatformTimerBus>(
  cpu: UInt64,
  currentCPU: () -> UInt64?,
  cpuid: (UInt32) -> X64CpuidLeaf,
  acpiRootPointer: UInt64,
  memory: inout Memory,
  policy: CalibrationPolicy = CalibrationPolicy(),
  bus: inout Bus
) -> Result<DeepX64ClockStart, DeepX64ClockStartFailure> {
  guard let runningCPU = currentCPU() else { return .failure(.cpuUnavailable) }
  guard runningCPU == cpu else { return .failure(.wrongCPU) }
  switch calibrateX64Counter(
    cpuid: cpuid, acpiRootPointer: acpiRootPointer, memory: &memory,
    policy: policy, bus: &bus)
  {
  case .failure(let failure): return .failure(.calibration(failure))
  case .success(let platform):
    guard let epochCPU = currentCPU() else { return .failure(.cpuUnavailable) }
    guard epochCPU == cpu else { return .failure(.wrongCPU) }
    guard let counter = bus.readCounter() else { return .failure(.counterUnreadable) }
    guard let clock = DeepClockStart(
      calibration: platform.counter, reference: platform.reference, originCounter: counter)
    else { return .failure(.clockInvalid) }
    return .success(DeepX64ClockStart(clock: clock, cpu: cpu))
  }
}

/// A calibrated architectural clocksource whose second reference is a
/// platform-supplied description rather than one of x64's ACPI-named timers.
/// `reference` is returned only because the calibration succeeded with that
/// description as its evidence input; it is never a caller-asserted label for
/// an unmeasured timer.
public struct DeepPlatformClockStart {
  public let frequency: UInt64
  public let evidence: CalibratedCounter.Evidence
  public let reference: ReferenceTimerDescription?
  public let originCounter: UInt64
  public let clocks: SystemClocks

  @_semantics("tarwin.context.any")
  public init?(
    calibration: CalibratedCounter, reference: ReferenceTimerDescription?, originCounter: UInt64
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

/// The aarch64 kernel clock epoch and the proof that the virtual counter
/// exposed to lower exception levels is the same clock. Keeping the proof in
/// the start evidence prevents a composition from calibrating one counter
/// view and publishing the other as though their equality were architectural
/// folklore.
public struct DeepAarch64ClockStart {
  public let clock: DeepPlatformClockStart
  public let virtualCounter: ArmVirtualCounterProof

  @_semantics("tarwin.context.any")
  public var frequency: UInt64 { clock.frequency }
  @_semantics("tarwin.context.any")
  public var evidence: CalibratedCounter.Evidence { clock.evidence }
  @_semantics("tarwin.context.any")
  public var reference: ReferenceTimerDescription? { clock.reference }
  @_semantics("tarwin.context.any")
  public var originCounter: UInt64 { clock.originCounter }
  @_semantics("tarwin.context.any")
  public var clocks: SystemClocks { clock.clocks }

  @_semantics("tarwin.context.any")
  public init(clock: DeepPlatformClockStart, virtualCounter: ArmVirtualCounterProof) {
    self.clock = clock
    self.virtualCounter = virtualCounter
  }
}

/// Why the aarch64 boot clock epoch was not constructed.
public enum DeepAarch64ClockStartFailure: Error, Equatable, Sendable {
  case frequencyUnavailable
  case virtualCounter(ArmVirtualCounterProofFailure)
  case calibration(CalibrationFailure)
  /// The architecture could not establish which logical CPU was executing
  /// when the post-calibration epoch was about to be sampled.
  case cpuUnavailable
  /// Calibration completed for one CPU while the epoch sample was about to
  /// run on another. The original proof remains valid for its own CPU, but
  /// it is not evidence for this clock start.
  case wrongCPU
  case counterUnreadable
  case clockInvalid
}

/// The complete aarch64 boot-clock start of section 17.1: read CNTFRQ_EL0,
/// establish exact zero-offset evidence on the boot CPU, corroborate the
/// counter against the platform reference when one exists and only then take
/// the origin counter of the published clock epoch.
///
/// `hardware` is the boot CPU's calibration port. It is not invoked before
/// the virtual-counter proof exists, so it may implement `readCounter` with
/// CNTVCT_EL0 without relying on an unproven offset. Equally it may read
/// CNTPCT_EL0 for Tarwin's EL2 physical-timer composition: the returned proof
/// is the evidence that a process's virtual counter names that same clock.
/// The composition validates current-CPU placement again after calibration
/// and before the epoch sample: a migration detected there leaves the epoch
/// unread, because the proof and calibration evidence belong to the original
/// CPU rather than to the CPU that happened to resume the boot thread. Every
/// calibration refusal leaves the epoch unread and unconstructed; a
/// successful start's `originCounter` is the first counter sample after the
/// calibration evidence is complete. Run with migration excluded until the
/// returned epoch has been attributed to the machine's admission table.
@_semantics("tarwin.context.any")
public func deepAarch64ClockStart<Hardware: CalibrationHardware & ~Copyable>(
  cpu: UInt64,
  currentCPU: () -> UInt64?,
  readFrequency: () -> UInt64?,
  readOffset: () -> UInt64?,
  writeZeroOffset: () -> Bool,
  reference: ReferenceTimerDescription?,
  policy: CalibrationPolicy = CalibrationPolicy(),
  hardware: inout Hardware
) -> Result<DeepAarch64ClockStart, DeepAarch64ClockStartFailure> {
  switch calibrateAarch64Counter(
    cpu: cpu, currentCPU: currentCPU, readFrequency: readFrequency,
    readOffset: readOffset, writeZeroOffset: writeZeroOffset,
    reference: reference, policy: policy, hardware: &hardware)
  {
  case .failure(.frequencyUnavailable): return .failure(.frequencyUnavailable)
  case .failure(.virtualCounter(let failure)): return .failure(.virtualCounter(failure))
  case .failure(.calibration(let failure)): return .failure(.calibration(failure))
  case .success(let calibration):
    guard let epochCPU = currentCPU() else { return .failure(.cpuUnavailable) }
    guard epochCPU == cpu else { return .failure(.wrongCPU) }
    guard let counter = hardware.readCounter() else { return .failure(.counterUnreadable) }
    guard let clock = DeepPlatformClockStart(
      calibration: calibration.counter, reference: reference, originCounter: counter)
    else { return .failure(.clockInvalid) }
    return .success(DeepAarch64ClockStart(
      clock: clock, virtualCounter: calibration.virtualCounter))
  }
}

/// The rv64 kernel clock epoch together with the logical CPU/hart on which
/// current-CPU validation and the post-calibration origin sample ran. The
/// identity is part of the evidence rather than a label asserted later by
/// boot code: machine admission must not pair a clock epoch measured through
/// one hart with epoch-definition membership for another.
public struct DeepRv64ClockStart {
  public let clock: DeepPlatformClockStart
  public let cpu: UInt64

  @_semantics("tarwin.context.any")
  public var frequency: UInt64 { clock.frequency }
  @_semantics("tarwin.context.any")
  public var evidence: CalibratedCounter.Evidence { clock.evidence }
  @_semantics("tarwin.context.any")
  public var reference: ReferenceTimerDescription? { clock.reference }
  @_semantics("tarwin.context.any")
  public var originCounter: UInt64 { clock.originCounter }
  @_semantics("tarwin.context.any")
  public var clocks: SystemClocks { clock.clocks }

  @_semantics("tarwin.context.any")
  public init(clock: DeepPlatformClockStart, cpu: UInt64) {
    self.clock = clock
    self.cpu = cpu
  }
}

/// Why the rv64 boot clock epoch was not constructed.
public enum DeepRv64ClockStartFailure: Error, Equatable, Sendable {
  /// The architecture could not establish which logical CPU/hart was executing.
  case cpuUnavailable
  /// The operation was invoked for one CPU/hart while executing on another.
  case wrongCPU
  /// The nonzero flattened device tree could not be trusted as frequency evidence.
  case deviceTree(Rv64DeviceTreeFrequencyFailure)
  /// The device-tree report and optional second reference did not calibrate.
  case calibration(CalibrationFailure)
  /// Calibration succeeded but the post-calibration architectural counter read failed.
  case counterUnreadable
  /// The calibrated frequency/origin pair could not form a clock domain.
  case clockInvalid
}

/// The complete rv64 boot-clock start of section 17.1: parse firmware's
/// `/cpus/timebase-frequency` evidence, corroborate or measure the counter
/// against the platform reference when one exists and only then take the
/// origin counter of the published clock epoch.
///
/// A zero device-tree address means this firmware interface is absent and is
/// measurement input only; a nonzero malformed tree is a boot refusal rather
/// than silent absence. Exact current-CPU evidence is established before
/// firmware or counter access and again after calibration, before the epoch
/// sample. Unknown or foreign initial placement therefore leaves the tree,
/// reference hardware and counter untouched, while a migration detected after
/// calibration leaves the epoch unsampled. The origin sample is never taken
/// before calibration, so time spent parsing firmware or measuring the
/// counter is not part of Monotonic or Boot. The Sstc comparator proof and
/// cross-CPU epoch admission remain separate architecture evidence consumed
/// by the timer-lane and machine-admission compositions. Run with migration
/// excluded until the returned epoch has been attributed to the machine's
/// admission table; `currentCPU` is the architecture's placement evidence,
/// not merely a diagnostic label.
@_semantics("tarwin.context.any")
public func deepRv64ClockStart<Memory: FirmwareTableMemory & ~Copyable, Hardware: CalibrationHardware & ~Copyable>(
  cpu: UInt64,
  currentCPU: () -> UInt64?,
  deviceTree: UInt64,
  memory: inout Memory,
  reference: ReferenceTimerDescription?,
  policy: CalibrationPolicy = CalibrationPolicy(),
  hardware: inout Hardware
) -> Result<DeepRv64ClockStart, DeepRv64ClockStartFailure> {
  guard let runningCPU = currentCPU() else { return .failure(.cpuUnavailable) }
  guard runningCPU == cpu else { return .failure(.wrongCPU) }
  switch calibrateRv64Counter(
    deviceTree: deviceTree, memory: &memory, reference: reference,
    policy: policy, hardware: &hardware)
  {
  case .failure(.deviceTree(let failure)): return .failure(.deviceTree(failure))
  case .failure(.calibration(let failure)): return .failure(.calibration(failure))
  case .success(let calibration):
    guard let epochCPU = currentCPU() else { return .failure(.cpuUnavailable) }
    guard epochCPU == cpu else { return .failure(.wrongCPU) }
    guard let counter = hardware.readCounter() else { return .failure(.counterUnreadable) }
    guard let clock = DeepPlatformClockStart(
      calibration: calibration, reference: reference, originCounter: counter)
    else { return .failure(.clockInvalid) }
    return .success(DeepRv64ClockStart(clock: clock, cpu: cpu))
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
