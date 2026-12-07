/// RISC-V Confidential VM Extension (CoVE) host evidence and ABI validation.
///
/// Tarwin does not infer confidential-computing support from the hypervisor
/// extension. CoVE is a separate firmware/TEE-security-manager contract:
/// supervisor-domain enumeration proves which domain is active, the COVH TSM
/// information structure proves the implementation state and capabilities,
/// and every host physical or guest physical operand is validated before an
/// ECALL can consume it. This file owns those exact portable rules. TVM
/// lifetime, memory ownership, attestation policy and scheduling remain the
/// hypervisor composition; none of these validators is proof that firmware
/// enforced the operation.
///
/// The ABI described here is the RISC-V AP-TEE CoVE SBI interface. Reserved
/// function-selector bits, malformed structure bytes, misaligned addresses,
/// overflowing ranges and unknown capability bits are machine evidence
/// failures, never inputs to normalize into a best-effort confidential VM.
public enum RvCoveSBI {
  /// ASCII extension identifiers exactly as placed in a7.
  public static let supervisorDomainsExtension: UInt32 = 0x5355_5044  // SUPD
  public static let hostExtension: UInt32 = 0x434f_5648  // COVH
  public static let interruptExtension: UInt32 = 0x434f_5649  // COVI
  public static let guestExtension: UInt32 = 0x434f_5647  // COVG

  /// The base CoVE specification owns FIDs 0...1023. CoVE-IO owns
  /// 1024...1087; every larger low-sixteen-bit namespace is unallocated.
  public static let maximumBaseFunction: UInt32 = 1023
  public static let maximumIOFunction: UInt32 = 1087

  /// Encode the CoVE function selector carried in a6: low sixteen bits are
  /// the function, bits 16...25 are zero, and bits 31...26 select one of the
  /// architecturally enumerable supervisor domains. The upper word of a6 is
  /// zero on rv64 and is therefore not representable in this 32-bit type.
  @_semantics("tarwin.context.any")
  public static func functionID(_ function: UInt32, domain: UInt8) -> UInt32? {
    guard function <= maximumIOFunction, domain < 64 else { return nil }
    return (UInt32(domain) << 26) | function
  }

  /// Decode one selector only when its reserved middle bits are exactly zero.
  /// Domain and function are returned as a tuple so a caller cannot confuse
  /// the packed representation with either half.
  @_semantics("tarwin.context.any")
  public static func decodeFunctionID(_ packed: UInt32) -> (function: UInt32, domain: UInt8)? {
    guard packed & 0x03ff_0000 == 0 else { return nil }
    let function = packed & 0xffff
    guard function <= maximumIOFunction else { return nil }
    return (function, UInt8(packed >> 26))
  }

  /// Whether a low sixteen-bit function number is in the base CoVE namespace
  /// rather than the CoVE-IO extension namespace.
  @_semantics("tarwin.context.any")
  public static func isBaseFunction(_ function: UInt32) -> Bool {
    function <= maximumBaseFunction
  }
}

/// Active supervisor domains returned by SUPD FID zero. Domain zero is the
/// hosting domain and is mandatory; a bitmap with bit zero clear is malformed
/// firmware evidence even when other domains are present.
public struct RvCoveActiveDomains: Equatable, Sendable {
  public let bitmap: UInt64

  @_semantics("tarwin.context.any")
  public init?(bitmap: UInt64) {
    guard bitmap & 1 != 0 else { return nil }
    self.bitmap = bitmap
  }

  @_semantics("tarwin.context.any")
  public func contains(domain: UInt8) -> Bool {
    domain < 64 && bitmap & (UInt64(1) << UInt64(domain)) != 0
  }

  /// The number of active domains. This is a fixed-width popcount, never a
  /// scan whose cost depends on the number of domains discovered in earlier
  /// boots or machines.
  @_semantics("tarwin.context.any")
  public var count: UInt32 { UInt32(bitmap.nonzeroBitCount) }

  /// Whether `domain` may be placed in a COVH/COVI function selector.
  @_semantics("tarwin.context.any")
  public func functionID(_ function: UInt32, domain: UInt8) -> UInt32? {
    guard contains(domain: domain) else { return nil }
    return RvCoveSBI.functionID(function, domain: domain)
  }
}

/// The fixed byte layout of the CoVE `tsm_info` structure on rv64. The C ABI
/// aligns every unsigned-long field to eight bytes, leaving bytes 12...15 as
/// padding; those bytes are part of the exact image and must be zero.
public enum RvCoveTSMInfoLayout {
  public static let state = 0
  public static let implementation = 4
  public static let version = 8
  public static let padding = 12
  public static let capabilities = 16
  public static let tvmStatePages = 24
  public static let maximumVCPUs = 32
  public static let vcpuStatePages = 40
  public static let byteCount = 48
}

/// TSM lifecycle states defined by the CoVE host ABI. No other state is
/// meaningful input to Tarwin admission.
public enum RvCoveTSMState: UInt32, Equatable, Sendable {
  case notLoaded = 0
  case loaded = 1
  case ready = 2
}

/// Capabilities jointly implemented by the TSM and hardware. Bits six and
/// above are reserved by the current CoVE interface and are never ignored.
public struct RvCoveTSMCapabilities: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let singleStepPromotion = Self(rawValue: 1 << 0)
  public static let localAttestation = Self(rawValue: 1 << 1)
  public static let remoteAttestation = Self(rawValue: 1 << 2)
  public static let advancedInterruptArchitecture = Self(rawValue: 1 << 3)
  public static let messageSignaledInterruptFiles = Self(rawValue: 1 << 4)
  public static let dynamicMemoryAllocation = Self(rawValue: 1 << 5)

  public static let defined: Self = [
    .singleStepPromotion, .localAttestation, .remoteAttestation,
    .advancedInterruptArchitecture, .messageSignaledInterruptFiles,
    .dynamicMemoryAllocation,
  ]

  @_semantics("tarwin.context.any")
  public var hasReservedBits: Bool { rawValue & ~Self.defined.rawValue != 0 }
}

