/// Ledger record for one backing page whose storage may be handed between
/// the memory object, translation consumers, a mutation and the pager.
public struct VirtHandoffRecord {
  fileprivate var active = false
  fileprivate var identity = VirtBackingIdentity.inactive
  fileprivate var kind = VirtBackingKind.hole
  fileprivate var state = VirtBackingHandoffState.open
  fileprivate var lease: VirtPagerLease? = nil
  fileprivate var consumers = 0
  fileprivate var writeConsumers = 0
  fileprivate var executeConsumers = 0
  /// In-flight fault admissions: faults that classified this backing and
  /// hold the record's generation as their epoch proof but have not yet
  /// published or withdrawn. An admission is never a consumer and never
  /// blocks a transfer; when a storage handoff closes the epoch every
  /// outstanding admission handle goes stale with it, which is exactly the
  /// race proof those faults need. The count exists so an empty epoch whose
  /// last admission withdraws can be closed instead of leaking fixed
  /// coordination storage.
  fileprivate var admissions = 0
  fileprivate var mutation: VirtBackingMutation? = nil
  /// Distinguishes successive transfer attempts of one backing epoch. An
  /// authority-only mutation reopens the same record rather than closing it,
  /// so the backing generation alone cannot make a revocation scan cursor
  /// safe across cancellation or completion and a later transfer.
  fileprivate var transferSerial: UInt64 = 0
  fileprivate var generation: UInt64 = 0
  fileprivate var previous = -1
  fileprivate var next = -1
  /// Fixed hash-bucket head stored in every slot whether active or not.
  fileprivate var bucketHead = -1
  fileprivate var freeNext = -1
  public init() {}
}

public struct VirtHandoffHandle: Equatable, Sendable {
  public let slot: Int
  fileprivate let generation: UInt64
}

public struct VirtHandoffSnapshot: Equatable, Sendable {
  public let identity: VirtBackingIdentity
  public let kind: VirtBackingKind
  public let state: VirtBackingHandoffState
  public let lease: VirtPagerLease?
  public let consumers: Int
  public let writeConsumers: Int
  public let executeConsumers: Int
  public let admissions: Int
  public let mutation: VirtBackingMutation?
}

public struct VirtHandoffIndexState {
  public fileprivate(set) var freeHead = -1
  public fileprivate(set) var activeCount = 0
  public init() {}
}

/// Identity of one transfer attempt in a backing handoff record. Unlike a
/// hash, carrying the record generation and transfer serial separately makes
/// cursor validation exact rather than probabilistic.
struct VirtHandoffTransferKey: Equatable, Sendable {
  let generation: UInt64
  let serial: UInt64
}

public enum VirtTransferStatus: Equatable, Sendable {
  case invalid
  case conflict
  /// The backing may be mutated or released now; no translation consumer can
  /// still name it.
  case ready
  /// This many published consumers must first be revoked and acknowledged.
  case revokeRequired(Int)
}

/// Fixed-capacity backing-storage handoff ledger. The ledger's ordering is
/// the section 13.5/13.6 ownership rule made explicit:
///
/// 1. while backing is open, faults may publish consumers;
/// 2. a mutation first requests transfer, closing admission;
/// 3. every consumer is revoked before the frame or lease is copied, taken,
///   or unpinned;
/// 4. completion hands the caller exactly the lease release that is now safe.
///
/// Nothing here scans object or mapping history. Records are indexed by the
/// exact backing page and all state changes are externally serialized by the
/// memory owner.
public struct VirtHandoffLedger: ~Copyable {
  private let records: VirtRecordTable<VirtHandoffRecord>
  private let state: VirtRecordCell<VirtHandoffIndexState>

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(
    records: UnsafeMutableBufferPointer<VirtHandoffRecord>,
    state: UnsafeMutablePointer<VirtHandoffIndexState>
  ) {
    for slot in records.indices {
      let generation = unsafe records[slot].generation
      let bucketHead = unsafe records[slot].bucketHead
      unsafe records[slot] = VirtHandoffRecord()
      unsafe records[slot].generation = generation
      unsafe records[slot].bucketHead = bucketHead
      unsafe records[slot].freeNext = slot + 1 == records.count ? -1 : slot + 1
    }
    unsafe state.pointee = VirtHandoffIndexState()
    unsafe state.pointee.freeHead = records.isEmpty ? -1 : 0
    self.records = unsafe VirtRecordTable(records)
    self.state = unsafe VirtRecordCell(state)
  }

