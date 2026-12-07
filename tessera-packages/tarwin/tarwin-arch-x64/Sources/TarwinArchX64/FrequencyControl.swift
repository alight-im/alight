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
  /// AMD hardware configuration register.
  public static let amdHardwareConfiguration: UInt32 = 0xc001_0015
  /// AMD P-state control.
  public static let amdPStateControl: UInt32 = 0xc001_0062
  /// AMD P-state status.
  public static let amdPStateStatus: UInt32 = 0xc001_0063
  /// AMD collaborative performance capability report one.
  public static let amdCollaborativePerformanceCapabilities1: UInt32 = 0xc001_02b0
  /// AMD collaborative performance enable.
  public static let amdCollaborativePerformanceEnable: UInt32 = 0xc001_02b1
  /// AMD collaborative performance capability report two.
  public static let amdCollaborativePerformanceCapabilities2: UInt32 = 0xc001_02b2
  /// AMD collaborative performance request.
  public static let amdCollaborativePerformanceRequest: UInt32 = 0xc001_02b3
  /// AMD collaborative performance status.
  public static let amdCollaborativePerformanceStatus: UInt32 = 0xc001_02b4
  /// AMD collaborative performance floor request.
  public static let amdCollaborativePerformanceFloorRequest: UInt32 = 0xc001_02b5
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
  /// APERF/MPERF frequency-ratio feedback exists. CPUID leaf six ECX bit zero
  /// is the architectural hardware coordination-feedback indication on both
  /// Intel and AMD families; it is not a writable-control indication.
  public let frequencyFeedbackCounters: Bool
  /// The AMD P-state control register exists.
  public let amdPStateControl: Bool
  /// AMD core-performance boost can be controlled through HWCR.CpbDis. This
  /// is enable/disable control evidence, not a frequency table or guarantee
  /// that boost is currently effective.
  public let amdCorePerformanceBoost: Bool
  /// The AMD collaborative performance request register exists.
  public let amdCollaborativePerformance: Bool
  /// AMD's collaborative-performance floor-priority request register exists.
  /// This is additional control evidence; it does not by itself establish the
  /// primary collaborative-performance request register.
  public let amdCollaborativePerformanceFloorPriority: Bool

  @_semantics("tarwin.context.any")
  public init(
    speedStep: Bool,
    hardwarePerformanceStates: Bool,
    frequencyFeedbackCounters: Bool,
    amdPStateControl: Bool,
    amdCollaborativePerformance: Bool,
    amdCollaborativePerformanceFloorPriority: Bool = false,
    amdCorePerformanceBoost: Bool = false
  ) {
    self.speedStep = speedStep
    self.hardwarePerformanceStates = hardwarePerformanceStates
    self.frequencyFeedbackCounters = frequencyFeedbackCounters
    self.amdPStateControl = amdPStateControl
    self.amdCorePerformanceBoost = amdCorePerformanceBoost
    self.amdCollaborativePerformance = amdCollaborativePerformance
    self.amdCollaborativePerformanceFloorPriority = amdCollaborativePerformanceFloorPriority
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
        frequencyFeedbackCounters: leaf6ECX & 1 != 0,
        amdPStateControl: powerEDX & (1 << 7) != 0,
        amdCollaborativePerformance: extendedEBX & (1 << 27) != 0,
        amdCollaborativePerformanceFloorPriority: powerEDX & (1 << 16) != 0,
        amdCorePerformanceBoost: powerEDX & (1 << 9) != 0)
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
      amdCollaborativePerformance: amdCollaborativePerformance && other.amdCollaborativePerformance,
      amdCollaborativePerformanceFloorPriority:
        amdCollaborativePerformanceFloorPriority && other.amdCollaborativePerformanceFloorPriority,
      amdCorePerformanceBoost: amdCorePerformanceBoost && other.amdCorePerformanceBoost)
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
  case amdCollaborativePerformanceFloorRequest = 4

  @_semantics("tarwin.context.any")
  public var msr: UInt32 {
    switch self {
    case .intelPerformanceControl: return X64FrequencyControlMSR.intelPerformanceControl
    case .intelHardwarePerformanceRequest:
      return X64FrequencyControlMSR.hardwarePerformanceRequest
    case .amdPStateControl: return X64FrequencyControlMSR.amdPStateControl
    case .amdCollaborativePerformanceRequest:
      return X64FrequencyControlMSR.amdCollaborativePerformanceRequest
    case .amdCollaborativePerformanceFloorRequest:
      return X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest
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
    case X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest
    where features.amdCollaborativePerformance
      && features.amdCollaborativePerformanceFloorPriority:
      self = .amdCollaborativePerformanceFloorRequest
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

/// AMD hardware-configuration bits owned by core-performance-boost control.
public enum X64AMDCorePerformanceBoostControl {
  /// HWCR bit 25, CpbDis. The architectural control is inverted: clear means
  /// boost is enabled and set means boost is disabled.
  public static let disableBit: UInt64 = 1 << 25
}

/// Exactly how an AMD core-performance-boost control transition ended.
public enum X64AMDCorePerformanceBoostOutcome: Equatable, Sendable {
  case alreadyEnabled
  case enabled
  case alreadyDisabled
  case disabled
  case unavailable
  case publicationFailed
}

/// Enable or disable AMD core-performance boost on the calling CPU through
/// HWCR.CpbDis. Positive CPUID evidence is required before either MSR access.
/// Every unrelated hardware-configuration bit is preserved; readback proves
/// only the inverted boost-control bit. The result is control publication,
/// not evidence that the machine actually boosts under thermal, power or
/// firmware constraints.
@_semantics("tarwin.context.any")
public func x64SetAMDCorePerformanceBoost<R: X64FrequencyControlRegisters>(
  enabled: Bool,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64AMDCorePerformanceBoostOutcome {
  guard features.amdCorePerformanceBoost else { return .unavailable }
  let msr = X64FrequencyControlMSR.amdHardwareConfiguration
  let before = registers.readMSR(msr)
  let bit = X64AMDCorePerformanceBoostControl.disableBit
  let currentlyEnabled = before & bit == 0
  if enabled && currentlyEnabled { return .alreadyEnabled }
  if !enabled && !currentlyEnabled { return .alreadyDisabled }
  let value = enabled ? before & ~bit : before | bit
  registers.writeMSR(msr, value)
  let published = registers.readMSR(msr) & bit == (enabled ? 0 : bit)
  guard published else { return .publicationFailed }
  return enabled ? .enabled : .disabled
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

/// Decoded MSRC001_02B0 (AMD CPPC capability report one). The four low bytes
/// are machine performance-scale facts and bits 39...32 report how many floor
/// performance entries the machine exposes. They are not frequencies and are
/// deliberately not ordered or converted here: ACPI `_CPC`, scheduler capacity
/// and power policy own that interpretation. Reserved bits above 39 make the
/// image malformed machine evidence.
public struct X64AMDCollaborativePerformanceCapabilities: Equatable, Sendable {
  public let lowestPerformance: UInt8
  public let lowestNonlinearPerformance: UInt8
  public let nominalPerformance: UInt8
  public let highestPerformance: UInt8
  public let floorPerformanceCount: UInt8

  /// Decode exactly the architectural capability fields. Nil means reserved
  /// upper bits are nonzero. Zero-valued performance levels are preserved as
  /// machine evidence rather than replaced by guesses; composition compares
  /// them with firmware `_CPC` and refuses inconsistent machines there.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & 0xffff_ff00_0000_0000 == 0 else { return nil }
    lowestPerformance = UInt8(msr & 0xff)
    lowestNonlinearPerformance = UInt8((msr >> 8) & 0xff)
    nominalPerformance = UInt8((msr >> 16) & 0xff)
    highestPerformance = UInt8((msr >> 24) & 0xff)
    floorPerformanceCount = UInt8((msr >> 32) & 0xff)
  }

  /// Whether the scale can describe a controlled CPU at all. This is only a
  /// consistency predicate, not a frequency conversion or policy ordering:
  /// nominal and highest performance must be nonzero and nominal must not
  /// exceed highest.
  @_semantics("tarwin.context.any")
  public var hasUsablePerformanceScale: Bool {
    nominalPerformance != 0 && highestPerformance != 0
      && nominalPerformance <= highestPerformance
  }
}

/// The four per-logical-processor byte fields of MSRC001_02B3, AMD's CPPC
/// request register. Unlike Intel HWP's byte order, maximum performance is
/// the first byte, minimum performance the second, desired performance the
/// third and energy-performance preference the fourth. A desired level of
/// zero is the architecture's autonomous-selection encoding. Whether zero is
/// a meaningful minimum or maximum bound is firmware/profile evidence owned
/// by power composition, so this type preserves all byte values exactly.
public struct X64AMDCollaborativePerformanceRequest: Equatable, Sendable {
  public let maximumPerformance: UInt8
  public let minimumPerformance: UInt8
  public let desiredPerformance: UInt8
  public let energyPerformancePreference: UInt8

  @_semantics("tarwin.context.any")
  public init(
    maximumPerformance: UInt8,
    minimumPerformance: UInt8,
    desiredPerformance: UInt8,
    energyPerformancePreference: UInt8
  ) {
    self.maximumPerformance = maximumPerformance
    self.minimumPerformance = minimumPerformance
    self.desiredPerformance = desiredPerformance
    self.energyPerformancePreference = energyPerformancePreference
  }

  /// Decode the low 32 bits of an MSRC001_02B3 image.
  @_semantics("tarwin.context.any")
  public init(msr: UInt64) {
    self.init(
      maximumPerformance: UInt8(msr & 0xff),
      minimumPerformance: UInt8((msr >> 8) & 0xff),
      desiredPerformance: UInt8((msr >> 16) & 0xff),
      energyPerformancePreference: UInt8((msr >> 24) & 0xff))
  }

  /// The exact low 32 request bits in AMD architectural order.
  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    UInt64(maximumPerformance)
      | UInt64(minimumPerformance) << 8
      | UInt64(desiredPerformance) << 16
      | UInt64(energyPerformancePreference) << 24
  }
}

/// Read MSRC001_02B0 on the calling CPU only after positive AMD CPPC evidence.
/// Nil means either the mechanism is unavailable or the machine returned
/// nonzero reserved bits. No fallback capability scale is synthesized.
@_semantics("tarwin.context.any")
public func x64ReadAMDCollaborativePerformanceCapabilities<
  R: X64FrequencyControlRegisters
>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64AMDCollaborativePerformanceCapabilities? {
  guard features.amdCollaborativePerformance else { return nil }
  return X64AMDCollaborativePerformanceCapabilities(
    msr: registers.readMSR(X64FrequencyControlMSR.amdCollaborativePerformanceCapabilities1))
}

/// Read the current low 32 MSRC001_02B3 request fields on the calling CPU
/// only after positive AMD CPPC evidence. Upper bits are implementation state
/// and deliberately not returned as request facts.
@_semantics("tarwin.context.any")
public func x64ReadAMDCollaborativePerformanceRequest<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64AMDCollaborativePerformanceRequest? {
  guard features.amdCollaborativePerformance else { return nil }
  return X64AMDCollaborativePerformanceRequest(
    msr: registers.readMSR(X64FrequencyControlMSR.amdCollaborativePerformanceRequest))
}

/// Read the low floor-performance byte of MSRC001_02B5 on the calling CPU.
/// Both primary CPPC evidence and the separate floor-priority CPUID bit are
/// required before the register exists as Tarwin evidence. Upper bits are
/// implementation state and are not exposed as floor facts.
@_semantics("tarwin.context.any")
public func x64ReadAMDCollaborativePerformanceFloor<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> UInt8? {
  guard features.amdCollaborativePerformance,
    features.amdCollaborativePerformanceFloorPriority
  else { return nil }
  return UInt8(
    registers.readMSR(X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest) & 0xff)
}

/// Exactly how an AMD CPPC request publication ended.
public enum X64AMDCollaborativePerformanceWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish one MSRC001_02B3 request on the calling CPU. The low 32 bits are
/// the architectural request; upper bits are preserved with read-merge-write
/// because implementations may extend the register without those bits being
/// Tarwin-owned policy. Publication is proven only for the request bits this
/// operation wrote. No performance-level ordering, clamping or frequency
/// conversion is invented here.
@_semantics("tarwin.context.any")
public func x64WriteAMDCollaborativePerformanceRequest<
  R: X64FrequencyControlRegisters
>(
  _ request: X64AMDCollaborativePerformanceRequest,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64AMDCollaborativePerformanceWriteOutcome {
  guard features.amdCollaborativePerformance else { return .unavailable }
  let msr = X64FrequencyControlMSR.amdCollaborativePerformanceRequest
  let before = registers.readMSR(msr)
  let value = before & 0xffff_ffff_0000_0000 | request.encoded
  registers.writeMSR(msr, value)
  let after = registers.readMSR(msr)
  return after & 0xffff_ffff == value & 0xffff_ffff ? .written : .publicationFailed
}

/// Publish the low floor-performance byte of MSRC001_02B5 on the calling CPU.
/// Both primary CPPC evidence and the separate floor-priority CPUID bit are
/// required. The value is a performance-scale byte, not an index into the
/// capability floor count and not a frequency; power composition owns that
/// interpretation. Upper register bits are preserved and only the owned low
/// byte is read back as publication evidence.
@_semantics("tarwin.context.any")
public func x64WriteAMDCollaborativePerformanceFloor<R: X64FrequencyControlRegisters>(
  _ performance: UInt8,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64AMDCollaborativePerformanceWriteOutcome {
  guard features.amdCollaborativePerformance,
    features.amdCollaborativePerformanceFloorPriority
  else { return .unavailable }
  let msr = X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest
  let before = registers.readMSR(msr)
  let value = before & 0xffff_ffff_ffff_ff00 | UInt64(performance)
  registers.writeMSR(msr, value)
  return registers.readMSR(msr) & 0xff == UInt64(performance) ? .written : .publicationFailed
}

/// Exactly how the AMD CPPC enable transition ended.
public enum X64AMDCollaborativePerformanceEnableOutcome: Equatable, Sendable {
  case alreadyEnabled
  case enabled
  case unavailable
  case publicationFailed
}

/// Enable AMD collaborative performance control on the calling CPU by
/// publishing bit zero of MSRC001_02B1. Positive CPUID evidence is required
/// before either MSR access. Every unrelated enable-register bit is preserved
/// and readback proves the owned enable bit. The operation does not publish a
/// performance request: boot composition must first decode capabilities and
/// firmware policy, then use the exact request surface.
@_semantics("tarwin.context.any")
public func x64EnableAMDCollaborativePerformance<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64AMDCollaborativePerformanceEnableOutcome {
  guard features.amdCollaborativePerformance else { return .unavailable }
  let msr = X64FrequencyControlMSR.amdCollaborativePerformanceEnable
  let before = registers.readMSR(msr)
  guard before & 1 == 0 else { return .alreadyEnabled }
  registers.writeMSR(msr, before | 1)
  return registers.readMSR(msr) & 1 != 0 ? .enabled : .publicationFailed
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
