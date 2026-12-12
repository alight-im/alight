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
  /// IA32_CLOCK_MODULATION, the legacy software clock-modulation control.
  public static let clockModulation: UInt32 = 0x19a
  /// IA32_ENERGY_PERF_BIAS, the separate per-logical-processor power and
  /// latency policy register.
  public static let energyPerformanceBias: UInt32 = 0x1b0
  /// FAST_UNCORE_MSRS_CTL, containing the write-once fast MSR access enable.
  public static let fastUncoreMSRsControl: UInt32 = 0x657
  /// FAST_UNCORE_MSRS_STATUS, containing posted fast MSR write state.
  public static let fastUncoreMSRsStatus: UInt32 = 0x65e
  /// IA32_PKG_HDC_CTL, the package hardware duty-cycle enable.
  public static let packageHardwareDutyCycleControl: UInt32 = 0xdb0
  /// IA32_PM_CTL1, the logical processor's hardware duty-cycle participation
  /// permission.
  public static let hardwareDutyCycleThreadControl: UInt32 = 0xdb1
  /// IA32_THREAD_STALL, the logical processor's accumulated HDC forced-idle
  /// cycle counter. It increments at the TSC rate and updates after forced-idle
  /// exit, never instantaneously during the forced-idle residence.
  public static let hardwareDutyCycleThreadStall: UInt32 = 0xdb2
  /// IA32_PM_ENABLE, containing the write-once HWP enable.
  public static let hardwarePerformanceEnable: UInt32 = 0x770
  /// IA32_HWP_CAPABILITIES.
  public static let hardwarePerformanceCapabilities: UInt32 = 0x771
  /// IA32_HWP_REQUEST_PKG, the package hardware-controlled performance
  /// request register.
  public static let hardwarePerformancePackageRequest: UInt32 = 0x772
  /// IA32_HWP_INTERRUPT, the HWP notification-enable register.
  public static let hardwarePerformanceInterrupt: UInt32 = 0x773
  /// IA32_HWP_REQUEST, the per-logical-processor hardware-controlled
  /// performance request register.
  public static let hardwarePerformanceRequest: UInt32 = 0x774
  /// IA32_HWP_PECI_REQUEST_INFO, the read-only package-scope record of the
  /// embedded controller's current minimum/maximum/EPP overrides.
  public static let hardwarePerformancePECIRequestInfo: UInt32 = 0x775
  /// IA32_HWP_CTL, the persistent package-control polarity register.
  public static let hardwarePerformanceControl: UInt32 = 0x776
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
  /// IA32_HWP_INTERRUPT exists. Its notifications use the thermal interrupt
  /// vector, but vector ownership remains interrupt composition's concern.
  public let hardwarePerformanceInterrupt: Bool
  /// IA32_HWP_REQUEST implements the ten-bit autonomous activity-window
  /// field. The field is exact machine control evidence; its time-unit
  /// interpretation remains power composition's policy input.
  public let hardwarePerformanceActivityWindow: Bool
  /// IA32_HWP_REQUEST implements the energy/performance-preference byte.
  public let hardwarePerformanceEnergyPerformancePreference: Bool
  /// IA32_HWP_REQUEST_PKG exists.
  public let hardwarePerformancePackageRequest: Bool
  /// Changes to IA32_HWP_CAPABILITIES.Highest_Performance are reported.
  public let hardwarePerformanceHighestChange: Bool
  /// PECI override state and IA32_HWP_PECI_REQUEST_INFO exist.
  public let hardwarePerformancePECIOverride: Bool
  /// IA32_HWP_REQUEST implements the five flexible-HWP valid bits.
  public let flexibleHardwarePerformance: Bool
  /// FAST_UNCORE_MSRS_CTL/STATUS can post fast IA32_HWP_REQUEST writes.
  /// CPUID leaf six EAX bit 18 is the architecture's active-fast-access
  /// evidence; it is not evidence that composition has drained one write.
  public let fastHardwarePerformanceRequest: Bool
  /// HWP ignores the request fields of a logical processor in C1E or deeper
  /// when its sibling is active. This is behavioral machine evidence, not a
  /// writable control; C1 (without C1E) requests remain accounted for.
  public let hardwarePerformanceRequestIgnoresIdle: Bool
  /// IA32_HWP_CTL exists once the write-once HWP enable has opened access.
  public let hardwarePerformanceControl: Bool
  /// IA32_ENERGY_PERF_BIAS exists independently of HWP.
  public let energyPerformanceBias: Bool
  /// IA32_PKG_HDC_CTL and IA32_PM_CTL1 implement hardware duty cycling.
  public let hardwareDutyCycle: Bool
  /// IA32_CLOCK_MODULATION exists through the architectural onboard thermal
  /// control and software clock-modulation facility.
  public let softwareClockModulation: Bool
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
    amdCorePerformanceBoost: Bool = false,
    hardwarePerformanceInterrupt: Bool = false,
    hardwarePerformanceActivityWindow: Bool = false,
    hardwarePerformanceEnergyPerformancePreference: Bool = false,
    hardwarePerformancePackageRequest: Bool = false,
    hardwarePerformanceHighestChange: Bool = false,
    hardwarePerformancePECIOverride: Bool = false,
    flexibleHardwarePerformance: Bool = false,
    fastHardwarePerformanceRequest: Bool = false,
    hardwarePerformanceRequestIgnoresIdle: Bool = false,
    hardwarePerformanceControl: Bool = false,
    energyPerformanceBias: Bool = false,
    hardwareDutyCycle: Bool = false,
    softwareClockModulation: Bool = false
  ) {
    self.speedStep = speedStep
    self.hardwarePerformanceStates = hardwarePerformanceStates
    self.hardwarePerformanceInterrupt = hardwarePerformanceInterrupt
    self.hardwarePerformanceActivityWindow = hardwarePerformanceActivityWindow
    self.hardwarePerformanceEnergyPerformancePreference =
      hardwarePerformanceEnergyPerformancePreference
    self.hardwarePerformancePackageRequest = hardwarePerformancePackageRequest
    self.hardwarePerformanceHighestChange = hardwarePerformanceHighestChange
    self.hardwarePerformancePECIOverride = hardwarePerformancePECIOverride
    self.flexibleHardwarePerformance = flexibleHardwarePerformance
    self.fastHardwarePerformanceRequest = fastHardwarePerformanceRequest
    self.hardwarePerformanceRequestIgnoresIdle = hardwarePerformanceRequestIgnoresIdle
    self.hardwarePerformanceControl = hardwarePerformanceControl
    self.energyPerformanceBias = energyPerformanceBias
    self.hardwareDutyCycle = hardwareDutyCycle
    self.softwareClockModulation = softwareClockModulation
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
    extendedEBX: UInt32,
    leaf1EDX: UInt32 = 0
  ) {
    switch vendor {
    case .intel:
      self.init(
        speedStep: leaf1ECX & (1 << 7) != 0,
        hardwarePerformanceStates: leaf6EAX & (1 << 7) != 0,
        frequencyFeedbackCounters: leaf6ECX & 1 != 0,
        amdPStateControl: false,
        amdCollaborativePerformance: false,
        hardwarePerformanceInterrupt: leaf6EAX & (1 << 8) != 0,
        hardwarePerformanceActivityWindow: leaf6EAX & (1 << 9) != 0,
        hardwarePerformanceEnergyPerformancePreference: leaf6EAX & (1 << 10) != 0,
        hardwarePerformancePackageRequest: leaf6EAX & (1 << 11) != 0,
        hardwarePerformanceHighestChange: leaf6EAX & (1 << 15) != 0,
        hardwarePerformancePECIOverride: leaf6EAX & (1 << 16) != 0,
        flexibleHardwarePerformance: leaf6EAX & (1 << 17) != 0,
        fastHardwarePerformanceRequest: leaf6EAX & (1 << 18) != 0,
        hardwarePerformanceRequestIgnoresIdle: leaf6EAX & (1 << 20) != 0,
        hardwarePerformanceControl: leaf6EAX & (1 << 22) != 0,
        energyPerformanceBias: leaf6ECX & (1 << 3) != 0,
        hardwareDutyCycle: leaf6EAX & (1 << 13) != 0,
        softwareClockModulation: leaf1EDX & (1 << 22) != 0)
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
      amdCorePerformanceBoost: amdCorePerformanceBoost && other.amdCorePerformanceBoost,
      hardwarePerformanceInterrupt: hardwarePerformanceInterrupt && other.hardwarePerformanceInterrupt,
      hardwarePerformanceActivityWindow:
        hardwarePerformanceActivityWindow && other.hardwarePerformanceActivityWindow,
      hardwarePerformanceEnergyPerformancePreference:
        hardwarePerformanceEnergyPerformancePreference
          && other.hardwarePerformanceEnergyPerformancePreference,
      hardwarePerformancePackageRequest:
        hardwarePerformancePackageRequest && other.hardwarePerformancePackageRequest,
      hardwarePerformanceHighestChange:
        hardwarePerformanceHighestChange && other.hardwarePerformanceHighestChange,
      hardwarePerformancePECIOverride:
        hardwarePerformancePECIOverride && other.hardwarePerformancePECIOverride,
      flexibleHardwarePerformance:
        flexibleHardwarePerformance && other.flexibleHardwarePerformance,
      fastHardwarePerformanceRequest:
        fastHardwarePerformanceRequest && other.fastHardwarePerformanceRequest,
      hardwarePerformanceRequestIgnoresIdle:
        hardwarePerformanceRequestIgnoresIdle && other.hardwarePerformanceRequestIgnoresIdle,
      hardwarePerformanceControl: hardwarePerformanceControl && other.hardwarePerformanceControl,
      energyPerformanceBias: energyPerformanceBias && other.energyPerformanceBias,
      hardwareDutyCycle: hardwareDutyCycle && other.hardwareDutyCycle,
      softwareClockModulation: softwareClockModulation && other.softwareClockModulation)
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

/// Read IA32_HWP_CAPABILITIES after positive base-HWP evidence. Nil means the
/// register is unavailable or its reserved upper half is nonzero. The dynamic
/// guaranteed/most-efficient values are a point-in-time machine sample, never
/// a frequency table or a guarantee about a later window.
@_semantics("tarwin.context.any")
public func x64ReadHardwarePerformanceCapabilities<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceCapabilities? {
  guard features.hardwarePerformanceStates else { return nil }
  return X64HardwarePerformanceCapabilities(
    msr: registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceCapabilities))
}

