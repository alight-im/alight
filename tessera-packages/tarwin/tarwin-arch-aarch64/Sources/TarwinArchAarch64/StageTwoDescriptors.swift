import KCore

/// Memory types Tarwin exposes through direct stage-two descriptors.
///
/// These are the architectural MemAttr encodings used when HCR_EL2.FWB is
/// not merging stage-one cacheability into the leaf. There is no write-
/// combining type on aarch64: as at stage one, write-combining and uncached
/// object policies use the weakest normal-memory type rather than acquiring
/// device-memory ordering. Device memory is Device-nGnRE, matching the
/// device-memory contract of Tarwin §19.3.
public enum ArmStage2MemoryType: UInt8, Equatable, Sendable {
  /// Normal inner/outer write-back write-allocate memory.
  case normalWriteBack = 0xf
  /// Normal inner/outer non-cacheable memory.
  case normalNonCacheable = 0x5
  /// Device-nGnRE memory.
  case deviceNGnRE = 0x1

  /// The stage-two type that exactly implements one object cache policy.
  /// Write-combining has no distinct architectural stage-two type, so it is
  /// deliberately the same non-cacheable normal type as uncached memory.
  @_semantics("tarwin.context.any")
  public init(_ policy: MemoryCachePolicy) {
    switch policy {
    case .writeBack: self = .normalWriteBack
    case .writeCombining, .uncached: self = .normalNonCacheable
    case .device: self = .deviceNGnRE
    }
  }
}

/// The access shapes Tarwin permits through one stage-two leaf. Guest memory
/// never has write and execute permission together: the guest may use its
/// own stage-one permissions inside memory the host maps read-write or
/// read-execute, but Tarwin does not publish a host stage-two W^X violation.
/// Write-only exists because direct HAP can enforce it and Tarwin's device
/// model/doorbell boundary needs that architectural evidence even though the
/// ordinary memory-object map surface does not expose it.
public enum ArmStage2Access: UInt8, Equatable, Sendable {
  /// Guest data reads are permitted.
  case readOnly = 0
  /// Guest data reads and writes are permitted.
  case readWrite = 1
  /// Guest data reads and instruction fetches are permitted.
  case readExecute = 2
  /// Guest data writes are permitted while loads and fetches fault.
  case writeOnly = 3

  /// Whether this direct access shape admits `operation`. Tarwin never
  /// publishes split user/privileged execution in a direct descriptor, so
  /// `.readExecute` admits all three instruction-fetch query forms.
  @_semantics("tarwin.context.any")
  public func permits(_ operation: ArmStage2AccessOperation) -> Bool {
    switch operation {
    case .read: return self != .writeOnly
    case .write: return self == .readWrite || self == .writeOnly
    case .instructionFetch, .userInstructionFetch, .privilegedInstructionFetch:
      return self == .readExecute
    }
  }

  /// The same shape as an exact permission set. Direct Tarwin execution is
  /// deliberately unified across guest EL0 and EL1.
  @_semantics("tarwin.context.any")
  public var permissionSet: ArmStage2PermissionSet {
    ArmStage2PermissionSet(
      read: self != .writeOnly,
      write: self == .readWrite || self == .writeOnly,
      userExecute: self == .readExecute,
      privilegedExecute: self == .readExecute)
  }
}

/// Dirty state of a writable direct-permission stage-two leaf. The Armv8.1
/// DBM encoding is descriptor bit 51 plus the write half of HAP: an
/// untracked writable leaf has write permission with DBM clear; a tracked
/// clean leaf has DBM set and HAP write clear, so its first write faults or
/// is atomically completed by hardware; a tracked dirty leaf has both bits
/// set. DBM is therefore not a stand-alone boolean: a read-only leaf with
/// DBM clear is not a writable-clean mapping, and sealing a leaf read-only
/// must clear DBM as well as write permission.
public enum ArmStage2DirtyState: UInt8, Equatable, Sendable {
  /// Ordinary write permission with no dirty-state tracking.
  case notTracked = 0
  /// Tracked writable memory whose first write remains to be observed.
  case clean = 1
  /// Tracked writable memory after a write has been observed.
  case dirty = 2
}

/// One stage-two memory access whose permission is being checked.
public enum ArmStage2AccessOperation: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  /// Unified legacy fetch query: permission must exist at both lower levels.
  case instructionFetch = 2
  /// Guest EL0 instruction fetch.
  case userInstructionFetch = 3
  /// Guest EL1 instruction fetch.
  case privilegedInstructionFetch = 4
}

/// Which permission encoding one canonical stage-two leaf uses. Direct leaves
/// carry HAP/DBM/XN. Indirect leaves carry the scattered PIIndex and a POIndex;
/// the index values are preserved exactly even when VTCR currently disables
/// overlay interpretation.
public enum ArmStage2LeafPermissionEncoding: Equatable, Sendable {
  case direct
  case indirect(baseIndex: UInt8, overlayIndex: UInt8)
}

/// Byte span covered by a stage-two leaf at architecturally numbered `level`
/// in Tarwin's 16 KiB granule. Level three is one page, level two a 32 MiB
/// block span and level one a 64 GiB block span. The value is walk geometry;
/// whether a block encoding exists at the level is decided separately by
/// `armStage2SupportsBlock`.
@_semantics("tarwin.context.any")
public func armStage2LevelBytes(_ level: UInt8) -> UInt64? {
  switch level {
  case 3: return 1 << 14
  case 2: return 1 << 25
  case 1: return 1 << 36
  default: return nil
  }
}

