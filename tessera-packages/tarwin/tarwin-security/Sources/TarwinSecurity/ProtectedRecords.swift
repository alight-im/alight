// Raw-record validation for the protected data the gated writer changes
// besides page tables (Tarwin.md section 25.2: "code-signing state,
// entitlement records, handle rights of resources: written only through the
// gated writer"; section 25.2.1: the writer "validates every write against
// the invariants of the data it protects").
//
// Each record has a fixed layout of little-endian 64-bit words in a page the
// kernel maps read-only. A write is decided from two things only: the words
// the protected page holds now, read inside the gate's masked window, and
// the words about to be stored. A caller therefore cannot describe a change
// as harmless and store something else, and cannot supply a convenient idea
// of the record's previous contents.
//
// Decoding is fail-closed. A record whose words satisfy no layout rule grants
// nothing, and the only write it accepts is the one that clears it.
//
// Stores are ordered so that a record interrupted between two words (a
// failing alias, a machine check) never grants more than either the old or
// the new record: the word that makes a record live is stored last when a
// record is made, and first when it is cleared. Those are memory-ordering
// edges, not merely program order: data words are release-ordered before a
// live defining word, erasure is ordered after a clearing defining word, and
// a reader acquire-orders every dependent word after the defining word it
// accepts. Public decoding is a bounded coherent reread, so authority never
// comes from words torn across withdrawal and same-slot reuse.

// MARK: Code-signing state

public enum CodeSigningRecordState: UInt8, Equatable, Sendable {
  /// The slot names no image.
  case empty = 0
  /// The loader authenticated the image and is mapping it; nothing executes.
  case loading = 1
  /// Pages of the image may be verified and published executable.
  case executable = 2
  /// A page failed verification. Permanent for this image instance.
  case invalid = 3
}

/// Where executable pages of the image come from (section 25.3 rule 1).
public enum CodeSigningSource: UInt8, Equatable, Sendable {
  case verifiedImage = 1
  case sealedCompileCode = 2
}

/// The 256-bit build identifier of an image as four little-endian words.
public struct CodeSigningIdentity: Equatable, Sendable {
  public let w0: UInt64
  public let w1: UInt64
  public let w2: UInt64
  public let w3: UInt64

  public init(_ w0: UInt64, _ w1: UInt64, _ w2: UInt64, _ w3: UInt64) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
  }

  public var isZero: Bool { w0 | w1 | w2 | w3 == 0 }
}

/// One code-signing record: eight words.
///
/// | Word | Content |
/// | --- | --- |
/// | 0 | bits 0–7 state, bits 8–15 source, bits 16–31 zero, bits 32–63 train |
/// | 1–4 | build identifier |
/// | 5 | canonical byte count the identifier covers |
/// | 6 | generation: how many images this slot has named |
/// | 7 | zero |
///
/// An empty record keeps only its generation, so a reference made of slot
/// and generation never names a later image in the same slot.
public struct CodeSigningRecord: Equatable, Sendable {
  public static let wordCount = 8

  public let state: CodeSigningRecordState
  public let source: CodeSigningSource?
  public let train: UInt32
  public let identity: CodeSigningIdentity
  public let canonicalByteCount: UInt64
  public let generation: UInt64

  private init(
    state: CodeSigningRecordState, source: CodeSigningSource?, train: UInt32,
    identity: CodeSigningIdentity, canonicalByteCount: UInt64, generation: UInt64
  ) {
    self.state = state
    self.source = source
    self.train = train
    self.identity = identity
    self.canonicalByteCount = canonicalByteCount
    self.generation = generation
  }

  /// A slot that has never named an image.
  public static var unused: CodeSigningRecord {
    CodeSigningRecord(
      state: .empty, source: nil, train: 0, identity: CodeSigningIdentity(0, 0, 0, 0),
      canonicalByteCount: 0, generation: 0)
  }