/// The four per-logical-processor byte fields of IA32_HWP_REQUEST. A desired
/// level of zero is the architecture's autonomous-selection encoding; whether
/// policy uses autonomous selection is power composition's decision, not a
/// malformed machine word.
public struct X64HardwarePerformanceRequest: Equatable, Sendable {
  /// The architecture's initial request: minimum one, maximum 0xff,
  /// autonomous desired performance zero and balanced energy/performance
  /// preference 0x80. Unsupported optional fields ignore their writes, so
  /// this exact value is also the control-free package handoff.
  public static let architecturalInitial = Self(
    minimumPerformance: 1, maximumPerformance: 0xff, desiredPerformance: 0,
    energyPerformancePreference: 0x80)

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

/// Whether IA32_HWP_REQUEST carries machine state outside the fields the
/// CPU enumerates. Bit 42 is always architectural package-control state;
/// activity-window, energy/performance-preference and flexible valid-bit
/// fields are optional. Bits 58...43 are reserved in every machine.
@_semantics("tarwin.context.any")
func x64HardwarePerformanceRequestHasMalformedState(
  _ msr: UInt64,
  features: X64FrequencyControlFeatures
) -> Bool {
  if features.flexibleHardwarePerformance {
    guard msr & 0x07ff_f800_0000_0000 == 0 else { return true }
  } else {
    guard msr & 0xffff_f800_0000_0000 == 0 else { return true }
  }
  if !features.hardwarePerformanceActivityWindow, msr & (UInt64(0x3ff) << 32) != 0 {
    return true
  }
  if !features.hardwarePerformanceEnergyPerformancePreference, msr & 0xff00_0000 != 0 {
    return true
  }
  return false
}

/// Exactly how an HWP request publication ended.
public enum X64HardwarePerformanceWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case energyPerformancePreferenceUnavailable
  case malformed
  case publicationFailed
}

/// Publish one IA32_HWP_REQUEST on the calling CPU. The low 32 bits are the
/// architectural per-processor request; legitimate upper control state,
/// including any optional activity window, package selector and flexible
/// valid bits, is preserved with read-merge-write. Reserved bits 58...43
/// must already be zero, unsupported activity-window and valid-bit fields
/// must read zero, and a nonzero energy/performance preference requires its
/// CPUID evidence. Publication is proven only for the request bits Tarwin
/// wrote. No frequency or performance-level policy is imposed here.
@_semantics("tarwin.context.any")
public func x64WriteHardwarePerformanceRequest<R: X64FrequencyControlRegisters>(
  _ request: X64HardwarePerformanceRequest,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceWriteOutcome {
  guard features.hardwarePerformanceStates else { return .unavailable }
  if request.energyPerformancePreference != 0
    && !features.hardwarePerformanceEnergyPerformancePreference
  { return .energyPerformancePreferenceUnavailable }
  let before = registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceRequest)
  guard !x64HardwarePerformanceRequestHasMalformedState(before, features: features)
  else { return .malformed }
  let value = before & 0xffff_ffff_0000_0000 | request.encoded
  registers.writeMSR(X64FrequencyControlMSR.hardwarePerformanceRequest, value)
  let after = registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceRequest)
  return after & 0xffff_ffff == value & 0xffff_ffff ? .written : .publicationFailed
}

