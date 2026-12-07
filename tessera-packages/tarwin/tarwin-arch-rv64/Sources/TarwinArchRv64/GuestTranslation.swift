import KCore

/// Guest-physical stage-two translation construction for the rv64 H
/// extension.
///
/// Sv39x4, Sv48x4 and Sv57x4 are not the user Sv formats with a different
/// satp mode number. Their root table is architectural 16 KiB and has 2,048
/// entries, while every lower table remains one 4 KiB page of 512 entries.
/// The two extra root index bits are why the modes address 41, 50 and 59
/// guest-physical bits. This file owns that geometry, the exact leaf
/// encodings, all-or-nothing insertion and dirty-evidence transitions. VMID
/// ownership, writer locking, memory-object pinning, atomic publication in
/// `hgatp` and the required HFENCE sequence remain hypervisor composition.
///
/// G-stage accesses are architecturally checked as user-mode accesses, so
/// every leaf carries U. G is deliberately never set: VMID ownership is the
/// architecture's isolation boundary and a global G-stage translation would
/// outlive the VMID it was built for. W without R remains reserved on rv64,
/// while R+W+X is not forbidden here because guest memory permissions are
/// the virtual machine's contract, not the host kernel's W^X invariant.
public enum Rv64GuestTranslationGeometry {
  /// Entries in the architectural 16 KiB x4 root table.
  public static let rootEntries = 2048
  /// Entries in every lower 4 KiB table.
  public static let branchEntries = 512
  /// Bytes in the root-table allocation granule.
  public static let rootBytes = 16_384

  /// Guest-physical address width of one x4 mode.
  @_semantics("tarwin.context.any")
  public static func guestPhysicalBits(_ mode: Rv64GuestTranslationMode) -> UInt8 {
    switch mode {
    case .bare: return 0
    case .sv39x4: return 41
    case .sv48x4: return 50
    case .sv57x4: return 59
    }
  }

  /// Highest walk level of one translated mode, counting the final 4 KiB
  /// level as zero. Bare has no walk and is never admitted for construction.
  @_semantics("tarwin.context.any")
  public static func topLevel(_ mode: Rv64GuestTranslationMode) -> UInt8? {
    switch mode {
    case .bare: return nil
    case .sv39x4: return 2
    case .sv48x4: return 3
    case .sv57x4: return 4
    }
  }

  /// Extract the architectural index used at one level. Only the root has
  /// eleven bits; every lower level has the ordinary nine bits.
  @_semantics("tarwin.context.any")
  public static func walkIndex(
    _ guestPhysical: UInt64, levelFromLeaf: UInt8, mode: Rv64GuestTranslationMode
  ) -> UInt64? {
    guard let top = topLevel(mode), levelFromLeaf <= top else { return nil }
    let shift = 12 + UInt64(levelFromLeaf) * 9
    let mask: UInt64 = levelFromLeaf == top ? 2047 : 511
    return (guestPhysical >> shift) & mask
  }

  /// Inclusive-exclusive guest-physical limit of a translated mode.
  @_semantics("tarwin.context.any")
  public static func guestPhysicalLimit(_ mode: Rv64GuestTranslationMode) -> UInt64? {
    guard let bits = Optional(guestPhysicalBits(mode)), bits != 0 else { return nil }
    return UInt64(1) << UInt64(bits)
  }
}

/// Machine facts needed to decide whether one x4 translation shape can be
/// constructed. These are independent of VMID or vCPU policy: the mode is
/// machine-wide evidence, the host physical width bounds every PPN, and
/// Svnapot evidence is required before an N bit is published in a guest
/// table. PBMT itself is part of Tarwin's mandatory rv64 closure; activation
/// of `henvcfg.PBMTE` remains hypervisor-control evidence.
public struct Rv64GuestTranslationCapabilities: Equatable, Sendable {
  /// Implemented host physical-address bits, at most the 56 bits the rv64
  /// PTE PPN field can represent on this architecture profile.
  public let physicalAddressBits: UInt8
  public let sv39x4: Bool
  public let sv48x4: Bool
  public let sv57x4: Bool
  /// Whether Svnapot is implemented for the machine's translation formats.
  public let svnapot: Bool
  /// Whether Svrsw60t59b is implemented machine-wide, allowing leaf PTE
  /// bits 60:59 to carry supervisor software metadata. Without this evidence
  /// those bits are malformed and every validator in this file fails closed.
  public let extendedSoftwareBits: Bool

  @_semantics("tarwin.context.any")
  public init?(
    physicalAddressBits: UInt8,
    sv39x4: Bool,
    sv48x4: Bool,
    sv57x4: Bool,
    svnapot: Bool = true,
    extendedSoftwareBits: Bool = false
  ) {
    guard physicalAddressBits >= 32, physicalAddressBits <= 56,
      sv39x4 || sv48x4 || sv57x4
    else { return nil }
    self.physicalAddressBits = physicalAddressBits
    self.sv39x4 = sv39x4
    self.sv48x4 = sv48x4
    self.sv57x4 = sv57x4
    self.svnapot = svnapot
    self.extendedSoftwareBits = extendedSoftwareBits
  }

  /// Derive the translation-only facts from hypervisor execution evidence.
  @_semantics("tarwin.context.any")
  public init?(
    hypervisor capabilities: Rv64HypervisorExecutionCapabilities,
    svnapot: Bool = true,
    extendedSoftwareBits: Bool = false
  ) {
    self.init(
      physicalAddressBits: capabilities.physicalAddressBits,
      sv39x4: capabilities.sv39x4,
      sv48x4: capabilities.sv48x4,
      sv57x4: capabilities.sv57x4,
      svnapot: svnapot,
      extendedSoftwareBits: extendedSoftwareBits)
  }

  @_semantics("tarwin.context.any")
  public func admits(_ mode: Rv64GuestTranslationMode) -> Bool {
    switch mode {
    case .bare: return false
    case .sv39x4: return sv39x4
    case .sv48x4: return sv48x4
    case .sv57x4: return sv57x4
    }
  }

  @_semantics("tarwin.context.any")
  public var physicalLimit: UInt64 { UInt64(1) << UInt64(physicalAddressBits) }
}

/// Whether a host physical range is representable in this machine's PTE PPN
/// field without truncating high bits or wrapping its end.
@_semantics("tarwin.context.any")
public func rv64GuestHostPhysicalRangeValid(
  _ physical: UInt64, bytes: UInt64, capabilities: Rv64GuestTranslationCapabilities
) -> Bool {
  guard bytes != 0, physical < capabilities.physicalLimit else { return false }
  return bytes <= capabilities.physicalLimit - physical
}

/// Whether a guest-physical range lies wholly inside one x4 mode's
/// architectural address width.
@_semantics("tarwin.context.any")
public func rv64GuestPhysicalRangeValid(
  _ guestPhysical: UInt64, bytes: UInt64, mode: Rv64GuestTranslationMode
) -> Bool {
  guard bytes != 0, let limit = Rv64GuestTranslationGeometry.guestPhysicalLimit(mode),
    guestPhysical < limit
  else { return false }
  return bytes <= limit - guestPhysical
}

