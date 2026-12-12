/// x64 temperature-target evidence (Tarwin §26.4). This file owns the
/// architectural encoding of MSR_TEMPERATURE_TARGET after machine-specific
/// CPU evidence has admitted one exact register shape: the default thermal
/// activation target, model-specific activation-offset fields, the hybrid
/// parts' platform cooling fields and lock indication, and the exact Celsius
/// meaning of a thermal digital readout. It does not choose a cooling policy,
/// decide whether firmware may be overridden, or infer a target when the MSR
/// is absent or reports zero; those remain power and machine-composition
/// decisions.
///
/// The temperature-target MSR is deliberately model-specific rather than one
/// architectural layout. Intel documents a target-only shape, a four-bit TCC
/// activation-offset shape, a six-bit target-offset shape and the wider hybrid
/// platform-control shape. A composition must therefore pass the layout it
/// proved from the processor model. This layer refuses every bit outside that
/// proven shape instead of treating one table's neighboring field as valid on
/// another machine.

/// The model-specific register containing processor temperature-target
/// constants. Its presence and exact layout are machine evidence; neither is
/// implied by the numeric address.
public enum X64TemperatureTargetMSR {
  /// MSR_TEMPERATURE_TARGET, architectural address 1A2H.
  public static let temperatureTarget: UInt32 = 0x1a2
  /// MSR_PLATFORM_INFO, whose bit 30 is the write-permission evidence named
  /// by the TCC activation-offset tables. This file consumes that bit as an
  /// input because IA32_PLATFORM_INFO ownership includes frequency evidence
  /// outside the thermal boundary.
  public static let platformInfo: UInt32 = 0xce
}

/// CPU-local MSR access for temperature-target operations. The live
/// conformance is owned by kernel composition and is never exposed to a
/// process. Documented scope varies by model table (thread, package or
/// implementation unique), but every access is an MSR on the executing CPU;
/// package interpretation and remote-CPU serialization remain composition
/// facts rather than part of this register boundary.
public protocol X64TemperatureTargetRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
}

/// The exact MSR_TEMPERATURE_TARGET layout admitted by machine-specific
/// processor evidence. The cases are not alternatives for composition to
/// probe: reading with the wrong case is invalid evidence because neighboring
/// reserved/implemented bits differ between the documented tables.
public enum X64TemperatureTargetLayout: UInt8, Equatable, Sendable {
  /// Bits 23...16 hold the temperature target and every other bit is
  /// reserved. This is the shape documented for the early Nehalem and Sandy
  /// Bridge model tables.
  case targetOnly = 0
  /// Bits 23...16 hold the temperature target and bits 27...24 hold the
  /// four-bit TCC activation offset. Writing that offset is architecturally
  /// conditional on MSR_PLATFORM_INFO bit 30.
  case activationOffset4 = 1
  /// Bits 23...16 hold the temperature target and bits 29...24 hold the
  /// six-bit target offset. The Intel Atom/Xeon Phi tables that document this
  /// shape do not make the write conditional on MSR_PLATFORM_INFO bit 30.
  case targetOffset6 = 2
  /// The wide hybrid-platform shape: bits 6...0 are the TCC offset time
  /// window, bit 7 is TCC offset clamping, bits 15...8 are the fan-control
  /// temperature offset, bits 23...16 the activation temperature, bits
  /// 30...24 the activation offset and bit 31 the whole-register lock.
  case hybridPlatformControl = 3

  /// Implemented or architecturally meaningful bits for this exact layout.
  /// Every other bit must read zero for the register evidence to be well
  /// formed.
  @_semantics("tarwin.context.any")
  public var implementedMask: UInt64 {
    switch self {
    case .targetOnly:
      return 0x0000_0000_00ff_0000
    case .activationOffset4:
      return 0x0000_0000_0fff_0000
    case .targetOffset6:
      return 0x0000_0000_3fff_0000
    case .hybridPlatformControl:
      return 0x0000_0000_ffff_ffff
    }
  }