  /// Decode the words a slot holds as one coherent incarnation. Nil when
  /// they satisfy no layout rule or cannot be validated as one incarnation.
  /// The bounded reread excludes a copy torn across withdrawal and same-slot
  /// reuse, so this initializer is safe for authority decisions as well as
  /// validating writers.
  public init?(load: (Int) -> UInt64) {
    guard let record = coherentProtectedRecord({ CodeSigningRecord(rawLoad: load) })
    else { return nil }
    self = record
  }

  /// One ordered copy of the slot, before incarnation validation.
  fileprivate init?(rawLoad load: (Int) -> UInt64) {
    let head = load(0)
    // The state/source/train word is the defining word of the record. Every
    // dependent byte copied after this edge belongs, on a correctly ordered
    // machine, to the incarnation whose defining word was just read.
    protectedMemoryFenceAcquire()
    guard let state = CodeSigningRecordState(rawValue: UInt8(truncatingIfNeeded: head)),
      head >> 16 & 0xFFFF == 0, load(7) == 0
    else { return nil }
    let sourceByte = UInt8(truncatingIfNeeded: head >> 8)
    let train = UInt32(truncatingIfNeeded: head >> 32)
    let identity = CodeSigningIdentity(load(1), load(2), load(3), load(4))
    let byteCount = load(5)
    let generation = load(6)
    if state == .empty {
      guard sourceByte == 0, train == 0, identity.isZero, byteCount == 0 else { return nil }
      self.init(
        state: .empty, source: nil, train: 0, identity: identity, canonicalByteCount: 0,
        generation: generation)
      return
    }
    guard let source = CodeSigningSource(rawValue: sourceByte), !identity.isZero,
      byteCount != 0, generation != 0
    else { return nil }
    self.init(
      state: state, source: source, train: train, identity: identity,
      canonicalByteCount: byteCount, generation: generation)
  }

  public func word(_ index: Int) -> UInt64 {
    switch index {
    case 0:
      return UInt64(state.rawValue) | UInt64(source?.rawValue ?? 0) << 8 | UInt64(train) << 32
    case 1: return identity.w0
    case 2: return identity.w1
    case 3: return identity.w2
    case 4: return identity.w3
    case 5: return canonicalByteCount
    case 6: return generation
    default: return 0
    }
  }

  /// The record that names a newly authenticated image in this (empty) slot.
  /// Nil when the slot is not empty, the image has no identity or size, or
  /// the generation is exhausted.
  public func naming(
    source: CodeSigningSource, identity: CodeSigningIdentity, canonicalByteCount: UInt64,
    train: UInt32
  ) -> CodeSigningRecord? {
    guard state == .empty, !identity.isZero, canonicalByteCount != 0, generation != UInt64.max
    else { return nil }
    return CodeSigningRecord(
      state: .loading, source: source, train: train, identity: identity,
      canonicalByteCount: canonicalByteCount, generation: generation + 1)
  }

  /// The same image in another state. The transition itself is judged by
  /// `codeSigningRecordWriteAllowed`, not here.
  public func inState(_ next: CodeSigningRecordState) -> CodeSigningRecord {
    if next == .empty { return emptied }
    return CodeSigningRecord(
      state: next, source: source, train: train, identity: identity,
      canonicalByteCount: canonicalByteCount, generation: generation)
  }

  /// The slot after the image is unloaded.
  public var emptied: CodeSigningRecord {
    CodeSigningRecord(
      state: .empty, source: nil, train: 0, identity: CodeSigningIdentity(0, 0, 0, 0),
      canonicalByteCount: 0, generation: generation)
  }

  func sameImage(_ other: CodeSigningRecord) -> Bool {
    source == other.source && train == other.train && identity == other.identity
      && canonicalByteCount == other.canonicalByteCount && generation == other.generation
  }
}

