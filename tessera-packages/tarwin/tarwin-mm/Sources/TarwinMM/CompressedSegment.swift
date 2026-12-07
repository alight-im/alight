import KCore

public enum CompressedCodec: UInt8, Equatable, Sendable {
  case lz4Reclaim = 0
  case zstdLevel1Background = 1
}

public struct CompressedSlot {
  fileprivate var serial: UInt64 = 0
  fileprivate var offset = 0, size = 0
  fileprivate var tagged = false
  fileprivate var codec = CompressedCodec.lz4Reclaim
  fileprivate var references: UInt32 = 0
  fileprivate var accessAge: UInt8 = 0
  /// The shard whose storage bytes hold this block. It is deliberately not
  /// derived from the slot index: compaction may move immutable bytes into a
  /// shard with free space while the stable slot identity remains owned by the
  /// shard that issued it. -1 means no stored bytes.
  fileprivate var storageShard = -1
  /// -2 means detached; -1 is the end of a caller-visible intrusive chain.
  fileprivate var freeNext = -2
  fileprivate var allAgePrevious = -2, allAgeNext = -2
  fileprivate var lz4AgePrevious = -2, lz4AgeNext = -2
  fileprivate var occupancyPrevious = -2, occupancyNext = -2
  public init() {}
}

/// Caller-owned scalability metadata for one compressed-storage shard. The
/// buffer holding these records must be pinned and disjoint from compressed
/// bytes and slot records; only `CompressedSegment` mutates the contents.
public struct CompressedSegmentShard {
  fileprivate var storageBase = 0
  fileprivate var usedBytes = 0
  fileprivate var slotBase = 0
  fileprivate var slotCount = 0
  fileprivate var freeSlotHead = -1
  fileprivate var freeSlots = 0
  fileprivate var heapPosition = -1
  /// Head and cardinality of the live blocks whose bytes occupy this shard,
  /// regardless of which shard owns their stable slots. Movement keeps this
  /// count no larger than the fixed slot count of one shard, so byte-shifting
  /// maintenance remains bounded by one shard rather than pool history.
  fileprivate var occupancyHead = -1
  fileprivate var occupancyCount = 0
  /// Position in the victim heap while this shard has live byte occupants;
  /// -1 while empty or when the caller did not supply victim-heap storage.
  fileprivate var victimHeapPosition = -1
  /// Intrusive membership in the exact free-byte bucket used for best-fit
  /// evacuation-target selection. -2 means detached; -1 is the head or end
  /// marker of the doubly linked bucket chain.
  fileprivate var targetPrevious = -2
  fileprivate var targetNext = -2
  public init() {}
}

/// A kernel-private backing reference, not a user handle. Never reuse a
/// segment identity, even when reinitializing the same physical frame.
/// Equality is the deduplication key for footprint accounting: clone-shared
/// blocks count once per process no matter how many entries reference them.
public struct CompressedPage: Equatable, Sendable {
  /// Segment, serial and slot are module-internal index key material. They
  /// are deliberately not public handle interface: callers treat the value as
  /// opaque while owner lookup hashes the exact identity inside TarwinMM.
  /// The read-only accessors below exist for exact backing-coordination
  /// keys, which must distinguish one compressed block from every other
  /// storage generation; they expose identity, never mutation.
  let segment, serial: UInt64
  let slot: Int
  public let storedBytes: UInt64

  /// Identity of the compressed segment that issued this block. Never
  /// reused, even when the same physical frame is reinitialized.
  public var segmentIdentity: UInt64 { segment }
  /// Mutation serial of the block inside its segment: reuse of a slot after
  /// reclamation or movement is a different generation of storage.
  public var mutationSerial: UInt64 { serial }
  /// Stable slot the segment issued the block into.
  public var slotIndex: Int { slot }
}

/// Exact evidence of one bounded victim-shard evacuation pass. Movement
/// preserves every compressed-page identity; the counts describe cost,
/// progress and whether capacity rather than the victim list stopped the
/// pass.
public struct CompressedShardEvacuationReport: Equatable, Sendable {
  public var attempted: UInt32 = 0
  public var moved: UInt32 = 0
  public var failed: UInt32 = 0
  public var bytesMoved: UInt64 = 0
  public var exhaustedVictim = false
  public var targetExhausted = false
  public init() {}
}

@safe
private struct SegmentBytes: ByteBuffer {
  let bytes: UnsafeMutableBufferPointer<UInt8>
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { unsafe UInt64(bytes.count) }
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { unsafe bytes[Int(offset)] }
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  @_semantics("tarwin.context.any")
  mutating func putByte(_ offset: UInt64, value: UInt8) { unsafe bytes[Int(offset)] = value }
}

private enum CompressedAgeClass {
  case all
  case lz4
}

/// A scalable pool of wired compressed-storage shards. Every shard is one
/// architecture base page with at most 64 metadata slots, so compaction never
/// scans more than one fixed-size shard. Cross-shard free-space selection is a
/// caller-owned binary heap, while age-indexed intrusive lists select cold
/// blocks without scanning slot or object history. The caller exclusively
/// owns the pool lock, backing pages and metadata. Frame, tags and codec
/// scratch must be pinned and disjoint from each other and storage.
@safe
public struct CompressedSegment: ~Copyable {
  private let id: UInt64
  private let storage: UnsafeMutableBufferPointer<UInt8>
  private let slots: RecordTable<CompressedSlot>
  private let shardStorage: RecordTable<CompressedSegmentShard>?
  private let shardPositions: RecordTable<Int>?
  private let victimPositions: RecordTable<Int>?
  private var victimHeapCount = 0
  /// Caller-owned exact free-byte bucket heads, when target indexing was
  /// supplied. The nonzero-bucket bitset is fixed by the architecture's
  /// largest base page: 16,384 byte sizes plus zero need 257 words.
  private let targetHeads: RecordTable<Int>?
  private var targetFreeWords = InlineArray<257, UInt64>(repeating: 0)
  /// Victim temporarily withheld from the target index by the evacuation
  /// pass that is emptying it. -1 means no suppression.
  private var targetSuppressedShard = -1
  private let shardCount: Int
  private let shardBytes: Int
  private let slotsPerShard: Int
  private var singleShard = CompressedSegmentShard()
  public private(set) var usedBytes = 0
  /// Live immutable compressed blocks in the segment. This is cardinality,
  /// not object-owner references: a clone-shared block counts once because it
  /// costs one piece of compressed storage. Pool-directory accounting republishes
  /// it after every mutation instead of scanning slot history.
  public private(set) var liveBlockCount = 0
  /// Shard candidates inspected by the most recent evacuation-target choice.
  /// Exact bucket-indexed selection inspects at most the one head it returns;
  /// compatibility instances without index storage inspect shard geometry.
  public private(set) var lastEvacuationTargetShardVisits = 0
  /// Key comparisons performed while repairing the shard free-space heap in
  /// the most recent store or final discard. This is diagnostic scale
  /// evidence; the reclaim path does not use it for ownership decisions.
  public private(set) var lastShardHeapKeyComparisons = 0
  private var serial: UInt64 = 0
  private var allAgeHeads = InlineArray<256, Int>(repeating: -1)
  private var lz4AgeHeads = InlineArray<256, Int>(repeating: -1)
  /// Exact cardinality of every fixed age bucket. The pressure ladder's
  /// availability snapshot sums at most the 256 coldness buckets rather than
  /// walking compressed-block history.
  private var allAgeCounts = InlineArray<256, Int>(repeating: 0)
  private var lz4AgeCounts = InlineArray<256, Int>(repeating: 0)