/// The raw ten-bit autonomous activity-window field of IA32_HWP_REQUEST.
/// This type deliberately preserves the architectural encoding rather than
/// interpreting its unit or rounding policy: firmware `_CPC` evidence and
/// power composition own that meaning. Bits outside the ten-bit field are
/// never machine input.
public struct X64HardwarePerformanceActivityWindow: Equatable, Sendable {
  public let rawValue: UInt16

  /// Nil when `rawValue` does not fit the architectural ten-bit field.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt16) {
    guard rawValue < 1_024 else { return nil }
    self.rawValue = rawValue
  }

  /// Decode exactly bits 41...32 of an IA32_HWP_REQUEST image.
  @_semantics("tarwin.context.any")
  public init?(requestMSR msr: UInt64) {
    self.init(rawValue: UInt16((msr >> 32) & 0x3ff))
  }

  /// The field's positioned bits in IA32_HWP_REQUEST.
  @_semantics("tarwin.context.any")
  public var positioned: UInt64 { UInt64(rawValue) << 32 }
}

/// The five flexible-HWP valid bits of IA32_HWP_REQUEST. When package
/// control selects IA32_HWP_REQUEST_PKG, a set valid bit keeps the matching
/// field at this logical processor's value; a clear bit derives it from the
/// package request. These bits exist only with CPUID leaf six EAX bit 17.
public struct X64HardwarePerformanceValidFields: Equatable, Sendable {
  public let activityWindow: Bool
  public let energyPerformancePreference: Bool
  public let desiredPerformance: Bool
  public let maximumPerformance: Bool
  public let minimumPerformance: Bool

  /// Every field derived from the package request, the architectural reset
  /// valid-bit state.
  public static let none = Self()
  /// Every field overridden by this logical processor's request.
  public static let all = Self(
    activityWindow: true, energyPerformancePreference: true,
    desiredPerformance: true, maximumPerformance: true, minimumPerformance: true)

  @_semantics("tarwin.context.any")
  public init(
    activityWindow: Bool = false,
    energyPerformancePreference: Bool = false,
    desiredPerformance: Bool = false,
    maximumPerformance: Bool = false,
    minimumPerformance: Bool = false
  ) {
    self.activityWindow = activityWindow
    self.energyPerformancePreference = energyPerformancePreference
    self.desiredPerformance = desiredPerformance
    self.maximumPerformance = maximumPerformance
    self.minimumPerformance = minimumPerformance
  }

  /// Decode exactly bits 63...59 of an IA32_HWP_REQUEST image.
  @_semantics("tarwin.context.any")
  public init(msr: UInt64) {
    self.init(
      activityWindow: msr & (UInt64(1) << 59) != 0,
      energyPerformancePreference: msr & (UInt64(1) << 60) != 0,
      desiredPerformance: msr & (UInt64(1) << 61) != 0,
      maximumPerformance: msr & (UInt64(1) << 62) != 0,
      minimumPerformance: msr & (UInt64(1) << 63) != 0)
  }

  /// The exact positioned valid bits. Bits 58...43 remain reserved zero.
  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    (activityWindow ? UInt64(1) << 59 : 0)
      | (energyPerformancePreference ? UInt64(1) << 60 : 0)
      | (desiredPerformance ? UInt64(1) << 61 : 0)
      | (maximumPerformance ? UInt64(1) << 62 : 0)
      | (minimumPerformance ? UInt64(1) << 63 : 0)
  }

  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { encoded == 0 }
}

/// The complete HWP request-control surface Tarwin publishes in one logical
/// processor request: the low performance/energy bytes, optional autonomous
/// activity window, IA32_HWP_REQUEST bit 42 (the package-control selector)
/// and the flexible-HWP valid bits. The package selector is architectural
/// base-HWP state; the activity window and valid bits are optional CPUID
/// evidence. No `_CPC` conversion, autonomous-selection policy or
/// package/thread precedence policy is encoded in this type.
public struct X64HardwarePerformanceControlRequest: Equatable, Sendable {
  public let performance: X64HardwarePerformanceRequest
  public let activityWindow: X64HardwarePerformanceActivityWindow?
  public let packageControl: Bool
  public let validFields: X64HardwarePerformanceValidFields

  @_semantics("tarwin.context.any")
  public init(
    performance: X64HardwarePerformanceRequest,
    activityWindow: X64HardwarePerformanceActivityWindow? = nil,
    packageControl: Bool = false,
    validFields: X64HardwarePerformanceValidFields = .none
  ) {
    self.performance = performance
    self.activityWindow = activityWindow
    self.packageControl = packageControl
    self.validFields = validFields
  }

  /// Decode the architectural control bits of an IA32_HWP_REQUEST image.
  /// Bits 58...43 are reserved and are not decoded as control state.
  @_semantics("tarwin.context.any")
  public init(msr: UInt64) {
    performance = X64HardwarePerformanceRequest(msr: msr)
    activityWindow = X64HardwarePerformanceActivityWindow(requestMSR: msr)
    packageControl = msr & (UInt64(1) << 42) != 0
    validFields = X64HardwarePerformanceValidFields(msr: msr)
  }
}

/// Read the exact IA32_HWP_REQUEST control surface after positive base-HWP
/// evidence. Unsupported optional fields are absent from the result rather
/// than surfaced as usable zero-valued controls; any nonzero unsupported or
/// reserved machine state makes the read fail closed with nil.
@_semantics("tarwin.context.any")
public func x64ReadHardwarePerformanceControlRequest<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceControlRequest? {
  guard features.hardwarePerformanceStates else { return nil }
  let msr = registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceRequest)
  guard !x64HardwarePerformanceRequestHasMalformedState(msr, features: features)
  else { return nil }
  return X64HardwarePerformanceControlRequest(
    performance: X64HardwarePerformanceRequest(msr: msr),
    activityWindow: features.hardwarePerformanceActivityWindow
      ? X64HardwarePerformanceActivityWindow(requestMSR: msr) : nil,
    packageControl: msr & (UInt64(1) << 42) != 0,
    validFields: features.flexibleHardwarePerformance
      ? X64HardwarePerformanceValidFields(msr: msr) : .none)
}

