/// Severity after decoding a platform's memory-error report. RVA23 does not
/// define a uniform architectural RAS record format, so platform discovery and
/// decoding must reduce implementation records to this exact evidence. A
/// deferred, poisoned or otherwise uncorrected-but-containable error is
/// `.uncorrected`: containment is decided from ownership, not from whether the
/// platform delivered the report synchronously.
public enum RvMemoryErrorSeverity: UInt8, Equatable, Sendable {
  case corrected = 0
  case uncorrected = 1
}

public enum RvMemoryErrorOwnership: UInt8, Equatable, Sendable {
  /// Trusted reverse mappings prove every mapper of this page is user memory.
  case userOnly = 0
  case kernel = 1
  case unknown = 2
}

/// The architecture-neutral disposition evidence produced from one platform
/// memory-error report. Ownership lookup, process termination, reverse-page
/// retirement and the final panic are composition operations; this value
/// states exactly which of them section 18.5 requires.
public struct RvMemoryErrorAction: Equatable, Sendable {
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
private func rvMemoryErrorPage(
  address: UInt64?, granularityLog2: UInt8, physicalBits: UInt8
) -> UInt64? {
  guard let address, granularityLog2 <= 12, (12...56).contains(physicalBits),
    address >> physicalBits == 0
  else { return nil }
  let granularityMask = (UInt64(1) << granularityLog2) - 1
  return (address & ~granularityMask) & ~UInt64(4095)
}

/// Apply Tarwin §18.5 to normalized rv64 memory-error evidence. The platform
/// decoder supplies the system physical address and its granularity in bits.
/// Granularity finer than one 4 KiB page is rounded down to that page;
/// coarser or absent location evidence is diagnostic for corrected errors but
/// panics for uncorrected errors because reverse mappings cannot prove user
/// confinement. Corrected counting is per page, saturating at `UInt64.max`,
/// and retirement occurs when the count reaches the composition threshold.
@_semantics("tarwin.context.any")
public func rvMemoryErrorAction(
  severity: RvMemoryErrorSeverity, physicalAddress: UInt64?,
  granularityLog2: UInt8, physicalBits: UInt8,
  ownership: RvMemoryErrorOwnership, correctedErrorCount: UInt64,
  retirementThreshold: UInt64
) -> RvMemoryErrorAction? {
  guard retirementThreshold != 0 else { return nil }
  let page = rvMemoryErrorPage(
    address: physicalAddress, granularityLog2: granularityLog2, physicalBits: physicalBits)

  if severity == .uncorrected {
    guard let page, ownership == .userOnly else {
      return RvMemoryErrorAction(physicalPage: page, panic: true)
    }
    return RvMemoryErrorAction(
      physicalPage: page, retirePage: true, terminateUserMappings: true)
  }

  guard let page else {
    return RvMemoryErrorAction(physicalPage: nil, diagnosticOnly: true)
  }
  let count = correctedErrorCount == UInt64.max ? UInt64.max : correctedErrorCount + 1
  return RvMemoryErrorAction(
    physicalPage: page, countCorrected: true, retirePage: count >= retirementThreshold)
}
