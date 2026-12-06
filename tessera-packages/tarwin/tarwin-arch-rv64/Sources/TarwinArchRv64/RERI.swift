/// RISC-V RAS Error-record Register Interface (RERI) architecture support.
///
/// RERI is the standard memory-mapped error-reporting interface that rv64
/// uses where a platform implements it. The registers are little-endian,
/// 8-byte aligned and organized as one 64-byte bank header followed by as
/// many as 63 fixed-size records. This file owns the architectural encoding,
/// exact WARL control publication, the overwrite rules, atomic record
/// consumption and conversion of containable memory-error reports into the
/// package's section 18.5 disposition evidence.
///
/// Platform discovery still owns finding banks, routing their low or high
/// priority RAS signals and interpreting component-specific information. A
/// nonzero custom field or an implementation-defined `info` word is evidence
/// for that decoder, never something this file guesses. WARL publication is
/// accepted only by readback of the controlled reporting bits: a hardwired or
/// narrower implementation is exact evidence, not an error to be hidden.
public enum RvRERILayout {
  /// Bytes in the memory-mapped bank header.
  public static let bankHeaderBytes: UInt64 = 64
  /// Bytes in one fixed-size error record.
  public static let recordBytes: UInt64 = 64
  /// The architectural record-count limit of one bank.
  public static let maximumRecordCount: UInt8 = 63

  public static let vendorAndImplementationOffset: UInt64 = 0
  public static let bankInfoOffset: UInt64 = 8
  public static let validSummaryOffset: UInt64 = 16
  public static let customOffset: UInt64 = 56

  /// Bytes occupied by a bank with `recordCount` implemented records.
  @_semantics("tarwin.context.any")
  public static func bankBytes(recordCount: UInt8) -> UInt64? {
    guard recordCount >= 1, recordCount <= maximumRecordCount else { return nil }
    return bankHeaderBytes + recordBytes * UInt64(recordCount)
  }

  /// Offset of record `index` in its bank. Indices are zero based and the
  /// valid summary uses bit zero of its bitmap for this first record.
  @_semantics("tarwin.context.any")
  public static func recordOffset(index: UInt8) -> UInt64? {
    guard index < maximumRecordCount else { return nil }
    return bankHeaderBytes + recordBytes * UInt64(index)
  }

  /// Offset of one record register in the bank, or nil when either the
  /// record index or the record count is architecturally impossible.
  @_semantics("tarwin.context.any")
  public static func registerOffset(
    record index: UInt8, register: RvRERIRecordRegister
  ) -> UInt64? {
    guard let recordBase = recordOffset(index: index) else { return nil }
    return recordBase + register.rawValue
  }
}

/// Registers of one 64-byte RERI error record. Values are offsets from the
/// record base; the trailing sixteen bytes of every record are reserved.
public enum RvRERIRecordRegister: UInt64, Sendable {
  case control = 0
  case status = 8
  case addressOrInfo = 16
  case info = 24
  case supplementalInfo = 32
  case timestamp = 40
}

/// Decoded `bank_info` evidence. Version one, layout zero is the only layout
/// this implementation interprets. The low instance identity is diagnostic;
/// zero may mean either the first instance or an unimplemented field, so it
/// is not used as a unique machine identity.
public struct RvRERIBankInfo: Equatable, Sendable {
  public let rawValue: UInt64
  public let instanceID: UInt16
  public let recordCount: UInt8

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    let version = UInt8(rawValue >> 56)
    let layout = UInt8((rawValue >> 22) & 3)
    let recordCount = UInt8((rawValue >> 16) & 0x3f)
    guard version == 1, layout == 0, recordCount >= 1,
      recordCount <= RvRERILayout.maximumRecordCount
    else { return nil }
    self.rawValue = rawValue
    instanceID = UInt16(rawValue & 0xffff)
    self.recordCount = recordCount
  }

  /// Construct the architectural `bank_info` word. This is primarily a test
  /// and model encoder; real hardware remains the source of discovery.
  @_semantics("tarwin.context.any")
  public static func encode(instanceID: UInt16, recordCount: UInt8) -> UInt64? {
    guard recordCount >= 1, recordCount <= RvRERILayout.maximumRecordCount
    else { return nil }
    return UInt64(instanceID) | UInt64(recordCount) << 16 | UInt64(1) << 56
  }
}

/// Complete immutable header evidence of one RERI bank.
public struct RvRERIBankHeader: Equatable, Sendable {
  public let vendorID: UInt32
  public let implementationID: UInt32
  public let info: RvRERIBankInfo
  public let validSummary: RvRERIValidSummary
  /// The bank-header custom word. Its meaning is selected by vendor and
  /// implementation identity; this package preserves it without interpreting it.
  public let custom: UInt64

  @_semantics("tarwin.context.any")
  public init(
    vendorAndImplementation: UInt64, info: RvRERIBankInfo,
    validSummary: RvRERIValidSummary, custom: UInt64
  ) {
    vendorID = UInt32(vendorAndImplementation & 0xffff_ffff)
    implementationID = UInt32(vendorAndImplementation >> 32)
    self.info = info
    self.validSummary = validSummary
    self.custom = custom
  }
}

