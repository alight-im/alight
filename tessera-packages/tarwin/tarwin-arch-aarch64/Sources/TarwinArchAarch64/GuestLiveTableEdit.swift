/// What a 16 KiB-granule stage-two descriptor is at a given architectural
/// level. Tarwin's stage-two regime starts the walk at level one or two, so
/// level zero never appears; table descriptors exist at levels one and two,
/// block leaves at level two (and at level one in the 52-bit format) and
/// page leaves at level three.
public enum ArmStage2DescriptorKind: UInt8, Equatable, Sendable {
  case invalid
  case table
  /// A block at level one or two, or a page at level three.
  case leaf
}

/// Classify `descriptor` at `level` (1...3). nil is a reserved encoding: any
/// use of level zero, a block encoding at level three, a block at level one
/// outside the 52-bit format, or a table encoding at level three. (At level
/// three the `0b11` encoding is a page; the table form does not exist.)
@_semantics("tarwin.context.any")
public func armStage2DescriptorKind(
  _ descriptor: UInt64, level: UInt8, format: ArmStage2DescriptorFormat = .bits48
) -> ArmStage2DescriptorKind? {
  guard level >= 1, level <= 3 else { return nil }
  switch descriptor & 3 {
  case 3: return level == 3 ? .leaf : .table
  case 1:
    return armStage2SupportsBlock(level: level, format: format) ? .leaf : nil
  default: return .invalid
  }
}

/// How an entry that a stage-two hardware walker can reach is changed from
/// one value to another. This mirrors the stage-one live-edit decision but
/// keeps stage-two identity rules distinct: there is no not-global scope or
/// attribute-index indirection at stage two, the permission bits are HAP or
/// scattered PI/PO indices, and a stage-one edit answer is never valid
/// evidence for a guest walker.
public enum ArmStage2LiveEdit: Equatable, Sendable {
  /// The values are equal. Nothing is written or invalidated.
  case unchanged
  /// The old entry is invalid, so no TLB or walk cache holds a translation
  /// of it. Store the new value; the stores are visible to walkers after a
  /// DSB.
  case store
  /// Store the new value, then invalidate. Until the invalidation completes
  /// a CPU may use either value, and both are correct translations.
  case storeThenInvalidate(leafOnly: Bool)
  /// Store the invalid descriptor, invalidate and wait for completion on
  /// every CPU that may hold this VMID's translations, then store the new
  /// value. The two values must never be usable at once.
  case breakBeforeMake(leafOnly: Bool)
}

/// The stage-two leaf bits whose change makes two cached translations of one
/// guest-physical address conflict rather than differ in rights or
/// accounting state. In-place-updatable state is exactly the permission and
/// accounting closure in both permission encodings: descriptor bits 6 and 7
/// (HAP, or PIIndex bit zero and the indirect dirty bit), the access flag
/// bit 10, bit 51 (DBM, or PIIndex bit one), the execute-permission bits 53
/// and 54 (XN, or PIIndex bits two and three) and the overlay-index bits
/// [62:59]. Everything else is identity here: the output address including
/// its 52-bit-format high bits in [9:8], the shareability field in the same
/// position in the 48-bit format, the memory type in [5:2] and the
/// contiguous hint bit 52 all change what a cached translation means rather
/// than what it permits. Type bits cannot differ inside one structural kind,
/// and software bits Tarwin never publishes remain zero in every canonical
/// leaf, so carrying them in the identity mask loses nothing.
private let armStage2LeafInPlaceMask: UInt64 = (1 << 6) | (1 << 7) | (1 << 10)
  | (1 << 51) | (1 << 53) | (1 << 54) | (UInt64(0xf) << 59)

