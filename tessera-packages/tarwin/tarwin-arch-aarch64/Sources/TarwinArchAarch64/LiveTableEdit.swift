/// What a 16 KiB-granule stage-one descriptor is at a given level.
public enum ArmDescriptorKind: UInt8, Equatable, Sendable {
  case invalid
  case table
  /// A block at level 2 or a page at level 3.
  case leaf
}

/// Classify `descriptor` at `level` (0...3). nil is a reserved encoding: a
/// block at level 0, a block at level 1 outside the 52-bit format (the
/// 16 KiB granule has a level-one block only under FEAT_LPA2), the block
/// encoding at level 3, or a level out of range.
@_semantics("tarwin.context.any")
public func armStageOneDescriptorKind(
  _ descriptor: UInt64, level: UInt8, format: ArmDescriptorFormat = .bits48
) -> ArmDescriptorKind? {
  guard level <= 3 else { return nil }
  switch descriptor & 3 {
  case 3: return level == 3 ? .leaf : .table
  case 1: return level == 2 || (level == 1 && format == .bits52) ? .leaf : nil
  default: return .invalid
  }
}

/// Bytes of virtual address space one entry at `level` translates.
@_semantics("tarwin.context.any")
public func armStageOneEntrySpan(level: UInt8) -> UInt64? {
  guard level <= 3 else { return nil }
  return UInt64(1) << (14 + 11 * (3 - UInt64(level)))
}

/// How an entry that hardware walkers can reach is changed from one value to
/// another.
public enum ArmLiveEdit: Equatable, Sendable {
  /// The values are equal. Nothing is written or invalidated.
  case unchanged
  /// The old entry is invalid, so no TLB or walk cache holds it. Store the
  /// new value; the stores are visible to walkers after a DSB.
  case store
  /// Store the new value, then invalidate. Until the invalidation completes
  /// a CPU may use either value, and both are correct translations.
  case storeThenInvalidate(leafOnly: Bool)
  /// Store the invalid descriptor, invalidate and wait for completion on
  /// every CPU, then store the new value. The two values must never be
  /// usable at once.
  case breakBeforeMake(leafOnly: Bool)
}

/// The descriptor fields that must not differ between two valid leaves that
/// are both cached: output address [49:12], contiguous hint [52], not-global
/// [11], shareability [9:8] (in the 52-bit format, output address [51:50]),
/// non-secure [5] and memory attribute index [4:2].
/// A change in any of them can make two cached translations of one address
/// conflict (Arm ARM, TLB maintenance requirements and break-before-make).
private let armLeafIdentityMask: UInt64 = 0x0013_ffff_ffff_fb3c

/// Decide how to replace the live entry `old` with `new` at `level`.
///
/// Break-before-make is used for every change the architecture lists as
/// needing it and for every change this function cannot prove is outside
/// that list: a table replaced by a leaf or another table, a leaf replaced by
/// a table, and a leaf whose output address, size hint, global scope or
/// memory type changes. FEAT_BBM is not relied on. Only a leaf whose
/// remaining fields change (access permissions, access flag, dirty state,
/// execute-never, guarded page, overlay index and software bits) is updated
/// in place.
///
/// `leafOnly` is false when the old entry is a table: the invalidation must
/// then also remove cached copies of the table descriptor, over the whole
/// span of the entry. nil means a reserved encoding or level.
@_semantics("tarwin.context.any")
public func armStageOneLiveEdit(
  old: UInt64, new: UInt64, level: UInt8, format: ArmDescriptorFormat = .bits48
) -> ArmLiveEdit? {
  guard let oldKind = armStageOneDescriptorKind(old, level: level, format: format),
    let newKind = armStageOneDescriptorKind(new, level: level, format: format)
  else { return nil }
  // Every invalid encoding is the same translation. Storing one over another
  // still needs no invalidation, but the bits may carry software state.
  if old == new { return .unchanged }
  switch (oldKind, newKind) {
  case (.invalid, _):
    return .store
  case (.table, .invalid):
    return .storeThenInvalidate(leafOnly: false)
  case (.leaf, .invalid):
    return .storeThenInvalidate(leafOnly: true)
  case (.table, _):
    return .breakBeforeMake(leafOnly: false)
  case (.leaf, .table):
    return .breakBeforeMake(leafOnly: true)
  case (.leaf, .leaf):
    return (old ^ new) & armLeafIdentityMask == 0
      ? .storeThenInvalidate(leafOnly: true) : .breakBeforeMake(leafOnly: true)
  }
}

