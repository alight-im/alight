import KCore

/// Architectural accessed and dirty bits of an Sv48/Sv57 leaf PTE.
///
/// Tarwin uses these bits as memory-management evidence, never as permission
/// bits in their own right. With Svade active a hart raises the access's
/// page fault when a needed bit is clear; with Svadu enabled the walker
/// performs the same transition atomically in memory. The two mechanisms
/// therefore have one architectural state machine, which this file pins down
/// for software republication, dirty tracking, aging and Svadu admission.
public enum RvPageTableAccessDirty {
  /// PTE bit 6: the translation has been read, written or fetched since the
  /// bit was last cleared.
  public static let accessed: UInt64 = 1 << 6
  /// PTE bit 7: the translation has been written since the bit was last
  /// cleared. A write never sets this without also being access evidence.
  public static let dirty: UInt64 = 1 << 7
  /// PTE bit 8, the low RSW bit, in Tarwin's encoding: the memory manager
  /// owns this writable-or-formerly-writable leaf for dirty tracking. The
  /// architecture requires implementations to ignore RSW, so hardware never
  /// confuses the marker with a permission, and software never has to infer
  /// tracking ownership from D clear (a state untracked writable leaves also
  /// reach after their first access).
  public static let dirtyTracked: UInt64 = 1 << 8
}

/// The interpretation of one ordinary user leaf for write tracking.
///
/// Tarwin uses the low architecturally ignored RSW bit as its explicit
/// tracked marker. RISC-V itself cannot distinguish a tracked writable-clean
/// leaf from an untracked writable leaf whose A bit has since been set:
/// both are W=1/A=1/D=0. The marker is therefore ownership evidence, not an
/// architecture permission. This decoder does not infer dirty ownership for
/// unmarked leaves, device memory, shadow-stack memory, global leaves or
/// non-leaf entries.
public enum RvDirtyTrackingState: UInt8, Equatable, Sendable {
  /// The leaf grants no write access. Its dirty bit is historical evidence,
  /// not a writable-clean encoding.
  case readOnly = 0
  /// Writable, with dirty clear. Under Svade the next write takes a store
  /// page fault; under enabled Svadu the walker sets dirty atomically.
  case writableClean = 1
  /// Writable and dirty. The write evidence remains until software consumes
  /// it and re-arms the leaf.
  case writableDirty = 2
}

/// Whether the machine updates accessed and dirty state in the walker or
/// raises the Svade page fault for software to do so.
public enum RvAccessDirtyUpdateMode: UInt8, Equatable, Sendable {
  /// Svade behavior: a needed A/D update faults. Software validates the
  /// access, makes the exact transition in the leaf and invalidates before
  /// resuming the instruction.
  case softwareFaults = 0
  /// Svadu behavior with ADUE enabled: the walker atomically performs the
  /// architected compare-and-update and the access completes without an
  /// accounting fault.
  case hardware = 1
}

/// Machine-environment configuration bit ADUE, bit 61 of both `menvcfg`
/// and `henvcfg` in their architectural layouts.
public enum RvEnvironmentConfigurationBit {
  public static let accessDirtyUpdateEnable: UInt64 = 1 << 61
}

/// Decode the S-mode accessed/dirty update regime from firmware's exact
/// `menvcfg` evidence and the machine-wide Svadu feature fact.
///
/// ADUE is read-only zero when Svadu is absent. A nonzero ADUE bit without
/// Svadu evidence is therefore malformed firmware state, not an invented
/// hardware capability, and this function returns nil. With Svadu evidence,
/// ADUE=1 selects hardware updating; ADUE=0 selects the architected Svade
/// fallback. Firmware owns the machine-mode write and the mandatory
/// `sfence.vma` after changing ADUE; the supervisor composition consumes the
/// resulting evidence here and must not pretend it programmed the bit.
@_semantics("tarwin.context.any")
public func rvAccessDirtyUpdateMode(menvcfg: UInt64, svadu: Bool) -> RvAccessDirtyUpdateMode? {
  let bit = menvcfg & RvEnvironmentConfigurationBit.accessDirtyUpdateEnable != 0
  if bit && !svadu { return nil }
  return bit ? .hardware : .softwareFaults
}

