// Runtime collaborative-performance feedback resolution (ACPI 6.5 §8.4.6.1.3).
// The boot decoder preserves `_CPC` as field evidence. These helpers are the
// exact arithmetic boundary between that evidence and a machine's register
// port: extract the two counters, resolve the reference rate, compute
// delivered performance across one counter wrap and decode the sticky
// performance-limited indication. They do not choose a sampling period, clear
// sticky evidence or make a performance response.

/// Which feedback-related `_CPC` input failed runtime resolution.
///
/// The cases are semantic fields rather than package positions because ACPI
/// revisions place entries differently. Register geometry, register access
/// and sample validity failures all report the same field vocabulary.
public enum AcpiCollaborativeFeedbackField: UInt8, Equatable, Sendable {
  case counterWraparoundTime = 1
  case referenceCounter = 2
  case deliveredCounter = 3
  case referencePerformance = 4
  case nominalPerformance = 5
  case performanceLimited = 6
}

/// Why CPPC feedback could not be read or resolved.
public enum AcpiCollaborativeFeedbackFailure: Equatable, Sendable, Error {
  /// A register descriptor cannot describe its scalar field in one 64-bit
  /// machine word, or uses a width outside the one ACPI assigns the field.
  case malformedRegister(AcpiCollaborativeFeedbackField)
  /// The field was read but bits ACPI reserves were nonzero.
  case malformedValue(AcpiCollaborativeFeedbackField)
  /// The composition's register port could not read current input. This is
  /// not absent evidence and never permits reuse of a stale value.
  case registerUnavailable(AcpiCollaborativeFeedbackField)
  /// Neither Reference Performance nor the Nominal Performance fallback it
  /// defines could be resolved.
  case missingReferencePerformance
  /// A manually supplied reading has a width outside ACPI's 32/64-bit pair
  /// or a value with bits outside that width.
  case invalidCounterReading(AcpiCollaborativeFeedbackField)
  /// The beginning and ending readings are not readings of the same two
  /// counter widths and therefore are not a comparable pair.
  case inconsistentCounterWidths
  /// The sample interval is zero, so no average delivered performance over
  /// time is defined even if both counters happened to advance.
  case invalidInterval
  /// More than firmware's rollover bound elapsed. A further wrap cannot be
  /// distinguished from the first one, so the modulo difference is not
  /// feedback evidence.
  case counterWraparoundAmbiguous
  /// The reference counter did not advance, giving ACPI's ratio a zero
  /// divisor rather than a deliverable-performance measurement.
  case referenceCounterDidNotAdvance
  /// The truncating delivered-performance quotient cannot be represented in
  /// ACPI's 32-bit performance vocabulary.
  case deliveredPerformanceUnavailable
}

/// Extract one scalar bitfield of at most 64 bits from a machine word, or
/// nil when the descriptor cannot describe such a field in 64 bits.
private func acpiPerformanceRegisterBitfield(
  _ register: AcpiPerformanceRegister, rawValue: UInt64
) -> UInt64? {
  guard register.bitWidth != 0, register.bitWidth <= 64,
    register.bitOffset < 64,
    UInt16(register.bitOffset) + UInt16(register.bitWidth) <= 64
  else { return nil }
  let shifted = rawValue >> UInt64(register.bitOffset)
  if register.bitWidth == 64 { return shifted }
  return shifted & ((UInt64(1) << UInt64(register.bitWidth)) - 1)
}

/// Extract one CPPC feedback-counter bitfield from a machine word.
///
/// `rawValue` is the zero-extended value of the enclosing machine word as the
/// composition's register port reports it. ACPI counter descriptors are 32
/// or 64 bits wide; a 64-bit field consequently must begin at bit zero.
/// Bits outside the descriptor's field are not counter evidence. Nil means
/// the descriptor cannot describe such a field in a 64-bit word. The access
/// mechanism and serialization of the read remain machine composition.
public func acpiPerformanceCounterScalar(
  _ register: AcpiPerformanceRegister, rawValue: UInt64
) -> UInt64? {
  guard register.bitWidth == 32 || register.bitWidth == 64 else { return nil }
  return acpiPerformanceRegisterBitfield(register, rawValue: rawValue)
}

