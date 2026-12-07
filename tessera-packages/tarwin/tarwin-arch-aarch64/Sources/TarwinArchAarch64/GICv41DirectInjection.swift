/// GICv4.1 direct-injection state that is not part of the list-register CPU
/// interface: vPE configuration-table geometry, exact residency parking
/// evidence, virtual SGIs and doorbell invalidation.
///
/// Tarwin §23.4 requires the in-kernel virtual interrupt controller to use
/// GICv4.1 direct injection where the machine proves it. The ITS command
/// encoders in `GICv3.swift` and their width validation in `GICv3ITS.swift`
/// describe translation and movement. This file owns the companion machine
/// contract: how large the redistributor's vPE table entries are, where one
/// vPE's entry lives, what a non-resident write means, how the sixteen virtual
/// SGIs are configured, triggered, cleared and sampled, and how a doorbell
/// cache is invalidated. vCPU scheduling, table allocation, cache maintenance,
/// command completion and VM interrupt policy remain hypervisor composition.
///
/// Every helper is fail-closed in the same direction as the rest of the
/// architecture package. A width, alignment or reserved-bit violation produces
/// nil rather than a silently clipped register or table offset. The arithmetic
/// is indexed and constant-time: scaling the vPE identifier space changes the
/// table capacity computation, never the cost of locating one vPE.

// MARK: - vPE configuration-table shape

/// The validated memory shape of one redistributor vPE configuration table.
///
/// GICv4.1 repurposes GICR_VPROPBASER as an ITS-BASER-like table description.
/// Entries are eight-byte units whose exact implemented size is read back from
/// hardware; the architecture permits one through eight units (8...64 bytes).
/// In flat form the pages themselves are the table. In indirect form those
/// pages are the level-one table, each of whose eight-byte entries can name a
/// zeroed level-two GIC page. This type deliberately models shape rather than
/// owning memory: pinning, zeroing, physical contiguity and cacheability are
/// composition proofs.
public struct ArmGICv41VPETableShape: Equatable, Sendable {
  /// Physical base address of the level-one or flat table.
  public let physical: UInt64
  /// Exact implemented size of one vPE entry in bytes: 8, 16, ..., 64.
  public let entrySizeBytes: UInt16
  /// Number of GIC pages in the level-one or flat allocation, one through 128.
  public let pages: UInt16
  /// Architectural GIC page granularity of the allocation.
  public let pageSize: ArmGICPageSize
  /// Whether the allocation is a level-one indirect table.
  public let indirect: Bool

  @_semantics("tarwin.context.any")
  public init?(
    physical: UInt64,
    entrySizeBytes: UInt16,
    pages: UInt16,
    pageSize: ArmGICPageSize,
    indirect: Bool
  ) {
    guard physical != 0, physical < UInt64(1) << 52,
      physical & (pageSize.bytes - 1) == 0,
      entrySizeBytes >= 8, entrySizeBytes <= 64, entrySizeBytes & 7 == 0,
      (UInt16(1)...UInt16(128)).contains(pages)
    else { return nil }
    self.physical = physical
    self.entrySizeBytes = entrySizeBytes
    self.pages = pages
    self.pageSize = pageSize
    self.indirect = indirect
  }

  /// vPE entries in one level-two or flat GIC page.
  @_semantics("tarwin.context.any")
  public var entriesPerPage: UInt64 {
    pageSize.bytes / UInt64(entrySizeBytes)
  }

  /// Eight-byte level-one entries in the complete first-level allocation.
  /// This is meaningful only for an indirect shape.
  @_semantics("tarwin.context.any")
  public var levelOneEntryCount: UInt64 {
    UInt64(pages) * pageSize.bytes / 8
  }

  /// Number of vPE identifiers whose entries this shape can contain. In an
  /// indirect table every present level-one entry names one whole level-two
  /// GIC page; absent entries are allocation state, not a change to capacity.
  @_semantics("tarwin.context.any")
  public var vpeCapacity: UInt64 {
    if indirect { return levelOneEntryCount * entriesPerPage }
    return UInt64(pages) * entriesPerPage
  }