@_semantics("tarwin.context.any")
private func rv64GuestPermissionBits(read: Bool, write: Bool, execute: Bool) -> UInt64? {
  guard read || write || execute, !write || read else { return nil }
  return (read ? UInt64(2) : 0) | (write ? UInt64(4) : 0) | (execute ? UInt64(8) : 0)
}

/// Encode one final-level 4 KiB G-stage leaf. Accessed is set at first
/// publication; dirty is set exactly when the leaf is writable, so an
/// untracked writable mapping never takes a spurious accounting fault.
/// Zero is refusal: unaligned or unrepresentable physical memory, a
/// permissionless leaf, write-without-read, or a non-page-sized input.
@_semantics("tarwin.context.any")
public func rv64GuestPageCached(
  _ physical: UInt64,
  read: Bool,
  write: Bool,
  execute: Bool,
  cachePolicy: MemoryCachePolicy,
  capabilities: Rv64GuestTranslationCapabilities
) -> UInt64 {
  guard physical & 4095 == 0,
    rv64GuestHostPhysicalRangeValid(physical, bytes: 4096, capabilities: capabilities),
    let permissions = rv64GuestPermissionBits(read: read, write: write, execute: execute)
  else { return 0 }
  let dirty: UInt64 = write ? RvPageTableAccessDirty.dirty : 0
  return ((physical >> 12) << 10) | 1 | permissions | 16
    | RvPageTableAccessDirty.accessed | dirty | (rvCachePbmt(cachePolicy) << 61)
}

/// Encode one naturally aligned non-NAPOT large G-stage leaf. RISC-V has no
/// page-size field: nonzero R/W/X at a non-final walk level is the large
/// translation. Format admission of high levels belongs to the builder
/// because the same encoding is meaningful only where the mode has that level.
@_semantics("tarwin.context.any")
public func rv64GuestLargePageCached(
  _ physical: UInt64,
  read: Bool,
  write: Bool,
  execute: Bool,
  cachePolicy: MemoryCachePolicy,
  level: RvLargePageLevel,
  capabilities: Rv64GuestTranslationCapabilities
) -> UInt64 {
  let size = level.bytes
  guard physical & (size - 1) == 0,
    rv64GuestHostPhysicalRangeValid(physical, bytes: size, capabilities: capabilities),
    let permissions = rv64GuestPermissionBits(read: read, write: write, execute: execute)
  else { return 0 }
  let dirty: UInt64 = write ? RvPageTableAccessDirty.dirty : 0
  return ((physical >> 12) << 10) | 1 | permissions | 16
    | RvPageTableAccessDirty.accessed | dirty | (rvCachePbmt(cachePolicy) << 61)
}

/// Encode one final-level Svnapot 64 KiB G-stage leaf. The architectural
/// NAPOT pattern is N=1 with PPN[3:0]=0b1000; publication additionally
/// requires sixteen identical PTE slots, which the builder owns.
@_semantics("tarwin.context.any")
public func rv64GuestNapot64KiBPageCached(
  _ physical: UInt64,
  read: Bool,
  write: Bool,
  execute: Bool,
  cachePolicy: MemoryCachePolicy,
  capabilities: Rv64GuestTranslationCapabilities
) -> UInt64 {
  guard capabilities.svnapot, physical & 65_535 == 0 else { return 0 }
  let base = rv64GuestPageCached(
    physical, read: read, write: write, execute: execute,
    cachePolicy: cachePolicy, capabilities: capabilities)
  guard base != 0 else { return 0 }
  let lowPpnMask = UInt64(0xf) << 10
  return (base & ~lowPpnMask) | (UInt64(8) << 10) | (UInt64(1) << 63)
}

/// Decode the kind of one raw x4 table entry at a walk level. Tarwin's
/// builders treat empty slots as exactly zero; nonzero invalid words are
/// malformed evidence rather than benign empty translations.
public enum Rv64GuestEntryKind: UInt8, Equatable, Sendable {
  case empty = 0
  case branch = 1
  case leaf = 2
  case malformed = 3
}

/// Classify one entry without trusting its destination. A branch is V with
/// R/W/X clear; a leaf is V with any architectural R/W/X combination except
/// write-without-read. NAPOT is meaningful only at the final level, and a
/// large leaf may not carry low PPN bits outside its naturally aligned base.
@_semantics("tarwin.context.any")
public func rv64GuestEntryKind(
  _ entry: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> Rv64GuestEntryKind {
  guard let top = Rv64GuestTranslationGeometry.topLevel(mode),
    levelFromLeaf <= top
  else { return .malformed }
  if entry == 0 { return .empty }
  guard entry & 1 != 0 else { return .malformed }
  let permissions = (entry >> 1) & 7
  if permissions == 0 {
    // Branch pointers have every software, cache, NAPOT, A/D and U/G bit
    // clear and never exist at the final level. Their PPN is checked by the
    // owning builder because only it knows which physical memory belongs to
    // this unpublished table arena.
    guard levelFromLeaf != 0,
      entry & 0x3ff == 1, entry & 0x8000_0000_0000_0000 == 0,
      (entry >> 54) & 0x7f == 0, (entry >> 61) & 3 == 0
    else { return .malformed }
    return .branch
  }
  guard permissions & 3 != 2 else { return .malformed }
  guard entry & 0x10 != 0, entry & 0x20 == 0 else { return .malformed }
  if entry & (UInt64(1) << 63) != 0 {
    // Svnapot exists only as a final-level 64 KiB encoding and its low PPN
    // pattern is exactly 0b1000.
    guard levelFromLeaf == 0, (entry >> 10) & 0xf == 8 else { return .malformed }
  } else if levelFromLeaf != 0 {
    // Misaligned-large-leaf evidence is in low PPN bits above the flags,
    // not in the architectural low ten permission/state bits.
    let lowPpnBits = UInt64(levelFromLeaf) * 9
    let lowPpnMask = ((UInt64(1) << lowPpnBits) - 1) << 10
    guard entry & lowPpnMask == 0 else { return .malformed }
  }
  // PBMT value three is reserved. Bits 58:54 are always reserved; bits
  // 60:59 are software metadata only with machine-wide Svrsw60t59b evidence.
  // Hardware ignores that metadata, so it never changes leaf kind.
  guard (entry >> 61) & 3 != 3,
    RvExtendedPTEMetadataEncoding.highBitsValid(
      entry, extendedSoftwareBits: extendedSoftwareBits)
  else { return .malformed }
  return .leaf
}

/// The write-tracking state of a G-stage data leaf. Tarwin uses the same
/// low architecturally ignored RSW bit as stage one because hardware never
/// interprets it. Device memory, executable memory and global translations
/// are outside dirty-data ownership even though their PTEs carry A/D bits.
public enum Rv64GuestDirtyState: UInt8, Equatable, Sendable {
  case readOnly = 0
  case writableClean = 1
  case writableDirty = 2
}

@_semantics("tarwin.context.any")
private func rv64GuestDirtyTrackableLeaf(
  _ leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool
) -> Bool {
  rv64GuestEntryKind(
    leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits) == .leaf
    && leaf & 0x12 == 0x12
    && leaf & 0x28 == 0
    && (leaf >> 61) & 3 != rvCachePbmt(.device)
}

/// Decode dirty ownership of one G-stage leaf. nil is malformed, unmarked or
/// outside ordinary guest data ownership; it is never silently treated as clean.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyState(
  of leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> Rv64GuestDirtyState? {
  guard rv64GuestDirtyTrackableLeaf(
    leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits),
    leaf & RvPageTableAccessDirty.dirtyTracked != 0
  else { return nil }
  if leaf & 4 == 0 { return .readOnly }
  return leaf & RvPageTableAccessDirty.dirty == 0 ? .writableClean : .writableDirty
}

/// Form the first-publication encoding of a dirty-tracked writable guest
/// leaf. The input must already be a valid writable ordinary data leaf with
/// A set and D and the tracking marker clear. The result arms first-write
/// evidence without fabricating access history.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyTrackingInitialEntry(
  _ leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rv64GuestDirtyTrackableLeaf(
    leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits),
    leaf & 4 != 0,
    leaf & RvPageTableAccessDirty.accessed != 0,
    leaf & (RvPageTableAccessDirty.dirty | RvPageTableAccessDirty.dirtyTracked) == 0
  else { return 0 }
  return leaf | RvPageTableAccessDirty.dirtyTracked
}

