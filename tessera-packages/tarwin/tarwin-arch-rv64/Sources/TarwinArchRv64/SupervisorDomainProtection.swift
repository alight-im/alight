/// rv64 supervisor-domain memory protection tables.
///
/// Tarwin's `smmtt` discovery evidence names the supervisor-domain isolation
/// family. The current architecture splits that family into the machine-mode
/// `Smsd` control interface and the page-based memory protection table (MPT)
/// formats `Smmpt43`, `Smmpt52` and `Smmpt64`. This file owns the exact RV64
/// architectural data structure and register evidence. It deliberately does
/// not write `mmpt` or execute `MFENCE.PA`/`MINVAL.PA`: those are M-mode
/// operations owned by firmware or a root-domain security monitor. The
/// architecture package builds and validates the memory image, validates the
/// exact CSR value a composition intends to publish and rejects malformed
/// WARL readback instead of normalizing it.
///
/// The table walker follows the architectural lookup algorithm, including
/// its sixteen-permission leaf entries, large permission granules and NAPOT
/// malformed-encoding rules. Construction is sparse and fixed-storage: every
/// radix table comes from caller-pinned backing, an absent branch denies
/// access, and refining an already published compacted entry is refused
/// rather than silently widening or narrowing memory a supervisor domain may
/// already be using.
public enum RvMemoryProtectionMode: UInt64, Equatable, Sendable {
  /// No page-based memory protection. The register's root field must be zero.
  case bare = 0
  /// Three-level protection of a 43-bit supervisor physical address space.
  case smmpt43 = 1
  /// Four-level protection of a 52-bit supervisor physical address space.
  case smmpt52 = 2
  /// Five-level protection of a 64-bit supervisor physical address space.
  case smmpt64 = 3

  @_semantics("tarwin.context.any")
  public var physicalAddressBits: UInt8 {
    switch self {
    case .bare: return 0
    case .smmpt43: return 43
    case .smmpt52: return 52
    case .smmpt64: return 64
    }
  }

  @_semantics("tarwin.context.any")
  public var levels: UInt8 {
    switch self {
    case .bare: return 0
    case .smmpt43: return 3
    case .smmpt52: return 4
    case .smmpt64: return 5
    }
  }

  /// Width of the top-level index. Only Smmpt64 widens it to twelve bits;
  /// every lower index is nine bits in every active mode.
  @_semantics("tarwin.context.any")
  public var topIndexBits: UInt8 {
    self == .smmpt64 ? 12 : 9
  }

  /// Number of contiguous 4 KiB frames occupied by the root table.
  @_semantics("tarwin.context.any")
  public var rootFrames: UInt64 {
    self == .smmpt64 ? 8 : 1
  }

  /// Architectural root alignment. Smmpt64's 32 KiB root is eight frames;
  /// all other active RV64 modes have a one-frame root.
  @_semantics("tarwin.context.any")
  public var rootAlignment: UInt64 {
    self == .smmpt64 ? 32768 : 4096
  }

  /// Whether a supervisor physical address is inside the mode's architectural
  /// address space. Bits above the mode width are never ignored.
  @_semantics("tarwin.context.any")
  public func admits(physical: UInt64) -> Bool {
    switch self {
    case .bare: return false
    case .smmpt64: return true
    case .smmpt43, .smmpt52:
      return physical >> physicalAddressBits == 0
    }
  }
}

/// Extract the radix index of `physical` at `level` in an active mode.
/// Level zero is the lowest table level. The low sixteen physical bits are
/// the architecture's range offset: twelve bits of 4 KiB page offset plus
/// four bits selecting one of sixteen ordinary pages in a level-zero leaf.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionIndex(
  physical: UInt64,
  level: UInt8,
  mode: RvMemoryProtectionMode
) -> UInt64? {
  guard mode != .bare, level < mode.levels, mode.admits(physical: physical)
  else { return nil }
  let shift = UInt64(16) + UInt64(level) * 9
  let width = level == mode.levels - 1 ? mode.topIndexBits : 9
  return (physical >> shift) & ((UInt64(1) << width) - 1)
}