/// Decoded `valid_summary`. When the summary-valid bit is clear the bitmap is
/// architecturally zero; a nonzero bitmap in that state is contradictory
/// hardware evidence rather than a hint software may use.
public struct RvRERIValidSummary: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var summaryValid: Bool { rawValue & 1 != 0 }

  /// The record-valid bits, shifted down so record zero is bit zero. Only
  /// the low 63 bits can be nonzero because bit zero of the architectural
  /// register is the summary-valid bit.
  @_semantics("tarwin.context.any")
  public var bitmap: UInt64 { rawValue >> 1 }

  @_semantics("tarwin.context.any")
  public var wellFormed: Bool { summaryValid || bitmap == 0 }

  /// Valid state of record `index` when the summary is implemented. Nil means
  /// the bank provides no summary and software must read each status register.
  @_semantics("tarwin.context.any")
  public func recordIsValid(_ index: UInt8) -> Bool? {
    guard summaryValid, index < RvRERILayout.maximumRecordCount else { return nil }
    return bitmap & (UInt64(1) << UInt64(index)) != 0
  }
}

/// The signaling choices of a RERI error class.
public enum RvRERISignal: UInt8, Equatable, Sendable {
  case disabled = 0
  case lowPriority = 1
  case highPriority = 2
  case platformSpecific = 3
}

/// Exact reporting configuration controlled through `control_i` bits 0...7.
/// Error-injection delay, custom bits and WPRI bits are deliberately not part
/// of this value: publication preserves them so a RAS handler cannot erase an
/// unrelated implementation control merely by enabling reporting.
public struct RvRERIErrorReportingConfiguration: Equatable, Sendable {
  public let loggingEnabled: Bool
  public let correctedCountingEnabled: Bool
  public let correctedSignal: RvRERISignal
  public let deferredSignal: RvRERISignal
  public let uncorrectedSignal: RvRERISignal

  @_semantics("tarwin.context.any")
  public init(
    loggingEnabled: Bool, correctedCountingEnabled: Bool,
    correctedSignal: RvRERISignal, deferredSignal: RvRERISignal,
    uncorrectedSignal: RvRERISignal
  ) {
    self.loggingEnabled = loggingEnabled
    self.correctedCountingEnabled = correctedCountingEnabled
    self.correctedSignal = correctedSignal
    self.deferredSignal = deferredSignal
    self.uncorrectedSignal = uncorrectedSignal
  }

  /// The controlled low eight bits in architectural order.
  @_semantics("tarwin.context.any")
  public var bits: UInt64 {
    (loggingEnabled ? 1 : 0)
      | (correctedCountingEnabled ? UInt64(1) << 1 : 0)
      | UInt64(correctedSignal.rawValue) << 2
      | UInt64(deferredSignal.rawValue) << 4
      | UInt64(uncorrectedSignal.rawValue) << 6
  }

  @_semantics("tarwin.context.any")
  public init?(bits: UInt64) {
    guard bits & ~UInt64(0xff) == 0,
      let corrected = RvRERISignal(rawValue: UInt8((bits >> 2) & 3)),
      let deferred = RvRERISignal(rawValue: UInt8((bits >> 4) & 3)),
      let uncorrected = RvRERISignal(rawValue: UInt8((bits >> 6) & 3))
    else { return nil }
    loggingEnabled = bits & 1 != 0
    correctedCountingEnabled = bits & 2 != 0
    correctedSignal = corrected
    deferredSignal = deferred
    uncorrectedSignal = uncorrected
  }
}

/// Decoded `control_i`. The write-only `srdp` and `sinv` bits are exposed as
/// command bits for model completeness; hardware reads them as zero and the
/// publication helpers mask them out of preserved state.
public struct RvRERIControl: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var reportingConfiguration: RvRERIErrorReportingConfiguration? {
    RvRERIErrorReportingConfiguration(bits: rawValue & 0xff)
  }

  /// Error-injection delay. Zero disables injection; nonzero behavior and its
  /// countdown rate are implementation-defined by the RERI contract.
  @_semantics("tarwin.context.any")
  public var errorInjectionDelay: UInt16 { UInt16((rawValue >> 32) & 0xffff) }

  @_semantics("tarwin.context.any")
  public var invalidateCommand: Bool { rawValue & (UInt64(1) << 48) != 0 }

  @_semantics("tarwin.context.any")
  public var readInProgressCommand: Bool { rawValue & (UInt64(1) << 49) != 0 }

  /// The architecturally custom four bits. They are preserved exactly by the
  /// reporting publication helper and interpreted only by the platform decoder.
  @_semantics("tarwin.context.any")
  public var custom: UInt8 { UInt8(rawValue >> 60) }

  public static let reportingMask: UInt64 = 0xff
  public static let invalidateBit: UInt64 = UInt64(1) << 48
  public static let readInProgressBit: UInt64 = UInt64(1) << 49
  public static let writeCommandMask: UInt64 = invalidateBit | readInProgressBit
}

