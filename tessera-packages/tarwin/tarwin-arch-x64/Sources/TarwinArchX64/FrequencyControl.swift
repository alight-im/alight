/// CPU-local x64 frequency-control machine operations (Tarwin §26.4 and
/// §26.5). The power package owns ACPI `_PSS`/`_CPC` decoding, cluster policy,
/// scheduler serialization and the decision of which certified control point
/// to request. This file owns only the architecture facts those operations
/// need once they reach a CPU: which model-specific registers exist, how
/// firmware-described bitfields are merged without disturbing neighboring
/// control state, how Intel HWP's fixed request word is encoded, whether the
/// initial SpeedStep control transition is locked off, and how APERF/MPERF
/// frequency evidence is widened without floating point or allocation.
///
/// Every mutating operation is validate-then-write. CPUID or firmware evidence
/// that does not admit a register is a pre-access refusal. Where separate
/// maximum and desired registers must both change, the maximum is written first
/// so the machine is never asked to exceed a ceiling that is about to fall;
/// publication failure is reported distinctly because the machine may then be
/// partially transitioned. Readback compares only the fields the operation
/// owns: unrelated performance-control bits may be mutable hardware state and
/// are not Tarwin's ownership evidence.

/// The registers this file reads and writes. The live conformance is a
/// CPU-local MSR accessor owned by kernel composition; it is never exposed to
/// a process and never used for a remote CPU. Remote frequency application is
/// a scheduler/power composition round on the target CPU.
public protocol X64FrequencyControlRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
}

/// Architectural model-specific registers used by x64 frequency control and
/// measurement. Presence is CPU evidence, not implied by the numeric encoding.
public enum X64FrequencyControlMSR {
  /// IA32_PERF_STATUS. Firmware must never name this as a request register.
  public static let intelPerformanceStatus: UInt32 = 0x198
  /// IA32_PERF_CTL, the legacy Intel performance-control request register.
  public static let intelPerformanceControl: UInt32 = 0x199
  /// IA32_MISC_ENABLE, containing the SpeedStep enable and lock bits.
  public static let intelMiscEnable: UInt32 = 0x1a0
  /// IA32_MPERF, the maximum-frequency reference counter.
  public static let maximumFrequencyCounter: UInt32 = 0xe7
  /// IA32_APERF, the actual-performance counter.
  public static let actualFrequencyCounter: UInt32 = 0xe8
  /// IA32_HWP_CAPABILITIES.
  public static let hardwarePerformanceCapabilities: UInt32 = 0x771
  /// IA32_HWP_REQUEST, the per-logical-processor hardware-controlled
  /// performance request register.
  public static let hardwarePerformanceRequest: UInt32 = 0x774
  /// IA32_HWP_STATUS.
  public static let hardwarePerformanceStatus: UInt32 = 0x777
  /// AMD P-state control.
  public static let amdPStateControl: UInt32 = 0xc001_0062
  /// AMD P-state status.
  public static let amdPStateStatus: UInt32 = 0xc001_0063
  /// AMD collaborative performance request.
  public static let amdCollaborativePerformanceRequest: UInt32 = 0xc001_02b3
}

/// One x64 CPU's frequency-control CPUID evidence. Inputs are the CPU's own
/// leaves, with zero for leaves below its reported maximum. AMD-family leaves
/// are interpreted only for `.amd`; Intel leaves only for `.intel`. This is
/// discovery evidence for the machine registers themselves, not firmware's
/// ACPI control-point description.
public struct X64FrequencyControlFeatures: Equatable, Sendable {
  /// IA32_PERF_CTL exists and accepts `_PSS`-style control values.
  public let speedStep: Bool
  /// IA32_HWP_REQUEST exists on this logical processor.
  public let hardwarePerformanceStates: Bool
  /// APERF/MPERF frequency-ratio feedback exists. At present this bit is
  /// discovered from Intel's architectural power leaf; AMD effective-frequency
  /// evidence is a separate architectural interface and is not inferred here.
  public let frequencyFeedbackCounters: Bool
  /// The AMD P-state control register exists.
  public let amdPStateControl: Bool
  /// The AMD collaborative performance request register exists.
  public let amdCollaborativePerformance: Bool

