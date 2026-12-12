/// RISC-V SBI Collaborative Processor Performance Control (CPPC) access
/// (RISC-V SBI 2.0 chapter 13; Tarwin §26.4). Machine mode owns the CPPC
/// registers, so supervisor power composition cannot treat them as memory or
/// CSRs. This file owns the exact portable ABI boundary: register identifiers
/// and access attributes, probe width validation, wrapping-counter width
/// evidence, fail-closed SBI error interpretation and pre-access write
/// geometry. Frequency policy, `_CPC` package interpretation, sampling
/// cadence and cluster serialization remain power composition.
///
/// The extension is transport-generic. Host tests use a firmware model;
/// kernel composition uses the executing hart's `Rv64LocalSBITransport`.
/// Positive probe evidence is the extension-presence and width proof for later
/// operations. SBI extension presence is fixed machine composition for the boot,
/// so hot frequency-control reads and writes do not pay a second base-extension
/// ECALL merely to rediscover evidence already carried in that proof.

/// CPPC extension, function and register identity exactly as carried in the
/// SBI ABI.
public enum Rv64CppcABI {
  /// EID `0x43505043`, the ASCII letters `CPPC`.
  public static let extensionID: UInt32 = 0x4350_5043
  /// `sbi_cppc_probe`.
  public static let probeFunction: UInt32 = 0
  /// `sbi_cppc_read`, returning the low XLEN bits. On rv64 this is the whole
  /// architecturally visible register value.
  public static let readFunction: UInt32 = 1
  /// `sbi_cppc_read_hi`. On rv64 a successful result must have value zero;
  /// the function exists for XLEN-32 supervisors and is not a width extension
  /// on Tarwin's rv64 machine shape.
  public static let readHighFunction: UInt32 = 2
  /// `sbi_cppc_write`.
  public static let writeFunction: UInt32 = 3
}

/// A non-reserved CPPC register identifier. The first half of the identifier
/// space is ACPI's register vocabulary; the second half currently defines only
/// transition latency. Reserved identifiers fail closed here and never reach
/// firmware from Tarwin.
public struct Rv64CppcRegisterID: Equatable, Sendable {
  public let rawValue: UInt32

  /// Nil for an identifier the SBI specification reserves.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt32) {
    guard rawValue <= 0x14 || rawValue == 0x8000_0000 else { return nil }
    self.rawValue = rawValue
  }
}

/// The architecturally named CPPC registers. Width is the width rule of the
/// register definition; probe evidence is still required because a platform
/// may omit any register.
public enum Rv64CppcRegister: UInt32, Equatable, Sendable {
  case highestPerformance = 0x00
  case nominalPerformance = 0x01
  case lowestNonlinearPerformance = 0x02
  case lowestPerformance = 0x03
  case guaranteedPerformance = 0x04
  case desiredPerformance = 0x05
  case minimumPerformance = 0x06
  case maximumPerformance = 0x07
  case performanceReductionTolerance = 0x08
  case timeWindow = 0x09
  case counterWraparoundTime = 0x0a
  case referencePerformanceCounter = 0x0b
  case deliveredPerformanceCounter = 0x0c
  case performanceLimited = 0x0d
  case cppcEnable = 0x0e
  case autonomousSelectionEnable = 0x0f
  case autonomousActivityWindow = 0x10
  case energyPerformancePreference = 0x11
  case referencePerformance = 0x12
  case lowestFrequency = 0x13
  case nominalFrequency = 0x14
  case transitionLatency = 0x8000_0000

  /// The non-reserved identifier carried on the SBI wire.
  @_semantics("tarwin.context.any")
  public var id: Rv64CppcRegisterID {
    // Every enum case is one of the two non-reserved ranges admitted by
    // Rv64CppcRegisterID.init(rawValue:), so the initializer cannot be nil.
    Rv64CppcRegisterID(rawValue: rawValue)!
  }

  /// Whether the architectural register is writable. Read-only evidence is
  /// not made writable merely because firmware's transport accepts a write.
  @_semantics("tarwin.context.any")
  public var writable: Bool {
    switch self {
    case .desiredPerformance, .minimumPerformance, .maximumPerformance,
      .performanceReductionTolerance, .timeWindow, .performanceLimited,
      .cppcEnable, .autonomousSelectionEnable, .autonomousActivityWindow,
      .energyPerformancePreference:
      return true
    case .highestPerformance, .nominalPerformance, .lowestNonlinearPerformance,
      .lowestPerformance, .guaranteedPerformance, .counterWraparoundTime,
      .referencePerformanceCounter, .deliveredPerformanceCounter,
      .referencePerformance, .lowestFrequency, .nominalFrequency,
      .transitionLatency:
      return false
    }
  }

