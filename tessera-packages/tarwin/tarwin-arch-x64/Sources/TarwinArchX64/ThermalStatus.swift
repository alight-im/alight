/// x64 core and package thermal status evidence (Tarwin §26.4). This file
/// owns the exact architectural meaning of IA32_THERM_STATUS and
/// IA32_PACKAGE_THERM_STATUS after CPUID has admitted them: transition and
/// sticky-log bits, power and current-limit evidence, digital-readout
/// validity, DPTI acknowledgement, and the package HFI update indication.
/// It does not choose a temperature target, interpret a digital offset as a
/// Celsius temperature, route thermal vectors, or decide the power policy;
/// those remain machine, interrupt and power composition facts.
///
/// The status registers mix read-only live bits with write-zero-to-clear
/// sticky bits. Clearing is therefore not an ordinary read-modify-write of
/// the sampled image: a zero in an unselected sticky position would erase a
/// concurrent hardware event. The operation instead writes one to every
/// enumerated unselected sticky position and zero only to the selected
/// positions. Read-only positions are written as zero because hardware
/// ignores writes there; unenumerated sticky positions are never written as
/// one. Reserved bits in the sampled image remain machine-integrity evidence
/// and make the whole register malformed rather than something Tarwin may
/// silently mask away.

/// Thermal status registers. Presence is CPU feature evidence, never implied
/// by the architectural MSR numbers alone.
public enum X64ThermalStatusMSR {
  /// IA32_THERM_STATUS, the logical-processor/core status register.
  public static let core: UInt32 = 0x19c
  /// IA32_PACKAGE_THERM_STATUS, the package status register.
  public static let package: UInt32 = 0x1b1
}

/// CPU-local MSR access used by thermal status operations. The live
/// implementation is owned by kernel composition and is never exposed to a
/// process. Package operations must execute on a processor of the package
/// whose status they inspect or consume.
public protocol X64ThermalStatusRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
}

/// Exact IA32_THERM_STATUS machine evidence. The digital readout is the raw
/// architectural offset below the processor's temperature target; it is not
/// itself a temperature because IA32_TEMPERATURE_TARGET and target ownership
/// are separate machine evidence. An invalid reading still exposes the raw
/// field exactly so machine-integrity review does not lose evidence.
public struct X64CoreThermalStatus: Equatable, Sendable {
  public let thermal: Bool
  public let thermalLog: Bool
  public let prochotEvent: Bool
  public let prochotEventLog: Bool
  public let criticalTemperature: Bool
  public let criticalTemperatureLog: Bool
  public let threshold0: Bool
  public let threshold0Log: Bool
  public let threshold1: Bool
  public let threshold1Log: Bool
  public let powerLimit: Bool
  public let powerLimitLog: Bool
  public let currentLimit: Bool
  public let currentLimitLog: Bool
  public let crossDomainLimit: Bool
  public let crossDomainLimitLog: Bool
  public let digitalReadout: UInt8
  /// Sensor resolution/tolerance in degrees Celsius, bits 30...27.
  public let digitalReadoutResolution: UInt8
  public let digitalReadoutValid: Bool

  @_semantics("tarwin.context.any")
  public init(
    thermal: Bool,
    thermalLog: Bool,
    prochotEvent: Bool,
    prochotEventLog: Bool,
    criticalTemperature: Bool,
    criticalTemperatureLog: Bool,
    threshold0: Bool,
    threshold0Log: Bool,
    threshold1: Bool,
    threshold1Log: Bool,
    powerLimit: Bool,
    powerLimitLog: Bool,
    currentLimit: Bool,
    currentLimitLog: Bool,
    crossDomainLimit: Bool,
    crossDomainLimitLog: Bool,
    digitalReadout: UInt8,
    digitalReadoutResolution: UInt8,
    digitalReadoutValid: Bool
  ) {
    self.thermal = thermal
    self.thermalLog = thermalLog
    self.prochotEvent = prochotEvent
    self.prochotEventLog = prochotEventLog
    self.criticalTemperature = criticalTemperature
    self.criticalTemperatureLog = criticalTemperatureLog
    self.threshold0 = threshold0
    self.threshold0Log = threshold0Log
    self.threshold1 = threshold1
    self.threshold1Log = threshold1Log
    self.powerLimit = powerLimit
    self.powerLimitLog = powerLimitLog
    self.currentLimit = currentLimit
    self.currentLimitLog = currentLimitLog
    self.crossDomainLimit = crossDomainLimit
    self.crossDomainLimitLog = crossDomainLimitLog
    self.digitalReadout = digitalReadout
    self.digitalReadoutResolution = digitalReadoutResolution
    self.digitalReadoutValid = digitalReadoutValid
  }