  @_semantics("tarwin.context.any")
  public init(
    speedStep: Bool,
    hardwarePerformanceStates: Bool,
    frequencyFeedbackCounters: Bool,
    amdPStateControl: Bool,
    amdCollaborativePerformance: Bool
  ) {
    self.speedStep = speedStep
    self.hardwarePerformanceStates = hardwarePerformanceStates
    self.frequencyFeedbackCounters = frequencyFeedbackCounters
    self.amdPStateControl = amdPStateControl
    self.amdCollaborativePerformance = amdCollaborativePerformance
  }

  /// Decode this CPU's vendor-specific CPUID evidence. `powerEDX` is
  /// CPUID.8000_0007:EDX and `extendedEBX` CPUID.8000_0008:EBX on AMD-family
  /// processors; both are ignored on Intel.
  @_semantics("tarwin.context.any")
  public init(
    vendor: X64MachineCheckVendor,
    leaf1ECX: UInt32,
    leaf6EAX: UInt32,
    leaf6ECX: UInt32,
    powerEDX: UInt32,
    extendedEBX: UInt32
  ) {
    switch vendor {
    case .intel:
      self.init(
        speedStep: leaf1ECX & (1 << 7) != 0,
        hardwarePerformanceStates: leaf6EAX & (1 << 7) != 0,
        frequencyFeedbackCounters: leaf6ECX & 1 != 0,
        amdPStateControl: false,
        amdCollaborativePerformance: false)
    case .amd:
      self.init(
        speedStep: false,
        hardwarePerformanceStates: false,
        frequencyFeedbackCounters: false,
        amdPStateControl: powerEDX & (1 << 7) != 0,
        amdCollaborativePerformance: extendedEBX & (1 << 27) != 0)
    }
  }

  /// Intersect two CPUs for a machine-wide decision. A control mechanism is
  /// machine-wide only when every input CPU enumerates it; heterogeneous
  /// machines may still use per-CPU evidence where composition keeps the
  /// mechanisms separate.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self {
    Self(
      speedStep: speedStep && other.speedStep,
      hardwarePerformanceStates: hardwarePerformanceStates && other.hardwarePerformanceStates,
      frequencyFeedbackCounters: frequencyFeedbackCounters && other.frequencyFeedbackCounters,
      amdPStateControl: amdPStateControl && other.amdPStateControl,
      amdCollaborativePerformance: amdCollaborativePerformance && other.amdCollaborativePerformance)
  }

  /// Whether any request mechanism exists. CPU frequency measurement remains
  /// independent evidence because a CPU can expose feedback counters without
  /// exposing a writable control register.
  @_semantics("tarwin.context.any")
  public var hasRequestMechanism: Bool {
    speedStep || hardwarePerformanceStates || amdPStateControl || amdCollaborativePerformance
  }
}

/// The x64 frequency-control registers whose numeric addresses are admitted
/// as writable request registers. Status and measurement registers are
/// deliberately absent: treating them as control destinations would turn a
/// malformed firmware table into a machine fault or false evidence.
public enum X64FrequencyControlRegister: UInt8, Equatable, Sendable {
  case intelPerformanceControl = 0
  case intelHardwarePerformanceRequest = 1
  case amdPStateControl = 2
  case amdCollaborativePerformanceRequest = 3

  @_semantics("tarwin.context.any")
  public var msr: UInt32 {
    switch self {
    case .intelPerformanceControl: return X64FrequencyControlMSR.intelPerformanceControl
    case .intelHardwarePerformanceRequest:
      return X64FrequencyControlMSR.hardwarePerformanceRequest
    case .amdPStateControl: return X64FrequencyControlMSR.amdPStateControl
    case .amdCollaborativePerformanceRequest:
      return X64FrequencyControlMSR.amdCollaborativePerformanceRequest
    }
  }