/// One exact decoded `tsm_info` image. When the TSM is not ready the CoVE ABI
/// requires every other field to be zero; when it is ready zero remains an
/// invalid implementation identifier. Tarwin enforces both rules rather than
/// letting stale or partial firmware bytes become capability evidence.
public struct RvCoveTSMInfo: Equatable, Sendable {
  public let state: RvCoveTSMState
  public let implementation: UInt32
  public let version: UInt32
  public let capabilities: RvCoveTSMCapabilities
  public let tvmStatePages: UInt64
  public let maximumVCPUs: UInt64
  public let vcpuStatePages: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    state: RvCoveTSMState,
    implementation: UInt32,
    version: UInt32,
    capabilities: RvCoveTSMCapabilities,
    tvmStatePages: UInt64,
    maximumVCPUs: UInt64,
    vcpuStatePages: UInt64
  ) {
    guard !capabilities.hasReservedBits else { return nil }
    if state != .ready {
      guard implementation == 0, version == 0, capabilities.isEmpty,
        tvmStatePages == 0, maximumVCPUs == 0, vcpuStatePages == 0
      else { return nil }
    } else {
      // The ABI reserves implementation identifiers above ACE for future TSMs;
      // accepting one as today's capability evidence would silently bind
      // Tarwin to an interface it has not decoded. Zero is not assignable.
      // State-page counts may legally be zero with static memory allocation.
      guard implementation == 1 || implementation == 2 else { return nil }
    }
    self.state = state
    self.implementation = implementation
    self.version = version
    self.capabilities = capabilities
    self.tvmStatePages = tvmStatePages
    self.maximumVCPUs = maximumVCPUs
    self.vcpuStatePages = vcpuStatePages
  }

  /// Whether the TSM can accept the creation/run sequence at all. A zero
  /// maximum-vCPU answer is representable firmware evidence but cannot back
  /// Tarwin's `configuration.confidential` capability.
  @_semantics("tarwin.context.any")
  public var supportsVirtualMachines: Bool {
    state == .ready && maximumVCPUs != 0
  }
}

@_semantics("tarwin.context.any")
private func rvCoveLoad32(_ image: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
  unsafe image.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
}

@_semantics("tarwin.context.any")
private func rvCoveLoad64(_ image: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  unsafe image.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
}

/// Decode the exact 48-byte rv64 `tsm_info` image. Shorter input is
/// truncation, longer input is a future structure Tarwin cannot know it has
/// interpreted completely, nonzero padding is malformed evidence and every
/// non-ready payload field must be zero as the ABI requires.
// Invariant: `image.count == RvCoveTSMInfoLayout.byteCount` is checked before
// every typed load, so all offsets used below are inside the buffer.
@_semantics("tarwin.context.any")
public func rvCoveTSMInfo(from image: UnsafeRawBufferPointer) -> RvCoveTSMInfo? {
  guard image.count == RvCoveTSMInfoLayout.byteCount,
    let state = RvCoveTSMState(rawValue: unsafe rvCoveLoad32(image, RvCoveTSMInfoLayout.state)),
    unsafe rvCoveLoad32(image, RvCoveTSMInfoLayout.padding) == 0
  else { return nil }
  return unsafe RvCoveTSMInfo(
    state: state,
    implementation: rvCoveLoad32(image, RvCoveTSMInfoLayout.implementation),
    version: rvCoveLoad32(image, RvCoveTSMInfoLayout.version),
    capabilities: RvCoveTSMCapabilities(
      rawValue: rvCoveLoad64(image, RvCoveTSMInfoLayout.capabilities)),
    tvmStatePages: rvCoveLoad64(image, RvCoveTSMInfoLayout.tvmStatePages),
    maximumVCPUs: rvCoveLoad64(image, RvCoveTSMInfoLayout.maximumVCPUs),
    vcpuStatePages: rvCoveLoad64(image, RvCoveTSMInfoLayout.vcpuStatePages))
}

/// Serialize one validated info value in the exact little-endian rv64 ABI
/// image. Firmware models and host tests use this instead of duplicating the
/// layout; kernel ingestion still treats returned bytes as untrusted input.
// Invariant: `output.count == byteCount` is checked first and every store
// below is at a constant offset inside those 48 bytes. The caller owns the
// output exclusively for the duration of the call.
@_semantics("tarwin.context.any")
@unsafe public func rvCoveSerializeTSMInfo(
  _ info: RvCoveTSMInfo, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == RvCoveTSMInfoLayout.byteCount, let base = output.baseAddress
  else { return false }
  for index in 0..<RvCoveTSMInfoLayout.byteCount { unsafe output[index] = 0 }
  unsafe base.storeBytes(of: info.state.rawValue, toByteOffset: RvCoveTSMInfoLayout.state, as: UInt32.self)
  unsafe base.storeBytes(of: info.implementation, toByteOffset: RvCoveTSMInfoLayout.implementation, as: UInt32.self)
  unsafe base.storeBytes(of: info.version, toByteOffset: RvCoveTSMInfoLayout.version, as: UInt32.self)
  unsafe base.storeBytes(of: info.capabilities.rawValue, toByteOffset: RvCoveTSMInfoLayout.capabilities, as: UInt64.self)
  unsafe base.storeBytes(of: info.tvmStatePages, toByteOffset: RvCoveTSMInfoLayout.tvmStatePages, as: UInt64.self)
  unsafe base.storeBytes(of: info.maximumVCPUs, toByteOffset: RvCoveTSMInfoLayout.maximumVCPUs, as: UInt64.self)
  unsafe base.storeBytes(of: info.vcpuStatePages, toByteOffset: RvCoveTSMInfoLayout.vcpuStatePages, as: UInt64.self)
  return true
}

/// CoVE huge-page forms. The values are the ABI enum, not page-table levels.
public enum RvCovePageType: UInt64, Equatable, Sendable {
  case page4K = 0
  case page2M = 1
  case page1G = 2
  case page512G = 3

  @_semantics("tarwin.context.any")
  public var byteCount: UInt64 {
    switch self {
    case .page4K: return 1 << 12
    case .page2M: return 1 << 21
    case .page1G: return 1 << 30
    case .page512G: return UInt64(1) << 39
    }
  }
}

/// Return the inclusive address-space end for `bits`, or nil when the bit
/// width itself is malformed. An end equal to 2^bits is represented exactly;
/// bits 64 uses the natural UInt64 overflow boundary instead of a shift.
@_semantics("tarwin.context.any")
private func rvCoveRangeEnd(base: UInt64, length: UInt64, bits: UInt8) -> UInt64? {
  guard length != 0, bits > 0, bits <= 64 else { return nil }
  let (end, overflow) = base.addingReportingOverflow(length)
  guard !overflow else { return nil }
  if bits < 64 {
    let limit = UInt64(1) << UInt64(bits)
    guard end <= limit else { return nil }
  }
  return end
}