  private func bucket(_ identity: VirtBackingIdentity) -> Int? {
    guard !records.isEmpty, identity.valid else { return nil }
    return Int(virtAvalanche(identity.backing.chainHash) % UInt64(records.count))
  }

  private func link(_ slot: Int) {
    guard let bucket = bucket(records[slot].identity) else { return }
    let old = records[bucket].bucketHead
    records[slot].previous = -1
    records[slot].next = old
    if old >= 0 { records[old].previous = slot }
    records[bucket].bucketHead = slot
  }

  private func unlink(_ slot: Int) {
    guard let bucket = bucket(records[slot].identity) else { return }
    let previous = records[slot].previous
    let next = records[slot].next
    if previous >= 0 {
      records[previous].next = next
    } else {
      records[bucket].bucketHead = next
    }
    if next >= 0 { records[next].previous = previous }
    records[slot].previous = -1
    records[slot].next = -1
  }

  private func slot(
    for identity: VirtBackingIdentity, probes: inout Int
  ) -> Int? {
    guard let bucket = bucket(identity) else { return nil }
    var slot = records[bucket].bucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      probes += 1
      if records[slot].active && records[slot].identity == identity { return slot }
      slot = records[slot].next
    }
    return nil
  }

  private func handle(_ slot: Int) -> VirtHandoffHandle {
    VirtHandoffHandle(slot: slot, generation: records[slot].generation)
  }

  private func valid(_ handle: VirtHandoffHandle) -> Bool {
    records.indices.contains(handle.slot) && records[handle.slot].active
      && records[handle.slot].generation == handle.generation
  }

  private func leaseCompatible(_ existing: VirtPagerLease?, _ incoming: VirtPagerLease?) -> Bool {
    guard let existing, let incoming else { return true }
    return existing.token == incoming.token && existing.physical == incoming.physical
  }

  /// Whether publication admission can succeed without opening or changing a
  /// record. The director proves this before a translation may become live:
  /// the reverse index and the backing consumer count are both mandatory
  /// ownership state, not recovery data written after publication.
  public borrowing func canOpenForPublication(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?
  ) -> Bool {
    guard identity.valid, kind != .hole else { return false }
    var probes = 0
    if let existing = slot(for: identity, probes: &probes) {
      return records[existing].state == .open
        && records[existing].kind == kind
        && leaseCompatible(records[existing].lease, lease)
    }
    let slot = state.pointee.freeHead
    return slot >= 0 && records.indices.contains(slot) && !records[slot].active
      && state.pointee.activeCount < records.count && records[slot].generation != .max
  }

  /// Open or reuse the ledger record for backing without taking a fault
  /// admission. Transfer requests use this: asking for ownership of backing
  /// is not a fault epoch and must not count as one.
  private func openRecord(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?
  ) -> Int? {
    guard identity.valid, kind != .hole else { return nil }
    var probes = 0
    if let existing = slot(for: identity, probes: &probes) {
      guard records[existing].state == .open,
        records[existing].kind == kind,
        leaseCompatible(records[existing].lease, lease)
      else { return nil }
      if var current = records[existing].lease, let incoming = lease {
        // Lease authority is monotonic while one backing epoch is open. A
        // read snapshot taken before a write upgrade must not downgrade the
        // write ownership the epoch already proved.
        current.write = current.write || incoming.write
        current.dirty = current.dirty || incoming.dirty
        records[existing].lease = current
      } else if records[existing].lease == nil {
        records[existing].lease = lease
      }
      return existing
    }
    let slot = state.pointee.freeHead
    guard slot >= 0, records.indices.contains(slot), !records[slot].active,
      state.pointee.activeCount < records.count, records[slot].generation != .max
    else { return nil }
    state.pointee.freeHead = records[slot].freeNext
    records[slot].freeNext = -1
    records[slot].generation += 1
    records[slot].active = true
    records[slot].identity = identity
    records[slot].kind = kind
    records[slot].state = .open
    records[slot].lease = lease
    records[slot].consumers = 0
    records[slot].writeConsumers = 0
    records[slot].executeConsumers = 0
    records[slot].admissions = 0
    records[slot].mutation = nil
    link(slot)
    state.pointee.activeCount += 1
    return slot
  }

  /// Admit one in-flight fault against backing it is classified to publish.
  /// The returned handle is the fault's epoch proof: it is taken when the
  /// fault begins, before backing I/O leaves the memory owner's serialization,
  /// and it is validated again when the translation is published. If a
  /// storage handoff closes this backing epoch while the fault is in flight,
  /// the record is released and the handle's generation can never match the
  /// slot again, so publication is refused and the access retried as a fresh
  /// fault rather than receiving a translation of storage the object no
  /// longer owns. Nil means the backing already has a transfer in progress,
  /// the incoming lease is not the lease the record owns, or fixed
  /// coordination storage is exhausted. A caller must treat the first two as
  /// retryable fault races and the last as a configuration failure; it must
  /// never publish anyway.
  public borrowing func openForPublication(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?
  ) -> VirtHandoffHandle? {
    guard let opened = openRecord(identity, kind: kind, lease: lease),
      records[opened].admissions < Int.max
    else { return nil }
    records[opened].admissions += 1
    return handle(opened)
  }

  /// Withdraw one admission whose fault will never publish: it failed, was
  /// cancelled, lost the backing epoch or is being retried. When the last
  /// admission of an empty, unmutated open epoch withdraws, the record
  /// closes: nothing names the backing here, and keeping the record would
  /// only spend fixed coordination storage. True means the admission was
  /// counted and is now gone, whether or not the record itself closed.
  public borrowing func withdrawAdmission(_ handle: VirtHandoffHandle) -> Bool {
    guard valid(handle), records[handle.slot].admissions > 0 else { return false }
    let slot = handle.slot
    records[slot].admissions -= 1
    if records[slot].admissions == 0 && records[slot].consumers == 0
      && records[slot].state == .open && records[slot].mutation == nil
    {
      unlink(slot)
      releaseSlot(slot)
    }
    return true
  }

  private func requiredConsumers(_ slot: Int) -> Int {
    // A shared-file write upgrade changes write authority, not the frame.
    // Protection changes are likewise scoped to exactly the authority they
    // withdraw. Because Tarwin never publishes write and execute together,
    // their counts may be summed for the read-only target without
    // double-counting a consumer. Every mutation that replaces, takes or
    // releases backing needs all consumers.
    switch records[slot].mutation {
    case .fileWriteUpgrade, .protectToReadExecute:
      return records[slot].writeConsumers
    case .protectToReadWrite:
      return records[slot].executeConsumers
    case .protectToRead:
      return records[slot].writeConsumers + records[slot].executeConsumers
    case .copyOnWrite, .privateFileCopy, .compression, .swapOut, .decommit,
      .objectDestruction, .purge, .cachePolicyChange, .protectToNone, .fileEviction,
      .recompression, .decompressionRestore, .swapInRestore, nil:
      return records[slot].consumers
    }
  }

  private func becomeReadyIfDrained(_ slot: Int) {
    if records[slot].state == .transferRequested && requiredConsumers(slot) == 0 {
      records[slot].state = .readyForMutation
    }
  }

  /// Admit one translation consumer. Writable publication dirties a pager
  /// lease conservatively: even if the faulting instruction is interrupted
  /// after publication, lease release can never drop writeback ownership.
  /// During a shared-file write upgrade read-only publication remains legal;
  /// no new writable consumer is admitted until the upgrade finishes. Write
  /// and execute are mutually exclusive publication authorities (section
  /// 13.4); admitting both would make protection revocation counts ambiguous
  /// even before considering the architecture's W^X rule.
  public borrowing func publish(
    _ handle: VirtHandoffHandle, write: Bool, execute: Bool = false
  ) -> Bool {
    guard !(write && execute) else { return false }
    guard valid(handle), records[handle.slot].consumers < Int.max,
      records[handle.slot].admissions > 0
    else { return false }
    let slot = handle.slot
    if records[slot].state != .open {
      guard records[slot].state == .transferRequested,
        records[slot].mutation == .fileWriteUpgrade, !write
      else { return false }
    }
    if write, var lease = records[slot].lease {
      guard lease.write else { return false }
      lease.dirty = true
      records[slot].lease = lease
    }
    // Publication converts the fault's admission into a consumer in the same
    // serialized step: the epoch never carries a translation without an owner
    // nor an owner-shaped count without the translation.
    records[slot].admissions -= 1
    records[slot].consumers += 1
    if write { records[slot].writeConsumers += 1 }
    if execute { records[slot].executeConsumers += 1 }
    return true
  }

  /// Promote an already admitted consumer from read-only to writable after
  /// the pager write upgrade and translation upgrade have both succeeded.
  /// The total consumer count is unchanged; only the write-consumer count
  /// that gates a later write-upgrade or backing transfer moves.
  public borrowing func markWritePublished(_ handle: VirtHandoffHandle) -> Bool {
    guard valid(handle), records[handle.slot].state == .open,
      records[handle.slot].writeConsumers < records[handle.slot].consumers
    else { return false }
    if var lease = records[handle.slot].lease {
      guard lease.write else { return false }
      lease.dirty = true
      records[handle.slot].lease = lease
    }
    records[handle.slot].writeConsumers += 1
    return true
  }

  /// Promote an already admitted read-only consumer to executable after the
  /// translation upgrade has succeeded. Execute authority never dirties a
  /// pager lease, but protection changes must count it exactly until the
  /// translation is revoked.
  public borrowing func markExecutePublished(_ handle: VirtHandoffHandle) -> Bool {
    guard valid(handle), records[handle.slot].state == .open,
      records[handle.slot].executeConsumers < records[handle.slot].consumers
    else { return false }
    records[handle.slot].executeConsumers += 1
    return true
  }

  /// Withdraw write or execute authority from one consumer whose translation
  /// remains published with read authority. This is the ledger half of an
  /// in-place protection downgrade: the total consumer count is unchanged
  /// because the backing frame is still translated, while the scoped authority
  /// count that gates a later protection or backing transfer moves exactly
  /// with the reverse-index bits. A transfer already waiting for that scoped
  /// authority becomes ready in this same serialized operation when its last
  /// consumer of the scope is withdrawn.
  public borrowing func revokePublishedAuthority(
    _ handle: VirtHandoffHandle, write: Bool, execute: Bool = false
  ) -> Bool {
    guard valid(handle), write || execute else { return false }
    let slot = handle.slot
    guard records[slot].consumers > 0 else { return false }
    if write {
      guard records[slot].writeConsumers > 0 else { return false }
    }
    if execute {
      guard records[slot].executeConsumers > 0 else { return false }
    }
    if write { records[slot].writeConsumers -= 1 }
    if execute { records[slot].executeConsumers -= 1 }
    becomeReadyIfDrained(slot)
    return true
  }

  /// Withdraw write or execute authority from one consumer of `identity`
  /// whose translation remains published. The share index supplies which
  /// authorities were genuinely present before its own bits changed; calling
  /// this only for those bits keeps the two ownership indexes exact.
  public borrowing func revokePublishedAuthorityOne(
    _ identity: VirtBackingIdentity, write: Bool, execute: Bool = false
  ) -> Bool {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes) else { return false }
    return revokePublishedAuthority(handle(found), write: write, execute: execute)
  }

  /// Remove one consumer after its translation invalidation is complete. The
  /// count is exact rather than consumer-shaped because the share index is
  /// the exact consumer list; both are updated in one serialized operation.
  public borrowing func unpublish(
    _ handle: VirtHandoffHandle, write: Bool, execute: Bool = false
  ) -> Bool {
    guard valid(handle), records[handle.slot].consumers > 0, !(write && execute)
    else { return false }
    let slot = handle.slot
    if write {
      guard records[slot].writeConsumers > 0 else { return false }
    }
    if execute {
      guard records[slot].executeConsumers > 0 else { return false }
    }
    if write { records[slot].writeConsumers -= 1 }
    if execute { records[slot].executeConsumers -= 1 }
    records[slot].consumers -= 1
    becomeReadyIfDrained(slot)
    return true
  }

  /// Remove one consumer by backing identity. The share entry supplies
  /// whether that consumer held write authority; one invalidated translation
  /// is exactly one call here.
  public borrowing func unpublishOne(
    _ identity: VirtBackingIdentity, write: Bool, execute: Bool = false
  ) -> Bool {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes) else { return false }
    return unpublish(handle(found), write: write, execute: execute)
  }

  public borrowing func snapshot(_ handle: VirtHandoffHandle) -> VirtHandoffSnapshot? {
    guard valid(handle) else { return nil }
    let record = records[handle.slot]
    return VirtHandoffSnapshot(
      identity: record.identity, kind: record.kind, state: record.state,
      lease: record.lease, consumers: record.consumers, writeConsumers: record.writeConsumers,
      executeConsumers: record.executeConsumers,
      admissions: record.admissions, mutation: record.mutation)
  }

  public borrowing func snapshot(
    of identity: VirtBackingIdentity
  ) -> VirtHandoffSnapshot? {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes) else { return nil }
    return snapshot(handle(found))
  }

  /// Ask for ownership transfer. If no record exists one is opened with zero
  /// consumers, because lease release still needs an auditable handoff even
  /// when no fault ever published the page. Repeated pressure-work requests
  /// for the same mutation are idempotent; fault restoration is deliberately
  /// not, because one completion retires storage another concurrent reader
  /// could still be consuming. A different mutation or a second restoration
  /// is a conflict rather than a queued silent rewrite of ownership.
  public borrowing func requestTransfer(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?,
    mutation: VirtBackingMutation
  ) -> VirtTransferStatus {
    guard let opened = openRecord(identity, kind: kind, lease: lease)
      ?? existingTransferSlot(identity, kind: kind, lease: lease)
    else { return .invalid }
    let slot = opened
    if records[slot].state != .open {
      guard records[slot].mutation == mutation,
        !virtBackingMutationIsFaultRestoration(mutation)
      else { return .conflict }
    }
    if records[slot].state == .open {
      records[slot].mutation = mutation
      records[slot].transferSerial &+= 1
      records[slot].state = requiredConsumers(slot) == 0 ? .readyForMutation : .transferRequested
    }
    if records[slot].mutation != mutation { return .conflict }
    let required = requiredConsumers(slot)
    return required == 0 ? .ready : .revokeRequired(required)
  }

  private func existingTransferSlot(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?
  ) -> Int? {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes),
      records[found].kind == kind,
      leaseCompatible(records[found].lease, lease)
    else { return nil }
    return found
  }

  /// Opaque key of the active transfer whose revocation class is exactly
  /// `scope`, or nil when no such transfer is open. Bounded revocation uses
  /// the key to keep resume cursors bound to one transfer attempt rather than
  /// trusting caller bookkeeping across cancellation or authority-only
  /// completion, both of which can reopen the same backing record.
  borrowing func revocationTransferKey(
    _ identity: VirtBackingIdentity, scope: VirtRevocationScope
  ) -> VirtHandoffTransferKey? {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes),
      records[found].state == .transferRequested || records[found].state == .readyForMutation,
      let mutation = records[found].mutation,
      virtBackingMutationRevocationScope(mutation) == scope
    else { return nil }
    return VirtHandoffTransferKey(
      generation: records[found].generation, serial: records[found].transferSerial)
  }

  /// Cancel a transfer after revocation but before mutation. Consumers that
  /// were already revoked will fault again and republish; those still present
  /// remain exact. This is the correct failure path for a copy that could not
  /// allocate a frame: the old backing was never replaced. When neither a
  /// consumer, an admission nor lease ownership remains, the record itself
  /// closes as well: it carries no authority, and keeping one empty record per
  /// failed backing operation would eventually exhaust fixed coordination
  /// storage under pressure.
  public borrowing func cancelTransfer(
    _ identity: VirtBackingIdentity, mutation: VirtBackingMutation
  ) -> Bool {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes),
      records[found].state == .transferRequested || records[found].state == .readyForMutation,
      records[found].mutation == mutation
    else { return false }
    records[found].state = .open
    records[found].mutation = nil
    records[found].transferSerial &+= 1
    if records[found].consumers == 0 && records[found].admissions == 0
      && records[found].lease == nil
    {
      unlink(found)
      releaseSlot(found)
    }
    return true
  }

  private func releaseSlot(_ slot: Int) {
    let generation = records[slot].generation
    let bucketHead = records[slot].bucketHead
    records[slot] = VirtHandoffRecord()
    records[slot].generation = generation
    records[slot].bucketHead = bucketHead
    records[slot].freeNext = state.pointee.freeHead
    state.pointee.freeHead = slot
    state.pointee.activeCount -= 1
  }

  /// Complete the mutation. A mutation that replaces or releases backing
  /// closes the ownership epoch and returns the pager lease that may now be
  /// unpinned. An authority-only mutation (a shared-file write upgrade or a
  /// cache-policy change) instead reopens the same backing epoch: its lease is
  /// still backing ownership rather than a release. A nonnil result is the
  /// success proof; nil means the mutation is not the owner or the consumers
  /// it requires have not all been revoked, and nothing may be unpinned.
  public borrowing func completeTransfer(
    _ identity: VirtBackingIdentity, mutation: VirtBackingMutation
  ) -> VirtBackingRelease? {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes),
      records[found].state == .readyForMutation,
      records[found].mutation == mutation,
      requiredConsumers(found) == 0
    else { return nil }
    if !virtBackingMutationHandsOffStorage(mutation) {
      records[found].mutation = nil
      records[found].state = .open
      records[found].transferSerial &+= 1
      return VirtBackingRelease(identity: identity, lease: nil)
    }
    guard records[found].consumers == 0 else { return nil }
    let release = VirtBackingRelease(identity: identity, lease: records[found].lease)
    unlink(found)
    releaseSlot(found)
    return release
  }

  /// Close an open backing epoch that never gained consumers and is not being
  /// mutated. This is object teardown of a backing that no fault published;
  /// like completion it returns the lease only after proving no consumer can
  /// name the frame.
  public borrowing func closeIfUnpublished(
    _ identity: VirtBackingIdentity
  ) -> VirtBackingRelease? {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes),
      records[found].state == .open,
      records[found].consumers == 0,
      records[found].admissions == 0,
      records[found].mutation == nil
    else { return nil }
    let release = VirtBackingRelease(identity: identity, lease: records[found].lease)
    unlink(found)
    releaseSlot(found)
    return release
  }

  public borrowing func activeCount() -> Int { state.pointee.activeCount }

  /// Diagnostic exact-chain cost used by scale conformance tests.
  public borrowing func lookupProbeCount(_ identity: VirtBackingIdentity) -> Int {
    var probes = 0
    _ = slot(for: identity, probes: &probes)
    return probes
  }
}
