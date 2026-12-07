/// How an entry that a G-stage hardware walker can reach is changed from one
/// architectural value to another. This mirrors the stage-one live-edit state
/// machine but keeps x4 address widths, VMID invalidation and G-stage leaf
/// rules distinct; an Sv48/Sv57 user-edit result is never valid evidence for
/// a guest walker.
public enum Rv64GuestLiveEdit: Equatable, Sendable {
  /// The values are equal. Nothing is written or invalidated.
  case unchanged
  /// Storing the new value is the whole edit: the old entry is empty and
  /// either the new one is empty too or the hart has Svvptc.
  case store
  /// Store the new value, then invalidate. Until invalidation completes a
  /// hart may use either value, and both are acceptable.
  case storeThenInvalidate
  /// Store zero, invalidate and wait for completion on every hart, then
  /// store the new value. The two translations must never be usable at once.
  case breakBeforeMake
}

/// The G-stage leaf fields whose change makes old and new entries different
/// translations rather than one translation with changed rights or
/// accounting state: the frame PPN, memory type and NAPOT size. U and G do
/// not appear in this mask because valid Tarwin G-stage leaves always carry
/// U and never carry G; any entry violating either rule is malformed before
/// the edit decision.
private let rv64GuestLeafIdentityMask: UInt64 = 0xe03f_ffff_ffff_fc00

@_semantics("tarwin.context.any")
private func rv64GuestLiveEntryKind(
  _ entry: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  extendedSoftwareBits: Bool
) -> Rv64GuestEntryKind? {
  let kind = rv64GuestEntryKind(
    entry,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits)
  return kind == .malformed ? nil : kind
}

/// Decide how to replace the live x4 entry `old` with `new` at a level
/// counted from the final leaf. The same architectural caching rule as
/// stage one applies: cached use of either old or new rights is harmless for
/// an in-place rights/A/D update, while a frame, memory-type or NAPOT change
/// must pass through invalid with a completed HFENCE before the make. nil is
/// malformed architectural evidence rather than a conservative guess.
@_semantics("tarwin.context.any")
public func rv64GuestLiveEdit(
  old: UInt64,
  new: UInt64,
  levelFromLeaf: UInt8,
  mode: Rv64GuestTranslationMode,
  svvptc: Bool,
  extendedSoftwareBits: Bool = false
) -> Rv64GuestLiveEdit? {
  guard let oldKind = rv64GuestLiveEntryKind(
    old,
    levelFromLeaf: levelFromLeaf,
    mode: mode,
    extendedSoftwareBits: extendedSoftwareBits),
    let newKind = rv64GuestLiveEntryKind(
      new,
      levelFromLeaf: levelFromLeaf,
      mode: mode,
      extendedSoftwareBits: extendedSoftwareBits)
  else { return nil }
  if old == new { return .unchanged }
  switch (oldKind, newKind) {
  case (.malformed, _), (_, .malformed):
    return nil
  case (.empty, .empty):
    return .store
  case (.empty, _):
    return svvptc ? .store : .storeThenInvalidate
  case (_, .empty):
    return .storeThenInvalidate
  case (.branch, _), (.leaf, .branch):
    return .breakBeforeMake
  case (.leaf, .leaf):
    return (old ^ new) & rv64GuestLeafIdentityMask == 0
      ? .storeThenInvalidate : .breakBeforeMake
  }
}

/// What one step of a G-stage live edit must invalidate. The VMID is part of
/// the operation because HFENCE.GVMA rs2 selects that translation context.
/// Tarwin-owned live edits never use VMID zero: the same operand value is
/// architectural wildcard evidence, not a fence scoped to one guest.
public enum Rv64GuestLiveEditInvalidation: Equatable, Sendable {
  /// One guest-physical translation in one VMID. The address is the natural
  /// base of the edited leaf when that leaf is large.
  case page(guestPhysical: UInt64, vmid: UInt16)
  /// Every guest-physical translation of one VMID. This is required for a
  /// changed branch, an empty non-leaf entry and page zero, whose single-page
  /// HFENCE form is architecturally unrepresentable because rs1=x0 means all.
  case guestAddressSpace(vmid: UInt16)
}