/// Whether storing `new` over the slot `load` reads is a legal change of
/// code-signing state:
///
/// - an empty slot may only come to name an image that is `loading`, under
///   the next generation;
/// - a `loading` image may become `executable` or `invalid`;
/// - an `executable` image may become `invalid`;
/// - an `invalid` image never becomes anything but an empty slot;
/// - any image may be unloaded, leaving an empty slot of the same generation;
/// - the image a live record names (source, train, identifier, size,
///   generation) never changes in place;
/// - words that decode to nothing may only be replaced by an empty slot that
///   keeps the stored generation word.
public func codeSigningRecordWriteAllowed(
  _ new: CodeSigningRecord, over load: (Int) -> UInt64
) -> Bool {
  guard let old = CodeSigningRecord(load: load) else {
    return new.state == .empty && new.generation == load(6)
  }
  if new.state == .empty {
    return old.state != .empty && new.generation == old.generation
  }
  switch old.state {
  case .empty:
    return new.state == .loading && old.generation != UInt64.max
      && new.generation == old.generation + 1 && new.source != nil && !new.identity.isZero
      && new.canonicalByteCount != 0
  case .loading:
    return (new.state == .executable || new.state == .invalid) && new.sameImage(old)
  case .executable:
    return new.state == .invalid && new.sameImage(old)
  case .invalid:
    return false
  }
}

/// Maximum first decodes of one record before persistent mutation evidence is
/// answered as no record. Four is a fixed latency bound far beyond the one
/// mutation a serialized writer can normally race with a reader.
private let protectedRecordReadAttempts = 4

/// Read one protected record as one coherent incarnation. A first decode
/// can otherwise be a mixture of a withdrawal and the installation that
/// follows it: the defining word may have been read before withdrawal while
/// later data words come from the next owner or generation. Equality of a
/// validation decode is meaningful because every mutation is irreversible —
/// generations only advance, code-signing states only move toward empty,
/// entitlement owners are never reused, narrowing never restores rights and
/// resource object identifiers are never reused. If a mutation intervenes, the
/// second decode therefore cannot equal the mixed first decode. A malformed
/// or persistently changing record is no answer rather than a mixture.
///
/// The sequentially consistent fence keeps the validation decode after the
/// first decode; each decode acquire-orders its dependent words behind its
/// defining word. Four attempts bound the work when an adversarial or
/// corrupt writer pattern keeps the slot changing; writers themselves are
/// serialized, so a normally idle record is validated in two passes.
@_semantics("tarwin.context.any")
@inline(__always)
func coherentProtectedRecord<Record: Equatable>(_ decode: () -> Record?) -> Record? {
  var attempts = 0
  while attempts < protectedRecordReadAttempts {
    guard let first = decode() else { return nil }
    protectedMemoryFenceSeqCst()
    guard let second = decode() else { return nil }
    if first == second { return first }
    attempts += 1
  }
  return nil
}

/// Whether the slot `load` reads lets pages of exactly this image instance be
/// verified and published executable. The pager asks on every page-in; a slot
/// that was emptied and reused carries another generation and answers no.
public func codeSigningRecordPermitsExecution(
  identity: CodeSigningIdentity, generation: UInt64, load: (Int) -> UInt64
) -> Bool {
  guard let record = CodeSigningRecord(load: load) else { return false }
  return record.state == .executable && record.identity == identity
    && record.generation == generation
}

// MARK: Entitlement records

/// One process's entitlement record: four words — the owning process's
/// kernel object identifier (zero when the slot is empty), the mask its
/// executable's signed entitlement note grants, its job's ceiling, and the
/// effective mask the kernel's checks read.
public struct EntitlementRecord: Equatable, Sendable {
  public static let wordCount = 4

  public let owner: UInt64
  public let signedMask: UInt64
  public let jobCeiling: UInt64
  public let effective: UInt64

  public static var unused: EntitlementRecord {
    EntitlementRecord(uncheckedOwner: 0, signedMask: 0, jobCeiling: 0, effective: 0)
  }

  private init(uncheckedOwner: UInt64, signedMask: UInt64, jobCeiling: UInt64, effective: UInt64) {
    owner = uncheckedOwner
    self.signedMask = signedMask
    self.jobCeiling = jobCeiling
    self.effective = effective
  }