  /// Whether every identifier representable in `identifierBits` has a table
  /// entry position. The caller still has to allocate/populate level-two
  /// pages for indirect tables before mapping those identifiers.
  @_semantics("tarwin.context.any")
  public func covers(identifierBits: UInt8) -> Bool {
    guard identifierBits <= 16 else { return false }
    return vpeCapacity >= UInt64(1) << UInt64(identifierBits)
  }
}

/// The exact table position of one vPE entry. Offsets are byte offsets from
/// the corresponding table base, never host pointers: the composition decides
/// whether the memory is cacheable, how it is pinned and when it is visible.
public enum ArmGICv41VPETableEntryLocation: Equatable, Sendable {
  /// Flat table entry at this byte offset from `shape.physical`.
  case flat(byteOffset: UInt64)
  /// Indirect entry. `levelOneByteOffset` names the eight-byte level-one
  /// entry that must contain a valid level-two page pointer, and
  /// `levelTwoByteOffset` names the vPE entry inside that level-two page.
  case indirect(levelOneIndex: UInt32, levelOneByteOffset: UInt64, levelTwoByteOffset: UInt64)
}

extension ArmGICv41VPETableShape {
  /// Locate one vPE entry in constant time. Nil means the identifier has no
  /// position in this validated shape. For an indirect shape the result does
  /// not prove that the level-one entry is populated; absence of backing is a
  /// separate allocation fact owned by the composition.
  @_semantics("tarwin.context.any")
  public func entryLocation(for vpe: UInt16) -> ArmGICv41VPETableEntryLocation? {
    let identifier = UInt64(vpe)
    guard identifier < vpeCapacity else { return nil }
    let entrySize = UInt64(entrySizeBytes)
    if !indirect {
      return .flat(byteOffset: identifier * entrySize)
    }
    let perLevelTwoPage = entriesPerPage
    let levelOneIndex = identifier / perLevelTwoPage
    let indexInLevelTwo = identifier % perLevelTwoPage
    return .indirect(
      levelOneIndex: UInt32(levelOneIndex),
      levelOneByteOffset: levelOneIndex * 8,
      levelTwoByteOffset: indexInLevelTwo * entrySize)
  }
}

/// Write-only probing request for the redistributor's supported GIC page
/// granularity. Linux-style fallback probing is not needed: write the largest
/// desired architectural encoding, read the register once, and decode the
/// implementation's exact answer. The value deliberately contains no Valid bit.
@_semantics("tarwin.context.any")
public func armGICv41VPETablePageSizeProbeWrite(_ requested: ArmGICPageSize) -> UInt64 {
  requested.rawValue << 53
}

/// The read-only vPE-table geometry discovered by the page-size probe. Entry
/// size is implementation hardware evidence, not a software preference: a
/// table publisher uses this exact decoded size rather than assuming the
/// architectural minimum eight bytes.
public struct ArmGICv41VPETableDiscovery: Equatable, Sendable {
  public let pageSize: ArmGICPageSize
  public let entrySizeBytes: UInt16
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    let pageEncoding = (rawValue >> 53) & 3
    guard pageEncoding != 3,
      let pageSize = ArmGICPageSize(rawValue: pageEncoding)
    else { return nil }
    self.pageSize = pageSize
    entrySizeBytes = UInt16((((rawValue >> 59) & 7) + 1) * 8)
    self.rawValue = rawValue
  }
}

/// Minimum architectural vPE-table layout for one implemented identifier
/// width and one probed hardware geometry. This is pure sizing evidence: it
/// chooses the flat/indirect form and first-level page count but does not
/// allocate memory. The calculation is the architecture's indexed form: a
/// flat table is one GIC page when that page covers the whole identifier
/// space; otherwise the required number of level-two pages is rounded up to
/// whole level-one entries and then to whole level-one GIC pages.
public struct ArmGICv41VPETableLayoutRequirement: Equatable, Sendable {
  public let identifierBits: UInt8
  public let entrySizeBytes: UInt16
  public let pageSize: ArmGICPageSize
  public let pages: UInt16
  public let indirect: Bool
  public let levelTwoPagesRequired: UInt64

