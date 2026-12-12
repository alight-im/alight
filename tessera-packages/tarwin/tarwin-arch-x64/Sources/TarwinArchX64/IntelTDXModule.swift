/// Intel TDX module global metadata, TDMR geometry and host-configuration
/// operands (Tarwin §§5.1, 13.1 and 23.6).
///
/// The TDX module owns neither ordinary kernel memory nor policy. Before the
/// module may configure a machine, the composition must prove that its memory
/// regions, metadata-memory backing and global KeyID evidence are exact. This
/// surface supplies the architectural sizes, alignment, ordering and operand
/// encodings for that handoff. It deliberately does not allocate memory,
/// invoke SEAMCALL, serialize CPUs, flush caches or infer that the module is
/// loaded; those are machine-composition obligations.

/// TDX module global-metadata field selectors consumed through TDH.SYS.RD.
/// The numbers are architectural field identifiers, not bit layouts of the
/// returned values.
public enum X64TDXModuleMetadataField {
  public static let minorVersion: UInt64 = 0x0800_0001_0000_0003
  public static let majorVersion: UInt64 = 0x0800_0001_0000_0004
  public static let updateVersion: UInt64 = 0x0800_0001_0000_0005
  public static let features0: UInt64 = 0x0a00_0003_0000_0008
  public static let maximumTDMRs: UInt64 = 0x9100_0001_0000_0008
  public static let maximumReservedAreasPerTDMR: UInt64 = 0x9100_0001_0000_0009
  public static let pamt4KEntryBytes: UInt64 = 0x9100_0001_0000_0010
  public static let pamt2MEntryBytes: UInt64 = 0x9100_0001_0000_0011
  public static let pamt1GEntryBytes: UInt64 = 0x9100_0001_0000_0012
  public static let dynamicPAMTPageBitmapEntryBits: UInt64 = 0x9100_0000_0000_0013
  public static let tdrBaseBytes: UInt64 = 0x9800_0001_0000_0000
  public static let tdcsBaseBytes: UInt64 = 0x9800_0001_0000_0100
  public static let tdvpsBaseBytes: UInt64 = 0x9800_0001_0000_0200
  public static let attributesFixed0: UInt64 = 0x1900_0003_0000_0000
  public static let attributesFixed1: UInt64 = 0x1900_0003_0000_0001
  public static let xfamFixed0: UInt64 = 0x1900_0003_0000_0002
  public static let xfamFixed1: UInt64 = 0x1900_0003_0000_0003
  public static let cpuidConfigurationCount: UInt64 = 0x9900_0001_0000_0004
  public static let maximumVCPUsPerTD: UInt64 = 0x9900_0001_0000_0008
  public static let moduleHandoff: UInt64 = 0x8900_0001_0000_0000
}

/// Architectural metadata-field arithmetic for the variable-length TD CPUID
/// configuration table. The module reports the consumed count through
/// `cpuidConfigurationCount`; index or word selectors outside the fixed
/// architectural storage shape do not exist and must not be fabricated by
/// arithmetic on the returned count alone.
public enum X64TDXModuleTDConfigurationMetadata {
  /// Maximum number of configurable CPUID leaves in the architectural table.
  public static let maximumEntries: UInt16 = 128

  /// Field selector of configurable CPUID leaf `index`.
  @_semantics("tarwin.context.any")
  public static func cpuidConfigurationLeafField(index: UInt16) -> UInt64? {
    guard index < maximumEntries else { return nil }
    return 0x9900_0003_0000_0400 + UInt64(index)
  }

  /// Field selector of word `word` in the two-word value row belonging to
  /// configurable CPUID leaf `index`.
  @_semantics("tarwin.context.any")
  public static func cpuidConfigurationValueField(index: UInt16, word: UInt8) -> UInt64? {
    guard index < maximumEntries, word < 2 else { return nil }
    return 0x9900_0003_0000_0500 + UInt64(index) * 2 + UInt64(word)
  }
}

/// Architectural TDX_FEATURES0 bits consumed by host composition. A feature
/// bit is module evidence only after TDH.SYS.RD succeeds; the bit numbers by
/// themselves never imply module support.
public enum X64TDXModuleFeatures0 {
  /// Trust-domain-preserving module update support.
  public static let trustDomainPreserving: UInt64 = 1 << 1
  /// The module does not carry the frame-pointer clobber defect.
  public static let noRBPModification: UInt64 = 1 << 18
  /// Dynamic PAMT backing can be installed and removed at 2 MiB granularity.
  public static let dynamicPAMT: UInt64 = 1 << 36
}

/// Execution prerequisites for using the TDX host module on one admitted x64
/// processor. The KeyID evidence proves firmware's locked private-key
/// partition; the CPU evidence independently proves VMX instruction presence, TME
/// architecture presence, XSAVE instructions, self-snoop coherence and
/// MOVDIR64B. Those instruction
/// and coherence requirements are architectural host prerequisites, not Linux
/// policy: the module's context/state machinery uses XSAVE, TDX private-memory
/// conversion relies on the direct-store mechanism, and cache coherence across
/// private memory requires self-snoop. Machine-wide intersection and enabled
/// OS control state remain composition evidence outside this value.
public struct X64TDXHostExecutionEvidence: Equatable, Sendable {
  public let keyIDEvidence: X64IntelTDXHostKeyIDEvidence

  @_semantics("tarwin.context.any")
  public init?(
    features: X64TargetFeatures,
    keyIDEvidence: X64IntelTDXHostKeyIDEvidence
  ) {
    guard features.vmx,
      features.totalMemoryEncryption,
      features.xsave,
      features.selfSnoop,
      features.optionalMachineFeatures.movdir64b,
      keyIDEvidence.hasGuestKeyIDCapacity
    else { return nil }
    self.keyIDEvidence = keyIDEvidence
  }

  /// Construct machine-wide host execution evidence from the folded online
  /// CPU set. This is the publication composition uses before loading or
  /// configuring the module; using only one boot CPU's snapshot would leave
  /// later logical processors outside the proof.
  @_semantics("tarwin.context.any")
  public init?(
    machine: X64ProcessorSetFeatures,
    keyIDEvidence: X64IntelTDXHostKeyIDEvidence
  ) {
    guard machine.tdxHostProcessorPrerequisitesOnEveryCPU,
      keyIDEvidence.hasGuestKeyIDCapacity
    else { return nil }
    self.keyIDEvidence = keyIDEvidence
  }
}

/// Version numbers reported by initialized-module metadata. The architectural
/// fields are 16-bit values; wider module output is malformed evidence rather
/// than a value Tarwin may truncate.
public struct X64TDXModuleVersion: Equatable, Sendable {
  public let minor: UInt16
  public let major: UInt16
  public let update: UInt16

  @_semantics("tarwin.context.any")
  public init?(metadataMinor: UInt64, metadataMajor: UInt64, metadataUpdate: UInt64) {
    guard let minor = UInt16(exactly: metadataMinor),
      let major = UInt16(exactly: metadataMajor),
      let update = UInt16(exactly: metadataUpdate)
    else { return nil }
    self.minor = minor
    self.major = major
    self.update = update
  }
}