  /// Width of the programmable target/activation offset field, or zero when
  /// the layout has none. This is only the field width; write authorization
  /// remains separate machine evidence.
  @_semantics("tarwin.context.any")
  public var targetOffsetWidth: UInt8 {
    switch self {
    case .targetOnly: return 0
    case .activationOffset4: return 4
    case .targetOffset6: return 6
    case .hybridPlatformControl: return 7
    }
  }

  /// Whether MSR_PLATFORM_INFO bit 30 is architectural write-permission
  /// evidence for this layout's activation-offset field.
  @_semantics("tarwin.context.any")
  public var activationOffsetWriteNeedsPlatformInfoPermission: Bool {
    switch self {
    case .activationOffset4, .hybridPlatformControl: return true
    case .targetOnly, .targetOffset6: return false
    }
  }
}

/// One validated MSR_TEMPERATURE_TARGET sample. The optional fields are nil
/// when the admitted layout does not implement them; a nil field is therefore
/// exact absence evidence rather than a zero-valued control.
public struct X64TemperatureTarget: Equatable, Sendable {
  /// The unmodified validated register value.
  public let rawValue: UInt64
  /// The layout used to validate the sample.
  public let layout: X64TemperatureTargetLayout
  /// Temperature target or TCC activation temperature in degrees Celsius,
  /// before any model-specific activation offset is applied.
  public let temperatureTargetCelsius: UInt8
  /// The raw target/activation offset in the layout's documented units of
  /// degrees Celsius. Its direction and detailed model interpretation are
  /// machine-specific; this architecture type preserves the exact encoding
  /// rather than guessing a signedness the tables do not share.
  public let targetOffset: UInt8?
  /// Hybrid parts only: raw RATL averaging time-window encoding in bits
  /// 6...0. The architecture exposes the encoding exactly; converting it to a
  /// time interval is power composition's model-specific input.
  public let tccOffsetTimeWindow: UInt8?
  /// Hybrid parts only: whether RATL throttling below P1 is allowed.
  public let tccOffsetClamping: Bool?
  /// Hybrid parts only: fan temperature-target offset in degrees Celsius.
  /// The fan engagement target is the temperature target minus this offset.
  public let temperatureControlOffset: UInt8?
  /// Hybrid parts only: whether firmware or hardware has locked the whole
  /// register read-only.
  public let locked: Bool

  /// Validate one MSR sample against the exact admitted layout. Nil means a
  /// reserved bit was nonzero. A zero temperature target is preserved exactly
  /// as machine evidence, as in the architecture's frequency-capability
  /// decoders; whether it is an unfused/absent target is a composition
  /// refusal decision, never a reason to invent another temperature here.
  @_semantics("tarwin.context.any")
  public init?(msr rawValue: UInt64, layout: X64TemperatureTargetLayout) {
    guard rawValue & ~layout.implementedMask == 0 else { return nil }
    let target = UInt8((rawValue >> 16) & 0xff)

    self.rawValue = rawValue
    self.layout = layout
    temperatureTargetCelsius = target

    switch layout {
    case .targetOnly:
      targetOffset = nil
      tccOffsetTimeWindow = nil
      tccOffsetClamping = nil
      temperatureControlOffset = nil
      locked = false
    case .activationOffset4:
      targetOffset = UInt8((rawValue >> 24) & 0xf)
      tccOffsetTimeWindow = nil
      tccOffsetClamping = nil
      temperatureControlOffset = nil
      locked = false
    case .targetOffset6:
      targetOffset = UInt8((rawValue >> 24) & 0x3f)
      tccOffsetTimeWindow = nil
      tccOffsetClamping = nil
      temperatureControlOffset = nil
      locked = false
    case .hybridPlatformControl:
      targetOffset = UInt8((rawValue >> 24) & 0x7f)
      tccOffsetTimeWindow = UInt8(rawValue & 0x7f)
      tccOffsetClamping = rawValue & (1 << 7) != 0
      temperatureControlOffset = UInt8((rawValue >> 8) & 0xff)
      locked = rawValue & (1 << 31) != 0
    }
  }