/// Total bytes in a typed page run, or nil when the count is zero or the
/// multiplication cannot be represented. No saturating arithmetic is used:
/// overflow is invalid host input.
@_semantics("tarwin.context.any")
public func rvCovePageRunBytes(type: RvCovePageType, count: UInt64) -> UInt64? {
  guard count != 0 else { return nil }
  let (bytes, overflow) = type.byteCount.multipliedReportingOverflow(by: count)
  return overflow ? nil : bytes
}

/// Validate a host-physical or guest-physical page range with 4 KiB
/// granularity. The end may reach but not pass the supplied implemented
/// address width; zero and wraparound lengths are refused.
@_semantics("tarwin.context.any")
public func rvCovePageRangeValid(base: UInt64, length: UInt64, addressBits: UInt8) -> Bool {
  guard base & 4095 == 0, length & 4095 == 0 else { return false }
  return rvCoveRangeEnd(base: base, length: length, bits: addressBits) != nil
}

/// Validate a host-physical run of 4 KiB pages for conversion, reclamation or
/// donation. `pages` is a count of pages, not bytes.
@_semantics("tarwin.context.any")
public func rvCoveHostPageRunValid(base: UInt64, pages: UInt64, hostPhysicalBits: UInt8) -> Bool {
  guard pages != 0 else { return false }
  let (length, overflow) = pages.multipliedReportingOverflow(by: 4096)
  guard !overflow else { return false }
  return rvCovePageRangeValid(base: base, length: length, addressBits: hostPhysicalBits)
}

/// Decode the two-word `tvm_create_params` ABI structure. The page directory
/// is 16 KiB-aligned; the TVM-state region base is 4 KiB-aligned and covers at
/// least the implementation's `tvm_state_pages` count. The wire structure
/// carries no length, so that minimum allocation count is decoded TSM
/// information and must accompany validation. Ownership and confidentiality
/// remain machine-composition facts; malformed geometry, wraparound and
/// overlap with the directory are refused before firmware sees the structure.
public struct RvCoveCreateParameters: Equatable, Sendable {
  public let pageDirectoryAddress: UInt64
  public let stateAddress: UInt64
  /// Minimum TVM-state allocation in 4 KiB pages from `tsm_info`.
  public let statePages: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    pageDirectoryAddress: UInt64, stateAddress: UInt64,
    hostPhysicalBits: UInt8, requiredStatePages: UInt64
  ) {
    guard pageDirectoryAddress != 0, pageDirectoryAddress & 16_383 == 0,
      let directoryEnd = rvCoveRangeEnd(
        base: pageDirectoryAddress, length: 16_384, bits: hostPhysicalBits)
    else { return nil }
    if requiredStatePages == 0 {
      // With a statically allocated TSM there is no dynamic TVM-state extent;
      // requiring a dummy address would misrepresent that implementation.
      guard stateAddress == 0 else { return nil }
    } else {
      let (stateBytes, overflow) = requiredStatePages.multipliedReportingOverflow(by: 4096)
      guard stateAddress != 0, stateAddress & 4095 == 0, !overflow,
        let stateEnd = rvCoveRangeEnd(
          base: stateAddress, length: stateBytes, bits: hostPhysicalBits),
        stateEnd <= pageDirectoryAddress || stateAddress >= directoryEnd
      else { return nil }
    }
    self.pageDirectoryAddress = pageDirectoryAddress
    self.stateAddress = stateAddress
    self.statePages = requiredStatePages
  }

  // Invariant: `words.count == 2` is checked before both reads.
  @_semantics("tarwin.context.any")
  public init?(
    words: UnsafeBufferPointer<UInt64>, hostPhysicalBits: UInt8, requiredStatePages: UInt64
  ) {
    guard words.count == 2 else { return nil }
    self.init(
      pageDirectoryAddress: unsafe words[0], stateAddress: unsafe words[1],
      hostPhysicalBits: hostPhysicalBits, requiredStatePages: requiredStatePages)
  }
}

/// Validate the operands of `sbi_covh_finalize_tvm`. An optional identity is
/// exactly 64 bytes and therefore its address is 64-byte aligned; entry_sepc
/// is a guest instruction address and must at least satisfy IALIGN=16.
@_semantics("tarwin.context.any")
public func rvCoveFinalizeOperandsValid(entryPC: UInt64, identityAddress: UInt64) -> Bool {
  entryPC & 1 == 0 && (identityAddress == 0 || identityAddress & 63 == 0)
}

/// Validate the address operands of single-step promotion. FDT and optional
/// local-attestation payload addresses are eight-byte aligned by the ABI;
/// identity follows the finalize rule.
@_semantics("tarwin.context.any")
public func rvCovePromotionOperandsValid(
  fdtAddress: UInt64, attestationPayloadAddress: UInt64,
  entryPC: UInt64, identityAddress: UInt64
) -> Bool {
  fdtAddress != 0 && fdtAddress & 7 == 0
    && (attestationPayloadAddress == 0 || attestationPayloadAddress & 7 == 0)
    && rvCoveFinalizeOperandsValid(entryPC: entryPC, identityAddress: identityAddress)
}

/// Validate a typed confidential/shared page operation's address geometry.
/// Every host source, host destination and guest base is aligned to the ABI
/// page type, the byte count is exact and nonzero, and both host and guest
/// extents remain inside their implemented widths. When `confidentialRegions`
/// is supplied the guest run must be wholly inside one previously declared
/// confidential memory region.
@_semantics("tarwin.context.any")
public func rvCoveTypedPageOperationValid(
  hostBase: UInt64,
  guestBase: UInt64,
  type: RvCovePageType,
  count: UInt64,
  hostPhysicalBits: UInt8,
  guestPhysicalBits: UInt8,
  confidentialRegions: RvCoveMemoryRegionTable? = nil
) -> Bool {
  guard let bytes = rvCovePageRunBytes(type: type, count: count),
    hostBase & (type.byteCount - 1) == 0,
    guestBase & (type.byteCount - 1) == 0,
    rvCoveRangeEnd(base: hostBase, length: bytes, bits: hostPhysicalBits) != nil,
    let guestEnd = rvCoveRangeEnd(base: guestBase, length: bytes, bits: guestPhysicalBits)
  else { return false }
  // Invariant: when supplied, the region table is caller-pinned for this
  // read-only containment proof and neither the value nor backing escapes it.
  if let confidentialRegions = unsafe confidentialRegions {
    return unsafe confidentialRegions.containsRange(base: guestBase, end: guestEnd)
  }
  return true
}