  /// Whether the register definition permits a 64-bit width as well as the
  /// architectural 32-bit form. These are exactly the wrapping-time and
  /// feedback-counter registers; every other CPPC register is 32 bits.
  @_semantics("tarwin.context.any")
  public var permits64BitWidth: Bool {
    switch self {
    case .counterWraparoundTime, .referencePerformanceCounter,
      .deliveredPerformanceCounter:
      return true
    default:
      return false
    }
  }

  /// Whether a positive firmware probe width is valid for this register.
  @_semantics("tarwin.context.any")
  public func accepts(probedWidth: UInt64) -> Bool {
    probedWidth == 32 || (permits64BitWidth && probedWidth == 64)
  }
}

/// Positive probe evidence for one implemented CPPC register. Width is part of
/// the proof: a 64-bit feedback counter cannot be narrowed silently, and a
/// write value outside the implemented width is refused before the ECALL.
public struct Rv64CppcRegisterEvidence: Equatable, Sendable {
  public let register: Rv64CppcRegister
  public let bitWidth: UInt8

  /// Nil when the width is not exactly one of the architectural widths for
  /// this register. Width zero is absence evidence handled by the probe
  /// outcome, never positive evidence.
  @_semantics("tarwin.context.any")
  public init?(register: Rv64CppcRegister, probedWidth: UInt64) {
    guard register.accepts(probedWidth: probedWidth), let width = UInt8(exactly: probedWidth)
    else { return nil }
    self.register = register
    bitWidth = width
  }

  /// The largest value the implemented register width can carry.
  @_semantics("tarwin.context.any")
  public var valueLimit: UInt64 {
    bitWidth == 64 ? UInt64.max : (UInt64(1) << UInt64(bitWidth)) - 1
  }

  /// Whether `value` fits the implemented width without truncation.
  @_semantics("tarwin.context.any")
  public func accepts(value: UInt64) -> Bool {
    bitWidth == 64 || value <= valueLimit
  }
}

/// What probing one CPPC register established. `.absent` is positive firmware
/// evidence: the extension completed the probe successfully with width zero.
/// `.failure` is a decoded error in the function's permitted error set, while
/// `.malformed` preserves raw evidence outside that exact contract.
public enum Rv64CppcProbeOutcome: Equatable, Sendable {
  case absent
  case implemented(Rv64CppcRegisterEvidence)
  case extensionUnavailable
  case failure(Rv64SBIError)
  case malformed(RvSBIReturn)
}

/// Probe one CPPC register of the calling hart through `machine`. The probe
/// succeeds with width zero for a defined but unimplemented register. Positive
/// widths outside the register's exact architectural width rule are malformed
/// firmware evidence, never a narrower or wider register guess.
@_semantics("tarwin.context.any")
public func rv64ProbeCppcRegister<M: Rv64SBITransport>(
  _ register: Rv64CppcRegister,
  machine: inout M
) -> Rv64CppcProbeOutcome {
  guard machine.probeExtension(Rv64CppcABI.extensionID) else { return .extensionUnavailable }
  let raw = machine.call(
    extensionID: Rv64CppcABI.extensionID,
    functionID: Rv64CppcABI.probeFunction,
    arguments: Rv64SBIArguments(UInt64(register.rawValue)))
  guard raw.error == 0 else {
    guard let error = Rv64SBIError(rawValue: raw.error),
      error == .failed || error == .invalidParameter
    else { return .malformed(raw) }
    return .failure(error)
  }
  guard raw.value >= 0 else { return .malformed(raw) }
  let width = UInt64(bitPattern: raw.value)
  if width == 0 { return .absent }
  guard let evidence = Rv64CppcRegisterEvidence(register: register, probedWidth: width)
  else { return .malformed(raw) }
  return .implemented(evidence)
}

/// One complete rv64 CPPC register read. `rawValue` is the exact unsigned
/// interpretation of `sbiret.value`; `value` is the implemented-width field.
/// Out-of-width bits remain visible rather than being silently erased because
/// they are malformed or implementation-specific machine evidence.
public struct Rv64CppcRegisterValue: Equatable, Sendable {
  public let evidence: Rv64CppcRegisterEvidence
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(evidence: Rv64CppcRegisterEvidence, rawValue: UInt64) {
    self.evidence = evidence
    self.rawValue = rawValue
  }

  /// The low implemented-width value.
  @_semantics("tarwin.context.any")
  public var value: UInt64 { rawValue & evidence.valueLimit }

  /// Whether the XLEN return carried bits above the implemented register
  /// width. Power composition can fail closed on this evidence; the ABI
  /// boundary does not hide it.
  @_semantics("tarwin.context.any")
  public var hasOutOfWidthBits: Bool { rawValue & ~evidence.valueLimit != 0 }
}

/// What one CPPC read established.
public enum Rv64CppcReadOutcome: Equatable, Sendable {
  case value(Rv64CppcRegisterValue)
  case failure(Rv64SBIError)
  case malformed(RvSBIReturn)
}