  /// A live record. Nil when the owner is zero or the effective mask holds a
  /// bit outside the intersection of the signed mask and the job ceiling
  /// (section 9.5).
  public init?(owner: UInt64, signedMask: UInt64, jobCeiling: UInt64, effective: UInt64) {
    guard owner != 0, effective & ~(signedMask & jobCeiling) == 0 else { return nil }
    self.init(
      uncheckedOwner: owner, signedMask: signedMask, jobCeiling: jobCeiling, effective: effective)
  }

  /// Decode one coherent incarnation of the record. Nil for malformed words
  /// or a copy that cannot be validated across withdrawal and replacement.
  public init?(load: (Int) -> UInt64) {
    guard let record = coherentProtectedRecord({ EntitlementRecord(rawLoad: load) })
    else { return nil }
    self = record
  }

  /// One ordered copy of the record, before incarnation validation.
  fileprivate init?(rawLoad load: (Int) -> UInt64) {
    let owner = load(0)
    // A nonzero owner publishes the mask words; zero is the absence edge.
    // Neither may be reordered after the dependent loads below.
    protectedMemoryFenceAcquire()
    if owner == 0 {
      guard load(1) | load(2) | load(3) == 0 else { return nil }
      self = .unused
      return
    }
    self.init(owner: owner, signedMask: load(1), jobCeiling: load(2), effective: load(3))
  }

  public func word(_ index: Int) -> UInt64 {
    switch index {
    case 0: return owner
    case 1: return signedMask
    case 2: return jobCeiling
    case 3: return effective
    default: return 0
    }
  }
}

/// Whether storing `new` over the slot `load` reads is legal: an empty slot
/// may receive a live record; a live record may be cleared; and a live record
/// may be replaced only by one of the same owner and signed mask whose
/// ceiling and effective mask have lost bits and gained none. Entitlements
/// never widen after process start, and a record never changes owner in
/// place. Undecodable words accept only the clear.
public func entitlementRecordWriteAllowed(
  _ new: EntitlementRecord, over load: (Int) -> UInt64
) -> Bool {
  guard let old = EntitlementRecord(load: load) else { return new.owner == 0 }
  if new.owner == 0 { return old.owner != 0 }
  if old.owner == 0 { return true }
  return new.owner == old.owner && new.signedMask == old.signedMask
    && new.jobCeiling & ~old.jobCeiling == 0 && new.effective & ~old.effective == 0
    && (new.jobCeiling != old.jobCeiling || new.effective != old.effective)
}

// MARK: Rights of resources

/// The protected directory of `Resource` authorities (section 9.4): word 0 is
/// the seal (zero while the kernel boots, one afterwards), followed by one
/// sacrificial empty record and then `slotCount` logical records of four
/// words each — the resource object's kernel object identifier (zero when
/// the slot is empty), its kind, the rights its handles may carry, and zero.
/// The sacrificial backing record is what a transiently mispredicted bounds
/// check may read through `speculationSafeIndex`; no resource authority is
/// ever stored there (section 25.8).
public struct ResourceRightsDirectoryLayout: Equatable, Sendable {
  public static let recordWordCount = 4

  public let slotCount: Int
  /// Number of resource kinds the train defines; a kind is below this.
  public let kindCount: UInt32
  /// The most rights any resource handle may carry.
  public let maximumRights: UInt64

  public init?(slotCount: Int, kindCount: UInt32, maximumRights: UInt64) {
    guard slotCount > 0, slotCount <= 1024, kindCount > 0 else { return nil }
    self.slotCount = slotCount
    self.kindCount = kindCount
    self.maximumRights = maximumRights
  }

  public var wordCount: Int { 1 + (slotCount + 1) * Self.recordWordCount }

  public func firstWord(ofSlot slot: Int) -> Int? {
    guard slot >= 0, slot < slotCount else { return nil }
    // The slot comes from a handle. Logical kind zero is backing record one;
    // a mispredicted range check yields backing record zero, whose four words
    // always stay zero, never a live resource or memory past the directory
    // (section 25.8).
    return 1 + speculationSafeIndex(slot + 1, bound: slotCount + 1) * Self.recordWordCount
  }
}

public struct ResourceRightsRecord: Equatable, Sendable {
  public let object: UInt64
  public let kind: UInt32
  public let rights: UInt64

