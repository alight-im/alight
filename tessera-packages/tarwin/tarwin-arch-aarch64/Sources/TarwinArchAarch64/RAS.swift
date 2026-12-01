/// Corrected-error encoding in ERR<n>STATUS.CE (RAS System Architecture v1p1/v2).
public enum ArmRASCorrectedError: UInt8, Equatable, Sendable {
  case none = 0
  case transient = 1
  case corrected = 2
  case persistent = 3
}

/// Uncorrected-error type in ERR<n>STATUS.UET.
public enum ArmRASUncorrectedErrorType: UInt8, Equatable, Sendable {
  case uncontainable = 0
  case unrecoverable = 1
  case latentOrRestartable = 2
  case signaledOrRecoverable = 3
}

/// The architecturally defined primary error code in ERR<n>STATUS.SERR.
/// Unknown and implementation-reserved encodings are preserved rather than
/// collapsed: they are still evidence in a machine-check record.
public struct ArmRASPrimaryErrorCode: Equatable, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let none = Self(rawValue: 0x00)
  public static let implementationDefined = Self(rawValue: 0x01)
  public static let internalMemoryData = Self(rawValue: 0x02)
  public static let implementationDefinedPin = Self(rawValue: 0x03)
  public static let assertionFailure = Self(rawValue: 0x04)
  public static let internalDataPath = Self(rawValue: 0x05)
  public static let associativeMemoryData = Self(rawValue: 0x06)
  public static let associativeMemoryAddressControl = Self(rawValue: 0x07)
  public static let tlbData = Self(rawValue: 0x08)
  public static let tlbAddressControl = Self(rawValue: 0x09)
  public static let producerData = Self(rawValue: 0x0a)
  public static let producerAddressControl = Self(rawValue: 0x0b)
  public static let externalMemoryData = Self(rawValue: 0x0c)
  public static let illegalAddress = Self(rawValue: 0x0d)
  public static let illegalAccess = Self(rawValue: 0x0e)
  public static let illegalState = Self(rawValue: 0x0f)
  public static let internalDataRegister = Self(rawValue: 0x10)
  public static let internalControlRegister = Self(rawValue: 0x11)
  public static let completerErrorResponse = Self(rawValue: 0x12)
  public static let externalTimeout = Self(rawValue: 0x13)
  public static let internalTimeout = Self(rawValue: 0x14)
  public static let completerDeferredUnsupported = Self(rawValue: 0x15)
  public static let requesterDeferredUnsupported = Self(rawValue: 0x16)
  public static let completerDeferredPassedThrough = Self(rawValue: 0x17)
  public static let requesterDeferredPassedThrough = Self(rawValue: 0x18)
  public static let pcieErrorLog = Self(rawValue: 0x19)
  public static let otherInternalError = Self(rawValue: 0x1a)

  @_semantics("tarwin.context.any")
  public var isArchitecturallyDefined: Bool { rawValue <= 0x1a }
}

