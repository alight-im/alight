// The tables that hold code-signing state and entitlement records (Tarwin.md
// section 25.2, "Protected data"). Each is an array of fixed-size records in
// pages the kernel maps read-only; a loaded image instance or a process is
// given one slot, and every change of a slot is a store through the gated
// writer (section 25.2.1), judged from the words the slot holds.
// The directory of resource rights, the third kind of protected record, is at
// the end of the file: one page, one slot per resource kind.
//
// Which slots are free is bookkeeping, not authority, and lives in ordinary
// kernel memory: a chain of slot numbers. Corrupting it cannot grant
// anything. A chain that leads to a live slot makes the next naming store an
// overwrite of a live record, which the gate refuses; a chain that loses
// slots only makes the table full sooner. What a slot grants is read from
// the protected words alone, on every use.
//
// Taking and returning a slot, reading a slot and changing it each touch one
// record: none costs more as the table fills or grows.

/// The protected pages of one record table, as the architecture exposes
/// them. Word `index` counts 64-bit words from the start of the table. A
/// record never straddles a page (records are 32 or 64 bytes and the table
/// starts on a page boundary), so one alias covers one record.
public protocol ProtectedRecordPages {
  associatedtype InterruptState
  /// Read a word through the kernel's read-only mapping.
  func load(_ index: Int) -> UInt64
  func maskInterrupts() -> InterruptState
  /// Open this CPU's writable alias (or permission overlay, or protection
  /// key) for the page that holds word `index`.
  func openAlias(forWord index: Int) -> Bool
  /// Write a word through the open alias.
  func store(_ index: Int, _ value: UInt64) -> Bool
  func closeAlias() -> Bool
  func unmaskInterrupts(_ state: InterruptState)
}

/// The free chain of a record table: one link per backing slot, in ordinary
/// kernel memory the caller keeps pinned for the table's life. Backing slot
/// zero is never handed out: it is the sacrificial record a transiently
/// mispredicted bounds check may read through `speculationSafeIndex`, so no
/// live authority may occupy it (section 25.8).
struct ProtectedSlotChain {
  private let links: UnsafeMutableBufferPointer<UInt32>
  /// One-based number of the first free slot; zero when none is free.
  private var firstFree: UInt32 = 0

  init?(links: UnsafeMutableBufferPointer<UInt32>) {
    guard links.count >= 2, links.count < Int(UInt32.max) else { return nil }
    self.links = links
    (links.baseAddress!).initialize(to: 0)
    var index = links.count
    while index > 1 {
      index -= 1
      (links.baseAddress! + index).initialize(to: firstFree)
      firstFree = UInt32(index + 1)
    }
  }

  var slotCount: Int { links.count }

  /// The first free slot, left on the chain.
  var next: Int? {
    guard firstFree != 0, Int(firstFree) <= links.count else { return nil }
    return Int(firstFree - 1)
  }

  /// Take `slot`, which `next` returned, off the chain.
  mutating func take(_ slot: Int) {
    let following = links[slot]
    links[slot] = 0
    // A link outside the table ends the chain rather than indexing past it.
    firstFree = Int(following) <= links.count ? following : 0
  }

  mutating func giveBack(_ slot: Int) {
    links[slot] = firstFree
    firstFree = UInt32(slot + 1)
  }
}

@inline(__always)
private func gatedStore<Pages: ProtectedRecordPages>(
  _ writer: inout GatedWriter, _ pages: Pages, first: Int,
  _ body: (
    inout GatedWriter, (Int) -> UInt64, () -> Pages.InterruptState, () -> Bool,
    (Int, UInt64) -> Bool, () -> Bool, (Pages.InterruptState) -> Void
  ) -> GatedWriteOutcome
) -> GatedWriteOutcome {
  body(
    &writer, { pages.load(first + $0) }, { pages.maskInterrupts() },
    { pages.openAlias(forWord: first) }, { pages.store(first + $0, $1) },
    { pages.closeAlias() }, { pages.unmaskInterrupts($0) })
}