  public static var unused: ResourceRightsRecord {
    ResourceRightsRecord(uncheckedObject: 0, kind: 0, rights: 0)
  }

  private init(uncheckedObject: UInt64, kind: UInt32, rights: UInt64) {
    object = uncheckedObject
    self.kind = kind
    self.rights = rights
  }

  public init?(object: UInt64, kind: UInt32, rights: UInt64) {
    guard object != 0 else { return nil }
    self.init(uncheckedObject: object, kind: kind, rights: rights)
  }

  /// Decode the record whose first word is `first` of the directory `load`
  /// reads as one coherent incarnation.
  public init?(first: Int, load: (Int) -> UInt64) {
    guard let record = coherentProtectedRecord({
      ResourceRightsRecord(rawFirst: first, load: load)
    })
    else { return nil }
    self = record
  }

  /// One ordered copy of the record, before incarnation validation.
  fileprivate init?(rawFirst first: Int, load: (Int) -> UInt64) {
    let object = load(first)
    // The object word is the record's defining word. Kind and rights are
    // authority only when they are ordered after the object value that
    // publishes them.
    protectedMemoryFenceAcquire()
    let kindWord = load(first + 1)
    let rights = load(first + 2)
    guard load(first + 3) == 0, kindWord >> 32 == 0 else { return nil }
    if object == 0 {
      guard kindWord == 0, rights == 0 else { return nil }
      self = .unused
      return
    }
    self.init(uncheckedObject: object, kind: UInt32(truncatingIfNeeded: kindWord), rights: rights)
  }

  public func word(_ index: Int) -> UInt64 {
    switch index {
    case 0: return object
    case 1: return UInt64(kind)
    case 2: return rights
    default: return 0
    }
  }
}

/// Whether the directory `load` reads may be sealed: only an unsealed
/// directory, and the seal is never removed.
public func resourceDirectorySealAllowed(load: (Int) -> UInt64) -> Bool {
  load(0) == 0
}

/// Whether storing `new` into `slot` of the directory `load` reads is legal:
///
/// - a resource is made only while the directory is unsealed ("created by the
///   kernel at boot", section 9.4), with a kind the train defines, rights
///   within the maximum, and no other slot holding its kind or its object;
/// - a live record keeps its object and kind, and its rights only lose bits;
/// - a live record may be cleared when its object is destroyed;
/// - undecodable words accept only the clear.
///
/// The duplicate search reads every slot of the directory, whose size is the
/// train's fixed number of resource kinds, not a quantity that grows.
public func resourceRightsRecordWriteAllowed(
  _ new: ResourceRightsRecord, slot: Int, layout: ResourceRightsDirectoryLayout,
  load: (Int) -> UInt64
) -> Bool {
  guard let first = layout.firstWord(ofSlot: slot) else { return false }
  guard let old = ResourceRightsRecord(first: first, load: load) else { return new.object == 0 }
  if new.object == 0 { return old.object != 0 }
  guard new.kind < layout.kindCount, new.rights & ~layout.maximumRights == 0 else { return false }
  if old.object != 0 {
    return new.object == old.object && new.kind == old.kind && new.rights & ~old.rights == 0
      && new.rights != old.rights
  }
  guard load(0) == 0 else { return false }
  var other = 0
  while other < layout.slotCount {
    if other != slot {
      guard let at = layout.firstWord(ofSlot: other),
        let existing = ResourceRightsRecord(first: at, load: load)
      else { return false }
      if existing.object != 0 && (existing.kind == new.kind || existing.object == new.object) {
        return false
      }
    }
    other += 1
  }
  return true
}

// MARK: Stores through the gate