/// Read one implemented CPPC register of the calling hart. Positive probe
/// evidence is required so the result is tied to the register's implemented
/// width rather than to a guessed table width; because that evidence already
/// includes extension presence, the hot read path performs exactly the CPPC
/// read ECALL. Errors outside the documented read set are malformed firmware
/// evidence.
@_semantics("tarwin.context.any")
public func rv64ReadCppcRegister<M: Rv64SBITransport>(
  _ evidence: Rv64CppcRegisterEvidence,
  machine: inout M
) -> Rv64CppcReadOutcome {
  let raw = machine.call(
    extensionID: Rv64CppcABI.extensionID,
    functionID: Rv64CppcABI.readFunction,
    arguments: Rv64SBIArguments(UInt64(evidence.register.rawValue)))
  guard raw.error == 0 else {
    guard let error = Rv64SBIError(rawValue: raw.error),
      error == .failed || error == .invalidParameter || error == .notSupported
        || error == .denied
    else { return .malformed(raw) }
    return .failure(error)
  }
  return .value(
    Rv64CppcRegisterValue(
      evidence: evidence, rawValue: UInt64(bitPattern: raw.value)))
}

/// Read the architectural high-half helper of one implemented CPPC register.
/// Tarwin's machine shape is rv64, where the specification requires a
/// successful value of exactly zero. A nonzero successful value is malformed
/// firmware evidence; errors use the same documented set as the low read.
@_semantics("tarwin.context.any")
public func rv64ReadCppcRegisterHigh<M: Rv64SBITransport>(
  _ evidence: Rv64CppcRegisterEvidence,
  machine: inout M
) -> Rv64CppcReadOutcome {
  let raw = machine.call(
    extensionID: Rv64CppcABI.extensionID,
    functionID: Rv64CppcABI.readHighFunction,
    arguments: Rv64SBIArguments(UInt64(evidence.register.rawValue)))
  guard raw.error == 0 else {
    guard let error = Rv64SBIError(rawValue: raw.error),
      error == .failed || error == .invalidParameter || error == .notSupported
        || error == .denied
    else { return .malformed(raw) }
    return .failure(error)
  }
  guard raw.value == 0 else { return .malformed(raw) }
  return .value(Rv64CppcRegisterValue(evidence: evidence, rawValue: 0))
}

/// How one CPPC write ended. `.readOnly` and `.valueExceedsWidth` are exact
/// pre-access refusals: firmware is not called, so no partial or truncated
/// machine mutation can occur.
public enum Rv64CppcWriteOutcome: Equatable, Sendable {
  case written
  case absent
  case readOnly
  case valueExceedsWidth
  case extensionUnavailable
  case failure(Rv64SBIError)
  case malformed(RvSBIReturn)
}

/// Write one implemented writable CPPC register of the calling hart. Both the
/// register's architectural access attribute and its probed width are checked
/// before the ECALL. Positive probe evidence also carries extension presence,
/// so a hot control write performs exactly the CPPC write ECALL. Firmware
/// errors in the documented write set are returned exactly; unknown errors are
/// malformed evidence rather than success or a guessed retry condition.
@_semantics("tarwin.context.any")
public func rv64WriteCppcRegister<M: Rv64SBITransport>(
  _ value: UInt64,
  to evidence: Rv64CppcRegisterEvidence,
  machine: inout M
) -> Rv64CppcWriteOutcome {
  guard evidence.register.writable else { return .readOnly }
  guard evidence.accepts(value: value) else { return .valueExceedsWidth }
  let raw = machine.call(
    extensionID: Rv64CppcABI.extensionID,
    functionID: Rv64CppcABI.writeFunction,
    arguments: Rv64SBIArguments(UInt64(evidence.register.rawValue), value))
  guard raw.error == 0 else {
    guard let error = Rv64SBIError(rawValue: raw.error),
      error == .failed || error == .invalidParameter || error == .notSupported
        || error == .denied
    else { return .malformed(raw) }
    return .failure(error)
  }
  return .written
}

/// Probe and write through one composition boundary. This convenience keeps
/// the normal performance-control sequence atomic in its use of positive
/// evidence: a register absent or malformed at probe time never reaches the
/// write ECALL, while firmware refusal remains distinct from validation.
@_semantics("tarwin.context.any")
public func rv64ProbeAndWriteCppcRegister<M: Rv64SBITransport>(
  _ value: UInt64,
  to register: Rv64CppcRegister,
  machine: inout M
) -> Rv64CppcWriteOutcome {
  switch rv64ProbeCppcRegister(register, machine: &machine) {
  case .implemented(let evidence):
    return rv64WriteCppcRegister(value, to: evidence, machine: &machine)
  case .absent:
    return .absent
  case .extensionUnavailable:
    return .extensionUnavailable
  case .failure(let error):
    return .failure(error)
  case .malformed(let raw):
    return .malformed(raw)
  }
}