/// Permission granularity controlled by one tuple in a leaf at `level`.
/// At level zero this is one 4 KiB page. Each higher level multiplies the
/// granule by the 512 entries of the skipped lower level, producing the
/// architectural 2 MiB, 1 GiB, 512 GiB and 256 TiB granules.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionGranuleBytes(
  level: UInt8,
  mode: RvMemoryProtectionMode
) -> UInt64? {
  guard mode != .bare, level < mode.levels else { return nil }
  return UInt64(1) << (12 + UInt64(level) * 9)
}

/// Select one of a leaf's sixteen permission tuples. At level zero the
/// selector is the four high bits of the architectural range offset. At a
/// higher leaf it is the four high bits of the next lower radix index, as the
/// lookup algorithm specifies; the lower five bits remain inside the larger
/// permission granule.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionPermissionIndex(
  physical: UInt64,
  level: UInt8,
  mode: RvMemoryProtectionMode
) -> UInt8? {
  guard mode != .bare, level < mode.levels, mode.admits(physical: physical)
  else { return nil }
  if level == 0 {
    return UInt8((physical >> 12) & 0xf)
  }
  let lowerShift = UInt64(16) + UInt64(level - 1) * 9
  let lowerIndex = (physical >> lowerShift) & 0x1ff
  return UInt8(lowerIndex >> 5)
}

/// One architectural X/W/R permission tuple. Bit zero is read, bit one is
/// write and bit two is execute, matching the tuple's R/W/X numeric value.
/// Write-without-read values two and six are reserved and cannot be
/// constructed through this type.
public struct RvMemoryProtectionPermissions: Equatable, Sendable {
  public let rawValue: UInt8

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt8) {
    guard rawValue < 8, rawValue != 2, rawValue != 6 else { return nil }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public init?(read: Bool, write: Bool, execute: Bool) {
    guard !write || read else { return nil }
    self.init(rawValue: (read ? 1 : 0) | (write ? 2 : 0) | (execute ? 4 : 0))
  }

  @_semantics("tarwin.context.any")
  private init(validatedRawValue: UInt8) {
    rawValue = validatedRawValue
  }

  @_semantics("tarwin.context.any")
  public static var noAccess: Self { Self(validatedRawValue: 0) }
  @_semantics("tarwin.context.any")
  public static var readOnly: Self { Self(validatedRawValue: 1) }
  @_semantics("tarwin.context.any")
  public static var readWrite: Self { Self(validatedRawValue: 3) }
  @_semantics("tarwin.context.any")
  public static var executeOnly: Self { Self(validatedRawValue: 4) }
  @_semantics("tarwin.context.any")
  public static var readExecute: Self { Self(validatedRawValue: 5) }
  @_semantics("tarwin.context.any")
  public static var readWriteExecute: Self { Self(validatedRawValue: 7) }

  @_semantics("tarwin.context.any")
  public var read: Bool { rawValue & 1 != 0 }
  @_semantics("tarwin.context.any")
  public var write: Bool { rawValue & 2 != 0 }
  @_semantics("tarwin.context.any")
  public var execute: Bool { rawValue & 4 != 0 }

  @_semantics("tarwin.context.any")
  public func allows(_ access: RvMemoryProtectionAccess) -> Bool {
    switch access {
    case .read: return read
    case .write: return write
    case .execute: return execute
    }
  }
}

/// The memory-access kind checked by an MPT lookup. Shadow-stack accesses use
/// the write kind in the architecture; MXR and HLVX do not override MPT
/// permissions.
public enum RvMemoryProtectionAccess: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case execute = 2
}