/// A normal RAS error-record primary status value. The field positions are
/// the RAS System Architecture v1p1 encoding also used by normal v2 records;
/// continuation records and RAS-agent proxies are identified through
/// `ArmRASErrorFeature.kind` and are not interpreted by this type.
public struct ArmRASErrorStatus: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  private func bit(_ index: UInt8) -> Bool { rawValue & (UInt64(1) << index) != 0 }

  @_semantics("tarwin.context.any")
  public var addressValid: Bool { bit(31) }
  @_semantics("tarwin.context.any")
  public var valid: Bool { bit(30) }
  @_semantics("tarwin.context.any")
  public var uncorrected: Bool { bit(29) }
  @_semantics("tarwin.context.any")
  public var errorReported: Bool { bit(28) }
  @_semantics("tarwin.context.any")
  public var overflow: Bool { bit(27) }
  @_semantics("tarwin.context.any")
  public var miscellaneousValid: Bool { bit(26) }
  @_semantics("tarwin.context.any")
  public var corrected: ArmRASCorrectedError {
    ArmRASCorrectedError(rawValue: UInt8((rawValue >> 24) & 3)) ?? .none
  }
  @_semantics("tarwin.context.any")
  public var deferred: Bool { bit(23) }
  @_semantics("tarwin.context.any")
  public var poison: Bool { bit(22) }
  @_semantics("tarwin.context.any")
  public var uncorrectedType: ArmRASUncorrectedErrorType {
    ArmRASUncorrectedErrorType(rawValue: UInt8((rawValue >> 20) & 3)) ?? .uncontainable
  }
  @_semantics("tarwin.context.any")
  public var critical: Bool { bit(19) }
  @_semantics("tarwin.context.any")
  public var resetValid: Bool { bit(18) }
  @_semantics("tarwin.context.any")
  public var resetValid2: Bool { bit(17) }
  @_semantics("tarwin.context.any")
  public var implementationErrorCode: UInt8 { UInt8((rawValue >> 8) & 0xff) }
  @_semantics("tarwin.context.any")
  public var primaryErrorCode: ArmRASPrimaryErrorCode {
    ArmRASPrimaryErrorCode(rawValue: UInt8(rawValue & 0xff))
  }

  /// The single-write acknowledgment sequence recommended by the Arm RAS
  /// architecture: write one to every nonzero W1C field and zero to the RW
  /// syndrome fields. Bits that were zero remain zero. Multi-bit W1C fields
  /// are written as all ones because W1C semantics clear each bit separately.
  /// Software must read the register back: a newly recorded error makes the
  /// acknowledgment incomplete rather than being silently discarded.
  @_semantics("tarwin.context.any")
  public func acknowledgmentValue() -> UInt64 {
    var value: UInt64 = 0
    if addressValid { value |= UInt64(1) << 31 }
    if valid { value |= UInt64(1) << 30 }
    if uncorrected { value |= UInt64(1) << 29 }
    if errorReported { value |= UInt64(1) << 28 }
    if overflow { value |= UInt64(1) << 27 }
    if miscellaneousValid { value |= UInt64(1) << 26 }
    if corrected != .none { value |= UInt64(3) << 24 }
    if deferred { value |= UInt64(1) << 23 }
    if poison { value |= UInt64(1) << 22 }
    if uncorrected { value |= UInt64(3) << 20 }
    if critical { value |= UInt64(1) << 19 }
    if resetValid { value |= UInt64(1) << 18 }
    if resetValid2 { value |= UInt64(1) << 17 }
    return value
  }
}

public enum ArmRASRecordKind: UInt8, Equatable, Sendable {
  /// ED=01/10: a normal record and the first record owned by its node.
  case normalFirst = 0
  /// ED=00 and ERT=00: a normal record that is not its node's first record.
  /// Whether the index itself is implemented is established by ERRIDR.NUM.
  case normalSubordinate = 1
  /// ED=00 and ERT=01 in RASv2: continuation syndrome for the previous record.
  case continuation = 2
  /// ED=11 and ERT=01 in RASv2: a proxy for a RAS agent, not a true record.
  case proxy = 3
  /// Reserved combinations must not be interpreted as memory-error syndrome.
  case reserved = 4
}

/// ERR<n>FR record-type fields. Feature capability bits are deliberately left
/// to platform discovery; Tarwin's memory-error handling needs the record kind
/// to avoid interpreting continuation or proxy syndrome as a normal record.
public struct ArmRASErrorFeature: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var errorReportingLogging: UInt8 { UInt8(rawValue & 3) }
  @_semantics("tarwin.context.any")
  public var errorRecordType: UInt8 { UInt8((rawValue >> 2) & 3) }

  @_semantics("tarwin.context.any")
  public var kind: ArmRASRecordKind {
    let ed = errorReportingLogging
    let ert = errorRecordType
    if ed == 1 || ed == 2 { return .normalFirst }
    if ed == 0 && ert == 0 { return .normalSubordinate }
    if ed == 0 && ert == 1 { return .continuation }
    if ed == 3 && ert == 1 { return .proxy }
    return .reserved
  }

  @_semantics("tarwin.context.any")
  public var isNormalRecord: Bool { kind == .normalFirst || kind == .normalSubordinate }
}