  /// Decode the core register exactly. Bits zero through 15 are the live and
  /// sticky event pairs, bits 22...16 are the digital-readout field, bits
  /// 30...27 are the sensor resolution in degrees Celsius and bit 31 is the
  /// readout validity indication. Bits 23 through 26 and every upper bit are
  /// reserved zero.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & ~UInt64(0xf87f_ffff) == 0 else { return nil }
    thermal = msr & 1 != 0
    thermalLog = msr & 2 != 0
    prochotEvent = msr & 4 != 0
    prochotEventLog = msr & 8 != 0
    criticalTemperature = msr & 0x10 != 0
    criticalTemperatureLog = msr & 0x20 != 0
    threshold0 = msr & 0x40 != 0
    threshold0Log = msr & 0x80 != 0
    threshold1 = msr & 0x100 != 0
    threshold1Log = msr & 0x200 != 0
    powerLimit = msr & 0x400 != 0
    powerLimitLog = msr & 0x800 != 0
    currentLimit = msr & 0x1000 != 0
    currentLimitLog = msr & 0x2000 != 0
    crossDomainLimit = msr & 0x4000 != 0
    crossDomainLimitLog = msr & 0x8000 != 0
    digitalReadout = UInt8((msr >> 16) & 0x7f)
    digitalReadoutResolution = UInt8((msr >> 27) & 0xf)
    digitalReadoutValid = msr & (UInt64(1) << 31) != 0
  }

  /// Whether this exact machine state can exist under the enumerated feature
  /// shape. Unimplemented threshold and power-limit indications must be zero;
  /// a nonzero one is not a valid extra feature discovery channel.
  @_semantics("tarwin.context.any")
  public func validUnder(_ features: X64ThermalInterruptFeatures) -> Bool {
    guard features.thermalThresholdCount <= 2 else { return false }
    if features.thermalThresholdCount < 1, threshold0 || threshold0Log { return false }
    if features.thermalThresholdCount < 2, threshold1 || threshold1Log { return false }
    if !features.powerLimitNotification, powerLimit || powerLimitLog { return false }
    if !features.hardwareControlledPerformance,
      currentLimit || currentLimitLog || crossDomainLimit || crossDomainLimitLog
    { return false }
    return true
  }
}

/// Exact IA32_PACKAGE_THERM_STATUS machine evidence. Bit 25 is the package
/// DPTI acknowledgement and bit 26 the HFI/Thread Director update indication;
/// their status meaning is deliberately not inferred from the interrupt
/// enable bit that shares position 25 in IA32_PACKAGE_THERM_INTERRUPT.
public struct X64PackageThermalStatus: Equatable, Sendable {
  public let thermal: Bool
  public let thermalLog: Bool
  public let prochotEvent: Bool
  public let prochotEventLog: Bool
  public let criticalTemperature: Bool
  public let criticalTemperatureLog: Bool
  public let threshold0: Bool
  public let threshold0Log: Bool
  public let threshold1: Bool
  public let threshold1Log: Bool
  public let powerLimit: Bool
  public let powerLimitLog: Bool
  public let digitalReadout: UInt8
  public let dptiAcknowledgement: Bool
  public let hardwareFeedbackUpdatePending: Bool

