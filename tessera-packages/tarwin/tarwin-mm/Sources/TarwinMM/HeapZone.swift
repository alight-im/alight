import KCore

/// Out-of-line metadata for a provisioned slab. No links or type information
/// are stored in allocator clients' writable bytes.
public struct HeapSlab {
  fileprivate var start: UInt = 0
  fileprivate var sizeClass: UInt = 0
  fileprivate var typeID: UInt64 = 0
  fileprivate var slots: Int = 0
  fileprivate var ready: UInt64 = 0
  fileprivate var live: UInt64 = 0
  fileprivate var pending: UInt64 = 0
  fileprivate var draining: UInt64 = 0
  fileprivate var cached: UInt64 = 0
  fileprivate var tagged: UInt64 = 0
  fileprivate var tags0: UInt64 = 0
  fileprivate var tags1: UInt64 = 0
  fileprivate var tags2: UInt64 = 0
  fileprivate var tags3: UInt64 = 0
  public init() {}
}

public enum HeapTagPolicy {
  case noHardwareTags
  case synchronousMTE
}

public struct HeapQuarantineBatch {
  fileprivate let owner: UInt
  fileprivate let serial: UInt64
}

/// A serialized, non-sleeping small-object arena. Provision virtual ranges
/// only while bootstrapping/refilling. Never remap an issued range to another
/// zone, even after every object in the zone has been freed.
public struct HeapArena: ~Copyable {
  private let bytes: UnsafeMutableRawBufferPointer
  private let slabs: UnsafeMutableBufferPointer<HeapSlab>
  private var tail: UInt
  private var used = 0
  private var epoch: UInt64 = 0
  private var inFlight = false
  private let policy: HeapTagPolicy
  private let randomTag: (() -> UInt8)?