/// Decide how to replace the live stage-two entry `old` with `new` at
/// architecturally numbered `level`.
///
/// Break-before-make is used for every change the architecture lists as
/// needing it and for every change this function cannot prove is outside
/// that list: a table replaced by a leaf or another table, a leaf replaced
/// by a table, and a leaf whose output address, contiguous size hint or
/// memory type changes. Only a leaf whose remaining fields change —
/// permissions in either encoding, access flag, dirty tracking state and
/// overlay index — is updated in place. nil is a reserved encoding or level
/// rather than a conservative guess.
///
/// `leafOnly` is false when the old entry is a table: the invalidation must
/// then also remove cached copies of the table descriptor and every walk
/// cache entry below it, over the whole span of the entry.
@_semantics("tarwin.context.any")
public func armStage2LiveEdit(
  old: UInt64, new: UInt64, level: UInt8, format: ArmStage2DescriptorFormat = .bits48
) -> ArmStage2LiveEdit? {
  guard let oldKind = armStage2DescriptorKind(old, level: level, format: format),
    let newKind = armStage2DescriptorKind(new, level: level, format: format)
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
    return (old ^ new) & ~armStage2LeafInPlaceMask == 0
      ? .storeThenInvalidate(leafOnly: true) : .breakBeforeMake(leafOnly: true)
  }
}

/// What one step of a stage-two live edit must invalidate. The VMID is part
/// of the operation because the TLBI instructions select that translation
/// context in VTTBR_EL2. VMID zero is valid here exactly as it is in
/// VTTBR_EL2: these instructions carry no VMID operand and therefore have
/// no zero-valued wildcard form. Ownership and uniqueness remain the
/// allocator's evidence, not a numeric reservation in the edit operation.
public enum ArmStage2LiveEditInvalidation: Equatable, Sendable {
  /// Every 16 KiB page of the guest-physical interval `[start, end)` in one
  /// VMID, with the last-level-only instruction when `leafOnly`.
  case pages(start: UInt64, end: UInt64, leafOnly: Bool, vmid: UInt16)
  /// Every stage-two translation of one VMID (TLBI VMID-scoped all). This is
  /// required when the per-page form would cost more broadcast instructions
  /// than one flush and the refills it causes.
  case guestAddressSpace(vmid: UInt16)
}

/// Most invalidation instructions one stage-two edit may issue before the
/// VMID's whole address space is flushed instead. Each is a broadcast that
/// every CPU holding the VMID serves; past this count one flush costs less.
public let armStage2LiveEditMaximumInvalidations: UInt64 = 512

/// The invalidation for an edit of the entry at `level` that translates
/// guest-physical `ipa`. nil is malformed evidence: an input width outside
/// the stage-two encoding or an address outside the input range of the
/// translation regime. The VMID's width and ownership are proved by the
/// exact translation context and allocator that admit the edit sequence.
@_semantics("tarwin.context.any")
public func armStage2LiveEditInvalidation(
  ipa: UInt64, level: UInt8, leafOnly: Bool, vmid: UInt16,
  inputAddressBits: UInt8, rangeInstructionsAvailable: Bool
) -> ArmStage2LiveEditInvalidation? {
  guard armStage2InputAddressBitsValid(inputAddressBits),
    let span = armStage2LevelBytes(level),
    ipa < UInt64(1) << inputAddressBits
  else { return nil }
  let start = ipa & ~(span - 1)
  // The span of the last entry of the input range can end exactly at the
  // input limit; prove the end did not wrap before publishing it as a
  // contiguous invalidation interval.
  let end = start &+ span
  guard end > start, end <= UInt64(1) << inputAddressBits else { return nil }
  let pages = span >> 14
  // One range instruction covers at most 2^21 pages (SCALE 3, NUM 31), and
  // the exact decomposition of an aligned power-of-two span needs no more
  // than a few instructions below that size.
  let instructions = rangeInstructionsAvailable ? max(pages >> 21, 1) : pages
  if instructions > armStage2LiveEditMaximumInvalidations {
    return .guestAddressSpace(vmid: vmid)
  }
  return .pages(start: start, end: end, leafOnly: leafOnly, vmid: vmid)
}