/// Base byte sizes of the module's TD control structures. They are exact
/// 16-bit module metadata values, not allocation policy; zero is malformed
/// because the corresponding architectural object has no empty form.
public struct X64TDXControlStructureSizes: Equatable, Sendable {
  public let tdrBaseBytes: UInt16
  public let tdcsBaseBytes: UInt16
  public let tdvpsBaseBytes: UInt16

  @_semantics("tarwin.context.any")
  public init?(metadataTDRBaseBytes: UInt64, metadataTDCSBaseBytes: UInt64, metadataTDVPSBaseBytes: UInt64) {
    guard let tdr = UInt16(exactly: metadataTDRBaseBytes), tdr != 0,
      let tdcs = UInt16(exactly: metadataTDCSBaseBytes), tdcs != 0,
      let tdvps = UInt16(exactly: metadataTDVPSBaseBytes), tdvps != 0
    else { return nil }
    tdrBaseBytes = tdr
    tdcsBaseBytes = tdcs
    tdvpsBaseBytes = tdvps
  }
}

/// Module handoff version consumed by TDH.SYS.SHUTDOWN. The architectural
/// metadata field is a 16-bit value; wider output is malformed evidence.
public struct X64TDXModuleHandoffVersion: Equatable, Sendable {
  public let rawValue: UInt16

  @_semantics("tarwin.context.any")
  public init?(metadataValue: UInt64) {
    guard let value = UInt16(exactly: metadataValue) else { return nil }
    rawValue = value
  }
}

/// Fixed TD configuration evidence and table bounds reported by module
/// metadata. Attribute and XFAM fixed masks are carried uninterpreted because
/// their bit meanings are guest-feature evidence; the count fields are exact
/// 16-bit architectural values. `cpuidConfigurationCount` must fit the fixed
/// 128-entry architectural table and a TD with zero maximum VCPUs is malformed
/// module evidence rather than an empty guest shape.
public struct X64TDXModuleTDConfigurationEvidence: Equatable, Sendable {
  public let attributesFixed0: UInt64
  public let attributesFixed1: UInt64
  public let xfamFixed0: UInt64
  public let xfamFixed1: UInt64
  public let cpuidConfigurationCount: UInt16
  public let maximumVCPUsPerTD: UInt16

  @_semantics("tarwin.context.any")
  public init?(
    attributesFixed0: UInt64,
    attributesFixed1: UInt64,
    xfamFixed0: UInt64,
    xfamFixed1: UInt64,
    metadataCPUIDConfigurationCount: UInt64,
    metadataMaximumVCPUsPerTD: UInt64
  ) {
    guard let count = UInt16(exactly: metadataCPUIDConfigurationCount),
      count <= X64TDXModuleTDConfigurationMetadata.maximumEntries,
      let maximumVCPUs = UInt16(exactly: metadataMaximumVCPUsPerTD),
      maximumVCPUs != 0
    else { return nil }
    self.attributesFixed0 = attributesFixed0
    self.attributesFixed1 = attributesFixed1
    self.xfamFixed0 = xfamFixed0
    self.xfamFixed1 = xfamFixed1
    cpuidConfigurationCount = count
    maximumVCPUsPerTD = maximumVCPUs
  }
}

/// One decoded configurable CPUID row reported by the initialized module.
/// The leaf metadata word carries leaf in bits 31...0 and subleaf/index in
/// bits 63...32. The first value word carries EAX then EBX in the same order;
/// the second carries ECX then EDX. These are module-supported configuration
/// facts, not admission that a guest may use the leaf's feature.
public struct X64TDXCPUIDConfiguration: Equatable, Sendable {
  public let leaf: UInt32
  public let subleaf: UInt32
  public let eax: UInt32
  public let ebx: UInt32
  public let ecx: UInt32
  public let edx: UInt32

  @_semantics("tarwin.context.any")
  public init(leafField: UInt64, valueWord0: UInt64, valueWord1: UInt64) {
    leaf = UInt32(leafField & 0xffff_ffff)
    subleaf = UInt32(leafField >> 32)
    eax = UInt32(valueWord0 & 0xffff_ffff)
    ebx = UInt32(valueWord0 >> 32)
    ecx = UInt32(valueWord1 & 0xffff_ffff)
    edx = UInt32(valueWord1 >> 32)
  }
}

/// Byte layout facts of the architectural TDMR information structure. The
/// fixed eight-word header is followed by 16-byte reserved-area records and
/// the complete structure stride is 512-byte aligned.
public enum X64TDXTDMRLayout {
  public static let base: Int = 0
  public static let size: Int = 8
  public static let pamt1GBase: Int = 16
  public static let pamt1GBytes: Int = 24
  public static let pamt2MBase: Int = 32
  public static let pamt2MBytes: Int = 40
  public static let pamt4KBase: Int = 48
  public static let pamt4KBytes: Int = 56
  public static let reservedAreas: Int = 64
  public static let reservedAreaBytes: Int = 16
  public static let structureAlignment: UInt64 = 512
  public static let physicalAddressArrayAlignment: UInt64 = 512
  public static let regionAlignment: UInt64 = 1 << 30
}

@_semantics("tarwin.context.any")
private func x64TDXAlignUp(_ value: UInt64, alignment: UInt64) -> UInt64? {
  guard alignment != 0, alignment & (alignment - 1) == 0 else { return nil }
  let mask = alignment - 1
  guard value <= UInt64.max - mask else { return nil }
  return (value + mask) & ~mask
}

@_semantics("tarwin.context.any")
private func x64TDXPageAlignUp(_ value: UInt64) -> UInt64? {
  x64TDXAlignUp(value, alignment: 4096)
}

/// The module's metadata-reported TDMR capacity and PAMT entry sizes. These
/// values are exact outputs of the initialized module, not constants Tarwin
/// may assume across module versions.
public struct X64TDXTDMRCapabilities: Equatable, Sendable {
  public let maximumTDMRs: UInt16
  public let maximumReservedAreasPerTDMR: UInt16
  public let pamt4KEntryBytes: UInt16
  public let pamt2MEntryBytes: UInt16
  public let pamt1GEntryBytes: UInt16
  /// Bits per 4 KiB page in the dynamic-PAMT bitmap. Present only when the
  /// module's FEATURES0 evidence has the dynamic-PAMT bit.
  public let dynamicPAMTPageBitmapEntryBits: UInt8?

  @_semantics("tarwin.context.any")
  public init?(
    maximumTDMRs: UInt16,
    maximumReservedAreasPerTDMR: UInt16,
    pamt4KEntryBytes: UInt16,
    pamt2MEntryBytes: UInt16,
    pamt1GEntryBytes: UInt16,
    dynamicPAMTPageBitmapEntryBits: UInt8? = nil
  ) {
    guard maximumTDMRs != 0,
      pamt4KEntryBytes != 0, pamt2MEntryBytes != 0, pamt1GEntryBytes != 0
    else { return nil }
    if let bits = dynamicPAMTPageBitmapEntryBits {
      guard bits != 0, bits <= 64 else { return nil }
    }
    self.maximumTDMRs = maximumTDMRs
    self.maximumReservedAreasPerTDMR = maximumReservedAreasPerTDMR
    self.pamt4KEntryBytes = pamt4KEntryBytes
    self.pamt2MEntryBytes = pamt2MEntryBytes
    self.pamt1GEntryBytes = pamt1GEntryBytes
    self.dynamicPAMTPageBitmapEntryBits = dynamicPAMTPageBitmapEntryBits
  }

