import TarwinFirmware
import TarwinPower

/// The binding of one ACPI thermal-zone namespace node to the kernel zone
/// registered for it. `owner` is the firmware authority that may refresh the
/// zone; `zone` is its generationed `ThermalZones` identifier.
public struct AcpiThermalEventBinding: Equatable, Sendable {
  public let node: AcpiNodeID
  public let owner: UInt64
  public let zone: UInt64

  public init(node: AcpiNodeID, owner: UInt64, zone: UInt64) {
    self.node = node
    self.owner = owner
    self.zone = zone
  }
}

/// Fixed slot storage of `AcpiThermalEventTable`. Callers pin and zero-init
/// the slots; the table owns the intrusive links after validation.
public struct AcpiThermalEventSlot {
  fileprivate var binding: AcpiThermalEventBinding?
  fileprivate var nextFree = 0
  fileprivate var nodePrevious = -1, nodeNext = -1
  fileprivate var zonePrevious = -1, zoneNext = -1
  public init() {}
}

/// What one ACPI thermal-zone `Notify` did to the kernel's thermal input.
/// The router records exactly the evidence firmware supplied; evaluation and
/// enforcement remain the thermal space's serialized next step.
public enum AcpiThermalNotifyOutcome: Equatable, Sendable {
  /// No live binding names this namespace node.
  case unboundNode
  /// ACPI defined no thermal-zone meaning for this notification value. User
  /// visible hot/critical numbers such as 0xf0 and 0xf1 are reporting values,
  /// not thermal-zone Notify inputs, and arrive here as unsupported.
  case unsupportedNotify(UInt64)
  /// Notify 0x80: `_TMP` was read and recorded.
  case sampleRecorded(zone: UInt64, millidegrees: Int)
  /// Notify 0x80 said the input changed but `_TMP` did not yield a valid
  /// temperature, or the zone no longer accepts the firmware owner's sample;
  /// the previous sample was invalidated so evaluation fails closed.
  case sampleInvalidated(zone: UInt64)
  /// The temperature was valid but the registry refused it, normally because
  /// the caller passed a Boot time before the zone's previous sample. Nothing
  /// was invalidated: a reordered event does not by itself contradict the
  /// newer measurement already recorded.
  case sampleRecordRefused(zone: UInt64)
  /// The namespace node is bound to a zone identifier that is no longer live
  /// for its owner. Nothing was recorded.
  case staleBinding(zone: UInt64)
  /// Notify 0x81: the replacement trip table was read and the zone's derived
  /// thresholds were updated. The measurement itself remains valid.
  case thresholdsUpdated(zone: UInt64, tripCount: Int)
  /// Notify 0x81 said the thresholds changed but the replacement table could
  /// not be read, yielded no valid thresholds, or no longer matched the live
  /// firmware zone. The sample was invalidated so evaluation fails closed.
  case thresholdUpdateInvalidated(zone: UInt64)
  /// Notify 0x82: the device associations of active/passive cooling changed.
  /// Tarwin's zone registry deliberately does not keep those associations;
  /// the outcome lets a composition that uses them re-read its own tables.
  case deviceAssociationsChanged(zone: UInt64)
  /// Notify 0x83: `_TRT` or `_ART` thermal relationship evidence changed.
  /// The zone registry owns temperatures and thresholds, not fan or device
  /// relationships, so the composition must re-read that evidence itself.
  case thermalRelationshipsChanged(zone: UInt64)
}