/// Bytes in the 128-page contiguous level-three group of Tarwin §13.2.
/// Every hinted descriptor in the group preserves the same low 21 address
/// bits between IPA and output memory; group composition must additionally
/// publish all 128 table entries as one architectural unit.
public let armStage2ContiguousGroupBytes: UInt64 = 2 * 1024 * 1024

/// Whether `format` has an architectural block descriptor at `level`. The
/// 16 KiB granule has its 32 MiB level-two block in both formats. Its 64
/// GiB level-one block exists only in the FEAT_LPA2 descriptor format; in
/// the base format that encoding is reserved and must never be published.
@_semantics("tarwin.context.any")
public func armStage2SupportsBlock(level: UInt8, format: ArmStage2DescriptorFormat) -> Bool {
  level == 2 || (level == 1 && format == .bits52)
}

@_semantics("tarwin.context.any")
private func armStage2OutputAddressBits(_ pa: UInt64, format: ArmStage2DescriptorFormat) -> UInt64 {
  switch format {
  case .bits48:
    return pa
  case .bits52:
    // OA[49:0] remains in place. OA[51:50] occupies descriptor bits [9:8],
    // which are free because an LPA2 leaf has no shareability field.
    return pa & ((UInt64(1) << 50) - 1) | ((pa >> 50) << 8)
  }
}

/// Decode the output-address field of a valid stage-two descriptor to the
/// 16 KiB frame. This helper is meaningful only after the descriptor type
/// has been accepted; invalid descriptors do not have a trustworthy output
/// address.
@_semantics("tarwin.context.any")
public func armStage2OutputAddress(
  of descriptor: UInt64, format: ArmStage2DescriptorFormat
) -> UInt64 {
  switch format {
  case .bits48:
    return descriptor & ((UInt64(1) << 48) - 1) & ~UInt64(0x3fff)
  case .bits52:
    return (descriptor & ((UInt64(1) << 50) - 1) & ~UInt64(0x3fff))
      | ((descriptor >> 8) & 3) << 50
  }
}

/// Construct a stage-two table descriptor at `level` naming one next-level
/// 16 KiB table frame. Tarwin's stage-two regime starts only at level two
/// or one, so table descriptors exist at levels two and one and never at
/// the final level. The complete table frame must end below the selected
/// output width. Zero is refusal; physical frame zero is a legitimate table
/// frame because the returned descriptor carries nonzero type bits.
@_semantics("tarwin.context.any")
public func armStage2TableDescriptor(
  physicalTable: UInt64, level: UInt8, format: ArmStage2DescriptorFormat
) -> UInt64? {
  guard level == 1 || level == 2,
    physicalTable & 0x3fff == 0,
    physicalTable <= format.physicalLimit &- 0x4000
  else { return nil }
  return armStage2OutputAddressBits(physicalTable, format: format) | 3
}

/// Decode a canonical Tarwin stage-two table descriptor. This is a strict
/// round-trip validation, not a permissive bit scan: shareability-shaped or
/// high-output-bit corruption in the wrong format, wrong alignment, wrong
/// level and foreign attribute bits are all malformed evidence.
@_semantics("tarwin.context.any")
public func armStage2TableAddress(
  of descriptor: UInt64, level: UInt8, format: ArmStage2DescriptorFormat
) -> UInt64? {
  guard level == 1 || level == 2, descriptor & 3 == 3 else { return nil }
  let address = armStage2OutputAddress(of: descriptor, format: format)
  guard armStage2TableDescriptor(physicalTable: address, level: level, format: format) == descriptor
  else { return nil }
  return address
}

/// Construct one canonical Tarwin stage-two leaf. Level three is a page;
/// levels two and one are the architectural block forms where the format
/// has them. `contiguous` is admitted only for the level-three 128-page
/// contiguous group of Tarwin §13.2. `accessed` is the access flag that a
/// software aging epoch may clear or hardware access update may later set;
/// it is not conflated with permission. Device and non-cacheable normal
/// memory are never executable in this boundary.
///
/// In the 48-bit format the leaf is inner-shareable through descriptor bits
/// [9:8], preserving parity with the stage-two tables already executing in
/// the hypervisor probes. In the 52-bit format those bits are output address
/// bits [51:50] instead; shareability belongs to the LPA2 translation-control
/// regime rather than the leaf.
@_semantics("tarwin.context.any")
public func armStage2LeafDescriptor(
  physicalAddress: UInt64,
  level: UInt8,
  access: ArmStage2Access,
  memoryType: ArmStage2MemoryType,
  format: ArmStage2DescriptorFormat,
  contiguous: Bool = false,
  accessed: Bool = true,
  dirtyState: ArmStage2DirtyState = .notTracked
) -> UInt64? {
  guard let bytes = armStage2LevelBytes(level),
    level == 3 || armStage2SupportsBlock(level: level, format: format),
    physicalAddress & (bytes - 1) == 0,
    physicalAddress <= format.physicalLimit &- bytes,
    !contiguous || level == 3,
    memoryType == .normalWriteBack || access != .readExecute,
    dirtyState == .notTracked || access == .readWrite,
    dirtyState == .notTracked || memoryType != .deviceNGnRE
  else { return nil }

  let descriptorType: UInt64 = level == 3 ? 3 : 1
  // In the tracked-clean encoding HAP still reads as no-write. That is the
  // architectural observation point: hardware HD may atomically set bit 7,
  // or composition may consume the write permission fault and do so itself.
  let read: UInt64 = access == .writeOnly ? 0 : UInt64(1) << 6
  let write: UInt64 = access == .writeOnly
    || (access == .readWrite && dirtyState != .clean) ? 1 << 7 : 0
  let dirtyBitModifier: UInt64 = dirtyState == .notTracked ? 0 : UInt64(1) << 51
  // XN field value zero executes at both guest EL1 and EL0. Value two is
  // execute-never at both levels. The split encodings one and three are not
  // part of Tarwin's single execute permission.
  let executeNever: UInt64 = access == .readExecute ? 0 : UInt64(2) << 53
  let shareability: UInt64 = format == .bits48 ? UInt64(3) << 8 : 0
  return armStage2OutputAddressBits(physicalAddress, format: format)
    | descriptorType
    | UInt64(memoryType.rawValue) << 2
    | read
    | write
    | shareability
    | (accessed ? UInt64(1) << 10 : 0)
    | (contiguous ? UInt64(1) << 52 : 0)
    | dirtyBitModifier
    | executeNever
}