/// ERR<n>ADDR. PADDR is usable as a non-secure physical address only when all
/// correctness bits say so. A virtual, incorrect, secure-only or
/// incorrect-attribute address is never used to retire memory.
public struct ArmRASErrorAddress: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  private func bit(_ index: UInt8) -> Bool { rawValue & (UInt64(1) << index) != 0 }

  @_semantics("tarwin.context.any")
  public var nonSecure: Bool { bit(63) }
  @_semantics("tarwin.context.any")
  public var securityIncorrect: Bool { bit(62) }
  @_semantics("tarwin.context.any")
  public var addressIncorrect: Bool { bit(61) }
  @_semantics("tarwin.context.any")
  public var isVirtualAddress: Bool { bit(60) }
  @_semantics("tarwin.context.any")
  public var physicalAddressSpaceExtension: Bool { bit(59) }
  @_semantics("tarwin.context.any")
  public var physicalAddress: UInt64 { rawValue & 0x00ff_ffff_ffff_ffff }

  /// The exact non-secure PADDR when the record proves it is correct. FEAT_RME
  /// systems use NS=1,NSE=0 for the Non-secure physical address space; NSE is
  /// RES0 elsewhere and zero is therefore required on every supported system.
  @_semantics("tarwin.context.any")
  public var usableNonSecurePhysicalAddress: UInt64? {
    guard nonSecure, !physicalAddressSpaceExtension, !securityIncorrect,
      !addressIncorrect, !isVirtualAddress
    else { return nil }
    return physicalAddress
  }
}

public struct ArmRASErrorRecord: Equatable, Sendable {
  public let index: UInt16
  public let feature: ArmRASErrorFeature
  public let status: ArmRASErrorStatus
  public let address: ArmRASErrorAddress

  @_semantics("tarwin.context.any")
  public init(
    index: UInt16, feature: ArmRASErrorFeature,
    status: ArmRASErrorStatus, address: ArmRASErrorAddress
  ) {
    self.index = index
    self.feature = feature
    self.status = status
    self.address = address
  }

  @_semantics("tarwin.context.any")
  public var isActionableMemoryRecord: Bool {
    feature.isNormalRecord && status.valid
      && (status.uncorrected || status.deferred || status.corrected != .none)
  }
}

public enum ArmMemoryErrorOwnership: UInt8, Equatable, Sendable {
  /// Trusted reverse mappings prove every mapper of this page is user memory.
  case userOnly = 0
  case kernel = 1
  case unknown = 2
}

/// The architecture-neutral disposition evidence produced from one RAS record.
/// Ownership lookup, process termination, reverse-page retirement and the
/// final panic are composition operations; this value states exactly which of
/// them section 18.5 requires.
public struct ArmMemoryErrorAction: Equatable, Sendable {
  public let physicalPage: UInt64?
  public let countCorrected: Bool
  public let retirePage: Bool
  public let terminateUserMappings: Bool
  public let panic: Bool
  public let diagnosticOnly: Bool

  @_semantics("tarwin.context.any")
  public init(
    physicalPage: UInt64?, countCorrected: Bool = false, retirePage: Bool = false,
    terminateUserMappings: Bool = false, panic: Bool = false, diagnosticOnly: Bool = false
  ) {
    self.physicalPage = physicalPage
    self.countCorrected = countCorrected
    self.retirePage = retirePage
    self.terminateUserMappings = terminateUserMappings
    self.panic = panic
    self.diagnosticOnly = diagnosticOnly
  }
}

@_semantics("tarwin.context.any")
private func armRASPageNumber(_ address: UInt64, pageSize: UInt64) -> UInt64? {
  guard pageSize != 0, pageSize & (pageSize - 1) == 0 else { return nil }
  return address & ~(pageSize - 1)
}