/// The invalidation after an entry of kind `replaced` at one x4 level is
/// overwritten. Branch entries cover an implementation-unknown population
/// below them, so the architecture directs the broad form; a leaf is exactly
/// one translation whatever its size.
@_semantics("tarwin.context.any")
public func rv64GuestLiveEditInvalidation(
  guestPhysical: UInt64,
  levelFromLeaf: UInt8,
  replaced: Rv64GuestEntryKind,
  mode: Rv64GuestTranslationMode,
  vmid: UInt16
) -> Rv64GuestLiveEditInvalidation? {
  // Tarwin never composes a guest under VMID zero: in HFENCE.GVMA that
  // operand is the all-VMID wildcard, so a fence apparently scoped to the
  // owner would invalidate every guest on the hart.
  guard vmid != 0, rvGuestVMIDValid(vmid),
    replaced != .malformed,
    let top = Rv64GuestTranslationGeometry.topLevel(mode),
    levelFromLeaf <= top,
    rv64GuestPhysicalRangeValid(guestPhysical, bytes: 1, mode: mode)
  else { return nil }
  if replaced == .leaf || levelFromLeaf == 0 {
    let span = UInt64(1) << (12 + UInt64(levelFromLeaf) * 9)
    let base = guestPhysical & ~(span - 1)
    if base != 0 { return .page(guestPhysical: base, vmid: vmid) }
  }
  return .guestAddressSpace(vmid: vmid)
}

/// One action of a G-stage live edit, in the order it must happen.
public enum Rv64GuestLiveEditStep: Equatable, Sendable {
  /// Store `value` into the table entry through the composition's gated writer.
  case store(UInt64)
  /// Issue HFENCE.GVMA on every hart that may hold this VMID's translation
  /// and wait for completion before the next step.
  case invalidate(Rv64GuestLiveEditInvalidation)
}

/// The ordered steps of one live x4 entry edit. Construction requires live
/// ownership of the VMID from the machine-wide allocator, so an edit cannot
/// be admitted under a free, retiring or reserved translation namespace. The
/// caller still serializes edits of the table for the whole sequence. A NAPOT
/// translation is sixteen architectural entries: each has its own sequence,
/// and composition breaks all sixteen before making any of them.
public struct Rv64GuestLiveEditSequence: Equatable, Sendable {
  public let edit: Rv64GuestLiveEdit
  public let new: UInt64
  /// The fence that removes what the old entry let G-stage walkers cache.
  public let invalidation: Rv64GuestLiveEditInvalidation
  /// The fence after a valid entry is stored over the empty one that
  /// break-before-make left, on a hart without Svvptc; nil otherwise.
  public let trailing: Rv64GuestLiveEditInvalidation?
  public private(set) var position: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init?(
    old: UInt64,
    new: UInt64,
    guestPhysical: UInt64,
    levelFromLeaf: UInt8,
    mode: Rv64GuestTranslationMode,
    vmid: UInt16,
    allocator: borrowing Rv64VMIDAllocator,
    svvptc: Bool,
    extendedSoftwareBits: Bool = false
  ) {
    guard allocator.owns(vmid),
      let edit = rv64GuestLiveEdit(
        old: old,
        new: new,
        levelFromLeaf: levelFromLeaf,
        mode: mode,
        svvptc: svvptc,
        extendedSoftwareBits: extendedSoftwareBits),
      let oldKind = rv64GuestLiveEntryKind(
        old,
        levelFromLeaf: levelFromLeaf,
        mode: mode,
        extendedSoftwareBits: extendedSoftwareBits),
      let invalidation = rv64GuestLiveEditInvalidation(
        guestPhysical: guestPhysical, levelFromLeaf: levelFromLeaf,
        replaced: oldKind, mode: mode, vmid: vmid),
      let afterEmpty = rv64GuestLiveEditInvalidation(
        guestPhysical: guestPhysical, levelFromLeaf: levelFromLeaf,
        replaced: .empty, mode: mode, vmid: vmid)
    else { return nil }
    self.edit = edit
    self.new = new
    self.invalidation = invalidation
    self.trailing = edit == .breakBeforeMake && !svvptc ? afterEmpty : nil
  }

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

  /// The next step, or nil after completion. The composition must wait for
  /// every invalidation step before requesting the following step.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> Rv64GuestLiveEditStep? {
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