/// Construct one canonical FEAT_S2PIE stage-two leaf. The host access is a
/// PIIndex into Tarwin's fixed S2PIR_EL2 rather than direct HAP/XN evidence.
/// Descriptor bit 7 is the indirect encoding's dirty bit: untracked memory
/// publishes it set so writes do not fault as writable-clean, a tracked-clean
/// writable leaf publishes it clear, and the observed-write transition sets
/// it again. Overlay index bits are preserved exactly; VTCR_EL2.S2POE decides
/// whether hardware interprets them.
@_semantics("tarwin.context.any")
public func armStage2IndirectLeafDescriptor(
  physicalAddress: UInt64,
  level: UInt8,
  baseIndex: ArmStage2BasePermissionIndex,
  overlayIndex: UInt8 = 0,
  memoryType: ArmStage2MemoryType,
  format: ArmStage2DescriptorFormat,
  contiguous: Bool = false,
  accessed: Bool = true,
  dirtyState: ArmStage2DirtyState = .notTracked
) -> UInt64? {
  guard let bytes = armStage2LevelBytes(level),
    level == 3 || armStage2SupportsBlock(level: level, format: format),
    physicalAddress & (bytes - 1) == 0,
    physicalAddress <= format.physicalLimit &- bytes,
    !contiguous || level == 3,
    let access = baseIndex.access,
    memoryType == .normalWriteBack || access != .readExecute,
    dirtyState == .notTracked || access == .readWrite,
    dirtyState == .notTracked || memoryType != .deviceNGnRE,
    let piIndex = ArmStage2PermissionEncoding.baseIndexBits(baseIndex.rawValue),
    let poIndex = ArmStage2PermissionEncoding.overlayIndexBits(overlayIndex)
  else { return nil }

  let descriptorType: UInt64 = level == 3 ? 3 : 1
  let dirtyBit: UInt64 = dirtyState == .clean ? 0 : UInt64(1) << 7
  let shareability: UInt64 = format == .bits48 ? UInt64(3) << 8 : 0
  return armStage2OutputAddressBits(physicalAddress, format: format)
    | descriptorType
    | UInt64(memoryType.rawValue) << 2
    | dirtyBit
    | shareability
    | (accessed ? UInt64(1) << 10 : 0)
    | (contiguous ? UInt64(1) << 52 : 0)
    | piIndex
    | poIndex
}

/// Decode one canonical indirect-permission leaf using the register evidence
/// that hardware would use. `dirtyStateTracking` is composition evidence:
/// with tracking off a set dirty bit is ordinary untracked writable state;
/// with tracking on it is consumed dirty evidence. Overlay interpretation is
/// independent of whether the leaf carries POIndex bits.
@_semantics("tarwin.context.any")
public func armStage2IndirectLeafDecode(
  _ descriptor: UInt64,
  intermediatePhysicalBase: UInt64 = 0,
  level: UInt8,
  format: ArmStage2DescriptorFormat,
  permissions state: ArmStage2IndirectPermissionState,
  overlayEnabled: Bool,
  dirtyStateTracking: Bool
) -> ArmStage2Leaf? {
  guard let bytes = armStage2LevelBytes(level),
    level == 3 || armStage2SupportsBlock(level: level, format: format)
  else { return nil }
  let expectedType: UInt64 = level == 3 ? 3 : 1
  guard descriptor & 3 == expectedType,
    let memoryType = ArmStage2MemoryType(rawValue: UInt8((descriptor >> 2) & 0xf))
  else { return nil }

  let baseIndexValue = ArmStage2PermissionEncoding.baseIndex(ofLeaf: descriptor)
  let overlayIndex = ArmStage2PermissionEncoding.overlayIndex(ofLeaf: descriptor)
  guard let baseIndex = ArmStage2BasePermissionIndex(rawValue: baseIndexValue),
    let flattened = state.permissions(
      baseIndex: baseIndexValue, overlayIndex: overlayIndex, overlayEnabled: overlayEnabled)
  else { return nil }
  guard let access = baseIndex.access else { return nil }

  let dirtyBit = descriptor & (UInt64(1) << 7) != 0
  let dirtyState: ArmStage2DirtyState
  if access == .readWrite, !dirtyBit {
    dirtyState = .clean
  } else if access == .readWrite, dirtyStateTracking {
    dirtyState = .dirty
  } else {
    dirtyState = .notTracked
  }
  let contiguous = descriptor & (UInt64(1) << 52) != 0
  let accessed = descriptor & (1 << 10) != 0
  let physicalBase = armStage2OutputAddress(of: descriptor, format: format)
  guard let canonical = armStage2IndirectLeafDescriptor(
    physicalAddress: physicalBase,
    level: level,
    baseIndex: baseIndex,
    overlayIndex: overlayIndex,
    memoryType: memoryType,
    format: format,
    contiguous: contiguous,
    accessed: accessed,
    dirtyState: dirtyState
  ), canonical == descriptor else { return nil }

  return ArmStage2Leaf(
    intermediatePhysicalBase: intermediatePhysicalBase,
    physicalBase: physicalBase,
    byteCount: bytes,
    level: level,
    access: access,
    memoryType: memoryType,
    contiguous: contiguous,
    accessed: accessed,
    dirtyState: dirtyState,
    permissionEncoding: .indirect(baseIndex: baseIndexValue, overlayIndex: overlayIndex),
    effectivePermissions: flattened)
}