  /// Decode the module metadata's full-width values without truncation.
  /// Counts are architectural 16-bit capacity fields in this surface; any
  /// wider nonzero module value is unsupported evidence rather than a value
  /// Tarwin may wrap. Dynamic-PAMT bitmap width is optional exactly as the
  /// metadata is optional and must be nonzero and representable when present.
  @_semantics("tarwin.context.any")
  public init?(
    metadataMaximumTDMRs: UInt64,
    metadataMaximumReservedAreasPerTDMR: UInt64,
    pamt4KEntryBytes: UInt64,
    pamt2MEntryBytes: UInt64,
    pamt1GEntryBytes: UInt64,
    dynamicPAMTPageBitmapEntryBits: UInt64? = nil
  ) {
    guard let maximumTDMRs = UInt16(exactly: metadataMaximumTDMRs),
      let maximumReserved = UInt16(exactly: metadataMaximumReservedAreasPerTDMR),
      let pamt4K = UInt16(exactly: pamt4KEntryBytes),
      let pamt2M = UInt16(exactly: pamt2MEntryBytes),
      let pamt1G = UInt16(exactly: pamt1GEntryBytes)
    else { return nil }
    let dynamicBits: UInt8?
    if let bits = dynamicPAMTPageBitmapEntryBits {
      guard let exact = UInt8(exactly: bits) else { return nil }
      dynamicBits = exact
    } else {
      dynamicBits = nil
    }
    self.init(
      maximumTDMRs: maximumTDMRs,
      maximumReservedAreasPerTDMR: maximumReserved,
      pamt4KEntryBytes: pamt4K,
      pamt2MEntryBytes: pamt2M,
      pamt1GEntryBytes: pamt1G,
      dynamicPAMTPageBitmapEntryBits: dynamicBits)
  }

  /// Bytes in one variable-sized architectural TDMR information structure.
  /// The fixed header is 64 bytes and each reserved-area record is 16 bytes;
  /// the result is rounded up to the architectural 512-byte structure stride.
  @_semantics("tarwin.context.any")
  public var tdmrInfoStride: UInt64? {
    let areaBytes = UInt64(maximumReservedAreasPerTDMR)
      .multipliedReportingOverflow(by: UInt64(X64TDXTDMRLayout.reservedAreaBytes))
    guard !areaBytes.overflow else { return nil }
    let total = UInt64(X64TDXTDMRLayout.reservedAreas) + areaBytes.partialValue
    return x64TDXAlignUp(total, alignment: X64TDXTDMRLayout.structureAlignment)
  }

  /// Bytes of the physically contiguous array of TDMR structure addresses
  /// passed to TDH.SYS.CONFIG. The array is sized to the next power of two
  /// and never below the architectural 512-byte alignment quantum.
  @_semantics("tarwin.context.any")
  public func tdmrPhysicalAddressArrayBytes(count: UInt16) -> UInt64? {
    guard count != 0, count <= maximumTDMRs else { return nil }
    let raw = UInt64(count).multipliedReportingOverflow(by: 8)
    guard !raw.overflow else { return nil }
    var bytes = X64TDXTDMRLayout.physicalAddressArrayAlignment
    while bytes < raw.partialValue {
      guard bytes <= UInt64.max / 2 else { return nil }
      bytes *= 2
    }
    return bytes
  }
}

/// One page-granular physical-memory interval used in TDMR planning. It may
/// describe convertible memory or one contiguous PAMT backing allocation.
public struct X64TDXMemoryRange: Equatable, Sendable {
  public let base: UInt64
  /// Exclusive end. It is always greater than `base`.
  public let end: UInt64

  @_semantics("tarwin.context.any")
  public init?(base: UInt64, end: UInt64) {
    guard base & 4095 == 0, end & 4095 == 0, base < end else { return nil }
    self.base = base
    self.end = end
  }

  @_semantics("tarwin.context.any")
  public init?(base: UInt64, bytes: UInt64) {
    guard base & 4095 == 0, bytes != 0, bytes & 4095 == 0,
      base <= UInt64.max - bytes
    else { return nil }
    self.init(base: base, end: base + bytes)
  }

  @_semantics("tarwin.context.any")
  public var bytes: UInt64 { end - base }

  /// The page-aligned intersection of two intervals, or nil when they are
  /// disjoint. Both inputs already carry page-aligned exact ends.
  @_semantics("tarwin.context.any")
  public func intersection(_ other: X64TDXMemoryRange) -> X64TDXMemoryRange? {
    let base = max(base, other.base)
    let end = min(end, other.end)
    guard base < end else { return nil }
    return X64TDXMemoryRange(base: base, end: end)
  }
}

// Invariant: The loop index is nonzero and below `ranges.count`, so both
// `index - 1` and `index` name initialized elements of the caller-pinned input.
@_semantics("tarwin.context.any")
private func x64TDXRangesOrderedAndDisjoint(
  _ ranges: UnsafeBufferPointer<X64TDXMemoryRange>
) -> Bool {
  if ranges.count == 0 { return true }
  var index = 1
  while index < ranges.count {
    let previous = unsafe ranges[index - 1]
    let current = unsafe ranges[index]
    if previous.end > current.base { return false }
    index += 1
  }
  return true
}

/// One architectural TDX memory region. Base and size are always multiples
/// of 1 GiB after the architectural expansion of convertible-memory input.
public struct X64TDXTDMRExtent: Equatable, Sendable {
  public let base: UInt64
  public let bytes: UInt64

  @_semantics("tarwin.context.any")
  public init?(base: UInt64, bytes: UInt64) {
    guard bytes != 0,
      base & (X64TDXTDMRLayout.regionAlignment - 1) == 0,
      bytes & (X64TDXTDMRLayout.regionAlignment - 1) == 0,
      base <= UInt64.max - bytes
    else { return nil }
    self.base = base
    self.bytes = bytes
  }

  @_semantics("tarwin.context.any")
  public var end: UInt64 { base + bytes }

  @_semantics("tarwin.context.any")
  public var memoryRange: X64TDXMemoryRange? {
    X64TDXMemoryRange(base: base, end: end)
  }
}