/// The sixteen three-bit permission tuples of one non-NAPOT leaf MPTE.
/// `rawValue` bit positions are compacted architectural tuple values with
/// tuple zero in bits 2:0; they are not the MPTE bit positions.
public struct RvMemoryProtectionLeafPermissions: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue < UInt64(1) << 48 else { return nil }
    for index in UInt64(0)..<16 {
      let tuple = UInt8((rawValue >> (index * 3)) & 7)
      if tuple == 2 || tuple == 6 { return nil }
    }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  private init(validatedRawValue: UInt64) {
    rawValue = validatedRawValue
  }

  /// Every permission granule denied. This is the safe initial contents of a
  /// newly materialized sparse leaf.
  @_semantics("tarwin.context.any")
  public static var denyAll: Self { Self(validatedRawValue: 0) }

  @_semantics("tarwin.context.any")
  public func permission(at index: UInt8) -> RvMemoryProtectionPermissions? {
    guard index < 16 else { return nil }
    return RvMemoryProtectionPermissions(
      rawValue: UInt8((rawValue >> (UInt64(index) * 3)) & 7))
  }

  /// Return a copy with exactly one tuple replaced. No other permission in
  /// the leaf changes, which is essential when a sparse table is refined one
  /// physical granule at a time.
  @_semantics("tarwin.context.any")
  public func replacing(
    _ index: UInt8,
    with permission: RvMemoryProtectionPermissions
  ) -> Self? {
    guard index < 16 else { return nil }
    let shift = UInt64(index) * 3
    let cleared = rawValue & ~(UInt64(7) << shift)
    return Self(validatedRawValue: cleared | (UInt64(permission.rawValue) << shift))
  }
}

/// Decoded architectural form of one MPTE. Software may use the don't-care
/// bits of an invalid entry freely, but the walker treats the entry as an
/// access fault; `.invalid` therefore preserves no payload. `.malformed` is
/// valid-bit-set evidence that violates a reserved bit or encoding rule.
public enum RvMemoryProtectionEntry: Equatable, Sendable {
  case invalid
  case nonleaf(physicalPageNumber: UInt64)
  case leaf(RvMemoryProtectionLeafPermissions)
  case napotLeaf(RvMemoryProtectionPermissions, group: UInt8)
  case malformed
}

/// Decode one RV64 MPTE without interpreting table ownership. The RV64
/// formats reserve G values other than four in a NAPOT leaf, and every
/// write-without-read tuple is malformed even if a lookup would select a
/// different tuple.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionEntryDecode(_ word: UInt64) -> RvMemoryProtectionEntry {
  if word & 1 == 0 { return .invalid }
  let leaf = word & 2 != 0
  let napot = word & 4 != 0
  if !leaf {
    guard !napot, word & 0x3f8 == 0, word >> 54 == 0 else { return .malformed }
    return .nonleaf(physicalPageNumber: (word >> 10) & ((UInt64(1) << 44) - 1))
  }
  guard word & 0x78 == 0 else { return .malformed }
  if napot {
    guard word & (UInt64(1) << 11) == 0, word >> 16 == 0 else { return .malformed }
    let group = UInt8((word >> 12) & 0xf)
    guard group == 4,
      let permission = RvMemoryProtectionPermissions(rawValue: UInt8((word >> 8) & 7))
    else { return .malformed }
    return .napotLeaf(permission, group: group)
  }
  guard word >> 56 == 0,
    let permissions = RvMemoryProtectionLeafPermissions(
      rawValue: (word >> 8) & ((UInt64(1) << 48) - 1))
  else { return .malformed }
  return .leaf(permissions)
}

/// Encode a non-leaf MPTE pointing at one 4 KiB-aligned child table. The
/// child physical page number must fit the architectural 44-bit field.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionNonleafEntry(childPhysical: UInt64) -> UInt64? {
  guard childPhysical & 4095 == 0, childPhysical >> 56 == 0 else { return nil }
  return ((childPhysical >> 12) << 10) | 1
}

/// Encode a valid non-NAPOT leaf MPTE from all sixteen validated tuples.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionLeafEntry(
  _ permissions: RvMemoryProtectionLeafPermissions
) -> UInt64 {
  1 | 2 | (permissions.rawValue << 8)
}

/// Encode a valid RV64 NAPOT leaf. The architecture currently assigns only
/// G=4 for RV64 Smmpt modes; other group values are reserved malformed state.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionNapotLeafEntry(
  _ permissions: RvMemoryProtectionPermissions,
  group: UInt8 = 4
) -> UInt64? {
  guard group == 4 else { return nil }
  return 1 | 2 | 4 | (UInt64(permissions.rawValue) << 8) | (UInt64(group) << 12)
}

/// Machine-wide evidence needed before Tarwin may use supervisor-domain
/// memory protection. Presence of the legacy discovery bit is necessary but
/// not sufficient: the implementation's physical-address width, implemented
/// SDID width and exact mode set are independent machine facts. The optional
/// feature must already have been intersected across every online hart.
public struct RvMemoryProtectionCapabilities: Equatable, Sendable {
  public let physicalAddressBits: UInt8
  public let supervisorDomainIDBits: UInt8
  public let supportsSmmpt43: Bool
  public let supportsSmmpt52: Bool
  public let supportsSmmpt64: Bool