/// Measured-page copies have two host extents. They must be disjoint because
/// the TSM copies from non-confidential source memory into separate converted
/// destination memory; overlap would make the measurement input change while
/// it is copied.
@_semantics("tarwin.context.any")
public func rvCoveMeasuredPagesOperationValid(
  source: UInt64,
  destination: UInt64,
  guestBase: UInt64,
  type: RvCovePageType,
  count: UInt64,
  hostPhysicalBits: UInt8,
  guestPhysicalBits: UInt8,
  confidentialRegions: RvCoveMemoryRegionTable
) -> Bool {
  guard let bytes = rvCovePageRunBytes(type: type, count: count),
    source & (type.byteCount - 1) == 0,
    rvCoveRangeEnd(base: source, length: bytes, bits: hostPhysicalBits) != nil,
    // Invariant: the region table is caller-pinned for validation, which reads
    // it without storing a reference or backing pointer.
    unsafe rvCoveTypedPageOperationValid(
      hostBase: destination, guestBase: guestBase, type: type, count: count,
      hostPhysicalBits: hostPhysicalBits, guestPhysicalBits: guestPhysicalBits,
      confidentialRegions: confidentialRegions)
  else { return false }
  let sourceEnd = source + bytes
  let destinationEnd = destination + bytes
  return sourceEnd <= destination || destinationEnd <= source
}

/// Validate vCPU creation ownership evidence. The ABI carries only the first
/// state-page address; the composition still owes the TSM the number of
/// consecutive pages named by its ready `tsm_info`, so that count is validated
/// here rather than treated as an untracked implementation detail.
@_semantics("tarwin.context.any")
public func rvCoveCreateVCPUOperandsValid(
  vcpuID: UInt64,
  maximumVCPUs: UInt64,
  statePageAddress: UInt64,
  statePages: UInt64,
  requiredStatePages: UInt64,
  hostPhysicalBits: UInt8
) -> Bool {
  guard vcpuID < maximumVCPUs, statePages >= requiredStatePages, requiredStatePages != 0
  else { return false }
  return rvCoveHostPageRunValid(
    base: statePageAddress, pages: statePages, hostPhysicalBits: hostPhysicalBits)
}

/// Validate a guest-physical invalidate/validate/remove control range. These
/// operations are byte-length range forms, not typed-page-count forms.
@_semantics("tarwin.context.any")
public func rvCoveGuestPageControlRangeValid(
  gpa: UInt64, length: UInt64, guestPhysicalBits: UInt8
) -> Bool {
  rvCovePageRangeValid(base: gpa, length: length, addressBits: guestPhysicalBits)
}

/// Exact conversion sequencing evidence for one serialized CoVE conversion
/// batch. CoVE deliberately separates page conversion from the global and
/// hart-local TLB fences. Multiple `convert_pages` calls may accumulate in one
/// batch before the global fence; Tarwin serializes batches rather than
/// pretending that a conversion issued while another fence sequence is active
/// is covered by that sequence. Every logical processor is tracked by its own
/// bit, so a duplicate local fence cannot substitute for a hart that never
/// invalidated its non-confidential translations.
///
/// Logical processors are Tarwin's dense composition numbering, not sparse
/// architectural hart IDs. The tracker is fixed size and allocation-free for
/// the architecture limit of 4096 logical processors; all bitset maintenance
/// is a fixed 64-word sweep or one indexed word access, never a scan whose
/// cost depends on how many conversions occurred earlier.
public struct RvCovePageConversion: Equatable, Sendable {
  public enum Phase: UInt8, Equatable, Sendable {
    case idle = 0
    case awaitingGlobalFence = 1
    case awaitingLocalFences = 2
    case complete = 3
  }