/// Read and decode the sticky CPPC Performance Limited Register.
///
/// Success nil means firmware does not implement the register. Nonzero bits
/// outside ACPI's two defined excursion bits are malformed firmware/hardware
/// input rather than evidence to mask. Clearing the sticky bits is a write of
/// zero through the writable inventory `acpiCollaborativeRequest` exposes;
/// this read helper does not hide that state mutation inside feedback
/// measurement.
public func acpiReadCollaborativePerformanceLimitation(
  _ control: AcpiCollaborativeControl,
  readRegister: (AcpiPerformanceRegister) -> UInt64?
) -> Result<AcpiPerformanceLimitation?, AcpiCollaborativeFeedbackFailure> {
  switch control.performanceLimited {
  case .absent:
    return .success(nil)
  case .value(0):
    return .success(nil)
  case .value:
    return .failure(.malformedRegister(.performanceLimited))
  case .register(let register):
    guard register.bitWidth >= 2,
      acpiPerformanceRegisterBitfield(register, rawValue: 0) != nil
    else { return .failure(.malformedRegister(.performanceLimited)) }
    guard let raw = readRegister(register) else {
      return .failure(.registerUnavailable(.performanceLimited))
    }
    guard let field = acpiPerformanceRegisterBitfield(register, rawValue: raw),
      let limitation = AcpiPerformanceLimitation(rawValue: field)
    else { return .failure(.malformedValue(.performanceLimited)) }
    return .success(limitation)
  }
}

private func validCounterReadingValue(_ value: UInt64, bitWidth: UInt8) -> Bool {
  switch bitWidth {
  case 32: return value <= UInt64(UInt32.max)
  case 64: return true
  default: return false
  }
}

/// One paired set of CPPC feedback counter snapshots.
///
/// The values are the exact bitfields selected by the register descriptors,
/// zero-extended to 64 bits. Widths travel with the values so a manually
/// constructed beginning and ending pair can be checked for comparability
/// without trusting package positions or a later `_CPC` replacement. Reading
/// the two counters close together, and any serialization the hardware
/// requires, remain machine composition.
public struct AcpiCollaborativeCounterReading: Equatable, Sendable {
  public let referenceCounter: UInt64
  public let deliveredCounter: UInt64
  public let referenceBitWidth: UInt8
  public let deliveredBitWidth: UInt8

  public init(
    referenceCounter: UInt64, deliveredCounter: UInt64,
    referenceBitWidth: UInt8, deliveredBitWidth: UInt8
  ) {
    self.referenceCounter = referenceCounter
    self.deliveredCounter = deliveredCounter
    self.referenceBitWidth = referenceBitWidth
    self.deliveredBitWidth = deliveredBitWidth
  }
}

/// Read one pair of CPPC feedback counter snapshots.
///
/// The closure is composition's exact register-port boundary. It receives an
/// immutable descriptor and returns the enclosing machine word, or nil when
/// the register cannot currently be read. The implementation reads the
/// reference counter first and the delivered counter second; ACPI does not
/// assign meaning to that ordering, but fixing it makes compositional retry
/// and test behavior deterministic. No cache, retry, timer or concurrency
/// control lives here.
public func acpiReadCollaborativeFeedbackCounters(
  _ control: AcpiCollaborativeControl,
  readRegister: (AcpiPerformanceRegister) -> UInt64?
) -> Result<AcpiCollaborativeCounterReading, AcpiCollaborativeFeedbackFailure> {
  guard acpiPerformanceCounterScalar(control.referenceCounter, rawValue: 0) != nil else {
    return .failure(.malformedRegister(.referenceCounter))
  }
  guard acpiPerformanceCounterScalar(control.deliveredCounter, rawValue: 0) != nil else {
    return .failure(.malformedRegister(.deliveredCounter))
  }
  guard let referenceRaw = readRegister(control.referenceCounter) else {
    return .failure(.registerUnavailable(.referenceCounter))
  }
  guard let reference = acpiPerformanceCounterScalar(
    control.referenceCounter, rawValue: referenceRaw)
  else { return .failure(.malformedRegister(.referenceCounter)) }
  guard let deliveredRaw = readRegister(control.deliveredCounter) else {
    return .failure(.registerUnavailable(.deliveredCounter))
  }
  guard let delivered = acpiPerformanceCounterScalar(
    control.deliveredCounter, rawValue: deliveredRaw)
  else { return .failure(.malformedRegister(.deliveredCounter)) }
  return .success(
    AcpiCollaborativeCounterReading(
      referenceCounter: reference, deliveredCounter: delivered,
      referenceBitWidth: control.referenceCounter.bitWidth,
      deliveredBitWidth: control.deliveredCounter.bitWidth))
}

/// Whether a nanosecond interval is longer than the counter rollover bound.
///
/// ACPI's Counter Wraparound Time is in whole seconds. Zero means the
/// counters are assumed never to wrap during the platform's lifetime, so it
/// never makes an interval ambiguous. Multiplication overflow cannot make a
/// representable elapsed interval ambiguous either: the mathematical bound
/// is then larger than every nanosecond count representable in `UInt64`.
public func acpiPerformanceCounterIntervalMayHaveWrapped(
  elapsedNanoseconds: UInt64, counterWraparoundTime: UInt64
) -> Bool {
  guard counterWraparoundTime != 0 else { return false }
  let bound = counterWraparoundTime.multipliedReportingOverflow(by: 1_000_000_000)
  guard !bound.overflow else { return false }
  return elapsedNanoseconds > bound.partialValue
}