  @_semantics("tarwin.context.any")
  public init?(
    commonFeatures: RvOptionalProcessorFeatures,
    physicalAddressBits: UInt8,
    supervisorDomainIDBits: UInt8,
    supportsSmmpt43: Bool,
    supportsSmmpt52: Bool,
    supportsSmmpt64: Bool
  ) {
    guard commonFeatures.contains(.smmtt),
      (1...64).contains(physicalAddressBits), supervisorDomainIDBits <= 6,
      supportsSmmpt43 || supportsSmmpt52 || supportsSmmpt64
    else { return nil }
    self.physicalAddressBits = physicalAddressBits
    self.supervisorDomainIDBits = supervisorDomainIDBits
    self.supportsSmmpt43 = supportsSmmpt43
    self.supportsSmmpt52 = supportsSmmpt52
    self.supportsSmmpt64 = supportsSmmpt64
  }

  @_semantics("tarwin.context.any")
  public func supports(_ mode: RvMemoryProtectionMode) -> Bool {
    switch mode {
    case .bare: return true
    case .smmpt43: return supportsSmmpt43
    case .smmpt52: return supportsSmmpt52
    case .smmpt64: return supportsSmmpt64
    }
  }

  @_semantics("tarwin.context.any")
  public func admitsPhysicalExtent(start: UInt64, bytes: UInt64) -> Bool {
    guard bytes != 0 else { return false }
    if physicalAddressBits == 64 { return start <= UInt64.max - (bytes - 1) }
    let limit = UInt64(1) << physicalAddressBits
    return start < limit && bytes - 1 <= limit - 1 - start
  }
}

/// Validated architectural `mmpt` register image. The layout is PPN in bits
/// 43:0, zero-reserved bits 51:44, SDID in bits 57:52, zero-reserved bits
/// 59:58 and MODE in bits 63:60. Bare has no table root; active modes require
/// an aligned root inside implemented physical memory. Publication is
/// exact: WARL hardware that drops a required mode, root or SDID bit is not
/// silently admitted.
public struct RvMemoryProtectionRegister: Equatable, Sendable {
  public let mode: RvMemoryProtectionMode
  public let supervisorDomainID: UInt8
  public let physicalRoot: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    mode: RvMemoryProtectionMode,
    supervisorDomainID: UInt8,
    physicalRoot: UInt64,
    capabilities: RvMemoryProtectionCapabilities
  ) {
    guard capabilities.supports(mode),
      supervisorDomainID < (UInt8(1) << capabilities.supervisorDomainIDBits)
    else { return nil }
    if mode == .bare {
      guard physicalRoot == 0 else { return nil }
    } else {
      guard physicalRoot & (mode.rootAlignment - 1) == 0,
        physicalRoot >> 56 == 0,
        capabilities.admitsPhysicalExtent(
          start: physicalRoot, bytes: mode.rootFrames * 4096)
      else { return nil }
    }
    self.mode = mode
    self.supervisorDomainID = supervisorDomainID
    self.physicalRoot = physicalRoot
  }

  @_semantics("tarwin.context.any")
  public var word: UInt64 {
    (mode.rawValue << 60) | (UInt64(supervisorDomainID) << 52) | (physicalRoot >> 12)
  }

  /// Decode exact architectural evidence. Reserved bits, custom modes and
  /// unsupported modes fail closed rather than being WARL-normalized.
  @_semantics("tarwin.context.any")
  public init?(word: UInt64, capabilities: RvMemoryProtectionCapabilities) {
    guard (word >> 44) & 0xff == 0, (word >> 58) & 3 == 0,
      let mode = RvMemoryProtectionMode(rawValue: word >> 60)
    else { return nil }
    let root = (word & ((UInt64(1) << 44) - 1)) << 12
    self.init(
      mode: mode,
      supervisorDomainID: UInt8((word >> 52) & 0x3f),
      physicalRoot: root,
      capabilities: capabilities)
  }
}