/// The exact meaning of one canonical Tarwin stage-two leaf.
public struct ArmStage2Leaf: Equatable, Sendable {
  /// Guest-physical base of the leaf that produced this translation.
  public let intermediatePhysicalBase: UInt64
  /// Host physical base of the mapped extent.
  public let physicalBase: UInt64
  /// Bytes in the page or block extent.
  public let byteCount: UInt64
  /// Architecturally numbered level of the leaf.
  public let level: UInt8
  /// Tarwin's canonical access shape before any overlay mask. In a direct
  /// leaf this is also the complete permission shape; in an indirect leaf use
  /// `effectivePermissions` for architectural access decisions.
  public let access: ArmStage2Access
  public let memoryType: ArmStage2MemoryType
  /// Whether the contiguous hint is present. It is valid only at level three.
  public let contiguous: Bool
  /// Current descriptor access flag, whether set at publication or by the
  /// architecture's hardware access update.
  public let accessed: Bool
  /// Exact dirty tracking state. For non-writable access this is always
  /// `.notTracked`.
  public let dirtyState: ArmStage2DirtyState
  /// Whether the descriptor used direct HAP/DBM/XN or indirect PI/PO indices.
  public let permissionEncoding: ArmStage2LeafPermissionEncoding
  /// Effective architectural permission after S2PIR/S2POR flattening. Direct
  /// leaves have exactly `access.permissionSet`.
  public let effectivePermissions: ArmStage2PermissionSet

  @_semantics("tarwin.context.any")
  public init(
    intermediatePhysicalBase: UInt64,
    physicalBase: UInt64,
    byteCount: UInt64,
    level: UInt8,
    access: ArmStage2Access,
    memoryType: ArmStage2MemoryType,
    contiguous: Bool,
    accessed: Bool,
    dirtyState: ArmStage2DirtyState,
    permissionEncoding: ArmStage2LeafPermissionEncoding = .direct,
    effectivePermissions: ArmStage2PermissionSet? = nil
  ) {
    self.intermediatePhysicalBase = intermediatePhysicalBase
    self.physicalBase = physicalBase
    self.byteCount = byteCount
    self.level = level
    self.access = access
    self.memoryType = memoryType
    self.contiguous = contiguous
    self.accessed = accessed
    self.dirtyState = dirtyState
    self.permissionEncoding = permissionEncoding
    self.effectivePermissions = effectivePermissions ?? access.permissionSet
  }

  /// Whether this leaf admits `operation` after its encoding's complete
  /// permission interpretation. Overlay cannot widen access beyond `access`.
  @_semantics("tarwin.context.any")
  public func permits(_ operation: ArmStage2AccessOperation) -> Bool {
    effectivePermissions.permits(operation)
  }

  /// Translate one guest-physical byte address inside this leaf.
  @_semantics("tarwin.context.any")
  public func hostAddress(for intermediatePhysicalAddress: UInt64) -> UInt64? {
    guard byteCount != 0,
      physicalBase <= UInt64.max - (byteCount - 1),
      intermediatePhysicalAddress >= intermediatePhysicalBase,
      intermediatePhysicalAddress - intermediatePhysicalBase < byteCount
    else { return nil }
    return physicalBase + (intermediatePhysicalAddress - intermediatePhysicalBase)
  }
}