  public private(set) var phase: Phase = .idle
  /// Number of successful convert operations accumulated in the current or
  /// completed batch. The individual extents are TSM-owned conversion state;
  /// this tracker owns ordering evidence, not a second memory allocator.
  public private(set) var convertedRuns: UInt64 = 0
  /// Total 4 KiB pages in those runs, with overflow refused at input time.
  public private(set) var convertedPages: UInt64 = 0
  /// Logical processor that initiated the global fence, or `UInt64.max`.
  public private(set) var initiatingProcessor: UInt64 = .max
  /// Number of logical processors that still owe a local fence.
  public private(set) var remainingLocalFences: UInt64 = 0
  private var outstandingWords = InlineArray<64, UInt64>(repeating: 0)

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    guard left.phase == right.phase,
      left.convertedRuns == right.convertedRuns,
      left.convertedPages == right.convertedPages,
      left.initiatingProcessor == right.initiatingProcessor,
      left.remainingLocalFences == right.remainingLocalFences
    else { return false }
    for index in 0..<64 where left.outstandingWords[index] != right.outstandingWords[index] {
      return false
    }
    return true
  }

  @_semantics("tarwin.context.any")
  private static func bitIndex(_ processor: UInt64) -> Int? {
    guard processor < RvLogicalProcessor.limit else { return nil }
    return Int(processor >> 6)
  }

  @_semantics("tarwin.context.any")
  private static func bitMask(_ processor: UInt64) -> UInt64 {
    UInt64(1) << (processor & 63)
  }

  /// Whether a new conversion batch may begin. Only a complete batch may be
  /// superseded; an incomplete batch still owes exact fence evidence.
  @_semantics("tarwin.context.any")
  public var acceptsConversionBatch: Bool {
    phase == .idle || phase == .complete || phase == .awaitingGlobalFence
  }

  /// Whether a successful conversion of this page run can be recorded.
  @_semantics("tarwin.context.any")
  public func canBegin(base: UInt64, pages: UInt64, hostPhysicalBits: UInt8) -> Bool {
    guard acceptsConversionBatch,
      rvCoveHostPageRunValid(base: base, pages: pages, hostPhysicalBits: hostPhysicalBits)
    else { return false }
    if phase == .awaitingGlobalFence {
      let (runs, runOverflow) = convertedRuns.addingReportingOverflow(1)
      let (total, pageOverflow) = convertedPages.addingReportingOverflow(pages)
      return !runOverflow && !pageOverflow && runs != 0 && total != 0
    }
    return true
  }

  /// Record one successful `sbi_covh_convert_pages` operation. A completed
  /// batch is atomically superseded by the first conversion of the next batch;
  /// additional conversions accumulate until the global fence.
  @_semantics("tarwin.context.any")
  public mutating func begin(
    base: UInt64, pages: UInt64, hostPhysicalBits: UInt8
  ) -> Bool {
    guard canBegin(base: base, pages: pages, hostPhysicalBits: hostPhysicalBits)
    else { return false }
    if phase == .idle || phase == .complete {
      convertedRuns = 0
      convertedPages = 0
      remainingLocalFences = 0
      initiatingProcessor = .max
      for index in 0..<64 { outstandingWords[index] = 0 }
    }
    convertedRuns += 1
    convertedPages += pages
    phase = .awaitingGlobalFence
    return true
  }

  /// Whether this logical processor still owes the active batch a local fence.
  @_semantics("tarwin.context.any")
  public func owesLocalFence(_ processor: UInt64) -> Bool {
    guard phase == .awaitingLocalFences,
      let word = Self.bitIndex(processor)
    else { return false }
    return outstandingWords[word] & Self.bitMask(processor) != 0
  }

  /// Whether the global fence can be initiated on `processor` for a machine
  /// with `onlineProcessors` dense logical processors. The local-fence set is
  /// every other online processor, exactly as the CoVE ABI requires.
  @_semantics("tarwin.context.any")
  public func canInitiateGlobalFence(processor: UInt64, onlineProcessors: UInt64) -> Bool {
    phase == .awaitingGlobalFence
      && onlineProcessors != 0 && onlineProcessors <= RvLogicalProcessor.limit
      && processor < onlineProcessors
  }

  /// Record a successful global fence. With one online processor there are no
  /// other CPUs and the conversion is complete immediately; otherwise every
  /// non-initiating logical processor owes one local fence.
  @_semantics("tarwin.context.any")
  public mutating func initiateGlobalFence(processor: UInt64, onlineProcessors: UInt64) -> Bool {
    guard canInitiateGlobalFence(processor: processor, onlineProcessors: onlineProcessors)
    else { return false }
    for index in 0..<64 { outstandingWords[index] = 0 }
    var processorIndex: UInt64 = 0
    while processorIndex < onlineProcessors {
      if processorIndex != processor, let word = Self.bitIndex(processorIndex) {
        outstandingWords[word] |= Self.bitMask(processorIndex)
      }
      processorIndex += 1
    }
    initiatingProcessor = processor
    remainingLocalFences = onlineProcessors - 1
    phase = onlineProcessors == 1 ? .complete : .awaitingLocalFences
    return true
  }

  /// Record this logical processor's successful local fence. A fence from the
  /// initiating processor, an offline processor or one that already completed
  /// is refused: it is not evidence for any hart still outstanding.
  @_semantics("tarwin.context.any")
  public mutating func completeLocalFence(processor: UInt64) -> Bool {
    guard owesLocalFence(processor), let word = Self.bitIndex(processor)
    else { return false }
    outstandingWords[word] &= ~Self.bitMask(processor)
    remainingLocalFences -= 1
    if remainingLocalFences == 0 { phase = .complete }
    return true
  }

  /// Fixed-width consistency evidence used by tests and audit compositions:
  /// the remaining count must equal the popcount of the outstanding bitmap and
  /// the initiator must never be outstanding.
  @_semantics("tarwin.context.any")
  public func hasConsistentFenceEvidence() -> Bool {
    var counted: UInt64 = 0
    for index in 0..<64 {
      counted += UInt64(outstandingWords[index].nonzeroBitCount)
    }
    if counted != remainingLocalFences { return false }
    if initiatingProcessor != .max, let word = Self.bitIndex(initiatingProcessor) {
      return outstandingWords[word] & Self.bitMask(initiatingProcessor) == 0
    }
    return initiatingProcessor == .max || counted != 0 || phase == .complete
  }
}

/// The six argument words of one SBI call. Fields not used by a function are
/// exactly zero; the transport never leaves stale register values in place.
public struct RvCoveArguments: Equatable, Sendable {
  public var a0: UInt64 = 0
  public var a1: UInt64 = 0
  public var a2: UInt64 = 0
  public var a3: UInt64 = 0
  public var a4: UInt64 = 0
  public var a5: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public init(_ a0: UInt64, _ a1: UInt64 = 0, _ a2: UInt64 = 0, _ a3: UInt64 = 0, _ a4: UInt64 = 0, _ a5: UInt64 = 0) {
    self.a0 = a0
    self.a1 = a1
    self.a2 = a2
    self.a3 = a3
    self.a4 = a4
    self.a5 = a5
  }
}

/// An exact SBI return pair. Negative error values are not collapsed into a
/// Boolean here because firmware refusal evidence is often diagnostic input.
public struct RvSBIReturn: Equatable, Sendable {
  public let error: Int64
  public let value: Int64

  @_semantics("tarwin.context.any")
  public init(error: Int64, value: Int64) {
    self.error = error
    self.value = value
  }

  @_semantics("tarwin.context.any")
  public var succeeded: Bool { error == 0 }
}

/// Machine boundary used by the CoVE host client. The implementation is the
/// local hart's SBI ECALL path in kernel builds and a firmware model in host
/// tests. It deliberately transports only complete extension/function/argument
/// records; it has no authority to repair malformed operands.
public protocol RvCoveTransport {
  @_semantics("tarwin.context.any")
  mutating func probeExtension(_ extensionID: UInt32) -> Bool
  @_semantics("tarwin.context.any")
  mutating func call(
    extensionID: UInt32, functionID: UInt32, arguments: RvCoveArguments
  ) -> RvSBIReturn
}