/// Whether machine-mode readback proves exact publication of an intended
/// `mmpt` image. This comparison is deliberately not a subset test: dropped
/// SDID, mode or root bits are evidence of an implementation that cannot run
/// the requested domain.
@_semantics("tarwin.context.any")
public func rvMemoryProtectionPublicationAccepted(
  intended: RvMemoryProtectionRegister,
  readback: UInt64,
  capabilities: RvMemoryProtectionCapabilities
) -> Bool {
  RvMemoryProtectionRegister(word: readback, capabilities: capabilities) == intended
}

/// Scope of an architectural `MFENCE.PA` or `MINVAL.PA` operation. In the
/// instruction encodings x0 in an operand means "all", so a caller cannot
/// actually scope an operation to physical address zero or supervisor-domain
/// zero; nonnil zero operands are therefore malformed rather than silently
/// widened. The instruction itself is M-mode and remains composition-owned.
public struct RvMemoryProtectionFenceScope: Equatable, Sendable {
  public let physicalAddress: UInt64?
  public let supervisorDomainID: UInt8?

  @_semantics("tarwin.context.any")
  public init?(
    physicalAddress: UInt64?,
    supervisorDomainID: UInt8?,
    capabilities: RvMemoryProtectionCapabilities
  ) {
    if let physicalAddress {
      guard physicalAddress != 0,
        capabilities.admitsPhysicalExtent(start: physicalAddress, bytes: 1)
      else { return nil }
    }
    if let supervisorDomainID {
      guard supervisorDomainID != 0,
        supervisorDomainID < (UInt8(1) << capabilities.supervisorDomainIDBits)
      else { return nil }
    }
    self.physicalAddress = physicalAddress
    self.supervisorDomainID = supervisorDomainID
  }

  @_semantics("tarwin.context.any")
  public var global: Bool { physicalAddress == nil && supervisorDomainID == nil }
}

/// Why a lookup did not produce usable permission evidence. Architecture
/// reports these as access faults of the original access kind; Tarwin keeps
/// the classes distinct in software evidence so malformed tables are never
/// mistaken for an ordinary denial.
public enum RvMemoryProtectionLookupFault: UInt8, Equatable, Sendable {
  case addressOutsidePhysicalSpace = 0
  case invalidEntry = 1
  case malformedEntry = 2
  case corruptTable = 3
}

/// Result of an exact architectural lookup. `.allowed` carries the complete
/// permission tuple, not just the requested bit, so callers cannot lose the
/// distinction between read-only, execute-only and combined permissions.
public enum RvMemoryProtectionLookup: Equatable, Sendable {
  case allowed(RvMemoryProtectionPermissions)
  case permissionDenied(RvMemoryProtectionPermissions)
  case fault(RvMemoryProtectionLookupFault)
}