/// Exactly how an extended IA32_HWP_REQUEST publication ended.
public enum X64HardwarePerformanceControlWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case activityWindowUnavailable
  case energyPerformancePreferenceUnavailable
  case validFieldsUnavailable
  case malformed
  case publicationFailed
}

/// Publish the low request bytes, optional activity-window/package-control
/// state and flexible valid bits of IA32_HWP_REQUEST on the calling CPU in
/// one read-merge-write. A non-nil activity window requires positive CPUID
/// evidence before any MSR access; a nil window preserves the machine's
/// current field exactly. Bits 58...43 are architectural reserved-zero state
/// and are never copied into a write; when flexible HWP is absent, bits
/// 63...59 must also read zero because unsupported fields read as zero.
/// Publication is proven only for the bits this operation owns.
@_semantics("tarwin.context.any")
public func x64WriteHardwarePerformanceControlRequest<R: X64FrequencyControlRegisters>(
  _ request: X64HardwarePerformanceControlRequest,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceControlWriteOutcome {
  guard features.hardwarePerformanceStates else { return .unavailable }
  if request.activityWindow != nil && !features.hardwarePerformanceActivityWindow {
    return .activityWindowUnavailable
  }
  if !request.validFields.isEmpty && !features.flexibleHardwarePerformance {
    return .validFieldsUnavailable
  }
  if request.performance.energyPerformancePreference != 0
    && !features.hardwarePerformanceEnergyPerformancePreference
  { return .energyPerformancePreferenceUnavailable }
  let msr = X64FrequencyControlMSR.hardwarePerformanceRequest
  let before = registers.readMSR(msr)
  guard !x64HardwarePerformanceRequestHasMalformedState(before, features: features)
  else { return .malformed }
  var value = before & 0xffff_ffff_0000_0000 | request.performance.encoded
  value &= ~(UInt64(1) << 42)
  if request.packageControl { value |= UInt64(1) << 42 }
  if let activityWindow = request.activityWindow {
    value &= ~(UInt64(0x3ff) << 32)
    value |= activityWindow.positioned
  }
  if features.flexibleHardwarePerformance {
    value &= ~(UInt64(0x1f) << 59)
    value |= request.validFields.encoded
  }
  registers.writeMSR(msr, value)
  let after = registers.readMSR(msr)
  var ownedMask = UInt64(0xffff_ffff) | UInt64(1) << 42
  if request.activityWindow != nil { ownedMask |= UInt64(0x3ff) << 32 }
  if features.flexibleHardwarePerformance { ownedMask |= UInt64(0x1f) << 59 }
  return after & ownedMask == value & ownedMask ? .written : .publicationFailed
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


#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's frequency-control CPUID evidence. Missing basic
  /// or extended leaves contribute zero, so a feature bit cannot be
  /// manufactured from an absent leaf. GenuineIntel uses the Intel leaf-six
  /// contract; AuthenticAMD and HygonGenuine use the AMD extended power
  /// leaves; every other vendor has no admitted frequency-control mechanism.
  /// The read is independent leaf evidence, not a machine-wide decision: SMP
  /// composition must still intersect the per-CPU results it chooses to use
  /// machine-wide.
  // Invariant: Each row is a local four-word InlineArray alive for its whole
  // closure, bound to UInt32 exactly once; x64ReadCPUID writes exactly those
  // four aligned words and the copied tuple is the only escaping evidence.
  @_semantics("tarwin.context.any")
  public func x64ProbeFrequencyControlFeatures() -> X64FrequencyControlFeatures {
    @_semantics("tarwin.context.any")
    func leaf(_ number: UInt32) -> (UInt32, UInt32, UInt32, UInt32) {
      var row = InlineArray<4, UInt32>(repeating: 0)
      var values = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
      withUnsafeMutableBytes(of: &row) { raw in
        let words = unsafe raw.bindMemory(to: UInt32.self)
        if unsafe x64ReadCPUID(leaf: number, subleaf: 0, into: words) {
          values = (unsafe words[0], unsafe words[1], unsafe words[2], unsafe words[3])
        }
      }
      return values
    }

    let leaf0 = leaf(0)
    let leaf1 = leaf0.0 >= 1 ? leaf(1) : (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
    let leaf6 = leaf0.0 >= 6 ? leaf(6) : (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
    let extended0 = leaf(0x8000_0000)
    let power = extended0.0 >= 0x8000_0007
      ? leaf(0x8000_0007) : (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
    let extended = extended0.0 >= 0x8000_0008
      ? leaf(0x8000_0008) : (UInt32(0), UInt32(0), UInt32(0), UInt32(0))

    let genuineIntel = leaf0.1 == 0x756e_6547 && leaf0.3 == 0x4965_6e69
      && leaf0.2 == 0x6c65_746e
    let authenticAMD = leaf0.1 == 0x6874_7541 && leaf0.3 == 0x6974_6e65
      && leaf0.2 == 0x444d_4163
    let hygon = leaf0.1 == 0x6f67_7948 && leaf0.3 == 0x6e65_476e
      && leaf0.2 == 0x656e_6975
    if genuineIntel {
      return X64FrequencyControlFeatures(
        vendor: .intel,
        leaf1ECX: leaf1.2,
        leaf6EAX: leaf6.0,
        leaf6ECX: leaf6.2,
        powerEDX: 0,
        extendedEBX: 0,
        leaf1EDX: leaf1.3)
    }
    if authenticAMD || hygon {
      return X64FrequencyControlFeatures(
        vendor: .amd,
        leaf1ECX: leaf1.2,
        leaf6EAX: leaf6.0,
        leaf6ECX: leaf6.2,
        powerEDX: power.3,
        extendedEBX: extended.1,
        leaf1EDX: leaf1.3)
    }
    return X64FrequencyControlFeatures(
      speedStep: false,
      hardwarePerformanceStates: false,
      frequencyFeedbackCounters: false,
      amdPStateControl: false,
      amdCollaborativePerformance: false)
  }
#endif

/// Exactly how the write-once Intel HWP enable transition ended.
public enum X64HardwarePerformanceEnableOutcome: Equatable, Sendable {
  case alreadyEnabled
  case enabled
  case unavailable
  case malformed
  case publicationFailed
}

/// Enable Intel hardware-controlled performance states on the calling package
/// by publishing IA32_PM_ENABLE.HWP_ENABLE. Positive CPUID evidence is
/// required before either access. The bit is write-once until hardware reset;
/// this operation therefore has no disable form and never tries to revoke
/// another composition's enable. Bits 63...1 are architectural reserved-zero
/// state, not unrelated mutable ownership: nonzero state is malformed and is
/// never copied back into the write-once publication.
@_semantics("tarwin.context.any")
public func x64EnableHardwarePerformance<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceEnableOutcome {
  guard features.hardwarePerformanceStates else { return .unavailable }
  let msr = X64FrequencyControlMSR.hardwarePerformanceEnable
  let before = registers.readMSR(msr)
  guard before & ~UInt64(1) == 0 else { return .malformed }
  guard before & 1 == 0 else { return .alreadyEnabled }
  registers.writeMSR(msr, 1)
  return registers.readMSR(msr) == 1 ? .enabled : .publicationFailed
}

/// The complete control surface of IA32_HWP_REQUEST_PKG: the low 32-bit
/// performance request and, when CPUID leaf six EAX bit 9 enumerates it, the
/// activity window. The package register has neither Package_Control nor the
/// flexible-HWP valid bits; bits 63...42 are reserved zero.
public struct X64HardwarePerformancePackageRequestControl: Equatable, Sendable {
  public let performance: X64HardwarePerformanceRequest
  public let activityWindow: X64HardwarePerformanceActivityWindow?

  @_semantics("tarwin.context.any")
  public init(
    performance: X64HardwarePerformanceRequest,
    activityWindow: X64HardwarePerformanceActivityWindow? = nil
  ) {
    self.performance = performance
    self.activityWindow = activityWindow
  }
}

/// Read the exact IA32_HWP_REQUEST_PKG control surface after positive HWP
/// and package-request evidence. An unsupported activity window is absent
/// rather than surfaced as a usable zero-valued control; nonzero unsupported
/// or reserved machine state fails closed with nil.
@_semantics("tarwin.context.any")
public func x64ReadHardwarePerformancePackageRequest<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformancePackageRequestControl? {
  guard features.hardwarePerformanceStates, features.hardwarePerformancePackageRequest
  else { return nil }
  let msr = registers.readMSR(X64FrequencyControlMSR.hardwarePerformancePackageRequest)
  guard msr & 0xffff_fc00_0000_0000 == 0 else { return nil }
  if !features.hardwarePerformanceActivityWindow, msr & (UInt64(0x3ff) << 32) != 0 {
    return nil
  }
  if !features.hardwarePerformanceEnergyPerformancePreference, msr & 0xff00_0000 != 0 {
    return nil
  }
  return X64HardwarePerformancePackageRequestControl(
    performance: X64HardwarePerformanceRequest(msr: msr),
    activityWindow: features.hardwarePerformanceActivityWindow
      ? X64HardwarePerformanceActivityWindow(requestMSR: msr) : nil)
}

/// Exactly how an IA32_HWP_REQUEST_PKG publication ended.
public enum X64HardwarePerformancePackageWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case activityWindowUnavailable
  case energyPerformancePreferenceUnavailable
  case malformed
  case publicationFailed
}

/// Publish one package HWP request on the calling CPU. Positive evidence for
/// both the HWP base registers and the package register is required. Bits
/// 63...42 are architectural reserved-zero state, not unrelated mutable
/// ownership: nonzero state is malformed and is never copied into the write.
/// A nil activity window preserves the existing implemented field so an
/// operation that changes only performance does not erase independent package
/// policy; a non-nil window is exact control and requires CPUID evidence. No
/// package/thread precedence policy is chosen here: IA32_HWP_CTL and the
/// per-thread package-control bit are separate machine composition.
@_semantics("tarwin.context.any")
public func x64WriteHardwarePerformancePackageRequest<R: X64FrequencyControlRegisters>(
  _ request: X64HardwarePerformancePackageRequestControl,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformancePackageWriteOutcome {
  guard features.hardwarePerformanceStates, features.hardwarePerformancePackageRequest
  else { return .unavailable }
  if request.activityWindow != nil && !features.hardwarePerformanceActivityWindow {
    return .activityWindowUnavailable
  }
  if request.performance.energyPerformancePreference != 0
    && !features.hardwarePerformanceEnergyPerformancePreference
  { return .energyPerformancePreferenceUnavailable }
  let msr = X64FrequencyControlMSR.hardwarePerformancePackageRequest
  let before = registers.readMSR(msr)
  // Bits 63...42 do not exist in the package request and must read zero.
  guard before & 0xffff_fc00_0000_0000 == 0 else { return .malformed }
  if !features.hardwarePerformanceActivityWindow {
    guard before & (UInt64(0x3ff) << 32) == 0 else { return .malformed }
  }
  if !features.hardwarePerformanceEnergyPerformancePreference {
    guard before & 0xff00_0000 == 0 else { return .malformed }
  }
  var value = (before & (UInt64(0x3ff) << 32)) | request.performance.encoded
  if let activityWindow = request.activityWindow {
    value &= ~(UInt64(0x3ff) << 32)
    value |= activityWindow.positioned
  }
  registers.writeMSR(msr, value)
  let after = registers.readMSR(msr)
  var ownedMask = UInt64(0xffff_ffff)
  if request.activityWindow != nil { ownedMask |= UInt64(0x3ff) << 32 }
  return after & ownedMask == value & ownedMask && after & 0xffff_fc00_0000_0000 == 0
    ? .written : .publicationFailed
}

/// Exact IA32_HWP_PECI_REQUEST_INFO state. The embedded controller writes
/// this package-scope register; CPU software can only read it. The three
/// values are present whether or not their override bits are set, so they are
/// exposed as exact machine evidence rather than as effective HWP policy. The
/// resolution of package, logical-processor and PECI requests remains the
/// architecture's hierarchy and is not recomputed here.
public struct X64HardwarePerformancePECIRequestInfo: Equatable, Sendable {
  public let minimumPerformance: UInt8
  public let maximumPerformance: UInt8
  public let energyPerformancePreference: UInt8
  public let minimumOverride: Bool
  public let maximumOverride: Bool
  public let energyPerformancePreferenceOverride: Bool

  @_semantics("tarwin.context.any")
  public init(
    minimumPerformance: UInt8,
    maximumPerformance: UInt8,
    energyPerformancePreference: UInt8,
    minimumOverride: Bool,
    maximumOverride: Bool,
    energyPerformancePreferenceOverride: Bool
  ) {
    self.minimumPerformance = minimumPerformance
    self.maximumPerformance = maximumPerformance
    self.energyPerformancePreference = energyPerformancePreference
    self.minimumOverride = minimumOverride
    self.maximumOverride = maximumOverride
    self.energyPerformancePreferenceOverride = energyPerformancePreferenceOverride
  }

  /// Decode the exact read-only architectural image. Nil means a reserved
  /// field is nonzero: bits 23...16, bits 59...32 or bit 61 are all reserved
  /// zero. Bits 60, 62 and 63 are the architectural override indications.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & 0x00ff_0000 == 0,
      msr & 0x0fff_ffff_0000_0000 == 0,
      msr & (UInt64(1) << 61) == 0
    else { return nil }
    self.init(
      minimumPerformance: UInt8(msr & 0xff),
      maximumPerformance: UInt8((msr >> 8) & 0xff),
      energyPerformancePreference: UInt8((msr >> 24) & 0xff),
      minimumOverride: msr & (UInt64(1) << 63) != 0,
      maximumOverride: msr & (UInt64(1) << 62) != 0,
      energyPerformancePreferenceOverride: msr & (UInt64(1) << 60) != 0)
  }
}

/// Read the package's PECI HWP override record after positive CPUID evidence
/// for both HWP and PECI override. Nil means unavailable or malformed reserved
/// machine state. The register is never written by this architecture surface:
/// it belongs to the platform's embedded controller.
@_semantics("tarwin.context.any")
public func x64ReadHardwarePerformancePECIRequestInfo<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformancePECIRequestInfo? {
  guard features.hardwarePerformanceStates, features.hardwarePerformancePECIOverride
  else { return nil }
  return X64HardwarePerformancePECIRequestInfo(
    msr: registers.readMSR(X64FrequencyControlMSR.hardwarePerformancePECIRequestInfo))
}

/// The architectural interrupt enables of IA32_HWP_INTERRUPT. Both events
/// are delivered through the thermal interrupt vector; this type owns only
/// the HWP enable bits, never the local-APIC vector or thermal interrupt
/// handler routing.
public struct X64HardwarePerformanceInterruptControl: Equatable, Sendable {
  public let guaranteedPerformanceChange: Bool
  public let minimumExcursion: Bool
  /// Notification of Highest_Performance changes, implemented only with
  /// CPUID leaf six EAX bit 15.
  public let highestPerformanceChange: Bool
  /// Notification of PECI override entry and exit, implemented only with
  /// CPUID leaf six EAX bit 16.
  public let peciOverride: Bool

  @_semantics("tarwin.context.any")
  public init(
    guaranteedPerformanceChange: Bool,
    minimumExcursion: Bool,
    highestPerformanceChange: Bool = false,
    peciOverride: Bool = false
  ) {
    self.guaranteedPerformanceChange = guaranteedPerformanceChange
    self.minimumExcursion = minimumExcursion
    self.highestPerformanceChange = highestPerformanceChange
    self.peciOverride = peciOverride
  }

  /// The exact architectural low four bits. All other bits are reserved and
  /// are never written by this type.
  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    (guaranteedPerformanceChange ? 1 : 0)
      | (minimumExcursion ? 2 : 0)
      | (highestPerformanceChange ? 4 : 0)
      | (peciOverride ? 8 : 0)
  }

  /// Decode an interrupt-control image. Nil means reserved bits are nonzero;
  /// they are malformed machine evidence, not extra enables. Whether bits two
  /// and three are implemented is separate CPUID evidence.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & ~UInt64(0xf) == 0 else { return nil }
    self.init(
      guaranteedPerformanceChange: msr & 1 != 0,
      minimumExcursion: msr & 2 != 0,
      highestPerformanceChange: msr & 4 != 0,
      peciOverride: msr & 8 != 0)
  }
}

/// Read IA32_HWP_INTERRUPT only after positive CPUID evidence for both the
/// HWP base registers and the interrupt register. Nil means unavailable or
/// malformed reserved machine state.
@_semantics("tarwin.context.any")
public func x64ReadHardwarePerformanceInterruptControl<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceInterruptControl? {
  guard features.hardwarePerformanceStates, features.hardwarePerformanceInterrupt
  else { return nil }
  return X64HardwarePerformanceInterruptControl(
    msr: registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceInterrupt))
}

/// Exactly how an IA32_HWP_INTERRUPT publication ended.
public enum X64HardwarePerformanceInterruptWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish exact HWP notification enables on the calling CPU. The write is
/// exact rather than read-merge-write because every bit outside the four
/// architectural enables is reserved zero. Publication is proven against the
/// complete machine image; thermal-LVT routing is deliberately outside this file.
@_semantics("tarwin.context.any")
public func x64WriteHardwarePerformanceInterruptControl<
  R: X64FrequencyControlRegisters
>(
  _ control: X64HardwarePerformanceInterruptControl,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceInterruptWriteOutcome {
  guard features.hardwarePerformanceStates, features.hardwarePerformanceInterrupt
  else { return .unavailable }
  guard !control.highestPerformanceChange || features.hardwarePerformanceHighestChange,
    !control.peciOverride || features.hardwarePerformancePECIOverride
  else { return .unavailable }
  let msr = X64FrequencyControlMSR.hardwarePerformanceInterrupt
  registers.writeMSR(msr, control.encoded)
  return registers.readMSR(msr) == control.encoded ? .written : .publicationFailed
}

/// The architectural RWC0 event bits of IA32_HWP_STATUS. Bit zero is a
/// guaranteed-performance change, bit two an excursion below the requested
/// minimum, bit three a highest-performance change, and bits four/five PECI
/// override entry/exit. Bit one and bits 63...6 are reserved zero. These are
/// hardware-set event facts only; the thermal-status reasons for a guarantee
/// change or minimum excursion belong to the separate thermal evidence file.
public struct X64HardwarePerformanceFeedbackState: Equatable, Sendable {
  public let guaranteedPerformanceChange: Bool
  public let minimumExcursion: Bool
  public let highestPerformanceChange: Bool
  public let peciOverrideEntry: Bool
  public let peciOverrideExit: Bool

  @_semantics("tarwin.context.any")
  public init(
    guaranteedPerformanceChange: Bool = false,
    minimumExcursion: Bool = false,
    highestPerformanceChange: Bool = false,
    peciOverrideEntry: Bool = false,
    peciOverrideExit: Bool = false
  ) {
    self.guaranteedPerformanceChange = guaranteedPerformanceChange
    self.minimumExcursion = minimumExcursion
    self.highestPerformanceChange = highestPerformanceChange
    self.peciOverrideEntry = peciOverrideEntry
    self.peciOverrideExit = peciOverrideExit
  }

  /// Decode exact event state. Nil means any reserved bit is nonzero; such a
  /// machine image is not partially usable feedback evidence.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & ~UInt64(0x3d) == 0 else { return nil }
    self.init(
      guaranteedPerformanceChange: msr & 1 != 0,
      minimumExcursion: msr & 4 != 0,
      highestPerformanceChange: msr & 8 != 0,
      peciOverrideEntry: msr & 0x10 != 0,
      peciOverrideExit: msr & 0x20 != 0)
  }
}

/// Read and decode IA32_HWP_STATUS on the calling CPU after positive base-HWP
/// evidence. Nil means the register is unavailable or reserved machine state
/// is nonzero. Hardware may set another event after this sample; the type is
/// exact point-in-time evidence, not a latch owned by software.
@_semantics("tarwin.context.any")
public func x64ReadHardwarePerformanceFeedback<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformanceFeedbackState? {
  guard features.hardwarePerformanceStates else { return nil }
  return X64HardwarePerformanceFeedbackState(
    msr: registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceStatus))
}

