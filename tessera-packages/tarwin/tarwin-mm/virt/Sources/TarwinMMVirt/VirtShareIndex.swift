/// One translated page shared by a CPU or device consumer. Records are page
/// granularity: revocation and backing handoff must never infer that two
/// pages of one mapping have the same lifetime, large translations included.
/// The virtual address is part of the exact key because one consumer may map
/// the same backing page at more than one alias.
public struct VirtShareRecord {
  fileprivate var active = false
  /// True once the translation whose capacity this record reserved has been
  /// published. A reserved-but-unpublished record is capacity owned by one
  /// fault transaction and is not a revocation target.
  fileprivate var live = false
  fileprivate var identity = VirtBackingIdentity.inactive
  fileprivate var consumer = VirtConsumer.cpu(addressSpace: 0)
  fileprivate var virtualAddress: UInt64 = 0
  fileprivate var writePublished = false
  fileprivate var executePublished = false
  fileprivate var generation: UInt64 = 0

  fileprivate var backingPrevious = -1
  fileprivate var backingNext = -1
  fileprivate var consumerPrevious = -1
  fileprivate var consumerNext = -1
  /// Fixed hash-bucket heads. They are index storage, not payload, so they
  /// survive teardown and reuse of the record they happen to occupy.
  fileprivate var backingBucketHead = -1
  fileprivate var consumerBucketHead = -1
  fileprivate var freeNext = -1

  public init() {}
}

public struct VirtShareHandle: Equatable, Sendable {
  public let slot: Int
  let generation: UInt64
}

public struct VirtShareEntry: Equatable, Sendable {
  public let handle: VirtShareHandle
  public let identity: VirtBackingIdentity
  public let consumer: VirtConsumer
  public let virtualAddress: UInt64
  public let writePublished: Bool
  public let executePublished: Bool
}

public struct VirtShareIndexState {
  public fileprivate(set) var freeHead = -1
  public fileprivate(set) var activeCount = 0
  /// Backing-chain nodes inspected by the most recent revocation-target
  /// collection. This is diagnostic scale evidence for bounded collection;
  /// completion proofs must not move this counter.
  public fileprivate(set) var lastRevocationTargetProbeCount = 0
  /// Consumer-chain nodes inspected by the most recent scoped removal. This
  /// is diagnostic scale evidence that wholesale teardown is one exact-chain
  /// pass rather than a repeated head scan.
  public fileprivate(set) var lastConsumerRemovalProbeCount = 0
  public init() {}
}

/// Result of one bounded exact-chain target collection. `resumeSlot` is the
/// first chain node the collection did not examine; it is not one of the
/// batch's targets, so completing those targets cannot invalidate the resume
/// position. A negative slot means the collection reached the chain end.
struct VirtRevocationTargetCollection {
  var count = 0
  var exhausted = false
  var resumeSlot = -1
  var resumeGeneration: UInt64 = 0
}

/// Fixed-capacity reverse index of shared mappings. It answers the two
/// questions the fault path needs without scanning unrelated mappings:
/// exactly which consumers translate one backing page, and exactly which
/// backing pages one consumer translates. Both chains are hash-indexed and
/// intrusive; inserting or removing one page-consumer relation is bounded by
/// its bucket chain rather than the table or mapping history.
public struct VirtShareIndex: ~Copyable {
  private let records: VirtRecordTable<VirtShareRecord>
  private let state: VirtRecordCell<VirtShareIndexState>

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(
    records: UnsafeMutableBufferPointer<VirtShareRecord>,
    state: UnsafeMutablePointer<VirtShareIndexState>
  ) {
    for slot in records.indices {
      let generation = unsafe records[slot].generation
      let backingHead = unsafe records[slot].backingBucketHead
      let consumerHead = unsafe records[slot].consumerBucketHead
      unsafe records[slot] = VirtShareRecord()
      unsafe records[slot].generation = generation
      unsafe records[slot].backingBucketHead = backingHead
      unsafe records[slot].consumerBucketHead = consumerHead
      unsafe records[slot].freeNext = slot + 1 == records.count ? -1 : slot + 1
    }
    unsafe state.pointee = VirtShareIndexState()
    unsafe state.pointee.freeHead = records.isEmpty ? -1 : 0
    self.records = unsafe VirtRecordTable(records)
    self.state = unsafe VirtRecordCell(state)
  }