@safe
private struct RvMemoryProtectionPrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let mode: RvMemoryProtectionMode
  private(set) var usedFrames: UInt64

  // Invariant: The initializer proved whole-frame backing, the mode's root
  // frame count and a non-overflowing physical backing extent. Every nonzero
  // frame index below `usedFrames` that is outside the root extent names one
  // allocated non-root table.
  @_semantics("tarwin.context.any")
  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64, mode: RvMemoryProtectionMode) {
    guard mode != .bare, let base = backing.baseAddress,
      UInt(bitPattern: base) & 7 == 0,
      backing.count >= Int(mode.rootFrames) * 4096, backing.count & 4095 == 0,
      physical & (mode.rootAlignment - 1) == 0,
      physical >> 56 == 0,
      UInt64(backing.count) - 1 <= (UInt64(1) << 56) - 1 - physical
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.mode = mode
    usedFrames = mode.rootFrames
  }

  @_semantics("tarwin.context.any")
  private var frameCount: UInt64 { UInt64(unsafe words.count / 512) }

  // Invariant: `table` is zero or an allocated frame index, and `index` is
  // bounded by the architectural index width. Multiplication therefore stays
  // inside the backing word count checked by the caller.
  @_semantics("tarwin.context.any")
  private func cell(table: UInt64, index: UInt64) -> Int {
    Int(table) * 512 + Int(index)
  }

  @_semantics("tarwin.context.any")
  private func entry(table: UInt64, physical: UInt64, level: UInt8) -> UInt64 {
    guard let index = rvMemoryProtectionIndex(physical: physical, level: level, mode: mode)
    else { return 0 }
    return unsafe words[cell(table: table, index: index)]
  }

  // Invariant: A child link must point to a nonzero allocated non-root frame
  // of this backing. Root frames and never-allocated frames are corruption,
  // not sparse permission evidence.
  @_semantics("tarwin.context.any")
  private func childTable(of word: UInt64) -> UInt64? {
    guard case .nonleaf(let physicalPageNumber) = rvMemoryProtectionEntryDecode(word)
    else { return nil }
    let physical = physicalPageNumber << 12
    guard physical > physicalRoot, physical & 4095 == 0,
      physical < physicalRoot + usedFrames * 4096
    else { return nil }
    let frame = (physical - physicalRoot) >> 12
    guard frame >= mode.rootFrames, frame < usedFrames else { return nil }
    return frame
  }

  /// Count missing parent tables needed for one publication without writing.
  /// nil means malformed input, occupied-by-coarser-state or corrupt evidence.
  /// When the target entry is already a non-NAPOT leaf, zero means mutation
  /// is possible without new tables.
  @_semantics("tarwin.context.any")
  private func missingTablesForPublication(
    physical: UInt64,
    targetLevel: UInt8
  ) -> UInt64? {
    var table: UInt64 = 0
    var level = mode.levels - 1
    while level > targetLevel {
      let word = entry(table: table, physical: physical, level: level)
      if word == 0 { return UInt64(level - targetLevel) }
      guard let child = childTable(of: word), child > table else { return nil }
      table = child
      level -= 1
    }
    let target = entry(table: table, physical: physical, level: targetLevel)
    if target == 0 { return 0 }
    guard case .leaf = rvMemoryProtectionEntryDecode(target) else { return nil }
    return 0
  }

  // Invariant: `missingTablesForPublication` has already proven the path and
  // capacity. This function still validates during mutation and allocates at
  // most the preflighted number of tables.
  @_semantics("tarwin.context.any")
  private mutating func ensureTargetEntry(
    physical: UInt64,
    targetLevel: UInt8
  ) -> (table: UInt64, index: UInt64, existing: UInt64)? {
    var table: UInt64 = 0
    var level = mode.levels - 1
    while level > targetLevel {
      guard let index = rvMemoryProtectionIndex(physical: physical, level: level, mode: mode)
      else { return nil }
      let position = cell(table: table, index: index)
      let word = unsafe words[position]
      if word == 0 {
        guard usedFrames < frameCount else { return nil }
        let child = usedFrames
        usedFrames += 1
        let childPhysical = physicalRoot + child * 4096
        guard let link = rvMemoryProtectionNonleafEntry(childPhysical: childPhysical)
        else { return nil }
        unsafe words[position] = link
        table = child
      } else {
        guard let child = childTable(of: word), child > table else { return nil }
        table = child
      }
      level -= 1
    }
    guard let index = rvMemoryProtectionIndex(physical: physical, level: targetLevel, mode: mode)
    else { return nil }
    let position = cell(table: table, index: index)
    return (table, index, unsafe words[position])
  }

  @_semantics("tarwin.context.any")
  mutating func publish(
    physical: UInt64,
    level: UInt8,
    permissions: RvMemoryProtectionPermissions
  ) -> Bool {
    guard level < mode.levels, mode.admits(physical: physical),
      let granule = rvMemoryProtectionGranuleBytes(level: level, mode: mode),
      physical & (granule - 1) == 0,
      let missing = missingTablesForPublication(physical: physical, targetLevel: level),
      missing <= frameCount - usedFrames,
      let target = ensureTargetEntry(physical: physical, targetLevel: level),
      let permissionIndex = rvMemoryProtectionPermissionIndex(
        physical: physical, level: level, mode: mode)
    else { return false }

    let leafPermissions: RvMemoryProtectionLeafPermissions
    if target.existing == 0 {
      leafPermissions = .denyAll
    } else {
      guard case .leaf(let existing) = rvMemoryProtectionEntryDecode(target.existing)
      else { return false }
      leafPermissions = existing
    }
    guard let updated = leafPermissions.replacing(permissionIndex, with: permissions)
    else { return false }
    let position = cell(table: target.table, index: target.index)
    unsafe words[position] = rvMemoryProtectionLeafEntry(updated)
    return true
  }

  @_semantics("tarwin.context.any")
  func lookup(
    physical: UInt64,
    access: RvMemoryProtectionAccess
  ) -> RvMemoryProtectionLookup {
    guard mode.admits(physical: physical) else {
      return .fault(.addressOutsidePhysicalSpace)
    }
    var table: UInt64 = 0
    var level = mode.levels - 1
    while true {
      let word = entry(table: table, physical: physical, level: level)
      switch rvMemoryProtectionEntryDecode(word) {
      case .invalid:
        return .fault(.invalidEntry)
      case .malformed:
        return .fault(.malformedEntry)
      case .nonleaf:
        guard level > 0, let child = childTable(of: word), child > table else {
          return .fault(.corruptTable)
        }
        table = child
        level -= 1
      case .leaf(let permissions):
        guard let permissionIndex = rvMemoryProtectionPermissionIndex(
          physical: physical, level: level, mode: mode),
          let permission = permissions.permission(at: permissionIndex)
        else { return .fault(.malformedEntry) }
        return permission.allows(access) ? .allowed(permission) : .permissionDenied(permission)
      case .napotLeaf(let permission, _):
        return permission.allows(access) ? .allowed(permission) : .permissionDenied(permission)
      }
    }
  }
}

