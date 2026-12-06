public enum ThermalZoneOrigin: UInt32, Equatable {
  case firmwareTable
  case sensorDriver
}

public enum ThermalZoneRole: UInt32, Equatable {
  case platform
  case skin
}

/// A live firmware or sensor-driver thermal zone. Thresholds are validated at
/// registration; temperatures and sample times are Boot-time sensor reports.
public struct ThermalZoneState: Equatable {
  public let id: UInt64
  public let owner: UInt64
  public let origin: ThermalZoneOrigin
  public let role: ThermalZoneRole
  public let fair: Int
  public let serious: Int
  public let critical: Int
  public let staleAfter: UInt64
  public internal(set) var millidegrees: Int?
  public internal(set) var sampledAt: UInt64?

  public init(
    id: UInt64, owner: UInt64, origin: ThermalZoneOrigin, role: ThermalZoneRole,
    fair: Int, serious: Int, critical: Int, staleAfter: UInt64,
    millidegrees: Int? = nil, sampledAt: UInt64? = nil
  ) {
    self.id = id
    self.owner = owner
    self.origin = origin
    self.role = role
    self.fair = fair
    self.serious = serious
    self.critical = critical
    self.staleAfter = staleAfter
    self.millidegrees = millidegrees
    self.sampledAt = sampledAt
  }
}

/// The evaluated worst thermal input for one policy decision. `complete` is
/// false when no applicable zone exists, any applicable zone has no usable
/// fresh sample, or a handheld has no skin zone; incomplete input always
/// yields the critical band rather than dropping a thermal constraint.
public struct ThermalZoneEvaluation: Equatable {
  public let band: ThermalBand
  public let zoneCount: Int
  public let skinZoneCount: Int
  public let staleCount: Int
  public let complete: Bool

  public init(
    band: ThermalBand, zoneCount: Int, skinZoneCount: Int, staleCount: Int, complete: Bool
  ) {
    self.band = band
    self.zoneCount = zoneCount
    self.skinZoneCount = skinZoneCount
    self.staleCount = staleCount
    self.complete = complete
  }
}

public struct ThermalZoneSlot {
  fileprivate var generation: UInt64 = 0
  fileprivate var nextFree: Int = 0
  fileprivate var zone: ThermalZoneState?
  /// Intrusive live-zone list. Evaluation and audit follow live firmware or
  /// sensor zones rather than empty fixed capacity.
  fileprivate var activePrevious: Int = -1, activeNext: Int = -1
  /// Intrusive owner hash chain used by sensor/firmware owner teardown.
  fileprivate var ownerPrevious: Int = -1, ownerNext: Int = -1
  public init() {}
}

