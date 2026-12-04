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
  fileprivate var mutation: VirtBackingMutation? = nil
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
  public let mutation: VirtBackingMutation?
}

public struct VirtHandoffIndexState {
  public fileprivate(set) var freeHead = -1
  public fileprivate(set) var activeCount = 0
  public init() {}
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
    return Int(virtAvalanche(identity.backing) % UInt64(records.count))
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

  /// Open or reuse the ledger record through which backing may be published.
  /// Nil means the backing already has a transfer in progress, the incoming
  /// lease is not the lease the record owns, or fixed coordination storage is
  /// exhausted. A caller must treat the first two as retryable fault races and
  /// the last as a configuration failure; it must never publish anyway.
  public borrowing func openForPublication(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?
  ) -> VirtHandoffHandle? {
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
      return handle(existing)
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
    records[slot].mutation = nil
    link(slot)
    state.pointee.activeCount += 1
    return handle(slot)
  }

  private func requiredConsumers(_ slot: Int) -> Int {
    // A shared-file write upgrade changes write authority, not the frame.
    // Read-only consumers may keep valid read translations through it; every
    // mutation that replaces, takes or releases backing needs all consumers.
    if records[slot].mutation == .fileWriteUpgrade { return records[slot].writeConsumers }
    return records[slot].consumers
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
  /// no new writable consumer is admitted until the upgrade finishes.
  public borrowing func publish(_ handle: VirtHandoffHandle, write: Bool) -> Bool {
    guard valid(handle), records[handle.slot].consumers < Int.max else { return false }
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
    records[slot].consumers += 1
    if write { records[slot].writeConsumers += 1 }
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

  /// Remove one consumer after its translation invalidation is complete. The
  /// count is exact rather than consumer-shaped because the share index is
  /// the exact consumer list; both are updated in one serialized operation.
  public borrowing func unpublish(_ handle: VirtHandoffHandle, write: Bool) -> Bool {
    guard valid(handle), records[handle.slot].consumers > 0 else { return false }
    let slot = handle.slot
    if write {
      guard records[slot].writeConsumers > 0 else { return false }
      records[slot].writeConsumers -= 1
    }
    records[slot].consumers -= 1
    becomeReadyIfDrained(slot)
    return true
  }

  /// Remove one consumer by backing identity. The share entry supplies
  /// whether that consumer held write authority; one invalidated translation
  /// is exactly one call here.
  public borrowing func unpublishOne(_ identity: VirtBackingIdentity, write: Bool) -> Bool {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes) else { return false }
    return unpublish(handle(found), write: write)
  }

  public borrowing func snapshot(_ handle: VirtHandoffHandle) -> VirtHandoffSnapshot? {
    guard valid(handle) else { return nil }
    let record = records[handle.slot]
    return VirtHandoffSnapshot(
      identity: record.identity, kind: record.kind, state: record.state,
      lease: record.lease, consumers: record.consumers, writeConsumers: record.writeConsumers,
      mutation: record.mutation)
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
  /// when no fault ever published the page. Repeated requests for the same
  /// mutation are idempotent; a different mutation is a conflict rather than
  /// a queued silent rewrite of ownership.
  public borrowing func requestTransfer(
    _ identity: VirtBackingIdentity, kind: VirtBackingKind, lease: VirtPagerLease?,
    mutation: VirtBackingMutation
  ) -> VirtTransferStatus {
    guard let handle = openForPublication(identity, kind: kind, lease: lease) ?? existingTransferHandle(
      identity, mutation: mutation)
    else { return .invalid }
    let slot = handle.slot
    if records[slot].state != .open, records[slot].mutation != mutation { return .conflict }
    if records[slot].state == .open {
      records[slot].mutation = mutation
      records[slot].state = requiredConsumers(slot) == 0 ? .readyForMutation : .transferRequested
    }
    if records[slot].mutation != mutation { return .conflict }
    let required = requiredConsumers(slot)
    return required == 0 ? .ready : .revokeRequired(required)
  }

  private func existingTransferHandle(
    _ identity: VirtBackingIdentity, mutation: VirtBackingMutation
  ) -> VirtHandoffHandle? {
    var probes = 0
    guard let found = slot(for: identity, probes: &probes),
      records[found].mutation == mutation
    else { return nil }
    return handle(found)
  }

  /// Cancel a transfer after revocation but before mutation. Consumers that
  /// were already revoked will fault again and republish; those still present
  /// remain exact. This is the correct failure path for a copy that could not
  /// allocate a frame: the old backing was never replaced.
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
