/// Live editing of x64 guest-physical translation tables: Intel extended
/// page tables (EPT) and AMD nested page tables (NPT).
///
/// Both formats are four-level walks over a 48-bit guest-physical space, and
/// both share the architectural fact that makes x64 live editing cheaper
/// than the rv64 G-stage rule: hardware never caches a translation or a
/// paging-structure entry for a not-present entry, so installing a
/// translation where none existed is a plain store. Neither format has a
/// granular guest-physical invalidation instruction, however. EPT retirement
/// is INVEPT scoped to the whole EPTP context (or the all-contexts fallback
/// admitted in `GuestShootdown.swift`); NPT retirement is the VMCB
/// TLB_CONTROL flush of the whole ASID consumed by the next VMRUN. The
/// invalidation one edit must complete is therefore uniform in scope, and
/// what the edit decision decides is ordering — whether the store may happen
/// in place or the entry must pass through not-present first — never the
/// width of the fence.
///
/// This surface is deliberately distinct from the stage-one live edit in
/// `LiveTableEdit.swift`: an EPTP or ASID translation context is not a
/// CR3/PCID address space, the present encoding differs per format, and a
/// stage-one edit answer is never valid evidence for a guest walker.

/// The guest-physical translation table format one live edit operates on.
/// The two x64 virtualization architectures spell presence and leaf metadata
/// differently even though their walk geometry is the same four levels.
public enum X64GuestTableFormat: UInt8, Equatable, Sendable {
  /// Intel extended page tables. An entry is present when any of the access
  /// bits [2:0] is set; leaf entries carry the memory type directly in
  /// [5:3].
  case ept
  /// AMD nested page tables, the ordinary AMD64 paging entry format: bit 0
  /// present, bit 1 write, bit 63 no-execute.
  case npt
}

/// What an x64 guest-physical translation entry is at a level counted from
/// the leaf: 0 is the final-table entry, 1 the next level up whose entries
/// may be 2 MiB leaves, 2 the level whose entries may be 1 GiB leaves and 3
/// the root level. Both Tarwin guest formats walk exactly four levels, so
/// level 4 does not exist.
public enum X64GuestEntryKind: UInt8, Equatable, Sendable {
  case notPresent
  case table
  /// A 4 KiB page at level 0, a 2 MiB page at level 1 or a 1 GiB page at
  /// level 2.
  case leaf
}

/// Classify `entry` of `format` at `level`. nil is a reserved structural
/// encoding — the large-leaf bit at the root level — or a level the walk
/// does not have. Memory-type and permission values are not part of the
/// structural kind: a present entry of unusual rights is still the
/// translation hardware would walk to, and the edit decision must order its
/// replacement correctly rather than refuse the evidence.
@_semantics("tarwin.context.any")
public func x64GuestEntryKind(
  _ entry: UInt64, level: UInt8, format: X64GuestTableFormat
) -> X64GuestEntryKind? {
  guard level <= 3 else { return nil }
  let present: Bool
  switch format {
  case .ept: present = entry & 7 != 0
  case .npt: present = entry & 1 != 0
  }
  guard present else { return .notPresent }
  if level == 0 { return .leaf }
  if entry & 0x80 == 0 { return .table }
  return level <= 2 ? .leaf : nil
}

/// Bytes of guest-physical space one entry at `level` translates. The
/// geometry is identical in both formats: nine bits of index per level over
/// a 4 KiB page.
@_semantics("tarwin.context.any")
public func x64GuestEntrySpan(level: UInt8) -> UInt64? {
  guard level <= 3 else { return nil }
  return UInt64(1) << (12 + 9 * UInt64(level))
}

/// How an entry that an EPT or NPT hardware walker can reach is changed
/// from one value to another.
public enum X64GuestLiveEdit: Equatable, Sendable {
  /// The values are equal. Nothing is written or invalidated.
  case unchanged
  /// The old entry is not present. x64 guest walkers cache nothing for a
  /// not-present entry, so storing the new value is the whole edit.
  case store
  /// Store the new value, then invalidate the translation context. Until
  /// the invalidation completes a CPU may use either value, and both are
  /// correct translations of the same frame.
  case storeThenInvalidate
  /// Store a not-present value, invalidate and wait for completion on every
  /// CPU that may hold this context's translations, then store the new
  /// value. The two values must never be usable at once.
  case breakBeforeMake
}

