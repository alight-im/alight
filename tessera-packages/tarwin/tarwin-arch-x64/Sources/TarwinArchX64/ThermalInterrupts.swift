/// x64 thermal interrupt generation control (Tarwin §26.4 and §26.5). These
/// MSRs decide whether temperature transitions, threshold crossings, power
/// limitation and package feedback events generate the thermal interrupt;
/// they are interrupt generation ownership, not the thermal sensor evidence
/// in IA32_THERM_STATUS or IA32_PACKAGE_THERM_STATUS and not local-APIC
/// vector routing. This file owns exact feature evidence, bit layout and
/// machine publication. Which notifications power composition wants and how
/// their vectors are routed remain interrupt/power composition.

/// Thermal interrupt control registers. These are intentionally distinct
/// from the status MSRs: status is hardware evidence and is never written
/// through this control surface.
public enum X64ThermalInterruptMSR {
  /// IA32_THERM_INTERRUPT, the logical-processor/core control at MSR 0x19b.
  public static let coreControl: UInt32 = 0x19b
  /// IA32_PACKAGE_THERM_INTERRUPT, the package control at MSR 0x1b2.
  public static let packageControl: UInt32 = 0x1b2
}

/// CPU-local MSR access used by thermal-control operations.
public protocol X64ThermalInterruptRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
}

/// CPUID.06H evidence for thermal interrupt and status registers. The same
/// leaf also enumerates the architectural extensions whose evidence or
/// notification state lives in those registers: HWP performance-excursion
/// reasons, HFI package notification and directed package thermal interrupt
/// acknowledgement.
public struct X64ThermalInterruptFeatures: Equatable, Sendable {
  /// Bit zero: digital thermal sensor facilities, including the core control.
  public let digitalThermalSensor: Bool
  /// Bit four: core power-limit notification status and interrupt control.
  public let powerLimitNotification: Bool
  /// Bit six: package thermal management, including the package control.
  public let packageThermalManagement: Bool
  /// Bit seven: hardware-controlled performance states. When present,
  /// IA32_THERM_STATUS bits 15...12 carry current/cross-domain excursion
  /// evidence rather than being reserved.
  public let hardwareControlledPerformance: Bool
  /// Bit 19: hardware feedback interface, including the package interrupt
  /// enable and the package status update indication.
  public let hardwareFeedbackInterface: Bool
  /// Bit 24: directed package thermal interrupt, including the core interrupt
  /// enable and the package status acknowledgement.
  public let directedPackageThermalInterrupt: Bool
  /// CPUID.06H:EBX[3:0]: how many architectural thermal thresholds exist.
  public let thermalThresholdCount: UInt8

  @_semantics("tarwin.context.any")
  public init(
    digitalThermalSensor: Bool,
    packageThermalManagement: Bool,
    powerLimitNotification: Bool = false,
    hardwareControlledPerformance: Bool = false,
    hardwareFeedbackInterface: Bool = false,
    directedPackageThermalInterrupt: Bool = false,
    thermalThresholdCount: UInt8 = 0
  ) {
    self.digitalThermalSensor = digitalThermalSensor
    self.powerLimitNotification = powerLimitNotification
    self.packageThermalManagement = packageThermalManagement
    self.hardwareControlledPerformance = hardwareControlledPerformance
    self.hardwareFeedbackInterface = hardwareFeedbackInterface
    self.directedPackageThermalInterrupt = directedPackageThermalInterrupt
    self.thermalThresholdCount = thermalThresholdCount
  }

  @_semantics("tarwin.context.any")
  public init(leaf6EAX: UInt32, leaf6EBX: UInt32) {
    digitalThermalSensor = leaf6EAX & 1 != 0
    powerLimitNotification = leaf6EAX & (1 << 4) != 0
    packageThermalManagement = leaf6EAX & (1 << 6) != 0
    hardwareControlledPerformance = leaf6EAX & (1 << 7) != 0
    hardwareFeedbackInterface = leaf6EAX & (1 << 19) != 0
    directedPackageThermalInterrupt = leaf6EAX & (1 << 24) != 0
    thermalThresholdCount = UInt8(leaf6EBX & 0xf)
  }