/// Clear every IA32_HWP_STATUS feedback bit with one exact-zero write. The
/// bits are hardware-set RWC0 notification state, so readback is not used as
/// publication evidence: hardware may legitimately set another feedback bit
/// between the write and a later read. False is only the pre-access refusal
/// when the CPU lacks the HWP base registers.
@_semantics("tarwin.context.any")
public func x64ClearHardwarePerformanceFeedback<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> Bool {
  guard features.hardwarePerformanceStates else { return false }
  registers.writeMSR(X64FrequencyControlMSR.hardwarePerformanceStatus, 0)
  return true
}

/// Exactly how an IA32_HWP_CTL package-polarity publication ended.
public enum X64HardwarePerformancePolarityWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case inaccessibleUntilHardwarePerformanceEnabled
  case publicationFailed
}

/// Publish IA32_HWP_CTL's package-control polarity on the calling CPU. Bit
/// zero reverses the meaning of IA32_HWP_REQUEST's package-control bit. The
/// MSR is accessible only after the write-once HWP enable is active, so this
/// operation proves that access contract before touching the control. Upper
/// bits are preserved because implementations may extend the control; only
/// the polarity bit is owned and read back.
@_semantics("tarwin.context.any")
public func x64WriteHardwarePerformancePackageControlPolarity<
  R: X64FrequencyControlRegisters