/// Decode a canonical Tarwin stage-two leaf. The input must be exactly the
/// constructor's output for its decoded fields. This rejects reserved bits,
/// split-execution encodings, write-only HAP, executable device or
/// non-cacheable memory, a level-one block outside the LPA2 format and
/// malformed output alignment instead of silently degrading them into a
/// mapping Tarwin never published.
@_semantics("tarwin.context.any")
public func armStage2LeafDecode(
  _ descriptor: UInt64,
  intermediatePhysicalBase: UInt64 = 0,
  level: UInt8,
  format: ArmStage2DescriptorFormat
) -> ArmStage2Leaf? {
  guard let bytes = armStage2LevelBytes(level),
    level == 3 || armStage2SupportsBlock(level: level, format: format)
  else { return nil }
  let expectedType: UInt64 = level == 3 ? 3 : 1
  guard descriptor & 3 == expectedType else { return nil }
  guard let memoryType = ArmStage2MemoryType(rawValue: UInt8((descriptor >> 2) & 0xf))
  else { return nil }

  let readable = descriptor & (1 << 6) != 0
  let writable = descriptor & (1 << 7) != 0
  let xn = (descriptor >> 53) & 3
  guard readable || writable, xn == 0 || xn == 2 else { return nil }
  let dirtyBitModifier = descriptor & (UInt64(1) << 51) != 0
  let access: ArmStage2Access
  let dirtyState: ArmStage2DirtyState
  if writable {
    guard xn == 2 else { return nil }
    access = readable ? .readWrite : .writeOnly
    dirtyState = readable && dirtyBitModifier ? .dirty : .notTracked
  } else if xn == 0 {
    access = .readExecute
    dirtyState = .notTracked
  } else if dirtyBitModifier {
    // DBM with HAP write clear is not read-only memory: it is the exact
    // first-write observation form of writable memory.
    access = .readWrite
    dirtyState = .clean
  } else {
    access = .readOnly
    dirtyState = .notTracked
  }

  let contiguous = descriptor & (UInt64(1) << 52) != 0
  let accessed = descriptor & (1 << 10) != 0
  let physicalBase = armStage2OutputAddress(of: descriptor, format: format)
  guard let canonical = armStage2LeafDescriptor(
    physicalAddress: physicalBase,
    level: level,
    access: access,
    memoryType: memoryType,
    format: format,
    contiguous: contiguous,
    accessed: accessed,
    dirtyState: dirtyState
  ), canonical == descriptor else { return nil }

  return ArmStage2Leaf(
    intermediatePhysicalBase: intermediatePhysicalBase,
    physicalBase: physicalBase,
    byteCount: bytes,
    level: level,
    access: access,
    memoryType: memoryType,
    contiguous: contiguous,
    accessed: accessed,
    dirtyState: dirtyState,
    permissionEncoding: .direct,
    effectivePermissions: access.permissionSet)
}

/// Whether a contiguous-hinted level-three leaf has the architectural
/// geometry of one 2 MiB contiguous group at `ipa`. Every hinted descriptor
/// in the group preserves the same low 21 bits between intermediate and
/// output physical addresses. Composition must additionally publish all 128
/// entries together; this pure check is the per-descriptor geometry half.
@_semantics("tarwin.context.any")
public func armStage2ContiguousGeometryMatches(ipa: UInt64, physicalBase: UInt64) -> Bool {
  let mask = armStage2ContiguousGroupBytes - 1
  return ipa & mask == physicalBase & mask
}

/// Replace only the access flag of a canonical stage-two leaf. nil is
/// refusal when the input is not already canonical; preserving malformed or
/// foreign bits is never a valid architecture operation.
@_semantics("tarwin.context.any")
public func armStage2LeafWithAccessFlag(
  _ descriptor: UInt64,
  accessed: Bool,
  level: UInt8,
  format: ArmStage2DescriptorFormat
) -> UInt64? {
  guard let leaf = armStage2LeafDecode(descriptor, level: level, format: format) else { return nil }
  return armStage2LeafDescriptor(
    physicalAddress: leaf.physicalBase,
    level: level,
    access: leaf.access,
    memoryType: leaf.memoryType,
    format: format,
    contiguous: leaf.contiguous,
    accessed: accessed,
    dirtyState: leaf.dirtyState)
}

/// Answer the software half of a stage-two dirty-state write fault. Exactly
/// a canonical writable-clean leaf may be republished with HAP write set;
/// hardware with VTCR_EL2.HD performs the same atomic transition in the
/// walker. nil refuses read-only, untracked, malformed or noncanonical input
/// so an ordinary permission failure cannot be widened into write access.
@_semantics("tarwin.context.any")
public func armStage2DirtyAfterWriteEntry(
  _ descriptor: UInt64, level: UInt8, format: ArmStage2DescriptorFormat
) -> UInt64? {
  guard let leaf = armStage2LeafDecode(descriptor, level: level, format: format),
    leaf.dirtyState == .clean || leaf.dirtyState == .dirty
  else { return nil }
  return descriptor | (UInt64(1) << 7)
}

/// The first-publication form of a canonical untracked writable leaf whose
/// dirty state is to be tracked: DBM set and HAP write clear. This conversion
/// is valid only before publication; applying it after uncontrolled writes
/// would erase evidence those writes already made. nil is refusal.
@_semantics("tarwin.context.any")
public func armStage2DirtyTrackingInitialEntry(
  _ descriptor: UInt64, level: UInt8, format: ArmStage2DescriptorFormat
) -> UInt64? {
  guard let leaf = armStage2LeafDecode(descriptor, level: level, format: format),
    leaf.access == .readWrite,
    leaf.dirtyState == .notTracked,
    leaf.memoryType != .deviceNGnRE
  else { return nil }
  return (descriptor | (UInt64(1) << 51)) & ~(UInt64(1) << 7)
}