  /// Whether the target field can name a Celsius activation point at all.
  /// This is only a consistency predicate, not a model-specific fallback or a
  /// thermal-policy decision.
  @_semantics("tarwin.context.any")
  public var hasUsableTemperatureTarget: Bool {
    temperatureTargetCelsius != 0
  }

  /// The fan-control engagement target in degrees Celsius on the hybrid
  /// layout. Nil only when the layout has no fan-control offset. Celsius is a
  /// signed scale, so a large machine-reported offset is still arithmetic
  /// evidence rather than malformed register shape. This conversion is exact
  /// for the documented fan-control field and is independent of the separate
  /// TCC activation offset.
  @_semantics("tarwin.context.any")
  public var fanControlTargetCelsius: Int? {
    guard let temperatureControlOffset else { return nil }
    return Int(temperatureTargetCelsius) - Int(temperatureControlOffset)
  }
}

/// Extract the MSR_PLATFORM_INFO bit that the TCC activation-offset tables
/// name as write-permission evidence. This is bit extraction only: presence
/// of IA32_PLATFORM_INFO and ownership of its frequency-control bits remain
/// separate machine evidence.
@_semantics("tarwin.context.any")
public func x64PlatformInfoPermitsTemperatureTargetOffsetWrites(
  _ platformInfo: UInt64
) -> Bool {
  platformInfo & (UInt64(1) << 30) != 0
}

/// Read MSR_TEMPERATURE_TARGET under the exact machine-admitted layout. No
/// read is attempted when there is no such layout evidence; malformed machine
/// contents are nil rather than partially trusted constants.
@_semantics("tarwin.context.any")
public func x64ReadTemperatureTarget<R: X64TemperatureTargetRegisters>(
  layout: X64TemperatureTargetLayout?,
  registers: inout R
) -> X64TemperatureTarget? {
  guard let layout else { return nil }
  return X64TemperatureTarget(
    msr: registers.readMSR(X64TemperatureTargetMSR.temperatureTarget), layout: layout)
}

/// The result of publishing a temperature-target offset or hybrid time-window
/// control. Distinct refusals keep unavailable machine evidence, firmware
/// locking, malformed register state and write-publication failure separate.
public enum X64TemperatureTargetWriteOutcome: Equatable, Sendable {
  /// The requested value was already present; no write was issued.
  case alreadyPresent
  /// The write published and readback matched the owned register fields.
  case written
  /// The layout has no such field, the value does not fit it, or required
  /// platform write-permission evidence is absent.
  case unavailable
  /// The hybrid whole-register lock is set.
  case locked
  /// Existing machine state violates the admitted layout and was not touched.
  case malformed
  /// WRMSR completed but readback did not publish the owned value exactly.
  case publicationFailed
}

/// Replace the layout's target/activation offset without disturbing any other
/// implemented bit. `platformInfoPermitsOffsetWrites` must be exactly MSR
/// PLATFORM_INFO bit 30 for layouts whose tables make that bit the write
/// permission. The six-bit target-offset layout has no such architectural
/// condition in its documenting tables and ignores the input.
///
/// No write is attempted for a layout without an offset field, a value wider
/// than the field, missing write permission, a locked hybrid register or
/// malformed existing state. Readback validation uses the complete implemented
/// mask: a write that disturbs a neighboring constant is a publication failure
/// even when the requested offset itself appears correct.
@_semantics("tarwin.context.any")
public func x64WriteTemperatureTargetOffset<R: X64TemperatureTargetRegisters>(
  _ offset: UInt8,
  layout: X64TemperatureTargetLayout,
  platformInfoPermitsOffsetWrites: Bool,
  registers: inout R
) -> X64TemperatureTargetWriteOutcome {
  let width = layout.targetOffsetWidth
  guard width != 0 else { return .unavailable }
  guard UInt32(offset) < (UInt32(1) << UInt32(width)) else { return .unavailable }
  if layout.activationOffsetWriteNeedsPlatformInfoPermission {
    guard platformInfoPermitsOffsetWrites else { return .unavailable }
  }

  let msr = X64TemperatureTargetMSR.temperatureTarget
  let before = registers.readMSR(msr)
  guard let decoded = X64TemperatureTarget(msr: before, layout: layout) else {
    return .malformed
  }
  if decoded.locked { return .locked }
  guard decoded.targetOffset != offset else { return .alreadyPresent }

  let fieldMask = ((UInt64(1) << UInt64(width)) - 1) << 24
  let desired = (before & ~fieldMask) | (UInt64(offset) << 24)
  registers.writeMSR(msr, desired)
  let after = registers.readMSR(msr)
  guard X64TemperatureTarget(msr: after, layout: layout) != nil else {
    return .publicationFailed
  }
  return after & layout.implementedMask == desired & layout.implementedMask
    ? .written : .publicationFailed
}

