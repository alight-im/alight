/// One firmware thermal zone the kernel polls. `zone` is the generationed
/// identifier of the zone in `ThermalZones`; the poll does not copy its
/// thresholds or samples. `due` is the next Boot-time instant at which the
/// firmware sensor is read.
public struct ThermalPollRegistration: Equatable {
  public let zone: UInt64
  public let owner: UInt64
  public let period: UInt64
  public let due: UInt64

  public init(zone: UInt64, owner: UInt64, period: UInt64, due: UInt64) {
    self.zone = zone
    self.owner = owner
    self.period = period
    self.due = due
  }
}

/// Counts from one bounded polling pass. `dropped` is the number of poll
/// entries removed because their zone no longer accepted the sample (normally
/// because it was removed) or because no later Boot-time boundary was
/// representable; a failed sensor read keeps its entry and its old sample
/// goes stale by the zone registry's own freshness rule.
public struct ThermalPollBatch: Equatable {
  public internal(set) var expirations = 0
  public internal(set) var recorded = 0
  public internal(set) var unavailable = 0
  public internal(set) var dropped = 0

  public init() {}
}

public struct ThermalPollSlot {
  fileprivate var zone: UInt64 = 0
  fileprivate var owner: UInt64 = 0
  fileprivate var period: UInt64 = 0
  fileprivate var due: UInt64 = 0
  fileprivate var nextFree: Int = 0
  fileprivate var duePosition: Int = -1
  fileprivate var byDue: Int = 0
  fileprivate var zonePrevious: Int = -1, zoneNext: Int = -1
  fileprivate var ownerPrevious: Int = -1, ownerNext: Int = -1
  public init() {}
}