// MARK: Code-signing state

/// Names one loaded image instance: its slot and the generation the slot had
/// when the image was named. A slot that was emptied and named again carries
/// another generation, so a reference kept by a mapping never comes to mean
/// a later image.
public struct CodeSigningReference: Equatable, Sendable {
  public let slot: UInt32
  public let generation: UInt64

  public init(slot: UInt32, generation: UInt64) {
    self.slot = slot
    self.generation = generation
  }
}

public enum CodeSigningNaming: Equatable {
  /// The image is recorded as `loading`.
  case named(CodeSigningReference)
  /// Every slot names an image.
  case full
  /// The image has no identifier or no bytes.
  case invalidImage
  /// The gate did not make the store; nothing names the image.
  case refused(GatedWriteOutcome)
}

/// The code-signing state of every loaded image instance.
public struct ProtectedCodeSigningTable: ~Copyable {
  private var chain: ProtectedSlotChain
  public private(set) var liveCount = 0

  /// A table whose backing has `links.count` slots and whose usable
  /// capacity is one less. The protected pages must hold zeros (every slot
  /// unused) when the table is made. Nil when there is no usable slot or
  /// more backing slots than a reference can number.
  public init?(links: UnsafeMutableBufferPointer<UInt32>) {
    guard let chain = ProtectedSlotChain(links: links) else { return nil }
    self.chain = chain
  }

  public var capacity: Int { chain.slotCount - 1 }

  /// Number of protected words the table occupies.
  public var wordCount: Int { chain.slotCount * CodeSigningRecord.wordCount }

  private func firstWord(_ reference: CodeSigningReference) -> Int? {
    guard Int(reference.slot) < chain.slotCount else { return nil }
    // A reference can come from a mapping a process named; a mispredicted
    // range check reads slot zero, never past the table (section 25.8).
    return speculationSafeIndex(Int(reference.slot), bound: chain.slotCount)
      * CodeSigningRecord.wordCount
  }

  /// The record `reference` names, when the slot still holds that instance.
  public func record<Pages: ProtectedRecordPages>(
    _ reference: CodeSigningReference, pages: Pages
  ) -> CodeSigningRecord? {
    guard let first = firstWord(reference),
      let record = CodeSigningRecord(load: { pages.load(first + $0) }),
      record.state != .empty, record.generation == reference.generation
    else { return nil }
    return record
  }

  /// Record a newly authenticated image as `loading` (section 7.2 step 1 is
  /// done; nothing executes yet). A free slot whose words no longer decode,
  /// or whose generation is exhausted, is dropped from the chain for good
  /// and the next one tried.
  public mutating func name<Pages: ProtectedRecordPages>(
    source: CodeSigningSource, identity: CodeSigningIdentity, canonicalByteCount: UInt64,
    train: UInt32, writer: inout GatedWriter, pages: Pages
  ) -> CodeSigningNaming {
    guard !identity.isZero, canonicalByteCount != 0 else { return .invalidImage }
    while let slot = chain.next {
      let first = slot * CodeSigningRecord.wordCount
      guard
        let naming = CodeSigningRecord(load: { pages.load(first + $0) })?.naming(
          source: source, identity: identity, canonicalByteCount: canonicalByteCount,
          train: train)
      else {
        chain.take(slot)
        continue
      }
      let outcome = gatedStore(&writer, pages, first: first) {
        $0.writeCodeSigningRecord(
          naming, load: $1, maskInterrupts: $2, openAlias: $3, store: $4, closeAlias: $5,
          unmaskInterrupts: $6)
      }
      guard outcome == .written else { return .refused(outcome) }
      chain.take(slot)
      liveCount += 1
      return .named(CodeSigningReference(slot: UInt32(slot), generation: naming.generation))
    }
    return .full
  }