/// Expand sorted, non-overlapping convertible-memory ranges into the minimum
/// sequence of architectural 1 GiB-aligned TDMRs used by the host handoff.
/// Expanded intervals that overlap or touch coalesce because covering the
/// interval twice is impossible and splitting it would only manufacture hole
/// reservations. `output` may be larger than the result; only the returned
/// count is meaningful. Nil means malformed ordering/geometry or exhausted
/// capacity.
// Invariant: The capacity proof bounds every output index written below.
// The input ordering proof makes the single ascending pass exact.
@_semantics("tarwin.context.any")
public func x64TDXTDMRExtents(
  convertibleMemory: UnsafeBufferPointer<X64TDXMemoryRange>,
  maximumTDMRs: Int,
  output: UnsafeMutableBufferPointer<X64TDXTDMRExtent>
) -> Int? {
  guard maximumTDMRs > 0, maximumTDMRs <= output.count,
    convertibleMemory.count != 0, unsafe x64TDXRangesOrderedAndDisjoint(convertibleMemory)
  else { return nil }

  var count = 0
  var currentBase: UInt64 = 0
  var currentEnd: UInt64 = 0
  var haveCurrent = false

  func finishCurrent() -> Bool {
    guard haveCurrent else { return true }
    guard count < maximumTDMRs,
      let extent = X64TDXTDMRExtent(base: currentBase, bytes: currentEnd - currentBase)
    else { return false }
    unsafe output[count] = extent
    count += 1
    return true
  }

  var rangeIndex = 0
  while rangeIndex < convertibleMemory.count {
    let range = unsafe convertibleMemory[rangeIndex]
    rangeIndex += 1
    guard let alignedEnd = x64TDXAlignUp(
      range.end, alignment: X64TDXTDMRLayout.regionAlignment)
    else { return nil }
    let alignedBase = range.base & ~(X64TDXTDMRLayout.regionAlignment - 1)

    if haveCurrent {
      if alignedEnd <= currentEnd { continue }
      if alignedBase <= currentEnd {
        currentEnd = alignedEnd
        continue
      }
      guard finishCurrent() else { return nil }
      haveCurrent = false
    }

    guard alignedBase < alignedEnd else { continue }
    currentBase = alignedBase
    currentEnd = alignedEnd
    haveCurrent = true
  }
  guard finishCurrent(), count != 0 else { return nil }
  return count
}

/// The three architectural PAMT areas of one TDMR. They are slices of one
/// contiguous backing allocation in 4 KiB, 2 MiB, then 1 GiB entry order.
public struct X64TDXPAMTLayout: Equatable, Sendable {
  public let backingBase: UInt64
  public let backingBytes: UInt64
  public let pamt4KBase: UInt64
  public let pamt4KBytes: UInt64
  public let pamt2MBase: UInt64
  public let pamt2MBytes: UInt64
  public let pamt1GBase: UInt64
  public let pamt1GBytes: UInt64

  @_semantics("tarwin.context.any")
  public var backing: X64TDXMemoryRange? {
    X64TDXMemoryRange(base: backingBase, bytes: backingBytes)
  }
}

@_semantics("tarwin.context.any")
private func x64TDXPAMTBytes(
  tdmrBytes: UInt64,
  pageShift: UInt8,
  entryBytes: UInt64
) -> UInt64? {
  guard entryBytes != 0, tdmrBytes >> pageShift != 0 else { return nil }
  let entries = tdmrBytes >> pageShift
  let product = entries.multipliedReportingOverflow(by: entryBytes)
  guard !product.overflow else { return nil }
  return x64TDXPageAlignUp(product.partialValue)
}

@_semantics("tarwin.context.any")
private func x64TDXDynamicPAMTBitmapBytes(
  tdmrBytes: UInt64,
  bitsPerPage: UInt64
) -> UInt64? {
  guard bitsPerPage != 0, bitsPerPage <= 64 else { return nil }
  let pages = tdmrBytes >> 12
  guard pages != 0 else { return nil }
  let bits = pages.multipliedReportingOverflow(by: bitsPerPage)
  guard !bits.overflow else { return nil }
  let rounded = bits.partialValue.addingReportingOverflow(7)
  guard !rounded.overflow else { return nil }
  return x64TDXPageAlignUp(rounded.partialValue / 8)
}

/// Compute the PAMT geometry for one expanded TDMR and one caller-pinned,
/// page-aligned contiguous backing allocation base. With module FEATURES0
/// dynamic-PAMT evidence the architectural 4 KiB-entry array is replaced by
/// the module metadata's page bitmap; the 2 MiB and 1 GiB arrays keep their
/// ordinary entry sizes. The result is layout arithmetic only: the composition
/// owns allocation, cache-coherence conversion and reservation of this backing
/// inside TDMRs.
@_semantics("tarwin.context.any")
public func x64TDXPAMTLayout(
  tdmr: X64TDXTDMRExtent,
  backingBase: UInt64,
  capabilities: X64TDXTDMRCapabilities,
  moduleFeatures0: UInt64
) -> X64TDXPAMTLayout? {
  guard backingBase != 0, backingBase & 4095 == 0 else { return nil }
  let bytes4K: UInt64
  if moduleFeatures0 & X64TDXModuleFeatures0.dynamicPAMT != 0 {
    guard let bits = capabilities.dynamicPAMTPageBitmapEntryBits,
      let computed = x64TDXDynamicPAMTBitmapBytes(tdmrBytes: tdmr.bytes, bitsPerPage: UInt64(bits))
    else { return nil }
    bytes4K = computed
  } else {
    guard let computed = x64TDXPAMTBytes(
        tdmrBytes: tdmr.bytes, pageShift: 12, entryBytes: UInt64(capabilities.pamt4KEntryBytes))
    else { return nil }
    bytes4K = computed
  }
  guard let bytes2M = x64TDXPAMTBytes(
    tdmrBytes: tdmr.bytes, pageShift: 21, entryBytes: UInt64(capabilities.pamt2MEntryBytes)),
    let bytes1G = x64TDXPAMTBytes(
      tdmrBytes: tdmr.bytes, pageShift: 30, entryBytes: UInt64(capabilities.pamt1GEntryBytes))
  else { return nil }
  let pair = bytes4K.addingReportingOverflow(bytes2M)
  let total = pair.partialValue.addingReportingOverflow(bytes1G)
  guard !pair.overflow, !total.overflow,
    backingBase <= UInt64.max - total.partialValue
  else { return nil }
  return X64TDXPAMTLayout(
    backingBase: backingBase, backingBytes: total.partialValue,
    pamt4KBase: backingBase, pamt4KBytes: bytes4K,
    pamt2MBase: backingBase + bytes4K, pamt2MBytes: bytes2M,
    pamt1GBase: backingBase + bytes4K + bytes2M, pamt1GBytes: bytes1G)
}

/// One architectural reserved area inside a TDMR. Offset and size are both
/// page granular, nonzero size is required, and records are passed in
/// ascending non-overlapping order.
public struct X64TDXReservedArea: Equatable, Sendable {
  public let offset: UInt64
  public let bytes: UInt64

  @_semantics("tarwin.context.any")
  public init?(offset: UInt64, bytes: UInt64) {
    guard bytes != 0, offset & 4095 == 0, bytes & 4095 == 0,
      offset <= UInt64.max - bytes
    else { return nil }
    self.offset = offset
    self.bytes = bytes
  }

  @_semantics("tarwin.context.any")
  public var end: UInt64 { offset + bytes }
}

private struct X64TDXHoleSequence {
  let tdmr: X64TDXMemoryRange
  var memoryIndex: Int = 0
  var previousEnd: UInt64
  var finished = false