  @_semantics("tarwin.context.any")
  public init?(identifierBits: UInt8, discovery: ArmGICv41VPETableDiscovery) {
    guard identifierBits > 0, identifierBits <= 16 else { return nil }
    self.identifierBits = identifierBits
    entrySizeBytes = discovery.entrySizeBytes
    pageSize = discovery.pageSize
    let identifiers = UInt64(1) << UInt64(identifierBits)
    let entriesPerPage = discovery.pageSize.bytes / UInt64(discovery.entrySizeBytes)
    if entriesPerPage >= identifiers {
      pages = 1
      indirect = false
      levelTwoPagesRequired = 0
      return
    }
    let levelTwoPages = (identifiers + entriesPerPage - 1) / entriesPerPage
    let levelOneEntriesPerPage = discovery.pageSize.bytes / 8
    let levelOnePages = (levelTwoPages + levelOneEntriesPerPage - 1) / levelOneEntriesPerPage
    guard levelOnePages >= 1, levelOnePages <= 128 else { return nil }
    pages = UInt16(levelOnePages)
    indirect = true
    levelTwoPagesRequired = levelTwoPages
  }

  /// Complete the layout with one pinned, zeroed physical allocation. The
  /// shape initializer still proves alignment and exact table bounds.
  @_semantics("tarwin.context.any")
  public func shape(physical: UInt64) -> ArmGICv41VPETableShape? {
    ArmGICv41VPETableShape(
      physical: physical, entrySizeBytes: entrySizeBytes, pages: pages,
      pageSize: pageSize, indirect: indirect)
  }
}

/// Exact GICR_VPROPBASER v4.1 table publication. The register has no outer
/// cacheability field: inner cacheability and shareability are the complete
/// memory-type composition. `zeroing` is the architectural Z transition used
/// when publishing newly zeroed table memory; it is deliberately not set when
/// inheriting a table another redistributor or ITS already populated.
public struct ArmGICv41VPETableBase: Equatable, Sendable {
  public let shape: ArmGICv41VPETableShape
  public let zeroing: Bool
  public let innerCacheability: ArmGICCacheability
  public let shareability: ArmGICShareability
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    shape: ArmGICv41VPETableShape,
    zeroing: Bool,
    innerCacheability: ArmGICCacheability = .readWriteAllocateWriteBack,
    shareability: ArmGICShareability = .innerShareable
  ) {
    self.shape = shape
    self.zeroing = zeroing
    self.innerCacheability = innerCacheability
    self.shareability = shareability
    let entryUnits = UInt64(shape.entrySizeBytes / 8) - 1
    rawValue = UInt64(1) << 63
      | entryUnits << 59
      | (shape.indirect ? UInt64(1) << 55 : 0)
      | shape.pageSize.rawValue << 53
      | (zeroing ? UInt64(1) << 52 : 0)
      | (shape.physical & 0x000f_ffff_ffff_f000)
      | shareability.rawValue << 10
      | innerCacheability.rawValue << 7
      | UInt64(shape.pages - 1)
  }

  /// Decode machine readback. Reserved bits make the evidence malformed rather
  /// than a differently shaped table. An invalid register is nil because it is
  /// not a vPE table publication at all; the composition must treat absence of
  /// the valid bit separately before calling this decoder.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & (UInt64(1) << 63) != 0,
      rawValue & (UInt64(1) << 62) == 0,
      rawValue & (UInt64(7) << 56) == 0
    else { return nil }
    let entryUnits = ((rawValue >> 59) & 7) + 1
    let pageEncoding = (rawValue >> 53) & 3
    guard pageEncoding != 3,
      let pageSize = ArmGICPageSize(rawValue: pageEncoding),
      let shareability = ArmGICShareability(rawValue: (rawValue >> 10) & 3),
      let innerCacheability = ArmGICCacheability(rawValue: (rawValue >> 7) & 7),
      let shape = ArmGICv41VPETableShape(
        physical: rawValue & 0x000f_ffff_ffff_f000,
        entrySizeBytes: UInt16(entryUnits * 8),
        pages: UInt16((rawValue & 0x7f) + 1),
        pageSize: pageSize,
        indirect: rawValue & (UInt64(1) << 55) != 0)
    else { return nil }
    self.shape = shape
    zeroing = rawValue & (UInt64(1) << 52) != 0
    self.innerCacheability = innerCacheability
    self.shareability = shareability
    self.rawValue = rawValue
  }
}