/// Adopt an already published writable ordinary data leaf into dirty
/// tracking. Unlike first publication, adoption must not erase existing A/D
/// evidence: a D-set leaf remains conservatively dirty, while a D-clear leaf
/// is clean. The low RSW marker is what changes ownership; the live-edit
/// surface then treats this as a same-frame software-bit update that still
/// requires HFENCE before the new accounting discipline is relied on.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyTrackingAdoptedEntry(
  _ leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rv64GuestDirtyTrackableLeaf(
    leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits),
    leaf & 4 != 0,
    leaf & RvPageTableAccessDirty.dirtyTracked == 0
  else { return 0 }
  return leaf | RvPageTableAccessDirty.dirtyTracked
}

/// A dirty-tracked writable 4 KiB G-stage leaf. Device memory is refused:
/// device writes are not writeback evidence and must not be hidden behind a
/// software accounting path.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyTrackedPageCached(
  _ physical: UInt64,
  cachePolicy: MemoryCachePolicy,
  capabilities: Rv64GuestTranslationCapabilities,
  mode: Rv64GuestTranslationMode
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  var leaf = rv64GuestPageCached(
    physical, read: true, write: true, execute: false,
    cachePolicy: cachePolicy, capabilities: capabilities)
  leaf &= ~RvPageTableAccessDirty.dirty
  return rv64GuestDirtyTrackingInitialEntry(
    leaf,
    levelFromLeaf: 0,
    mode: mode,
    extendedSoftwareBits: capabilities.extendedSoftwareBits)
}

/// A dirty-tracked writable non-NAPOT large G-stage leaf. Dirty evidence is
/// per large translation while it exists; splitting policy belongs to memory
/// composition and cannot infer per-base-page dirtiness from this one bit.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyTrackedLargePageCached(
  _ physical: UInt64,
  cachePolicy: MemoryCachePolicy,
  level: RvLargePageLevel,
  capabilities: Rv64GuestTranslationCapabilities,
  mode: Rv64GuestTranslationMode
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  var leaf = rv64GuestLargePageCached(
    physical, read: true, write: true, execute: false,
    cachePolicy: cachePolicy, level: level, capabilities: capabilities)
  leaf &= ~RvPageTableAccessDirty.dirty
  return rv64GuestDirtyTrackingInitialEntry(
    leaf,
    levelFromLeaf: level.rawValue,
    mode: mode,
    extendedSoftwareBits: capabilities.extendedSoftwareBits)
}

/// A dirty-tracked writable Svnapot 64 KiB G-stage leaf. Every one of the
/// sixteen replicated PTE copies carries the same first-write state because
/// the walker may select any copy.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyTrackedNapot64KiBPageCached(
  _ physical: UInt64,
  cachePolicy: MemoryCachePolicy,
  capabilities: Rv64GuestTranslationCapabilities,
  mode: Rv64GuestTranslationMode
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  var leaf = rv64GuestNapot64KiBPageCached(
    physical, read: true, write: true, execute: false,
    cachePolicy: cachePolicy, capabilities: capabilities)
  leaf &= ~RvPageTableAccessDirty.dirty
  return rv64GuestDirtyTrackingInitialEntry(
    leaf,
    levelFromLeaf: 0,
    mode: mode,
    extendedSoftwareBits: capabilities.extendedSoftwareBits)
}

/// The exact leaf transition produced by a write that is otherwise
/// permitted: accessed and dirty both become one. Zero means malformed,
/// unmarked or non-writable input rather than an invented permission change.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyAfterWriteEntry(
  _ leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard let state = rv64GuestDirtyState(
    of: leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits),
    state == .writableClean || state == .writableDirty
  else { return 0 }
  return leaf | RvPageTableAccessDirty.accessed | RvPageTableAccessDirty.dirty
}

/// Re-arm first-write observation after the hypervisor has consumed dirty
/// evidence. The caller still owes the live-table edit and complete HFENCE
/// before absence of another fault can be interpreted as absence of writes.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyRearmedEntry(
  _ leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rv64GuestDirtyState(
    of: leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits) == .writableDirty,
    leaf & RvPageTableAccessDirty.accessed != 0
  else { return 0 }
  return leaf & ~RvPageTableAccessDirty.dirty
}

/// Withdraw write access while preserving already observed dirty evidence.
@_semantics("tarwin.context.any")
public func rv64GuestDirtySealedReadOnlyEntry(
  _ leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard let state = rv64GuestDirtyState(
    of: leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits),
    state == .writableClean || state == .writableDirty
  else { return 0 }
  return leaf & ~UInt64(4)
}

/// Release dirty-tracking ownership from a clean read-only leaf. A writable
/// or dirty leaf is refused because either state can still lose evidence.
@_semantics("tarwin.context.any")
public func rv64GuestDirtyTrackingReleasedEntry(
  _ leaf: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rv64GuestDirtyState(
    of: leaf,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits) == .readOnly,
    leaf & RvPageTableAccessDirty.dirty == 0
  else { return 0 }
  return leaf & ~RvPageTableAccessDirty.dirtyTracked
}