>(
  reversed: Bool,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwarePerformancePolarityWriteOutcome {
  guard features.hardwarePerformanceStates, features.hardwarePerformanceControl
  else { return .unavailable }
  guard registers.readMSR(X64FrequencyControlMSR.hardwarePerformanceEnable) & 1 != 0
  else { return .inaccessibleUntilHardwarePerformanceEnabled }
  let msr = X64FrequencyControlMSR.hardwarePerformanceControl
  let before = registers.readMSR(msr)
  let value = reversed ? before | 1 : before & ~UInt64(1)
  registers.writeMSR(msr, value)
  return registers.readMSR(msr) & 1 == (reversed ? 1 : 0) ? .written : .publicationFailed
}

/// IA32_ENERGY_PERF_BIAS policy evidence. Bits zero through three are the
/// architectural preference value; every other bit is reserved zero.
public struct X64EnergyPerformanceBias: Equatable, Sendable {
  public let policy: UInt8

  /// Nil when `policy` does not fit the architectural four-bit field.
  @_semantics("tarwin.context.any")
  public init?(policy: UInt8) {
    guard policy < 16 else { return nil }
    self.policy = policy
  }

  /// Decode one MSR image. Nil means reserved bits are nonzero.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & ~UInt64(0xf) == 0 else { return nil }
    policy = UInt8(msr & 0xf)
  }

  @_semantics("tarwin.context.any")
  public var encoded: UInt64 { UInt64(policy) }
}

