import TarwinSched

// Runtime resolution of collaborative-performance-control evidence (ACPI
// 6.5 §8.4.6.1). `_CPC` states some performance inputs as integers and
// others as register descriptors. The boot decoder preserves that exact
// distinction; this surface is where composition resolves it through the
// architecture or board register port. No AML evaluation, concurrency or
// performance policy lives here.

/// One performance-level input of `_CPC` whose numeric value runtime
/// resolution needs. The cases are field evidence, not package element
/// indices: firmware revisions place them differently.
public enum AcpiCollaborativePerformanceField: UInt8, Equatable, Sendable {
  case highestPerformance = 1
  case nominalPerformance = 2
  case lowestNonlinearPerformance = 3
  case lowestPerformance = 4
  case guaranteedPerformance = 5
  case referencePerformance = 6
  case lowestFrequency = 7
  case nominalFrequency = 8
}

/// Why `_CPC` performance-level evidence could not be resolved.
public enum AcpiCollaborativePerformanceResolutionFailure: Equatable, Sendable, Error {
  /// A level ACPI requires was absent even though the static package shape
  /// was accepted. Manually constructed or superseded evidence can reach
  /// this; boot-decoded packages cannot.
  case missingRequired(AcpiCollaborativePerformanceField)
  /// The register descriptor itself cannot describe one scalar bitfield in
  /// a 64-bit port word, or the field's bits cannot be represented in the
  /// performance vocabulary.
  case malformedRegister(AcpiCollaborativePerformanceField)
  /// The composition's register port could not read the hardware register.
  /// This is failure of current input, not evidence that the feature is
  /// absent; the consumer must fail closed rather than reuse a stale number.
  case registerUnavailable(AcpiCollaborativePerformanceField)
  /// The resolved mandatory levels violate ACPI's ordering
  /// lowest ≤ lowest nonlinear ≤ nominal ≤ highest.
  case inconsistentOrdering
}

/// Extract one scalar bitfield from a raw register port word.
///
/// `rawValue` is the zero-extended value of the enclosing machine word as
/// the composition's register port reports it. ACPI's descriptor selects a
/// field of at most 32 bits by bit offset and width; bits outside that field
/// are not performance evidence and are discarded. Nil means the descriptor
/// cannot describe such a field in a 64-bit word. The helper does not know
/// the access mechanism denoted by the descriptor's address space: choosing
/// and synchronising that access remains machine composition.
public func acpiPerformanceRegisterScalar(
  _ register: AcpiPerformanceRegister, rawValue: UInt64
) -> UInt32? {
  guard register.bitWidth != 0, register.bitWidth <= 32,
    register.bitOffset < 64,
    UInt16(register.bitOffset) + UInt16(register.bitWidth) <= 64
  else { return nil }
  let shifted = rawValue >> UInt64(register.bitOffset)
  let mask = register.bitWidth == 32 ? UInt64(UInt32.max) : (UInt64(1) << UInt64(register.bitWidth)) - 1
  return UInt32(shifted & mask)
}

/// The runtime numeric performance-level evidence of one `_CPC`.
///
/// Performance values are ACPI's abstract performance units. Frequency
/// values are hertz converted without rounding from the revision-3
/// megahertz entries. Optional entries are nil only when firmware does not
/// implement them; a register that exists but cannot be read is a resolution
/// failure, never nil evidence.
public struct AcpiCollaborativePerformanceLevels: Equatable, Sendable {
  public let highestPerformance: UInt32
  public let nominalPerformance: UInt32
  public let lowestNonlinearPerformance: UInt32
  public let lowestPerformance: UInt32
  public let guaranteedPerformance: UInt32?
  public let referencePerformance: UInt32?
  public let lowestFrequencyHz: UInt64?
  public let nominalFrequencyHz: UInt64?

  public init(
    highestPerformance: UInt32, nominalPerformance: UInt32,
    lowestNonlinearPerformance: UInt32, lowestPerformance: UInt32,
    guaranteedPerformance: UInt32?, referencePerformance: UInt32?,
    lowestFrequencyHz: UInt64?, nominalFrequencyHz: UInt64?
  ) {
    self.highestPerformance = highestPerformance
    self.nominalPerformance = nominalPerformance
    self.lowestNonlinearPerformance = lowestNonlinearPerformance
    self.lowestPerformance = lowestPerformance
    self.guaranteedPerformance = guaranteedPerformance
    self.referencePerformance = referencePerformance
    self.lowestFrequencyHz = lowestFrequencyHz
    self.nominalFrequencyHz = nominalFrequencyHz
  }