/// Replace the hybrid layout's RATL averaging time-window encoding and
/// clamping permission without disturbing neighboring fields. `timeWindow` is
/// the raw seven-bit architectural encoding, not a duration chosen by this
/// layer. The write is refused on every non-hybrid layout, for a field value
/// above seven bits, when the whole-register lock is set, or when existing
/// machine state is malformed.
@_semantics("tarwin.context.any")
public func x64WriteHybridTCCOffsetTimeWindow<R: X64TemperatureTargetRegisters>(
  _ timeWindow: UInt8,
  clamping: Bool,
  layout: X64TemperatureTargetLayout,
  registers: inout R
) -> X64TemperatureTargetWriteOutcome {
  guard layout == .hybridPlatformControl, timeWindow <= 0x7f else { return .unavailable }

  let msr = X64TemperatureTargetMSR.temperatureTarget
  let before = registers.readMSR(msr)
  guard let decoded = X64TemperatureTarget(msr: before, layout: layout) else {
    return .malformed
  }
  if decoded.locked { return .locked }
  let desiredLow = UInt64(timeWindow) | (clamping ? UInt64(1) << 7 : 0)
  if UInt64(decoded.tccOffsetTimeWindow ?? 0) | ((decoded.tccOffsetClamping ?? false) ? UInt64(1) << 7 : 0)
    == desiredLow
  {
    return .alreadyPresent
  }

  let desired = (before & ~UInt64(0xff)) | desiredLow
  registers.writeMSR(msr, desired)
  let after = registers.readMSR(msr)
  guard X64TemperatureTarget(msr: after, layout: layout) != nil else {
    return .publicationFailed
  }
  return after & layout.implementedMask == desired & layout.implementedMask
    ? .written : .publicationFailed
}

/// Replace the hybrid layout's fan temperature-control offset without
/// disturbing neighboring fields. The value is the architectural degree
/// offset subtracted from the thermal-monitor trip temperature to form the
/// fan engagement target. The write is refused on every non-hybrid layout,
/// when the whole-register lock is set, or when existing machine state is
/// malformed. Choosing whether a fan target may be changed remains platform
/// thermal policy, not architecture evidence.
@_semantics("tarwin.context.any")
public func x64WriteHybridTemperatureControlOffset<R: X64TemperatureTargetRegisters>(
  _ offset: UInt8,
  layout: X64TemperatureTargetLayout,
  registers: inout R
) -> X64TemperatureTargetWriteOutcome {
  guard layout == .hybridPlatformControl else { return .unavailable }

  let msr = X64TemperatureTargetMSR.temperatureTarget
  let before = registers.readMSR(msr)
  guard let decoded = X64TemperatureTarget(msr: before, layout: layout) else {
    return .malformed
  }
  if decoded.locked { return .locked }
  guard decoded.temperatureControlOffset != offset else { return .alreadyPresent }

  let desired = (before & ~UInt64(0xff00)) | (UInt64(offset) << 8)
  registers.writeMSR(msr, desired)
  let after = registers.readMSR(msr)
  guard X64TemperatureTarget(msr: after, layout: layout) != nil else {
    return .publicationFailed
  }
  return after & layout.implementedMask == desired & layout.implementedMask
    ? .written : .publicationFailed
}