  @_semantics("tarwin.context.any")
  init(tdmr: X64TDXMemoryRange) {
    self.tdmr = tdmr
    previousEnd = tdmr.base
  }

  // Invariant: `memoryIndex` advances monotonically and is read only below
  // `convertibleMemory.count`; each indexed element is therefore initialized
  // caller-pinned memory-range input.
  @_semantics("tarwin.context.any")
  mutating func next(
    convertibleMemory: UnsafeBufferPointer<X64TDXMemoryRange>
  ) -> X64TDXMemoryRange? {
    if finished { return nil }
    while memoryIndex < convertibleMemory.count {
      let range = unsafe convertibleMemory[memoryIndex]
      if range.end <= tdmr.base {
        memoryIndex += 1
        continue
      }
      if range.base >= tdmr.end {
        memoryIndex = convertibleMemory.count
        break
      }
      let start = max(range.base, tdmr.base)
      let end = min(range.end, tdmr.end)
      if start <= previousEnd {
        if end > previousEnd { previousEnd = end }
        if end >= tdmr.end {
          memoryIndex = convertibleMemory.count
          finished = false
          break
        }
        memoryIndex += 1
        continue
      }
      guard let hole = X64TDXMemoryRange(base: previousEnd, end: start) else {
        finished = true
        return nil
      }
      previousEnd = max(end, start)
      if range.end >= tdmr.end {
        memoryIndex = convertibleMemory.count
      } else {
        memoryIndex += 1
      }
      return hole
    }
    if previousEnd < tdmr.end {
      let hole = X64TDXMemoryRange(base: previousEnd, end: tdmr.end)
      previousEnd = tdmr.end
      finished = true
      return hole
    }
    finished = true
    return nil
  }
}

/// Construct the ascending reserved-area records of one TDMR from holes in
/// convertible memory plus every PAMT backing intersection. Inputs must be
/// independently sorted and non-overlapping. PAMT intersections that overlap
/// each other or a memory hole are malformed because one architectural record
/// cannot mean two different reservations. Nil means malformed input, exhausted
/// architectural capacity or insufficient output storage; output is scratch
/// and only a non-nil return count defines meaningful records.
// Invariant: Before each write the merge's count is explicitly compared with
// both architectural and caller capacities. Input ordering was validated
// before the merge, so the smaller base is always the next architectural record.
@_semantics("tarwin.context.any")
public func x64TDXTDMRReservedAreas(
  tdmr: X64TDXTDMRExtent,
  convertibleMemory: UnsafeBufferPointer<X64TDXMemoryRange>,
  pamtBacking: UnsafeBufferPointer<X64TDXMemoryRange>,
  maximumReservedAreas: Int,
  output: UnsafeMutableBufferPointer<X64TDXReservedArea>
) -> Int? {
  guard maximumReservedAreas >= 0, maximumReservedAreas <= output.count,
    let tdmrRange = tdmr.memoryRange,
    unsafe x64TDXRangesOrderedAndDisjoint(convertibleMemory),
    unsafe x64TDXRangesOrderedAndDisjoint(pamtBacking)
  else { return nil }

  var holes = X64TDXHoleSequence(tdmr: tdmrRange)
  var hole = unsafe holes.next(convertibleMemory: convertibleMemory)
  var pamtIndex = 0
  var pamt: X64TDXMemoryRange?
  if pamtBacking.count != 0 {
    pamt = unsafe pamtBacking[0].intersection(tdmrRange)
    while pamt == nil && pamtIndex + 1 < pamtBacking.count {
      pamtIndex += 1
      pamt = unsafe pamtBacking[pamtIndex].intersection(tdmrRange)
    }
  }

  var count = 0
  var previousEnd = UInt64(0)
  var havePrevious = false
  while hole != nil || pamt != nil {
    let selected: X64TDXMemoryRange
    let selectHole: Bool
    if let presentHole = hole {
      if let presentPAMT = pamt {
        selectHole = presentHole.base < presentPAMT.base
      } else {
        selectHole = true
      }
    } else {
      selectHole = false
    }
    if selectHole, let present = hole {
      selected = present
      hole = unsafe holes.next(convertibleMemory: convertibleMemory)
    } else if let present = pamt {
      selected = present
      repeat {
        pamtIndex += 1
        pamt = pamtIndex < pamtBacking.count
          ? unsafe pamtBacking[pamtIndex].intersection(tdmrRange) : nil
      } while pamt == nil && pamtIndex < pamtBacking.count
    } else {
      return nil
    }

    if havePrevious, previousEnd > selected.base { return nil }
    guard selected.base >= tdmr.base, selected.end <= tdmr.end,
      count < maximumReservedAreas,
      let area = X64TDXReservedArea(
        offset: selected.base - tdmr.base, bytes: selected.bytes)
    else { return nil }
    unsafe output[count] = area
    count += 1
    previousEnd = selected.end
    havePrevious = true
  }
  return count
}


/// Whether the half-open unencrypted data physical extent `[base, end)` is
/// representable below the KeyID aliases of Intel TME/TDX geometry. The TDX
/// module's architectural structure addresses and memory-region bounds are
/// data physical addresses, not encrypted aliases; any extent that reaches
/// the KeyID bits would change meaning when encoded. Inputs here are already
/// architectural extents, so alignment and ownership are validated by their
/// own types rather than repeated as policy.
@_semantics("tarwin.context.any")
public func x64TDXDataPhysicalExtentWithinKeyIDGeometry(
  base: UInt64,
  end: UInt64,
  geometry: X64IntelMemoryEncryptionGeometry
) -> Bool {
  guard base < end else { return false }
  let limit = UInt64(1) << UInt64(geometry.dataAddressBits)
  return end <= limit
}

/// Positions of the six common host-SEAMCALL register cells consumed by
/// `x64InvokeTDXSEAMCall`. The order is architectural operand order, not the
/// x64 instruction encoding's register numbers.
public enum X64TDXHostSEAMCallRegisterIndex {
  public static let rcx: Int = 0
  public static let rdx: Int = 1
  public static let r8: Int = 2
  public static let r9: Int = 3
  public static let r10: Int = 4
  public static let r11: Int = 5
  public static let count: Int = 6
}

// Invariant: The count proof bounds the six writes. Every cell is first
// cleared so reserved or operand-unused registers carry architectural zero,
// then the exact consumed prefix is overwritten. No write escapes the caller's
// pinned buffer.
@_semantics("tarwin.context.any")
func x64TDXClearHostSEAMCallRegisters(
  _ registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard registers.count >= X64TDXHostSEAMCallRegisterIndex.count else { return false }
  var index = 0
  while index < X64TDXHostSEAMCallRegisterIndex.count {
    unsafe registers[index] = 0
    index += 1
  }
  return true
}

/// Publish TDH.SYS.RD input as one complete six-cell register image. RDX is
/// the metadata field and all other input cells are zero.
// Invariant: The six-cell clear succeeded before the indexed RDX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteSystemReadRegisterImage(
  _ operands: X64TDXSystemReadOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  return true
}