  /// Admit exactly one of the architectural request-register addresses, and
  /// only when the CPU's own feature evidence says the register exists.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt32, features: X64FrequencyControlFeatures) {
    switch msr {
    case X64FrequencyControlMSR.intelPerformanceControl where features.speedStep:
      self = .intelPerformanceControl
    case X64FrequencyControlMSR.hardwarePerformanceRequest
    where features.hardwarePerformanceStates:
      self = .intelHardwarePerformanceRequest
    case X64FrequencyControlMSR.amdPStateControl where features.amdPStateControl:
      self = .amdPStateControl
    case X64FrequencyControlMSR.amdCollaborativePerformanceRequest
    where features.amdCollaborativePerformance:
      self = .amdCollaborativePerformanceRequest
    default:
      return nil
    }
  }
}

/// A bounded bitfield of one architectural request register. Firmware tables
/// describe fields this way; the architecture layer validates geometry once
/// and then treats the mask as the complete ownership boundary. The field is
/// immutable and value semantic, so copying it cannot expand its authority.
public struct X64FrequencyControlField: Equatable, Sendable {
  public let msr: UInt32
  public let bitWidth: UInt8
  public let bitOffset: UInt8

  /// Nil for a field that is empty, crosses bit 63 or names a request
  /// register the CPU evidence does not admit.
  @_semantics("tarwin.context.any")
  public init?(
    msr: UInt32,
    bitWidth: UInt8,
    bitOffset: UInt8,
    features: X64FrequencyControlFeatures
  ) {
    guard X64FrequencyControlRegister(msr: msr, features: features) != nil,
      bitWidth != 0, bitWidth <= 64, bitOffset < 64,
      UInt16(bitWidth) + UInt16(bitOffset) <= 64
    else { return nil }
    self.msr = msr
    self.bitWidth = bitWidth
    self.bitOffset = bitOffset
  }

  /// Mask of the owned bits, positioned in the register.
  @_semantics("tarwin.context.any")
  public var mask: UInt64 {
    let unshifted = bitWidth == 64 ? UInt64.max : (UInt64(1) << UInt64(bitWidth)) - 1
    return bitWidth == 64 ? unshifted : unshifted << UInt64(bitOffset)
  }

  /// Whether the field occupies the whole register and therefore can be
  /// written without a read-merge-write cycle.
  @_semantics("tarwin.context.any")
  public var isWholeRegister: Bool { bitWidth == 64 && bitOffset == 0 }

  /// Merge an unshifted control value into `current`, preserving every bit
  /// outside the field. Nil means the value does not fit in the field.
  @_semantics("tarwin.context.any")
  public func merging(_ value: UInt64, into current: UInt64) -> UInt64? {
    guard bitWidth == 64 || value < (UInt64(1) << UInt64(bitWidth)) else { return nil }
    let positioned = bitWidth == 64 ? value : value << UInt64(bitOffset)
    return current & ~mask | positioned
  }

  /// Whether `readback` proves the field bits of `expected` after publication.
  /// Bits outside the field are deliberately excluded.
  @_semantics("tarwin.context.any")
  public func readback(_ readback: UInt64, matches expected: UInt64) -> Bool {
    readback & mask == expected & mask
  }
}

/// The desired and optional maximum destinations of one frequency request.
/// They may be two fields of one register, two separate registers or a
/// maximum-only operation. Desired-only is also valid; a target with neither
/// field is malformed composition input and never touches the machine.
public struct X64FrequencyControlTarget: Equatable, Sendable {
  public let desired: X64FrequencyControlField?
  public let maximum: X64FrequencyControlField?

  @_semantics("tarwin.context.any")
  public init(desired: X64FrequencyControlField?, maximum: X64FrequencyControlField? = nil) {
    self.desired = desired
    self.maximum = maximum
  }
}

/// Exactly how a request-register write ended. The two partial-publication
/// cases are machine-state evidence, not ordinary validation failure: a
/// maximum or combined write was issued and readback did not prove the owned
/// field bits.
public enum X64FrequencyControlWriteOutcome: Equatable, Sendable {
  case written
  case refusedBeforeAccess
  case maximumPublicationFailed
  case desiredPublicationFailed
  case desiredPublicationFailedAfterMaximumWrite
  case combinedPublicationFailed
}