  @_semantics("tarwin.context.any")
  public init(
    thermal: Bool,
    thermalLog: Bool,
    prochotEvent: Bool,
    prochotEventLog: Bool,
    criticalTemperature: Bool,
    criticalTemperatureLog: Bool,
    threshold0: Bool,
    threshold0Log: Bool,
    threshold1: Bool,
    threshold1Log: Bool,
    powerLimit: Bool,
    powerLimitLog: Bool,
    digitalReadout: UInt8,
    dptiAcknowledgement: Bool,
    hardwareFeedbackUpdatePending: Bool
  ) {
    self.thermal = thermal
    self.thermalLog = thermalLog
    self.prochotEvent = prochotEvent
    self.prochotEventLog = prochotEventLog
    self.criticalTemperature = criticalTemperature
    self.criticalTemperatureLog = criticalTemperatureLog
    self.threshold0 = threshold0
    self.threshold0Log = threshold0Log
    self.threshold1 = threshold1
    self.threshold1Log = threshold1Log
    self.powerLimit = powerLimit
    self.powerLimitLog = powerLimitLog
    self.digitalReadout = digitalReadout
    self.dptiAcknowledgement = dptiAcknowledgement
    self.hardwareFeedbackUpdatePending = hardwareFeedbackUpdatePending
  }

  /// Decode the package register exactly. Bits zero through 11 carry the
  /// architectural event pairs, bits 22...16 the package digital-readout
  /// field, bit 25 the DPTI acknowledgement and bit 26 the HFI update
  /// indication. Unlike the core register, the architectural package register
  /// has no resolution or readout-valid field: bits 12 through 15, 23, 24
  /// and 27 through 31 are reserved zero.
  @_semantics("tarwin.context.any")
  public init?(msr: UInt64) {
    guard msr & ~UInt64(0x067f_0fff) == 0 else { return nil }
    thermal = msr & 1 != 0
    thermalLog = msr & 2 != 0
    prochotEvent = msr & 4 != 0
    prochotEventLog = msr & 8 != 0
    criticalTemperature = msr & 0x10 != 0
    criticalTemperatureLog = msr & 0x20 != 0
    threshold0 = msr & 0x40 != 0
    threshold0Log = msr & 0x80 != 0
    threshold1 = msr & 0x100 != 0
    threshold1Log = msr & 0x200 != 0
    powerLimit = msr & 0x400 != 0
    powerLimitLog = msr & 0x800 != 0
    digitalReadout = UInt8((msr >> 16) & 0x7f)
    dptiAcknowledgement = msr & (UInt64(1) << 25) != 0
    hardwareFeedbackUpdatePending = msr & (UInt64(1) << 26) != 0
  }

  /// Whether this exact machine state can exist under the enumerated feature
  /// shape. When package thermal management itself is absent, the base
  /// package event and readout fields must be zero; unimplemented threshold,
  /// power-limit, DPTI and HFI indications must likewise be zero. A nonzero
  /// unimplemented indication is not a valid extra feature discovery channel.
  @_semantics("tarwin.context.any")
  public func validUnder(_ features: X64ThermalInterruptFeatures) -> Bool {
    guard features.thermalThresholdCount <= 2 else { return false }
    if !features.packageThermalManagement,
      thermal || thermalLog || prochotEvent || prochotEventLog || criticalTemperature
        || criticalTemperatureLog || threshold0 || threshold0Log || threshold1 || threshold1Log
        || powerLimit || powerLimitLog || digitalReadout != 0
    { return false }
    if features.thermalThresholdCount < 1, threshold0 || threshold0Log { return false }
    if features.thermalThresholdCount < 2, threshold1 || threshold1Log { return false }
    if !features.powerLimitNotification, powerLimit || powerLimitLog { return false }
    if !features.directedPackageThermalInterrupt, dptiAcknowledgement { return false }
    if !features.hardwareFeedbackInterface, hardwareFeedbackUpdatePending { return false }
    return true
  }
}

/// Read exact core thermal status after positive digital-thermal-sensor
/// evidence. Nil means unavailable, malformed reserved machine state, or live
/// evidence outside the enumerated threshold/power shape.
@_semantics("tarwin.context.any")
public func x64ReadCoreThermalStatus<R: X64ThermalStatusRegisters>(
  features: X64ThermalInterruptFeatures,
  registers: inout R
) -> X64CoreThermalStatus? {
  guard features.digitalThermalSensor else { return nil }
  guard let status = X64CoreThermalStatus(
    msr: registers.readMSR(X64ThermalStatusMSR.core)),
    status.validUnder(features)
  else { return nil }
  return status
}