/// Re-arm a dirty leaf after writeback or another owner decision consumed
/// the dirty evidence. HAP write clears, so the next write is observed while
/// DBM remains set. nil is refusal, including an untracked writable leaf
/// that may not silently acquire tracking after uncontrolled writes.
@_semantics("tarwin.context.any")
public func armStage2DirtyRearmedEntry(
  _ descriptor: UInt64, level: UInt8, format: ArmStage2DescriptorFormat
) -> UInt64? {
  guard let leaf = armStage2LeafDecode(descriptor, level: level, format: format),
    leaf.dirtyState == .dirty
  else { return nil }
  return descriptor & ~(UInt64(1) << 7)
}

/// Remove dirty tracking while making a leaf genuinely read-only. DBM clears
/// as well as HAP write: with DBM still set the pair would remain the
/// writable-clean encoding rather than a read-only one. nil is refusal unless
/// the input is canonical writable memory in any tracked or untracked shape.
@_semantics("tarwin.context.any")
public func armStage2DirtySealedReadOnlyEntry(
  _ descriptor: UInt64, level: UInt8, format: ArmStage2DescriptorFormat
) -> UInt64? {
  guard let leaf = armStage2LeafDecode(descriptor, level: level, format: format),
    leaf.access == .readWrite
  else { return nil }
  return descriptor & ~(UInt64(1) << 7) & ~(UInt64(1) << 51)
}

/// Reconstruct one decoded indirect leaf with only selected architectural
/// state changed. nil refuses an index outside Tarwin's fixed canonical set.
@_semantics("tarwin.context.any")
private func armStage2ReencodedIndirectLeaf(
  _ leaf: ArmStage2Leaf,
  format: ArmStage2DescriptorFormat,
  baseIndex: ArmStage2BasePermissionIndex? = nil,
  accessed: Bool? = nil,
  dirtyState: ArmStage2DirtyState? = nil
) -> UInt64? {
  guard case .indirect(let encodedBaseIndex, let overlayIndex) = leaf.permissionEncoding,
    let originalBaseIndex = ArmStage2BasePermissionIndex(rawValue: encodedBaseIndex)
  else { return nil }
  return armStage2IndirectLeafDescriptor(
    physicalAddress: leaf.physicalBase,
    level: leaf.level,
    baseIndex: baseIndex ?? originalBaseIndex,
    overlayIndex: overlayIndex,
    memoryType: leaf.memoryType,
    format: format,
    contiguous: leaf.contiguous,
    accessed: accessed ?? leaf.accessed,
    dirtyState: dirtyState ?? leaf.dirtyState)
}

/// Replace only the access flag of a canonical indirect-permission leaf.
/// Permission register evidence is required because mutation of architectural
/// state without knowing the leaf's exact interpreted shape is not valid.
@_semantics("tarwin.context.any")
public func armStage2IndirectLeafWithAccessFlag(
  _ descriptor: UInt64,
  accessed: Bool,
  level: UInt8,
  format: ArmStage2DescriptorFormat,
  permissions state: ArmStage2IndirectPermissionState,
  overlayEnabled: Bool,
  dirtyStateTracking: Bool
) -> UInt64? {
  guard let leaf = armStage2IndirectLeafDecode(
    descriptor,
    level: level,
    format: format,
    permissions: state,
    overlayEnabled: overlayEnabled,
    dirtyStateTracking: dirtyStateTracking)
  else { return nil }
  return armStage2ReencodedIndirectLeaf(leaf, format: format, accessed: accessed)
}

/// Answer the software half of an indirect dirty-bit write fault. Exactly a
/// canonical writable-clean indirect leaf may be republished with descriptor
/// bit 7 set; hardware semantics do not permit widening any other shape.
@_semantics("tarwin.context.any")
public func armStage2IndirectDirtyAfterWriteEntry(
  _ descriptor: UInt64,
  level: UInt8,
  format: ArmStage2DescriptorFormat,
  permissions state: ArmStage2IndirectPermissionState,
  overlayEnabled: Bool
) -> UInt64? {
  guard let leaf = armStage2IndirectLeafDecode(
    descriptor,
    level: level,
    format: format,
    permissions: state,
    overlayEnabled: overlayEnabled,
    dirtyStateTracking: true),
    leaf.dirtyState == .clean || leaf.dirtyState == .dirty
  else { return nil }
  return armStage2ReencodedIndirectLeaf(leaf, format: format, dirtyState: .dirty)
}

/// The first-publication form of an untracked writable indirect leaf whose
/// dirty state is to be tracked: descriptor bit 7 clear. As with the direct
/// encoding this is valid only before publication; it must never erase
/// evidence of uncontrolled completed writes.
@_semantics("tarwin.context.any")
public func armStage2IndirectDirtyTrackingInitialEntry(
  _ descriptor: UInt64,
  level: UInt8,
  format: ArmStage2DescriptorFormat,
  permissions state: ArmStage2IndirectPermissionState,
  overlayEnabled: Bool
) -> UInt64? {
  guard let leaf = armStage2IndirectLeafDecode(
    descriptor,
    level: level,
    format: format,
    permissions: state,
    overlayEnabled: overlayEnabled,
    dirtyStateTracking: false),
    leaf.access == .readWrite,
    leaf.dirtyState == .notTracked,
    leaf.memoryType != .deviceNGnRE
  else { return nil }
  return armStage2ReencodedIndirectLeaf(leaf, format: format, dirtyState: .clean)
}