private func acpiFeedbackPerformanceScalar(
  _ evidence: AcpiPerformanceValue,
  field: AcpiCollaborativeFeedbackField,
  readRegister: (AcpiPerformanceRegister) -> UInt64?
) -> Result<UInt32?, AcpiCollaborativeFeedbackFailure> {
  switch evidence {
  case .absent:
    return .success(nil)
  case .value(let value):
    return .success(value)
  case .register(let register):
    guard register.bitWidth != 0, register.bitWidth <= 32,
      register.bitOffset < 64,
      UInt16(register.bitOffset) + UInt16(register.bitWidth) <= 64
    else { return .failure(.malformedRegister(field)) }
    guard let raw = readRegister(register) else {
      return .failure(.registerUnavailable(field))
    }
    guard let value = acpiPerformanceRegisterScalar(register, rawValue: raw) else {
      return .failure(.malformedRegister(field))
    }
    return .success(value)
  }
}

private func acpiFeedbackWraparoundSeconds(
  _ evidence: AcpiPerformanceValue,
  readRegister: (AcpiPerformanceRegister) -> UInt64?
) -> Result<UInt64, AcpiCollaborativeFeedbackFailure> {
  switch evidence {
  case .absent:
    return .success(0)
  case .value(let value):
    return .success(UInt64(value))
  case .register(let register):
    guard register.bitWidth == 32 || register.bitWidth == 64,
      register.bitOffset < 64,
      UInt16(register.bitOffset) + UInt16(register.bitWidth) <= 64
    else { return .failure(.malformedRegister(.counterWraparoundTime)) }
    guard let raw = readRegister(register) else {
      return .failure(.registerUnavailable(.counterWraparoundTime))
    }
    guard let value = acpiPerformanceCounterScalar(register, rawValue: raw) else {
      return .failure(.malformedRegister(.counterWraparoundTime))
    }
    return .success(value)
  }
}

/// The scalar inputs CPPC feedback arithmetic needs from `_CPC`.
///
/// `referencePerformance` already implements ACPI's fallback: it is the
/// Reference Performance value when firmware implements one and Nominal
/// Performance otherwise. `counterWraparoundTime` is seconds, with zero
/// carrying ACPI's explicit never-wraps meaning. Time Window is deliberately
/// not resolved here: it is an operating-system performance-control write when
/// autonomous selection is disabled and has minimum-read-spacing meaning only
/// when autonomous selection is enabled, so its use is policy and
/// control composition rather than feedback arithmetic.
public struct AcpiCollaborativeFeedbackScale: Equatable, Sendable {
  public let referencePerformance: UInt32
  public let counterWraparoundTime: UInt64

  public init(referencePerformance: UInt32, counterWraparoundTime: UInt64) {
    self.referencePerformance = referencePerformance
    self.counterWraparoundTime = counterWraparoundTime
  }
}

/// Resolve the scalar feedback inputs of one `_CPC` through one register
/// port read closure.
///
/// Integer evidence is used directly. Register evidence is extracted from
/// exactly the descriptor's bitfield. The helper resolves only the inputs
/// feedback needs; an unrelated unreadable level register does not invalidate
/// a counter measurement. Resolving those inputs does not write or interpret
/// the Time Window control. After Notify 0x83 or 0x85, composition first uses
/// its replacement `_CPC` evidence when the object is dynamic.
public func acpiResolveCollaborativeFeedbackScale(
  _ control: AcpiCollaborativeControl,
  readRegister: (AcpiPerformanceRegister) -> UInt64?
) -> Result<AcpiCollaborativeFeedbackScale, AcpiCollaborativeFeedbackFailure> {
  let referencePerformance: UInt32?
  switch acpiFeedbackPerformanceScalar(
    control.referencePerformance, field: .referencePerformance,
    readRegister: readRegister)
  {
  case .success(let value): referencePerformance = value
  case .failure(let failure): return .failure(failure)
  }
  let nominalPerformance: UInt32?
  switch acpiFeedbackPerformanceScalar(
    control.nominalPerformance, field: .nominalPerformance,
    readRegister: readRegister)
  {
  case .success(let value): nominalPerformance = value
  case .failure(let failure): return .failure(failure)
  }
  // Zero Reference Performance is ACPI's unsupported marker as surely as an
  // absent entry: the counter then accumulates at nominal performance.
  let statedReference = referencePerformance == 0 ? nil : referencePerformance
  guard let reference = statedReference ?? nominalPerformance else {
    return .failure(.missingReferencePerformance)
  }
  let wraparound: UInt64
  switch acpiFeedbackWraparoundSeconds(control.counterWraparoundTime, readRegister: readRegister) {
  case .success(let value): wraparound = value
  case .failure(let failure): return .failure(failure)
  }
  return .success(
    AcpiCollaborativeFeedbackScale(
      referencePerformance: reference, counterWraparoundTime: wraparound))
}