  /// A machine-wide control surface exists only when every logical processor
  /// enumerates the same architectural mechanism.
  @_semantics("tarwin.context.any")
  public func machineWide(with other: Self) -> Self {
    Self(
      digitalThermalSensor: digitalThermalSensor && other.digitalThermalSensor,
      packageThermalManagement: packageThermalManagement && other.packageThermalManagement,
      powerLimitNotification: powerLimitNotification && other.powerLimitNotification,
      hardwareControlledPerformance:
        hardwareControlledPerformance && other.hardwareControlledPerformance,
      hardwareFeedbackInterface: hardwareFeedbackInterface && other.hardwareFeedbackInterface,
      directedPackageThermalInterrupt:
        directedPackageThermalInterrupt && other.directedPackageThermalInterrupt,
      thermalThresholdCount: min(thermalThresholdCount, other.thermalThresholdCount))
  }
}

/// One architectural thermal threshold control. The seven-bit value is the
/// temperature offset encoding carried beside its enable; this type preserves
/// the exact encoding and does not interpret the platform temperature target.
public struct X64ThermalThresholdControl: Equatable, Sendable {
  public let enabled: Bool
  public let value: UInt8

  /// Nil when `value` does not fit the architectural seven-bit field.
  @_semantics("tarwin.context.any")
  public init?(enabled: Bool, value: UInt8) {
    guard value < 128 else { return nil }
    self.enabled = enabled
    self.value = value
  }

  /// The threshold's exact positioned bits when shifted to bit eight or 16.
  @_semantics("tarwin.context.any")
  public func positioned(shift: UInt8) -> UInt64 {
    UInt64(value) << UInt64(shift) | (enabled ? UInt64(1) << UInt64(shift + 7) : 0)
  }
}

/// The exact writable shape of IA32_THERM_INTERRUPT and the corresponding
/// package control. Bits zero and one are the high/low temperature transition
/// enables, bit two the external PROCHOT# event enable, bit four the critical
/// temperature enable, bits eight through 23 the two threshold value/enable
/// pairs, bit 24 power-limit notification and bit 25 the mechanism-specific
/// event notification (DPTI in the core register and HFI in the package
/// register). Bit three is the core-only FORCEPR# event enable; it is reserved
/// in the package register. Bits five through seven and all bits above 25 are
/// reserved zero.
public struct X64ThermalInterruptControl: Equatable, Sendable {
  public let highTemperature: Bool
  public let lowTemperature: Bool
  public let prochotEvent: Bool
  /// Core FORCEPR# notification. This bit is reserved in the package control
  /// and is never published there.
  public let forceprEvent: Bool
  public let criticalTemperature: Bool
  public let threshold0: X64ThermalThresholdControl
  public let threshold1: X64ThermalThresholdControl
  public let powerLimitNotification: Bool
  /// Core DPTI notification in IA32_THERM_INTERRUPT or package HFI
  /// notification in IA32_PACKAGE_THERM_INTERRUPT, selected by the MSR the
  /// caller publishes. The bit position is architectural; its meaning is not.
  public let mechanismNotification: Bool

  @_semantics("tarwin.context.any")
  public init(
    highTemperature: Bool = false,
    lowTemperature: Bool = false,
    prochotEvent: Bool = false,
    forceprEvent: Bool = false,
    criticalTemperature: Bool = false,
    threshold0: X64ThermalThresholdControl,
    threshold1: X64ThermalThresholdControl,
    powerLimitNotification: Bool = false,
    mechanismNotification: Bool = false
  ) {
    self.highTemperature = highTemperature
    self.lowTemperature = lowTemperature
    self.prochotEvent = prochotEvent
    self.forceprEvent = forceprEvent
    self.criticalTemperature = criticalTemperature
    self.threshold0 = threshold0
    self.threshold1 = threshold1
    self.powerLimitNotification = powerLimitNotification
    self.mechanismNotification = mechanismNotification
  }

  /// The architectural control-free reset handoff: every enable and every
  /// threshold value exactly zero.
  public static let disabled = Self(
    threshold0: X64ThermalThresholdControl(enabled: false, value: 0)!,
    threshold1: X64ThermalThresholdControl(enabled: false, value: 0)!)