/// The fixed backing of the kernel's firmware thermal poll (Tarwin §26.4
/// rule 1). Firmware tables say how often a zone is read; this registry turns
/// those periods into Boot-time deadlines without allocating or scanning
/// empty capacity. Sensor-driver zones are not here: their driver reports
/// samples directly to `ThermalZones`.
///
/// The caller serializes the poll with the zone registry. One intrusive heap
/// orders live entries by due instant, so `nextDue` is constant work and a
/// bounded pass costs the entries that are due, not machine capacity or poll
/// history. Zone and owner hash chains make removal and owner teardown exact
/// without walking unrelated zones.
public struct ThermalPoll: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ThermalPollSlot>
  private let zoneBuckets: UnsafeMutableBufferPointer<Int>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  private var freeHead: Int = -1
  public private(set) var count: Int = 0
  public var limit: Int { slots.count }

  /// `zoneBuckets` and `ownerBuckets` are caller-pinned fixed storage
  /// initialized to -1. Each count must be a power of two; sizing them with
  /// the poll-table capacity keeps collision chains bounded as capacity grows.
  public init?(
    slots: UnsafeMutableBufferPointer<ThermalPollSlot>,
    zoneBuckets: UnsafeMutableBufferPointer<Int>,
    ownerBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard zoneBuckets.count > 0, zoneBuckets.count & (zoneBuckets.count - 1) == 0,
      ownerBuckets.count > 0, ownerBuckets.count & (ownerBuckets.count - 1) == 0
    else { return nil }
    for i in 0..<zoneBuckets.count where zoneBuckets[i] != -1 { return nil }
    for i in 0..<ownerBuckets.count where ownerBuckets[i] != -1 { return nil }
    for i in 0..<slots.count {
      guard slots[i].zone == 0, slots[i].owner == 0, slots[i].period == 0,
        slots[i].due == 0, slots[i].nextFree == 0, slots[i].duePosition == -1,
        slots[i].byDue == 0,
        slots[i].zonePrevious == -1, slots[i].zoneNext == -1,
        slots[i].ownerPrevious == -1, slots[i].ownerNext == -1
      else { return nil }
    }
    for i in 0..<slots.count {
      slots[i].nextFree = i + 1 < slots.count ? i + 1 : -1
    }
    if slots.count > 0 { freeHead = 0 }
    self.slots = slots
    self.zoneBuckets = zoneBuckets
    self.ownerBuckets = ownerBuckets
  }

  /// SplitMix64-style final avalanche. Firmware zone identifiers and owner
  /// KOIDs are not trusted to be dense or low-bit-random.
  private func mix(_ value: UInt64) -> UInt64 {
    var x = value
    x ^= x >> 30
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 27
    x &*= 0x94d0_49bb_1331_11eb
    x ^= x >> 31
    return x
  }

  private func zoneBucket(_ zone: UInt64) -> Int {
    Int(mix(zone) & UInt64(zoneBuckets.count - 1))
  }

  private func ownerBucket(_ owner: UInt64) -> Int {
    Int(mix(owner) & UInt64(ownerBuckets.count - 1))
  }

  private mutating func linkZone(_ slot: Int, zone: UInt64) {
    let bucket = zoneBucket(zone)
    slots[slot].zonePrevious = -1
    slots[slot].zoneNext = zoneBuckets[bucket]
    if zoneBuckets[bucket] >= 0 { slots[zoneBuckets[bucket]].zonePrevious = slot }
    zoneBuckets[bucket] = slot
  }

  private mutating func unlinkZone(_ slot: Int, zone: UInt64) {
    let bucket = zoneBucket(zone)
    let previous = slots[slot].zonePrevious
    let next = slots[slot].zoneNext
    if previous >= 0 {
      slots[previous].zoneNext = next
    } else {
      zoneBuckets[bucket] = next
    }
    if next >= 0 { slots[next].zonePrevious = previous }
    slots[slot].zonePrevious = -1
    slots[slot].zoneNext = -1
  }

  private mutating func linkOwner(_ slot: Int, owner: UInt64) {
    let bucket = ownerBucket(owner)
    slots[slot].ownerPrevious = -1
    slots[slot].ownerNext = ownerBuckets[bucket]
    if ownerBuckets[bucket] >= 0 { slots[ownerBuckets[bucket]].ownerPrevious = slot }
    ownerBuckets[bucket] = slot
  }

  private mutating func unlinkOwner(_ slot: Int, owner: UInt64) {
    let bucket = ownerBucket(owner)
    let previous = slots[slot].ownerPrevious
    let next = slots[slot].ownerNext
    if previous >= 0 {
      slots[previous].ownerNext = next
    } else {
      ownerBuckets[bucket] = next
    }
    if next >= 0 { slots[next].ownerPrevious = previous }
    slots[slot].ownerPrevious = -1
    slots[slot].ownerNext = -1
  }

  private func find(_ zone: UInt64) -> Int? {
    var slot = zoneBuckets[zoneBucket(zone)]
    var visited = 0
    while slot >= 0 {
      guard slots.indices.contains(slot), visited <= count else { return nil }
      visited += 1
      if slots[slot].zone == zone { return slot }
      slot = slots[slot].zoneNext
    }
    return nil
  }

  private func heapAt(_ position: Int) -> Int {
    slots[position].byDue
  }

  private func placeHeap(_ index: Int, at position: Int) {
    slots[position].byDue = index
    slots[index].duePosition = position
  }

  private func beforeHeap(_ lhs: Int, _ rhs: Int) -> Bool {
    let x = slots[lhs].due, y = slots[rhs].due
    return x == y ? lhs < rhs : x < y
  }

  private func repairHeap(_ index: Int, from start: Int, size: Int) {
    var position = start
    while position > 0 {
      let parent = (position - 1) / 2
      let other = heapAt(parent)
      guard beforeHeap(index, other) else { break }
      placeHeap(other, at: position)
      position = parent
    }
    while position * 2 + 1 < size {
      var child = position * 2 + 1
      if child + 1 < size && beforeHeap(heapAt(child + 1), heapAt(child)) {
        child += 1
      }
      let other = heapAt(child)
      guard beforeHeap(other, index) else { break }
      placeHeap(other, at: position)
      position = child
    }
    placeHeap(index, at: position)
  }

  private mutating func insertHeap(_ index: Int) {
    repairHeap(index, from: count, size: count + 1)
    count += 1
  }

  private mutating func unlinkHeap(_ index: Int) {
    count -= 1
    let position = slots[index].duePosition
    if position < count {
      repairHeap(heapAt(count), from: position, size: count)
    }
    slots[index].duePosition = -1
  }

  /// Register one periodic firmware poll. `firstDue` is normally the boot
  /// path's current Boot time so a zone has a sample before its first full
  /// period elapses; later misses coalesce to the next future period boundary.
  /// False when the table is full, any identifier or period is zero, or the
  /// zone already has a poll entry.
  public mutating func register(
    zone: UInt64, owner: UInt64, period: UInt64, firstDue: UInt64
  ) -> Bool {
    guard zone != 0, owner != 0, period != 0, freeHead >= 0, find(zone) == nil
    else { return false }
    let slot = freeHead
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].zone = zone
    slots[slot].owner = owner
    slots[slot].period = period
    slots[slot].due = firstDue
    linkZone(slot, zone: zone)
    linkOwner(slot, owner: owner)
    insertHeap(slot)
    return true
  }

  /// The registration of one zone, nil when it is not polled.
  public func registration(zone: UInt64) -> ThermalPollRegistration? {
    guard let slot = find(zone) else { return nil }
    return ThermalPollRegistration(
      zone: slots[slot].zone, owner: slots[slot].owner,
      period: slots[slot].period, due: slots[slot].due)
  }

  private mutating func retireUnheaped(_ slot: Int) {
    let zone = slots[slot].zone
    let owner = slots[slot].owner
    unlinkZone(slot, zone: zone)
    unlinkOwner(slot, owner: owner)
    slots[slot].zone = 0
    slots[slot].owner = 0
    slots[slot].period = 0
    slots[slot].due = 0
    slots[slot].nextFree = freeHead
    freeHead = slot
  }

  /// Stop polling one zone. The zone's removal from `ThermalZones` also
  /// drops its poll entry the next time it is sampled; explicit removal is
  /// what keeps an unplugged firmware device from being read until then.
  public mutating func remove(zone: UInt64) -> Bool {
    guard let slot = find(zone) else { return false }
    unlinkHeap(slot)
    retireUnheaped(slot)
    return true
  }

  /// Remove every poll entry of a dead firmware authority. The owner bucket
  /// chain keeps teardown proportional to that owner's entries plus live
  /// collisions rather than every thermal zone in the machine.
  public mutating func dropOwner(_ owner: UInt64) {
    var slot = ownerBuckets[ownerBucket(owner)]
    while slot >= 0 {
      let next = slots[slot].ownerNext
      if slots[slot].owner == owner {
        unlinkHeap(slot)
        retireUnheaped(slot)
      }
      slot = next
    }
  }

  /// The earliest Boot-time instant at which a firmware zone must be read.
  /// Constant work, for programming the thermal poll timer.
  public var nextDue: UInt64? {
    guard count > 0 else { return nil }
    return slots[heapAt(0)].due
  }

  /// The next period boundary after `now`, or nil when none is representable.
  /// Missed periods coalesce: a machine that was asleep or whose poll timer
  /// ran late owes one current sample, not one sample per missed period.
  private func advancedDeadline(deadline: UInt64, period: UInt64, now: UInt64) -> UInt64? {
    if deadline > now { return deadline }
    let elapsed = now - deadline
    let periods = elapsed / period
    guard periods != UInt64.max else { return nil }
    let expirations = periods + 1
    let (advance, overflow) = period.multipliedReportingOverflow(by: expirations)
    guard !overflow, deadline <= UInt64.max - advance else { return nil }
    let next = deadline + advance
    return next > now ? next : nil
  }

  /// Read at most `limit` due firmware zones and record their samples in
  /// `zones`. `sample` is the board's read of one zone and answers
  /// millidegrees Celsius, or nil when the sensor cannot be read. A failed
  /// read keeps the poll entry and leaves the old sample to go stale; a zone
  /// that refuses the record (because it no longer exists or belongs to
  /// another owner) loses its poll entry rather than being read forever.
  ///
  /// The pass is deliberately bounded for interrupt and resume paths. Entries
  /// are rearmed before the next due entry is considered, and missed periods
  /// coalesce, so the cost is proportional to the batch actually serviced.
  @discardableResult
  public mutating func sampleDue(
    zones: inout ThermalZones, now: UInt64, limit: Int,
    sample: (_ zone: UInt64, _ owner: UInt64) -> Int?
  ) -> ThermalPollBatch {
    var result = ThermalPollBatch()
    while result.expirations < limit, count > 0 {
      let slot = heapAt(0)
      let zone = slots[slot].zone
      let owner = slots[slot].owner
      let period = slots[slot].period
      let due = slots[slot].due
      guard due <= now else { break }
      result.expirations += 1
      unlinkHeap(slot)
      var keep = true
      if let millidegrees = sample(zone, owner) {
        if zones.record(owner: owner, id: zone, millidegrees: millidegrees, now: now) {
          result.recorded += 1
        } else {
          keep = false
        }
      } else {
        result.unavailable += 1
      }
      if keep, let next = advancedDeadline(deadline: due, period: period, now: now) {
        slots[slot].due = next
        insertHeap(slot)
      } else {
        retireUnheaped(slot)
        result.dropped += 1
      }
    }
    return result
  }
}