/// Admit execution of one live-edit invalidation through the architecture's
/// exact guest-shootdown surface. The live edit itself names only the VMID
/// because that is the identifier the allocator owns; execution needs the
/// whole control/root/VMID context because AArch64 TLBI operands do not
/// carry a VMID and must run with the correct VTTBR_EL2/VTCR_EL2 installed.
/// Nil is a VMID the allocator does not own, a context whose VMID is merely
/// numerically different, or an extent the exact context cannot encode. The
/// returned value is the same pinned request the remote shootdown routines
/// execute; this function never lowers the edit to a bare VMID or an
/// independent input-width guess.
@_semantics("tarwin.context.any")
public func armStage2LiveEditShootdown(
  _ invalidation: ArmStage2LiveEditInvalidation,
  context: ArmGuestTranslationContext,
  allocator: borrowing ArmVMIDAllocator,
  rangeInstructionsAvailable: Bool
) -> ArmGuestShootdown? {
  let vmid: UInt16
  let extent: ArmGuestShootdownExtent
  switch invalidation {
  case .pages(let start, let end, let leafOnly, let invalidationVMID):
    vmid = invalidationVMID
    extent = .pages(startIPA: start, endIPA: end, leafOnly: leafOnly)
  case .guestAddressSpace(let invalidationVMID):
    vmid = invalidationVMID
    extent = .context
  }
  guard context.vmid == vmid, allocator.owns(vmid) else { return nil }
  return ArmGuestShootdown(
    extent, context: context,
    rangeInstructionsAvailable: rangeInstructionsAvailable)
}

/// Machine-evidence form of `armStage2LiveEditShootdown`. FEAT_TLBIRANGE is
/// optional, so nonuniform or absent evidence still admits the exact extent
/// through the mandatory single-page fallback rather than refusing the edit
/// or rounding the interval.
@_semantics("tarwin.context.any")
public func armStage2LiveEditShootdown(
  _ invalidation: ArmStage2LiveEditInvalidation,
  context: ArmGuestTranslationContext,
  allocator: borrowing ArmVMIDAllocator,
  machine: ArmProcessorSetFeatures
) -> ArmGuestShootdown? {
  guard machine.supportsTarwin else { return nil }
  return armStage2LiveEditShootdown(
    invalidation, context: context, allocator: allocator,
    rangeInstructionsAvailable: machine.featureIsMachineWide(.tlbiRange))
}

/// One action of a stage-two live edit, in the order they must happen.
public enum ArmStage2LiveEditStep: Equatable, Sendable {
  /// Store `value` into the entry through the composition's gated writer.
  case store(UInt64)
  /// Issue the invalidation on every CPU that may hold this VMID's
  /// translations, then DSB ISH and ISB, before the next step.
  case invalidate(ArmStage2LiveEditInvalidation)
}

/// The ordered steps of one live stage-two entry edit. Construction requires
/// live ownership of the VMID from the machine-wide allocator, so an edit
/// cannot be admitted under a free, retiring or reserved translation
/// namespace. The caller still serializes edits of the table for the whole
/// sequence. A contiguous-hint translation is a group of architectural
/// entries: each has its own sequence, and composition breaks all of them
/// before making any of them.
public struct ArmStage2LiveEditSequence: Equatable, Sendable {
  public let edit: ArmStage2LiveEdit
  public let new: UInt64
  /// The fence that removes what the old entry let stage-two walkers cache.
  public let invalidation: ArmStage2LiveEditInvalidation
  public private(set) var position: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init?(
    old: UInt64, new: UInt64, ipa: UInt64, level: UInt8, vmid: UInt16,
    inputAddressBits: UInt8, allocator: borrowing ArmVMIDAllocator,
    rangeInstructionsAvailable: Bool, format: ArmStage2DescriptorFormat = .bits48
  ) {
    guard allocator.owns(vmid),
      let edit = armStage2LiveEdit(old: old, new: new, level: level, format: format)
    else { return nil }
    let leafOnly: Bool
    switch edit {
    case .unchanged, .store: leafOnly = true
    case .storeThenInvalidate(let leaf), .breakBeforeMake(let leaf): leafOnly = leaf
    }
    guard
      let invalidation = armStage2LiveEditInvalidation(
        ipa: ipa, level: level, leafOnly: leafOnly, vmid: vmid,
        inputAddressBits: inputAddressBits,
        rangeInstructionsAvailable: rangeInstructionsAvailable)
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
  /// previous step has finished on every CPU the invalidation names.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> ArmStage2LiveEditStep? {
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