  /// Decode one core control MSR image. Nil means any reserved bit outside
  /// the architectural core fields is nonzero.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    self.init(msr: msr, register: .core)
  }

  /// Decode one control MSR image for its architectural register. The core
  /// admits bit three as FORCEPR# control; the package register does not.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64, register: X64ThermalInterruptControlRegister) {
    let validMask: UInt64 = register == .core ? 0x3ff_ff1f : 0x3ff_ff17
    guard msr & ~validMask == 0 else { return nil }
    guard let threshold0 = X64ThermalThresholdControl(
      enabled: msr & (1 << 15) != 0,
      value: UInt8((msr >> 8) & 0x7f)),
      let threshold1 = X64ThermalThresholdControl(
        enabled: msr & (1 << 23) != 0,
        value: UInt8((msr >> 16) & 0x7f))
    else { return nil }
    highTemperature = msr & 1 != 0
    lowTemperature = msr & 2 != 0
    prochotEvent = msr & 4 != 0
    forceprEvent = msr & 8 != 0
    criticalTemperature = msr & 0x10 != 0
    self.threshold0 = threshold0
    self.threshold1 = threshold1
    powerLimitNotification = msr & (UInt64(1) << 24) != 0
    mechanismNotification = msr & (UInt64(1) << 25) != 0
  }

  /// The exact architectural MSR image. Dormant nonzero threshold values are
  /// preserved when their enable is clear because they are part of the exact
  /// control file; composition chooses `.disabled` when transferring or
  /// erasing ownership.
  @_semantics("tarwin.context.any")
  public var encoded: UInt64 {
    (highTemperature ? 1 : 0)
      | (lowTemperature ? 2 : 0)
      | (prochotEvent ? 4 : 0)
      | (forceprEvent ? 8 : 0)
      | (criticalTemperature ? 0x10 : 0)
      | threshold0.positioned(shift: 8)
      | threshold1.positioned(shift: 16)
      | (powerLimitNotification ? UInt64(1) << 24 : 0)
      | (mechanismNotification ? UInt64(1) << 25 : 0)
  }
}

/// Which thermal interrupt control register an operation publishes.
public enum X64ThermalInterruptControlRegister: Equatable, Sendable {
  case core
  case package

  @_semantics("tarwin.context.any")
  public var msr: UInt32 {
    switch self {
    case .core: X64ThermalInterruptMSR.coreControl
    case .package: X64ThermalInterruptMSR.packageControl
    }
  }

  @_semantics("tarwin.context.any")
  public func available(in features: X64ThermalInterruptFeatures) -> Bool {
    switch self {
    case .core: features.digitalThermalSensor
    case .package: features.packageThermalManagement
    }
  }
}

/// Exactly how a thermal interrupt control publication ended.
public enum X64ThermalInterruptWriteOutcome: Equatable, Sendable {
  case written
  case unavailable
  case invalidForRegister
  case publicationFailed
}

/// Publish exact thermal interrupt generation control on the calling CPU or
/// package. The write is exact rather than read-merge-write because every bit
/// outside the architectural control fields is reserved zero; readback proves
/// the complete machine image. This operation deliberately does not expose a
/// partial-enable helper that could preserve unknown interrupt ownership.
@_semantics("tarwin.context.any")
public func x64WriteThermalInterruptControl<R: X64ThermalInterruptRegisters>(
  _ control: X64ThermalInterruptControl,
  to register: X64ThermalInterruptControlRegister,
  features: X64ThermalInterruptFeatures,
  registers: inout R
) -> X64ThermalInterruptWriteOutcome {
  guard register.available(in: features) else { return .unavailable }
  guard !control.forceprEvent || register == .core else { return .invalidForRegister }
  guard !control.powerLimitNotification || features.powerLimitNotification
  else { return .unavailable }
  if control.mechanismNotification {
    switch register {
    case .core:
      guard features.directedPackageThermalInterrupt else { return .unavailable }
    case .package:
      guard features.hardwareFeedbackInterface else { return .unavailable }
    }
  }
  guard !control.threshold0.enabled || features.thermalThresholdCount >= 1,
    !control.threshold1.enabled || features.thermalThresholdCount >= 2
  else { return .unavailable }
  let msr = register.msr
  registers.writeMSR(msr, control.encoded)
  return registers.readMSR(msr) == control.encoded ? .written : .publicationFailed
}

/// Read exact thermal interrupt generation control after positive feature
/// evidence. Nil means the register is unavailable or reserved machine state
/// is nonzero. Status bits, temperature values and event evidence are not in
/// these control registers.
@_semantics("tarwin.context.any")
public func x64ReadThermalInterruptControl<R: X64ThermalInterruptRegisters>(
  _ register: X64ThermalInterruptControlRegister,
  features: X64ThermalInterruptFeatures,
  registers: inout R
) -> X64ThermalInterruptControl? {
  guard register.available(in: features) else { return nil }
  return X64ThermalInterruptControl(msr: registers.readMSR(register.msr), register: register)
}