/// The EPT leaf bits whose motion is an in-place update of one translation
/// rather than a change of what the entry translates: the access rights
/// [2:0], the accessed bit 8 and dirty bit 9 of the EPTP shapes that enable
/// them, and the user-mode execute bit 10 of mode-based execute control.
/// Everything else — the frame, the memory type in [5:3], the ignore-PAT
/// bit 6, the sub-page and suppress-#VE architecture bits — changes what a
/// cached translation means, so its motion passes through not-present.
private let x64EPTLeafInPlaceMask: UInt64 = 0x7 | (1 << 8) | (1 << 9) | (1 << 10)

/// The NPT leaf bits whose motion is in-place accounting or permission
/// state, mirroring the stage-one rule for the same entry format: present,
/// read/write, user, accessed, dirty, the AVL and software bits, the
/// protection key and no-execute. The frame including the large-leaf PAT
/// position, the cache-control bits PWT/PCD/PAT and the global-scope bit
/// are identity: two cached translations differing there are different
/// translations.
private let x64NPTLeafIdentityMask: UInt64 = 0x000f_ffff_ffff_f198

/// Decide how to replace the live guest-table entry `old` with `new` at
/// `level` in `format`.
///
/// The ordering rule is the stage-one kernel fault rule restated for guest
/// walkers: two cached translations of one guest-physical address to
/// different frames must never be usable at once, because a CPU still
/// holding the old leaf writes the old frame while walker's accounting
/// state lands in the new one. x64 states no not-present caching for either
/// format, so invalid-to-valid motion is a plain store with no trailing
/// fence — there is no Svvptc-shaped admission question on this
/// architecture. Only a leaf whose in-place fields alone change is updated
/// in place; a replaced table, a kind change and an identity change all
/// pass through not-present. nil is a reserved encoding or level rather
/// than a conservative guess.
@_semantics("tarwin.context.any")
public func x64GuestLiveEdit(
  old: UInt64, new: UInt64, level: UInt8, format: X64GuestTableFormat
) -> X64GuestLiveEdit? {
  guard let oldKind = x64GuestEntryKind(old, level: level, format: format),
    let newKind = x64GuestEntryKind(new, level: level, format: format)
  else { return nil }
  if old == new { return .unchanged }
  switch (oldKind, newKind) {
  case (.notPresent, _):
    return .store
  case (_, .notPresent):
    return .storeThenInvalidate
  case (.table, _), (.leaf, .table):
    return .breakBeforeMake
  case (.leaf, .leaf):
    switch format {
    case .ept:
      return (old ^ new) & ~x64EPTLeafInPlaceMask == 0
        ? .storeThenInvalidate : .breakBeforeMake
    case .npt:
      return (old ^ new) & x64NPTLeafIdentityMask == 0
        ? .storeThenInvalidate : .breakBeforeMake
    }
  }
}

/// The exact AMD ASID lease whose VMRUN must consume a live-edit
/// TLB_CONTROL flush. AMD ASIDs are tags in one logical processor's TLB,
/// not machine-wide translation namespaces: the same number may concurrently
/// name another guest in another CPU's pool, and after a generation wrap the
/// same CPU's old entries are not ownership evidence for the new epoch. The
/// assignment's number, pool owner and generation therefore travel together.
public struct X64SVMLiveEditContext: Equatable, Sendable {
  /// Nonzero VMCB ASID of the lease.
  public let asid: UInt32
  /// CPU-pool generation of the lease.
  public let generation: UInt64
  /// Dense logical processor owning the pool that issued the lease.
  public let owner: UInt64

  /// Preserve the freshness proof of a lease produced by `X64SVMASIDPool`.
  /// Nil is evidence no correctly formed CPU-local pool could have issued:
  /// ASID or generation zero, or an owner outside Tarwin's dense processor
  /// namespace. The pool's count and serialization remain composition
  /// evidence; this value never turns a bare number into ownership.
  @_semantics("tarwin.context.any")
  public init?(assignment: X64SVMASIDAssignment) {
    guard assignment.asid != 0, assignment.generation != 0,
      X64LogicalProcessor.valid(assignment.owner)
    else { return nil }
    asid = assignment.asid
    generation = assignment.generation
    owner = assignment.owner
  }
}