  /// Both mappings are exclusively owned for the arena lifetime, never shared
  /// with users or other arenas. Storage stays bound to this allocator and its
  /// zone keys for the lifetime of the kernel VA reservation. Metadata must be
  /// initialized, disjoint from storage, and not accessible to object clients.
  /// Select policy from admitted CPU features; never substitute quarantine on MTE.
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer,
    metadata: UnsafeMutableBufferPointer<HeapSlab>, policy: HeapTagPolicy,
    randomTag: (() -> UInt8)? = nil
  ) {
    guard let base = storage.baseAddress,
      let m = metadata.baseAddress, metadata.count > 0, metadata.count <= 4096, storage.count >= 16
    else { return nil }
    if policy == .synchronousMTE && randomTag == nil { return nil }
    let p = UInt(bitPattern: base)
    let q = UInt(bitPattern: m)
    let n = UInt(storage.count)
    let z = UInt(metadata.count * MemoryLayout<HeapSlab>.stride)
    guard n <= UInt.max - p, z <= UInt.max - q, p + n <= q || q + z <= p else { return nil }
    bytes = storage
    slabs = metadata
    tail = p
    self.policy = policy
    self.randomTag = randomTag
  }

  /// The complete TIR typeid is the bucket key: no two distinct keys share a
  /// slab. There is no operation to remove a slab or change its key.
  public mutating func provision(typeID: UInt64, sizeClass: Int, slots: Int) -> Bool {
    guard typeID != 0, (16...65536).contains(sizeClass), isPowerOfTwo(UInt64(sizeClass)),
      (1...64).contains(slots), used < slabs.count
    else { return false }
    let stride = UInt(sizeClass)
    let size = stride * UInt(slots)
    let end = UInt(bitPattern: bytes.baseAddress!) + UInt(bytes.count)
    let skip = (0 &- tail) & (stride - 1)
    guard skip <= end - tail, size <= end - tail - skip else { return false }
    var slab = HeapSlab()
    slab.start = tail + skip
    slab.sizeClass = stride
    slab.typeID = typeID
    slab.slots = slots
    slab.ready = slots == 64 ? .max : (1 << slots) - 1
    slabs[used] = slab
    used += 1
    tail = slab.start + size
    return true
  }

  private func tagWord(_ slot: Int) -> Int { slot / 16 }
  private func tagShift(_ slot: Int) -> Int { (slot % 16) * 4 }

  private func readTag(_ slab: Int, slot: Int) -> UInt8 {
    let shift = tagShift(slot)
    let word: UInt64
    switch tagWord(slot) {
    case 0: word = slabs[slab].tags0
    case 1: word = slabs[slab].tags1
    case 2: word = slabs[slab].tags2
    default: word = slabs[slab].tags3
    }
    return UInt8((word >> shift) & 15)
  }

  private func writeTag(_ slab: Int, slot: Int, tag: UInt8) {
    let shift = tagShift(slot)
    let mask = UInt64(15) << shift
    let value = UInt64(tag & 15) << shift
    switch tagWord(slot) {
    case 0: slabs[slab].tags0 = (slabs[slab].tags0 & ~mask) | value
    case 1: slabs[slab].tags1 = (slabs[slab].tags1 & ~mask) | value
    case 2: slabs[slab].tags2 = (slabs[slab].tags2 & ~mask) | value
    default: slabs[slab].tags3 = (slabs[slab].tags3 & ~mask) | value
    }
  }

  /// AnyContext fast path for the boot CPU or an exclusively locked arena.
  /// Never wait or provision on the allocation path. The caller performs job
  /// charging and must not publish the object until initialization completes.
  @unsafe public mutating func allocate(size: Int, alignment: Int, typeID: UInt64)
    -> UnsafeMutableRawPointer?
  {
    guard size > 0, size <= 65536, alignment > 0, alignment <= 65536,
      isPowerOfTwo(UInt64(alignment)), typeID != 0
    else { return nil }
    var stride = UInt(max(16, alignment))
    while stride < UInt(size) { stride <<= 1 }
    for i in 0..<used
    where slabs[i].sizeClass == stride && slabs[i].typeID == typeID && slabs[i].ready != 0 {
      let slot = slabs[i].ready.trailingZeroBitCount
      let bit: UInt64 = 1 << slot
      let untagged = UnsafeMutableRawPointer(bitPattern: slabs[i].start + UInt(slot) * stride)!
      slabs[i].ready &= ~bit
      slabs[i].live |= bit
      clear(untagged, count: Int(stride))
      if policy == .synchronousMTE {
        guard let randomTag else { return nil }
        if slabs[i].tagged & bit == 0 {
          let drawn = randomTag() & 15
          writeTag(i, slot: slot, tag: drawn)
          slabs[i].tagged |= bit
        }
        let taggedValue = HeapTags.tag(
          UInt(bitPattern: untagged), tag: readTag(i, slot: slot), mode: .synchronousMTE)
        guard let tagged = UnsafeMutableRawPointer(bitPattern: taggedValue) else { return nil }
        return tagged
      }
      return untagged
    }
    return nil
  }

  /// Validate that exactly this live slot can be returned through `free`.
  /// Ownership prevalidation lets object-entry destruction run before the
  /// zeroing free without exposing a destroyed object to a wrong-heap failure.
  public borrowing func canFree(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let presented = UInt(bitPattern: ptr)
    let p = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    for i in 0..<used where p >= slabs[i].start {
      let stride = slabs[i].sizeClass
      let offset = p - slabs[i].start
      if offset >= UInt(slabs[i].slots) * stride { continue }
      guard offset & (stride - 1) == 0 else { return false }
      let slot = Int(offset / stride)
      let bit = UInt64(1) << slot
      guard slabs[i].live & bit != 0 else { return false }
      if policy == .synchronousMTE,
        !HeapTags.check(presented, expected: readTag(i, slot: slot), mode: .synchronousMTE)
      {
        return false
      }
      return true
    }
    return false
  }

  /// Only a live, exact slot start can be returned. The client has already
  /// destroyed/deinitialized the object and excluded all further accesses.
  @unsafe public mutating func free(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let presented = UInt(bitPattern: ptr)
    let p = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    for i in 0..<used where p >= slabs[i].start {
      let stride = slabs[i].sizeClass
      let offset = p - slabs[i].start
      if offset >= UInt(slabs[i].slots) * stride { continue }
      guard offset & (stride - 1) == 0 else { return false }
      let slot = Int(offset / stride)
      let bit = UInt64(1) << slot
      guard slabs[i].live & bit != 0 else { return false }
      guard let untagged = UnsafeMutableRawPointer(bitPattern: p) else { return false }
      if policy == .synchronousMTE {
        guard let randomTag,
          HeapTags.check(presented, expected: readTag(i, slot: slot), mode: .synchronousMTE)
        else { return false }
        slabs[i].live &= ~bit
        clear(untagged, count: Int(stride))
        writeTag(i, slot: slot, tag: HeapTags.retagged(readTag(i, slot: slot), random: randomTag()))
        slabs[i].ready |= bit
        return true
      }
      slabs[i].live &= ~bit
      clear(untagged, count: Int(stride))
      slabs[i].pending |= bit
      return true
    }
    return false
  }

  private func clear(_ p: UnsafeMutableRawPointer, count: Int) {
    // Exact, exclusively owned slot, with no live/bound object.
    for i in 0..<count { p.storeBytes(of: UInt8(0), toByteOffset: i, as: UInt8.self) }
  }

  private func allocationStride(size: Int, alignment: Int) -> UInt? {
    guard size > 0, size <= 65536, alignment > 0, alignment <= 65536,
      isPowerOfTwo(UInt64(alignment))
    else { return nil }
    var stride = UInt(max(16, alignment))
    while stride < UInt(size) { stride <<= 1 }
    return stride
  }

  private func cachedLocation(_ word: UInt, typeID: UInt64, sizeClass: Int) -> (slab: Int, slot: Int, bit: UInt64)? {
    let presented = word
    let p = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    for i in 0..<used where slabs[i].typeID == typeID && slabs[i].sizeClass == UInt(sizeClass) {
      let stride = slabs[i].sizeClass
      guard p >= slabs[i].start else { continue }
      let offset = p - slabs[i].start
      guard offset < UInt(slabs[i].slots) * stride, offset & (stride - 1) == 0 else { continue }
      let slot = Int(offset / stride)
      let bit = UInt64(1) << slot
      guard slabs[i].cached & bit != 0 else { return nil }
      if policy == .synchronousMTE,
        !HeapTags.check(presented, expected: readTag(i, slot: slot), mode: .synchronousMTE)
      {
        return nil
      }
      return (i, slot, bit)
    }
    return nil
  }

  private func presentedSlot(_ slab: Int, slot: Int) -> UInt? {
    let stride = slabs[slab].sizeClass
    let untagged = slabs[slab].start + UInt(slot) * stride
    if policy == .synchronousMTE {
      guard let randomTag else { return nil }
      let bit = UInt64(1) << slot
      if slabs[slab].tagged & bit == 0 {
        writeTag(slab, slot: slot, tag: randomTag() & 15)
        slabs[slab].tagged |= bit
      }
      return HeapTags.tag(untagged, tag: readTag(slab, slot: slot), mode: .synchronousMTE)
    }
    return untagged
  }

  /// Move ready slots of one exact type/size zone behind the per-CPU cache.
  /// Cached slots are neither ready nor live inside the arena, so the zone can
  /// never issue the same bytes through a cache miss while the cache owns them.
  /// Non-MTE callers invoke this only after the owning quarantine batch has
  /// completed; MTE slots are already retagged when they become ready.
  @unsafe public mutating func refillCache(
    cpu: Int, typeID: UInt64, sizeClass: Int, cache: inout PerCPUCaches
  ) -> Int {
    guard typeID != 0, sizeClass > 0 else { return 0 }
    var moved = 0
    for i in 0..<used where slabs[i].typeID == typeID && slabs[i].sizeClass == UInt(sizeClass) {
      var bits = slabs[i].ready
      while bits != 0 {
        let slot = bits.trailingZeroBitCount
        let bit = UInt64(1) << slot
        bits &= ~bit
        guard let word = presentedSlot(i, slot: slot),
          cache.push(cpu: cpu, typeID: typeID, sizeClass: sizeClass, pointer: word)
        else { return moved }
        slabs[i].ready &= ~bit
        slabs[i].cached |= bit
        moved += 1
      }
    }
    return moved
  }

  private mutating func activateCached(_ word: UInt, typeID: UInt64, sizeClass: Int)
    -> UnsafeMutableRawPointer?
  {
    guard let found = cachedLocation(word, typeID: typeID, sizeClass: sizeClass) else { return nil }
    slabs[found.slab].cached &= ~found.bit
    slabs[found.slab].live |= found.bit
    let untagged = policy == .synchronousMTE ? HeapTags.untag(word) : word
    guard let pointer = UnsafeMutableRawPointer(bitPattern: untagged) else { return nil }
    clear(pointer, count: Int(slabs[found.slab].sizeClass))
    return UnsafeMutableRawPointer(bitPattern: word)
  }

  /// Small-allocation front end required by §14.4. A cache hit is activated
  /// without changing its type bucket; a miss first refills from quarantine-
  /// released ready slots and only then falls back to the owning zone.
  @unsafe public mutating func allocateCached(
    size: Int, alignment: Int, typeID: UInt64, cpu: Int, cache: inout PerCPUCaches
  ) -> UnsafeMutableRawPointer? {
    guard let stride = allocationStride(size: size, alignment: alignment), typeID != 0 else {
      return nil
    }
    let sizeClass = Int(stride)
    if let word = cache.pop(cpu: cpu, typeID: typeID, sizeClass: sizeClass) {
      return activateCached(word, typeID: typeID, sizeClass: sizeClass)
    }
    _ = refillCache(cpu: cpu, typeID: typeID, sizeClass: sizeClass, cache: &cache)
    if let word = cache.pop(cpu: cpu, typeID: typeID, sizeClass: sizeClass) {
      return activateCached(word, typeID: typeID, sizeClass: sizeClass)
    }
    return allocate(size: size, alignment: alignment, typeID: typeID)
  }

  /// Freeze a batch before starting its external quarantine/grace interval.
  /// Subsequent frees can only enter the next batch.
  public mutating func beginQuarantine() -> HeapQuarantineBatch? {
    guard !inFlight, epoch < .max else { return nil }
    var any = false
    for i in 0..<used {
      slabs[i].draining = slabs[i].pending
      any = any || slabs[i].draining != 0
      slabs[i].pending = 0
    }
    guard any else { return nil }
    inFlight = true
    epoch += 1
    return HeapQuarantineBatch(owner: UInt(bitPattern: slabs.baseAddress!), serial: epoch)
  }

  /// Called by the quarantine owner, once its grace interval for this exact
  /// arena/batch has elapsed. Never drain merely because allocation failed.
  public mutating func completeQuarantine(_ ticket: HeapQuarantineBatch) -> Bool {
    guard inFlight, epoch == ticket.serial, ticket.owner == UInt(bitPattern: slabs.baseAddress!)
    else { return false }
    for i in 0..<used {
      slabs[i].ready |= slabs[i].draining
      slabs[i].draining = 0
    }
    inFlight = false
    return true
  }
}