/// Read IA32_ENERGY_PERF_BIAS only after positive CPUID evidence. Nil means
/// either the mechanism is unavailable or reserved machine state is nonzero.
@_semantics("tarwin.context.any")
public func x64ReadEnergyPerformanceBias<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64EnergyPerformanceBias? {
  guard features.energyPerformanceBias else { return nil }
  return X64EnergyPerformanceBias(
    msr: registers.readMSR(X64FrequencyControlMSR.energyPerformanceBias))
}

/// Exactly how an IA32_ENERGY_PERF_BIAS publication ended.
public enum X64EnergyPerformanceBiasWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish the architectural four-bit energy/performance bias exactly. The
/// write is exact rather than read-merge-write because every bit above the
/// low nibble is reserved zero. This is machine control only; how power
/// policy chooses the bias remains composition input.
@_semantics("tarwin.context.any")
public func x64WriteEnergyPerformanceBias<R: X64FrequencyControlRegisters>(
  _ bias: X64EnergyPerformanceBias,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64EnergyPerformanceBiasWriteOutcome {
  guard features.energyPerformanceBias else { return .unavailable }
  let msr = X64FrequencyControlMSR.energyPerformanceBias
  registers.writeMSR(msr, bias.encoded)
  return registers.readMSR(msr) == bias.encoded ? .written : .publicationFailed
}

/// Exactly how an IA32_PKG_HDC_CTL publication ended.
public enum X64HardwareDutyCyclePackageOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish package hardware duty-cycle enable state on the calling CPU. The
/// architectural control is exact zero when disabled and one when enabled;
/// reserved bits are never preserved because nonzero reserved state is not a
/// Tarwin policy input. Readback proves the complete exact-zero/exact-one
/// machine image. This is machine control only: the scheduler/power composition decides when forced duty
/// cycling is legitimate and which logical processors may participate.
@_semantics("tarwin.context.any")
public func x64WriteHardwareDutyCyclePackageControl<R: X64FrequencyControlRegisters>(
  enabled: Bool,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwareDutyCyclePackageOutcome {
  guard features.hardwareDutyCycle else { return .unavailable }
  let msr = X64FrequencyControlMSR.packageHardwareDutyCycleControl
  let value: UInt64 = enabled ? 1 : 0
  registers.writeMSR(msr, value)
  return registers.readMSR(msr) == value ? .written : .publicationFailed
}

/// Read the package hardware duty-cycle enable bit after positive CPUID
/// evidence. Bits above bit zero are implementation/reserved machine state
/// and deliberately not exposed as Tarwin control facts.
@_semantics("tarwin.context.any")
public func x64ReadHardwareDutyCyclePackageControl<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> Bool? {
  guard features.hardwareDutyCycle else { return nil }
  return registers.readMSR(X64FrequencyControlMSR.packageHardwareDutyCycleControl) & 1 != 0
}

/// Exactly how an IA32_PM_CTL1 publication ended.
public enum X64HardwareDutyCycleThreadOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish this logical processor's hardware duty-cycle participation
/// permission. The architectural default is one (`allowed`); zero blocks
/// participation. The write is exact because all other bits are reserved
/// rather than separately owned policy. Readback proves the complete exact
/// machine image.
@_semantics("tarwin.context.any")
public func x64WriteHardwareDutyCycleThreadControl<R: X64FrequencyControlRegisters>(
  allowed: Bool,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64HardwareDutyCycleThreadOutcome {
  guard features.hardwareDutyCycle else { return .unavailable }
  let msr = X64FrequencyControlMSR.hardwareDutyCycleThreadControl
  let value: UInt64 = allowed ? 1 : 0
  registers.writeMSR(msr, value)
  return registers.readMSR(msr) == value ? .written : .publicationFailed
}

/// Read this logical processor's hardware duty-cycle participation permission
/// after positive CPUID evidence. Bits above bit zero are not Tarwin control
/// facts.
@_semantics("tarwin.context.any")
public func x64ReadHardwareDutyCycleThreadControl<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> Bool? {
  guard features.hardwareDutyCycle else { return nil }
  return registers.readMSR(X64FrequencyControlMSR.hardwareDutyCycleThreadControl) & 1 != 0
}

/// Read IA32_THREAD_STALL on this logical processor after positive HDC CPUID
/// evidence. The raw counter is exact architecture evidence: it is the number
/// of TSC-rate cycles accumulated in HDC forced idle since reset, updated only
/// after each forced-idle exit. Zero is ambiguous evidence (no HDC service or
/// no exit yet) and is deliberately not converted into a duration or idle
/// percentage here.
@_semantics("tarwin.context.any")
public func x64ReadHardwareDutyCycleThreadStall<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> UInt64? {
  guard features.hardwareDutyCycle else { return nil }
  return registers.readMSR(X64FrequencyControlMSR.hardwareDutyCycleThreadStall)
}

/// Legacy IA32_CLOCK_MODULATION control. Bit four is the enable and bits
/// three through one are the duty-cycle encoding; bit zero belongs to the
/// extended-modulation form and is outside this legacy control surface.
/// Disabled is exact zero, the architecture's control-free handoff.
public struct X64SoftwareClockModulationControl: Equatable, Sendable {
  public let enabled: Bool
  /// The architectural duty-cycle encoding when enabled. Disabled control has
  /// duty encoding zero so no hidden throttling policy is carried in the type.
  public let dutyCycle: UInt8

  @_semantics("tarwin.context.any")
  private init(enabled: Bool, dutyCycle: UInt8) {
    self.enabled = enabled
    self.dutyCycle = dutyCycle
  }

  /// The architecture's exact control-free disabled handoff.
  public static let disabled = Self(enabled: false, dutyCycle: 0)

  /// Construct enabled control for an architectural duty-cycle encoding, one
  /// through seven. Nil means the encoding cannot name a valid duty cycle.
  @_semantics("tarwin.context.any")
  public init?(dutyCycle: UInt8) {
    guard (1...7).contains(dutyCycle) else { return nil }
    self.init(enabled: true, dutyCycle: dutyCycle)
  }

  /// Decode a legacy modulation image. Nil means reserved bits outside the
  /// low five-bit control shape are nonzero, the enable is set with a zero
  /// duty encoding, or bit zero's separate extended-modulation control is
  /// present.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & ~UInt64(0x1f) == 0, msr & 1 == 0 else { return nil }
    let enabled = msr & (1 << 4) != 0
    let duty = UInt8((msr >> 1) & 7)
    guard !enabled || duty != 0 else { return nil }
    self.init(enabled: enabled, dutyCycle: duty)
  }

  /// Exact legacy control bits. Disabled is always zero.
  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    enabled ? UInt64(dutyCycle) << 1 | 1 << 4 : 0
  }
}

/// Read IA32_CLOCK_MODULATION only after positive CPUID evidence for the
/// architectural facility. Nil means unavailable or malformed machine state.
@_semantics("tarwin.context.any")
public func x64ReadSoftwareClockModulation<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64SoftwareClockModulationControl? {
  guard features.softwareClockModulation else { return nil }
  return X64SoftwareClockModulationControl(
    msr: registers.readMSR(X64FrequencyControlMSR.clockModulation))
}

/// Exactly how an IA32_CLOCK_MODULATION publication ended.
public enum X64SoftwareClockModulationWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case publicationFailed
}

