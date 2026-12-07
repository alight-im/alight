import KCore

/// Hardware access and dirty evidence in an x64 stage-one leaf. x64 walkers
/// set bit 5 on every access through a leaf and bit 6 on every write, with no
/// feature-control bit or fallback permission fault. Software may clear those
/// bits only as a serialized live-table edit followed by the required
/// invalidation; the primitives here define the exact entry transformations,
/// while ownership of the walk, store and shootdown remains in memory
/// management.
public enum X64TranslationEvidence {
  public static let accessedBit: UInt64 = 1 << 5
  public static let dirtyBit: UInt64 = 1 << 6
  /// Read/write permission bit. Dirty sealing must clear it together with
  /// dirty evidence because W=0/D=1 is x64's shadow-stack leaf encoding, not
  /// ordinary read-only data.
  public static let writableBit: UInt64 = 1 << 1
}

/// The ordinary-memory writability and dirtiness a valid x64 leaf encodes.
/// There is no writable-untracked state: the walker always implements dirty
/// update. A writable leaf with D clear is clean evidence and one with D set
/// is dirty evidence. W clear with D clear is not writable; W clear with D
/// set is deliberately not classified because that pair is shadow-stack
/// memory rather than ordinary read-only data.
public enum X64LeafDirtyState: UInt8, Equatable, Sendable {
  case notWritable = 0
  case writableClean = 1
  case writableDirty = 2
}

/// Whether the entry is a structurally valid leaf for this machine: correct
/// level and page-size form, naturally aligned large-page frame bits, and no
/// physical-frame bit above `paBits`. Protection keys, software bits, memory
/// type and execute-disable are ownership-evolved state rather than reserved
/// evidence and are not narrowed here.
@_semantics("tarwin.context.any")
private func x64EvidenceLeafValid(
  _ leaf: UInt64, level: UInt8, la57: Bool, paBits: UInt8
) -> Bool {
  guard x64EntryKind(leaf, level: level, la57: la57) == .leaf,
    paBits >= 32, paBits <= 52
  else { return false }
  var frameMask: UInt64 = 0x000f_ffff_ffff_f000
  if level > 0 {
    // In a large leaf bit 12 is PAT, not physical address bit 12. The rest
    // of the would-be offset bits in the frame field are architecturally
    // reserved and must be zero.
    frameMask &= ~UInt64(0x1000)
    let span = UInt64(1) << (12 + UInt64(level) * 9)
    let reservedLowFrame = (span - 1) & ~UInt64(0xfff) & ~UInt64(0x1000)
    guard leaf & reservedLowFrame == 0 else { return false }
  }
  let implementedFrame = ((UInt64(1) << UInt64(paBits)) - 1) & frameMask
  return leaf & frameMask & ~implementedFrame == 0
}

/// Whether a valid leaf carries hardware access evidence. nil is a reserved
/// or malformed encoding, a table or a paging level absent from the machine's
/// paging mode.
@_semantics("tarwin.context.any")
public func x64LeafAccessed(
  _ leaf: UInt64, level: UInt8, la57: Bool, paBits: UInt8
) -> Bool? {
  guard x64EvidenceLeafValid(leaf, level: level, la57: la57, paBits: paBits)
  else { return nil }
  return leaf & X64TranslationEvidence.accessedBit != 0
}

/// The same leaf with only access evidence clear. Every translation,
/// permission, memory-type, protection-key, software, reserved-implemented
/// and dirty bit is preserved. Zero is refusal; a valid result always keeps
/// the present bit and therefore cannot be zero.
@_semantics("tarwin.context.any")
public func x64ClearingLeafAccess(
  _ leaf: UInt64, level: UInt8, la57: Bool, paBits: UInt8
) -> UInt64 {
  guard x64LeafAccessed(leaf, level: level, la57: la57, paBits: paBits) != nil
  else { return 0 }
  return leaf & ~X64TranslationEvidence.accessedBit
}

/// Decode ordinary-memory dirty state at a leaf level. nil is not a Tarwin
/// ordinary writable translation: a non-leaf, reserved level/encoding or the
/// W=0/D=1 shadow-stack form.
@_semantics("tarwin.context.any")
public func x64LeafDirtyState(
  of leaf: UInt64, level: UInt8, la57: Bool, paBits: UInt8
) -> X64LeafDirtyState? {
  guard x64EvidenceLeafValid(leaf, level: level, la57: la57, paBits: paBits)
  else { return nil }
  let writable = leaf & X64TranslationEvidence.writableBit != 0
  let dirty = leaf & X64TranslationEvidence.dirtyBit != 0
  if !writable { return dirty ? nil : .notWritable }
  return dirty ? .writableDirty : .writableClean
}