/// The fixed dispatch table from ACPI thermal-zone namespace nodes to their
/// registered kernel zones. Nodes and zones have separate power-of-two hash
/// indexes: interrupt/event lookup follows one node chain, duplicate binding
/// validation follows one zone chain, and neither scans empty capacity or
/// unrelated zones. The table itself performs no locking; the composition
/// serializes it with the firmware notifier and the thermal registry.
public struct AcpiThermalEventTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<AcpiThermalEventSlot>
  private let nodeBuckets: UnsafeMutableBufferPointer<Int>
  private let zoneBuckets: UnsafeMutableBufferPointer<Int>
  private var freeHead = -1
  public private(set) var count = 0

  /// `slots` is caller-pinned fixed empty storage. Both bucket tables are
  /// caller-pinned power-of-two storage initialized to -1; sizing them with
  /// the slot count keeps collision chains short without making lookup cost
  /// depend on machine capacity.
  public init?(
    slots: UnsafeMutableBufferPointer<AcpiThermalEventSlot>,
    nodeBuckets: UnsafeMutableBufferPointer<Int>,
    zoneBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard nodeBuckets.count > 0, nodeBuckets.count & (nodeBuckets.count - 1) == 0,
      zoneBuckets.count == nodeBuckets.count
    else { return nil }
    for bucket in 0..<nodeBuckets.count {
      guard nodeBuckets[bucket] == -1, zoneBuckets[bucket] == -1 else { return nil }
    }
    for index in 0..<slots.count {
      guard slots[index].binding == nil, slots[index].nextFree == 0,
        slots[index].nodePrevious == -1, slots[index].nodeNext == -1,
        slots[index].zonePrevious == -1, slots[index].zoneNext == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      slots[index].nextFree = index + 1 < slots.count ? index + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    self.slots = slots
    self.nodeBuckets = nodeBuckets
    self.zoneBuckets = zoneBuckets
  }

  private func nodeBucket(_ node: AcpiNodeID) -> Int {
    let index = UInt64(UInt32(bitPattern: node.index))
    let generation = UInt64(node.generation)
    let mixed = index ^ generation &* 0x9e37_79b9_7f4a_7c15
    return Int(mixed & UInt64(nodeBuckets.count - 1))
  }

  private func zoneBucket(_ zone: UInt64) -> Int {
    Int(zone &* 0x9e37_79b9_7f4a_7c15 & UInt64(zoneBuckets.count - 1))
  }

  private mutating func linkNode(_ slot: Int, node: AcpiNodeID) {
    let bucket = nodeBucket(node)
    slots[slot].nodePrevious = -1
    slots[slot].nodeNext = nodeBuckets[bucket]
    if nodeBuckets[bucket] >= 0 { slots[nodeBuckets[bucket]].nodePrevious = slot }
    nodeBuckets[bucket] = slot
  }

  private mutating func unlinkNode(_ slot: Int, node: AcpiNodeID) {
    let bucket = nodeBucket(node)
    let previous = slots[slot].nodePrevious
    let next = slots[slot].nodeNext
    if previous >= 0 {
      slots[previous].nodeNext = next
    } else {
      nodeBuckets[bucket] = next
    }
    if next >= 0 { slots[next].nodePrevious = previous }
    slots[slot].nodePrevious = -1
    slots[slot].nodeNext = -1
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

  /// The binding for one namespace node, direct through its hash chain.
  public func binding(node: AcpiNodeID) -> AcpiThermalEventBinding? {
    var slot = nodeBuckets[nodeBucket(node)]
    while slot >= 0 {
      if let binding = slots[slot].binding, binding.node == node { return binding }
      slot = slots[slot].nodeNext
    }
    return nil
  }

  /// The binding for one kernel zone, direct through its hash chain.
  public func binding(zone: UInt64) -> AcpiThermalEventBinding? {
    var slot = zoneBuckets[zoneBucket(zone)]
    while slot >= 0 {
      if let binding = slots[slot].binding, binding.zone == zone { return binding }
      slot = slots[slot].zoneNext
    }
    return nil
  }

  /// Bind one namespace node to one live zone. Zero authority or zone, a
  /// duplicate node, a duplicate zone and a full table are refused without
  /// mutating anything.
  @discardableResult
  public mutating func bind(node: AcpiNodeID, owner: UInt64, zone: UInt64) -> Bool {
    guard owner != 0, zone != 0, freeHead >= 0,
      binding(node: node) == nil, binding(zone: zone) == nil
    else { return false }
    let slot = freeHead
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].binding = AcpiThermalEventBinding(node: node, owner: owner, zone: zone)
    linkNode(slot, node: node)
    linkZone(slot, zone: zone)
    count += 1
    return true
  }

  /// Remove the binding of one kernel zone, normally when that zone is
  /// removed or its firmware owner leaves. False means no live binding.
  @discardableResult
  public mutating func unbind(zone: UInt64) -> Bool {
    guard let found = binding(zone: zone) else { return false }
    var slot = zoneBuckets[zoneBucket(zone)]
    while slot >= 0 {
      if slots[slot].binding?.zone == zone {
        unlinkNode(slot, node: found.node)
        unlinkZone(slot, zone: zone)
        slots[slot].binding = nil
        slots[slot].nextFree = freeHead
        freeHead = slot
        count -= 1
        return true
      }
      slot = slots[slot].zoneNext
    }
    return false
  }

  /// Handle one ACPI `Notify` for a thermal-zone node. The interpreter read
  /// happens before mutation through the zone registry API; callers that
  /// serialize firmware interpretation and thermal registration separately
  /// must order those locks once and keep that order everywhere.
  ///
  /// Notify 0x80 records the replacement `_TMP`. Notify 0x81 re-reads the
  /// trip table into `trips` and derives replacement thresholds with the
  /// same margins used at boot. Notify 0x82 and 0x83 are reported without
  /// changing the zone because cooling-device associations and relationship
  /// tables are outside the zone registry.
  /// When an event says input changed but its replacement evidence cannot be
  /// trusted, the previous sample is invalidated instead of left fresh
  /// forever on an event-driven channel.
  public func notify<Host: AcpiHost>(
    _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID, value: UInt64,
    zones: inout ThermalZones, trips: UnsafeMutableBufferPointer<ThermalTrip>,
    margins: ThermalTripMargins, now: UInt64
  ) -> AcpiThermalNotifyOutcome {
    guard let binding = binding(node: node) else { return .unboundNode }
    guard zones.zone(id: binding.zone)?.owner == binding.owner else {
      return .staleBinding(zone: binding.zone)
    }
    switch value {
    case 0x80:
      guard let millidegrees = acpiThermalTemperature(&acpi, zone: node) else {
        return zones.invalidateSample(owner: binding.owner, id: binding.zone)
          ? .sampleInvalidated(zone: binding.zone) : .staleBinding(zone: binding.zone)
      }
      guard zones.record(
        owner: binding.owner, id: binding.zone, millidegrees: millidegrees, now: now)
      else { return .sampleRecordRefused(zone: binding.zone) }
      return .sampleRecorded(zone: binding.zone, millidegrees: millidegrees)
    case 0x81:
      switch acpiThermalTrips(&acpi, zone: node, into: trips) {
      case .failure(_):
        return zones.invalidateSample(owner: binding.owner, id: binding.zone)
          ? .thresholdUpdateInvalidated(zone: binding.zone) : .staleBinding(zone: binding.zone)
      case .success(let tripCount):
        let table = UnsafeBufferPointer(rebasing: trips[0..<tripCount])
        guard zones.updateFirmwareThresholds(
          owner: binding.owner, id: binding.zone, trips: table, margins: margins)
        else {
          return zones.invalidateSample(owner: binding.owner, id: binding.zone)
            ? .thresholdUpdateInvalidated(zone: binding.zone) : .staleBinding(zone: binding.zone)
        }
        return .thresholdsUpdated(zone: binding.zone, tripCount: tripCount)
      }
    case 0x82:
      return .deviceAssociationsChanged(zone: binding.zone)
    case 0x83:
      return .thermalRelationshipsChanged(zone: binding.zone)
    default:
      return .unsupportedNotify(value)
    }
  }
}