/// Corrected/informational/deferred/uncorrected severity, in the ordering
/// used by RERI overwrite rules. Priority inside one class is carried by the
/// status value separately.
public enum RvRERIErrorClass: UInt8, Equatable, Comparable, Sendable {
  case informational = 0
  case corrected = 1
  case uncorrectedDeferred = 2
  case uncorrected = 3

  @_semantics("tarwin.context.any")
  public static func < (left: Self, right: Self) -> Bool {
    left.rawValue < right.rawValue
  }
}

/// Architectural error-code evidence. Codes 0...27 are standard meanings in
/// RERI 1.0, 28...63 are reserved for future standard use and 64...255 are
/// outside the standard namespace. The interpretation of nonstandard codes
/// belongs to the vendor decoder selected by `vendor_n_imp_id`.
public struct RvRERIErrorCode: Equatable, Sendable {
  public let rawValue: UInt8

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var isStandard: Bool { rawValue <= 27 }
  @_semantics("tarwin.context.any")
  public var isReservedStandard: Bool { rawValue >= 28 && rawValue <= 63 }
  @_semantics("tarwin.context.any")
  public var isNonstandard: Bool { rawValue >= 64 }

  public static let none = Self(rawValue: 0)
  public static let unspecified = Self(rawValue: 1)
  public static let corruptedDataAccess = Self(rawValue: 2)
  public static let cacheData = Self(rawValue: 3)
  public static let cacheScrub = Self(rawValue: 4)
  public static let cacheAddressControl = Self(rawValue: 5)
  public static let cacheUnspecified = Self(rawValue: 6)
  public static let snoopFilterAddressControl = Self(rawValue: 7)
  public static let snoopFilterUnspecified = Self(rawValue: 8)
  public static let tlbData = Self(rawValue: 9)
  public static let tlbAddressControl = Self(rawValue: 10)
  public static let tlbUnspecified = Self(rawValue: 11)
  public static let hartState = Self(rawValue: 12)
  public static let interruptControllerState = Self(rawValue: 13)
  public static let interconnectData = Self(rawValue: 14)
  public static let interconnectOther = Self(rawValue: 15)
  public static let internalWatchdog = Self(rawValue: 16)
  public static let internalDatapathMemoryOrExecution = Self(rawValue: 17)
  public static let systemMemoryCommandAddress = Self(rawValue: 18)
  public static let systemMemoryUnspecified = Self(rawValue: 19)
  public static let systemMemoryData = Self(rawValue: 20)
  public static let systemMemoryScrub = Self(rawValue: 21)
  public static let protocolIllegalInputOutput = Self(rawValue: 22)
  public static let protocolIllegalUnexpectedState = Self(rawValue: 23)
  public static let protocolTimeout = Self(rawValue: 24)
  public static let systemInternalController = Self(rawValue: 25)
  public static let deferredPassthroughUnsupported = Self(rawValue: 26)
  public static let pcieOrCXLDetected = Self(rawValue: 27)
}

