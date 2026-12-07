/// What an Sv48/Sv57 page-table entry is at a given level, counted from the
/// leaf: 0 holds 4 KiB pages, 1 2 MiB, 2 1 GiB, 3 512 GiB and 4 (Sv57 only)
/// 256 TiB.
public enum RvEntryKind: UInt8, Equatable, Sendable {
  case invalid
  /// A pointer to the next level's table.
  case table
  case leaf
}

/// Classify `entry` at `level`. nil is an encoding the architecture
/// reserves (a table pointer at level 0 or with U, A or D set, write
/// without read other than the Zicfiss shadow-stack page, a misaligned
/// superpage, a NAPOT pattern other than 64 KiB, bits 58:54, or bits 60:59
/// when machine-wide Svrsw60t59b evidence is absent) or a level the mode
/// does not have. Tarwin keeps extended metadata out of branch entries; the
/// parameter admits it in leaves, where hardware ignores it.
@_semantics("tarwin.context.any")
public func rvEntryKind(
  _ entry: UInt64,
  level: UInt8,
  sv57: Bool,
  extendedSoftwareBits: Bool = false
) -> RvEntryKind? {
  guard level <= (sv57 ? 4 : 3) else { return nil }
  if entry & 1 == 0 { return .invalid }
  guard RvExtendedPTEMetadataEncoding.highBitsValid(
    entry, extendedSoftwareBits: extendedSoftwareBits)
  else { return nil }
  let rwx = (entry >> 1) & 7
  let ppn = (entry >> 10) & ((UInt64(1) << 44) - 1)
  if rwx == 0 {
    guard level > 0, entry & 0xd0 == 0, entry >> 61 == 0,
      entry & RvExtendedPTEMetadataEncoding.mask == 0
    else { return nil }
    return .table
  }
  // W without R: reserved with X, the shadow-stack page alone at level 0.
  if rwx == 6 { return nil }
  if rwx == 2 && level != 0 { return nil }
  if entry >> 63 != 0 {
    guard level == 0, ppn & 0xf == 8 else { return nil }
  } else if level > 0 {
    guard ppn & ((UInt64(1) << (9 * UInt64(level))) - 1) == 0 else { return nil }
  }
  return .leaf
}

/// Bytes of virtual address space one entry at `level` translates.
@_semantics("tarwin.context.any")
public func rvEntrySpan(level: UInt8, sv57: Bool) -> UInt64? {
  guard level <= (sv57 ? 4 : 3) else { return nil }
  return UInt64(1) << (12 + 9 * UInt64(level))
}

/// How an entry that hardware walkers can reach is changed from one value to
/// another (decision AR-052).
public enum RvLiveEdit: Equatable, Sendable {
  /// The values are equal. Nothing is written or invalidated.
  case unchanged
  /// Storing the new value is the whole edit: the old entry is invalid and
  /// either the new one is too or the hart has Svvptc, which makes a store
  /// of a valid entry over an invalid one visible without a fence.
  case store
  /// Store the new value, then invalidate. Until the invalidation completes
  /// a hart may use either value, and both are acceptable.
  case storeThenInvalidate
  /// Store zero, invalidate and wait for completion on every hart, then
  /// store the new value. The two values must never be usable at once.
  case breakBeforeMake
}

/// The leaf fields whose change makes the old and new entries different
/// translations rather than the same translation with other rights: the
/// frame [53:10], the global scope [5], the memory type PBMT [62:61] and
/// the NAPOT size [63].
private let rvLeafIdentityMask: UInt64 = 0xe03f_ffff_ffff_fc20

/// Decide how to replace the live entry `old` with `new` at `level`.
///
/// The architecture lets a hart use any translation that was valid since the
/// last fence that covers the address. Two cached translations of one
/// address to different frames are therefore possible unless the entry
/// passes through invalid with a fence in between; replacing a table or
/// changing what a leaf translates to does that. A leaf whose rights,
/// accessed, dirty or software bits change is updated in place.
///
/// Without Svvptc a hart may also keep the fact that an entry was invalid,
/// and fault on it after a valid entry has been stored, so a store over an
/// invalid entry is followed by a fence. With Svvptc that store is visible
/// within a bounded time without one. nil means a reserved encoding or
/// level.
@_semantics("tarwin.context.any")
public func rvLiveEdit(
  old: UInt64,
  new: UInt64,
  level: UInt8,
  sv57: Bool,
  svvptc: Bool,
  extendedSoftwareBits: Bool = false
) -> RvLiveEdit? {
  guard let oldKind = rvEntryKind(
    old, level: level, sv57: sv57, extendedSoftwareBits: extendedSoftwareBits),
    let newKind = rvEntryKind(
      new, level: level, sv57: sv57, extendedSoftwareBits: extendedSoftwareBits)
  else { return nil }
  if old == new { return .unchanged }
  switch (oldKind, newKind) {
  case (.invalid, .invalid):
    return .store
  case (.invalid, _):
    return svvptc ? .store : .storeThenInvalidate
  case (_, .invalid):
    return .storeThenInvalidate
  case (.table, _), (.leaf, .table):
    return .breakBeforeMake
  case (.leaf, .leaf):
    return (old ^ new) & rvLeafIdentityMask == 0 ? .storeThenInvalidate : .breakBeforeMake
  }
}