  /// Continue a reverse index over storage already initialized by one
  /// `VirtShareIndex` (normally the index consumed by the fault director)
  /// without resetting a record or the free state. This veneer form exists
  /// because the fault director and the translation-owner decorator are two
  /// serialized readers of the same exact relations: constructing either one
  /// with the resetting initializer after relations existed would erase the
  /// revocation evidence the other had already published.
  ///
  /// The caller promises that the storage was initialized before first use,
  /// remains pinned, and is reached only inside one serialized memory-owner
  /// critical section. The two veneers are therefore views of one index,
  /// never independent ownership domains.
  // Invariant: the caller's storage and serialization promise above, taken
  // once; this initializer deliberately writes nothing to the records.
  public init(
    continuing records: UnsafeMutableBufferPointer<VirtShareRecord>,
    state: UnsafeMutablePointer<VirtShareIndexState>
  ) {
    self.records = unsafe VirtRecordTable(records)
    self.state = unsafe VirtRecordCell(state)
  }

  private func backingBucket(_ identity: VirtBackingIdentity) -> Int? {
    guard !records.isEmpty, identity.valid else { return nil }
    return Int(virtAvalanche(identity.backing.chainHash) % UInt64(records.count))
  }

  private func consumerBucket(_ consumer: VirtConsumer) -> Int? {
    guard !records.isEmpty, consumer.valid else { return nil }
    return Int(virtAvalanche(virtConsumerChainHash(consumer)) % UInt64(records.count))
  }

  private func linkBacking(_ slot: Int) {
    guard let bucket = backingBucket(records[slot].identity) else { return }
    let old = records[bucket].backingBucketHead
    records[slot].backingPrevious = -1
    records[slot].backingNext = old
    if old >= 0 { records[old].backingPrevious = slot }
    records[bucket].backingBucketHead = slot
  }

  private func unlinkBacking(_ slot: Int) {
    guard let bucket = backingBucket(records[slot].identity) else { return }
    let previous = records[slot].backingPrevious
    let next = records[slot].backingNext
    if previous >= 0 {
      records[previous].backingNext = next
    } else {
      records[bucket].backingBucketHead = next
    }
    if next >= 0 { records[next].backingPrevious = previous }
    records[slot].backingPrevious = -1
    records[slot].backingNext = -1
  }

  private func linkConsumer(_ slot: Int) {
    guard let bucket = consumerBucket(records[slot].consumer) else { return }
    let old = records[bucket].consumerBucketHead
    records[slot].consumerPrevious = -1
    records[slot].consumerNext = old
    if old >= 0 { records[old].consumerPrevious = slot }
    records[bucket].consumerBucketHead = slot
  }

  private func unlinkConsumer(_ slot: Int) {
    guard let bucket = consumerBucket(records[slot].consumer) else { return }
    let previous = records[slot].consumerPrevious
    let next = records[slot].consumerNext
    if previous >= 0 {
      records[previous].consumerNext = next
    } else {
      records[bucket].consumerBucketHead = next
    }
    if next >= 0 { records[next].consumerPrevious = previous }
    records[slot].consumerPrevious = -1
    records[slot].consumerNext = -1
  }

  private func unlinkIndexes(_ slot: Int) {
    unlinkBacking(slot)
    unlinkConsumer(slot)
  }

  private func entry(_ slot: Int) -> VirtShareEntry {
    VirtShareEntry(
      handle: VirtShareHandle(slot: slot, generation: records[slot].generation),
      identity: records[slot].identity, consumer: records[slot].consumer,
      virtualAddress: records[slot].virtualAddress,
      writePublished: records[slot].writePublished,
      executePublished: records[slot].executePublished)
  }