/// The level-one entry value that publishes one zeroed level-two GIC page.
/// Bit 63 is the architectural Valid bit inherited from ITS-BASER-like table
/// entries; the address is page aligned and carried identity-positioned in the
/// machine little-endian qword. Nil refuses an unaligned or too-wide address
/// instead of pointing hardware at another page.
@_semantics("tarwin.context.any")
public func armGICv41VPELevelOneEntry(
  levelTwoPagePhysical: UInt64,
  pageSize: ArmGICPageSize
) -> UInt64? {
  guard levelTwoPagePhysical != 0, levelTwoPagePhysical < UInt64(1) << 52,
    levelTwoPagePhysical & (pageSize.bytes - 1) == 0
  else { return nil }
  return levelTwoPagePhysical | UInt64(1) << 63
}

// MARK: - Virtual SGI commands and machine registers

/// Exact software-visible configuration of one of the sixteen GICv4.1
/// virtual SGIs. The VSGI command carries a four-bit priority in bits
/// [23:20], architecturally the high nibble of the priority byte. Low-nibble
/// bits are therefore not silently discarded here: a configuration that does
/// not represent its priority exactly is refused.
public struct ArmGICv41VirtualSGIConfiguration: Equatable, Sendable {
  /// Architectural virtual SGI number, zero through fifteen.
  public let interrupt: UInt8
  /// Exact priority byte whose low nibble is zero.
  public let priority: UInt8
  /// True for virtual Group 1, false for virtual Group 0.
  public let group1: Bool
  /// Whether delivery is enabled.
  public let enabled: Bool

  @_semantics("tarwin.context.any")
  public init?(interrupt: UInt8, priority: UInt8, group1: Bool, enabled: Bool) {
    guard interrupt < 16, priority & 0x0f == 0 else { return nil }
    self.interrupt = interrupt
    self.priority = priority
    self.group1 = group1
    self.enabled = enabled
  }
}

/// Encode the architectural VSGI command. When `clearPending` is false the
/// command updates configuration while preserving pending state; when it is
/// true the command clears pending state while preserving configuration. The
/// architecture deliberately provides no single command that performs both
/// mutations, so this encoder exposes the same boundary rather than hiding a
/// second command inside a convenience operation.
@_semantics("tarwin.context.any")
public func armGICv41VirtualSGICommand(
  vpe: UInt16,
  configuration: ArmGICv41VirtualSGIConfiguration,
  clearPending: Bool
) -> ArmITSCommand {
  var command = ArmITSCommand(word0: ArmITSCommandOpcode.virtualSGI.rawValue)
  command.word0 |= UInt64(configuration.interrupt) << 32
  command.word0 |= UInt64(configuration.priority >> 4) << 20
  if configuration.group1 { command.word0 |= 1 << 10 }
  if clearPending { command.word0 |= 1 << 9 }
  if configuration.enabled { command.word0 |= 1 << 8 }
  command.word1 |= UInt64(vpe) << 32
  return command
}

/// Encode INVDB, the broadcast invalidation of cached doorbell state for one
/// vPE. GICv4.1 requires this form after doorbell configuration changes;
/// ordinary vLPI invalidation is not a substitute because the doorbell cache
/// is per-vPE machine state.
@_semantics("tarwin.context.any")
public func armGICv41InvalidateDoorbellCommand(vpe: UInt16) -> ArmITSCommand {
  var command = ArmITSCommand(word0: ArmITSCommandOpcode.invalidateDoorbell.rawValue)
  command.word1 |= UInt64(vpe) << 32
  return command
}