  private func move<Pages: ProtectedRecordPages>(
    _ reference: CodeSigningReference, to state: CodeSigningRecordState,
    writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    guard let first = firstWord(reference), let record = record(reference, pages: pages)
    else { return .invalid }
    return gatedStore(&writer, pages, first: first) {
      $0.writeCodeSigningRecord(
        record.inState(state), load: $1, maskInterrupts: $2, openAlias: $3, store: $4,
        closeAlias: $5, unmaskInterrupts: $6)
    }
  }

  /// The image's relocated data is read-only (section 7.2 step 3): its pages
  /// may now be verified and published executable.
  public func markExecutable<Pages: ProtectedRecordPages>(
    _ reference: CodeSigningReference, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    move(reference, to: .executable, writer: &writer, pages: pages)
  }

  /// A page of the image failed verification (section 25.3 rule 2).
  /// Permanent for this instance.
  public func invalidate<Pages: ProtectedRecordPages>(
    _ reference: CodeSigningReference, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    move(reference, to: .invalid, writer: &writer, pages: pages)
  }

  /// The instance is unloaded: its slot is emptied and may name another
  /// image under the next generation.
  public mutating func unload<Pages: ProtectedRecordPages>(
    _ reference: CodeSigningReference, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    let outcome = move(reference, to: .empty, writer: &writer, pages: pages)
    if outcome == .written {
      chain.giveBack(Int(reference.slot))
      liveCount -= 1
    }
    return outcome
  }

  /// Whether pages of exactly this instance may be verified and published
  /// executable. The pager asks on every page-in.
  public func permitsExecution<Pages: ProtectedRecordPages>(
    _ reference: CodeSigningReference, identity: CodeSigningIdentity, pages: Pages
  ) -> Bool {
    guard let first = firstWord(reference) else { return false }
    return codeSigningRecordPermitsExecution(
      identity: identity, generation: reference.generation, load: { pages.load(first + $0) })
  }
}

// MARK: Entitlement records

public enum EntitlementInstallation: Equatable {
  /// The process's record is in this slot.
  case installed(slot: UInt32)
  case full
  /// A process has a nonzero kernel object identifier.
  case invalidOwner
  case refused(GatedWriteOutcome)
}

/// The entitlement record of every process. A record is named by its slot
/// and its owner's kernel object identifier; identifiers are never reused
/// (section 9.1), so a slot given to a later process answers nothing for an
/// earlier one.
public struct ProtectedEntitlementTable: ~Copyable {
  private var chain: ProtectedSlotChain
  public private(set) var liveCount = 0

  /// A table whose backing has `links.count` slots and whose usable
  /// capacity is one less, over protected pages that hold zeros.
  public init?(links: UnsafeMutableBufferPointer<UInt32>) {
    guard let chain = ProtectedSlotChain(links: links) else { return nil }
    self.chain = chain
  }

  public var capacity: Int { chain.slotCount - 1 }
  public var wordCount: Int { chain.slotCount * EntitlementRecord.wordCount }

  private func firstWord(_ slot: UInt32) -> Int? {
    guard Int(slot) < chain.slotCount else { return nil }
    return speculationSafeIndex(Int(slot), bound: chain.slotCount) * EntitlementRecord.wordCount
  }

  private func record<Pages: ProtectedRecordPages>(
    slot: UInt32, owner: UInt64, pages: Pages
  ) -> (first: Int, record: EntitlementRecord)? {
    guard owner != 0, let first = firstWord(slot),
      let record = EntitlementRecord(load: { pages.load(first + $0) }),
      record.owner == owner
    else { return nil }
    return (first, record)
  }