/// COVH function numbers in the base CoVE namespace.
public enum RvCoveHostFunction {
  public static let getTSMInfo: UInt32 = 0
  public static let convertPages: UInt32 = 1
  public static let reclaimPages: UInt32 = 2
  public static let globalFence: UInt32 = 3
  public static let localFence: UInt32 = 4
  public static let createTVM: UInt32 = 5
  public static let finalizeTVM: UInt32 = 6
  public static let promoteToTVM: UInt32 = 7
  public static let destroyTVM: UInt32 = 8
  public static let addMemoryRegion: UInt32 = 9
  public static let addPageTablePages: UInt32 = 10
  public static let addMeasuredPages: UInt32 = 11
  public static let addZeroPages: UInt32 = 12
  public static let addSharedPages: UInt32 = 13
  public static let createVCPU: UInt32 = 14
  public static let runVCPU: UInt32 = 15
  public static let fenceTVM: UInt32 = 16
  public static let invalidatePages: UInt32 = 17
  public static let validatePages: UInt32 = 18
  public static let removePages: UInt32 = 19
}

/// A domain-scoped COVH client. Construction requires the target supervisor
/// domain to be active; individual operations still validate their operand
/// geometry immediately before the ECALL. This object owns no TVM lifetime:
/// it is the exact architecture ABI veneer the hypervisor composition uses.
public struct RvCoveHostInterface: Equatable, Sendable {
  public let domain: UInt8

  @_semantics("tarwin.context.any")
  public init?(domain: UInt8, activeDomains: RvCoveActiveDomains) {
    guard activeDomains.contains(domain: domain) else { return nil }
    self.domain = domain
  }

  @_semantics("tarwin.context.any")
  private func packedFunction(_ function: UInt32) -> UInt32 {
    // Invariant: domain is UInt8 and construction already constrained it to
    // the six-bit active-domain namespace; base CoVH functions are constants
    // below 1024, so this bit composition cannot fail.
    (UInt32(domain) << 26) | function
  }