/// Apply Tarwin §18.5 to one valid normal RAS record. Uncorrected records have
/// priority over deferred records, which have priority over corrected records.
/// A deferred error is treated with the same page isolation urgency as an
/// uncorrected error: it is uncorrected by definition and may be poison whose
/// consumption must be prevented before it reaches user or kernel state.
///
/// `correctedErrorCount` is the trusted per-page count before this record.
/// `retirementThreshold` is a composition policy input because the spec
/// requires thresholded retirement but intentionally does not choose the
/// threshold. Unknown ownership or a non-actionable address can never be
/// treated as user memory: section 18.5 permits process termination only when
/// trusted reverse mappings prove the error is confined to user pages.
@_semantics("tarwin.context.any")
public func armMemoryErrorAction(
  record: ArmRASErrorRecord, pageSize: UInt64,
  ownership: ArmMemoryErrorOwnership, correctedErrorCount: UInt64,
  retirementThreshold: UInt64
) -> ArmMemoryErrorAction? {
  guard retirementThreshold != 0, record.feature.isNormalRecord,
    record.status.valid, record.isActionableMemoryRecord
  else { return nil }
  let page = record.status.addressValid
    ? record.address.usableNonSecurePhysicalAddress.flatMap {
      armRASPageNumber($0, pageSize: pageSize)
    }
    : nil

  if record.status.uncorrected || record.status.deferred {
    guard let page, ownership == .userOnly else {
      return ArmMemoryErrorAction(physicalPage: page, panic: true)
    }
    return ArmMemoryErrorAction(
      physicalPage: page, retirePage: true, terminateUserMappings: true)
  }

  guard let page else {
    return ArmMemoryErrorAction(physicalPage: nil, diagnosticOnly: true)
  }
  let count = correctedErrorCount == UInt64.max ? UInt64.max : correctedErrorCount + 1
  return ArmMemoryErrorAction(
    physicalPage: page, countCorrected: true, retirePage: count >= retirementThreshold)
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_erridr") private func readERRIDR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_errselr") private func readERRSELR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_errselr") private func writeERRSELR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_erxfr") private func readERXFR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_erxstatus") private func readERXSTATUS() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_write_erxstatus") private func writeERXSTATUS(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_erxaddr") private func readERXADDR() -> UInt64

  /// Error-record system-register access. FEAT_RAS presence is feature
  /// evidence collected before this interface is called; these primitives do
  /// not infer support from a nonzero read because an out-of-range or absent
  /// register may be UNDEFINED, RAZ or implementation defined.
  public enum ArmRASSystemRegisters {
    @_semantics("tarwin.context.any")
    public static func errorRecordCount() -> UInt16 {
      UInt16(readERRIDR() & 0xffff)
    }

    /// Select an implemented record. A write is verified by reading SEL back;
    /// out-of-range indices are never written because their readback and even
    /// their exception behavior are implementation defined.
    @_semantics("tarwin.context.any")
    public static func select(record index: UInt16) -> Bool {
      guard index < errorRecordCount() else { return false }
      writeERRSELR(UInt64(index))
      return readERRSELR() & 0xffff == UInt64(index)
    }

    /// Read the currently selected record. The caller owns serialization of
    /// ERRSELR/ERX* on this CPU and masks interrupts or otherwise prevents a
    /// second reader from changing the selection between the accesses.
    @_semantics("tarwin.context.any")
    public static func readSelected() -> (feature: ArmRASErrorFeature, status: ArmRASErrorStatus, address: ArmRASErrorAddress) {
      (
        ArmRASErrorFeature(rawValue: readERXFR()),
        ArmRASErrorStatus(rawValue: readERXSTATUS()),
        ArmRASErrorAddress(rawValue: readERXADDR())
      )
    }

    /// Acknowledge the exact status value previously read. The RAS
    /// architecture requires one write containing ones in every nonzero W1C
    /// field and zeros in RW syndrome fields, then a readback to catch a new
    /// error that arrived between read and clear. False means the record is
    /// still valid and must be read again rather than retrying blindly with
    /// the stale acknowledgment.
    @_semantics("tarwin.context.any")
    public static func acknowledgeSelected(_ status: ArmRASErrorStatus) -> Bool {
      writeERXSTATUS(status.acknowledgmentValue())
      return !ArmRASErrorStatus(rawValue: readERXSTATUS()).valid
    }
  }
#endif