/// Machine-wide evidence required specifically for direct virtual SGIs.
/// vLPI direct injection is controlled by ITS, distributor and redistributor
/// evidence. Virtual SGIs additionally require the CPU interface's GICv4.1
/// feature, exposed in Tarwin feature discovery as `.gicv4_1` and intersected
/// across every CPU that can run the vCPU. Keeping this wrapper separate
/// prevents an ITS that accepts VSGI bytes from being treated as proof that
/// the CPU interface can consume directly injected SGIs.
public struct ArmGICv41VirtualSGICapabilities: Equatable, Sendable {
  public let directInjection: ArmGICv41DirectInjectionCapabilities

  @_semantics("tarwin.context.any")
  public init?(
    directInjection: ArmGICv41DirectInjectionCapabilities,
    cpuFeatureIntersection: ArmOptionalProcessorFeatures
  ) {
    guard cpuFeatureIntersection.contains(.gicv4_1) else { return nil }
    self.directInjection = directInjection
  }

  @_semantics("tarwin.context.any")
  public func vpeIdentifierFits(_ identifier: UInt16) -> Bool {
    directInjection.vpeIdentifierFits(identifier)
  }
}

extension ArmITSCommand {
  /// VSGI validated against the machine's implemented vPE identifier width
  /// and CPU-interface GICv4.1 evidence. SGI number, priority
  /// representability, group and enable are validated by
  /// `ArmGICv41VirtualSGIConfiguration` before this machine gate.
  @_semantics("tarwin.context.any")
  public static func validatedVirtualSGI(
    vpe: UInt16,
    configuration: ArmGICv41VirtualSGIConfiguration,
    clearPending: Bool,
    capabilities: ArmGICv41VirtualSGICapabilities
  ) -> ArmITSCommand? {
    guard capabilities.vpeIdentifierFits(vpe) else { return nil }
    return armGICv41VirtualSGICommand(
      vpe: vpe, configuration: configuration, clearPending: clearPending)
  }

  /// INVDB validated against the machine's implemented vPE identifier width.
  @_semantics("tarwin.context.any")
  public static func validatedInvalidateDoorbell(
    vpe: UInt16,
    capabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.vpeIdentifierFits(vpe) else { return nil }
    return armGICv41InvalidateDoorbellCommand(vpe: vpe)
  }
}

/// GITS_SGIR write value that makes one virtual SGI pending on `vpe`. This is
/// a trigger, not a configuration write: priority, group and enable come from
/// the most recent non-clearing VSGI command.
@_semantics("tarwin.context.any")
public func armGICv41VirtualSGITriggerValue(vpe: UInt16, interrupt: UInt8) -> UInt64? {
  guard interrupt < 16 else { return nil }
  return UInt64(vpe) << 32 | UInt64(interrupt)
}

/// The value written to GICR_VSGIR before sampling GICR_VSGIPENDR. Selection
/// is deliberately separate from the sample because the following busy bit is
/// completion evidence the caller must bound with its own context-appropriate
/// deadline.
@_semantics("tarwin.context.any")
public func armGICv41VirtualSGISelectionValue(vpe: UInt16) -> UInt32 {
  UInt32(vpe)
}

/// One GICR_VSGIPENDR sample. Bits [15:0] are the sixteen architectural SGI
/// pending lanes and bit 31 is Busy. Bits [30:16] are reserved: nonzero machine
/// evidence there is malformed rather than extra pending state.
public struct ArmGICv41VirtualSGIPendingStatus: Equatable, Sendable {
  public let busy: Bool
  public let pendingMask: UInt16
  public let rawValue: UInt32

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt32) {
    guard rawValue & 0x7fff_0000 == 0 else { return nil }
    self.rawValue = rawValue
    busy = rawValue & 0x8000_0000 != 0
    pendingMask = UInt16(rawValue & 0xffff)
  }

  @_semantics("tarwin.context.any")
  public func isPending(_ interrupt: UInt8) -> Bool {
    interrupt < 16 && pendingMask & (UInt16(1) << interrupt) != 0
  }

  /// Whether this sample can be consumed as stable pending evidence. A busy
  /// sample is exact machine progress evidence but not yet the answer to the
  /// selection that preceded it.
  @_semantics("tarwin.context.any")
  public var complete: Bool { !busy }
}