/// Publish TDH.SYS.CONFIG input as one complete six-cell register image. RCX,
/// RDX and R8 are the validated operands; R9 through R11 are architectural
/// zero rather than leftover caller state.
// Invariant: The six-cell clear succeeded before the indexed operand writes,
// so every write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteSystemConfigureRegisterImage(
  _ operands: X64TDXSystemConfigureOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rdx] = operands.rdx
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.r8] = operands.r8
  return true
}

/// Publish TDH.SYS.TDMR.INIT input as one complete six-cell register image.
/// RCX is the region base and all other input cells are zero.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteTDMRInitializationRegisterImage(
  _ operands: X64TDXTDMRInitializationOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Publish TDH.SYS.INIT input as one complete six-cell register image.
/// RCX is the module-attribute input of the current host ABI; every attribute
/// bit is architecturally reserved, so the only valid input image is zero in
/// every common register cell.
// Invariant: The helper's count proof bounds every write to the caller-pinned
// register image; this leaf adds no further indexed write.
@_semantics("tarwin.context.any")
public func x64TDXWriteSystemInitializeRegisterImage(
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  unsafe x64TDXClearHostSEAMCallRegisters(registers)
}

/// Publish TDH.SYS.LP.INIT input as one complete six-cell register image.
/// The leaf consumes no common input operands, so every cell is zero.
// Invariant: The helper's count proof bounds every write to the caller-pinned
// register image; this leaf adds no further indexed write.
@_semantics("tarwin.context.any")
public func x64TDXWriteLogicalProcessorInitializeRegisterImage(
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  unsafe x64TDXClearHostSEAMCallRegisters(registers)
}

/// Publish TDH.SYS.KEY.CONFIG input as one complete six-cell register image.
/// The leaf consumes no common input operands, so every cell is zero.
// Invariant: The helper's count proof bounds every write to the caller-pinned
// register image; this leaf adds no further indexed write.
@_semantics("tarwin.context.any")
public func x64TDXWriteKeyConfigureRegisterImage(
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  unsafe x64TDXClearHostSEAMCallRegisters(registers)
}

/// Input operands for TDH.SYS.RD. RDX carries the
/// architectural metadata field and, after a successful call, R8 carries its
/// value. No other register cell is interpreted by this surface.
public struct X64TDXSystemReadOperands: Equatable, Sendable {
  public let rdx: UInt64

  @_semantics("tarwin.context.any")
  public init(field: UInt64) { rdx = field }
}

/// Inputs for TDH.SYS.CONFIG. RCX is the physical base of the power-of-two
/// sized, 512-byte-aligned TDMR address array, RDX is the exact number of
/// consumed entries, and R8 is the module global KeyID with bit 16 selecting
/// dynamic PAMT only when the module metadata proves that feature.
public struct X64TDXSystemConfigureOperands: Equatable, Sendable {
  public static let dynamicPAMTFlag: UInt64 = 1 << 16

  public let rcx: UInt64
  public let rdx: UInt64
  public let r8: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    tdmrAddressArrayPhysical: UInt64,
    tdmrCount: UInt16,
    capabilities: X64TDXTDMRCapabilities,
    keyIDEvidence: X64IntelTDXHostKeyIDEvidence,
    moduleFeatures0: UInt64
  ) {
    guard tdmrAddressArrayPhysical != 0,
      tdmrAddressArrayPhysical & (X64TDXTDMRLayout.physicalAddressArrayAlignment - 1) == 0,
      let arrayBytes = capabilities.tdmrPhysicalAddressArrayBytes(count: tdmrCount)
    else { return nil }
    let arrayEnd = tdmrAddressArrayPhysical.addingReportingOverflow(arrayBytes)
    guard !arrayEnd.overflow,
      x64TDXDataPhysicalExtentWithinKeyIDGeometry(
        base: tdmrAddressArrayPhysical,
        end: arrayEnd.partialValue,
        geometry: keyIDEvidence.geometry),
      let globalKeyID = keyIDEvidence.partition.tdxGlobalKeyID
    else { return nil }
    let dynamicPAMT = moduleFeatures0 & X64TDXModuleFeatures0.dynamicPAMT != 0
    if dynamicPAMT {
      guard capabilities.dynamicPAMTPageBitmapEntryBits != nil else { return nil }
    }
    rcx = tdmrAddressArrayPhysical
    rdx = UInt64(tdmrCount)
    r8 = UInt64(globalKeyID) | (dynamicPAMT ? Self.dynamicPAMTFlag : 0)
  }
}

/// Input for one TDH.SYS.TDMR.INIT call. RCX is the TDMR base. A successful
/// call reports the next-to-initialize address in RDX; every value below
/// the region end, including zero, means the same region must be resumed,
/// while an address at or beyond the end completes it.
public struct X64TDXTDMRInitializationOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init(tdmr: X64TDXTDMRExtent) {
    rcx = tdmr.base
  }
}

/// Whether successful TDH.SYS.TDMR.INIT output leaves part of `tdmr`
/// uninitialized. This is exact architectural progress arithmetic, not a
/// timeout or retry policy.
@_semantics("tarwin.context.any")
public func x64TDXTDMRInitializationIncomplete(
  nextToInitializeRDX: UInt64,
  tdmr: X64TDXTDMRExtent
) -> Bool {
  nextToInitializeRDX < tdmr.end
}

/// Whether reserved-area records are strictly ascending and non-overlapping
/// inside `tdmr`. A zero-count input is valid: it means no holes or PAMT
/// backing intersect the region.
// Invariant: `areaIndex` is tested against `areas.count` before every indexed
// read, so each read is an initialized caller-pinned reserved-area record.
@_semantics("tarwin.context.any")
private func x64TDXReservedAreasValid(
  _ areas: UnsafeBufferPointer<X64TDXReservedArea>,
  tdmr: X64TDXTDMRExtent
) -> Bool {
  var previousEnd = UInt64(0)
  var havePrevious = false
  var areaIndex = 0
  while areaIndex < areas.count {
    let area = unsafe areas[areaIndex]
    areaIndex += 1
    guard area.end <= tdmr.bytes else { return false }
    if havePrevious, previousEnd > area.offset { return false }
    previousEnd = area.end
    havePrevious = true
  }
  return true
}

/// Whether validated ascending reserved records cover every byte of
/// `required`, already clipped to `tdmr`. Coverage rather than record equality
/// is the architectural requirement: a larger hole or coalesced reservation
/// may cover PAMT backing exactly as well as a dedicated record.
// Invariant: `index` is tested against `areas.count` before every indexed
// read, so each record read is initialized caller-pinned input.
@_semantics("tarwin.context.any")
private func x64TDXReservedAreasCover(
  _ areas: UnsafeBufferPointer<X64TDXReservedArea>,
  required: X64TDXMemoryRange?,
  tdmr: X64TDXTDMRExtent
) -> Bool {
  guard let required else { return true }
  guard required.base >= tdmr.base, required.end <= tdmr.end else { return false }
  let first = required.base - tdmr.base
  let end = required.end - tdmr.base
  var coveredEnd = first
  var index = 0
  while index < areas.count {
    let area = unsafe areas[index]
    index += 1
    if area.end <= first { continue }
    if area.offset >= end { break }
    if area.offset > coveredEnd { return false }
    coveredEnd = max(coveredEnd, area.end)
    if coveredEnd >= end { return true }
  }
  return coveredEnd >= end
}

