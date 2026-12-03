/// The architectural IA32_MCi_STATUS bits Tarwin needs for memory-error
/// disposition. Vendor-specific syndrome remains available in the raw value;
/// unknown implementation bits are evidence, never a reason to pretend that a
/// valid memory-controller error did not occur.
public struct X64MCAStatus: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  private func bit(_ index: UInt8) -> Bool { rawValue & (UInt64(1) << index) != 0 }

  @_semantics("tarwin.context.any")
  public var valid: Bool { bit(63) }
  @_semantics("tarwin.context.any")
  public var overflow: Bool { bit(62) }
  @_semantics("tarwin.context.any")
  public var uncorrected: Bool { bit(61) }
  @_semantics("tarwin.context.any")
  public var enabled: Bool { bit(60) }
  @_semantics("tarwin.context.any")
  public var miscellaneousValid: Bool { bit(59) }
  @_semantics("tarwin.context.any")
  public var addressValid: Bool { bit(58) }
  @_semantics("tarwin.context.any")
  public var processorContextCorrupt: Bool { bit(57) }
  @_semantics("tarwin.context.any")
  public var signaled: Bool { bit(56) }
  @_semantics("tarwin.context.any")
  public var actionRequired: Bool { bit(55) }

  /// AMD's deferred-error and poison bits. They are not interpreted on Intel
  /// records because the same positions are implementation-specific there.
  @_semantics("tarwin.context.any")
  public var amdDeferred: Bool { bit(44) }
  @_semantics("tarwin.context.any")
  public var amdPoison: Bool { bit(43) }

  /// The architectural MCA error code in bits 15:0.
  @_semantics("tarwin.context.any")
  public var mcaErrorCode: UInt16 { UInt16(rawValue & 0xffff) }
  /// The model-specific error code in bits 31:16. AMD's extended error code
  /// is the low six bits of this field.
  @_semantics("tarwin.context.any")
  public var modelSpecificErrorCode: UInt16 { UInt16((rawValue >> 16) & 0xffff) }

  /// Intel's compound memory-controller encoding has bit 7 set, bits 8...11
  /// and 13...15 clear, and ignores filter bit 12. Bits 0...6 carry the
  /// error type and memory-controller channel, so every channel is a memory
  /// error rather than only the two channels used by early firmware probes.
  @_semantics("tarwin.context.any")
  public var isIntelMemoryControllerError: Bool { rawValue & 0xef80 == 0x80 }

  /// AMD memory-controller records are identified by trusted bank-type
  /// evidence; the architectural record itself must have a zero extended
  /// error code for the memory-controller error classes Tarwin can contain.
  @_semantics("tarwin.context.any")
  public var hasZeroAMDExtendedErrorCode: Bool { modelSpecificErrorCode & 0x3f == 0 }
}

/// Trusted evidence that a bank belongs to a memory controller. Intel memory
/// controller recognition is architectural in the status error code. AMD bank
/// layout is model and SMCA dependent, so platform discovery must prove UMC
/// ownership before choosing that case; this type never guesses from a bank
/// number.
public enum X64MCAMemoryControllerEvidence: UInt8, Equatable, Sendable {
  case intelArchitecturalErrorCode = 0
  case amdUnifiedMemoryController = 1
}

public enum X64MemoryErrorOwnership: UInt8, Equatable, Sendable {
  /// Trusted reverse mappings prove every mapper of this page is user memory.
  case userOnly = 0
  case kernel = 1
  case unknown = 2
}