/// Read exact package thermal status after positive package-thermal-management
/// evidence. Nil means unavailable, malformed reserved machine state, or live
/// evidence outside the enumerated threshold/power shape.
@_semantics("tarwin.context.any")
public func x64ReadPackageThermalStatus<R: X64ThermalStatusRegisters>(
  features: X64ThermalInterruptFeatures,
  registers: inout R
) -> X64PackageThermalStatus? {
  guard features.packageThermalManagement else { return nil }
  guard let status = X64PackageThermalStatus(
    msr: registers.readMSR(X64ThermalStatusMSR.package)),
    status.validUnder(features)
  else { return nil }
  return status
}

/// Sticky core thermal indications selected for write-zero consumption. The
/// raw values are the exact IA32_THERM_STATUS bit positions so publication
/// can distinguish architectural bits from the read-only and reserved space.
public struct X64CoreThermalLogSelection: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let thermal = Self(rawValue: 1 << 1)
  public static let prochotEvent = Self(rawValue: 1 << 3)
  public static let criticalTemperature = Self(rawValue: 1 << 5)
  public static let threshold0 = Self(rawValue: 1 << 7)
  public static let threshold1 = Self(rawValue: 1 << 9)
  public static let powerLimit = Self(rawValue: 1 << 11)
  public static let currentLimit = Self(rawValue: 1 << 13)
  public static let crossDomainLimit = Self(rawValue: 1 << 15)

  public static let all: Self = [
    .thermal, .prochotEvent, .criticalTemperature, .threshold0, .threshold1,
    .powerLimit, .currentLimit, .crossDomainLimit,
  ]
}

/// Sticky package thermal indications selected for write-zero consumption.
/// HFI update consumption remains meaningful through this exact bit because
/// the indication lives in the package thermal-status MSR; the narrower HFI
/// helper in `HardwareFeedback.swift` consumes only that indication.
public struct X64PackageThermalLogSelection: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let thermal = Self(rawValue: 1 << 1)
  public static let prochotEvent = Self(rawValue: 1 << 3)
  public static let criticalTemperature = Self(rawValue: 1 << 5)
  public static let threshold0 = Self(rawValue: 1 << 7)
  public static let threshold1 = Self(rawValue: 1 << 9)
  public static let powerLimit = Self(rawValue: 1 << 11)
  public static let dptiAcknowledgement = Self(rawValue: UInt64(1) << 25)
  public static let hardwareFeedbackUpdate = Self(rawValue: UInt64(1) << 26)

  public static let all: Self = [
    .thermal, .prochotEvent, .criticalTemperature, .threshold0, .threshold1,
    .powerLimit, .dptiAcknowledgement, .hardwareFeedbackUpdate,
  ]
}


@_semantics("tarwin.context.any")
func x64CoreThermalStickyMask(features: X64ThermalInterruptFeatures) -> UInt64 {
  var mask = UInt64(0x2a)
  if features.thermalThresholdCount >= 1 { mask |= 0x80 }
  if features.thermalThresholdCount >= 2 { mask |= 0x200 }
  if features.powerLimitNotification { mask |= 0x800 }
  if features.hardwareControlledPerformance { mask |= 0xa000 }
  return mask
}

@_semantics("tarwin.context.any")
func x64PackageThermalStickyMask(features: X64ThermalInterruptFeatures) -> UInt64 {
  var mask = UInt64(0)
  if features.packageThermalManagement {
    mask = 0x2a
    if features.thermalThresholdCount >= 1 { mask |= 0x80 }
    if features.thermalThresholdCount >= 2 { mask |= 0x200 }
    if features.powerLimitNotification { mask |= 0x800 }
  }
  if features.directedPackageThermalInterrupt { mask |= UInt64(1) << 25 }
  if features.hardwareFeedbackInterface { mask |= UInt64(1) << 26 }
  return mask
}