/// Decoded `status_i`. RERI permits sticky class bits to coexist after an
/// overwrite; `highestSeverity` is therefore the highest set class, while the
/// individual bits remain visible as loss evidence. Corrected-error counter
/// fields are meaningful even when the record itself is invalid.
public struct RvRERIStatus: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let validBit: UInt64 = 1
  public static let correctedBit: UInt64 = 1 << 1
  public static let deferredBit: UInt64 = 1 << 2
  public static let uncorrectedBit: UInt64 = 1 << 3
  public static let priorityMask: UInt64 = 3 << 4
  public static let multipleBit: UInt64 = 1 << 6
  public static let containableBit: UInt64 = 1 << 7
  public static let transactionMask: UInt64 = 7 << 8
  public static let infoValidBit: UInt64 = 1 << 11
  public static let addressTypeMask: UInt64 = 0xf << 12
  public static let supplementalValidBit: UInt64 = 1 << 16
  public static let timestampValidBit: UInt64 = 1 << 17
  public static let scrubBit: UInt64 = 1 << 20
  public static let correctedOverflowBit: UInt64 = 1 << 21
  public static let readInProgressBit: UInt64 = 1 << 23
  public static let errorCodeMask: UInt64 = 0xff << 24
  public static let correctedCountMask: UInt64 = 0xffff << 48

  private static let overwrittenSyndromeMask = priorityMask | containableBit | transactionMask
    | infoValidBit | addressTypeMask | supplementalValidBit | timestampValidBit
    | scrubBit | errorCodeMask
  private static let correctedCountingMask = correctedOverflowBit | correctedCountMask

  @_semantics("tarwin.context.any")
  public var valid: Bool { rawValue & Self.validBit != 0 }
  @_semantics("tarwin.context.any")
  public var corrected: Bool { rawValue & Self.correctedBit != 0 }
  @_semantics("tarwin.context.any")
  public var uncorrectedDeferred: Bool { rawValue & Self.deferredBit != 0 }
  @_semantics("tarwin.context.any")
  public var uncorrected: Bool { rawValue & Self.uncorrectedBit != 0 }
  @_semantics("tarwin.context.any")
  public var priority: UInt8 { UInt8((rawValue & Self.priorityMask) >> 4) }
  @_semantics("tarwin.context.any")
  public var multipleOccurrence: Bool { rawValue & Self.multipleBit != 0 }
  @_semantics("tarwin.context.any")
  public var containable: Bool { rawValue & Self.containableBit != 0 }
  /// Transaction type in the architectural three-bit encoding: 0 unspecified,
  /// 1 custom, 2...3 reserved, 4...7 explicit/implicit read/write.
  @_semantics("tarwin.context.any")
  public var transactionType: UInt8 { UInt8((rawValue & Self.transactionMask) >> 8) }
  @_semantics("tarwin.context.any")
  public var infoValid: Bool { rawValue & Self.infoValidBit != 0 }
  /// Address-or-info type: 0 none, 1 supervisor physical, 2 guest physical,
  /// 3 virtual, 4...15 component-specific.
  @_semantics("tarwin.context.any")
  public var addressType: UInt8 { UInt8((rawValue & Self.addressTypeMask) >> 12) }
  @_semantics("tarwin.context.any")
  public var supplementalInfoValid: Bool { rawValue & Self.supplementalValidBit != 0 }
  @_semantics("tarwin.context.any")
  public var timestampValid: Bool { rawValue & Self.timestampValidBit != 0 }
  @_semantics("tarwin.context.any")
  public var scrubbed: Bool { rawValue & Self.scrubBit != 0 }
  @_semantics("tarwin.context.any")
  public var correctedCounterOverflow: Bool { rawValue & Self.correctedOverflowBit != 0 }
  @_semantics("tarwin.context.any")
  public var readInProgress: Bool { rawValue & Self.readInProgressBit != 0 }
  @_semantics("tarwin.context.any")
  public var errorCode: RvRERIErrorCode {
    RvRERIErrorCode(rawValue: UInt8((rawValue & Self.errorCodeMask) >> 24))
  }
  @_semantics("tarwin.context.any")
  public var correctedErrorCount: UInt16 {
    UInt16((rawValue & Self.correctedCountMask) >> 48)
  }

  /// Highest class represented by the sticky severity bits. A valid record
  /// with no class bit is RERI's informational update class.
  @_semantics("tarwin.context.any")
  public var highestSeverity: RvRERIErrorClass {
    if uncorrected { return .uncorrected }
    if uncorrectedDeferred { return .uncorrectedDeferred }
    if corrected { return .corrected }
    return .informational
  }

  /// RERI explicitly recommends restart consideration when a valid record
  /// says multiple uncorrected errors occurred: at least one such record was
  /// lost. Tarwin treats that as unknown-ownership fatal memory evidence when
  /// the record is otherwise being used as memory-error input.
  @_semantics("tarwin.context.any")
  public var lostUncorrectedErrorEvidence: Bool {
    valid && multipleOccurrence && uncorrected
  }

  /// Construct the status of a newly logged hardware error. This encoder is
  /// used by behavioral models and injection tests; production hardware owns
  /// the real register. The corrected count is independent of validity and
  /// may be initialized even for an invalid record.
  @_semantics("tarwin.context.any")
  public init(
    severity: RvRERIErrorClass, priority: UInt8 = 0, containable: Bool = false,
    transactionType: UInt8 = 0, addressType: UInt8 = 0,
    infoValid: Bool = false, supplementalInfoValid: Bool = false,
    timestampValid: Bool = false, scrubbed: Bool = false,
    errorCode: RvRERIErrorCode = .none, valid: Bool = true,
    multipleOccurrence: Bool = false, readInProgress: Bool = true,
    correctedErrorCount: UInt16 = 0, correctedCounterOverflow: Bool = false
  ) {
    var value = valid ? Self.validBit : 0
    switch severity {
    case .informational: break
    case .corrected: value |= Self.correctedBit
    case .uncorrectedDeferred: value |= Self.deferredBit
    case .uncorrected: value |= Self.uncorrectedBit
    }
    if containable { value |= Self.containableBit }
    if infoValid { value |= Self.infoValidBit }
    if supplementalInfoValid { value |= Self.supplementalValidBit }
    if timestampValid { value |= Self.timestampValidBit }
    if scrubbed { value |= Self.scrubBit }
    if multipleOccurrence { value |= Self.multipleBit }
    if readInProgress { value |= Self.readInProgressBit }
    if correctedCounterOverflow { value |= Self.correctedOverflowBit }
    value |= UInt64(priority & 3) << 4
    value |= UInt64(transactionType & 7) << 8
    value |= UInt64(addressType & 0xf) << 12
    value |= UInt64(errorCode.rawValue) << 24
    value |= UInt64(correctedErrorCount) << 48
    rawValue = value
  }

  /// Apply the RERI record-overwrite rules to one hardware error. The model
  /// preserves corrected counting across all overwrites, increments it for a
  /// corrected error and sets its overflow bit exactly on unsigned wrap. It
  /// is a parity model of the specification pseudocode, not a substitute for
  /// hardware: tests use it to prove that Tarwin's consumers understand the
  /// sticky-severity and read-in-progress outcomes that real hardware emits.
  @_semantics("tarwin.context.any")
  public static func hardwareWrite(existing rawExisting: UInt64, new rawNew: UInt64) -> UInt64 {
    let existing = RvRERIStatus(rawValue: rawExisting)
    let new = RvRERIStatus(rawValue: rawNew)
    var result = rawExisting
    var overwrite = false

    if existing.valid {
      if new.highestSeverity > existing.highestSeverity {
        result &= ~multipleBit
        overwrite = true
      }
      if new.highestSeverity == existing.highestSeverity {
        result |= multipleBit
        if new.priority > existing.priority { overwrite = true }
      }
      result &= ~readInProgressBit
      result |= rawNew & (correctedBit | deferredBit | uncorrectedBit)
    } else {
      result &= ~(correctedBit | deferredBit | uncorrectedBit)
      result |= readInProgressBit
      if rawNew & uncorrectedBit != 0 { result |= uncorrectedBit }
      if rawNew & deferredBit != 0, rawNew & uncorrectedBit == 0 { result |= deferredBit }
      if rawNew & correctedBit != 0,
        rawNew & (uncorrectedBit | deferredBit) == 0
      {
        result |= correctedBit
      }
      result &= ~multipleBit
      overwrite = true
    }

    if overwrite {
      result = (result & ~overwrittenSyndromeMask) | (rawNew & overwrittenSyndromeMask)
      result |= validBit
    }

    if new.highestSeverity == .corrected {
      let count = existing.correctedErrorCount
      let overflow = existing.correctedCounterOverflow || count == UInt16.max
      let nextCount = count == UInt16.max ? 0 : count + 1
      result &= ~correctedCountingMask
      if overflow { result |= correctedOverflowBit }
      result |= UInt64(nextCount) << 48
    }
    return result
  }
}