  /// Record a starting process's entitlements: what its executable's signed
  /// note grants (`LoaderExecutionAdmission.admitted`) within its job's
  /// ceiling (section 9.5). Slots whose words no longer decode to an unused
  /// record are dropped from the chain and the next one tried.
  public mutating func install<Pages: ProtectedRecordPages>(
    owner: UInt64, signed: KernelEntitlements, jobCeiling: UInt64,
    writer: inout GatedWriter, pages: Pages
  ) -> EntitlementInstallation {
    guard
      let new = EntitlementRecord(
        owner: owner, signedMask: signed.mask, jobCeiling: jobCeiling,
        effective: processEntitlements(signed.mask, jobCeiling))
    else { return .invalidOwner }
    while let slot = chain.next {
      let first = slot * EntitlementRecord.wordCount
      guard let old = EntitlementRecord(load: { pages.load(first + $0) }), old.owner == 0 else {
        chain.take(slot)
        continue
      }
      let outcome = gatedStore(&writer, pages, first: first) {
        $0.writeEntitlementRecord(
          new, load: $1, maskInterrupts: $2, openAlias: $3, store: $4, closeAlias: $5,
          unmaskInterrupts: $6)
      }
      guard outcome == .written else { return .refused(outcome) }
      chain.take(slot)
      liveCount += 1
      return .installed(slot: UInt32(slot))
    }
    return .full
  }

  /// Whether the slot holds exactly this process's record. Unlike an
  /// effective-mask read, this distinguishes a valid process granted no
  /// entitlements from no record at all; process-state composition needs
  /// that distinction before pairing other protected records with the slot.
  public func contains<Pages: ProtectedRecordPages>(
    slot: UInt32, owner: UInt64, pages: Pages
  ) -> Bool {
    record(slot: slot, owner: owner, pages: pages) != nil
  }

  /// The effective mask the kernel's checks read for `owner`. Zero when the
  /// slot does not hold that process's record.
  public func effective<Pages: ProtectedRecordPages>(
    slot: UInt32, owner: UInt64, pages: Pages
  ) -> KernelEntitlements {
    KernelEntitlements(mask: record(slot: slot, owner: owner, pages: pages)?.record.effective ?? 0)
  }

  /// Whether `owner` holds `entitlement`, read from its protected record.
  public func granted<Pages: ProtectedRecordPages>(
    _ entitlement: KernelEntitlement, slot: UInt32, owner: UInt64, pages: Pages
  ) -> Bool {
    effective(slot: slot, owner: owner, pages: pages).contains(entitlement)
  }

  /// The process's job ceiling was lowered to `jobCeiling`: the record keeps
  /// only what both ceilings allow. `.written` also when nothing was left to
  /// remove; a ceiling is never raised by this call.
  public func narrow<Pages: ProtectedRecordPages>(
    slot: UInt32, owner: UInt64, jobCeiling: UInt64,
    writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    guard let (first, old) = record(slot: slot, owner: owner, pages: pages) else {
      return .invalid
    }
    let ceiling = old.jobCeiling & jobCeiling
    let effective = old.effective & jobCeiling
    if ceiling == old.jobCeiling && effective == old.effective { return .written }
    guard
      let new = EntitlementRecord(
        owner: owner, signedMask: old.signedMask, jobCeiling: ceiling, effective: effective)
    else { return .invalid }
    return gatedStore(&writer, pages, first: first) {
      $0.writeEntitlementRecord(
        new, load: $1, maskInterrupts: $2, openAlias: $3, store: $4, closeAlias: $5,
        unmaskInterrupts: $6)
    }
  }

  /// The process is gone: its record is cleared and the slot returned.
  public mutating func remove<Pages: ProtectedRecordPages>(
    slot: UInt32, owner: UInt64, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    guard let (first, _) = record(slot: slot, owner: owner, pages: pages) else {
      return .invalid
    }
    let outcome = gatedStore(&writer, pages, first: first) {
      $0.writeEntitlementRecord(
        .unused, load: $1, maskInterrupts: $2, openAlias: $3, store: $4, closeAlias: $5,
        unmaskInterrupts: $6)
    }
    if outcome == .written {
      chain.giveBack(Int(slot))
      liveCount -= 1
    }
    return outcome
  }
}

// MARK: Rights of resources