/// Serialized registry of the platform's thermal zones. Firmware tables and
/// sensor drivers both register their zones here with an owner; only that
/// owner may refresh or remove the zone. Fixed slots carry generationed IDs
/// so hot-plug removal cannot leave a stale sensor report aliasing a later
/// zone, and no operation allocates.
public struct ThermalZones: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ThermalZoneSlot>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  private let stride: UInt64
  private var freeHead: Int = -1
  private var activeHead: Int = -1, activeTail: Int = -1
  public private(set) var count: Int = 0
  public var limit: Int { slots.count }

  /// `ownerBuckets` is caller-pinned fixed storage initialized to -1. Its
  /// count must be a power of two; sizing it with the table keeps owner
  /// teardown proportional to that owner's collision chain, not every live
  /// thermal zone in the machine.
  public init?(
    slots: UnsafeMutableBufferPointer<ThermalZoneSlot>,
    ownerBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard ownerBuckets.count > 0, ownerBuckets.count & (ownerBuckets.count - 1) == 0
    else { return nil }
    for i in 0..<ownerBuckets.count where ownerBuckets[i] != -1 { return nil }
    for i in 0..<slots.count {
      guard slots[i].generation == 0, slots[i].nextFree == 0, slots[i].zone == nil,
        slots[i].activePrevious == -1, slots[i].activeNext == -1,
        slots[i].ownerPrevious == -1, slots[i].ownerNext == -1
      else { return nil }
    }
    for i in 0..<slots.count {
      slots[i].generation = 1
      slots[i].nextFree = i + 1 < slots.count ? i + 1 : -1
    }
    if slots.count > 0 { freeHead = 0 }
    self.slots = slots
    self.ownerBuckets = ownerBuckets
    stride = UInt64(slots.count)
  }

  private func makeID(slot: Int, generation: UInt64) -> UInt64? {
    let (base, overflow) = (generation - 1).multipliedReportingOverflow(by: stride)
    if overflow { return nil }
    let (id, addingOverflow) = base.addingReportingOverflow(UInt64(slot) + 1)
    return addingOverflow || id == 0 ? nil : id
  }

  private func decode(_ id: UInt64) -> (slot: Int, generation: UInt64)? {
    guard id != 0, stride != 0 else { return nil }
    let value = id - 1
    return (Int(value % stride), value / stride + 1)
  }

  private func liveSlot(_ id: UInt64) -> Int? {
    guard let decoded = decode(id), slots[decoded.slot].generation == decoded.generation,
      slots[decoded.slot].zone?.id == id
    else { return nil }
    return decoded.slot
  }

  private mutating func linkActive(_ slot: Int) {
    slots[slot].activePrevious = activeTail
    slots[slot].activeNext = -1
    if activeTail >= 0 {
      slots[activeTail].activeNext = slot
    } else {
      activeHead = slot
    }
    activeTail = slot
  }

  private mutating func unlinkActive(_ slot: Int) {
    let previous = slots[slot].activePrevious
    let next = slots[slot].activeNext
    if previous >= 0 {
      slots[previous].activeNext = next
    } else {
      activeHead = next
    }
    if next >= 0 {
      slots[next].activePrevious = previous
    } else {
      activeTail = previous
    }
    slots[slot].activePrevious = -1
    slots[slot].activeNext = -1
  }

  private func ownerBucket(_ owner: UInt64) -> Int {
    Int(owner & UInt64(ownerBuckets.count - 1))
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

  private mutating func retireSlot(_ slot: Int) {
    unlinkActive(slot)
    unlinkOwner(slot, owner: slots[slot].zone!.owner)
    slots[slot].zone = nil
    if slots[slot].generation == UInt64.max {
      // Never recycle a generation that cannot advance; losing one fixed slot
      // after 2^64 uses is preferable to aliasing a sensor's zone handle.
      slots[slot].generation = 0
      slots[slot].nextFree = -1
    } else {
      slots[slot].generation += 1
      slots[slot].nextFree = freeHead
      freeHead = slot
    }
    count -= 1
  }

  /// Register one zone after the platform has authenticated its source. The
  /// freshness window is Boot-time nanoseconds and must be nonzero; use
  /// `UInt64.max` only for a firmware channel whose measurements are events
  /// rather than periodic samples. Impossible threshold ordering is refused
  /// here rather than being interpreted as a merely hot zone later.
  public mutating func register(
    owner: UInt64, origin: ThermalZoneOrigin, role: ThermalZoneRole,
    fair: Int, serious: Int, critical: Int, staleAfter: UInt64
  ) -> UInt64 {
    guard owner != 0, staleAfter != 0, fair < serious, serious < critical, freeHead >= 0
    else { return 0 }
    while freeHead >= 0 {
      let slot = freeHead
      let generation = slots[slot].generation
      guard generation != 0, let id = makeID(slot: slot, generation: generation) else {
        slots[slot].generation = 0
        freeHead = slots[slot].nextFree
        slots[slot].nextFree = -1
        continue
      }
      freeHead = slots[slot].nextFree
      slots[slot].nextFree = -1
      slots[slot].zone = ThermalZoneState(
        id: id, owner: owner, origin: origin, role: role,
        fair: fair, serious: serious, critical: critical, staleAfter: staleAfter)
      linkActive(slot)
      linkOwner(slot, owner: owner)
      count += 1
      return id
    }
    return 0
  }

  /// Record one sensor sample. Boot time does not move backwards; rejecting
  /// an older report prevents a reordered sensor queue from making stale
  /// thermal input look fresh.
  public mutating func record(owner: UInt64, id: UInt64, millidegrees: Int, now: UInt64) -> Bool {
    guard let slot = liveSlot(id), var zone = slots[slot].zone, zone.owner == owner else {
      return false
    }
    if let previous = zone.sampledAt, now < previous { return false }
    zone.millidegrees = millidegrees
    zone.sampledAt = now
    slots[slot].zone = zone
    return true
  }

  /// Forget the zone's current sample with the owner's authority. This is
  /// not the failed-read path of a polled sensor (that sample is allowed to
  /// age out); it is for an event whose meaning is "the input changed" when
  /// the replacement measurement or threshold table cannot be read. Keeping
  /// the old value forever would contradict the event, while dropping the
  /// zone would drop the constraint. A zone with no sample evaluates as
  /// incomplete input and therefore fails closed to Critical.
  public mutating func invalidateSample(owner: UInt64, id: UInt64) -> Bool {
    guard let slot = liveSlot(id), var zone = slots[slot].zone, zone.owner == owner else {
      return false
    }
    zone.millidegrees = nil
    zone.sampledAt = nil
    slots[slot].zone = zone
    return true
  }

  /// Replace the zone's validated thresholds with the owner's authority.
  /// The ordering rule is exactly the registration rule, and the sample is
  /// preserved: a firmware threshold-change event does not mean that the
  /// temperature measurement itself is unknown. False changes nothing.
  public mutating func updateThresholds(
    owner: UInt64, id: UInt64, fair: Int, serious: Int, critical: Int
  ) -> Bool {
    guard fair < serious, serious < critical,
      let slot = liveSlot(id), let zone = slots[slot].zone, zone.owner == owner
    else { return false }
    slots[slot].zone = ThermalZoneState(
      id: zone.id, owner: zone.owner, origin: zone.origin, role: zone.role,
      fair: fair, serious: serious, critical: critical, staleAfter: zone.staleAfter,
      millidegrees: zone.millidegrees, sampledAt: zone.sampledAt)
    return true
  }

  public mutating func remove(owner: UInt64, id: UInt64) -> Bool {
    guard let slot = liveSlot(id), slots[slot].zone?.owner == owner else { return false }
    retireSlot(slot)
    return true
  }

  /// Remove every zone owned by a dead or unplugged sensor authority. The
  /// owner bucket chain makes teardown proportional to that owner's zones
  /// plus live collisions rather than every thermal zone in the machine.
  public mutating func dropOwner(_ owner: UInt64) {
    var slot = ownerBuckets[ownerBucket(owner)]
    while slot >= 0 {
      let next = slots[slot].ownerNext
      if slots[slot].zone?.owner == owner { retireSlot(slot) }
      slot = next
    }
  }

  public func zone(id: UInt64) -> ThermalZoneState? {
    guard let slot = liveSlot(id) else { return nil }
    return slots[slot].zone
  }

  /// Audit every live zone exactly once in registration order. Cost follows
  /// live zones, not fixed empty capacity.
  public func forEachZone(_ yield: (ThermalZoneState) -> Void) {
    var slot = activeHead
    while slot >= 0 {
      if let zone = slots[slot].zone { yield(zone) }
      slot = slots[slot].activeNext
    }
  }

  /// Evaluate every applicable live zone in one pass. A skin zone participates
  /// only on handheld hardware; docked use is still handheld for this purpose,
  /// exactly as with the standalone governor refresh. Missing, future or stale
  /// input fails closed to Critical rather than silently dropping the zone.
  public func evaluate(now: UInt64, handheld: Bool) -> ThermalZoneEvaluation {
    var level = 0
    var zones = 0
    var skinZones = 0
    var stale = 0
    var slot = activeHead
    while slot >= 0 {
      if let zone = slots[slot].zone {
        if zone.role != .skin || handheld {
          zones += 1
          if zone.role == .skin { skinZones += 1 }
          var usable = false
          if let temperature = zone.millidegrees, let sampledAt = zone.sampledAt,
            now >= sampledAt, now - sampledAt <= zone.staleAfter
          {
            usable = true
            level = max(
              level,
              thermalLevel(
                ThermalZone(
                  millidegrees: temperature, fair: zone.fair,
                  serious: zone.serious, critical: zone.critical)))
          }
          if !usable { stale += 1 }
        }
      }
      slot = slots[slot].activeNext
    }
    let missingSkin = handheld && skinZones == 0
    let complete = zones != 0 && stale == 0 && !missingSkin
    let band: ThermalBand
    if !complete {
      band = .critical
    } else {
      switch level {
      case 3: band = .critical
      case 2: band = .serious
      case 1: band = .fair
      default: band = .nominal
      }
    }
    return ThermalZoneEvaluation(
      band: band, zoneCount: zones, skinZoneCount: skinZones, staleCount: stale,
      complete: complete)
  }
}