/// Re-arm a consumed dirty indirect leaf after writeback by clearing the
/// indirect dirty bit. nil refuses untracked, malformed or noncanonical input.
@_semantics("tarwin.context.any")
public func armStage2IndirectDirtyRearmedEntry(
  _ descriptor: UInt64,
  level: UInt8,
  format: ArmStage2DescriptorFormat,
  permissions state: ArmStage2IndirectPermissionState,
  overlayEnabled: Bool
) -> UInt64? {
  guard let leaf = armStage2IndirectLeafDecode(
    descriptor,
    level: level,
    format: format,
    permissions: state,
    overlayEnabled: overlayEnabled,
    dirtyStateTracking: true),
    leaf.dirtyState == .dirty
  else { return nil }
  return armStage2ReencodedIndirectLeaf(leaf, format: format, dirtyState: .clean)
}

/// Seal writable indirect memory genuinely read-only by changing its base
/// permission index to Tarwin's read-only index and clearing dirty tracking.
/// The overlay index is preserved exactly: overlay masking is independent
/// architectural state and must not be rewritten as a side effect of sealing.
@_semantics("tarwin.context.any")
public func armStage2IndirectDirtySealedReadOnlyEntry(
  _ descriptor: UInt64,
  level: UInt8,
  format: ArmStage2DescriptorFormat,
  permissions state: ArmStage2IndirectPermissionState,
  overlayEnabled: Bool,
  dirtyStateTracking: Bool
) -> UInt64? {
  guard let leaf = armStage2IndirectLeafDecode(
    descriptor,
    level: level,
    format: format,
    permissions: state,
    overlayEnabled: overlayEnabled,
    dirtyStateTracking: dirtyStateTracking),
    leaf.access == .readWrite
  else { return nil }
  return armStage2ReencodedIndirectLeaf(
    leaf,
    format: format,
    baseIndex: .readOnly,
    dirtyState: .notTracked)
}

/// Physical-table memory used by the architectural stage-two walker. The
/// implementation is supplied by the composition because only that owner can
/// prove the pinned table memory and its exclusion from untrusted mutation.
/// It must be non-faulting and must return nil rather than fabricating data
/// when an address is outside the owned translation-table frames.
public protocol ArmStage2TableMemory {
  @_semantics("tarwin.context.any")
  mutating func readWord(at physicalAddress: UInt64) -> UInt64?
}

/// Why walking stopped before a permitted host address was produced.
public enum ArmStage2TranslationFailure: Equatable, Sendable {
  /// The guest-physical address is outside VTCR's input width.
  case outsideInput(ipa: UInt64)
  /// A table word needed by the walk was outside readable table memory.
  case unreadableTable(level: UInt8, descriptorAddress: UInt64)
  /// A nonzero table or leaf word is outside the canonical architectural
  /// contract Tarwin publishes.
  case malformedDescriptor(level: UInt8, descriptorAddress: UInt64)
  /// VTCR selects indirect or overlay permissions but the walker was not
  /// given the register evidence hardware would use to interpret the leaf.
  case missingPermissionEvidence
  /// The walk reached an invalid descriptor. This is the architecture's
  /// translation-fault shape, not corruption evidence.
  case translationFault(level: UInt8, ipa: UInt64)
  /// The leaf exists but does not permit the operation.
  case permissionFault(leaf: ArmStage2Leaf, operation: ArmStage2AccessOperation)
}

/// The result of one architectural stage-two walk.
public enum ArmStage2TranslationOutcome: Equatable, Sendable {
  case translated(leaf: ArmStage2Leaf, hostAddress: UInt64)
  /// An otherwise present leaf still has a clear access flag. The
  /// nonmutating oracle reports the exact state rather than treating aging
  /// evidence as a translation or permission failure. Composition either
  /// performs the atomic access-flag transition itself or relies on hardware
  /// HA to have done so before the access completes.
  case accessFlagUpdate(leaf: ArmStage2Leaf)
  /// A write reached the exact writable-clean DBM encoding. The walker is a
  /// nonmutating architectural oracle, so it reports the required transition
  /// rather than silently writing table memory itself or treating the write
  /// as an ordinary permission failure. Composition must publish
  /// `armStage2DirtyAfterWriteEntry` atomically (or rely on hardware HD to
  /// have done so) before the access can complete.
  case dirtyStateWrite(leaf: ArmStage2Leaf)
  case failed(ArmStage2TranslationFailure)
}

/// A bounded walker for Tarwin's canonical stage-two tables. A walk has at
/// most three table reads in the two- or three-level regime and therefore
/// has no cost proportional to memory size, VM count or mapping history.
/// The walker does not mutate tables, invalidate TLBs or decide VMID
/// lifetime; those remain hypervisor composition operations.
public struct ArmStage2Walker: Equatable, Sendable {
  public let control: ArmStage2TranslationControl
  public let physicalRoot: UInt64

  /// Construct a walker only for the exact root shape VTTBR publication
  /// would accept. The VMID is irrelevant to the memory walk and therefore
  /// deliberately not part of this value.
  @_semantics("tarwin.context.any")
  public init?(physicalRoot: UInt64, control: ArmStage2TranslationControl) {
    guard armStage2VTTBRValue(physicalRoot: physicalRoot, vmid: 0, control: control) != nil
    else { return nil }
    self.control = control
    self.physicalRoot = physicalRoot
  }