/// Write one frequency control value on the calling CPU. Both fields are
/// range-validated before the first read or write. Fields of one register are
/// merged into one write and may not overlap; fields of separate registers are
/// written maximum first. Publication is proven by reading back only the
/// owned field bits. A failure after the maximum write does not attempt a
/// speculative rollback: restoring the old ceiling would be another machine
/// mutation whose success could not be proved by the same failing register
/// boundary.
@_semantics("tarwin.context.any")
public func x64WriteFrequencyControl<R: X64FrequencyControlRegisters>(
  _ control: UInt64,
  target: X64FrequencyControlTarget,
  registers: inout R
) -> X64FrequencyControlWriteOutcome {
  guard target.desired != nil || target.maximum != nil else { return .refusedBeforeAccess }
  if let desired = target.desired, desired.merging(control, into: 0) == nil {
    return .refusedBeforeAccess
  }
  if let maximum = target.maximum, maximum.merging(control, into: 0) == nil {
    return .refusedBeforeAccess
  }
  if let desired = target.desired, let maximum = target.maximum,
    desired.msr == maximum.msr, desired.mask & maximum.mask != 0
  {
    return .refusedBeforeAccess
  }

  if let desired = target.desired, let maximum = target.maximum, desired.msr == maximum.msr {
    let whole = desired.isWholeRegister || maximum.isWholeRegister
    let before = whole ? 0 : registers.readMSR(desired.msr)
    guard let limited = maximum.merging(control, into: before),
      let combined = desired.merging(control, into: limited)
    else { return .refusedBeforeAccess }
    registers.writeMSR(desired.msr, combined)
    let readback = registers.readMSR(desired.msr)
    guard desired.readback(readback, matches: combined),
      maximum.readback(readback, matches: combined)
    else { return .combinedPublicationFailed }
    return .written
  }

  if let maximum = target.maximum {
    let before = maximum.isWholeRegister ? 0 : registers.readMSR(maximum.msr)
    guard let value = maximum.merging(control, into: before) else { return .refusedBeforeAccess }
    registers.writeMSR(maximum.msr, value)
    guard maximum.readback(registers.readMSR(maximum.msr), matches: value) else {
      return .maximumPublicationFailed
    }
  }
  if let desired = target.desired {
    let before = desired.isWholeRegister ? 0 : registers.readMSR(desired.msr)
    guard let value = desired.merging(control, into: before) else { return .refusedBeforeAccess }
    registers.writeMSR(desired.msr, value)
    let failed: X64FrequencyControlWriteOutcome = target.maximum == nil
      ? .desiredPublicationFailed : .desiredPublicationFailedAfterMaximumWrite
    guard desired.readback(registers.readMSR(desired.msr), matches: value) else { return failed }
  }
  return .written
}

/// IA32_MISC_ENABLE bits relevant to legacy Intel SpeedStep control.
public enum X64SpeedStepControl {
  /// Bit 16 enables Enhanced Intel SpeedStep technology.
  public static let enableBit: UInt64 = 1 << 16
  /// Bit 20 locks the enable bit when set together with bit 16 clear. Once
  /// firmware publishes that shape, software cannot enable control on this
  /// boot.
  public static let lockBit: UInt64 = 1 << 20
}

/// Initial state of legacy Intel SpeedStep control in IA32_MISC_ENABLE.
public enum X64SpeedStepControlState: Equatable, Sendable {
  case enabled
  case disabledUnlocked
  case lockedOff
}

/// Exactly how the cold SpeedStep enable transition ended.
public enum X64SpeedStepEnableOutcome: Equatable, Sendable {
  case alreadyEnabled
  case enabled
  case unavailable
  case lockedOff
  case publicationFailed
}

/// Classify IA32_MISC_ENABLE without mutating it. Bit 20 is a lockout only
/// when enable is clear; firmware images with both bits set are enabled and
/// the lock bit is preserved rather than interpreted as an error.
@_semantics("tarwin.context.any")
public func x64SpeedStepControlState(miscEnable: UInt64) -> X64SpeedStepControlState {
  if miscEnable & X64SpeedStepControl.enableBit != 0 { return .enabled }
  return miscEnable & X64SpeedStepControl.lockBit != 0 ? .lockedOff : .disabledUnlocked
}