/// The architecture-neutral disposition evidence produced from one MCA
/// record. Ownership lookup, process termination, reverse-page retirement and
/// the final panic are composition operations; this value states exactly
/// which of them section 18.5 requires.
public struct X64MemoryErrorAction: Equatable, Sendable {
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
private func x64MCAValidMemoryControllerRecord(
  _ status: X64MCAStatus, evidence: X64MCAMemoryControllerEvidence
) -> Bool {
  guard status.valid else { return false }
  switch evidence {
  case .intelArchitecturalErrorCode:
    return status.isIntelMemoryControllerError
  case .amdUnifiedMemoryController:
    return status.hasZeroAMDExtendedErrorCode
  }
}

/// Extract the 4 KiB page containing a physical MCA address. The MISC
/// address-mode field must say physical address and its LSB field must be no
/// coarser than a page (at most 12). Finer granularity is rounded down to the
/// Tarwin page because section 18.5 owns retirement in 4 KiB pages on x64.
@_semantics("tarwin.context.any")
private func x64MCAPhysicalPage(
  status: X64MCAStatus, address: UInt64, misc: UInt64, physicalBits: UInt8
) -> UInt64? {
  guard status.addressValid, status.miscellaneousValid,
    (12...52).contains(physicalBits), address >> physicalBits == 0,
    (misc >> 6) & 7 == 2
  else { return nil }
  let lsb = misc & 0x3f
  guard lsb <= 12 else { return nil }
  let granularityMask = (UInt64(1) << lsb) - 1
  return (address & ~granularityMask) & ~UInt64(4095)
}

/// Apply Tarwin §18.5 to one valid memory-controller MCA record. Corrected
/// reports are counted only when their physical page is unambiguous. EN is
/// signaling metadata rather than error validity, so a valid not-enabled
/// record is still memory-error evidence; hardware overflow makes the accumulated value a lower bound, never a reason to drop
/// the valid report being decoded. AMD deferred and poison records are
/// uncorrected for containment even when UC is clear. Unknown ownership or an
/// unlocatable uncorrected record panics rather than risking kernel memory.
@_semantics("tarwin.context.any")
public func x64MemoryErrorAction(
  status rawStatus: UInt64, address: UInt64, misc: UInt64, physicalBits: UInt8,
  evidence: X64MCAMemoryControllerEvidence,
  ownership: X64MemoryErrorOwnership, correctedErrorCount: UInt64,
  retirementThreshold: UInt64
) -> X64MemoryErrorAction? {
  let status = X64MCAStatus(rawValue: rawStatus)
  guard retirementThreshold != 0,
    x64MCAValidMemoryControllerRecord(status, evidence: evidence)
  else { return nil }
  let page = x64MCAPhysicalPage(
    status: status, address: address, misc: misc, physicalBits: physicalBits)

  let amdUncorrected = evidence == .amdUnifiedMemoryController
    && (status.amdDeferred || status.amdPoison)
  if status.processorContextCorrupt || status.uncorrected || amdUncorrected {
    guard !status.processorContextCorrupt, let page, ownership == .userOnly else {
      return X64MemoryErrorAction(physicalPage: page, panic: true)
    }
    return X64MemoryErrorAction(
      physicalPage: page, retirePage: true, terminateUserMappings: true)
  }

  guard let page else {
    return X64MemoryErrorAction(physicalPage: nil, diagnosticOnly: true)
  }
  let count = correctedErrorCount == UInt64.max ? UInt64.max : correctedErrorCount + 1
  return X64MemoryErrorAction(
    physicalPage: page, countCorrected: true, retirePage: count >= retirementThreshold)
}

/// Intel architectural MCA memory-controller corrected errors whose current
/// report can be counted exactly against one page. A nil result is
/// unclassified evidence: preserve the bank and escalate, never clear it or
/// attribute it to a guessed frame. Overflow and severe or inconsistent
/// machine-check state are rejected because exact counting cannot be proved;
/// `x64MemoryErrorAction` is the complete section 18.5 disposition path.
@_semantics("tarwin.context.any")
public func x64CorrectedMemoryPage(status rawStatus: UInt64, address: UInt64, misc: UInt64,
  physicalBits: UInt8) -> UInt64? {
  let status = X64MCAStatus(rawValue: rawStatus)
  guard status.valid, status.miscellaneousValid, status.addressValid,
    !status.overflow, !status.uncorrected, !status.processorContextCorrupt,
    !status.signaled, !status.actionRequired, status.isIntelMemoryControllerError
  else { return nil }
  return x64MCAPhysicalPage(
    status: status, address: address, misc: misc, physicalBits: physicalBits)
}