/// One complete read of a RERI record's architectural registers. The snapshot
/// is raw evidence: `info`, `supplementalInfo` and `timestamp` are meaningful
/// only when their status validity bits say so, and `addressOrInfo` only when
/// the address type is nonzero.
public struct RvRERIRecordSnapshot: Equatable, Sendable {
  public let index: UInt8
  public let control: RvRERIControl
  public let status: RvRERIStatus
  public let addressOrInfo: UInt64
  public let info: UInt64
  public let supplementalInfo: UInt64
  public let timestamp: UInt64

  @_semantics("tarwin.context.any")
  public init(
    index: UInt8, control: UInt64, status: UInt64, addressOrInfo: UInt64,
    info: UInt64, supplementalInfo: UInt64, timestamp: UInt64
  ) {
    self.index = index
    self.control = RvRERIControl(rawValue: control)
    self.status = RvRERIStatus(rawValue: status)
    self.addressOrInfo = addressOrInfo
    self.info = info
    self.supplementalInfo = supplementalInfo
    self.timestamp = timestamp
  }
}

/// The low-level register window of one RERI bank. Offsets are bank-relative
/// byte offsets. Implementations return nil or false when the bank is powered
/// down or the interconnect reports an access error; a hardwired-zero WARL
/// field is not an access failure.
public protocol RvRERIBankAccess {
  @_semantics("tarwin.context.any")
  mutating func readRERI(at offset: UInt64) -> UInt64?
  @_semantics("tarwin.context.any")
  mutating func writeRERI(at offset: UInt64, value: UInt64) -> Bool
}

/// Result of reading the three architectural bank-header registers.
public enum RvRERIBankHeaderRead: Equatable, Sendable {
  case unavailable
  case malformed
  case exact(RvRERIBankHeader)
}

/// Read and validate one bank header. A malformed layout or version is not
/// scanned further because future layouts may move even the record registers.
@_semantics("tarwin.context.any")
public func rvRERIReadBankHeader<Access: RvRERIBankAccess>(
  access: inout Access
) -> RvRERIBankHeaderRead {
  guard let vendor = access.readRERI(at: RvRERILayout.vendorAndImplementationOffset),
    let rawInfo = access.readRERI(at: RvRERILayout.bankInfoOffset),
    let rawSummary = access.readRERI(at: RvRERILayout.validSummaryOffset),
    let custom = access.readRERI(at: RvRERILayout.customOffset)
  else { return .unavailable }
  guard let info = RvRERIBankInfo(rawValue: rawInfo) else { return .malformed }
  let summary = RvRERIValidSummary(rawValue: rawSummary)
  guard summary.wellFormed else { return .malformed }
  return .exact(RvRERIBankHeader(
    vendorAndImplementation: vendor, info: info, validSummary: summary, custom: custom))
}

/// Result of publishing the low eight error-reporting control bits.
public enum RvRERIControlPublication: Equatable, Sendable {
  /// Readback exactly implements the requested reporting configuration.
  case exact
  /// A register access failed before publication could be proven.
  case unavailable
  /// The control write itself was refused or signalled an access error.
  case writeRefused
  /// Readback produced a different reporting configuration. WARL narrowing is
  /// explicit in the returned bits so the RAS composition can refuse or use
  /// the exact lesser behavior rather than assume success.
  case notAccepted(readback: UInt64)
}