/// What must be invalidated for one step of a live edit.
public enum RvLiveEditInvalidation: Equatable, Sendable {
  /// One SFENCE.VMA (or SINVAL.VMA) at `virtual`, in every address space
  /// when `everyASID` (rs2 = x0, which is also what removes a global
  /// translation) and in the edited one otherwise.
  case page(virtual: UInt64, everyASID: Bool)
  /// Every translation of the edited address space (rs1 = x0).
  case addressSpace
  /// Every translation of every address space, global ones included.
  case everything
}

/// The invalidation after an entry of kind `replaced` at `level` that
/// translates `virtual` has been overwritten. A leaf is one translation
/// whatever its size, and an invalid entry at level 0 covers one page: one
/// fence at an address inside removes either. A table, or an invalid entry
/// above level 0, covered translations of unknown sizes at up to 2^9 pages
/// per level, and the architecture directs a fence of every address for a
/// changed non-leaf entry. `global` says the translations are in the kernel
/// half, shared by every address space.
@_semantics("tarwin.context.any")
public func rvLiveEditInvalidation(
  virtual: UInt64, level: UInt8, replaced: RvEntryKind, global: Bool, sv57: Bool
) -> RvLiveEditInvalidation? {
  guard let span = rvEntrySpan(level: level, sv57: sv57),
    rvCanonicalAddress(virtual & ~4095, sv57: sv57)
  else { return nil }
  if replaced == .leaf || level == 0 {
    return .page(virtual: virtual & ~(span - 1), everyASID: global)
  }
  return global ? .everything : .addressSpace
}

/// One action of a live edit, in the order they must happen.
public enum RvLiveEditStep: Equatable, Sendable {
  /// Store `value` into the entry through the gated writer (section 25.2.1).
  case store(UInt64)
  /// Issue the invalidation on every hart that may hold the translation and
  /// wait for it before the next step.
  case invalidate(RvLiveEditInvalidation)
}

/// The steps of one live edit. The caller holds the lock that serializes
/// edits of this table for the whole sequence, so the entry cannot change
/// between steps other than by a walker setting accessed or dirty.
///
/// A NAPOT 64 KiB translation is sixteen entries; each is edited by its own
/// sequence, and the sixteen are broken before any is made.
public struct RvLiveEditSequence: Equatable, Sendable {
  public let edit: RvLiveEdit
  public let new: UInt64
  /// The fence that removes what the old entry let harts cache.
  public let invalidation: RvLiveEditInvalidation
  /// The fence after a valid entry is stored over the invalid one that
  /// break-before-make left, on a hart without Svvptc; nil otherwise.
  public let trailing: RvLiveEditInvalidation?
  public private(set) var position: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init?(
    old: UInt64,
    new: UInt64,
    virtual: UInt64,
    level: UInt8,
    global: Bool,
    sv57: Bool,
    svvptc: Bool,
    extendedSoftwareBits: Bool = false
  ) {
    guard
      let edit = rvLiveEdit(
        old: old,
        new: new,
        level: level,
        sv57: sv57,
        svvptc: svvptc,
        extendedSoftwareBits: extendedSoftwareBits),
      let oldKind = rvEntryKind(
        old,
        level: level,
        sv57: sv57,
        extendedSoftwareBits: extendedSoftwareBits),
      let invalidation = rvLiveEditInvalidation(
        virtual: virtual, level: level, replaced: oldKind, global: global, sv57: sv57),
      let afterInvalid = rvLiveEditInvalidation(
        virtual: virtual, level: level, replaced: .invalid, global: global, sv57: sv57)
    else { return nil }
    self.edit = edit
    self.new = new
    self.invalidation = invalidation
    self.trailing = edit == .breakBeforeMake && !svvptc ? afterInvalid : nil
  }

  /// Steps this sequence has in total.
  @_semantics("tarwin.context.any")
  public var stepCount: Int {
    switch edit {
    case .unchanged: return 0
    case .store: return 1
    case .storeThenInvalidate: return 2
    case .breakBeforeMake: return trailing == nil ? 3 : 4
    }
  }

  @_semantics("tarwin.context.any")
  public var isFinished: Bool { Int(position) >= stepCount }

  /// The next step, or nil when the edit is complete. Call only after the
  /// previous step has finished.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> RvLiveEditStep? {
    guard !isFinished else { return nil }
    defer { position += 1 }
    switch (edit, position) {
    case (.store, _), (.storeThenInvalidate, 0), (.breakBeforeMake, 2):
      return .store(new)
    case (.breakBeforeMake, 0):
      return .store(0)
    case (.breakBeforeMake, 3):
      return .invalidate(trailing ?? invalidation)
    default:
      return .invalidate(invalidation)
    }
  }
}
