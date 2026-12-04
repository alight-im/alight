import KCore

/// Hardware management of stage-one access and dirty evidence.
///
/// Software table scans are exact on every supported CPU, but they cost a
/// second access-flag fault after every aging epoch. FEAT_HAFDBS lets the
/// walker set the access flag itself. Its dirty-state half uses the DBM
/// encoding of a writable leaf: a clean writable leaf carries DBM with the
/// architecture's read-only AP[2] bit set; a write atomically clears AP[2],
/// after which the same DBM leaf is the dirty writable encoding. That update
/// is available only in the direct permission layout. Under FEAT_S1PIE the
/// descriptor bit DBM would otherwise occupy is instead part of the leaf's
/// permission-indirection index, so dirty tracking and the guarded layout are
/// mutually exclusive rather than lossily combinable.
public enum ArmHardwareTranslationControl {
  /// TCR_EL2 bit 39, hardware access-flag update.
  public static let accessFlagBit = UInt64(1) << 39
  /// TCR_EL2 bit 40, hardware dirty-state update. The composition owns
  /// this bit and may publish it only for the direct permission layout.
  public static let dirtyStateBit = UInt64(1) << 40
}

/// Write exactly the hardware table-update controls in a TCR_EL2 value. An
/// inherited dirty-update bit is not ownership state Tarwin can preserve.
/// Dirty update requires access-flag update architecturally and in Tarwin's
/// feature evidence; asking for it without HA publishes neither bit. Every
/// other validated translation-control bit keeps its owner.
@_semantics("tarwin.context.any")
public func armHardwareAccessFlagUpdateWrite(
  current: UInt64, enabled: Bool, dirtyEnabled: Bool = false
) -> UInt64 {
  let mask = ArmHardwareTranslationControl.accessFlagBit
    | ArmHardwareTranslationControl.dirtyStateBit
  let dirty = enabled && dirtyEnabled ? ArmHardwareTranslationControl.dirtyStateBit : 0
  return (current & ~mask) | (enabled ? ArmHardwareTranslationControl.accessFlagBit : 0) | dirty
}

/// The dirty state a direct-layout leaf encodes. `readOnly` and
/// `writableUntracked` are the ordinary AP-only encodings Tarwin has always
/// used. The tracked pair is the Armv8.1 DBM encoding: clean is DBM with
/// AP[2] still set, dirty is DBM with AP[2] clear. DBM is therefore not a
/// stand-alone dirty bit; clearing it is how software makes a read-only leaf
/// unambiguously non-writable again.
public enum ArmDirectDirtyState: UInt8, Equatable, Sendable {
  case readOnly = 0
  case writableUntracked = 1
  case writableClean = 2
  case writableDirty = 3
}

private let armDirtyBitModifier = UInt64(1) << 51
private let armLeafReadOnlyBit = UInt64(1) << 7

/// Decode the dirty state of a valid direct-layout stage-one leaf at
/// architecturally numbered `level` (0 the root, 3 the last). nil is not a
/// leaf Tarwin may interpret this way: an invalid or reserved entry, a table,
/// or the permission-indirection layout whose bit 51 is not DBM.
@_semantics("tarwin.context.any")
public func armDirectDirtyState(
  of leaf: UInt64, level: UInt8, layout: ArmPermissionLayout,
  format: ArmDescriptorFormat = .bits48
) -> ArmDirectDirtyState? {
  guard layout == .direct,
    armStageOneDescriptorKind(leaf, level: level, format: format) == .leaf
  else { return nil }
  let readOnly = leaf & armLeafReadOnlyBit != 0
  if leaf & armDirtyBitModifier == 0 {
    return readOnly ? .readOnly : .writableUntracked
  }
  return readOnly ? .writableClean : .writableDirty
}


/// Answer the software half of a dirty-state write fault. Exactly a write
/// permission fault against the clean tracked encoding may be republished in
/// its dirty encoding; every other access, cause or leaf state is zero so an
/// ordinary permission failure cannot be widened into write access. Hardware
/// dirty update performs the same transition in the walker when HD is active;
/// this helper is the fallback contract where FEAT_HAFDBS has access-flag
/// update without dirty-state update, and the exact comparison oracle for the
/// hardware form where it does.
@_semantics("tarwin.context.any")
public func armDirectDirtyWriteFaultTransition(
  access: ArmMemoryFaultAccess, cause: ArmMemoryFaultCause,
  leaf: UInt64, level: UInt8, layout: ArmPermissionLayout,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  guard access == .write, cause == .permission,
    armDirectDirtyState(of: leaf, level: level, layout: layout, format: format)
      == .writableClean
  else { return 0 }
  return armDirectDirtyAfterWriteEntry(leaf, level: level, layout: layout, format: format)
}

/// The first-publication form of a writable ordinary-memory leaf whose dirty
/// state is to be tracked. The input must be the architecture's ordinary
/// writable encoding in the direct layout; the result is its clean DBM form.
/// This conversion is deliberately accepted only before publication: applying
/// it after uncontrolled writes would erase evidence those writes already
/// made. Zero is refusal.
@_semantics("tarwin.context.any")
public func armDirectDirtyTrackingInitialEntry(
  _ leaf: UInt64, level: UInt8, layout: ArmPermissionLayout,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  guard armDirectDirtyState(of: leaf, level: level, layout: layout, format: format)
    == .writableUntracked
  else { return 0 }
  return leaf | armDirtyBitModifier | armLeafReadOnlyBit
}