  /// Enumerate active supervisor domains through SUPD. The current AP-TEE
  /// text shows an unused unsigned-long parameter in the C declaration while
  /// defining the result as the sbiret value vector; zero is supplied for that
  /// unused operand and bit zero must be set in the successful result.
  @_semantics("tarwin.context.any")
  public static func activeDomains<M: RvCoveTransport>(machine: inout M) -> RvCoveActiveDomains? {
    guard machine.probeExtension(RvCoveSBI.supervisorDomainsExtension) else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.supervisorDomainsExtension,
      functionID: 0,
      arguments: RvCoveArguments())
    guard result.succeeded else { return nil }
    return RvCoveActiveDomains(bitmap: UInt64(bitPattern: result.value))
  }

  /// Probe both extensions required before a host can construct confidential
  /// VMs in this domain. COVI remains optional and is exposed through the TSM
  /// capability bits rather than assumed.
  @_semantics("tarwin.context.any")
  public func probeHostSupport<M: RvCoveTransport>(machine: inout M) -> Bool {
    machine.probeExtension(RvCoveSBI.supervisorDomainsExtension)
      && machine.probeExtension(RvCoveSBI.hostExtension)
  }

  /// Issue `sbi_covh_get_tsm_info` into a pinned physical output buffer. The
  /// length must be exactly today's 48-byte ABI image; a shorter buffer is
  /// insufficient and a longer unknown one is not evidence this implementation
  /// can decode completely. Success carries the firmware-written byte count,
  /// which the composition must find equal to the structure size before decode.
  @_semantics("tarwin.context.any")
  public func readTSMInfo<M: RvCoveTransport>(
    physicalAddress: UInt64, machine: inout M
  ) -> RvSBIReturn? {
    guard physicalAddress != 0, physicalAddress & 3 == 0 else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.getTSMInfo),
      arguments: RvCoveArguments(physicalAddress, UInt64(RvCoveTSMInfoLayout.byteCount)))
    return result
  }

  /// Convert one host page run and record it in the serialized conversion
  /// batch only after firmware accepts the operation. Validation happens
  /// before the ECALL, so malformed geometry or an incomplete prior fence
  /// sequence can never reach firmware as a partial conversion attempt.
  @_semantics("tarwin.context.any")
  public func convertPages<M: RvCoveTransport>(
    base: UInt64, pages: UInt64, hostPhysicalBits: UInt8,
    conversion: inout RvCovePageConversion, machine: inout M
  ) -> RvSBIReturn? {
    guard conversion.canBegin(base: base, pages: pages, hostPhysicalBits: hostPhysicalBits)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.convertPages),
      arguments: RvCoveArguments(base, pages))
    if result.succeeded {
      precondition(conversion.begin(base: base, pages: pages, hostPhysicalBits: hostPhysicalBits))
    }
    return result
  }

  @_semantics("tarwin.context.any")
  public func reclaimPages<M: RvCoveTransport>(
    base: UInt64, pages: UInt64, hostPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveHostPageRunValid(base: base, pages: pages, hostPhysicalBits: hostPhysicalBits)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.reclaimPages),
      arguments: RvCoveArguments(base, pages))
  }

  /// Initiate the batch's one global fence from a known logical processor.
  /// The local tracker is updated only after firmware accepts; a firmware
  /// `SBI_ERR_ALREADY_STARTED` therefore cannot erase the still-pending batch.
  @_semantics("tarwin.context.any")
  public func initiateGlobalFence<M: RvCoveTransport>(
    processor: UInt64, onlineProcessors: UInt64,
    conversion: inout RvCovePageConversion, machine: inout M
  ) -> RvSBIReturn? {
    guard conversion.canInitiateGlobalFence(
      processor: processor, onlineProcessors: onlineProcessors)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.globalFence),
      arguments: RvCoveArguments())
    if result.succeeded {
      precondition(conversion.initiateGlobalFence(
        processor: processor, onlineProcessors: onlineProcessors))
    }
    return result
  }

  /// Complete the local fence owed by exactly this logical processor. The
  /// ECALL is refused locally when this processor does not owe one, because
  /// counting it anyway would manufacture cross-hart invalidation evidence.
  @_semantics("tarwin.context.any")
  public func completeLocalFence<M: RvCoveTransport>(
    processor: UInt64, conversion: inout RvCovePageConversion, machine: inout M
  ) -> RvSBIReturn? {
    guard conversion.owesLocalFence(processor) else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.localFence),
      arguments: RvCoveArguments())
    if result.succeeded {
      precondition(conversion.completeLocalFence(processor: processor))
    }
    return result
  }

  /// Create a TVM after checking both the parameter block's ABI placement and
  /// the decoded extents it describes. `parameters` is evidence produced by
  /// validating the copied memory against decoded TSM information, not merely
  /// an unused mirror of the two word operands.
  @_semantics("tarwin.context.any")
  public func createTVM<M: RvCoveTransport>(
    parametersPhysicalAddress: UInt64, parameters: RvCoveCreateParameters,
    hostPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    guard parametersPhysicalAddress != 0, parametersPhysicalAddress & 7 == 0,
      rvCoveRangeEnd(base: parametersPhysicalAddress, length: 16, bits: hostPhysicalBits) != nil
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.createTVM),
      arguments: RvCoveArguments(parametersPhysicalAddress, 16))
  }

  @_semantics("tarwin.context.any")
  public func finalizeTVM<M: RvCoveTransport>(
    guestID: UInt64, entryPC: UInt64, entryArgument: UInt64, identityAddress: UInt64,
    machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveFinalizeOperandsValid(entryPC: entryPC, identityAddress: identityAddress)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.finalizeTVM),
      arguments: RvCoveArguments(guestID, entryPC, entryArgument, identityAddress))
  }

  @_semantics("tarwin.context.any")
  public func promoteToTVM<M: RvCoveTransport>(
    fdtAddress: UInt64, attestationPayloadAddress: UInt64,
    entryPC: UInt64, identityAddress: UInt64, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCovePromotionOperandsValid(
      fdtAddress: fdtAddress, attestationPayloadAddress: attestationPayloadAddress,
      entryPC: entryPC, identityAddress: identityAddress)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.promoteToTVM),
      arguments: RvCoveArguments(fdtAddress, attestationPayloadAddress, entryPC, identityAddress))
  }

  @_semantics("tarwin.context.any")
  public func destroyTVM<M: RvCoveTransport>(guestID: UInt64, machine: inout M) -> RvSBIReturn {
    machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.destroyTVM),
      arguments: RvCoveArguments(guestID))
  }

  /// Add one TVM confidential-memory region and mirror it into the fixed
  /// region table after firmware success. Firmware ordering is deliberate:
  /// the local table is evidence of regions the TSM accepted, not merely
  /// regions the host attempted. Capacity/overlap are proved before the ECALL
  /// so a successful transition cannot fail for ordinary host input reasons.
  @_semantics("tarwin.context.any")
  public func addMemoryRegion<M: RvCoveTransport>(
    guestID: UInt64, guestBase: UInt64, length: UInt64,
    guestPhysicalBits: UInt8, confidentialRegions: inout RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    guard unsafe confidentialRegions.guestPhysicalBits == guestPhysicalBits,
      unsafe confidentialRegions.canInsert(base: guestBase, length: length)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.addMemoryRegion),
      arguments: RvCoveArguments(guestID, guestBase, length))
    if result.succeeded {
      // Invariant: `canInsert` proved geometry, capacity and non-overlap and
      // the caller holds the table exclusively across this sequence. If this
      // proof no longer holds, tree storage was corrupted or the AVL insertion
      // implementation itself is broken; either is a machine fault rather
      // than a firmware result to normalize.
      precondition(unsafe confidentialRegions.insert(base: guestBase, length: length))
    }
    return result
  }

  @_semantics("tarwin.context.any")
  public func addPageTablePages<M: RvCoveTransport>(
    guestID: UInt64, base: UInt64, pages: UInt64,
    hostPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveHostPageRunValid(base: base, pages: pages, hostPhysicalBits: hostPhysicalBits)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.addPageTablePages),
      arguments: RvCoveArguments(guestID, base, pages))
  }

  @_semantics("tarwin.context.any")
  public func addMeasuredPages<M: RvCoveTransport>(
    guestID: UInt64, source: UInt64, destination: UInt64,
    type: RvCovePageType, count: UInt64, guestBase: UInt64,
    hostPhysicalBits: UInt8, guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable, machine: inout M
  ) -> RvSBIReturn? {
    // Invariant: the region table is caller-pinned for validation, which reads
    // it without storing a reference or backing pointer.
    guard unsafe rvCoveMeasuredPagesOperationValid(
      source: source, destination: destination, guestBase: guestBase,
      type: type, count: count, hostPhysicalBits: hostPhysicalBits,
      guestPhysicalBits: guestPhysicalBits, confidentialRegions: confidentialRegions)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.addMeasuredPages),
      arguments: RvCoveArguments(
        guestID, source, destination, type.rawValue, count, guestBase))
  }

  @_semantics("tarwin.context.any")
  public func addZeroPages<M: RvCoveTransport>(
    guestID: UInt64, base: UInt64, type: RvCovePageType, count: UInt64,
    guestBase: UInt64, hostPhysicalBits: UInt8, guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable, machine: inout M
  ) -> RvSBIReturn? {
    // Invariant: the region table is caller-pinned for validation, which reads
    // it without storing a reference or backing pointer.
    guard unsafe rvCoveTypedPageOperationValid(
      hostBase: base, guestBase: guestBase, type: type, count: count,
      hostPhysicalBits: hostPhysicalBits, guestPhysicalBits: guestPhysicalBits,
      confidentialRegions: confidentialRegions)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.addZeroPages),
      arguments: RvCoveArguments(guestID, base, type.rawValue, count, guestBase))
  }

  /// Shared pages use the same typed geometry as confidential zero pages but
  /// intentionally do not consult the confidential-region table: their guest
  /// ranges are defined later by the TVM through COVG and are owned by the
  /// hypervisor composition, not by this architecture veneer.
  @_semantics("tarwin.context.any")
  public func addSharedPages<M: RvCoveTransport>(
    guestID: UInt64, base: UInt64, type: RvCovePageType, count: UInt64,
    guestBase: UInt64, hostPhysicalBits: UInt8, guestPhysicalBits: UInt8,
    machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveTypedPageOperationValid(
      hostBase: base, guestBase: guestBase, type: type, count: count,
      hostPhysicalBits: hostPhysicalBits, guestPhysicalBits: guestPhysicalBits)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.addSharedPages),
      arguments: RvCoveArguments(guestID, base, type.rawValue, count, guestBase))
  }

  @_semantics("tarwin.context.any")
  public func createVCPU<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, maximumVCPUs: UInt64,
    statePageAddress: UInt64, statePages: UInt64, requiredStatePages: UInt64,
    hostPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveCreateVCPUOperandsValid(
      vcpuID: vcpuID, maximumVCPUs: maximumVCPUs,
      statePageAddress: statePageAddress, statePages: statePages,
      requiredStatePages: requiredStatePages, hostPhysicalBits: hostPhysicalBits)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.createVCPU),
      arguments: RvCoveArguments(guestID, vcpuID, statePageAddress))
  }

  @_semantics("tarwin.context.any")
  public func runVCPU<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, maximumVCPUs: UInt64, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.runVCPU),
      arguments: RvCoveArguments(guestID, vcpuID))
  }

  @_semantics("tarwin.context.any")
  public func fenceTVM<M: RvCoveTransport>(guestID: UInt64, machine: inout M) -> RvSBIReturn {
    machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(RvCoveHostFunction.fenceTVM),
      arguments: RvCoveArguments(guestID))
  }

  @_semantics("tarwin.context.any")
  private func pageControl<M: RvCoveTransport>(
    function: UInt32, guestID: UInt64, gpa: UInt64, length: UInt64,
    guestPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveGuestPageControlRangeValid(
      gpa: gpa, length: length, guestPhysicalBits: guestPhysicalBits)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.hostExtension,
      functionID: packedFunction(function),
      arguments: RvCoveArguments(guestID, gpa, length))
  }

  @_semantics("tarwin.context.any")
  public func invalidatePages<M: RvCoveTransport>(
    guestID: UInt64, gpa: UInt64, length: UInt64,
    guestPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    unsafe pageControl(
      function: RvCoveHostFunction.invalidatePages, guestID: guestID,
      gpa: gpa, length: length, guestPhysicalBits: guestPhysicalBits,
      machine: &machine)
  }

  @_semantics("tarwin.context.any")
  public func validatePages<M: RvCoveTransport>(
    guestID: UInt64, gpa: UInt64, length: UInt64,
    guestPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    unsafe pageControl(
      function: RvCoveHostFunction.validatePages, guestID: guestID,
      gpa: gpa, length: length, guestPhysicalBits: guestPhysicalBits,
      machine: &machine)
  }

  @_semantics("tarwin.context.any")
  public func removePages<M: RvCoveTransport>(
    guestID: UInt64, gpa: UInt64, length: UInt64,
    guestPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    unsafe pageControl(
      function: RvCoveHostFunction.removePages, guestID: guestID,
      gpa: gpa, length: length, guestPhysicalBits: guestPhysicalBits,
      machine: &machine)
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_probe_extension") private func probeExtensionAssembly(_ extensionID: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_call6") private func call6Assembly(_ recordAddress: UInt64) -> UInt64

  /// The executing hart's SBI transport for CoVE. The assembly primitive is a
  /// exact ECALL veneer: operands are validated by `RvCoveHostInterface` before
  /// the call and firmware's error/value pair is returned unchanged after it.
  public struct Rv64LocalCoveTransport: RvCoveTransport {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public func probeExtension(_ extensionID: UInt32) -> Bool {
      probeExtensionAssembly(UInt64(extensionID)) == 1
    }

    /// Issue one complete six-argument SBI call. The record is ten words:
    /// extension, packed function, a0...a5, then error and value outputs.
    // Invariant: `record` is a ten-word local InlineArray that lives for the
    // entire call. Its base alignment is checked before it is passed to the
    // assembly primitive, which reads indices 0...7 and writes indices 8...9.
    @_semantics("tarwin.context.any")
    public func call(
      extensionID: UInt32, functionID: UInt32, arguments: RvCoveArguments
    ) -> RvSBIReturn {
      var record = InlineArray<10, UInt64>(repeating: 0)
      record[0] = UInt64(extensionID)
      record[1] = UInt64(functionID)
      record[2] = arguments.a0
      record[3] = arguments.a1
      record[4] = arguments.a2
      record[5] = arguments.a3
      record[6] = arguments.a4
      record[7] = arguments.a5
      return withUnsafeMutableBytes(of: &record) { raw in
        guard let base = raw.baseAddress, UInt(bitPattern: base) & 7 == 0 else {
          return RvSBIReturn(error: -1, value: 0)
        }
        guard call6Assembly(UInt64(UInt(bitPattern: base))) == 1 else {
          return RvSBIReturn(error: -1, value: 0)
        }
        let words = unsafe raw.bindMemory(to: UInt64.self)
        return unsafe RvSBIReturn(
          error: Int64(bitPattern: words[8]), value: Int64(bitPattern: words[9]))
      }
    }
  }