/// Why recording a boot resource did or did not happen. `duplicate` covers
/// both a second object of the same kind and the same object offered under
/// another kind: either would make one authority answer as two. A store that
/// reaches the gate but does not land keeps the gate's exact outcome in
/// `storeFailed`.
public enum ProtectedResourceCreation: Equatable, Sendable {
  case created
  case invalidInput
  case sealed
  case duplicate
  case corruptDirectory
  case storeFailed(GatedWriteOutcome)
}

/// The directory of `Resource` authorities (section 9.4): one record per
/// resource kind, in the slot numbered by the kind, holding the kernel object
/// identifier of that kind's resource object and the most rights any handle
/// to it may carry. The kernel fills it while it boots and seals it before
/// user code runs; from then on no resource can be made, and a record only
/// loses rights or is cleared.
///
/// A handle table lives in ordinary kernel memory, so the rights word of a
/// resource handle is not trusted on its own: every privileged operation
/// asks `permits`, which reads the protected record. A kernel write that
/// forges a resource handle, widens one, or points one at another object
/// therefore gains nothing the directory does not already grant to that
/// object.
///
/// The whole directory lies in one protected page, so one alias covers any
/// store and the gate's duplicate search reads only that page.
public struct ProtectedResourceDirectory: Sendable {
  public let layout: ResourceRightsDirectoryLayout

  /// Nil unless the directory has a slot for every kind and fits in a page
  /// of `pageWordCount` 64-bit words.
  public init?(layout: ResourceRightsDirectoryLayout, pageWordCount: Int) {
    guard layout.wordCount <= pageWordCount, UInt64(layout.kindCount) <= UInt64(layout.slotCount)
    else { return nil }
    self.layout = layout
  }

  public var wordCount: Int { layout.wordCount }

  private func store<Pages: ProtectedRecordPages>(
    _ record: ResourceRightsRecord, kind: UInt32, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    writer.writeResourceRightsRecord(
      record, slot: Int(kind), layout: layout,
      load: { pages.load($0) }, maskInterrupts: { pages.maskInterrupts() },
      openAlias: { pages.openAlias(forWord: 0) }, store: { pages.store($0, $1) },
      closeAlias: { pages.closeAlias() }, unmaskInterrupts: { pages.unmaskInterrupts($0) })
  }

  private func record<Pages: ProtectedRecordPages>(
    kind: UInt32, object: UInt64, pages: Pages
  ) -> ResourceRightsRecord? {
    guard object != 0, kind < layout.kindCount,
      let first = layout.firstWord(ofSlot: Int(kind)),
      let record = ResourceRightsRecord(first: first, load: { pages.load($0) }),
      record.object == object, record.kind == kind
    else { return nil }
    return record
  }

  /// Whether the kernel finished making resources. The seal is a
  /// publication edge: a reader that uses it as boot-complete evidence must
  /// not have the resource records it authenticates reordered ahead of it.
  public func isSealed<Pages: ProtectedRecordPages>(pages: Pages) -> Bool {
    let sealed = pages.load(0) != 0
    if sealed { protectedMemoryFenceAcquire() }
    return sealed
  }

  /// The object recorded as the resource of `kind`, or zero when there is
  /// none or the slot cannot be trusted. Since zero is never a kernel object
  /// identifier, a corrupt slot fails closed as absent.
  public func object<Pages: ProtectedRecordPages>(kind: UInt32, pages: Pages) -> UInt64 {
    guard kind < layout.kindCount,
      let first = layout.firstWord(ofSlot: Int(kind)),
      let record = ResourceRightsRecord(first: first, load: { pages.load($0) }),
      record.kind == kind
    else { return 0 }
    return record.object
  }

  /// Record the resource object of `kind`, made at boot. Refused once the
  /// directory is sealed, for a second resource of a kind, and for rights
  /// beyond the layout's maximum.
  public func create<Pages: ProtectedRecordPages>(
    kind: UInt32, object: UInt64, rights: UInt64, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    guard kind < layout.kindCount,
      let record = ResourceRightsRecord(object: object, kind: kind, rights: rights)
    else { return .invalid }
    return store(record, kind: kind, writer: &writer, pages: pages)
  }