  private func exactSlot(
    _ identity: VirtBackingIdentity, consumer: VirtConsumer, virtualAddress: UInt64,
    probes: inout Int
  ) -> Int? {
    guard let bucket = backingBucket(identity) else { return nil }
    var slot = records[bucket].backingBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      probes += 1
      if records[slot].active && records[slot].live && records[slot].identity == identity
        && records[slot].consumer == consumer && records[slot].virtualAddress == virtualAddress
      {
        return slot
      }
      slot = records[slot].backingNext
    }
    return nil
  }

  public borrowing func lookup(
    _ identity: VirtBackingIdentity, consumer: VirtConsumer, virtualAddress: UInt64
  ) -> VirtShareEntry? {
    var probes = 0
    guard let slot = exactSlot(
      identity, consumer: consumer, virtualAddress: virtualAddress, probes: &probes)
    else { return nil }
    return entry(slot)
  }

  /// Diagnostic chain cost of one exact lookup, used by the scale tests to
  /// prove indexed rather than whole-table behavior.
  public borrowing func lookupProbeCount(
    _ identity: VirtBackingIdentity, consumer: VirtConsumer, virtualAddress: UInt64
  ) -> Int {
    var probes = 0
    _ = exactSlot(identity, consumer: consumer, virtualAddress: virtualAddress, probes: &probes)
    return probes
  }

  /// Backing-chain nodes inspected by the most recent revocation-target
  /// collection. Completion proofs use the handoff ledger's exact scoped
  /// counts and therefore leave this evidence untouched.
  public borrowing func revocationTargetProbeCount() -> Int {
    state.pointee.lastRevocationTargetProbeCount
  }

  /// Whether one exact relation can be represented without mutating the
  /// index. The fault director makes this proof before a translation is
  /// published; a live translation for which no reverse-index relation can
  /// exist would be impossible to revoke exactly.
  public borrowing func canInsert(
    _ identity: VirtBackingIdentity, consumer: VirtConsumer, virtualAddress: UInt64
  ) -> Bool {
    guard identity.valid, consumer.valid else { return false }
    var probes = 0
    if exactSlot(
      identity, consumer: consumer, virtualAddress: virtualAddress, probes: &probes) != nil
    {
      return true
    }
    let slot = state.pointee.freeHead
    return slot >= 0 && records.indices.contains(slot) && !records[slot].active
      && state.pointee.activeCount < records.count && records[slot].generation != .max
  }

  /// Reserve fixed reverse-index capacity for one translation before the
  /// translation owner may publish it. A reserved record is not linked into
  /// either lookup chain and is not a revocation target; it exists only so a
  /// later publication cannot fail for lack of coordination storage. Nil means
  /// invalid input, a duplicate live relation, or exhausted fixed storage.
  public borrowing func reservePublication(
    _ identity: VirtBackingIdentity, consumer: VirtConsumer, virtualAddress: UInt64,
    write: Bool, execute: Bool
  ) -> VirtShareHandle? {
    // Section 13.4 has no write-execute translation. The reverse index is
    // not a place to admit a shape the fault planner can never legally
    // publish; apart from being invalid, such a shape would make scoped
    // write/execute revocation unable to count the consumer exactly once.
    guard identity.valid, consumer.valid, !(write && execute) else { return nil }
    var probes = 0
    guard exactSlot(
      identity, consumer: consumer, virtualAddress: virtualAddress, probes: &probes) == nil
    else { return nil }
    let slot = state.pointee.freeHead
    guard slot >= 0, records.indices.contains(slot), !records[slot].active,
      state.pointee.activeCount < records.count, records[slot].generation != .max
    else { return nil }
    state.pointee.freeHead = records[slot].freeNext
    records[slot].freeNext = -1
    records[slot].generation += 1
    records[slot].active = true
    records[slot].live = false
    records[slot].identity = identity
    records[slot].consumer = consumer
    records[slot].virtualAddress = virtualAddress
    records[slot].writePublished = write
    records[slot].executePublished = execute
    records[slot].backingPrevious = -1
    records[slot].backingNext = -1
    records[slot].consumerPrevious = -1
    records[slot].consumerNext = -1
    state.pointee.activeCount += 1
    return VirtShareHandle(slot: slot, generation: records[slot].generation)
  }

  /// Make a reserved relation live after its translation publication and its
  /// backing-consumer admission have both succeeded. Linking is the exact
  /// point at which revocation can name the translation.
  public borrowing func commitPublication(_ handle: VirtShareHandle) -> Bool {
    guard records.indices.contains(handle.slot), records[handle.slot].active,
      !records[handle.slot].live, records[handle.slot].generation == handle.generation
    else { return false }
    let slot = handle.slot
    records[slot].live = true
    linkBacking(slot)
    linkConsumer(slot)
    return true
  }

  /// Release the capacity of a translation that was never published. No
  /// backing consumer is unpublished here because the reservation itself owns
  /// no backing consumer count.
  public borrowing func cancelPublicationReservation(_ handle: VirtShareHandle) -> Bool {
    guard records.indices.contains(handle.slot), records[handle.slot].active,
      !records[handle.slot].live, records[handle.slot].generation == handle.generation
    else { return false }
    releaseSlot(handle.slot)
    return true
  }

  /// Insert one already published page-consumer relation. Integrators use this
  /// when admission and translation publication are atomic outside the fault
  /// director; the director itself uses reservation/commit so publication can
  /// never precede representability.
  public borrowing func insert(
    _ identity: VirtBackingIdentity, consumer: VirtConsumer, virtualAddress: UInt64,
    write: Bool, execute: Bool
  ) -> VirtShareHandle? {
    guard let reservation = reservePublication(
      identity, consumer: consumer, virtualAddress: virtualAddress,
      write: write, execute: execute)
    else { return nil }
    guard commitPublication(reservation) else {
      _ = cancelPublicationReservation(reservation)
      return nil
    }
    return reservation
  }

  private func releaseSlot(_ slot: Int) {
    let generation = records[slot].generation
    let backingHead = records[slot].backingBucketHead
    let consumerHead = records[slot].consumerBucketHead
    records[slot] = VirtShareRecord()
    records[slot].generation = generation
    records[slot].backingBucketHead = backingHead
    records[slot].consumerBucketHead = consumerHead
    records[slot].freeNext = state.pointee.freeHead
    state.pointee.freeHead = slot
    state.pointee.activeCount -= 1
  }

  /// Remove one exact relation after its CPU translation or device ATC entry
  /// has been invalidated. A stale generation removes nothing.
  public borrowing func remove(_ handle: VirtShareHandle) -> VirtShareEntry? {
    guard records.indices.contains(handle.slot), records[handle.slot].active,
      records[handle.slot].live, records[handle.slot].generation == handle.generation
    else { return nil }
    let slot = handle.slot
    let removed = entry(slot)
    unlinkIndexes(slot)
    releaseSlot(slot)
    return removed
  }

  public borrowing func entry(for handle: VirtShareHandle) -> VirtShareEntry? {
    guard records.indices.contains(handle.slot), records[handle.slot].active,
      records[handle.slot].live, records[handle.slot].generation == handle.generation
    else { return nil }
    return entry(handle.slot)
  }

  /// Replace the permission bits of an already indexed publication. This is
  /// used only when the translation itself was atomically upgraded after the
  /// backing operation; it never performs or replaces revocation.
  public borrowing func setPermissions(
    _ handle: VirtShareHandle, write: Bool, execute: Bool
  ) -> Bool {
    guard records.indices.contains(handle.slot), records[handle.slot].active,
      records[handle.slot].live, records[handle.slot].generation == handle.generation,
      !(write && execute)
    else { return false }
    records[handle.slot].writePublished = write
    records[handle.slot].executePublished = execute
    return true
  }

  /// Visit every live consumer of one backing page. The visitor runs under
  /// the caller's serialization and must not mutate the index.
  public borrowing func forEachBacking(
    _ identity: VirtBackingIdentity, _ visit: (VirtShareEntry) -> Void
  ) -> Int {
    guard let bucket = backingBucket(identity) else { return 0 }
    var count = 0
    var slot = records[bucket].backingBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      if records[slot].active && records[slot].live && records[slot].identity == identity {
        count += 1
        visit(entry(slot))
      }
      slot = records[slot].backingNext
    }
    return count
  }

  /// Visit the consumers revocation must cover for one backing page. This is
  /// the unbounded diagnostic/enumeration form of the same exact-chain walk;
  /// memory-owner revocation uses the target- and scan-bounded form below.
  public borrowing func forEachRevocationTarget(
    _ identity: VirtBackingIdentity, scope: VirtRevocationScope,
    _ visit: (VirtShareEntry) -> Void
  ) -> Int {
    collectRevocationTargetBatch(
      identity, scope: scope, maximum: Int.max, probeMaximum: Int.max,
      cursor: nil, visit
    ).count
  }

  /// Collect at most `maximum` revocation targets of one backing page while
  /// examining at most `probeMaximum` chain nodes. `slot` always names the
  /// first unexamined node when either bound stops the walk: target removal
  /// after collection cannot invalidate that position because it was never one
  /// of the collected targets. `cursor` may name that position from an earlier
  /// collection of the same identity and scope. It is validated by slot
  /// generation before use; a stale cursor merely restarts at the chain head,
  /// never skips or reuses the wrong translation. The entries remain live
  /// throughout collection, so the caller can invalidate and remove them only
  /// after this walk has ended.
  borrowing func collectRevocationTargetBatch(
    _ identity: VirtBackingIdentity, scope: VirtRevocationScope, maximum: Int,
    probeMaximum: Int, cursor: VirtTranslationRevocationCursor?,
    _ visit: (VirtShareEntry) -> Void
  ) -> VirtRevocationTargetCollection {
    var collection = VirtRevocationTargetCollection()
    state.pointee.lastRevocationTargetProbeCount = 0
    guard scope != .none, maximum > 0, probeMaximum > 0,
      let bucket = backingBucket(identity)
    else {
      collection.exhausted = true
      return collection
    }

    if let cursor, cursor.started, cursor.identity == identity, cursor.scope == scope {
      if cursor.exhausted {
        collection.exhausted = true
        return collection
      }
    }

    var slot = records[bucket].backingBucketHead
    if let cursor, cursor.started, cursor.identity == identity, cursor.scope == scope,
      cursor.slot >= 0, records.indices.contains(cursor.slot),
      records[cursor.slot].active, records[cursor.slot].live,
      backingBucket(records[cursor.slot].identity) == bucket,
      records[cursor.slot].generation == cursor.generation
    {
      slot = cursor.slot
    }

    var seen = 0
    while slot >= 0, seen < records.count, collection.count < maximum,
      seen < probeMaximum
    {
      seen += 1
      let current = slot
      let next = records[current].backingNext
      if records[current].active && records[current].live
        && records[current].identity == identity
      {
        let selected =
          switch scope {
          case .none: false
          case .allConsumers: true
          case .writableConsumers: records[current].writePublished
          case .executeConsumers: records[current].executePublished
          case .writableOrExecuteConsumers:
            records[current].writePublished || records[current].executePublished
          }
        if selected {
          collection.count += 1
          visit(entry(current))
        }
      }
      slot = next
    }
    collection.exhausted = slot < 0
    if !collection.exhausted {
      collection.resumeSlot = slot
      if records.indices.contains(slot) {
        collection.resumeGeneration = records[slot].generation
      }
    }
    state.pointee.lastRevocationTargetProbeCount = seen
    return collection
  }

  /// Visit every backing relation of one consumer, across objects. Process
  /// teardown and device unbind use this chain rather than scanning backing
  /// history.
  public borrowing func forEachConsumer(
    _ consumer: VirtConsumer, _ visit: (VirtShareEntry) -> Void
  ) -> Int {
    guard let bucket = consumerBucket(consumer) else { return 0 }
    var count = 0
    var slot = records[bucket].consumerBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      if records[slot].active && records[slot].live && records[slot].consumer == consumer {
        count += 1
        visit(entry(slot))
      }
      slot = records[slot].consumerNext
    }
    return count
  }

  /// Remove and return one live relation of a consumer, or nil when none is
  /// left. This is one exact-chain removal. Wholesale teardown uses the
  /// visiting `removeAll` form instead: repeating this head scan for every
  /// target would multiply unrelated collision fan-out by the target count.
  public borrowing func removeFirst(consumer: VirtConsumer) -> VirtShareEntry? {
    guard let bucket = consumerBucket(consumer) else { return nil }
    var slot = records[bucket].consumerBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      if records[slot].active && records[slot].live && records[slot].consumer == consumer {
        let removed = entry(slot)
        unlinkIndexes(slot)
        releaseSlot(slot)
        return removed
      }
      slot = records[slot].consumerNext
    }
    return nil
  }

  /// Remove every matching relation of one consumer inside one virtual
  /// page-base interval. Relations are page-granular, so interval membership
  /// is exact even when the translation owner later merges them into a large
  /// page. Removal follows the consumer's hash chain once; the next link is
  /// captured before unlinking, and the visitor runs after the relation is
  /// out of both indexes but before this serialized removal operation has
  /// returned. The visitor must not mutate this index; the fault director
  /// uses it to unpublish the matching backing-consumer count.
  public borrowing func removeAll(
    consumer: VirtConsumer, virtualBase: UInt64, virtualSize: UInt64,
    scope: VirtRevocationScope, _ visit: (VirtShareEntry) -> Void
  ) -> Int {
    state.pointee.lastConsumerRemovalProbeCount = 0
    guard scope != .none, virtualSize != 0,
      virtualBase <= UInt64.max - virtualSize,
      let bucket = consumerBucket(consumer)
    else { return 0 }
    let end = virtualBase + virtualSize
    var count = 0
    var slot = records[bucket].consumerBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      let next = records[slot].consumerNext
      if records[slot].active && records[slot].live && records[slot].consumer == consumer {
        let address = records[slot].virtualAddress
        let inRange = address >= virtualBase && address < end
        let selected =
          switch scope {
          case .none: false
          case .allConsumers: true
          case .writableConsumers: records[slot].writePublished
          case .executeConsumers: records[slot].executePublished
          case .writableOrExecuteConsumers:
            records[slot].writePublished || records[slot].executePublished
          }
        if inRange && selected {
          let removed = entry(slot)
          unlinkIndexes(slot)
          releaseSlot(slot)
          count += 1
          visit(removed)
        }
      }
      slot = next
    }
    state.pointee.lastConsumerRemovalProbeCount = seen
    return count
  }

  /// Withdraw the authority `scope` names from every matching live relation
  /// of one consumer inside one virtual page-base interval, leaving the
  /// translation's backing relation indexed. This is the reverse-index half
  /// of a scoped permission revocation: the translation owner has already
  /// changed the table entry, so the consumer remains a reader (or remains
  /// indexed with no write or execute authority for a full write-or-execute
  /// withdrawal) rather than becoming invisible to backing-handoff counting.
  /// The scan follows the consumer chain once and never removes capacity.
  ///
  /// `update` runs immediately after each relation's bits change, still inside
  /// this serialized index operation, with the updated entry and exactly the
  /// authorities this relation lost. The fault director uses that callback to
  /// move the handoff ledger's scoped counts in the same operation; it must
  /// not mutate this index. A false answer stops the scan at that first
  /// coordination refusal rather than widening a split between the indexes.
  public borrowing func revokePermissionsAll(
    consumer: VirtConsumer, virtualBase: UInt64, virtualSize: UInt64,
    scope: VirtRevocationScope,
    update: (VirtShareEntry, Bool, Bool) -> Bool
  ) -> Int {
    state.pointee.lastConsumerRemovalProbeCount = 0
    guard scope == .writableConsumers || scope == .executeConsumers
      || scope == .writableOrExecuteConsumers,
      virtualSize != 0, virtualBase <= UInt64.max - virtualSize,
      let bucket = consumerBucket(consumer)
    else { return 0 }
    let end = virtualBase + virtualSize
    var count = 0
    var slot = records[bucket].consumerBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      if records[slot].active && records[slot].live && records[slot].consumer == consumer {
        let address = records[slot].virtualAddress
        let writeRevoked: Bool
        let executeRevoked: Bool
        switch scope {
        case .none, .allConsumers:
          writeRevoked = false
          executeRevoked = false
        case .writableConsumers:
          writeRevoked = records[slot].writePublished
          executeRevoked = false
        case .executeConsumers:
          writeRevoked = false
          executeRevoked = records[slot].executePublished
        case .writableOrExecuteConsumers:
          writeRevoked = records[slot].writePublished
          executeRevoked = records[slot].executePublished
        }
        if address >= virtualBase && address < end && (writeRevoked || executeRevoked) {
          if writeRevoked { records[slot].writePublished = false }
          if executeRevoked { records[slot].executePublished = false }
          count += 1
          if !update(entry(slot), writeRevoked, executeRevoked) {
            state.pointee.lastConsumerRemovalProbeCount = seen
            return count
          }
        }
      }
      slot = records[slot].consumerNext
    }
    state.pointee.lastConsumerRemovalProbeCount = seen
    return count
  }

  /// The index-only form of scoped permission withdrawal. Coordinated memory
  /// composition uses the fault director's range operation instead, so the
  /// handoff ledger's write/execute consumer counts move with these bits.
  public borrowing func revokePermissionsAll(
    consumer: VirtConsumer, virtualBase: UInt64, virtualSize: UInt64,
    scope: VirtRevocationScope
  ) -> Int {
    revokePermissionsAll(
      consumer: consumer, virtualBase: virtualBase, virtualSize: virtualSize, scope: scope
    ) { _, _, _ in true }
  }

  /// Consumer-chain nodes inspected by the most recent scoped removal. A
  /// wholesale teardown is asymptotically exact when this is one chain pass:
  /// target removals plus at most the bucket's collision fan-out, never that
  /// fan-out multiplied by the number of removed translations.
  public borrowing func consumerRemovalProbeCount() -> Int {
    state.pointee.lastConsumerRemovalProbeCount
  }

  /// Remove every relation of a consumer whose translations have already
  /// been invalidated wholesale. Returns the entries removed. Removal follows
  /// the exact consumer chain once and stores the next link before unlinking.
  public borrowing func removeAll(consumer: VirtConsumer) -> Int {
    removeAll(
      consumer: consumer, virtualBase: 0, virtualSize: UInt64.max,
      scope: .allConsumers
    ) { _ in }
  }

  public borrowing func activeCount() -> Int { state.pointee.activeCount }


  /// Number of exact consumer-chain nodes inspected by a diagnostic walk.
  /// Process and device teardown cost follows this chain, not backing history.
  public borrowing func consumerChainProbeCount(_ consumer: VirtConsumer) -> Int {
    guard let bucket = consumerBucket(consumer) else { return 0 }
    var probes = 0
    var slot = records[bucket].consumerBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      probes += 1
      slot = records[slot].consumerNext
    }
    return probes
  }

  /// Number of exact backing-chain nodes inspected by a diagnostic walk.
  public borrowing func backingChainProbeCount(_ identity: VirtBackingIdentity) -> Int {
    guard let bucket = backingBucket(identity) else { return 0 }
    var probes = 0
    var slot = records[bucket].backingBucketHead
    var seen = 0
    while slot >= 0, seen < records.count {
      seen += 1
      probes += 1
      slot = records[slot].backingNext
    }
    return probes
  }
}