/// Convert an architectural digital temperature encoding to degrees Celsius.
/// The readout and thermal-threshold encodings count downward from the TCC
/// activation temperature: encoding zero is activation, one is one degree
/// below activation, and so on. `activationCelsius` is therefore the exact
/// effective activation temperature chosen by machine composition after any
/// model-specific target offset. Nil means the supposedly seven-bit input is
/// outside architectural field width.
@_semantics("tarwin.context.any")
public func x64DigitalTemperatureCelsius(
  activationCelsius: Int,
  digitalEncoding: UInt8
) -> Int? {
  guard digitalEncoding <= 0x7f else { return nil }
  return activationCelsius - Int(digitalEncoding)
}

/// The live core temperature in degrees Celsius, or nil when the status
/// sample's digital readout is invalid. This does not derive the activation
/// temperature from a model-specific offset; composition passes the exact
/// effective activation temperature whose reference the architecture defines.
@_semantics("tarwin.context.any")
public func x64CoreTemperatureCelsius(
  activationCelsius: Int,
  status: X64CoreThermalStatus
) -> Int? {
  guard status.digitalReadoutValid else { return nil }
  return x64DigitalTemperatureCelsius(
    activationCelsius: activationCelsius, digitalEncoding: status.digitalReadout)
}

/// The live package temperature in degrees Celsius under the same activation
/// reference contract as `x64CoreTemperatureCelsius`. Unlike the core status
/// register, architectural package status has no readout-valid bit; a
/// well-formed package sample's digital readout is the complete validity
/// evidence available to the architecture.
@_semantics("tarwin.context.any")
public func x64PackageTemperatureCelsius(
  activationCelsius: Int,
  status: X64PackageThermalStatus
) -> Int? {
  x64DigitalTemperatureCelsius(
    activationCelsius: activationCelsius, digitalEncoding: status.digitalReadout)
}

/// Convert an IA32_THERM_INTERRUPT or IA32_PACKAGE_THERM_INTERRUPT threshold
/// encoding to degrees Celsius under the effective activation reference. The
/// threshold encoding has exactly the same downward-counting format as the
/// digital readout.
@_semantics("tarwin.context.any")
public func x64ThermalThresholdCelsius(
  activationCelsius: Int,
  thresholdEncoding: UInt8
) -> Int? {
  x64DigitalTemperatureCelsius(
    activationCelsius: activationCelsius, digitalEncoding: thresholdEncoding)
}

/// The architecture's relative hotness order for two digital temperature
/// encodings. A lower encoding is a higher actual temperature; equality means
/// the same architectural temperature evidence.
public enum X64DigitalTemperatureOrder: UInt8, Equatable, Sendable {
  case hotter = 0
  case same = 1
  case cooler = 2
}

/// Compare two valid-width digital temperature encodings in architectural
/// hotness order without converting them to Celsius. This order is the one
/// used for thermal-threshold status: a threshold is reached when the actual
/// temperature is greater than or equal to its temperature, equivalently when
/// the live digital encoding is less than or equal to the threshold encoding.
@_semantics("tarwin.context.any")
public func x64CompareDigitalTemperatures(
  _ left: UInt8,
  _ right: UInt8
) -> X64DigitalTemperatureOrder? {
  guard left <= 0x7f, right <= 0x7f else { return nil }
  if left == right { return .same }
  return left < right ? .hotter : .cooler
}

/// Whether a live digital encoding has reached a threshold encoding in the
/// architecture's hotness direction. Nil for an input outside seven-bit field
/// width; invalid status evidence is filtered before this helper is used.
@_semantics("tarwin.context.any")
public func x64DigitalTemperatureReached(
  liveEncoding: UInt8,
  thresholdEncoding: UInt8
) -> Bool? {
  guard liveEncoding <= 0x7f, thresholdEncoding <= 0x7f else { return nil }
  return liveEncoding <= thresholdEncoding
}