/// Unpublished x4 root/table storage. The caller owns and pins the contiguous
/// coherent backing at `physical`; the first 16 KiB is the root and every
/// later 4 KiB frame is one lower table. No live replacement or branch-page
/// recycling is provided: a root under construction never aliases active
/// translation memory, and retirement/invalidation remains composition.
@safe
private struct Rv64GuestPrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let mode: Rv64GuestTranslationMode
  let frameCount: Int
  private(set) var usedFrames: Int

  @_semantics("tarwin.context.any")
  var topLevel: UInt8 {
    Rv64GuestTranslationGeometry.topLevel(mode) ?? 0
  }

  @_semantics("tarwin.context.any")
  var tableReservation: Range<UInt64> {
    physicalRoot..<physicalRoot + UInt64(frameCount) * 4096
  }

  // Invariant: The initializer proved the backing is 8-byte aligned, a whole
  // number of 4 KiB frames and at least the 16 KiB root, and that its physical
  // range is representable. Binding and zeroing therefore stays inside the
  // caller-owned pinned backing.
  @_semantics("tarwin.context.any")
  @unsafe init?(
    backing: UnsafeMutableRawBufferPointer,
    physical: UInt64,
    mode: Rv64GuestTranslationMode,
    capabilities: Rv64GuestTranslationCapabilities
  ) {
    guard capabilities.admits(mode),
      let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= Rv64GuestTranslationGeometry.rootBytes,
      backing.count & 4095 == 0,
      physical & 16_383 == 0,
      rv64GuestHostPhysicalRangeValid(
        physical, bytes: UInt64(backing.count), capabilities: capabilities)
    else { return nil }
    unsafe self.words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.mode = mode
    self.frameCount = backing.count / 4096
    self.usedFrames = 4
  }

  @_semantics("tarwin.context.any")
  private func index(_ guestPhysical: UInt64, level: UInt8) -> UInt64 {
    Rv64GuestTranslationGeometry.walkIndex(
      guestPhysical, levelFromLeaf: level, mode: mode) ?? 2048
  }

  /// Decode a branch pointer only as a pointer into this unpublished arena.
  /// Exact reconstruction rejects A/D, software, cache, NAPOT or reserved
  /// noise instead of treating corrupted ownership as a walkable table.
  // Invariant: A successful result is a frame index below `usedFrames`, and
  // `usedFrames <= frameCount`. Every caller combines it with an index below
  // 512 except the root case, whose extra entries still lie in the first four
  // frames, so the resulting word index is inside `words`.
  @_semantics("tarwin.context.any")
  private func childFrame(_ entry: UInt64) -> UInt64? {
    guard entry & 0x3ff == 1 else { return nil }
    let physical = (entry >> 10) << 12
    guard entry == ((physical >> 12) << 10) | 1,
      physical >= physicalRoot + 4 * 4096,
      physical < physicalRoot + UInt64(usedFrames) * 4096,
      physical & 4095 == 0
    else { return nil }
    return (physical - physicalRoot) >> 12
  }

  // Invariant: `table` is zero or a `childFrame` result, both below
  // `frameCount`; level indices are architecturally below 2048 only for the
  // root and below 512 otherwise, so multiplication by 512 stays in `words`.
  @_semantics("tarwin.context.any")
  private func cell(_ table: UInt64, guestPhysical: UInt64, level: UInt8) -> Int {
    Int(table) * 512 + Int(index(guestPhysical, level: level))
  }

  /// Count missing lower tables for one insertion while proving the final
  /// target slot empty. nil means overlap, corrupt path or an impossible level.
  @_semantics("tarwin.context.any")
  private func missingTablesForInsert(guestPhysical: UInt64, targetLevel: UInt8) -> Int? {
    guard targetLevel <= topLevel else { return nil }
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let value = unsafe words[cell(table, guestPhysical: guestPhysical, level: level)]
      if value == 0 { return Int(level - targetLevel) }
      guard let child = childFrame(value), child > table else { return nil }
      table = child
      level -= 1
    }
    return unsafe words[cell(table, guestPhysical: guestPhysical, level: targetLevel)] == 0 ? 0 : nil
  }

  /// Count missing tables for a run of equal-sized leaves, charging each
  /// missing table once through its address prefix. nil when any destination
  /// is occupied or the existing path is corrupt, so insertion is non-mutating
  /// on capacity or overlap refusal.
  @_semantics("tarwin.context.any")
  func missingTablesForRun(guestPhysical: UInt64, count: UInt64, targetLevel: UInt8) -> Int? {
    guard targetLevel < topLevel, count != 0 else { return nil }
    let shift = 12 + UInt64(targetLevel) * 9
    var counted = InlineArray<5, UInt64>(repeating: UInt64.max)
    var missing = 0
    var ordinal: UInt64 = 0
    while ordinal < count {
      let address = guestPhysical &+ (ordinal << shift)
      var table: UInt64 = 0
      var level = topLevel
      var present = true
      while level > targetLevel {
        let value = unsafe words[cell(table, guestPhysical: address, level: level)]
        if value == 0 { present = false; break }
        guard let child = childFrame(value), child > table else { return nil }
        table = child
        level -= 1
      }
      if present {
        guard unsafe words[cell(table, guestPhysical: address, level: targetLevel)] == 0
        else { return nil }
      } else {
        var below = level
        while below > targetLevel {
          let prefix = address >> (12 + UInt64(below) * 9)
          if counted[Int(below)] != prefix {
            counted[Int(below)] = prefix
            missing += 1
          }
          below -= 1
        }
      }
      ordinal += 1
    }
    return missing
  }

  @_semantics("tarwin.context.any")
  var freeTableFrames: Int { frameCount - usedFrames }

  /// Follow or allocate the branch chain to the parent of `targetLevel`.
  /// Allocation happens only after the caller's preflight proved capacity;
  /// the check remains because corruption or misuse must never write outside
  // the caller-owned arena.
  @_semantics("tarwin.context.any")
  private mutating func ensureParentTable(guestPhysical: UInt64, targetLevel: UInt8) -> UInt64? {
    guard targetLevel <= topLevel else { return nil }
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let entry = cell(table, guestPhysical: guestPhysical, level: level)
      let value = unsafe words[entry]
      if value != 0 {
        guard let child = childFrame(value), child > table else { return nil }
        table = child
      } else {
        guard usedFrames < frameCount else { return nil }
        table = UInt64(usedFrames)
        usedFrames += 1
        let childPhysical = physicalRoot + table * 4096
        unsafe words[entry] = ((childPhysical >> 12) << 10) | 1
      }
      level -= 1
    }
    return table
  }

  /// Publish one leaf after full non-mutating preflight. The leaf encoding
  /// itself is validated as architectural for its target level before the
  /// store; no partial path is published on refusal.
  @_semantics("tarwin.context.any")
  mutating func insert(
    guestPhysical: UInt64,
    physical: UInt64,
    leaf: UInt64,
    targetLevel: UInt8,
    capabilities: Rv64GuestTranslationCapabilities
  ) -> Bool {
    guard guestPhysical & 4095 == 0,
      rv64GuestEntryKind(
      leaf,
      levelFromLeaf: targetLevel,
      mode: mode,
      extendedSoftwareBits: capabilities.extendedSoftwareBits) == .leaf,
      let missing = missingTablesForInsert(guestPhysical: guestPhysical, targetLevel: targetLevel),
      missing <= freeTableFrames
    else { return false }
    let leafBytes = UInt64(1) << (12 + UInt64(targetLevel) * 9)
    guard physical <= UInt64.max - (leafBytes - 1),
      !(physical..<physical + leafBytes).overlaps(tableReservation),
      rv64GuestHostPhysicalRangeValid(physical, bytes: leafBytes, capabilities: capabilities),
      let table = ensureParentTable(guestPhysical: guestPhysical, targetLevel: targetLevel)
    else { return false }
    let entry = cell(table, guestPhysical: guestPhysical, level: targetLevel)
    guard unsafe words[entry] == 0 else { return false }
    unsafe words[entry] = leaf
    return true
  }

  /// Prove that all sixteen slots of one aligned NAPOT group are empty
  /// before any branch allocation. A missing path means the final table itself
  /// is absent and therefore empty; nil cell evidence is corruption, not absence.
  @_semantics("tarwin.context.any")
  func napotSlotsEmpty(guestPhysical: UInt64) -> Bool {
    guard let first = leafCell(guestPhysical: guestPhysical, targetLevel: 0) else { return false }
    if first == -1 { return true }
    let wordCount = unsafe words.count
    guard first & 15 == 0, first + 15 < wordCount else { return false }
    for offset in 0..<16 where unsafe words[first + offset] != 0 { return false }
    return true
  }

  /// Publish a contiguous run of final-level leaves whose physical page
  /// number advances with the guest page number. The public wrapper has
  /// already validated the whole host and guest range and preflighted every
  /// destination; this method performs one structural preflight itself as a
  // corruption boundary and never widens permissions while filling the run.
  @_semantics("tarwin.context.any")
  mutating func insertBaseRun(
    guestPhysical: UInt64,
    physical: UInt64,
    count: UInt64,
    firstLeaf: UInt64,
    capabilities: Rv64GuestTranslationCapabilities
  ) -> Bool {
    guard count != 0, count <= UInt64.max / 4096,
      rv64GuestEntryKind(
      firstLeaf,
      levelFromLeaf: 0,
      mode: mode,
      extendedSoftwareBits: capabilities.extendedSoftwareBits) == .leaf,
      let missing = missingTablesForRun(
        guestPhysical: guestPhysical, count: count, targetLevel: 0),
      missing <= freeTableFrames,
      rv64GuestHostPhysicalRangeValid(
        physical, bytes: count * 4096, capabilities: capabilities),
      physical <= UInt64.max - (count - 1) * 4096,
      !(physical..<physical + count * 4096).overlaps(tableReservation)
    else { return false }

    var ordinal: UInt64 = 0
    while ordinal < count {
      let address = guestPhysical + ordinal * 4096
      guard let table = ensureParentTable(guestPhysical: address, targetLevel: 0)
      else {
        // Allocation preflight made this path impossible for well-formed
        // input. If corrupted memory still makes it happen, remove every
        // translation this call published before refusing; empty private
        // branch frames remain ownership state but are architecturally absent.
        var rollback: UInt64 = 0
        while rollback < ordinal {
          let rollbackAddress = guestPhysical + rollback * 4096
          if let entry = leafCell(guestPhysical: rollbackAddress), entry >= 0 {
            unsafe words[entry] = 0
          }
          rollback += 1
        }
        return false
      }
      let entry = cell(table, guestPhysical: address, level: 0)
      guard unsafe words[entry] == 0 else {
        var rollback: UInt64 = 0
        while rollback < ordinal {
          let rollbackAddress = guestPhysical + rollback * 4096
          if let rollbackCell = leafCell(guestPhysical: rollbackAddress), rollbackCell >= 0 {
            unsafe words[rollbackCell] = 0
          }
          rollback += 1
        }
        return false
      }
      unsafe words[entry] = firstLeaf + (ordinal << 10)
      ordinal += 1
    }
    return true
  }

  /// Publish all sixteen architectural copies of one 64 KiB Svnapot leaf.
  /// Alignment keeps the copies in one final-level table page.
  @_semantics("tarwin.context.any")
  mutating func insertNapot64KiB(
    guestPhysical: UInt64,
    physical: UInt64,
    leaf: UInt64,
    capabilities: Rv64GuestTranslationCapabilities
  ) -> Bool {
    guard capabilities.svnapot,
      guestPhysical & 65_535 == 0,
      rv64GuestEntryKind(
      leaf,
      levelFromLeaf: 0,
      mode: mode,
      extendedSoftwareBits: capabilities.extendedSoftwareBits) == .leaf,
      leaf & (UInt64(1) << 63) != 0,
      let missing = missingTablesForInsert(guestPhysical: guestPhysical, targetLevel: 0),
      missing <= freeTableFrames,
      napotSlotsEmpty(guestPhysical: guestPhysical)
    else { return false }
    guard physical <= UInt64.max - 65_535,
      !(physical..<physical + 65_536).overlaps(tableReservation),
      rv64GuestHostPhysicalRangeValid(physical, bytes: 65_536, capabilities: capabilities),
      let table = ensureParentTable(guestPhysical: guestPhysical, targetLevel: 0)
    else { return false }
    let first = cell(table, guestPhysical: guestPhysical, level: 0)
    let wordCount = unsafe words.count
    guard first & 15 == 0, first + 15 < wordCount else { return false }
    for offset in 0..<16 where unsafe words[first + offset] != 0 { return false }
    for offset in 0..<16 { unsafe words[first + offset] = leaf }
    return true
  }

  /// Locate one target slot through the branch walk. nil means corrupt;
  /// `-1` means architecturally absent. A large leaf above the target is
  /// malformed input to this unpublished builder rather than a base-page absence.
  @_semantics("tarwin.context.any")
  func leafCell(guestPhysical: UInt64, targetLevel: UInt8 = 0) -> Int? {
    guard targetLevel <= topLevel else { return nil }
    var table: UInt64 = 0
    var level = topLevel
    while level > targetLevel {
      let link = unsafe words[cell(table, guestPhysical: guestPhysical, level: level)]
      if link == 0 { return -1 }
      guard let child = childFrame(link), child > table else { return nil }
      table = child
      level -= 1
    }
    return cell(table, guestPhysical: guestPhysical, level: targetLevel)
  }

  @_semantics("tarwin.context.any")
  func leafValue(guestPhysical: UInt64, targetLevel: UInt8 = 0) -> UInt64? {
    guard guestPhysical & 4095 == 0,
      let cell = leafCell(guestPhysical: guestPhysical, targetLevel: targetLevel), cell >= 0,
      unsafe words[cell] != 0
    else { return nil }
    return unsafe words[cell]
  }

  @_semantics("tarwin.context.any")
  func rootEntry(_ index: UInt16) -> UInt64? {
    guard index < 2048 else { return nil }
    return unsafe words[Int(index)]
  }

  /// Whether any root entry is occupied. The root is architecturally fixed
  /// at 2,048 entries, so this completion check is constant-work even for the
  /// widest x4 mode and does not scan lower tables.
  @_semantics("tarwin.context.any")
  func hasMappings() -> Bool {
    for index in 0..<2048 where unsafe words[index] != 0 { return true }
    return false
  }

  /// Detach one aligned 64 KiB NAPOT object after proving all sixteen slots
  /// are occupied by one identical architectural encoding. Divergent copies
  /// are corruption evidence, not a request to remove a partial object.
  @_semantics("tarwin.context.any")
  mutating func detachNapot64KiB(guestPhysical: UInt64) -> Bool {
    guard guestPhysical & 65_535 == 0,
      let first = leafCell(guestPhysical: guestPhysical, targetLevel: 0), first >= 0
    else { return false }
    let wordCount = unsafe words.count
    guard first & 15 == 0, first + 15 < wordCount else { return false }
    let value = unsafe words[first]
    guard value != 0, value & (UInt64(1) << 63) != 0 else { return false }
    for offset in 0..<16 where unsafe words[first + offset] != value { return false }
    for offset in 0..<16 { unsafe words[first + offset] = 0 }
    return true
  }

  /// Detach a contiguous run of final-level base-page leaves after proving
  /// every destination first. Large leaves are intentionally not base-page
  /// aliases here: memory composition must detach them at their recorded level.
  @_semantics("tarwin.context.any")
  mutating func detachBaseRun(guestPhysical: UInt64, count: UInt64) -> Bool {
    guard count != 0, count <= UInt64.max / 4096 else { return false }
    var ordinal: UInt64 = 0
    while ordinal < count {
      let address = guestPhysical + ordinal * 4096
      guard let entry = leafCell(guestPhysical: address, targetLevel: 0), entry >= 0,
        unsafe words[entry] != 0
      else { return false }
      ordinal += 1
    }
    ordinal = 0
    while ordinal < count {
      let address = guestPhysical + ordinal * 4096
      // The first pass proved exactly these occupied cells through unchanged
      // private tables; this type is not concurrent, so no intervening writer
      // can invalidate the proof before this bounded second pass.
      if let entry = leafCell(guestPhysical: address, targetLevel: 0), entry >= 0 {
        unsafe words[entry] = 0
      }
      ordinal += 1
    }
    return true
  }

  /// Detach one target leaf after proving the path and occupied slot. This
  /// two-pass shape is all-or-nothing for single mappings and intentionally
  /// performs no branch recycling: walkers may retain branch references until
  /// the owning VMID is quiescent and invalidated.
  @_semantics("tarwin.context.any")
  mutating func detach(guestPhysical: UInt64, targetLevel: UInt8 = 0) -> Bool {
    guard let cell = leafCell(guestPhysical: guestPhysical, targetLevel: targetLevel), cell >= 0,
      unsafe words[cell] != 0
    else { return false }
    unsafe words[cell] = 0
    return true
  }
}