/// The translation context one live edit's invalidation retires. This is
/// the exact context evidence of the owning guest root or lease: INVEPT's
/// EP4TA qualification is machine-wide because it names the EPT root itself,
/// while an SVM ASID is exact only as one CPU-local assignment triple. An
/// SVM value is one obligation for that owner's next suitable VMRUN, never
/// a broadcast token that can be carried to another CPU or reused after a
/// generation transition.
public enum X64GuestLiveEditTarget: Equatable, Sendable {
  /// One Intel EPT translation context, named by its EPTP in Tarwin's
  /// validated four-level shape.
  case ept(eptp: UInt64)
  /// One AMD SVM CPU-local translation lease. Composition derives one such
  /// target for every cached lease whose translations the shared guest
  /// physical edit may have reached; it does not widen one lease into a
  /// machine-wide ASID namespace.
  case svm(context: X64SVMLiveEditContext)

  @_semantics("tarwin.context.any")
  public var format: X64GuestTableFormat {
    switch self {
    case .ept: return .ept
    case .svm: return .npt
    }
  }
}

/// What one step of a guest live edit must invalidate. The scope is always
/// the whole context: neither architecture has a guest-physical-granular
/// retirement form, so the leaf-versus-table distinction that sizes other
/// architectures' fences has no x64 guest expression. Broadening beyond the
/// one context — all-contexts INVEPT when the single extent is absent, or
/// the all-ASIDs TLB control without flush-by-ASID evidence — is admitted
/// per CPU by `X64EPTShootdown` and `X64SVMTLBFlush` at execution time and
/// is not this surface's decision.
public enum X64GuestLiveEditInvalidation: Equatable, Sendable {
  /// Every translation derived from this EPTP, on every logical CPU that
  /// may hold one.
  case eptContext(eptp: UInt64)
  /// Every translation of this exact CPU-local ASID lease, global-scope
  /// guest entries included. The operation is consumed by VMRUN on the
  /// lease's owning logical CPU; it is not evidence about the same numeric
  /// ASID in another CPU pool or generation.
  case svmCurrentASID(context: X64SVMLiveEditContext)
}

/// The invalidation an edit in `target`'s context must complete before the
/// sequence continues. Validation is of the context evidence alone: the
/// uniform scope means no geometry input can refine it, but malformed
/// context evidence — an EPTP outside the discovered physical width or with
/// the wrong shape — is nil rather than a fence scoped to the wrong guest.
/// The SVM lease value is already validated at construction; its number,
/// owner and generation are inseparable here because TLB_CONTROL has no
/// operand that could re-scope the operation after they are separated.
@_semantics("tarwin.context.any")
public func x64GuestLiveEditInvalidation(
  target: X64GuestLiveEditTarget, physicalBits: UInt8
) -> X64GuestLiveEditInvalidation? {
  switch target {
  case .ept(let eptp):
    guard x64EPTPValid(eptp, physicalBits: physicalBits) else { return nil }
    return .eptContext(eptp: eptp)
  case .svm(let context):
    return .svmCurrentASID(context: context)
  }
}

/// The SVM half of one live edit's invalidation, after CPU capability
/// admission. `context` remains part of the value because the flush control
/// byte alone is not scoped evidence: it must be joined into the VMRUN of
/// the vCPU entering under this exact lease on this exact CPU pool.
public struct X64SVMLiveEditFlush: Equatable, Sendable {
  public let context: X64SVMLiveEditContext
  public let flush: X64SVMTLBFlush

  /// Bind an admitted flush to the lease it retires. The non-global form is
  /// never sufficient for a guest-physical table edit: NPT translations may
  /// carry global-scope guest entries, and dropping them would leave the old
  /// translation usable after the sequence continued. The all-ASIDs forms
  /// are correct broad evidence.
  @_semantics("tarwin.context.any")
  public init?(context: X64SVMLiveEditContext, flush: X64SVMTLBFlush) {
    guard flush != .currentASIDNonGlobal else { return nil }
    self.context = context
    self.flush = flush
  }

  /// Join this edit obligation with a TLB_CONTROL operation already pending
  /// for the same VMRUN. No operation may overwrite another: generation-wrap
  /// and independent edit obligations are retired by the narrowest operation
  /// covering both, exactly as `x64SVMTLBControlJoin` defines.
  @_semantics("tarwin.context.any")
  public func controlJoining(
    pending: X64SVMTLBControlOperation
  ) -> X64SVMTLBControlOperation {
    x64SVMTLBControlJoin(pending, flush.operation)
  }
}