/// Serialize one architectural TDMR information structure into exactly its
/// caller-pinned stride. The buffer is zero-filled first because unused
/// reserved entries are architectural zero records, then the eight fixed
/// words and validated reserved records are written in little-endian x64
/// memory order. Every PAMT backing intersection with the TDMR must be
/// covered by those records. Validation is complete before the first write:
/// false leaves the storage unchanged.
// Invariant: The exact byte-count guard proves `words.count` is the stride
// in whole words. Reserved-count validation bounds every entry index; the
// structure stride itself is a nonzero multiple of eight by construction.
@_semantics("tarwin.context.any")
public func x64TDXWriteTDMRInfo(
  tdmr: X64TDXTDMRExtent,
  pamt: X64TDXPAMTLayout,
  reservedAreas: UnsafeBufferPointer<X64TDXReservedArea>,
  capabilities: X64TDXTDMRCapabilities,
  into words: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard let stride = capabilities.tdmrInfoStride,
    stride % 8 == 0, words.count == Int(stride / 8),
    reservedAreas.count <= Int(capabilities.maximumReservedAreasPerTDMR),
    unsafe x64TDXReservedAreasValid(reservedAreas, tdmr: tdmr),
    let tdmrRange = tdmr.memoryRange,
    let backing = pamt.backing,
    unsafe x64TDXReservedAreasCover(
      reservedAreas, required: backing.intersection(tdmrRange), tdmr: tdmr),
    pamt.backingBase != 0, pamt.backingBase & 4095 == 0,
    pamt.backingBytes != 0, pamt.backingBytes & 4095 == 0,
    pamt.pamt4KBase == pamt.backingBase,
    pamt.pamt4KBytes != 0, pamt.pamt4KBytes & 4095 == 0,
    pamt.pamt2MBytes != 0, pamt.pamt2MBytes & 4095 == 0,
    pamt.pamt1GBytes != 0, pamt.pamt1GBytes & 4095 == 0
  else { return false }
  let pamt4KEnd = pamt.pamt4KBase.addingReportingOverflow(pamt.pamt4KBytes)
  let pamt2MEnd = pamt.pamt2MBase.addingReportingOverflow(pamt.pamt2MBytes)
  let pamt1GEnd = pamt.pamt1GBase.addingReportingOverflow(pamt.pamt1GBytes)
  let backingEnd = pamt.backingBase.addingReportingOverflow(pamt.backingBytes)
  let fixed4And2 = pamt.pamt4KBytes.addingReportingOverflow(pamt.pamt2MBytes)
  let fixedTotal = fixed4And2.partialValue.addingReportingOverflow(pamt.pamt1GBytes)
  guard !pamt4KEnd.overflow, !pamt2MEnd.overflow, !pamt1GEnd.overflow,
    !backingEnd.overflow, !fixed4And2.overflow, !fixedTotal.overflow,
    pamt.pamt2MBase == pamt4KEnd.partialValue,
    pamt.pamt1GBase == pamt2MEnd.partialValue,
    backingEnd.partialValue == pamt1GEnd.partialValue,
    pamt.backingBytes == fixedTotal.partialValue
  else { return false }

  var index = 0
  while index < words.count {
    unsafe words[index] = 0
    index += 1
  }
  unsafe words[X64TDXTDMRLayout.base / 8] = tdmr.base
  unsafe words[X64TDXTDMRLayout.size / 8] = tdmr.bytes
  unsafe words[X64TDXTDMRLayout.pamt1GBase / 8] = pamt.pamt1GBase
  unsafe words[X64TDXTDMRLayout.pamt1GBytes / 8] = pamt.pamt1GBytes
  unsafe words[X64TDXTDMRLayout.pamt2MBase / 8] = pamt.pamt2MBase
  unsafe words[X64TDXTDMRLayout.pamt2MBytes / 8] = pamt.pamt2MBytes
  unsafe words[X64TDXTDMRLayout.pamt4KBase / 8] = pamt.pamt4KBase
  unsafe words[X64TDXTDMRLayout.pamt4KBytes / 8] = pamt.pamt4KBytes

  for areaIndex in 0..<reservedAreas.count {
    let word = X64TDXTDMRLayout.reservedAreas / 8 + areaIndex * 2
    unsafe words[word] = unsafe reservedAreas[areaIndex].offset
    unsafe words[word + 1] = unsafe reservedAreas[areaIndex].bytes
  }
  return true
}

/// Serialize the physically contiguous array of TDMR structure addresses
/// consumed by TDH.SYS.CONFIG. `output` is the complete array allocation: its
/// byte count must be the exact power-of-two array size, entries beyond the
/// consumed count are zero, and every consumed structure address is nonzero
/// and 512-byte aligned. Validation is complete before mutation.
// Invariant: The byte-count and count proofs bound every write to initialized
// caller storage. The zero pass covers the whole array exactly once before
// the consumed prefix is published.
@_semantics("tarwin.context.any")
public func x64TDXWriteTDMRPhysicalAddressArray(
  physicalAddresses: UnsafeBufferPointer<UInt64>,
  capabilities: X64TDXTDMRCapabilities,
  output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard physicalAddresses.count != 0,
    physicalAddresses.count <= Int(capabilities.maximumTDMRs),
    let count16 = UInt16(exactly: physicalAddresses.count),
    let bytes = capabilities.tdmrPhysicalAddressArrayBytes(count: count16),
    bytes % 8 == 0, output.count == Int(bytes / 8)
  else { return false }
  var inputIndex = 0
  while inputIndex < physicalAddresses.count {
    let address = unsafe physicalAddresses[inputIndex]
    inputIndex += 1
    guard address != 0,
      address & (X64TDXTDMRLayout.structureAlignment - 1) == 0
    else { return false }
  }

  var index = 0
  while index < output.count {
    unsafe output[index] = 0
    index += 1
  }
  for input in 0..<physicalAddresses.count {
    unsafe output[input] = unsafe physicalAddresses[input]
  }
  return true
}

/// Architectural machine-wide ordering phase for TDX host-module activation.
/// This is not a software policy choice: TDH.SYS.CONFIG supplies the memory
/// geometry and global KeyID before TDH.SYS.KEY.CONFIG may configure that key
/// on the physical packages, and TDMR initialization is complete only after
/// the global key has been configured everywhere. CPU/package enumeration,
/// SEAMCALL serialization, cache writeback and error recovery remain outside
/// this pure ordering value.
public enum X64TDXModuleInitializationPhase: UInt8, Equatable, Sendable {
  case systemConfiguration
  case globalKeyConfiguration
  case tdmrInitialization
  case initialized
}