/// The leaf form after a write fault or hardware dirty update has been
/// consumed as dirty evidence. AP[2] is cleared and DBM stays set. Zero is
/// refusal, including a read-only or untracked leaf whose AP bits must not be
/// widened as a side effect.
@_semantics("tarwin.context.any")
public func armDirectDirtyAfterWriteEntry(
  _ leaf: UInt64, level: UInt8, layout: ArmPermissionLayout,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  switch armDirectDirtyState(of: leaf, level: level, layout: layout, format: format) {
  case .writableClean, .writableDirty:
    return leaf & ~armLeafReadOnlyBit
  default:
    return 0
  }
}

/// Re-arm a dirty tracked leaf after writeback or another owner decision has
/// consumed the dirty evidence. The result again carries AP[2], so the next
/// write is observed. Zero is refusal; in particular an untracked writable
/// leaf may not silently acquire tracking after uncontrolled writes.
@_semantics("tarwin.context.any")
public func armDirectDirtyRearmedEntry(
  _ leaf: UInt64, level: UInt8, layout: ArmPermissionLayout,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  guard armDirectDirtyState(of: leaf, level: level, layout: layout, format: format)
    == .writableDirty
  else { return 0 }
  return leaf | armLeafReadOnlyBit
}

/// Remove dirty tracking while sealing or otherwise making a leaf genuinely
/// read-only. DBM must clear as well as AP[2] must set: with DBM still set
/// the pair would remain the writable-clean encoding rather than a read-only
/// one. Zero is refusal unless the input is a valid direct-layout leaf in one
/// of the three writable shapes.
@_semantics("tarwin.context.any")
public func armDirectDirtySealedReadOnlyEntry(
  _ leaf: UInt64, level: UInt8, layout: ArmPermissionLayout,
  format: ArmDescriptorFormat = .bits48
) -> UInt64 {
  switch armDirectDirtyState(of: leaf, level: level, layout: layout, format: format) {
  case .writableUntracked, .writableClean, .writableDirty:
    return (leaf | armLeafReadOnlyBit) & ~armDirtyBitModifier
  default:
    return 0
  }
}

/// A clean dirty-tracked final-level user page of ordinary memory. The page
/// is writable in capability even though its published AP encoding first
/// reads as read-only: that is exactly how the first write is observed. The
/// constructor exists only in the direct layout and never for device memory,
/// whose writes are not ordinary dirty data.
@_semantics("tarwin.context.any")
public func armUserDirtyTrackedPageCached(
  _ pa: UInt64, lpa2: Bool, cachePolicy: MemoryCachePolicy,
  layout: ArmPermissionLayout = .direct
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  let leaf = armUserPageCached(
    pa, write: true, execute: false, lpa2: lpa2, cachePolicy: cachePolicy)
  guard leaf != 0 else { return 0 }
  return armDirectDirtyTrackingInitialEntry(
    leaf, level: 3, layout: layout, format: lpa2 ? .bits52 : .bits48)
}

/// MAIR index 0 normal write-back form of `armUserDirtyTrackedPageCached`.
@_semantics("tarwin.context.any")
public func armUserDirtyTrackedPage(
  _ pa: UInt64, lpa2: Bool, layout: ArmPermissionLayout = .direct
) -> UInt64 {
  armUserDirtyTrackedPageCached(pa, lpa2: lpa2, cachePolicy: .writeBack, layout: layout)
}

/// Tagged-normal-write-back form of the clean dirty-tracked user page. The
/// memory-type proof remains the composition's machine-wide FEAT_MTE2 gate.
@_semantics("tarwin.context.any")
public func armUserDirtyTrackedTaggedPage(
  _ pa: UInt64, lpa2: Bool, layout: ArmPermissionLayout = .direct
) -> UInt64 {
  let page = armUserDirtyTrackedPage(pa, lpa2: lpa2, layout: layout)
  guard page != 0 else { return 0 }
  return (page & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
}

/// A clean dirty-tracked 32 MiB user block of ordinary memory in the direct
/// layout. Dirty evidence is per block translation until the composition
/// splits it; it must not be extrapolated to or from the constituent pages.
@_semantics("tarwin.context.any")
public func armUserDirtyTrackedBlock32MiBCached(
  _ pa: UInt64, lpa2: Bool, cachePolicy: MemoryCachePolicy,
  layout: ArmPermissionLayout = .direct
) -> UInt64 {
  guard cachePolicy != .device else { return 0 }
  let leaf = armUserBlock32MiBCached(
    pa, write: true, execute: false, lpa2: lpa2, cachePolicy: cachePolicy)
  guard leaf != 0 else { return 0 }
  return armDirectDirtyTrackingInitialEntry(
    leaf, level: 2, layout: layout, format: lpa2 ? .bits52 : .bits48)
}

/// MAIR index 0 normal write-back form of
/// `armUserDirtyTrackedBlock32MiBCached`.
@_semantics("tarwin.context.any")
public func armUserDirtyTrackedBlock32MiB(
  _ pa: UInt64, lpa2: Bool, layout: ArmPermissionLayout = .direct
) -> UInt64 {
  armUserDirtyTrackedBlock32MiBCached(
    pa, lpa2: lpa2, cachePolicy: .writeBack, layout: layout)
}

/// Tagged-normal-write-back form of the clean dirty-tracked 32 MiB block.
@_semantics("tarwin.context.any")
public func armUserDirtyTrackedTaggedBlock32MiB(
  _ pa: UInt64, lpa2: Bool, layout: ArmPermissionLayout = .direct
) -> UInt64 {
  let block = armUserDirtyTrackedBlock32MiB(pa, lpa2: lpa2, layout: layout)
  guard block != 0 else { return 0 }
  return (block & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
}