/// Publish one record's error-reporting configuration with exact readback.
/// All other control bits are preserved except the two write-only command
/// bits, which are always written zero here. The comparison is deliberately
/// limited to the eight controlled bits: WPRI and implementation-defined
/// fields are not ownership of this operation.
@_semantics("tarwin.context.any")
public func rvRERIPublishErrorReporting<Access: RvRERIBankAccess>(
  bank: RvRERIBankInfo, record index: UInt8,
  configuration: RvRERIErrorReportingConfiguration, access: inout Access
) -> RvRERIControlPublication {
  guard index < bank.recordCount,
    let offset = RvRERILayout.registerOffset(record: index, register: .control),
    let current = access.readRERI(at: offset)
  else { return .unavailable }
  let preserved = current & ~(RvRERIControl.reportingMask | RvRERIControl.writeCommandMask)
  let next = preserved | configuration.bits
  guard access.writeRERI(at: offset, value: next) else { return .writeRefused }
  guard let readback = access.readRERI(at: offset) else { return .unavailable }
  let actual = readback & RvRERIControl.reportingMask
  return actual == configuration.bits ? .exact : .notAccepted(readback: actual)
}

/// Outcome of the atomic read/invalidate protocol for one valid RERI record.
public enum RvRERIConsumeOutcome: UInt8, Equatable, Sendable {
  /// No valid error was present when the first status was read.
  case noValidRecord = 0
  /// The returned snapshot is atomic and the record was invalidated.
  case consumed = 1
  /// The returned snapshot is atomic and invalidation succeeded, but a new
  /// error arrived afterwards and left the record valid again.
  case consumedAndNewErrorValid = 2
  /// Hardware overwrote the record while it was being read (`rdip` became
  /// zero with `v` still one). The snapshot is not atomic and is withheld.
  case overwrittenDuringRead = 3
  /// A register read or write failed.
  case accessFailure = 4
}

/// Result of attempting to consume one RERI record. `finalStatus` is always
/// the post-invalidate read when one was reached; consumers use it to decide
/// whether another pass is required. Its corrected counter remains meaningful
/// even when no error record is valid.
public struct RvRERIConsumeResult: Equatable, Sendable {
  public let outcome: RvRERIConsumeOutcome
  public let snapshot: RvRERIRecordSnapshot?
  public let initialStatus: RvRERIStatus?
  public let finalStatus: RvRERIStatus?

  @_semantics("tarwin.context.any")
  public init(
    outcome: RvRERIConsumeOutcome, snapshot: RvRERIRecordSnapshot?,
    initialStatus: RvRERIStatus?, finalStatus: RvRERIStatus?
  ) {
    self.outcome = outcome
    self.snapshot = snapshot
    self.initialStatus = initialStatus
    self.finalStatus = finalStatus
  }
}

/// Consume one valid record using RERI's read-in-progress/invalidate race
/// protocol. The helper never loops: an overwrite is explicit evidence and
/// the caller may re-arm `rdip` and retry after diagnosing it. This preserves
/// bounded execution in interrupt context and avoids hiding a hardware error
/// storm inside architecture code.
@_semantics("tarwin.context.any")
public func rvRERIConsumeRecord<Access: RvRERIBankAccess>(
  bank: RvRERIBankInfo, record index: UInt8, access: inout Access
) -> RvRERIConsumeResult {
  guard index < bank.recordCount,
    let controlOffset = RvRERILayout.registerOffset(record: index, register: .control),
    let statusOffset = RvRERILayout.registerOffset(record: index, register: .status),
    let addressOffset = RvRERILayout.registerOffset(record: index, register: .addressOrInfo),
    let infoOffset = RvRERILayout.registerOffset(record: index, register: .info),
    let supplementalOffset = RvRERILayout.registerOffset(record: index, register: .supplementalInfo),
    let timestampOffset = RvRERILayout.registerOffset(record: index, register: .timestamp)
  else {
    return RvRERIConsumeResult(
      outcome: .accessFailure, snapshot: nil, initialStatus: nil, finalStatus: nil)
  }

  guard let rawInitial = access.readRERI(at: statusOffset) else {
    return RvRERIConsumeResult(
      outcome: .accessFailure, snapshot: nil, initialStatus: nil, finalStatus: nil)
  }
  let initial = RvRERIStatus(rawValue: rawInitial)
  guard initial.valid else {
    return RvRERIConsumeResult(
      outcome: .noValidRecord, snapshot: nil, initialStatus: initial, finalStatus: initial)
  }

  guard let control = access.readRERI(at: controlOffset),
    let addressOrInfo = access.readRERI(at: addressOffset),
    let info = access.readRERI(at: infoOffset),
    let supplementalInfo = access.readRERI(at: supplementalOffset),
    let timestamp = access.readRERI(at: timestampOffset)
  else {
    return RvRERIConsumeResult(
      outcome: .accessFailure, snapshot: nil, initialStatus: initial, finalStatus: nil)
  }

  let invalidateControl = (control & ~RvRERIControl.writeCommandMask)
    | RvRERIControl.invalidateBit
  guard access.writeRERI(at: controlOffset, value: invalidateControl),
    let rawFinal = access.readRERI(at: statusOffset)
  else {
    return RvRERIConsumeResult(
      outcome: .accessFailure, snapshot: nil, initialStatus: initial, finalStatus: nil)
  }
  let final = RvRERIStatus(rawValue: rawFinal)

  if final.valid && !final.readInProgress {
    return RvRERIConsumeResult(
      outcome: .overwrittenDuringRead, snapshot: nil,
      initialStatus: initial, finalStatus: final)
  }

  let snapshot = RvRERIRecordSnapshot(
    index: index, control: control, status: rawInitial, addressOrInfo: addressOrInfo,
    info: info, supplementalInfo: supplementalInfo, timestamp: timestamp)
  return RvRERIConsumeResult(
    outcome: final.valid ? .consumedAndNewErrorValid : .consumed,
    snapshot: snapshot, initialStatus: initial, finalStatus: final)
}

