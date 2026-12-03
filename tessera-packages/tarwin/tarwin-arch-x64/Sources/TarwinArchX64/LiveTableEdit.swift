/// What an x64 paging-structure entry is at a given level, counted from the
/// leaf: 0 is a page-table entry, 1 a page-directory entry, 2 a
/// page-directory-pointer entry, 3 a PML4 entry and 4 a PML5 entry.
public enum X64EntryKind: UInt8, Equatable, Sendable {
  case notPresent
  case table
  /// A 4 KiB page at level 0, a 2 MiB page at level 1 or a 1 GiB page at
  /// level 2.
  case leaf
}

/// Classify `entry` at `level`. nil is a reserved encoding (the page-size
/// bit in a PML4 or PML5 entry) or a level the paging mode does not have.
@_semantics("tarwin.context.any")
public func x64EntryKind(_ entry: UInt64, level: UInt8, la57: Bool) -> X64EntryKind? {
  guard level <= (la57 ? 4 : 3) else { return nil }
  if entry & 1 == 0 { return .notPresent }
  if level == 0 { return .leaf }
  if entry & 0x80 == 0 { return .table }
  return level <= 2 ? .leaf : nil
}

/// Bytes of linear address space one entry at `level` translates.
@_semantics("tarwin.context.any")
public func x64EntrySpan(level: UInt8, la57: Bool) -> UInt64? {
  guard level <= (la57 ? 4 : 3) else { return nil }
  return UInt64(1) << (12 + 9 * UInt64(level))
}

/// How an entry that hardware walkers can reach is changed from one value to
/// another (decision AX-048).
public enum X64LiveEdit: Equatable, Sendable {
  /// The values are equal. Nothing is written or invalidated.
  case unchanged
  /// The old entry is not present. x64 caches no translation and no
  /// paging-structure entry for a not-present entry, so storing the new
  /// value is the whole edit.
  case store
  /// Store the new value, then invalidate. Until the invalidation completes
  /// a CPU may use either value, and both are correct translations.
  case storeThenInvalidate(leafOnly: Bool)
  /// Store zero, invalidate and wait for completion on every CPU, then store
  /// the new value. The two values must never be usable at once.
  case breakBeforeMake(leafOnly: Bool)
}

/// The leaf fields whose change makes the old and new entries different
/// translations rather than the same translation with other rights: the
/// frame [51:12] (which at levels 1 and 2 also holds PAT at bit 12), the
/// cache controls PWT [3], PCD [4] and bit 7 (PAT at level 0), and the global
/// scope [8].
private let x64LeafIdentityMask: UInt64 = 0x000f_ffff_ffff_f198

/// Decide how to replace the live entry `old` with `new` at `level`.
///
/// x64 states no break-before-make rule, but two cached translations of one
/// address to different frames are a kernel fault all the same: a CPU still
/// holding the old leaf writes the old frame, and its walker may set the
/// dirty bit in the new entry for a write that went to the old frame.
/// Replacing a table or changing what a leaf translates to therefore goes
/// through a not-present entry. Only a leaf whose remaining fields change
/// (present-with-rights, user, accessed, dirty, protection key,
/// execute-disable and software bits) is updated in place.
///
/// `leafOnly` is false when the old entry is a table: the invalidation must
/// then also remove the paging-structure caches' copies of it and every
/// translation that was reached through it. nil means a reserved encoding or
/// level.
@_semantics("tarwin.context.any")
public func x64LiveEdit(old: UInt64, new: UInt64, level: UInt8, la57: Bool) -> X64LiveEdit? {
  guard let oldKind = x64EntryKind(old, level: level, la57: la57),
    let newKind = x64EntryKind(new, level: level, la57: la57)
  else { return nil }
  if old == new { return .unchanged }
  switch (oldKind, newKind) {
  case (.notPresent, _):
    return .store
  case (.table, .notPresent):
    return .storeThenInvalidate(leafOnly: false)
  case (.leaf, .notPresent):
    return .storeThenInvalidate(leafOnly: true)
  case (.table, _):
    return .breakBeforeMake(leafOnly: false)
  case (.leaf, .table):
    return .breakBeforeMake(leafOnly: true)
  case (.leaf, .leaf):
    return (old ^ new) & x64LeafIdentityMask == 0
      ? .storeThenInvalidate(leafOnly: true) : .breakBeforeMake(leafOnly: true)
  }
}

/// What must be invalidated for one live edit.
public enum X64LiveEditInvalidation: Equatable, Sendable {
  /// One INVLPG (or one INVLPGB page) at `start` and at every `stride` bytes
  /// after it below `end`; `end` is zero when the span ends at 2^64.
  /// `leafOnly` lets INVLPGB keep the paging-structure caches (its
  /// final-translation-only bit); INVLPG always drops them.
  case pages(start: UInt64, end: UInt64, stride: UInt64, leafOnly: Bool)
  /// Every non-global translation of the address space's PCID.
  case addressSpace
  /// Every translation including global ones.
  case everything
}

/// Most page invalidations one edit may issue before the whole address
/// space is flushed instead.
public let x64LiveEditMaximumInvalidations: UInt64 = 512

/// The invalidation for an edit of the entry at `level` that translates
/// `virtual`. A leaf is one translation whatever its size, so one
/// invalidation of its first address removes it. A table is every 4 KiB
/// page beneath it: the translations cached through it may be of any size,
/// and one invalidation per 4 KiB page removes them all. `global` says the
/// translations carry the global bit (kernel half), which a PCID flush
/// would miss.
@_semantics("tarwin.context.any")
public func x64LiveEditInvalidation(
  virtual: UInt64, level: UInt8, leafOnly: Bool, global: Bool, la57: Bool
) -> X64LiveEditInvalidation? {
  guard let span = x64EntrySpan(level: level, la57: la57),
    x64InvlpgCanonical(virtual & ~4095, la57: la57) != nil
  else { return nil }
  let start = virtual & ~(span - 1)
  let stride = leafOnly ? span : 4096
  if span / stride > x64LiveEditMaximumInvalidations {
    return global ? .everything : .addressSpace
  }
  return .pages(start: start, end: start &+ span, stride: stride, leafOnly: leafOnly)
}

/// One action of a live edit, in the order they must happen.
public enum X64LiveEditStep: Equatable, Sendable {
  /// Store `value` into the entry through the gated writer (section 25.2.1).
  case store(UInt64)
  /// Issue the invalidation on every CPU that may hold the translation and
  /// wait for it (TLBSYNC after INVLPGB, the shootdown acknowledgment
  /// otherwise) before the next step.
  case invalidate(X64LiveEditInvalidation)
}

/// The steps of one live edit. The caller holds the lock that serializes
/// edits of this table for the whole sequence, so the entry cannot change
/// between steps other than by a walker setting accessed or dirty.
public struct X64LiveEditSequence: Equatable, Sendable {
  public let edit: X64LiveEdit
  public let new: UInt64
  public let invalidation: X64LiveEditInvalidation
  public private(set) var position: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init?(
    old: UInt64, new: UInt64, virtual: UInt64, level: UInt8, global: Bool, la57: Bool
  ) {
    guard let edit = x64LiveEdit(old: old, new: new, level: level, la57: la57) else { return nil }
    let leafOnly: Bool
    switch edit {
    case .unchanged, .store: leafOnly = true
    case .storeThenInvalidate(let leaf), .breakBeforeMake(let leaf): leafOnly = leaf
    }
    guard
      let invalidation = x64LiveEditInvalidation(
        virtual: virtual, level: level, leafOnly: leafOnly, global: global, la57: la57)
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
  public mutating func nextStep() -> X64LiveEditStep? {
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