/// Admit the EPT execution of one live-edit invalidation. Only the matching
/// context form can execute; an SVM lease has no INVEPT interpretation. The
/// returned value already records whether hardware required the broad
/// all-contexts fallback.
@_semantics("tarwin.context.any")
public func x64GuestLiveEditEPTShootdown(
  _ invalidation: X64GuestLiveEditInvalidation,
  capabilities: X64EPTInvalidationCapabilities,
  physicalBits: UInt8
) -> X64EPTShootdown? {
  guard case .eptContext(let eptp) = invalidation else { return nil }
  return X64EPTShootdown(
    .context(eptp: eptp), capabilities: capabilities, physicalBits: physicalBits)
}

/// Admit the SVM execution of one live-edit invalidation. The request is
/// always the current ASID including global-scope entries; hardware without
/// selective flush-by-ASID evidence produces the exact all-ASIDs fallback in
/// the returned value. The caller joins it with any pending control of the
/// VMRUN rather than storing it over that control.
@_semantics("tarwin.context.any")
public func x64GuestLiveEditSVMFlush(
  _ invalidation: X64GuestLiveEditInvalidation,
  capabilities: X64SVMTLBFlushCapabilities
) -> X64SVMLiveEditFlush? {
  guard case .svmCurrentASID(let context) = invalidation else { return nil }
  let flush = x64SVMTLBFlush(.currentASID, capabilities: capabilities)
  return X64SVMLiveEditFlush(context: context, flush: flush)
}

/// One action of a guest-table live edit, in the order it must happen.
public enum X64GuestLiveEditStep: Equatable, Sendable {
  /// Store `value` into the table entry through the composition's gated
  /// writer.
  case store(UInt64)
  /// Execute the invalidation where this context's translations may be
  /// held — the admitted `X64EPTShootdown` on every logical CPU for EPT, or
  /// the VMRUN-consumed `X64SVMTLBFlush` on the SVM lease's owning CPU — and
  /// wait for completion before the next step.
  case invalidate(X64GuestLiveEditInvalidation)
}

/// The ordered steps of one live guest-table entry edit.
///
/// The break-before-make sequence has no trailing invalidation after the
/// final store: x64 walkers never cache a not-present entry, so the zero
/// the sequence passes through cannot linger in any TLB once the make is
/// visible. The caller serializes edits of the table for the whole sequence
/// and owns the guest root's liveness — the entry cannot be edited here
/// after the EPTP context or every relevant SVM lease epoch has been retired
/// for reuse, because retire-then-reuse is exactly the covering-invalidation
/// protocol the identifier pools and shootdown surfaces implement. One SVM
/// sequence is exact for one CPU-local lease; a shared guest-physical edit
/// composes one obligation for every lease whose cached translations may
/// have reached the entry.
public struct X64GuestLiveEditSequence: Equatable, Sendable {
  public let edit: X64GuestLiveEdit
  public let new: UInt64
  /// The context retirement that removes what the old entry let walkers
  /// cache.
  public let invalidation: X64GuestLiveEditInvalidation
  public private(set) var position: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init?(
    old: UInt64,
    new: UInt64,
    guestPhysical: UInt64,
    level: UInt8,
    target: X64GuestLiveEditTarget,
    physicalBits: UInt8
  ) {
    guard let span = x64GuestEntrySpan(level: level),
      let edit = x64GuestLiveEdit(
        old: old, new: new, level: level, format: target.format),
      let invalidation = x64GuestLiveEditInvalidation(
        target: target, physicalBits: physicalBits)
    else { return nil }
    // The edited entry must lie inside the four-level guest-physical space:
    // its natural base and its last byte are below 2^48. An address outside
    // the walk is malformed evidence about where the entry lives, not a
    // reason to guess.
    let base = guestPhysical & ~(span - 1)
    guard base < UInt64(1) << 48, span <= (UInt64(1) << 48) - base else { return nil }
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

  /// The next step, or nil after completion. The composition must wait for
  /// every invalidation step to complete on every CPU it was posted to
  /// before requesting the following step.
  @_semantics("tarwin.context.any")
  public mutating func nextStep() -> X64GuestLiveEditStep? {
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