/// Set the read-in-progress bit after an overwrite was observed. This is a
/// separate explicit operation because setting it is part of the retry
/// contract, not a side effect that should be hidden in the consuming read.
@_semantics("tarwin.context.any")
public func rvRERIArmReadInProgress<Access: RvRERIBankAccess>(
  bank: RvRERIBankInfo, record index: UInt8, access: inout Access
) -> Bool {
  guard index < bank.recordCount,
    let offset = RvRERILayout.registerOffset(record: index, register: .control),
    let control = access.readRERI(at: offset)
  else { return false }
  return access.writeRERI(
    at: offset,
    value: (control & ~RvRERIControl.writeCommandMask) | RvRERIControl.readInProgressBit)
}

/// Exact valid-record scan result. Bit zero of the bitmap is record zero.
public enum RvRERIValidRecordsScan: Equatable, Sendable {
  case unavailable
  case malformedSummary
  case exact(bitmap: UInt64)
}

/// Read the valid bits of a complete bank. A hardware summary is trusted only
/// after bits beyond the implemented records prove zero. Without a summary
/// the scan reads each implemented status register once; the maximum cost is
/// therefore architecturally bounded at 63 reads, independent of machine size.
@_semantics("tarwin.context.any")
public func rvRERIReadValidRecords<Access: RvRERIBankAccess>(
  bank: RvRERIBankHeader, access: inout Access
) -> RvRERIValidRecordsScan {
  let countMask = bank.info.recordCount == RvRERILayout.maximumRecordCount
    ? UInt64.max
    : (UInt64(1) << UInt64(bank.info.recordCount)) - 1
  if bank.validSummary.summaryValid {
    let bitmap = bank.validSummary.bitmap
    guard bitmap & ~countMask == 0 else { return .malformedSummary }
    return .exact(bitmap: bitmap)
  }

  var bitmap: UInt64 = 0
  var index: UInt8 = 0
  while index < bank.info.recordCount {
    guard let offset = RvRERILayout.registerOffset(record: index, register: .status),
      let raw = access.readRERI(at: offset)
    else { return .unavailable }
    if RvRERIStatus(rawValue: raw).valid { bitmap |= UInt64(1) << UInt64(index) }
    index += 1
  }
  return .exact(bitmap: bitmap)
}

/// Bitmaps produced by a bounded consume sweep. They are evidence for the
/// RAS composition's retry and panic policy; snapshots themselves are returned
/// by the per-record consume helper because a sweep must not allocate or
/// retain an unbounded queue.
public struct RvRERIConsumeSweep: Equatable, Sendable {
  public private(set) var consumedBitmap: UInt64 = 0
  public private(set) var newErrorBitmap: UInt64 = 0
  public private(set) var overwrittenBitmap: UInt64 = 0
  public private(set) var failedBitmap: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public var complete: Bool { failedBitmap == 0 && overwrittenBitmap == 0 }

  @_semantics("tarwin.context.any")
  public mutating func record(_ index: UInt8, result: RvRERIConsumeResult) {
    let bit = UInt64(1) << UInt64(index)
    switch result.outcome {
    case .noValidRecord: break
    case .consumed: consumedBitmap |= bit
    case .consumedAndNewErrorValid:
      consumedBitmap |= bit
      newErrorBitmap |= bit
    case .overwrittenDuringRead: overwrittenBitmap |= bit
    case .accessFailure: failedBitmap |= bit
    }
  }
}

/// Consume every record named valid by one exact valid-record scan. The sweep
/// is deliberately bounded by the architectural 63-record bank and performs no
/// allocation. It does not retry overwritten records or consume errors that
/// arrive after the scan; those bits are evidence for the caller's next RAS
/// pass rather than a reason for unbounded work in interrupt context.
@_semantics("tarwin.context.any")
public func rvRERIConsumeValidRecords<Access: RvRERIBankAccess>(
  bank: RvRERIBankInfo, validBitmap: UInt64, access: inout Access,
  consume: (UInt8, RvRERIConsumeResult) -> Void
) -> RvRERIConsumeSweep {
  var sweep = RvRERIConsumeSweep()
  var index: UInt8 = 0
  while index < bank.recordCount {
    if validBitmap & (UInt64(1) << UInt64(index)) != 0 {
      let result = rvRERIConsumeRecord(bank: bank, record: index, access: &access)
      sweep.record(index, result: result)
      consume(index, result)
    }
    index += 1
  }
  return sweep
}