  /// `create`, with the policy refusal distinguished from a gate failure.
  /// The scan is only the directory's fixed kind table; when the caller runs
  /// it under the protected-data store lock, as `KernelProtectedData` does,
  /// it is the same atomic decision the validating write re-checks inside
  /// the gate.
  public func createDetailed<Pages: ProtectedRecordPages>(
    kind: UInt32, object: UInt64, rights: UInt64, writer: inout GatedWriter, pages: Pages
  ) -> ProtectedResourceCreation {
    guard kind < layout.kindCount, object != 0, rights & ~layout.maximumRights == 0 else {
      return .invalidInput
    }
    guard pages.load(0) == 0 else { return .sealed }
    var slot = 0
    while slot < layout.slotCount {
      guard let first = layout.firstWord(ofSlot: slot),
        let existing = ResourceRightsRecord(first: first, load: { pages.load($0) })
      else { return .corruptDirectory }
      if existing.object != 0 && (existing.kind == kind || existing.object == object) {
        return .duplicate
      }
      slot += 1
    }
    switch create(kind: kind, object: object, rights: rights, writer: &writer, pages: pages) {
    case .written: return .created
    case let outcome: return .storeFailed(outcome)
    }
  }

  /// End of kernel boot: no resource is made after this.
  public func seal<Pages: ProtectedRecordPages>(
    writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    writer.sealResourceDirectory(
      load: { pages.load($0) }, maskInterrupts: { pages.maskInterrupts() },
      openAlias: { pages.openAlias(forWord: 0) }, store: { pages.store($0, $1) },
      closeAlias: { pages.closeAlias() }, unmaskInterrupts: { pages.unmaskInterrupts($0) })
  }

  /// The rights handles to `object`, the resource of `kind`, may carry. Zero
  /// when the directory does not hold that object under that kind.
  public func rights<Pages: ProtectedRecordPages>(
    kind: UInt32, object: UInt64, pages: Pages
  ) -> UInt64 {
    record(kind: kind, object: object, pages: pages)?.rights ?? 0
  }

  /// Whether a handle carrying `handleRights` to `object` authorizes an
  /// operation that needs `required` rights of the resource of `kind`: the
  /// handle must carry them, and the directory must grant everything the
  /// handle carries to exactly that object.
  public func permits<Pages: ProtectedRecordPages>(
    kind: UInt32, object: UInt64, handleRights: UInt64, required: UInt64, pages: Pages
  ) -> Bool {
    guard let record = record(kind: kind, object: object, pages: pages) else { return false }
    return handleRights & ~record.rights == 0 && required & ~handleRights == 0
  }

  /// Take rights away from every handle to the resource: only those in
  /// `rights` stay. `.written` also when nothing was left to remove.
  public func narrow<Pages: ProtectedRecordPages>(
    kind: UInt32, object: UInt64, to rights: UInt64, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    guard let old = record(kind: kind, object: object, pages: pages) else { return .invalid }
    let kept = old.rights & rights
    if kept == old.rights { return .written }
    guard let new = ResourceRightsRecord(object: object, kind: kind, rights: kept) else {
      return .invalid
    }
    return store(new, kind: kind, writer: &writer, pages: pages)
  }

  /// The resource object was destroyed: no handle to it authorizes anything
  /// again, and (the directory being sealed) nothing replaces it.
  public func destroy<Pages: ProtectedRecordPages>(
    kind: UInt32, object: UInt64, writer: inout GatedWriter, pages: Pages
  ) -> GatedWriteOutcome {
    guard record(kind: kind, object: object, pages: pages) != nil else { return .invalid }
    return store(.unused, kind: kind, writer: &writer, pages: pages)
  }
}