/// One completed CPPC feedback measurement.
///
/// Deltas are modulo the exact widths of the two counter descriptors and are
/// correct across one wrap. `deliveredPerformance` is the truncating integer
/// quotient of ACPI's rational formula in abstract performance units; the
/// two deltas and reference rate remain beside it so comparisons needing
/// another rounding policy lose no information. The quotient is deliberately
/// not clamped to Lowest/Highest Performance: a value outside firmware's
/// stated range is hardware evidence for composition, not input to hide.
public struct AcpiCollaborativeFeedback: Equatable, Sendable {
  public let referenceDelta: UInt64
  public let deliveredDelta: UInt64
  public let referencePerformance: UInt32
  public let deliveredPerformance: UInt32

  public init(
    referenceDelta: UInt64, deliveredDelta: UInt64,
    referencePerformance: UInt32, deliveredPerformance: UInt32
  ) {
    self.referenceDelta = referenceDelta
    self.deliveredDelta = deliveredDelta
    self.referencePerformance = referencePerformance
    self.deliveredPerformance = deliveredPerformance
  }
}

/// Resolve one beginning/ending pair of feedback counter readings.
///
/// `elapsedNanoseconds` must be the interval between the two snapshots in the
/// caller's clock. The function fails closed when firmware's rollover bound
/// cannot rule out an additional wrap. A zero or absent Counter Wraparound
/// Time is ACPI's never-wraps evidence, not a missing input. The readings'
/// widths must match because a replaced or manually constructed `_CPC` cannot
/// retroactively reinterpret the beginning snapshot.
public func acpiResolveCollaborativeFeedback(
  previous: AcpiCollaborativeCounterReading,
  current: AcpiCollaborativeCounterReading,
  elapsedNanoseconds: UInt64,
  scale: AcpiCollaborativeFeedbackScale
) -> Result<AcpiCollaborativeFeedback, AcpiCollaborativeFeedbackFailure> {
  guard validCounterReadingValue(
    previous.referenceCounter, bitWidth: previous.referenceBitWidth),
    validCounterReadingValue(
      current.referenceCounter, bitWidth: current.referenceBitWidth)
  else { return .failure(.invalidCounterReading(.referenceCounter)) }
  guard validCounterReadingValue(
    previous.deliveredCounter, bitWidth: previous.deliveredBitWidth),
    validCounterReadingValue(
      current.deliveredCounter, bitWidth: current.deliveredBitWidth)
  else { return .failure(.invalidCounterReading(.deliveredCounter)) }
  guard previous.referenceBitWidth == current.referenceBitWidth,
    previous.deliveredBitWidth == current.deliveredBitWidth
  else { return .failure(.inconsistentCounterWidths) }
  guard elapsedNanoseconds != 0 else { return .failure(.invalidInterval) }
  guard !acpiPerformanceCounterIntervalMayHaveWrapped(
    elapsedNanoseconds: elapsedNanoseconds,
    counterWraparoundTime: scale.counterWraparoundTime)
  else { return .failure(.counterWraparoundAmbiguous) }
  guard let referenceDelta = acpiPerformanceCounterDelta(
    from: previous.referenceCounter, to: current.referenceCounter,
    bitWidth: previous.referenceBitWidth),
    let deliveredDelta = acpiPerformanceCounterDelta(
      from: previous.deliveredCounter, to: current.deliveredCounter,
      bitWidth: previous.deliveredBitWidth)
  else { return .failure(.invalidCounterReading(.referenceCounter)) }
  guard referenceDelta != 0 else { return .failure(.referenceCounterDidNotAdvance) }
  guard let delivered = acpiCollaborativeDeliveredPerformance(
    referenceDelta: referenceDelta, deliveredDelta: deliveredDelta,
    referencePerformance: scale.referencePerformance)
  else { return .failure(.deliveredPerformanceUnavailable) }
  return .success(
    AcpiCollaborativeFeedback(
      referenceDelta: referenceDelta, deliveredDelta: deliveredDelta,
      referencePerformance: scale.referencePerformance,
      deliveredPerformance: delivered))
}
