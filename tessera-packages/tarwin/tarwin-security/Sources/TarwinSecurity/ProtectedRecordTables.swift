// The tables that hold code-signing state and entitlement records (Tarwin.md
// section 25.2, "Protected data"). Each is an array of fixed-size records in
// pages the kernel maps read-only; a loaded image instance or a process is
// given one slot, and every change of a slot is a store through the gated
// writer (section 25.2.1), judged from the words the slot holds.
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

/// The free chain of a record table: one link per slot, in ordinary kernel
/// memory the caller keeps pinned for the table's life.
struct ProtectedSlotChain {
  private let links: UnsafeMutableBufferPointer<UInt32>
  /// One-based number of the first free slot; zero when none is free.
  private var firstFree: UInt32 = 0

  init?(links: UnsafeMutableBufferPointer<UInt32>) {
    guard !links.isEmpty, links.count < Int(UInt32.max) else { return nil }
    self.links = links
    var index = links.count
    while index > 0 {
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

  /// A table of `links.count` slots. The protected pages must hold zeros
  /// (every slot unused) when the table is made. Nil for no slots or more
  /// than a reference can number.
  public init?(links: UnsafeMutableBufferPointer<UInt32>) {
    guard let chain = ProtectedSlotChain(links: links) else { return nil }
    self.chain = chain
  }

  public var capacity: Int { chain.slotCount }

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

  /// A table of `links.count` slots over protected pages that hold zeros.
  public init?(links: UnsafeMutableBufferPointer<UInt32>) {
    guard let chain = ProtectedSlotChain(links: links) else { return nil }
    self.chain = chain
  }

  public var capacity: Int { chain.slotCount }
  public var wordCount: Int { chain.slotCount * EntitlementRecord.wordCount }

  private func firstWord(_ slot: UInt32) -> Int? {
    guard Int(slot) < chain.slotCount else { return nil }
    return speculationSafeIndex(Int(slot), bound: chain.slotCount) * EntitlementRecord.wordCount
  }

  private func record<Pages: ProtectedRecordPages>(
    slot: UInt32, owner: UInt64, pages: Pages
  ) -> (first: Int, record: EntitlementRecord)? {
    guard owner != 0, let first = firstWord(slot),
      let record = EntitlementRecord(load: { pages.load(first + $0) }), record.owner == owner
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