/// What must be invalidated for one live edit.
public enum ArmLiveEditInvalidation: Equatable, Sendable {
  /// Every 16 KiB page of `[start, end)`, with the last-level-only
  /// instruction when `leafOnly`.
  case pages(start: UInt64, end: UInt64, leafOnly: Bool)
  /// Every non-global translation of the address space (TLBI ASIDE1IS).
  case addressSpace
  /// Every stage-one translation (TLBI VMALLE1IS).
  case everything
}

/// Most invalidation instructions one edit may issue before the whole
/// address space is flushed instead. Each is a broadcast that every CPU
/// serves; past this count one flush and the refills it causes cost less.
public let armLiveEditMaximumInvalidations: UInt64 = 512

/// The invalidation for an edit of the entry at `level` that translates
/// `virtual`. `global` says the entry is not ASID-tagged (kernel half), where
/// an ASID flush would miss it.
@_semantics("tarwin.context.any")
public func armLiveEditInvalidation(
  virtual: UInt64, level: UInt8, leafOnly: Bool, global: Bool, rangeInstructionsAvailable: Bool,
  format: ArmDescriptorFormat = .bits48
) -> ArmLiveEditInvalidation? {
  guard let span = armStageOneEntrySpan(level: level),
    armStage1CanonicalAddress(virtual, format: format)
  else { return nil }
  let start = virtual & ~(span - 1)
  // The span of the top half's last entry ends at 2^64; the wrapped zero is
  // that end. Prove that alignment did not cross the noncanonical hole before
  // publishing it as a contiguous invalidation range.
  let end = start &+ span
  guard armStage1CanonicalRange(start: start, end: end, format: format) else { return nil }
  let pages = span >> 14
  // One range instruction covers at most 2^21 pages (SCALE 3, NUM 31), and
  // the exact decomposition of an aligned power-of-two span needs no more
  // than a few instructions below that size.
  let instructions = rangeInstructionsAvailable ? max(pages >> 21, 1) : pages
  if instructions > armLiveEditMaximumInvalidations {
    return global ? .everything : .addressSpace
  }
  return .pages(start: start, end: end, leafOnly: leafOnly)
}

/// One action of a live edit, in the order they must happen.
public enum ArmLiveEditStep: Equatable, Sendable {
  /// Store `value` into the entry through the gated writer (section 25.2.1).
  case store(UInt64)
  /// Issue the invalidation, then DSB ISH and ISB, before the next step.
  case invalidate(ArmLiveEditInvalidation)
}

/// The steps of one live edit. The caller holds the lock that serializes
/// edits of this table for the whole sequence, so the entry cannot change
/// between steps.
public struct ArmLiveEditSequence: Equatable, Sendable {
  public let edit: ArmLiveEdit
  public let new: UInt64
  public let invalidation: ArmLiveEditInvalidation
  public private(set) var position: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init?(
    old: UInt64, new: UInt64, virtual: UInt64, level: UInt8, global: Bool,
    rangeInstructionsAvailable: Bool, format: ArmDescriptorFormat = .bits48
  ) {
    guard let edit = armStageOneLiveEdit(old: old, new: new, level: level, format: format)
    else { return nil }
    let leafOnly: Bool
    switch edit {
    case .unchanged, .store: leafOnly = true
    case .storeThenInvalidate(let leaf), .breakBeforeMake(let leaf): leafOnly = leaf
    }
    guard
      let invalidation = armLiveEditInvalidation(
        virtual: virtual, level: level, leafOnly: leafOnly, global: global,
        rangeInstructionsAvailable: rangeInstructionsAvailable, format: format)
    else { return nil }
    self.edit = edit
    self.new = new
    self.invalidation = invalidation
  }

  /// Steps this sequence has in total.
  @_semantics("tarwin.context.any")
  public var stepCount: Int {
    switch edit {
    case .unchanged: return 0
    case .store: return 1
    case .storeThenInvalidate: return 2
    case .breakBeforeMake: return 3
    }
  }

  @_semantics("tarwin.context.any")
  public var isFinished: Bool { Int(position) >= stepCount }

  /// The next step, or nil when the edit is complete. Call only after the
  /// previous step has finished.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> ArmLiveEditStep? {
    guard !isFinished else { return nil }
    defer { position += 1 }
    switch (edit, position) {
    case (.store, _), (.storeThenInvalidate, 0), (.breakBeforeMake, 2):
      return .store(new)
    case (.breakBeforeMake, 0):
      return .store(0)
    default:
      return .invalidate(invalidation)
    }
  }
}