/// Publish legacy software clock-modulation control exactly on the calling
/// CPU. The write is exact rather than read-merge-write because bits outside
/// the validated low control shape are reserved or a different modulation
/// contract. Readback proves the complete machine image because reserved
/// bits must remain zero. The power or scheduler composition owns the decision to throttle; this operation only
/// performs the architectural machine write.
@_semantics("tarwin.context.any")
public func x64WriteSoftwareClockModulation<R: X64FrequencyControlRegisters>(
  _ control: X64SoftwareClockModulationControl,
  features: X64FrequencyControlFeatures,
  registers: inout R
) -> X64SoftwareClockModulationWriteOutcome {
  guard features.softwareClockModulation else { return .unavailable }
  let msr = X64FrequencyControlMSR.clockModulation
  registers.writeMSR(msr, control.encoded)
  return registers.readMSR(msr) == control.encoded ? .written : .publicationFailed
}

/// Exactly how a bounded drain of posted fast IA32_HWP_REQUEST writes ended.
public enum X64HardwarePerformanceFastWriteDrain: Equatable, Sendable {
  case drained
  case inactive
  case unavailable
  case malformed
  case notDrained
}

/// Drain already posted fast IA32_HWP_REQUEST writes on the calling CPU with
/// a caller-chosen read bound. Fast access is active only when the write-once
/// FAST_UNCORE_MSRS_CTL enable is set. While active, FAST_UNCORE_MSRS_STATUS
/// bit zero means a write remains in transit; bit zero clear is the drain
/// boundary. `inactive` means no fast write can have been posted through the
/// architectural fast path since reset. The operation does not enable fast
/// access and never waits without a finite composition-chosen bound.
@_semantics("tarwin.context.any")
public func x64DrainHardwarePerformanceFastWrites<R: X64FrequencyControlRegisters>(
  features: X64FrequencyControlFeatures,
  pollLimit: UInt32,
  registers: inout R
) -> X64HardwarePerformanceFastWriteDrain {
  guard features.hardwarePerformanceStates, features.fastHardwarePerformanceRequest,
    pollLimit != 0
  else { return .unavailable }
  let control = registers.readMSR(X64FrequencyControlMSR.fastUncoreMSRsControl)
  guard control & ~UInt64(1) == 0 else { return .malformed }
  guard control & 1 != 0 else { return .inactive }
  var remaining = pollLimit
  while remaining != 0 {
    let status = registers.readMSR(X64FrequencyControlMSR.fastUncoreMSRsStatus)
    guard status & ~UInt64(1) == 0 else { return .malformed }
    if status & 1 == 0 {
      return .drained
    }
    remaining -= 1
  }
  return .notDrained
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