/// Whether `leaf` is a valid user data leaf whose dirty state Tarwin may
/// interpret. The leaf must be readable, non-executable, non-global user
/// memory. This excludes the write-without-read shadow-stack encoding and
/// device memory, whose accesses are not ordinary dirty data even though
/// their PTEs architecturally carry A/D bits.
@_semantics("tarwin.context.any")
private func rvDirtyTrackableLeaf(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool
) -> Bool {
  rvEntryKind(
    leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits) == .leaf
    && leaf & 0x12 == 0x12  // user and readable
    && leaf & 0x28 == 0  // neither executable nor global
    && (leaf >> 61) & 3 != rvCachePbmt(.device)
}

/// Whether `leaf` carries architectural access evidence. nil is not a valid
/// leaf at `level` in the selected mode; true/false is exactly the A bit for
/// every leaf kind, including executable, device and shadow-stack memory.
@_semantics("tarwin.context.any")
public func rvLeafAccessEvidence(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> Bool? {
  guard rvEntryKind(
    leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits) == .leaf else { return nil }
  return leaf & RvPageTableAccessDirty.accessed != 0
}

/// Whether `leaf` carries architectural write evidence. nil is not a valid
/// leaf at `level`; true/false is exactly the D bit. The bit is evidence
/// even on a leaf whose W has since been cleared, which is why dirty state
/// survives protection downgrade until writeback consumes it.
@_semantics("tarwin.context.any")
public func rvLeafDirtyEvidence(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> Bool? {
  guard rvEntryKind(
    leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits) == .leaf else { return nil }
  return leaf & RvPageTableAccessDirty.dirty != 0
}

/// Age `leaf` by clearing accessed while preserving dirty evidence and every
/// permission, cache, identity and software bit.
///
/// Only a valid leaf with A set is accepted; zero is refusal rather than an
/// encoding. On an Svade machine the next access faults and is republished
/// through `rvAccessDirtyFaultTransition`; on enabled Svadu the walker sets
/// A again without a fault. Either way, the entry store is a live leaf edit
/// and must complete the ordinary invalidation before the absence of a
/// fault can be interpreted as no access.
@_semantics("tarwin.context.any")
public func rvAccessAgeClearedEntry(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rvEntryKind(
    leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits) == .leaf,
    leaf & RvPageTableAccessDirty.accessed != 0
  else { return 0 }
  return leaf & ~RvPageTableAccessDirty.accessed
}

/// Decode the write-tracking state of `leaf` at `level`.
///
/// nil is malformed or outside the ownership domain: a reserved encoding, a
/// table pointer, an unmarked leaf, a global or executable leaf,
/// shadow-stack memory, or device memory. A marked writable leaf with D
/// clear is `.writableClean`; a marked read-only leaf is former writable
/// ownership whose D bit may still be writeback evidence.
@_semantics("tarwin.context.any")
public func rvDirtyTrackingState(
  of leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> RvDirtyTrackingState? {
  guard rvDirtyTrackableLeaf(
    leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits),
    leaf & RvPageTableAccessDirty.dirtyTracked != 0
  else { return nil }
  if leaf & 4 == 0 { return .readOnly }
  return leaf & RvPageTableAccessDirty.dirty == 0 ? .writableClean : .writableDirty
}

/// Form the first-publication encoding of a dirty-tracked writable leaf.
///
/// The input must be the architecture's untouched writable user-leaf
/// encoding with accessed, dirty and Tarwin's RSW tracking marker clear, as
/// emitted by
/// `rvUserPageCached`, `rvUserLargePageCached` or
/// `rvUserNapot64KiBPageCached`. The result sets accessed and leaves dirty
/// clear and the software dirty-tracking marker set: reads proceed without
/// an accounting fault, while the first write is observed by Svade or Svadu
/// exactly once. Refusal returns zero; in
/// particular an already accessed or dirty leaf is never retroactively
/// declared clean because earlier access evidence cannot be erased.
@_semantics("tarwin.context.any")
public func rvDirtyTrackingInitialEntry(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rvDirtyTrackableLeaf(
    leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits), leaf & 4 != 0,
    leaf & (RvPageTableAccessDirty.accessed | RvPageTableAccessDirty.dirty
      | RvPageTableAccessDirty.dirtyTracked) == 0
  else { return 0 }
  return leaf | RvPageTableAccessDirty.accessed | RvPageTableAccessDirty.dirtyTracked
}

/// The leaf after write evidence has been observed.
///
/// The input must be a writable ordinary user leaf. The result sets both
/// accessed and dirty because a write is necessarily an access. It is the
/// exact transition both sides of the architecture perform: software after
/// an Svade store page fault, and the walker atomically under enabled Svadu.
/// Zero is refusal, including read-only, shadow-stack, executable, device,
/// reserved or non-leaf input.
@_semantics("tarwin.context.any")
public func rvDirtyAfterWriteEntry(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard let state = rvDirtyTrackingState(
    of: leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits),
    state == .writableClean || state == .writableDirty
  else { return 0 }
  return leaf | RvPageTableAccessDirty.accessed | RvPageTableAccessDirty.dirty
}

/// Re-arm write observation after the memory manager has consumed the dirty
/// evidence (for example by writeback, compression or copy-out).
///
/// Only a leaf already carrying both accessed and dirty is accepted: a clean
/// leaf is already armed and an accessed-clear dirty leaf cannot arise from
/// the architectural update. The result clears dirty and preserves every
/// translation, permission, cache and software bit. Republishing this value
/// in a live table requires the ordinary live-edit invalidation: until that
/// invalidation completes a hart may still use the dirty cached translation.
@_semantics("tarwin.context.any")
public func rvDirtyRearmedEntry(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rvDirtyTrackingState(
    of: leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits) == .writableDirty,
    leaf & RvPageTableAccessDirty.accessed != 0
  else { return 0 }
  return leaf & ~RvPageTableAccessDirty.dirty
}

/// Withdraw write access while preserving dirty evidence.
///
/// The input must be a writable trackable user leaf. Only W clears: D
/// remains whatever it was, because converting a page to read-only must not
/// erase evidence that data still has to be written back. When writeback
/// later consumes that evidence the leaf may be re-armed before or after the
/// protection change according to the memory manager's ownership rules.
/// Zero is refusal.
@_semantics("tarwin.context.any")
public func rvDirtySealedReadOnlyEntry(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard let state = rvDirtyTrackingState(
    of: leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits),
    state == .writableClean || state == .writableDirty
  else { return 0 }
  return leaf & ~UInt64(4)
}

/// Release dirty-tracking ownership from a clean read-only leaf.
///
/// This is the end of the lifecycle, not part of writeback: the leaf must
/// already have been sealed and must carry no dirty evidence. The marker is
/// the only bit removed, so the translation and its access evidence remain
/// intact. A writable leaf is refused because releasing ownership while
/// writes can still dirty it would lose future evidence silently.
@_semantics("tarwin.context.any")
public func rvDirtyTrackingReleasedEntry(
  _ leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard rvDirtyTrackingState(
    of: leaf,
    level: level,
    sv57: sv57,
    extendedSoftwareBits: extendedSoftwareBits) == .readOnly,
    leaf & RvPageTableAccessDirty.dirty == 0
  else { return 0 }
  return leaf & ~RvPageTableAccessDirty.dirtyTracked
}

/// The exact leaf transition an Svade accounting fault represents, or zero
/// when the fault is not explained by accessed/dirty state alone.
///
/// Permission is checked before A/D state by the architecture. This helper
/// therefore first requires the access to be permitted by R/W/X: a write to
/// a read-only leaf, a read of non-readable memory or a fetch of
/// non-executable memory is a real permission fault even if A or D is also
/// clear. For a permitted access, A is set when clear; a write additionally
/// sets D when the leaf is writable. The result is the whole replacement
/// entry, suitable for the live-table edit sequence and its invalidation.
/// Zero means the memory manager must treat the fault as an ordinary
/// translation or permission failure rather than widening access.
///
/// Shadow-stack memory needs `shadowStackInstruction` for a write: that is
/// the evidence Zicfiss makes the write permission depend on, while an
/// ordinary store to the same page is a rule violation rather than a
/// translation accounting fault. Device memory is not excluded here because
/// A/D accounting is architectural for every leaf; the RSW dirty-ownership
/// helpers above are where Tarwin excludes non-data memory.
@_semantics("tarwin.context.any")
public func rvAccessDirtyFaultTransition(
  access: RvMemoryFaultAccess,
  cause: RvMemoryFaultCause,
  leaf: UInt64,
  level: UInt8,
  sv57: Bool,
  shadowStackInstruction: Bool = false,
  extendedSoftwareBits: Bool = false
) -> UInt64 {
  guard cause == .translation,
    rvEntryKind(
      leaf,
      level: level,
      sv57: sv57,
      extendedSoftwareBits: extendedSoftwareBits) == .leaf,
    leaf & 0x10 != 0  // user
  else { return 0 }

  switch access {
  case .read:
    // Zicfiss shadow-stack memory uses W without R, but ordinary reads are
    // deliberately readable for backtracing.
    guard leaf & 2 != 0 || leaf & 0xe == 0x4 else { return 0 }
  case .execute:
    guard leaf & 8 != 0 else { return 0 }
  case .write:
    if leaf & 0xe == 0x4 {
      // Zicfiss write-without-read memory is writable only by shadow-stack
      // instructions. Once that permission evidence exists, its first push
      // has the same A/D accounting transition as any other write.
      guard shadowStackInstruction else { return 0 }
    } else {
      // W without R is otherwise reserved; ordinary writable memory is
      // architecturally R=1/W=1.
      guard leaf & 6 == 6 else { return 0 }
    }
  }

  var updated = leaf
  if leaf & RvPageTableAccessDirty.accessed == 0 {
    updated |= RvPageTableAccessDirty.accessed
  }
  if access == .write, leaf & RvPageTableAccessDirty.dirty == 0 {
    updated |= RvPageTableAccessDirty.dirty
  }
  return updated == leaf ? 0 : updated
}

/// A dirty-tracked writable 4 KiB user leaf in `cachePolicy`.
///
/// Publication starts with accessed set and dirty clear. Device memory is
/// refused because device writes are not ordinary dirty data and must not be
/// hidden behind a software faulting path. Write-combining and uncached use
/// the architecture package's existing PBMT policy encoding.
@_semantics("tarwin.context.any")
public func rvUserDirtyTrackedPageCached(
  _ pa: UInt64, cachePolicy: MemoryCachePolicy, sv57: Bool
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  let leaf = rvUserPageCached(pa, write: true, execute: false, cachePolicy: cachePolicy)
  guard leaf != 0 else { return 0 }
  return rvDirtyTrackingInitialEntry(leaf, level: 0, sv57: sv57)
}

/// Physical-memory-attribute form of `rvUserDirtyTrackedPageCached`.
@_semantics("tarwin.context.any")
public func rvUserDirtyTrackedPage(_ pa: UInt64, sv57: Bool) -> UInt64 {
  rvUserDirtyTrackedPageCached(pa, cachePolicy: .writeBack, sv57: sv57)
}

/// A dirty-tracked writable non-NAPOT large user leaf. Dirty evidence is
/// per large translation while it exists; the memory manager must not
/// extrapolate it to constituent base pages after a split.
@_semantics("tarwin.context.any")
public func rvUserDirtyTrackedLargePageCached(
  _ pa: UInt64, cachePolicy: MemoryCachePolicy, level: RvLargePageLevel, sv57: Bool
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  let leaf = rvUserLargePageCached(
    pa, write: true, execute: false, cachePolicy: cachePolicy, level: level)
  guard leaf != 0 else { return 0 }
  return rvDirtyTrackingInitialEntry(leaf, level: level.rawValue, sv57: sv57)
}

/// Physical-memory-attribute form of `rvUserDirtyTrackedLargePageCached`.
@_semantics("tarwin.context.any")
public func rvUserDirtyTrackedLargePage(
  _ pa: UInt64, level: RvLargePageLevel, sv57: Bool
) -> UInt64 {
  rvUserDirtyTrackedLargePageCached(
    pa, cachePolicy: .writeBack, level: level, sv57: sv57)
}

/// A dirty-tracked writable Svnapot 64 KiB leaf. The architectural NAPOT
/// pattern and replication rules are unchanged; only the first-write
/// accounting state differs from the ordinary constructor.
@_semantics("tarwin.context.any")
public func rvUserDirtyTrackedNapot64KiBPageCached(
  _ pa: UInt64, cachePolicy: MemoryCachePolicy, sv57: Bool
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  let leaf = rvUserNapot64KiBPageCached(
    pa, write: true, execute: false, cachePolicy: cachePolicy)
  guard leaf != 0 else { return 0 }
  return rvDirtyTrackingInitialEntry(leaf, level: 0, sv57: sv57)
}

/// Physical-memory-attribute form of
/// `rvUserDirtyTrackedNapot64KiBPageCached`.
@_semantics("tarwin.context.any")
public func rvUserDirtyTrackedNapot64KiBPage(_ pa: UInt64, sv57: Bool) -> UInt64 {
  rvUserDirtyTrackedNapot64KiBPageCached(pa, cachePolicy: .writeBack, sv57: sv57)
}