  /// Walk one guest-physical byte address and check `operation` against the
  /// resulting leaf. Nonzero malformed descriptors are distinguished from
  /// architecturally invalid absent mappings: the former are composition or
  /// memory corruption evidence and must not be serviced as demand faults.
  @_semantics("tarwin.context.any")
  public func translate<M: ArmStage2TableMemory>(
    intermediatePhysicalAddress ipa: UInt64,
    operation: ArmStage2AccessOperation,
    memory: inout M,
    permissions permissionState: ArmStage2IndirectPermissionState? = nil,
    dirtyStateTracking: Bool? = nil
  ) -> ArmStage2TranslationOutcome {
    if control.permissionIndirection {
      guard let permissionState,
        !control.permissionOverlay || permissionState.overlayRegister != nil
      else { return .failed(.missingPermissionEvidence) }
    }
    guard ipa < control.geometry.inputLimit else {
      return .failed(.outsideInput(ipa: ipa))
    }

    var tableBase = physicalRoot
    var level = control.geometry.startLevel
    while level <= 3 {
      guard let index = control.geometry.walkIndex(ipa: ipa, level: level),
        index <= UInt64(UInt64.max - tableBase) / 8
      else {
        return .failed(.malformedDescriptor(level: level, descriptorAddress: 0))
      }
      let descriptorAddress = tableBase + index * 8
      guard let descriptor = memory.readWord(at: descriptorAddress) else {
        return .failed(.unreadableTable(level: level, descriptorAddress: descriptorAddress))
      }

      if level < 3, descriptor & 3 == 3 {
        let outputLimit = UInt64(1) << UInt64(control.outputAddressBits)
        guard let nextTable = armStage2TableAddress(
          of: descriptor, level: level, format: control.format),
          nextTable <= outputLimit &- 0x4000
        else {
          return .failed(.malformedDescriptor(level: level, descriptorAddress: descriptorAddress))
        }
        tableBase = nextTable
        level += 1
        continue
      }

      guard descriptor != 0 else {
        return .failed(.translationFault(level: level, ipa: ipa))
      }
      let leafBase = armStage2LevelBytes(level).map { ipa & ~($0 - 1) } ?? ipa
      let outputLimit = UInt64(1) << UInt64(control.outputAddressBits)
      let decodedLeaf: ArmStage2Leaf?
      if control.permissionIndirection, let permissionState {
        decodedLeaf = armStage2IndirectLeafDecode(
          descriptor,
          intermediatePhysicalBase: leafBase,
          level: level,
          format: control.format,
          permissions: permissionState,
          overlayEnabled: control.permissionOverlay,
          dirtyStateTracking: dirtyStateTracking ?? control.hardwareDirtyState)
      } else {
        decodedLeaf = armStage2LeafDecode(
          descriptor,
          intermediatePhysicalBase: leafBase,
          level: level,
          format: control.format)
      }
      guard let leaf = decodedLeaf,
        leaf.byteCount <= outputLimit,
        leaf.physicalBase <= outputLimit - leaf.byteCount,
        !leaf.contiguous || armStage2ContiguousGeometryMatches(
          ipa: leaf.intermediatePhysicalBase, physicalBase: leaf.physicalBase)
      else {
        return .failed(.malformedDescriptor(level: level, descriptorAddress: descriptorAddress))
      }
      if !leaf.accessed {
        return .accessFlagUpdate(leaf: leaf)
      }
      if operation == .write, leaf.dirtyState == .clean, leaf.effectivePermissions.write {
        return .dirtyStateWrite(leaf: leaf)
      }
      guard leaf.permits(operation), let host = leaf.hostAddress(for: ipa) else {
        return .failed(.permissionFault(leaf: leaf, operation: operation))
      }
      return .translated(leaf: leaf, hostAddress: host)
    }

    return .failed(.malformedDescriptor(level: 3, descriptorAddress: 0))
  }
}

/// One exact leaf extent chosen for a contiguous stage-two mapping range.
public struct ArmStage2MappingExtent: Equatable, Sendable {
  public let ipa: UInt64
  public let byteCount: UInt64
  public let level: UInt8

  @_semantics("tarwin.context.any")
  public init(ipa: UInt64, byteCount: UInt64, level: UInt8) {
    self.ipa = ipa
    self.byteCount = byteCount
    self.level = level
  }
}

/// Choose the largest canonical page-or-block extent starting exactly at
/// `ipa` without crossing `endIPA` or the VM's input width. The search is
/// the fixed three-level architectural set, never a scan over pages. Level
/// one is considered only where the LPA2 descriptor format has its 64 GiB
/// block. A caller iterates at most once per published large extent rather
/// than once per byte or page when constructing a large mapping.
@_semantics("tarwin.context.any")
public func armStage2LargestExtent(
  ipa: UInt64,
  endIPA: UInt64,
  control: ArmStage2TranslationControl
) -> ArmStage2MappingExtent? {
  guard ipa < endIPA, endIPA <= control.geometry.inputLimit else { return nil }
  var level: UInt8 = 1
  while level <= 3 {
    if level == 3 || armStage2SupportsBlock(level: level, format: control.format),
      let bytes = armStage2LevelBytes(level),
      ipa & (bytes - 1) == 0,
      endIPA - ipa >= bytes
    {
      return ArmStage2MappingExtent(ipa: ipa, byteCount: bytes, level: level)
    }
    level += 1
  }
  return nil
}
