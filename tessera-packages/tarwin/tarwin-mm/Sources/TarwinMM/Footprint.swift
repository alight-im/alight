/// Insertion result for one exact compressed-block identity in a process
/// footprint pass. Capacity exhaustion is explicit: a footprint that cannot
/// deduplicate every compressed block is not an exact §13.13 footprint.
public enum CompressedFootprintInsertion: UInt8, Equatable, Sendable {
  case added = 0
  case alreadyPresent = 1
  case capacityExhausted = 2
}

/// Fixed caller-owned storage for the temporary compressed-block set used by
/// one serialized process-footprint pass. Payload, hash links, live-pass links
/// and free links all live in the slot; separate caller-owned bucket heads make
/// duplicate lookup proportional to hash collisions rather than to the number
/// of pages or compressed blocks in the process.
public struct CompressedFootprintSlot {
  fileprivate var active = false
  fileprivate var segment: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var compressedSlot = 0
  fileprivate var bucket = 0
  fileprivate var hashPrevious = -1
  fileprivate var hashNext = -1
  fileprivate var liveNext = -1
  fileprivate var freeNext = -1
  public init() {}
}

/// Exact temporary deduplication set for compressed memory in one process
/// footprint. The set is emptied after every pass. Clearing walks only blocks
/// inserted by that pass, never the fixed capacity, so repeated small-footprint
/// queries do not become costlier because the composition provisioned storage
/// for a much larger machine.
public struct CompressedFootprintSet: ~Copyable {
  private let slots: RecordTable<CompressedFootprintSlot>
  private let buckets: RecordTable<Int>
  private var freeHead = -1
  private var liveHead = -1
  private var live = 0

  /// Exact-hash chain nodes inspected by the most recent insertion attempt.
  public private(set) var lastInsertProbes = 0
  /// Live entries removed by the most recent clear. This is pass-size evidence,
  /// not fixed-capacity evidence.
  public private(set) var lastClearVisits = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    slots: UnsafeMutableBufferPointer<CompressedFootprintSlot>,
    buckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard !slots.isEmpty, !buckets.isEmpty else { return nil }
    self.slots = unsafe RecordTable(slots)
    self.buckets = unsafe RecordTable(buckets)
    for index in buckets.indices { unsafe buckets[index] = -1 }
    for index in slots.indices {
      unsafe slots[index] = CompressedFootprintSlot()
      unsafe slots[index].freeNext = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = 0
  }

  public borrowing func liveCount() -> Int { live }

  private static func avalanche(_ input: UInt64) -> UInt64 {
    var value = input
    value ^= value >> 30
    value = value &* 0xbf58_476d_1ce4_e5b9
    value ^= value >> 27
    value = value &* 0x94d0_49bb_1331_11eb
    value ^= value >> 31
    return value
  }

  private func bucket(of reference: CompressedPage) -> Int {
    let slot = UInt64(bitPattern: Int64(reference.slot))
    let key = reference.segment ^ (reference.serial &* 0x9e37_79b9_7f4a_7c15)
      ^ (slot &* 0x1656_67b1_9e37_79f9)
    return Int(Self.avalanche(key) % UInt64(buckets.count))
  }

  private func same(_ slot: Int, _ reference: CompressedPage) -> Bool {
    slots[slot].segment == reference.segment && slots[slot].serial == reference.serial
      && slots[slot].compressedSlot == reference.slot
  }

  /// Insert one compressed-block identity. `.added` means this process pass
  /// must account the reference's stored bytes; `.alreadyPresent` means an
  /// object clone or duplicate virtual mapping has already charged that exact
  /// immutable block once. The block bytes themselves are immutable pool
  /// storage, so equality of segment, serial and slot is exact identity.
  @discardableResult
  public mutating func insert(_ reference: CompressedPage) -> CompressedFootprintInsertion {
    lastInsertProbes = 0
    let bucket = bucket(of: reference)
    var cursor = buckets[bucket]
    while cursor >= 0 {
      lastInsertProbes += 1
      if same(cursor, reference) { return .alreadyPresent }
      cursor = slots[cursor].hashNext
    }
    guard freeHead >= 0 else { return .capacityExhausted }
    let slot = freeHead
    freeHead = slots[slot].freeNext
    slots[slot].freeNext = -1
    slots[slot].active = true
    slots[slot].segment = reference.segment
    slots[slot].serial = reference.serial
    slots[slot].compressedSlot = reference.slot
    slots[slot].bucket = bucket
    slots[slot].hashPrevious = -1
    slots[slot].hashNext = buckets[bucket]
    if buckets[bucket] >= 0 { slots[buckets[bucket]].hashPrevious = slot }
    buckets[bucket] = slot
    slots[slot].liveNext = liveHead
    liveHead = slot
    live += 1
    return .added
  }

  /// Empty the set after a footprint pass. Because the whole set is cleared,
  /// each visited bucket is empty when its member chain is abandoned; walking
  /// only the live insertion list avoids a fixed-capacity reset scan. Slots
  /// return to the intrusive free list in reverse live order.
  public mutating func clear() {
    var visits = 0
    var cursor = liveHead
    while cursor >= 0 {
      visits += 1
      let next = slots[cursor].liveNext
      buckets[slots[cursor].bucket] = -1
      slots[cursor].active = false
      slots[cursor].segment = 0
      slots[cursor].serial = 0
      slots[cursor].compressedSlot = 0
      slots[cursor].bucket = 0
      slots[cursor].hashPrevious = -1
      slots[cursor].hashNext = -1
      slots[cursor].liveNext = -1
      slots[cursor].freeNext = freeHead
      freeHead = cursor
      cursor = next
    }
    liveHead = -1
    live = 0
    lastClearVisits = visits
  }
}

/// §13.13 process memory footprint. `mapped` is address-space occupancy and
/// is diagnostic evidence rather than a footprint component. The chargeable
/// total is resident private memory, distinct compressed blocks at compressed
/// size, GPU memory and kernel memory charged to the process.
public struct ProcessFootprint: Equatable, Sendable {
  public let mappedBytes: UInt64
  public let residentPrivateBytes: UInt64
  public let compressedStoredBytes: UInt64
  public let gpuBytes: UInt64
  public let kernelBytes: UInt64
  public let totalBytes: UInt64

  public init(
    mappedBytes: UInt64, residentPrivateBytes: UInt64, compressedStoredBytes: UInt64,
    gpuBytes: UInt64, kernelBytes: UInt64, totalBytes: UInt64
  ) {
    self.mappedBytes = mappedBytes
    self.residentPrivateBytes = residentPrivateBytes
    self.compressedStoredBytes = compressedStoredBytes
    self.gpuBytes = gpuBytes
    self.kernelBytes = kernelBytes
    self.totalBytes = totalBytes
  }
}