/// Exact scalar evidence for the architectural TDX module initialization
/// order. A successful TDH.SYS.CONFIG is recorded once, then the composition
/// records global-key configuration only after TDH.SYS.KEY.CONFIG has
/// succeeded once on every physical package in the machine, then it records
/// the completion of distinct TDMRs. The count cannot prove distinctness by
/// itself because TDMRs may architecturally initialize in any order or in
/// parallel; the caller owns the per-region completion evidence and uses this
/// value to publish the machine-wide ordering exactly.
public struct X64TDXModuleInitializationOrder: Equatable, Sendable {
  public let tdmrCount: UInt16
  public private(set) var phase: X64TDXModuleInitializationPhase
  public private(set) var completedTDMRs: UInt16

  @_semantics("tarwin.context.any")
  public init?(tdmrCount: UInt16, capabilities: X64TDXTDMRCapabilities) {
    guard tdmrCount != 0, tdmrCount <= capabilities.maximumTDMRs else { return nil }
    self.tdmrCount = tdmrCount
    phase = .systemConfiguration
    completedTDMRs = 0
  }

  /// TDH.SYS.CONFIG is the first machine-configuration operation. Repeated
  /// or late configuration is not initialization progress.
  @_semantics("tarwin.context.any")
  public var systemConfigurePermitted: Bool { phase == .systemConfiguration }

  /// TDH.SYS.KEY.CONFIG becomes architecturally meaningful only after system
  /// configuration has bound the global KeyID and TDMR geometry.
  @_semantics("tarwin.context.any")
  public var keyConfigurePermitted: Bool { phase == .globalKeyConfiguration }

  /// TDH.SYS.TDMR.INIT is part of initialization only after global-key
  /// configuration has completed on every physical package.
  @_semantics("tarwin.context.any")
  public var tdmrInitializationPermitted: Bool { phase == .tdmrInitialization }

  @_semantics("tarwin.context.any")
  public var initializationComplete: Bool { phase == .initialized }

  /// Record one successful TDH.SYS.CONFIG. False means the operation was not
  /// in its architectural phase and no state changed.
  @_semantics("tarwin.context.any")
  public mutating func recordSystemConfigureSuccess() -> Bool {
    guard phase == .systemConfiguration else { return false }
    phase = .globalKeyConfiguration
    return true
  }

  /// Record completion of the serialized TDH.SYS.KEY.CONFIG sequence across
  /// every physical package. The caller supplies that all-package evidence;
  /// this value cannot enumerate packages itself.
  @_semantics("tarwin.context.any")
  public mutating func recordGlobalKeyConfigurationSuccessOnEveryPackage() -> Bool {
    guard phase == .globalKeyConfiguration else { return false }
    phase = .tdmrInitialization
    return true
  }

  /// Record completion of one distinct TDMR. False means the region sequence
  /// was not in its architectural phase or every declared TDMR had already
  /// completed; no count is saturated silently.
  @_semantics("tarwin.context.any")
  public mutating func recordTDMRInitializationComplete() -> Bool {
    guard phase == .tdmrInitialization, completedTDMRs < tdmrCount else { return false }
    completedTDMRs += 1
    if completedTDMRs == tdmrCount { phase = .initialized }
    return true
  }
}

/// Exact scalar evidence for the first TDX module startup ordering.
/// TDH.SYS.INIT is a once-per-machine operation and must complete before
/// TDH.SYS.LP.INIT initializes any logical processor for subsequent module
/// calls. The count cannot prove by itself which logical processors ran the
/// per-processor leaf: CPU enumeration, serialization and per-CPU completion
/// evidence remain composition obligations. This value records only the
/// architectural ordering and saturation of the declared machine width.
public struct X64TDXModuleStartupOrder: Equatable, Sendable {
  public let logicalProcessorCount: UInt32
  public private(set) var systemInitialized = false
  public private(set) var initializedLogicalProcessors: UInt32 = 0

  @_semantics("tarwin.context.any")
  public init?(logicalProcessorCount: UInt32) {
    guard logicalProcessorCount != 0 else { return nil }
    self.logicalProcessorCount = logicalProcessorCount
  }

  /// TDH.SYS.INIT is the first module lifecycle operation. A repeat is not
  /// startup progress even when the module reports a benign result.
  @_semantics("tarwin.context.any")
  public var systemInitializePermitted: Bool { !systemInitialized }

  /// TDH.SYS.LP.INIT has architectural meaning only after module-global
  /// initialization has completed. Before that point no logical processor is
  /// initialized for subsequent module calls. Once the composition has
  /// distinct completion evidence for every declared logical processor, a
  /// further initialization is a repeat rather than startup progress.
  @_semantics("tarwin.context.any")
  public var logicalProcessorInitializePermitted: Bool {
    systemInitialized && initializedLogicalProcessors < logicalProcessorCount
  }

  /// Whether every declared logical processor has distinct completion
  /// evidence supplied by the composition.
  @_semantics("tarwin.context.any")
  public var everyLogicalProcessorInitialized: Bool {
    initializedLogicalProcessors == logicalProcessorCount
  }

  /// Record the one successful machine-wide TDH.SYS.INIT. False means the
  /// operation was repeated and no state changed.
  @_semantics("tarwin.context.any")
  public mutating func recordSystemInitializeSuccess() -> Bool {
    guard !systemInitialized else { return false }
    systemInitialized = true
    return true
  }

  /// Record successful TDH.SYS.LP.INIT on one distinct logical processor.
  /// The caller owns the proof that the processor is distinct; false means
  /// module-global initialization has not completed or every declared logical
  /// processor already has completion evidence.
  @_semantics("tarwin.context.any")
  public mutating func recordLogicalProcessorInitializationComplete() -> Bool {
    guard systemInitialized, initializedLogicalProcessors < logicalProcessorCount
    else { return false }
    initializedLogicalProcessors += 1
    return true
  }
}

/// Input for TDH.SYS.SHUTDOWN. RCX is the module handoff version read through
/// the architectural module-handoff metadata field. The value is carried
/// exactly because handoff-version assignment belongs to the module; zero is
/// not reinterpreted as absence here.
public struct X64TDXSystemShutdownOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init(handoffVersion: X64TDXModuleHandoffVersion) {
    rcx = UInt64(handoffVersion.rawValue)
  }
}

/// Publish TDH.SYS.SHUTDOWN input as one complete six-cell register image.
/// RCX is the handoff version and all other input cells are zero.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteSystemShutdownRegisterImage(
  _ operands: X64TDXSystemShutdownOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Publish TDH.SYS.UPDATE input as one complete six-cell register image. The
/// leaf consumes no common input operands, so every cell is zero.
// Invariant: The helper's count proof bounds every write to the caller-pinned
// register image; this leaf adds no further indexed write.
@_semantics("tarwin.context.any")
public func x64TDXWriteSystemUpdateRegisterImage(
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  unsafe x64TDXClearHostSEAMCallRegisters(registers)
}

/// Publish TDH.SYS.DISABLE input as one complete six-cell register image. The
/// leaf consumes no common input operands, so every cell is zero. Disable is
/// destructive lifecycle evidence; this helper encodes operands only and does
/// not decide when the machine may enter it.
// Invariant: The helper's count proof bounds every write to the caller-pinned
// register image; this leaf adds no further indexed write.
@_semantics("tarwin.context.any")
public func x64TDXWriteSystemDisableRegisterImage(
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  unsafe x64TDXClearHostSEAMCallRegisters(registers)
}