/// Exactly how thermal sticky-log consumption ended.
public enum X64ThermalLogClearOutcome: Equatable, Sendable {
  case alreadyClear
  case cleared
  case unavailable
  case malformed
  case publicationFailed
}

@_semantics("tarwin.context.any")
private func x64ThermalSelectionAllowed(
  _ mask: UInt64,
  features: X64ThermalInterruptFeatures
) -> Bool {
  if mask & 0x80 != 0, features.thermalThresholdCount < 1 { return false }
  if mask & 0x200 != 0, features.thermalThresholdCount < 2 { return false }
  if mask & 0x800 != 0, !features.powerLimitNotification { return false }
  if mask & 0xa000 != 0, !features.hardwareControlledPerformance { return false }
  if mask & (UInt64(1) << 25) != 0, !features.directedPackageThermalInterrupt { return false }
  if mask & (UInt64(1) << 26) != 0, !features.hardwareFeedbackInterface { return false }
  return true
}

/// Consume selected sticky core indications with write-zero semantics. The
/// written image has one in every enumerated unselected sticky position so a
/// concurrently latched unselected event is not erased, and zero in every
/// selected or nonsticky position. Readback proves that every selected sticky
/// bit is clear; it does not require live transition state to change.
@_semantics("tarwin.context.any")
public func x64ClearCoreThermalLogs<R: X64ThermalStatusRegisters>(
  _ selection: X64CoreThermalLogSelection,
  features: X64ThermalInterruptFeatures,
  registers: inout R
) -> X64ThermalLogClearOutcome {
  guard features.digitalThermalSensor, features.thermalThresholdCount <= 2,
    selection.rawValue & ~UInt64(0xaaaa) == 0,
    x64ThermalSelectionAllowed(selection.rawValue, features: features)
  else { return .unavailable }
  let msr = X64ThermalStatusMSR.core
  let before = registers.readMSR(msr)
  guard let decoded = X64CoreThermalStatus(msr: before), decoded.validUnder(features)
  else { return .malformed }
  guard before & selection.rawValue != 0 else { return .alreadyClear }
  let publication = x64CoreThermalStickyMask(features: features) & ~selection.rawValue
  let preserved = before & publication
  registers.writeMSR(msr, publication)
  let after = registers.readMSR(msr)
  return after & selection.rawValue == 0 && after & preserved == preserved
    ? .cleared : .publicationFailed
}

/// Consume selected sticky package indications with write-zero semantics.
/// This operation is exact consumption only; whether the events should be
/// consumed, and what power action follows, remain interrupt and power
/// composition decisions.
@_semantics("tarwin.context.any")
public func x64ClearPackageThermalLogs<R: X64ThermalStatusRegisters>(
  _ selection: X64PackageThermalLogSelection,
  features: X64ThermalInterruptFeatures,
  registers: inout R
) -> X64ThermalLogClearOutcome {
  guard features.thermalThresholdCount <= 2,
    selection.rawValue & ~UInt64(0x0600_0aaa) == 0,
    x64ThermalSelectionAllowed(selection.rawValue, features: features)
  else { return .unavailable }
  // Package thermal management owns the base event indications, while DPTI
  // and HFI enumerate their package-status bits independently. A pure
  // extension acknowledgement therefore remains consumable on a machine
  // without the base package thermal facility.
  if selection.rawValue & 0xaaa != 0, !features.packageThermalManagement {
    return .unavailable
  }
  guard features.packageThermalManagement || features.directedPackageThermalInterrupt
    || features.hardwareFeedbackInterface
  else { return .unavailable }
  let msr = X64ThermalStatusMSR.package
  let before = registers.readMSR(msr)
  guard let decoded = X64PackageThermalStatus(msr: before), decoded.validUnder(features)
  else { return .malformed }
  guard before & selection.rawValue != 0 else { return .alreadyClear }
  let publication = x64PackageThermalStickyMask(features: features) & ~selection.rawValue
  let preserved = before & publication
  registers.writeMSR(msr, publication)
  let after = registers.readMSR(msr)
  return after & selection.rawValue == 0 && after & preserved == preserved
    ? .cleared : .publicationFailed
}