extension GatedWriter {
  /// Store `count` words of one record. `live` says whether the new record
  /// is live: its first word, the one that makes it so, is then stored last;
  /// a clearing store writes that word first.
  private mutating func writeRecord<InterruptState>(
    count: Int, live: Bool, word: (Int) -> UInt64,
    validate: () -> Bool,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (Int, UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    write(
      validate: validate,
      maskInterrupts: maskInterrupts,
      openAlias: openAlias,
      writeBytes: {
        if live {
          var index = count - 1
          while index >= 0 {
            // Word zero is the defining word of these records: the
            // code-signing state/source/train head, the entitlement owner or
            // the resource object. A reader that accepts it must also accept
            // the data words already stored, so publication is an explicit
            // release edge rather than vulnerable program order.
            if index == 0 { protectedMemoryFenceRelease() }
            if !store(index, word(index)) { return false }
            index -= 1
          }
        } else {
          var index = 0
          while index < count {
            if !store(index, word(index)) { return false }
            // Withdrawal is the reverse edge. The clearing defining word
            // must be visible before any later erasure store; without this
            // fence a weakly ordered observer could see the record still
            // live beside authority words that have already been erased.
            if index == 0 { protectedMemoryFenceSeqCst() }
            index += 1
          }
        }
        return true
      },
      closeAlias: closeAlias,
      unmaskInterrupts: unmaskInterrupts)
  }

  /// Store a code-signing record. `load` reads word `index` of the slot from
  /// the protected page and `store` writes word `index` of it through the
  /// alias; both are called only inside the masked, alias-open window, and
  /// `store` receives exactly the words of the record that was validated.
  public mutating func writeCodeSigningRecord<InterruptState>(
    _ record: CodeSigningRecord,
    load: (Int) -> UInt64,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (Int, UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    writeRecord(
      count: CodeSigningRecord.wordCount, live: record.state != .empty,
      word: { record.word($0) },
      validate: { codeSigningRecordWriteAllowed(record, over: load) },
      maskInterrupts: maskInterrupts, openAlias: openAlias, store: store,
      closeAlias: closeAlias, unmaskInterrupts: unmaskInterrupts)
  }

  /// Store an entitlement record; see `writeCodeSigningRecord` for `load` and
  /// `store`. A narrowing store writes the effective mask before the ceiling,
  /// so the effective mask is never outside the ceiling in between.
  public mutating func writeEntitlementRecord<InterruptState>(
    _ record: EntitlementRecord,
    load: (Int) -> UInt64,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (Int, UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    writeRecord(
      count: EntitlementRecord.wordCount, live: record.owner != 0,
      word: { record.word($0) },
      validate: { entitlementRecordWriteAllowed(record, over: load) },
      maskInterrupts: maskInterrupts, openAlias: openAlias, store: store,
      closeAlias: closeAlias, unmaskInterrupts: unmaskInterrupts)
  }

  /// Store one slot of the resource directory. `load` and `store` index words
  /// of the whole directory (word 0 is the seal).
  public mutating func writeResourceRightsRecord<InterruptState>(
    _ record: ResourceRightsRecord, slot: Int, layout: ResourceRightsDirectoryLayout,
    load: (Int) -> UInt64,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (Int, UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    let first = layout.firstWord(ofSlot: slot) ?? 0
    return writeRecord(
      count: ResourceRightsDirectoryLayout.recordWordCount, live: record.object != 0,
      word: { record.word($0) },
      validate: {
        resourceRightsRecordWriteAllowed(record, slot: slot, layout: layout, load: load)
      },
      maskInterrupts: maskInterrupts, openAlias: openAlias,
      store: { store(first + $0, $1) },
      closeAlias: closeAlias, unmaskInterrupts: unmaskInterrupts)
  }

  /// Seal the resource directory at the end of kernel boot.
  public mutating func sealResourceDirectory<InterruptState>(
    load: (Int) -> UInt64,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (Int, UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    write(
      validate: { resourceDirectorySealAllowed(load: load) },
      maskInterrupts: maskInterrupts,
      openAlias: openAlias,
      writeBytes: {
        // The seal publishes every resource record already admitted. A
        // weakly ordered machine must not let boot-complete evidence pass
        // the writes whose authority it closes.
        protectedMemoryFenceRelease()
        return store(0, 1)
      },
      closeAlias: closeAlias,
      unmaskInterrupts: unmaskInterrupts)
  }
}