/// A vm-private guest-physical translation root under construction.
///
/// The writer is move-only and cannot be copied because table memory is an
/// ownership boundary. The backing must remain pinned until every vCPU and
/// device walker using the finished root has stopped and the composition has
/// executed the complete invalidation sequence. This type deliberately does
/// not publish `hgatp`; it constructs architectural memory only.
public struct Rv64GuestTranslation: ~Copyable {
  private var root: Rv64GuestPrivateRoot
  public let mode: Rv64GuestTranslationMode
  public let capabilities: Rv64GuestTranslationCapabilities

  @_semantics("tarwin.context.any")
  public var physicalRoot: UInt64 { root.physicalRoot }
  @_semantics("tarwin.context.any")
  public var usedFrames: Int { root.usedFrames }
  @_semantics("tarwin.context.any")
  public var tableReservation: Range<UInt64> { root.tableReservation }
  @_semantics("tarwin.context.any")
  public var freeTableFrames: Int { root.freeTableFrames }

  // Invariant: Passes caller backing to the private root's `@unsafe`
  // initializer, which validates alignment, root geometry, mode evidence and
  // physical ownership facts. The caller of this `@unsafe` initializer
  // vouches the backing is pinned, exclusively owned and physically at
  // `physical` for the whole lifetime of every root built in it.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer,
    physical: UInt64,
    mode: Rv64GuestTranslationMode,
    capabilities: Rv64GuestTranslationCapabilities
  ) {
    guard let root = unsafe Rv64GuestPrivateRoot(
      backing: backing, physical: physical, mode: mode, capabilities: capabilities)
    else { return nil }
    self.root = root
    self.mode = mode
    self.capabilities = capabilities
  }

  @_semantics("tarwin.context.any")
  private func guestRangeValid(_ guestPhysical: UInt64, bytes: UInt64) -> Bool {
    rv64GuestPhysicalRangeValid(guestPhysical, bytes: bytes, mode: mode)
  }

  /// Insert one 4 KiB ordinary guest memory leaf. Read/write/execute is the
  /// virtual machine's permission contract, except that write-without-read
  /// is architecturally reserved and never encodable.
  @_semantics("tarwin.context.any")
  public mutating func insertCached(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool,
    cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard guestRangeValid(guestPhysical, bytes: 4096), guestPhysical & 4095 == 0,
      physical & 4095 == 0
    else { return false }
    let leaf = rv64GuestPageCached(
      physical, read: read, write: write, execute: execute,
      cachePolicy: cachePolicy, capabilities: capabilities)
    guard leaf != 0 else { return false }
    return root.insert(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      targetLevel: 0, capabilities: capabilities)
  }

  /// Write-back form of `insertCached`.
  @_semantics("tarwin.context.any")
  public mutating func insert(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool
  ) -> Bool {
    insertCached(
      guestPhysical: guestPhysical, physical: physical, read: read,
      write: write, execute: execute, cachePolicy: .writeBack)
  }

  /// Insert one ordinary 4 KiB guest leaf carrying Svrsw60t59b metadata.
  /// This is a separate publication operation rather than a boolean on the
  /// permission encoder because metadata is an ownership payload: it is
  /// accepted only when machine-wide capabilities already prove the
  /// extension, and even a nominal clear value cannot be published without
  /// that proof. The encoded metadata changes no translation, permission,
  /// cache or accounting bit interpreted by hardware.
  @_semantics("tarwin.context.any")
  public mutating func insertCachedWithExtendedMetadata(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool,
    cachePolicy: MemoryCachePolicy,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    guard capabilities.extendedSoftwareBits,
      guestRangeValid(guestPhysical, bytes: 4096), guestPhysical & 4095 == 0,
      physical & 4095 == 0
    else { return false }
    let plain = rv64GuestPageCached(
      physical, read: read, write: write, execute: execute,
      cachePolicy: cachePolicy, capabilities: capabilities)
    guard plain != 0,
      let leaf = rvExtendedPTEMetadataWrite(
        metadata, into: plain, extendedSoftwareBits: true)
    else { return false }
    return root.insert(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      targetLevel: 0, capabilities: capabilities)
  }

  /// Write-back form of `insertCachedWithExtendedMetadata`.
  @_semantics("tarwin.context.any")
  public mutating func insertWithExtendedMetadata(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    insertCachedWithExtendedMetadata(
      guestPhysical: guestPhysical, physical: physical, read: read,
      write: write, execute: execute, cachePolicy: .writeBack, metadata: metadata)
  }

  /// Insert a contiguous ordinary guest-memory range as final-level pages.
  /// This is the hypervisor's normal RAM population primitive: both ends are
  /// page aligned, byte count is nonzero and page-granular, host physical
  /// addresses advance exactly with guest addresses, every destination is
  /// preflighted before the first store, and refusal publishes no mapping.
  /// The operation is linear in the number of architectural leaves because
  /// every PTE must exist; table allocation itself is charged once per run.
  @_semantics("tarwin.context.any")
  public mutating func insertRangeCached(
    guestPhysical: UInt64,
    physical: UInt64,
    bytes: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool,
    cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard bytes != 0, bytes & 4095 == 0,
      guestPhysical & 4095 == 0, physical & 4095 == 0,
      guestRangeValid(guestPhysical, bytes: bytes),
      rv64GuestHostPhysicalRangeValid(
        physical, bytes: bytes, capabilities: capabilities),
      physical <= UInt64.max - (bytes - 1),
      !(physical..<physical + bytes).overlaps(tableReservation)
    else { return false }
    let firstLeaf = rv64GuestPageCached(
      physical, read: read, write: write, execute: execute,
      cachePolicy: cachePolicy, capabilities: capabilities)
    guard firstLeaf != 0 else { return false }
    return root.insertBaseRun(
      guestPhysical: guestPhysical, physical: physical, count: bytes >> 12,
      firstLeaf: firstLeaf, capabilities: capabilities)
  }

  /// Write-back form of `insertRangeCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertRange(
    guestPhysical: UInt64,
    physical: UInt64,
    bytes: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool
  ) -> Bool {
    insertRangeCached(
      guestPhysical: guestPhysical, physical: physical, bytes: bytes,
      read: read, write: write, execute: execute, cachePolicy: .writeBack)
  }

  /// Insert a contiguous device-memory range. Every leaf is read-capable,
  /// non-executable and PBMT=IO; write controls whether device stores are
  /// permitted. Dirty tracking is deliberately unavailable for this class.
  @_semantics("tarwin.context.any")
  public mutating func insertDeviceRange(
    guestPhysical: UInt64,
    physical: UInt64,
    bytes: UInt64,
    write: Bool
  ) -> Bool {
    insertRangeCached(
      guestPhysical: guestPhysical, physical: physical, bytes: bytes,
      read: true, write: write, execute: false, cachePolicy: .device)
  }

  /// Insert one naturally aligned non-NAPOT large leaf. Levels above the
  /// selected mode's top level are refused rather than truncated.
  @_semantics("tarwin.context.any")
  public mutating func insertLargeCached(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool,
    cachePolicy: MemoryCachePolicy,
    level: RvLargePageLevel
  ) -> Bool {
    let size = level.bytes
    guard guestRangeValid(guestPhysical, bytes: size),
      guestPhysical & (size - 1) == 0,
      physical & (size - 1) == 0,
      level.rawValue <= (Rv64GuestTranslationGeometry.topLevel(mode) ?? 0)
    else { return false }
    let leaf = rv64GuestLargePageCached(
      physical, read: read, write: write, execute: execute,
      cachePolicy: cachePolicy, level: level, capabilities: capabilities)
    guard leaf != 0 else { return false }
    return root.insert(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      targetLevel: level.rawValue, capabilities: capabilities)
  }

  /// Write-back form of `insertLargeCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertLarge(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool,
    level: RvLargePageLevel
  ) -> Bool {
    insertLargeCached(
      guestPhysical: guestPhysical, physical: physical, read: read,
      write: write, execute: execute, cachePolicy: .writeBack, level: level)
  }

  /// Insert one Svnapot 64 KiB translation as sixteen identical final-level
  /// PTEs. This is one architectural translation, not sixteen independent
  /// 4 KiB mappings; later live edits must preserve the replication rule.
  @_semantics("tarwin.context.any")
  public mutating func insertNapot64KiBCached(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool,
    cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard guestRangeValid(guestPhysical, bytes: 65_536),
      guestPhysical & 65_535 == 0,
      physical & 65_535 == 0
    else { return false }
    let leaf = rv64GuestNapot64KiBPageCached(
      physical, read: read, write: write, execute: execute,
      cachePolicy: cachePolicy, capabilities: capabilities)
    guard leaf != 0 else { return false }
    return root.insertNapot64KiB(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      capabilities: capabilities)
  }

  /// Write-back form of `insertNapot64KiBCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertNapot64KiB(
    guestPhysical: UInt64,
    physical: UInt64,
    read: Bool,
    write: Bool,
    execute: Bool
  ) -> Bool {
    insertNapot64KiBCached(
      guestPhysical: guestPhysical, physical: physical, read: read,
      write: write, execute: execute, cachePolicy: .writeBack)
  }

  /// Insert one dirty-tracked writable 4 KiB ordinary data leaf.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedCached(
    guestPhysical: UInt64,
    physical: UInt64,
    cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard guestRangeValid(guestPhysical, bytes: 4096), guestPhysical & 4095 == 0,
      physical & 4095 == 0
    else { return false }
    let leaf = rv64GuestDirtyTrackedPageCached(
      physical, cachePolicy: cachePolicy, capabilities: capabilities, mode: mode)
    guard leaf != 0 else { return false }
    return root.insert(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      targetLevel: 0, capabilities: capabilities)
  }

  /// Write-back form of `insertDirtyTrackedCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTracked(guestPhysical: UInt64, physical: UInt64) -> Bool {
    insertDirtyTrackedCached(
      guestPhysical: guestPhysical, physical: physical, cachePolicy: .writeBack)
  }

  /// Insert one dirty-tracked writable 4 KiB guest leaf carrying
  /// Svrsw60t59b metadata. First-write accounting and metadata ownership are
  /// independent: the low RSW marker remains Tarwin's dirty-tracking evidence
  /// while bits 60:59 remain opaque composition payload. Both are preserved
  /// exactly through the A/D transitions.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedCachedWithExtendedMetadata(
    guestPhysical: UInt64,
    physical: UInt64,
    cachePolicy: MemoryCachePolicy,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    guard capabilities.extendedSoftwareBits,
      guestRangeValid(guestPhysical, bytes: 4096), guestPhysical & 4095 == 0,
      physical & 4095 == 0
    else { return false }
    let plain = rv64GuestDirtyTrackedPageCached(
      physical, cachePolicy: cachePolicy, capabilities: capabilities, mode: mode)
    guard plain != 0,
      let leaf = rvExtendedPTEMetadataWrite(
        metadata, into: plain, extendedSoftwareBits: true)
    else { return false }
    return root.insert(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      targetLevel: 0, capabilities: capabilities)
  }

  /// Write-back form of `insertDirtyTrackedCachedWithExtendedMetadata`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedWithExtendedMetadata(
    guestPhysical: UInt64,
    physical: UInt64,
    metadata: RvExtendedPTEMetadata
  ) -> Bool {
    insertDirtyTrackedCachedWithExtendedMetadata(
      guestPhysical: guestPhysical, physical: physical,
      cachePolicy: .writeBack, metadata: metadata)
  }

  /// Insert one dirty-tracked writable non-NAPOT large leaf.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedLargeCached(
    guestPhysical: UInt64,
    physical: UInt64,
    cachePolicy: MemoryCachePolicy,
    level: RvLargePageLevel
  ) -> Bool {
    let size = level.bytes
    guard guestRangeValid(guestPhysical, bytes: size),
      guestPhysical & (size - 1) == 0,
      physical & (size - 1) == 0,
      level.rawValue <= (Rv64GuestTranslationGeometry.topLevel(mode) ?? 0)
    else { return false }
    let leaf = rv64GuestDirtyTrackedLargePageCached(
      physical, cachePolicy: cachePolicy, level: level,
      capabilities: capabilities, mode: mode)
    guard leaf != 0 else { return false }
    return root.insert(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      targetLevel: level.rawValue, capabilities: capabilities)
  }

  /// Write-back form of `insertDirtyTrackedLargeCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedLarge(
    guestPhysical: UInt64,
    physical: UInt64,
    level: RvLargePageLevel
  ) -> Bool {
    insertDirtyTrackedLargeCached(
      guestPhysical: guestPhysical, physical: physical,
      cachePolicy: .writeBack, level: level)
  }

  /// Insert one dirty-tracked writable Svnapot 64 KiB translation, replicated
  /// in every architectural PTE slot with identical first-write state.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedNapot64KiBCached(
    guestPhysical: UInt64,
    physical: UInt64,
    cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard guestRangeValid(guestPhysical, bytes: 65_536),
      guestPhysical & 65_535 == 0,
      physical & 65_535 == 0
    else { return false }
    let leaf = rv64GuestDirtyTrackedNapot64KiBPageCached(
      physical, cachePolicy: cachePolicy, capabilities: capabilities, mode: mode)
    guard leaf != 0 else { return false }
    return root.insertNapot64KiB(
      guestPhysical: guestPhysical, physical: physical, leaf: leaf,
      capabilities: capabilities)
  }

  /// Write-back form of `insertDirtyTrackedNapot64KiBCached`.
  @_semantics("tarwin.context.any")
  public mutating func insertDirtyTrackedNapot64KiB(
    guestPhysical: UInt64,
    physical: UInt64
  ) -> Bool {
    insertDirtyTrackedNapot64KiBCached(
      guestPhysical: guestPhysical, physical: physical, cachePolicy: .writeBack)
  }

  /// Insert one non-executable device-memory leaf with PBMT=IO. Guest device
  /// mappings are explicit because their ordering model is not ordinary RAM
  /// and they are outside dirty-data ownership.
  @_semantics("tarwin.context.any")
  public mutating func insertDevice(
    guestPhysical: UInt64,
    physical: UInt64,
    write: Bool
  ) -> Bool {
    insertCached(
      guestPhysical: guestPhysical, physical: physical,
      read: true, write: write, execute: false, cachePolicy: .device)
  }

  /// Read one final-level leaf back through the walk for composition audit.
  /// nil means absent, corrupt or beneath a large translation; use
  /// `largeLeaf` with the composition's recorded level for a large mapping.
  @_semantics("tarwin.context.any")
  public func leaf(_ guestPhysical: UInt64) -> UInt64? {
    root.leafValue(guestPhysical: guestPhysical)
  }

  /// Read a large leaf at its architectural parent level.
  @_semantics("tarwin.context.any")
  public func largeLeaf(_ guestPhysical: UInt64, level: RvLargePageLevel) -> UInt64? {
    guard let leaf = root.leafValue(
      guestPhysical: guestPhysical, targetLevel: level.rawValue),
      rv64GuestEntryKind(
        leaf,
        levelFromLeaf: level.rawValue,
        mode: mode,
        extendedSoftwareBits: capabilities.extendedSoftwareBits) == .leaf
    else { return nil }
    return leaf
  }

  /// Audit one root entry. Root indices are eleven bits in every x4 mode;
  /// the address width decides which of them can ever be nonzero for a valid
  /// guest-physical input, but all 2,048 entries physically exist.
  @_semantics("tarwin.context.any")
  public func rootEntry(_ index: UInt16) -> UInt64? {
    root.rootEntry(index)
  }

  /// Detach one final-level translation. This removes the leaf only; branch
  /// frames are deliberately retained because walker lifetimes and HFENCE
  /// completion are composition evidence. False leaves every word untouched.
  @_semantics("tarwin.context.any")
  public mutating func detach(guestPhysical: UInt64) -> Bool {
    root.detach(guestPhysical: guestPhysical)
  }

  /// Detach one aligned 64 KiB NAPOT translation as one architectural
  /// object. All sixteen replicated entries are proved identical before the
  /// first clear; a partial or divergent group is corruption evidence and is
  /// left untouched for diagnosis rather than silently normalized.
  @_semantics("tarwin.context.any")
  public mutating func detachNapot64KiB(guestPhysical: UInt64) -> Bool {
    guard guestRangeValid(guestPhysical, bytes: 65_536) else { return false }
    return root.detachNapot64KiB(guestPhysical: guestPhysical)
  }

  /// Detach a contiguous final-level base-page range. Every page in the
  /// closed byte interval must currently have its own occupied leaf; large
  /// and NAPOT translations are different architectural objects and must be
  /// detached through their owning shape. The two-pass implementation proves
  /// the whole range before the first clear, so refusal removes nothing.
  @_semantics("tarwin.context.any")
  public mutating func detachRange(guestPhysical: UInt64, bytes: UInt64) -> Bool {
    guard bytes != 0, bytes & 4095 == 0, guestPhysical & 4095 == 0,
      guestRangeValid(guestPhysical, bytes: bytes)
    else { return false }
    return root.detachBaseRun(guestPhysical: guestPhysical, count: bytes >> 12)
  }

  /// Detach one large translation at its recorded architectural level.
  @_semantics("tarwin.context.any")
  public mutating func detachLarge(guestPhysical: UInt64, level: RvLargePageLevel) -> Bool {
    root.detach(guestPhysical: guestPhysical, targetLevel: level.rawValue)
  }

  /// Consume the builder and return the root facts needed to construct a
  /// validated `hgatp` value. The backing itself remains caller-owned.
  @_semantics("tarwin.context.any")
  public consuming func finish() -> Rv64FinishedGuestTranslationRoot? {
    guard root.hasMappings() else { return nil }
    return Rv64FinishedGuestTranslationRoot(physical: physicalRoot, mode: mode)
  }
}

/// Physical root facts of one finished x4 translation. VMID assignment and
/// exact publication are separate hypervisor operations.
public struct Rv64FinishedGuestTranslationRoot: Equatable, Sendable {
  public let physical: UInt64
  public let mode: Rv64GuestTranslationMode

  @_semantics("tarwin.context.any")
  public init(physical: UInt64, mode: Rv64GuestTranslationMode) {
    self.physical = physical
    self.mode = mode
  }

  /// Construct the exact `hgatp` translation control for this root and VMID
  /// when the machine capabilities admit it. Bare is never synthesized from
  /// a translated root; the result is nil on malformed mode, alignment,
  /// physical-width or VMID evidence.
  @_semantics("tarwin.context.any")
  public func hgatp(
    vmid: UInt16,
    capabilities: Rv64HypervisorExecutionCapabilities
  ) -> UInt64? {
    rv64HGATPValue(
      mode: mode, rootPhysical: physical, vmid: vmid, capabilities: capabilities)
  }
}