  /// The scheduler's capacity evidence (§12.7), now valid whether firmware
  /// stated highest and nominal performance as integers or placed them in
  /// registers the composition can read.
  public var firmwareCapacity: CPUFirmwareCapacity? {
    .acpiCPPC(highestPerformance: highestPerformance, nominalPerformance: nominalPerformance)
  }
}

/// Resolve every level-like `_CPC` input through one register-port read
/// closure.
///
/// The closure is composition's exact hardware access boundary. It receives
/// the immutable register descriptor and returns the enclosing port word,
/// or nil when that register cannot currently be read. Integer evidence is
/// used directly. A failure of any implemented input invalidates the whole
/// resolution because autonomous control, capacity selection and frequency
/// ceilings must never mix numbers from different firmware states. The
/// helper performs no caching and no AML evaluation: after Notify 0x83 or
/// 0x85 the composition first re-evaluates `_CPC` when that object is
/// dynamic, then passes the resulting control evidence here.
public func acpiResolveCollaborativePerformanceLevels(
  _ control: AcpiCollaborativeControl,
  readRegister: (AcpiPerformanceRegister) -> UInt64?
) -> Result<AcpiCollaborativePerformanceLevels, AcpiCollaborativePerformanceResolutionFailure> {
  func scalar(
    _ evidence: AcpiPerformanceValue, field: AcpiCollaborativePerformanceField
  ) -> Result<UInt32?, AcpiCollaborativePerformanceResolutionFailure> {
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
  func required(
    _ evidence: AcpiPerformanceValue, field: AcpiCollaborativePerformanceField
  ) -> Result<UInt32, AcpiCollaborativePerformanceResolutionFailure> {
    scalar(evidence, field: field).flatMap { value in
      guard let value else { return .failure(.missingRequired(field)) }
      return .success(value)
    }
  }
  func optional(
    _ evidence: AcpiPerformanceValue, field: AcpiCollaborativePerformanceField
  ) -> Result<UInt32?, AcpiCollaborativePerformanceResolutionFailure> {
    scalar(evidence, field: field)
  }

  let highest: UInt32
  switch required(control.highestPerformance, field: .highestPerformance) {
  case .success(let value): highest = value
  case .failure(let failure): return .failure(failure)
  }
  let nominal: UInt32
  switch required(control.nominalPerformance, field: .nominalPerformance) {
  case .success(let value): nominal = value
  case .failure(let failure): return .failure(failure)
  }
  let lowestNonlinear: UInt32
  switch required(control.lowestNonlinearPerformance, field: .lowestNonlinearPerformance) {
  case .success(let value): lowestNonlinear = value
  case .failure(let failure): return .failure(failure)
  }
  let lowest: UInt32
  switch required(control.lowestPerformance, field: .lowestPerformance) {
  case .success(let value): lowest = value
  case .failure(let failure): return .failure(failure)
  }
  let guaranteed: UInt32?
  switch optional(control.guaranteedPerformance, field: .guaranteedPerformance) {
  case .success(let value): guaranteed = value
  case .failure(let failure): return .failure(failure)
  }
  let reference: UInt32?
  switch optional(control.referencePerformance, field: .referencePerformance) {
  case .success(let value): reference = value
  case .failure(let failure): return .failure(failure)
  }
  let lowestFrequencyMHz: UInt32?
  switch optional(control.lowestFrequencyMHz, field: .lowestFrequency) {
  case .success(let value): lowestFrequencyMHz = value
  case .failure(let failure): return .failure(failure)
  }
  let nominalFrequencyMHz: UInt32?
  switch optional(control.nominalFrequencyMHz, field: .nominalFrequency) {
  case .success(let value): nominalFrequencyMHz = value
  case .failure(let failure): return .failure(failure)
  }
  guard lowest <= lowestNonlinear, lowestNonlinear <= nominal, nominal <= highest else {
    return .failure(.inconsistentOrdering)
  }
  return .success(
    AcpiCollaborativePerformanceLevels(
      highestPerformance: highest, nominalPerformance: nominal,
      lowestNonlinearPerformance: lowestNonlinear, lowestPerformance: lowest,
      guaranteedPerformance: guaranteed, referencePerformance: reference,
      lowestFrequencyHz: lowestFrequencyMHz.map { UInt64($0) * 1_000_000 },
      nominalFrequencyHz: nominalFrequencyMHz.map { UInt64($0) * 1_000_000 }))
}