/// A sparse, caller-owned memory protection table for one supervisor domain.
/// Entries are native little-endian words, matching Tarwin rv64's admitted
/// machine shape; big-endian M-mode data memory is outside the port rather
/// than a hidden byte-swapping mode. The object is move-only because its
/// backing must remain uniquely owned and pinned while machine mode uses the
/// root. Publishing a permission is exact fixed-memory work: it allocates no
/// heap storage, denies every sibling by
/// default when a leaf is materialized, refuses partial mutation of NAPOT or
/// coarser existing state and never removes a table once published. Machine
/// composition owes the M-mode `mmpt` write and the architectural fence or
/// invalidation ordering before reused SDIDs or changed entries may be
/// observed as the new state.
public struct RvMemoryProtectionTable: ~Copyable {
  private var root: RvMemoryProtectionPrivateRoot

  @_semantics("tarwin.context.any")
  public var mode: RvMemoryProtectionMode { root.mode }
  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedFrames: UInt64 { root.usedFrames }

  /// Construct in pinned caller-owned memory. `physical` is the machine
  /// physical base of `backing`, not a host pointer translation guess, and
  /// the buffer's bytes must occupy contiguous machine physical frames in
  /// buffer order. The backing is zeroed once at construction before any
  /// root may be published.
  @_semantics("tarwin.context.any")
  public init?(
    backing: UnsafeMutableRawBufferPointer,
    physical: UInt64,
    mode: RvMemoryProtectionMode
  ) {
    guard let root = unsafe RvMemoryProtectionPrivateRoot(
      backing: backing, physical: physical, mode: mode)
    else { return nil }
    self.root = root
  }

  /// Publish the permissions of exactly one architectural granule. Publication
  /// is not internally synchronized; the owning composition serializes table
  /// mutation and the following machine-mode fence. `physical` must be
  /// aligned to the granule selected by `level`: 4 KiB at level zero,
  /// then 2 MiB, 1 GiB, 512 GiB and 256 TiB at successively higher levels.
  /// Passing `.noAccess` is the exact withdrawal operation; sparse table
  /// memory remains allocated because removing interior radix state would
  /// require a separate global proof that no walker cache still uses it.
  @_semantics("tarwin.context.any")
  public mutating func publish(
    physical: UInt64,
    level: UInt8,
    permissions: RvMemoryProtectionPermissions
  ) -> Bool {
    root.publish(physical: physical, level: level, permissions: permissions)
  }

  /// Perform the architectural lookup against this table image. This is
  /// parity evidence and composition inspection, not permission to bypass
  /// the hardware MPT walker or its invalidation protocol.
  @_semantics("tarwin.context.any")
  public func lookup(
    physical: UInt64,
    access: RvMemoryProtectionAccess
  ) -> RvMemoryProtectionLookup {
    root.lookup(physical: physical, access: access)
  }
}