#endif

/// Machine-facing confidential-computing capability evidence. This is not a
/// hart ISA feature and therefore deliberately does not enter
/// `RvOptionalProcessorFeatures`: it is proven by active supervisor-domain
/// enumeration plus a ready TSM information structure for one domain. The
/// value is the narrow admission token compositions use before exposing a
/// confidential-VM configuration choice.
public struct RvCoveMachineSupport: Equatable, Sendable {
  public let domain: UInt8
  public let capabilities: RvCoveTSMCapabilities
  public let maximumVCPUs: UInt64
  public let tvmStatePages: UInt64
  public let vcpuStatePages: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    domain: UInt8,
    activeDomains: RvCoveActiveDomains,
    tsmInfo: RvCoveTSMInfo
  ) {
    guard tsmInfo.supportsVirtualMachines,
      RvCoveHostInterface(domain: domain, activeDomains: activeDomains) != nil
    else { return nil }
    self.domain = domain
    capabilities = tsmInfo.capabilities
    maximumVCPUs = tsmInfo.maximumVCPUs
    tvmStatePages = tsmInfo.tvmStatePages
    vcpuStatePages = tsmInfo.vcpuStatePages
  }

  /// COVI is usable only when the TSM/hw capability bit says AIA is present;
  /// extension probing remains a separate live firmware operation because a
  /// capability bit is not proof the SBI extension handler exists.
  @_semantics("tarwin.context.any")
  public var advertisesAIA: Bool {
    capabilities.contains(.advancedInterruptArchitecture)
  }

  /// Whether single-step promotion is an implementation path. Multi-step TVM
  /// creation is the base contract and needs no positive bit here.
  @_semantics("tarwin.context.any")
  public var supportsSingleStepPromotion: Bool {
    capabilities.contains(.singleStepPromotion)
  }
}