  /// Stable identity of this compressed-storage segment. Compositions use it
  /// to join the segment's maintained absolute accounting with the matching
  /// compressed-pool directory record without exposing the pool's mutable
  /// internals or scanning directory history.
  public var identity: UInt64 { id }

  /// Original one-shard form. It remains the smallest compressed pool: one
  /// wired base page and one caller-owned slot array of at most 64 entries.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(identity: UInt64, storage: UnsafeMutableBufferPointer<UInt8>,
    slots: UnsafeMutableBufferPointer<CompressedSlot>) {
    guard identity != 0, storage.count == 4096 || storage.count == 16384,
      (1...64).contains(slots.count) else { return nil }
    id = identity
    unsafe self.storage = storage
    self.slots = unsafe RecordTable(slots)
    shardStorage = nil
    shardPositions = nil
    victimPositions = nil
    targetHeads = nil
    shardCount = 1
    shardBytes = storage.count
    slotsPerShard = slots.count
    for i in slots.indices { unsafe slots[i] = CompressedSlot() }
    configureShard(0, storageBase: 0, slotBase: 0, slotCount: slots.count)
  }

  /// Multi-shard form. `storage` is a contiguous array of equal-sized wired
  /// base pages, `slots` supplies exactly 64 slots for each shard, `shards`
  /// supplies one metadata record per shard, `shardPositions` supplies the
  /// same number of allocation-heap positions, `victimPositions` may supply
  /// the same number of occupied-shard evacuation-heap positions, and
  /// `targetHeads` may supply one exact-free-byte bucket head for every byte
  /// count from zero through one shard's capacity. All storage is
  /// caller-pinned and fixed for the life of the pool; initialization is the
  /// only linear-time operation.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(identity: UInt64, storage: UnsafeMutableBufferPointer<UInt8>,
    slots: UnsafeMutableBufferPointer<CompressedSlot>,
    shards: UnsafeMutableBufferPointer<CompressedSegmentShard>,
    shardPositions: UnsafeMutableBufferPointer<Int>,
    victimPositions: UnsafeMutableBufferPointer<Int>? = nil,
    targetHeads: UnsafeMutableBufferPointer<Int>? = nil) {
    guard identity != 0, shards.count > 0, shardPositions.count == shards.count,
      victimPositions == nil || victimPositions?.count == shards.count,
      storage.count % shards.count == 0
    else { return nil }
    let bytesPerShard = storage.count / shards.count
    guard bytesPerShard == 4096 || bytesPerShard == 16384,
      slots.count == shards.count * 64,
      targetHeads == nil || targetHeads?.count == bytesPerShard + 1
    else { return nil }
    id = identity
    unsafe self.storage = storage
    self.slots = unsafe RecordTable(slots)
    shardStorage = unsafe RecordTable(shards)
    self.shardPositions = unsafe RecordTable(shardPositions)
    if let victimPositions { self.victimPositions = unsafe RecordTable(victimPositions) }
    else { self.victimPositions = nil }
    if let targetHeads {
      self.targetHeads = unsafe RecordTable(targetHeads)
      for index in targetHeads.indices { unsafe targetHeads[index] = -1 }
    } else {
      self.targetHeads = nil
    }
    shardCount = shards.count
    shardBytes = bytesPerShard
    slotsPerShard = 64
    for i in slots.indices { unsafe slots[i] = CompressedSlot() }
    for shard in 0..<shardCount {
      unsafe shardPositions[shard] = shard
      configureShard(
        shard, storageBase: shard * bytesPerShard, slotBase: shard * slotsPerShard,
        slotCount: slotsPerShard)
    }
  }

  private func shardPayload(_ index: Int) -> CompressedSegmentShard {
    if let shardStorage { return shardStorage[index] }
    return singleShard
  }

  private mutating func writeShard(_ index: Int, _ value: CompressedSegmentShard) {
    let old = shardPayload(index)
    if let shardStorage {
      shardStorage[index] = value
    } else {
      singleShard = value
    }
    guard targetHeads != nil else { return }
    let wasLinked = old.targetPrevious != -2
    let oldFree = shardBytes - old.usedBytes
    let free = shardBytes - value.usedBytes
    let eligible = evacuationTargetEligible(index)
    if wasLinked && (!eligible || oldFree != free) {
      unlinkEvacuationTarget(index, bucket: oldFree)
    }
    if eligible && shardPayload(index).targetPrevious == -2 {
      linkEvacuationTarget(index)
    }
  }

  private mutating func configureShard(
    _ index: Int, storageBase: Int, slotBase: Int, slotCount: Int
  ) {
    var value = CompressedSegmentShard()
    value.storageBase = storageBase
    value.slotBase = slotBase
    value.slotCount = slotCount
    value.freeSlots = slotCount
    value.heapPosition = index
    var head = -1
    for local in 0..<slotCount {
      let slot = slotBase + local
      slots[slot].freeNext = head
      slots[slot].storageShard = -1
      slots[slot].occupancyPrevious = -2
      slots[slot].occupancyNext = -2
      head = slot
    }
    value.freeSlotHead = head
    writeShard(index, value)
  }

  private func shardIndexForSlot(_ slot: Int) -> Int {
    slot / slotsPerShard
  }

  /// Exact free byte count used by the max-heap. A shard with no free slot is
  /// unusable even when it has byte room, so its key is zero.
  private func shardKey(_ index: Int) -> Int {
    let shard = shardPayload(index)
    guard shard.freeSlots > 0 else { return 0 }
    return shardBytes - shard.usedBytes
  }

  private mutating func setShardHeapPosition(_ shard: Int, _ position: Int) {
    if let shardStorage {
      shardStorage[shard].heapPosition = position
    } else {
      singleShard.heapPosition = position
    }
  }

  private mutating func swapHeapPositions(
    _ positions: RecordTable<Int>, _ first: Int, _ second: Int
  ) {
    let firstShard = positions[first]
    let secondShard = positions[second]
    positions[first] = secondShard
    positions[second] = firstShard
    setShardHeapPosition(firstShard, second)
    setShardHeapPosition(secondShard, first)
  }

  /// Repair one shard after its free-space key changes. All shards remain
  /// attached even at key zero, so insertion and removal have no ownership or
  /// detach/reattach edge cases; both bubble directions are O(log shardCount).
  private mutating func repairShardHeap(_ shard: Int) {
    lastShardHeapKeyComparisons = 0
    guard shardCount > 1, let positions = shardPositions else { return }
    var position = shardPayload(shard).heapPosition
    while position > 0 {
      let parent = (position - 1) / 2
      let childShard = positions[position]
      let parentShard = positions[parent]
      lastShardHeapKeyComparisons += 1
      guard shardKey(childShard) > shardKey(parentShard) else { break }
      swapHeapPositions(positions, position, parent)
      position = parent
    }
    while true {
      let left = position * 2 + 1
      let right = left + 1
      guard left < shardCount else { break }
      var largest = position
      lastShardHeapKeyComparisons += 1
      if shardKey(positions[left]) > shardKey(positions[largest]) { largest = left }
      if right < shardCount {
        lastShardHeapKeyComparisons += 1
        if shardKey(positions[right]) > shardKey(positions[largest]) { largest = right }
      }
      guard largest != position else { break }
      swapHeapPositions(positions, position, largest)
      position = largest
    }
  }

  private func bestShard() -> Int? {
    if shardCount == 1 { return shardKey(0) > 0 ? 0 : nil }
    guard let positions = shardPositions else { return nil }
    let shard = positions[0]
    return shardKey(shard) > 0 ? shard : nil
  }

  private func ageLink(_ slot: Int, _ kind: CompressedAgeClass) -> (previous: Int, next: Int) {
    switch kind {
    case .all: return (slots[slot].allAgePrevious, slots[slot].allAgeNext)
    case .lz4: return (slots[slot].lz4AgePrevious, slots[slot].lz4AgeNext)
    }
  }

  private func setAgeLink(
    _ slot: Int, _ kind: CompressedAgeClass, previous: Int, next: Int
  ) {
    switch kind {
    case .all:
      slots[slot].allAgePrevious = previous
      slots[slot].allAgeNext = next
    case .lz4:
      slots[slot].lz4AgePrevious = previous
      slots[slot].lz4AgeNext = next
    }
  }

  private func ageHead(_ kind: CompressedAgeClass, _ age: Int) -> Int {
    switch kind {
    case .all: return allAgeHeads[age]
    case .lz4: return lz4AgeHeads[age]
    }
  }

  private func ageCount(_ kind: CompressedAgeClass, _ age: Int) -> Int {
    switch kind {
    case .all: return allAgeCounts[age]
    case .lz4: return lz4AgeCounts[age]
    }
  }

  private mutating func setAgeHead(_ kind: CompressedAgeClass, _ age: Int, _ value: Int) {
    switch kind {
    case .all: allAgeHeads[age] = value
    case .lz4: lz4AgeHeads[age] = value
    }
  }

  private mutating func addAgeCount(_ kind: CompressedAgeClass, _ age: Int, _ delta: Int) {
    switch kind {
    case .all: allAgeCounts[age] += delta
    case .lz4: lz4AgeCounts[age] += delta
    }
  }

  private func ageLinked(_ slot: Int, _ kind: CompressedAgeClass) -> Bool {
    ageLink(slot, kind).previous != -2
  }

  private mutating func linkAge(_ slot: Int, _ kind: CompressedAgeClass) {
    let age = Int(slots[slot].accessAge)
    let oldHead = ageHead(kind, age)
    setAgeLink(slot, kind, previous: -1, next: oldHead)
    if oldHead >= 0 {
      let oldNext = ageLink(oldHead, kind).next
      setAgeLink(oldHead, kind, previous: slot, next: oldNext)
    }
    setAgeHead(kind, age, slot)
    addAgeCount(kind, age, 1)
  }

  private mutating func unlinkAge(_ slot: Int, _ kind: CompressedAgeClass) {
    guard ageLinked(slot, kind) else { return }
    let age = Int(slots[slot].accessAge)
    let links = ageLink(slot, kind)
    if links.previous >= 0 {
      setAgeLink(links.previous, kind, previous: ageLink(links.previous, kind).previous, next: links.next)
    } else {
      setAgeHead(kind, age, links.next)
    }
    if links.next >= 0 {
      setAgeLink(links.next, kind, previous: links.previous, next: ageLink(links.next, kind).next)
    }
    setAgeLink(slot, kind, previous: -2, next: -2)
    if ageCount(kind, age) > 0 { addAgeCount(kind, age, -1) }
  }

  /// Exact free-byte key of an occupied victim shard. Every shard has the
  /// same byte capacity, so maximum free bytes is exactly minimum occupancy.
  private func victimKey(_ shard: Int) -> Int {
    shardBytes - shardPayload(shard).usedBytes
  }

  private mutating func setVictimHeapPosition(_ shard: Int, _ position: Int) {
    if let shardStorage {
      shardStorage[shard].victimHeapPosition = position
    } else {
      singleShard.victimHeapPosition = position
    }
  }

  private mutating func swapVictimHeapPositions(
    _ positions: RecordTable<Int>, _ first: Int, _ second: Int
  ) {
    let firstShard = positions[first]
    let secondShard = positions[second]
    positions[first] = secondShard
    positions[second] = firstShard
    setVictimHeapPosition(firstShard, second)
    setVictimHeapPosition(secondShard, first)
  }

  /// Repair one occupied shard after its byte occupancy changes. Both bubble
  /// directions are logarithmic in the number of occupied shards; empty
  /// shards are outside this heap entirely.
  private mutating func repairVictimHeap(_ shard: Int) {
    guard let positions = victimPositions else { return }
    var position = shardPayload(shard).victimHeapPosition
    guard position >= 0, position < victimHeapCount else { return }
    while position > 0 {
      let parent = (position - 1) / 2
      let childShard = positions[position]
      let parentShard = positions[parent]
      guard victimKey(childShard) > victimKey(parentShard) else { break }
      swapVictimHeapPositions(positions, position, parent)
      position = parent
    }
    while true {
      let left = position * 2 + 1
      let right = left + 1
      guard left < victimHeapCount else { break }
      var largest = position
      if victimKey(positions[left]) > victimKey(positions[largest]) { largest = left }
      if right < victimHeapCount,
        victimKey(positions[right]) > victimKey(positions[largest])
      {
        largest = right
      }
      guard largest != position else { break }
      swapVictimHeapPositions(positions, position, largest)
      position = largest
    }
  }

  private mutating func insertVictimHeap(_ shard: Int) {
    guard let positions = victimPositions,
      shardPayload(shard).victimHeapPosition < 0, victimHeapCount < shardCount
    else { return }
    let position = victimHeapCount
    positions[position] = shard
    victimHeapCount += 1
    setVictimHeapPosition(shard, position)
    repairVictimHeap(shard)
  }

  private mutating func removeVictimHeap(_ shard: Int) {
    guard let positions = victimPositions else { return }
    let position = shardPayload(shard).victimHeapPosition
    guard position >= 0, position < victimHeapCount else { return }
    let last = victimHeapCount - 1
    let lastShard = positions[last]
    victimHeapCount = last
    setVictimHeapPosition(shard, -1)
    guard position != last else { return }
    positions[position] = lastShard
    setVictimHeapPosition(lastShard, position)
    repairVictimHeap(lastShard)
  }

  private func evacuationTargetFreeBytes(_ shard: Int) -> Int {
    shardBytes - shardPayload(shard).usedBytes
  }

  private func evacuationTargetEligible(_ shard: Int) -> Bool {
    // Empty shards are the reclaimed storage evacuation exists to produce.
    // Moving victim bytes back into one leaves the same number of empty
    // shards afterwards, so only already-occupied shards are targets.
    let occupancy = shardPayload(shard).occupancyCount
    return shard != targetSuppressedShard && occupancy != 0 && occupancy < slotsPerShard
  }

  private mutating func setEvacuationTargetPrevious(_ shard: Int, _ value: Int) {
    if let shardStorage {
      shardStorage[shard].targetPrevious = value
    } else {
      singleShard.targetPrevious = value
    }
  }

  private mutating func setEvacuationTargetNext(_ shard: Int, _ value: Int) {
    if let shardStorage {
      shardStorage[shard].targetNext = value
    } else {
      singleShard.targetNext = value
    }
  }

  /// Insert one eligible shard into the exact free-byte bucket index. Every
  /// bucket chain holds only one free-byte key, so order inside the chain is
  /// insignificant and insertion is constant time.
  private mutating func linkEvacuationTarget(_ shard: Int) {
    guard let heads = targetHeads, evacuationTargetEligible(shard),
      shardPayload(shard).targetPrevious == -2
    else { return }
    let bucket = evacuationTargetFreeBytes(shard)
    guard bucket >= 0, bucket < heads.count else { return }
    let old = heads[bucket]
    setEvacuationTargetPrevious(shard, -1)
    setEvacuationTargetNext(shard, old)
    if old >= 0 { setEvacuationTargetPrevious(old, shard) }
    heads[bucket] = shard
    targetFreeWords[bucket / 64] |= UInt64(1) << (bucket & 63)
  }

  /// Remove one shard from its exact free-byte bucket. `bucket` is the key it
  /// was inserted under; shard byte occupancy may already have advanced to
  /// the new key that caused this removal.
  private mutating func unlinkEvacuationTarget(_ shard: Int, bucket explicitBucket: Int? = nil) {
    guard let heads = targetHeads else { return }
    let shardState = shardPayload(shard)
    guard shardState.targetPrevious != -2 else { return }
    let bucket = explicitBucket ?? evacuationTargetFreeBytes(shard)
    guard bucket >= 0, bucket < heads.count else { return }
    let previous = shardState.targetPrevious
    let next = shardState.targetNext
    if previous >= 0 {
      setEvacuationTargetNext(previous, next)
    } else {
      heads[bucket] = next
    }
    if next >= 0 { setEvacuationTargetPrevious(next, previous) }
    if heads[bucket] < 0 {
      targetFreeWords[bucket / 64] &= ~(UInt64(1) << (bucket & 63))
    }
    setEvacuationTargetPrevious(shard, -2)
    setEvacuationTargetNext(shard, -2)
  }

  /// Withhold the shard being evacuated from target membership. The pass
  /// itself moves bytes out of that shard, so without suppression every move
  /// would reinsert the victim as its own best target whenever it became
  /// fullest; suppressing it also keeps victim exclusion constant-time when
  /// many shards share one free-byte key.
  private mutating func suppressEvacuationTarget(_ shard: Int) {
    guard targetHeads != nil else { return }
    targetSuppressedShard = shard
    unlinkEvacuationTarget(shard)
  }

  private mutating func restoreEvacuationTarget(_ shard: Int) {
    guard targetHeads != nil else { return }
    targetSuppressedShard = -1
    if evacuationTargetEligible(shard), shardPayload(shard).targetPrevious == -2 {
      linkEvacuationTarget(shard)
    }
  }

  /// First exact free-byte bucket at or above `needed`. The bitset scan is
  /// bounded by the architecture's fixed 16 KiB base-page domain, never by
  /// the number of shards in the pool.
  private func indexedEvacuationTarget(needed: Int) -> Int? {
    guard let heads = targetHeads, needed >= 0, needed <= shardBytes else { return nil }
    let firstWord = needed / 64
    var word = firstWord
    while word < targetFreeWords.count {
      let wordBase = word * 64
      guard wordBase <= shardBytes else { break }
      var bits = targetFreeWords[word]
      if word == firstWord { bits &= UInt64.max << (needed & 63) }
      if bits != 0 {
        let bucket = wordBase + bits.trailingZeroBitCount
        guard bucket <= shardBytes else { return nil }
        let shard = heads[bucket]
        return shard >= 0 ? shard : nil
      }
      word += 1
    }
    return nil
  }

  /// Compatibility best-fit scan for pools built without target-index
  /// storage. Production pools carry the exact bucket index above; this scan
  /// remains bounded by fixed shard geometry rather than compressed-block
  /// history.
  private mutating func scannedEvacuationTarget(victim: Int, needed: Int) -> Int? {
    var target = -1
    var targetFree = Int.max
    for shard in 0..<shardCount {
      lastEvacuationTargetShardVisits += 1
      let occupancy = shardPayload(shard).occupancyCount
      let free = evacuationTargetFreeBytes(shard)
      if shard != victim, occupancy != 0, occupancy < slotsPerShard, free >= needed,
        free < targetFree
      {
        target = shard
        targetFree = free
      }
    }
    return target < 0 ? nil : target
  }

  private mutating func evacuationTarget(victim: Int, blockBytes: UInt64) -> Int? {
    lastEvacuationTargetShardVisits = 0
    guard blockBytes <= UInt64(Int.max), victim >= 0, victim < shardCount else { return nil }
    let needed = Int(blockBytes)
    guard needed <= shardBytes else { return nil }
    if targetHeads != nil {
      let target = indexedEvacuationTarget(needed: needed)
      if target != nil { lastEvacuationTargetShardVisits = 1 }
      return target
    }
    return scannedEvacuationTarget(victim: victim, needed: needed)
  }

  /// Whether this pool carries exact free-byte target buckets. With them a
  /// best-fit evacuation target is selected in fixed architecture-domain
  /// time rather than by scanning shard geometry.
  public borrowing func hasEvacuationTargetIndex() -> Bool {
    targetHeads != nil
  }

  /// Whether this pool carries the occupied-shard heap needed for constant-time
  /// evacuation-victim selection. Compatibility instances without that storage
  /// use the caller's fixed-geometry scan instead.
  public borrowing func hasEvacuationVictimIndex() -> Bool {
    victimPositions != nil
  }

  /// Lowest-utilization occupied shard eligible for evacuation, in constant
  /// time when victim-heap storage was supplied. Empty shards are not victims:
  /// they are already the free storage evacuation exists to produce. The root
  /// is the maximum-free occupied shard, and equal shard capacities make that
  /// the minimum byte utilization; if it is above one half, no other occupied
  /// shard can be eligible. Nil also means this compatibility instance was
  /// built without victim-heap storage, in which case the caller may use its
  /// compatibility scan.
  public borrowing func evacuationVictim() -> Int? {
    guard victimHeapCount != 0, let positions = victimPositions else { return nil }
    let shard = positions[0]
    let used = shardPayload(shard).usedBytes
    guard shardPayload(shard).occupancyCount != 0, used <= shardBytes / 2 else { return nil }
    return shard
  }

  private func occupancyLinked(_ slot: Int) -> Bool {
    slots[slot].occupancyPrevious != -2
  }

  /// Insert one live slot in the occupant list of the shard whose bytes hold
  /// it. Slot ownership and byte occupancy are separate on purpose: stable
  /// compressed-page identities never move across owner slots, while their
  /// immutable bytes may compact into another shard.
  private mutating func linkOccupancy(_ slot: Int, shardIndex: Int) {
    guard !occupancyLinked(slot) else { return }
    var shard = shardPayload(shardIndex)
    let oldHead = shard.occupancyHead
    slots[slot].occupancyPrevious = -1
    slots[slot].occupancyNext = oldHead
    if oldHead >= 0 { slots[oldHead].occupancyPrevious = slot }
    shard.occupancyHead = slot
    shard.occupancyCount += 1
    let becameOccupied = shard.occupancyCount == 1
    writeShard(shardIndex, shard)
    if becameOccupied { insertVictimHeap(shardIndex) }
  }

  private mutating func unlinkOccupancy(_ slot: Int, shardIndex: Int) {
    guard occupancyLinked(slot) else { return }
    var shard = shardPayload(shardIndex)
    let previous = slots[slot].occupancyPrevious
    let next = slots[slot].occupancyNext
    if previous >= 0 {
      slots[previous].occupancyNext = next
    } else {
      shard.occupancyHead = next
    }
    if next >= 0 { slots[next].occupancyPrevious = previous }
    slots[slot].occupancyPrevious = -2
    slots[slot].occupancyNext = -2
    shard.occupancyCount -= 1
    let becameEmpty = shard.occupancyCount == 0
    writeShard(shardIndex, shard)
    if becameEmpty { removeVictimHeap(shardIndex) }
  }

  private mutating func linkLiveSlot(_ slot: Int, codec: CompressedCodec) {
    linkAge(slot, .all)
    if codec == .lz4Reclaim { linkAge(slot, .lz4) }
  }

  private mutating func unlinkLiveSlot(_ slot: Int, codec: CompressedCodec) {
    unlinkAge(slot, .all)
    if codec == .lz4Reclaim { unlinkAge(slot, .lz4) }
  }

  /// Change the age in every index that contains the slot. Reinserting at the
  /// head is sufficient because ordering inside one equal-age bucket carries
  /// no semantic meaning; coldness order is bucket order.
  private mutating func setAccessAge(_ slot: Int, _ age: UInt8) {
    guard slots.indices.contains(slot), slots[slot].serial != 0,
      slots[slot].accessAge != age
    else { return }
    let all = ageLinked(slot, .all)
    let lz4 = ageLinked(slot, .lz4)
    if all { unlinkAge(slot, .all) }
    if lz4 { unlinkAge(slot, .lz4) }
    slots[slot].accessAge = age
    if all { linkAge(slot, .all) }
    if lz4 { linkAge(slot, .lz4) }
  }

  private mutating func finishStore(
    _ result: BlockSize, tagged: Bool, codec: CompressedCodec, shardIndex: Int
  ) -> CompressedPage? {
    guard result.ok else { return nil }
    var shard = shardPayload(shardIndex)
    guard shard.freeSlotHead >= 0, shard.freeSlots > 0 else { return nil }
    let slot = shard.freeSlotHead
    shard.freeSlotHead = slots[slot].freeNext
    shard.freeSlots -= 1
    shard.usedBytes += Int(result.count)
    serial += 1
    slots[slot].freeNext = -2
    slots[slot].serial = serial
    slots[slot].offset = shard.storageBase + shard.usedBytes - Int(result.count)
    slots[slot].size = Int(result.count)
    slots[slot].tagged = tagged
    slots[slot].codec = codec
    slots[slot].references = 1
    slots[slot].accessAge = 255
    slots[slot].storageShard = shardIndex
    writeShard(shardIndex, shard)
    repairShardHeap(shardIndex)
    repairVictimHeap(shardIndex)
    linkOccupancy(slot, shardIndex: shardIndex)
    linkLiveSlot(slot, codec: codec)
    usedBytes += Int(result.count)
    liveBlockCount += 1
    return CompressedPage(segment: id, serial: serial, slot: slot, storedBytes: result.count)
  }

  /// The source is frozen under its object lock. Do not recycle its frame
  /// before installing the returned reference and draining all translations.
  /// This is the reclaim-path LZ4 form.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func store<S: ByteSource, H: MatchTable>(
    _ frame: S, tagged: Bool, table: inout H
  ) -> CompressedPage? {
    guard frame.byteCount() == frameBytes(UInt64(shardBytes), tagged: tagged),
      serial != .max, let shardIndex = bestShard()
    else { return nil }
    let shard = shardPayload(shardIndex)
    // Do not publish a block that costs as much as its resident data page.
    let capacity = min(shardBytes - shard.usedBytes, shardBytes - 1)
    let tailBase = unsafe storage.baseAddress! + shard.storageBase + shard.usedBytes
    var tail = unsafe SegmentBytes(bytes: .init(start: tailBase, count: capacity))
    let result = compressPage(frame, output: &tail, table: &table)
    return finishStore(
      result, tagged: tagged, codec: compressionCodec(.reclaimPath), shardIndex: shardIndex)
  }

  /// Background-compaction zstd level 1 form. It is selected only when the
  /// resulting frame fits below one resident page; otherwise the caller keeps
  /// the older LZ4 block.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func storeZstd<S: ByteSource, H: MatchTable>(
    _ frame: S, tagged: Bool, table: inout H, workspace: inout ZstdWorkspace
  ) -> CompressedPage? {
    guard frame.byteCount() == frameBytes(UInt64(shardBytes), tagged: tagged),
      serial != .max, let shardIndex = bestShard()
    else { return nil }
    let shard = shardPayload(shardIndex)
    let capacity = min(shardBytes - shard.usedBytes, shardBytes - 1)
    let tailBase = unsafe storage.baseAddress! + shard.storageBase + shard.usedBytes
    var tail = unsafe SegmentBytes(bytes: .init(start: tailBase, count: capacity))
    let result = zstdLevel1Compress(
      frame, output: &tail, table: &table, workspace: &workspace)
    return finishStore(
      result, tagged: tagged, codec: compressionCodec(.backgroundCompactor),
      shardIndex: shardIndex)
  }

  public func codec(_ ref: CompressedPage) -> CompressedCodec? {
    slot(ref)?.codec
  }

  public func references(_ ref: CompressedPage) -> UInt32? {
    guard let s = slot(ref), s.references != 0 else { return nil }
    return s.references
  }

  /// Copy the immutable compressed frame bytes out of the segment, for swap
  /// write-out. The block stays owned by its referencers; compaction may move
  /// the bytes later, so callers copy them before dropping the object lock.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public func copyStoredBytes(_ ref: CompressedPage, into output: UnsafeMutableBufferPointer<UInt8>)
    -> Bool {
    guard let s = slot(ref), s.references != 0, output.count == s.size else { return false }
    for i in 0..<s.size { unsafe output[i] = storage[s.offset + i] }
    return true
  }

  /// Background recompression of one live reclaim-path block. The old block
  /// remains the only published copy until the zstd block is complete; any
  /// failure leaves it intact and cold. Scratch is the full logical frame plus
  /// tags. Recompression is pool maintenance, not use of the page: the zstd
  /// replacement inherits the source block's access age so a long-unused page
  /// remains eligible for swap selection without another aging epoch.
  public mutating func recompressZstd<D: ByteBuffer, H: MatchTable>(
    _ ref: CompressedPage, scratch: inout D, table: inout H, workspace: inout ZstdWorkspace
  ) -> CompressedPage? {
    guard let old = slot(ref), old.codec == .lz4Reclaim,
      scratch.byteCount() == frameBytes(UInt64(shardBytes), tagged: old.tagged)
    else { return nil }
    let age = old.accessAge
    guard restore(ref, into: &scratch, tagged: old.tagged, recordsAccess: false),
      let replacement = storeZstd(
        scratch, tagged: old.tagged, table: &table, workspace: &workspace)
    else { return nil }
    if discard(ref) {
      setAccessAge(replacement.slot, age)
      return replacement
    }
    _ = discard(replacement)
    return nil
  }

  private func slot(_ ref: CompressedPage) -> CompressedSlot? {
    guard ref.segment == id, slots.indices.contains(ref.slot),
      slots[ref.slot].serial == ref.serial else { return nil }
    return slots[ref.slot]
  }

  /// Restore into an unpublished exclusive frame (plus packed allocation tags
  /// for tagged pages). Keep the old reference on any failure, including a
  /// failed PTE installation after this method returns.
  public mutating func restore<D: ByteBuffer>(_ ref: CompressedPage, into frame: inout D, tagged: Bool) -> Bool {
    restore(ref, into: &frame, tagged: tagged, recordsAccess: true)
  }

  /// Compressed-block restore implementation. Fault-driven decompression
  /// records use; pool maintenance passes `recordsAccess: false` because
  /// copying bytes between compressed representations must not change the
  /// page's long-unused evidence.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private mutating func restore<D: ByteBuffer>(
    _ ref: CompressedPage, into frame: inout D, tagged: Bool, recordsAccess: Bool
  ) -> Bool {
    guard let s = slot(ref), s.tagged == tagged else { return false }
    let logical = frameBytes(UInt64(shardBytes), tagged: tagged)
    guard frame.byteCount() == logical else { return false }
    let source = unsafe SegmentBytes(bytes: .init(start: storage.baseAddress! + s.offset, count: s.size))
    let restored: Bool
    if s.codec == .lz4Reclaim {
      restored = decompressPage(source, stored: UInt64(s.size), output: &frame, logical: logical)
    } else {
      restored = zstdDecompress(source, stored: UInt64(s.size), output: &frame, logical: logical)
    }
    // A successful fault restore is use of the data: the block turns hot for
    // the background compactor even when other referencers keep it compressed.
    if restored && recordsAccess { setAccessAge(ref.slot, 255) }
    return restored
  }

  /// §13.6 long-unused tracking for the background compactor: the same
  /// saturating-halving aging as resident frames. The aging scan runs on the
  /// reclamation epoch; swap write-out is not use and never refreshes age.
  /// Age lists make each visit a live compressed block rather than a scan of
  /// free slot metadata.
  public mutating func ageCompressedBlocks() {
    for age in 0..<256 {
      var slot = allAgeHeads[age]
      while slot >= 0 {
        let next = slots[slot].allAgeNext
        setAccessAge(slot, slots[slot].accessAge >> 1)
        slot = next
      }
    }
  }

  private func compressedPage(_ slot: Int) -> CompressedPage {
    CompressedPage(
      segment: id, serial: slots[slot].serial, slot: slot,
      storedBytes: UInt64(slots[slot].size))
  }

  private func candidateInList(
    _ slot: Int, kind: CompressedAgeClass, coldThreshold: UInt8, probes: inout Int
  ) -> CompressedPage? {
    var current = slot
    while current >= 0 {
      probes += 1
      let links = ageLink(current, kind)
      if slots[current].serial != 0 && slots[current].accessAge <= coldThreshold {
        if kind == .all
          || (kind == .lz4 && slots[current].codec == .lz4Reclaim && slots[current].references != 0) {
          return compressedPage(current)
        }
      }
      current = links.next
    }
    return nil
  }

  private func firstCandidate(
    kind: CompressedAgeClass, coldThreshold: UInt8, probes: inout Int
  ) -> CompressedPage? {
    var age = 0
    let limit = Int(coldThreshold)
    while age <= limit {
      if let found = candidateInList(
        ageHead(kind, age), kind: kind, coldThreshold: coldThreshold, probes: &probes) {
        return found
      }
      age += 1
    }
    return nil
  }

  private func nextCandidate(
    after previous: CompressedPage, kind: CompressedAgeClass, coldThreshold: UInt8
  ) -> CompressedPage? {
    guard slot(previous) != nil else { return nil }
    let startAge = Int(slots[previous.slot].accessAge)
    let links = ageLink(previous.slot, kind)
    var probes = 0
    if links.next >= 0,
      let found = candidateInList(links.next, kind: kind, coldThreshold: coldThreshold, probes: &probes) {
      return found
    }
    var age = startAge + 1
    let limit = Int(coldThreshold)
    while age <= limit {
      if let found = candidateInList(
        ageHead(kind, age), kind: kind, coldThreshold: coldThreshold, probes: &probes) {
        return found
      }
      age += 1
    }
    return nil
  }

  /// Exact number of live reclaim-path LZ4 blocks at or below a coldness
  /// threshold. The fixed 256-entry age domain makes this availability
  /// snapshot independent of compressed-pool capacity and history.
  public borrowing func recompressCandidateCount(coldThreshold: UInt8) -> Int {
    var total = 0
    for age in 0...Int(coldThreshold) { total += lz4AgeCounts[age] }
    return total
  }

  /// Coldest reclaim-path block eligible for zstd recompression. zstd blocks
  /// already carry the background codec and never recompress again.
  public borrowing func recompressCandidate(coldThreshold: UInt8) -> CompressedPage? {
    var probes = 0
    return firstCandidate(kind: .lz4, coldThreshold: coldThreshold, probes: &probes)
  }

  /// Number of compressed-list nodes the first-candidate search examines.
  /// Diagnostic only; it reruns the same index walk and is used as scale
  /// evidence rather than being part of reclaim-path operation state.
  public borrowing func recompressCandidateSelectionProbes(coldThreshold: UInt8) -> Int {
    var probes = 0
    _ = firstCandidate(kind: .lz4, coldThreshold: coldThreshold, probes: &probes)
    return probes
  }

  /// Next reclaim-path recompression candidate after one the caller tried and
  /// rejected. The cursor is valid for the serialized candidate scan: failed
  /// candidates remain live and no other actor mutates the pool meanwhile.
  public borrowing func recompressCandidate(
    coldThreshold: UInt8, after previous: CompressedPage
  ) -> CompressedPage? {
    nextCandidate(after: previous, kind: .lz4, coldThreshold: coldThreshold)
  }

  /// Compatibility form for the original fixed 64-slot interface. Multi-shard
  /// callers use the cursor form so retry cost remains proportional to the
  /// candidates actually examined rather than to a bitset-sized slot array.
  public borrowing func recompressCandidate(
    coldThreshold: UInt8, excluding visited: UInt64
  ) -> CompressedPage? {
    var candidate = recompressCandidate(coldThreshold: coldThreshold)
    while let found = candidate {
      if found.slot < 64, visited & (UInt64(1) << UInt64(found.slot)) != 0 {
        candidate = recompressCandidate(coldThreshold: coldThreshold, after: found)
      } else {
        return found
      }
    }
    return nil
  }

  /// Exact number of live compressed blocks at or below a coldness
  /// threshold, counting a shared immutable block once no matter how many
  /// object entries reference it. This is the swap rung's constant-time
  /// availability evidence; both codecs are swap eligible.
  public borrowing func swapCandidateCount(coldThreshold: UInt8) -> Int {
    var total = 0
    for age in 0...Int(coldThreshold) { total += allAgeCounts[age] }
    return total
  }

  /// Coldest compressed block eligible for encrypted swap. Shared immutable
  /// blocks are eligible because object memory retargets every owner exactly.
  public borrowing func swapCandidate(coldThreshold: UInt8) -> CompressedPage? {
    var probes = 0
    return firstCandidate(kind: .all, coldThreshold: coldThreshold, probes: &probes)
  }

  /// Number of compressed-list nodes the first-candidate search examines.
  /// Diagnostic only; it reruns the same index walk and is used as scale
  /// evidence rather than being part of reclaim-path operation state.
  public borrowing func swapCandidateSelectionProbes(coldThreshold: UInt8) -> Int {
    var probes = 0
    _ = firstCandidate(kind: .all, coldThreshold: coldThreshold, probes: &probes)
    return probes
  }

  /// Next cold compressed-block swap candidate after one the caller tried and
  /// rejected. Clone-shared blocks are legitimate swap publications: object
  /// memory retargets every owner through its exact reverse index, so this
  /// scan uses the all-block age index.
  public borrowing func swapCandidate(
    coldThreshold: UInt8, after previous: CompressedPage
  ) -> CompressedPage? {
    nextCandidate(after: previous, kind: .all, coldThreshold: coldThreshold)
  }

  /// Compatibility form for the original fixed 64-slot interface.
  public borrowing func swapCandidate(
    coldThreshold: UInt8, excluding visited: UInt64
  ) -> CompressedPage? {
    var candidate = swapCandidate(coldThreshold: coldThreshold)
    while let found = candidate {
      if found.slot < 64, visited & (UInt64(1) << UInt64(found.slot)) != 0 {
        candidate = swapCandidate(coldThreshold: coldThreshold, after: found)
      } else {
        return found
      }
    }
    return nil
  }

  /// Access age of one live block, for object-space candidate scans that
  /// order compressed blocks by coldness.
  public borrowing func accessAge(_ ref: CompressedPage) -> UInt8? {
    slot(ref)?.accessAge
  }

  /// Whether one block is a cold reclaim-path block eligible for zstd
  /// recompression. zstd blocks already carry the background codec.
  public borrowing func isZstdRecompressCandidate(
    _ ref: CompressedPage, coldThreshold: UInt8
  ) -> Bool {
    guard let s = slot(ref), s.references != 0 else { return false }
    return s.codec == .lz4Reclaim && s.accessAge <= coldThreshold
  }

  /// Used and free byte accounting of one shard. The compactor uses these
  /// exact values rather than deriving fragmentation from slot ownership:
  /// after a cross-shard move a block's stable slot and its byte home are
  /// intentionally different shards.
  public borrowing func shardUsedBytes(_ shardIndex: Int) -> Int? {
    guard shardIndex >= 0, shardIndex < shardCount else { return nil }
    return shardPayload(shardIndex).usedBytes
  }

  public borrowing func shardFreeBytes(_ shardIndex: Int) -> Int? {
    guard shardIndex >= 0, shardIndex < shardCount else { return nil }
    return shardBytes - shardPayload(shardIndex).usedBytes
  }

  public borrowing func shardOccupancyCount(_ shardIndex: Int) -> Int? {
    guard shardIndex >= 0, shardIndex < shardCount else { return nil }
    return shardPayload(shardIndex).occupancyCount
  }

  /// First live block whose bytes occupy `shardIndex`. The order is an
  /// intrusive occupancy order, not coldness order; it exists so a compactor
  /// can empty one victim shard in bounded pieces.
  public borrowing func firstOccupant(ofShard shardIndex: Int) -> CompressedPage? {
    guard shardIndex >= 0, shardIndex < shardCount else { return nil }
    let slot = shardPayload(shardIndex).occupancyHead
    guard slot >= 0, slots[slot].serial != 0 else { return nil }
    return compressedPage(slot)
  }

  /// Next occupant in the same byte shard. The caller holds the pool lock for
  /// one victim scan; moving the returned block itself invalidates only that
  /// cursor, not the rest of the list.
  public borrowing func nextOccupant(after ref: CompressedPage) -> CompressedPage? {
    guard slot(ref) != nil else { return nil }
    let next = slots[ref.slot].occupancyNext
    guard next >= 0, slots[next].serial != 0 else { return nil }
    return compressedPage(next)
  }

  /// Shard whose bytes currently hold one live compressed block.
  public borrowing func storageShard(of ref: CompressedPage) -> Int? {
    guard let s = slot(ref), s.references != 0 else { return nil }
    return s.storageShard
  }

  /// Execute one bounded victim-emptying pass. Every candidate comes from
  /// the victim byte shard's intrusive occupant list; each attempted block
  /// receives the fullest other shard whose exact free-byte count still fits
  /// it. With target-index storage supplied, that target choice inspects a
  /// fixed architecture-sized free-byte bitset and one bucket head rather
  /// than scanning shard geometry. The pass's fixed inline cursor records at
  /// most 32 attempts, so failed blocks are never retried inside the pass and
  /// no allocation occurs while the pool lock is held.
  public mutating func evacuateShard(victim: Int, blocks: UInt32)
    -> CompressedShardEvacuationReport
  {
    var report = CompressedShardEvacuationReport()
    guard victim >= 0, victim < shardCount else {
      report.exhaustedVictim = true
      return report
    }
    suppressEvacuationTarget(victim)
    defer { restoreEvacuationTarget(victim) }

    var attemptedRefs = InlineArray<32, CompressedPage?>(repeating: nil)
    let limit = min(blocks, UInt32(32))
    while report.attempted < limit {
      var scan = firstOccupant(ofShard: victim)
      var candidate: CompressedPage? = nil
      while let occupant = scan {
        var attempted = false
        for index in 0..<Int(report.attempted) where attemptedRefs[index] == occupant {
          attempted = true
          break
        }
        if !attempted {
          candidate = occupant
          break
        }
        scan = nextOccupant(after: occupant)
      }
      guard let occupant = candidate else {
        report.exhaustedVictim = true
        break
      }

      attemptedRefs[Int(report.attempted)] = occupant
      report.attempted += 1
      guard let target = evacuationTarget(victim: victim, blockBytes: occupant.storedBytes)
      else {
        report.failed += 1
        report.targetExhausted = true
        continue
      }
      if moveCompressedBlock(occupant, toShard: target) {
        report.moved += 1
        report.bytesMoved += occupant.storedBytes
      } else {
        report.failed += 1
      }
    }
    return report
  }

  /// Move one immutable compressed block into another shard's packed free
  /// tail. The compressed-page identity does not change: serial and slot are
  /// the identity and object-memory owners need no reverse-index migration.
  /// Only the bytes move. A move is refused rather than partially performed
  /// when the destination lacks byte room or when accepting it would make the
  /// destination occupant list exceed one shard's fixed slot cardinality.
  // Invariant: the storage passed in is the caller's, valid for its count for
  // the duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's shard geometry, so no access leaves them.
  public mutating func moveCompressedBlock(_ ref: CompressedPage, toShard targetIndex: Int) -> Bool {
    guard let s = slot(ref), s.references != 0,
      targetIndex >= 0, targetIndex < shardCount,
      s.storageShard >= 0, s.storageShard < shardCount,
      targetIndex != s.storageShard
    else { return false }
    let sourceIndex = s.storageShard
    var target = shardPayload(targetIndex)
    guard s.size <= shardBytes - target.usedBytes,
      target.occupancyCount < slotsPerShard
    else { return false }

    let targetOffset = target.storageBase + target.usedBytes
    // Copy before removing the source bytes. Distinct shards occupy disjoint
    // base-page storage ranges, so this byte loop cannot overlap itself.
    for i in 0..<s.size {
      unsafe storage[targetOffset + i] = storage[s.offset + i]
    }

    unlinkOccupancy(ref.slot, shardIndex: sourceIndex)
    removeStoredBytes(shardIndex: sourceIndex, offset: s.offset, size: s.size)

    target = shardPayload(targetIndex)
    slots[ref.slot].offset = targetOffset
    slots[ref.slot].storageShard = targetIndex
    target.usedBytes += s.size
    writeShard(targetIndex, target)
    repairShardHeap(targetIndex)
    repairVictimHeap(targetIndex)
    linkOccupancy(ref.slot, shardIndex: targetIndex)
    return true
  }

  /// Compressed blocks are immutable, so object clones may share one block.
  /// Retention is explicit and bounded; the final discard reclaims storage.
  public mutating func retain(_ ref: CompressedPage) -> Bool {
    guard let s = slot(ref), s.references != 0, s.references != .max else { return false }
    slots[ref.slot].references += 1
    return true
  }

  /// Remove packed bytes from one storage shard and shift every surviving
  /// occupant above the removed range down. The scan walks that shard's
  /// occupant list, capped at one shard's fixed slot cardinality, never the
  /// pool's whole slot history.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  private mutating func removeStoredBytes(shardIndex: Int, offset: Int, size: Int) {
    var shard = shardPayload(shardIndex)
    let shardEnd = shard.storageBase + shard.usedBytes
    for src in (offset + size)..<shardEnd { unsafe storage[src - size] = storage[src] }
    let end = shardEnd - size
    for i in end..<shardEnd { unsafe storage[i] = 0 }
    var occupant = shard.occupancyHead
    while occupant >= 0 {
      let next = slots[occupant].occupancyNext
      if slots[occupant].serial != 0 && slots[occupant].storageShard == shardIndex
        && slots[occupant].offset > offset
      {
        slots[occupant].offset -= size
      }
      occupant = next
    }
    shard.usedBytes -= size
    writeShard(shardIndex, shard)
    repairShardHeap(shardIndex)
    repairVictimHeap(shardIndex)
  }

  /// Drop one reference. Only the final drop removes the immutable bytes from
  /// the shard currently holding them; surviving references name stable slots,
  /// never offsets, so compaction may already have moved those bytes across
  /// shards without retargeting object-memory owners.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public mutating func discard(_ ref: CompressedPage) -> Bool {
    guard let s = slot(ref), s.references != 0,
      s.storageShard >= 0, s.storageShard < shardCount
    else { return false }
    slots[ref.slot].references -= 1
    guard slots[ref.slot].references == 0 else { return true }

    unlinkLiveSlot(ref.slot, codec: s.codec)
    unlinkOccupancy(ref.slot, shardIndex: s.storageShard)
    removeStoredBytes(shardIndex: s.storageShard, offset: s.offset, size: s.size)

    let ownerShardIndex = shardIndexForSlot(ref.slot)
    var ownerShard = shardPayload(ownerShardIndex)
    slots[ref.slot].serial = 0
    slots[ref.slot].offset = 0
    slots[ref.slot].size = 0
    slots[ref.slot].tagged = false
    slots[ref.slot].accessAge = 0
    slots[ref.slot].storageShard = -1
    slots[ref.slot].freeNext = ownerShard.freeSlotHead
    ownerShard.freeSlotHead = ref.slot
    ownerShard.freeSlots += 1
    writeShard(ownerShardIndex, ownerShard)
    repairShardHeap(ownerShardIndex)
    usedBytes -= s.size
    liveBlockCount -= 1
    return true
  }
}