/// Normalize one RERI record that the platform decoder has already identified
/// as memory-error evidence into Tarwin's section 18.5 action. RERI itself is
/// component-neutral: the error code, vendor identity and component type are
/// what decide whether an SPA names retirable memory. This helper therefore
/// does not invent that classification; it consumes only the record's severity,
/// containment, address type and address granularity.
///
/// Only supervisor physical addresses can be used directly. Guest physical,
/// virtual and component-specific locations are absent location evidence at
/// this layer because no reverse translation authority is encoded in RERI. A
/// noncontainable uncorrected error, or sticky evidence that an uncorrected
/// error was lost through overwrite, is forced down the panic path by using
/// unknown ownership even when the current address looks user-only.
@_semantics("tarwin.context.any")
public func rvRERIMemoryErrorAction(
  record: RvRERIRecordSnapshot, granularityLog2: UInt8, physicalBits: UInt8,
  ownership: RvMemoryErrorOwnership, correctedErrorCount: UInt64,
  retirementThreshold: UInt64
) -> RvMemoryErrorAction? {
  guard record.status.valid else { return nil }
  let severity = record.status.highestSeverity
  guard severity != .informational else { return nil }
  let mappedSeverity: RvMemoryErrorSeverity = severity == .corrected ? .corrected : .uncorrected
  let address = record.status.addressType == 1 ? record.addressOrInfo : nil
  let fatalUncontained = severity == .uncorrected && !record.status.containable
  let effectiveOwnership = fatalUncontained || record.status.lostUncorrectedErrorEvidence
    ? RvMemoryErrorOwnership.unknown
    : ownership
  return rvMemoryErrorAction(
    severity: mappedSeverity, physicalAddress: address, granularityLog2: granularityLog2,
    physicalBits: physicalBits, ownership: effectiveOwnership,
    correctedErrorCount: correctedErrorCount, retirementThreshold: retirementThreshold)
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// RERI register access through the kernel's architectural MMIO primitive.
  /// RERI does not require an aligned eight-byte access to be single-copy
  /// atomic, so every register is accessed as its two little-endian 32-bit
  /// halves. Writes issue the low half first and the high half second, which
  /// is the required order for the write-only command bits that live in the
  /// high half of `control_i` after their preserved low-half configuration.
  public struct Rv64RERIMMIOAccess: RvRERIBankAccess {
    public let baseAddress: UInt64
    public let byteCount: UInt64
    public let sv57: Bool

    @_semantics("tarwin.context.any")
    public init?(baseAddress: UInt64, recordCount: UInt8, sv57: Bool = false) {
      guard baseAddress != 0, baseAddress & 7 == 0,
        rvCanonicalKernelAddress(baseAddress, sv57: sv57),
        let bytes = RvRERILayout.bankBytes(recordCount: recordCount)
      else { return nil }
      self.baseAddress = baseAddress
      byteCount = bytes
      self.sv57 = sv57
    }

    @_semantics("tarwin.context.any")
    private func accessAddress(at offset: UInt64, byteCount bytes: UInt64) -> UInt64? {
      guard offset & 3 == 0, bytes <= byteCount, offset <= byteCount - bytes else { return nil }
      let (address, overflow) = baseAddress.addingReportingOverflow(offset)
      guard !overflow, address & 3 == 0 else { return nil }
      return address
    }

    /// Read one 64-bit RERI register as two atomic aligned 32-bit halves.
    /// Nil means the address validation or either MMIO transaction failed.
    @_semantics("tarwin.context.any")
    public func readRERI(at offset: UInt64) -> UInt64? {
      guard let lowAddress = accessAddress(at: offset, byteCount: 8),
        let highAddress = accessAddress(at: offset + 4, byteCount: 4),
        let low = rv64MMIORead32(address: lowAddress, sv57: sv57),
        let high = rv64MMIORead32(address: highAddress, sv57: sv57)
      else { return nil }
      return UInt64(low) | UInt64(high) << 32
    }

    /// Write one 64-bit RERI register as low then high 32-bit halves. False
    /// means not both halves were issued; the caller uses readback to learn
    /// the exact resulting WARL state rather than guessing at a partial value.
    @_semantics("tarwin.context.any")
    public func writeRERI(at offset: UInt64, value: UInt64) -> Bool {
      guard let lowAddress = accessAddress(at: offset, byteCount: 8),
        let highAddress = accessAddress(at: offset + 4, byteCount: 4)
      else { return false }
      guard rv64MMIOWrite32(
        address: lowAddress, value: UInt32(truncatingIfNeeded: value), sv57: sv57)
      else { return false }
      return rv64MMIOWrite32(
        address: highAddress, value: UInt32(truncatingIfNeeded: value >> 32), sv57: sv57)
    }
  }
#endif