/// The form after the architectural write update has been consumed as dirty
/// evidence. This is also the exact comparison oracle for a machine model:
/// hardware performs the same transition in the walker. Zero is refusal,
/// including a non-writable or shadow-stack encoding whose bits must not be
/// widened as a side effect.
@_semantics("tarwin.context.any")
public func x64DirtyAfterWriteEntry(
  _ leaf: UInt64, level: UInt8, la57: Bool, paBits: UInt8
) -> UInt64 {
  switch x64LeafDirtyState(of: leaf, level: level, la57: la57, paBits: paBits) {
  case .writableClean, .writableDirty:
    return leaf | X64TranslationEvidence.dirtyBit
  default:
    return 0
  }
}

/// Re-arm dirty evidence after writeback or another owner decision has
/// consumed it. The result differs only in bit 6. Before this entry is used
/// for another epoch the composition must complete the invalidation required
/// for a live rights/evidence edit; otherwise a CPU may retain the old dirty
/// interpretation and a later write may never be observed. Zero is refusal.
@_semantics("tarwin.context.any")
public func x64DirtyRearmedEntry(
  _ leaf: UInt64, level: UInt8, la57: Bool, paBits: UInt8
) -> UInt64 {
  guard x64LeafDirtyState(of: leaf, level: level, la57: la57, paBits: paBits) == .writableDirty
  else { return 0 }
  return leaf & ~X64TranslationEvidence.dirtyBit
}

/// Remove writability and dirty tracking while sealing a leaf read-only.
/// Both bits must clear: merely clearing W while leaving D set would produce
/// the architectural shadow-stack encoding rather than ordinary read-only
/// data. Zero is refusal unless the input is a valid writable ordinary leaf.
@_semantics("tarwin.context.any")
public func x64DirtySealedReadOnlyEntry(
  _ leaf: UInt64, level: UInt8, la57: Bool, paBits: UInt8
) -> UInt64 {
  switch x64LeafDirtyState(of: leaf, level: level, la57: la57, paBits: paBits) {
  case .writableClean, .writableDirty:
    return leaf & ~(X64TranslationEvidence.writableBit | X64TranslationEvidence.dirtyBit)
  default:
    return 0
  }
}

/// A final 4 KiB user page whose dirty evidence is machine-tracked. The leaf
/// is writable, non-executable ordinary memory, never a device mapping. Its
/// access bit starts set because the memory-management fault publishing it is
/// itself the first access; its dirty bit starts clear so the architectural
/// walker observes the first subsequent write exactly. This is publication
/// evidence, not a claim that the object page is clean as file backing: the
/// memory manager owns that conservative accounting decision.
@_semantics("tarwin.context.any")
public func x64UserDirtyTrackedPageCached(
  _ pa: UInt64, paBits: UInt8, cachePolicy: MemoryCachePolicy, protectionKey: UInt8 = 0,
  encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  let leaf = x64UserPageCached(
    pa, paBits: paBits, write: true, execute: false, cachePolicy: cachePolicy,
    protectionKey: protectionKey, encryption: encryption)
  guard leaf != 0 else { return 0 }
  return leaf | X64TranslationEvidence.accessedBit
}

/// Write-back form of `x64UserDirtyTrackedPageCached`.
@_semantics("tarwin.context.any")
public func x64UserDirtyTrackedPage(
  _ pa: UInt64, paBits: UInt8, protectionKey: UInt8 = 0,
  encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  x64UserDirtyTrackedPageCached(
    pa, paBits: paBits, cachePolicy: .writeBack, protectionKey: protectionKey,
    encryption: encryption)
}

/// A transparent 2 MiB or 1 GiB user leaf with machine-tracked dirty
/// evidence. Dirty evidence is per large translation until composition splits
/// it; it must not be extrapolated to or from constituent base pages.
@_semantics("tarwin.context.any")
public func x64UserDirtyTrackedLargePageCached(
  _ pa: UInt64, paBits: UInt8, cachePolicy: MemoryCachePolicy,
  level: X64LargePageLevel, protectionKey: UInt8 = 0,
  encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  let leaf = x64UserLargePageCached(
    pa, paBits: paBits, write: true, execute: false, cachePolicy: cachePolicy,
    level: level, protectionKey: protectionKey, encryption: encryption)
  guard leaf != 0 else { return 0 }
  return leaf | X64TranslationEvidence.accessedBit
}

/// Write-back form of `x64UserDirtyTrackedLargePageCached`.
@_semantics("tarwin.context.any")
public func x64UserDirtyTrackedLargePage(
  _ pa: UInt64, paBits: UInt8, level: X64LargePageLevel, protectionKey: UInt8 = 0,
  encryption: X64MemoryEncryptionEncoding? = nil
) -> UInt64 {
  x64UserDirtyTrackedLargePageCached(
    pa, paBits: paBits, cachePolicy: .writeBack, level: level,
    protectionKey: protectionKey, encryption: encryption)
}