/// Enable legacy Intel SpeedStep on the calling CPU. CPUID admission is
/// mandatory before the first MSR access. The write preserves every unrelated
/// IA32_MISC_ENABLE bit and is proven by reading back the enable/lock ownership
/// bits. Firmware locked control off is terminal boot evidence and causes no
/// write.
@_semantics("tarwin.context.any")
public func x64EnableSpeedStep<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64SpeedStepEnableOutcome {
  guard features.speedStep else { return .unavailable }
  let before = registers.readMSR(X64FrequencyControlMSR.intelMiscEnable)
  switch x64SpeedStepControlState(miscEnable: before) {
  case .enabled: return .alreadyEnabled
  case .lockedOff: return .lockedOff
  case .disabledUnlocked: break
  }
  let value = before | X64SpeedStepControl.enableBit
  registers.writeMSR(X64FrequencyControlMSR.intelMiscEnable, value)
  let after = registers.readMSR(X64FrequencyControlMSR.intelMiscEnable)
  return after & X64SpeedStepControl.enableBit != 0 ? .enabled : .publicationFailed
}

/// Decoded IA32_HWP_CAPABILITIES. The four level bytes are machine facts;
/// this type deliberately does not impose a policy ordering among them. Power
/// composition compares them with certified `_CPC`/frequency evidence instead
/// of treating the register encoding itself as a frequency table.
public struct X64HardwarePerformanceCapabilities: Equatable, Sendable {
  public let highestPerformance: UInt8
  public let guaranteedPerformance: UInt8
  public let mostEfficientPerformance: UInt8
  public let lowestPerformance: UInt8

  /// Nil when reserved upper bits are nonzero. Those bits are architectural
  /// reserved state, so a CPU reporting them is not a valid HWP capability
  /// image for Tarwin's exact profile.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & 0xffff_ffff_0000_0000 == 0 else { return nil }
    highestPerformance = UInt8(msr & 0xff)
    guaranteedPerformance = UInt8((msr >> 8) & 0xff)
    mostEfficientPerformance = UInt8((msr >> 16) & 0xff)
    lowestPerformance = UInt8((msr >> 24) & 0xff)
  }
}

/// The four per-logical-processor byte fields of IA32_HWP_REQUEST. A desired
/// level of zero is the architecture's autonomous-selection encoding; whether
/// policy uses autonomous selection is power composition's decision, not a
/// malformed machine word.
public struct X64HardwarePerformanceRequest: Equatable, Sendable {
  public let minimumPerformance: UInt8
  public let maximumPerformance: UInt8
  public let desiredPerformance: UInt8
  public let energyPerformancePreference: UInt8

  @_semantics("tarwin.context.any")
  public init(
    minimumPerformance: UInt8,
    maximumPerformance: UInt8,
    desiredPerformance: UInt8,
    energyPerformancePreference: UInt8
  ) {
    self.minimumPerformance = minimumPerformance
    self.maximumPerformance = maximumPerformance
    self.desiredPerformance = desiredPerformance
    self.energyPerformancePreference = energyPerformancePreference
  }

  /// Decode the low 32 bits of an IA32_HWP_REQUEST image.
  @_semantics("tarwin.context.any")
  public init(msr: UInt64) {
    self.init(
      minimumPerformance: UInt8(msr & 0xff),
      maximumPerformance: UInt8((msr >> 8) & 0xff),
      desiredPerformance: UInt8((msr >> 16) & 0xff),
      energyPerformancePreference: UInt8((msr >> 24) & 0xff))
  }

  /// The exact low 32 request bits in architectural order.
  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    UInt64(minimumPerformance)
      | UInt64(maximumPerformance) << 8
      | UInt64(desiredPerformance) << 16
      | UInt64(energyPerformancePreference) << 24
  }
}

/// Exactly how an HWP request publication ended.
public enum X64HardwarePerformanceWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish one IA32_HWP_REQUEST on the calling CPU. The low 32 bits are the
/// architectural per-processor request; upper bits, including any optional
/// activity-window state on processors that implement it, are preserved with
/// read-merge-write. Publication is proven only for the request bits Tarwin
/// wrote. No frequency or performance-level policy is imposed here.
@_semantics("tarwin.context.any")
public func x64WriteHardwarePerformanceRequest<R: X64FrequencyControlRegisters>(
  _ request: X64HardwarePerformanceRequest,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceWriteOutcome {
  guard features.hardwarePerformanceStates else { return .unavailable }
  let before = registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceRequest)
  let value = before & 0xffff_ffff_0000_0000 | request.encoded
  registers.writeMSR(X64FrequencyControlMSR.hardwarePerformanceRequest, value)
  let after = registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceRequest)
  return after & 0xffff_ffff == value & 0xffff_ffff ? .written : .publicationFailed
}

