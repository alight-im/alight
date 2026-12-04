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
  /// -2 means detached; -1 is the end of a caller-visible intrusive chain.
  fileprivate var freeNext = -2
  fileprivate var allAgePrevious = -2, allAgeNext = -2
  fileprivate var lz4AgePrevious = -2, lz4AgeNext = -2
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
  public init() {}
}

/// A kernel-private backing reference, not a user handle. Never reuse a
/// segment identity, even when reinitializing the same physical frame.
/// Equality is the deduplication key for footprint accounting: clone-shared
/// blocks count once per process no matter how many entries reference them.
public struct CompressedPage: Equatable {
  /// Segment, serial and slot are module-internal index key material. They
  /// are deliberately not public handle interface: callers treat the value as
  /// opaque while owner lookup hashes the exact identity inside TarwinMM.
  let segment, serial: UInt64
  let slot: Int
  public let storedBytes: UInt64
}

@safe
private struct SegmentBytes: ByteBuffer {
  let bytes: UnsafeMutableBufferPointer<UInt8>
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  func byteCount() -> UInt64 { unsafe UInt64(bytes.count) }
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  func byteAt(_ offset: UInt64) -> UInt8 { unsafe bytes[Int(offset)] }
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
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
  private let shardCount: Int
  private let shardBytes: Int
  private let slotsPerShard: Int
  private var singleShard = CompressedSegmentShard()
  public private(set) var usedBytes = 0
  /// Key comparisons performed while repairing the shard free-space heap in
  /// the most recent store or final discard. This is diagnostic scale
  /// evidence; the reclaim path does not use it for ownership decisions.
  public private(set) var lastShardHeapKeyComparisons = 0
  private var serial: UInt64 = 0
  private var allAgeHeads = InlineArray<256, Int>(repeating: -1)
  private var lz4AgeHeads = InlineArray<256, Int>(repeating: -1)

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
    shardCount = 1
    shardBytes = storage.count
    slotsPerShard = slots.count
    for i in slots.indices { unsafe slots[i] = CompressedSlot() }
    configureShard(0, storageBase: 0, slotBase: 0, slotCount: slots.count)
  }

  /// Multi-shard form. `storage` is a contiguous array of equal-sized wired
  /// base pages, `slots` supplies exactly 64 slots for each shard, `shards`
  /// supplies one metadata record per shard, and `shardPositions` supplies the
  /// same number of heap positions. All storage is caller-pinned and fixed for
  /// the life of the pool; initialization is the only linear-time operation.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(identity: UInt64, storage: UnsafeMutableBufferPointer<UInt8>,
    slots: UnsafeMutableBufferPointer<CompressedSlot>,
    shards: UnsafeMutableBufferPointer<CompressedSegmentShard>,
    shardPositions: UnsafeMutableBufferPointer<Int>) {
    guard identity != 0, shards.count > 0, shardPositions.count == shards.count,
      storage.count % shards.count == 0
    else { return nil }
    let bytesPerShard = storage.count / shards.count
    guard bytesPerShard == 4096 || bytesPerShard == 16384,
      slots.count == shards.count * 64
    else { return nil }
    id = identity
    unsafe self.storage = storage
    self.slots = unsafe RecordTable(slots)
    shardStorage = unsafe RecordTable(shards)
    self.shardPositions = unsafe RecordTable(shardPositions)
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
    if let shardStorage {
      shardStorage[index] = value
    } else {
      singleShard = value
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

  private mutating func setAgeHead(_ kind: CompressedAgeClass, _ age: Int, _ value: Int) {
    switch kind {
    case .all: allAgeHeads[age] = value
    case .lz4: lz4AgeHeads[age] = value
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
    writeShard(shardIndex, shard)
    repairShardHeap(shardIndex)
    linkLiveSlot(slot, codec: codec)
    usedBytes += Int(result.count)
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

  /// Compressed blocks are immutable, so object clones may share one block.
  /// Retention is explicit and bounded; the final discard reclaims storage.
  public mutating func retain(_ ref: CompressedPage) -> Bool {
    guard let s = slot(ref), s.references != 0, s.references != .max else { return false }
    slots[ref.slot].references += 1
    return true
  }

  /// Drop one reference. Only the final drop moves the owning shard's tail
  /// down in place; surviving references name slots, not offsets.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public mutating func discard(_ ref: CompressedPage) -> Bool {
    guard let s = slot(ref), s.references != 0 else { return false }
    slots[ref.slot].references -= 1
    guard slots[ref.slot].references == 0 else { return true }

    unlinkLiveSlot(ref.slot, codec: s.codec)
    let shardIndex = shardIndexForSlot(ref.slot)
    var shard = shardPayload(shardIndex)
    let shardEnd = shard.storageBase + shard.usedBytes
    for src in (s.offset + s.size)..<shardEnd { unsafe storage[src - s.size] = storage[src] }
    let end = shardEnd - s.size
    for i in end..<shardEnd { unsafe storage[i] = 0 }
    let firstSlot = shard.slotBase
    let lastSlot = shard.slotBase + shard.slotCount
    for i in firstSlot..<lastSlot where slots[i].serial != 0 && slots[i].offset > s.offset {
      slots[i].offset -= s.size
    }
    slots[ref.slot].serial = 0
    slots[ref.slot].offset = 0
    slots[ref.slot].size = 0
    slots[ref.slot].tagged = false
    slots[ref.slot].accessAge = 0
    slots[ref.slot].freeNext = shard.freeSlotHead
    shard.freeSlotHead = ref.slot
    shard.freeSlots += 1
    shard.usedBytes -= s.size
    writeShard(shardIndex, shard)
    repairShardHeap(shardIndex)
    usedBytes -= s.size
    return true
  }
}