/// One APERF/MPERF snapshot. Both counters are free-running architectural
/// 64-bit counters; wrapping subtraction is therefore exact for an interval
/// shorter than one wrap. A longer interval is missing evidence and cannot be
/// repaired by this type.
public struct X64FrequencyCounterSnapshot: Equatable, Sendable {
  public let actual: UInt64
  public let reference: UInt64

  @_semantics("tarwin.context.any")
  public init(actual: UInt64, reference: UInt64) {
    self.actual = actual
    self.reference = reference
  }

  /// Counter advancement since `before`, with architecture-width wrap
  /// semantics. Zero reference advancement means the CPU was halted for the
  /// whole interval or the counters are not advancing; neither is frequency
  /// evidence.
  @_semantics("tarwin.context.any")
  public func delta(since before: Self) -> (actual: UInt64, reference: UInt64)? {
    let actualDelta = actual &- before.actual
    let referenceDelta = reference &- before.reference
    guard referenceDelta != 0 else { return nil }
    return (actualDelta, referenceDelta)
  }
}

/// Read one APERF/MPERF pair on the calling CPU. `admitted` must be the
/// composition's positive feature evidence for these counters; false is a
/// pre-access refusal and neither MSR is touched.
@_semantics("tarwin.context.any")
public func x64ReadFrequencyCounters<R: X64FrequencyControlRegisters>(
  admitted: Bool,
  registers: inout R
) -> X64FrequencyCounterSnapshot? {
  guard admitted else { return nil }
  return X64FrequencyCounterSnapshot(
    actual: registers.readMSR(X64FrequencyControlMSR.actualFrequencyCounter),
    reference: registers.readMSR(X64FrequencyControlMSR.maximumFrequencyCounter))
}

/// Compute `actualDelta * scale / referenceDelta` exactly, returning nil
/// when the reference did not advance, the scale is zero or the scaled result
/// cannot fit in 64 bits. This is the integer frequency-ratio operation used
/// by power and energy accounting: no floating point, no clamping and no
/// hidden precision loss beyond the floor division explicitly chosen by the
/// caller's scale.
@_semantics("tarwin.context.any")
public func x64ScaledFrequencyRatio(
  actualDelta: UInt64,
  referenceDelta: UInt64,
  scale: UInt64
) -> UInt64? {
  guard referenceDelta != 0, scale != 0 else { return nil }
  let whole = actualDelta / referenceDelta
  let remainder = actualDelta % referenceDelta
  let wholeProduct = whole.multipliedFullWidth(by: scale)
  guard wholeProduct.high == 0 else { return nil }

  let remainderProduct = remainder.multipliedFullWidth(by: scale)
  // If the high half reaches the divisor, the quotient alone no longer fits
  // in 64 bits, so the complete scaled ratio cannot fit either.
  guard remainderProduct.high < referenceDelta else { return nil }
  let remainderScaled = referenceDelta.dividingFullWidth(remainderProduct).quotient
  let (sum, overflow) = wholeProduct.low.addingReportingOverflow(remainderScaled)
  return overflow ? nil : sum
}

/// Compute the scaled effective-frequency ratio of two counter snapshots.
/// `scale` chooses the unit: for example 1,000,000 returns parts per million
/// of the reference frequency. Nil is missing evidence, never a zero or
/// clamped measurement.
@_semantics("tarwin.context.any")
public func x64FrequencyRatio(
  from before: X64FrequencyCounterSnapshot,
  to after: X64FrequencyCounterSnapshot,
  scale: UInt64
) -> UInt64? {
  guard let delta = after.delta(since: before) else { return nil }
  return x64ScaledFrequencyRatio(
    actualDelta: delta.actual,
    referenceDelta: delta.reference,
    scale: scale)
}
