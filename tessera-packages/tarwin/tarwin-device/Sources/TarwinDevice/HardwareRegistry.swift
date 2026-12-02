import TarwinObject

/// Physical locations and resources are supplied by trusted platform enumeration,
/// never by a driver or its match dictionary. A location is not a capability.
public enum DeviceLocation: Equatable, Hashable {
  case pci(segment: UInt16, requester: UInt16)
  case firmware(UInt64)
}
public struct StableDeviceID: Equatable, Hashable {
  public let high: UInt64, low: UInt64
  /// The platform derives this from the salted path and optional serial number.
  public init(high: UInt64, low: UInt64) {
    self.high = high
    self.low = low
  }
}
public struct HardwareDevice: Equatable {
  public let location: DeviceLocation, parent: DeviceLocation?, stable: StableDeviceID
  public let identity: UInt64, deviceClass: UInt32, group: UInt64?, mmio: [MmioAperture]
  public let wiredInterrupts: UInt16, powerStates: UInt8, wakeCapable: Bool
  public init(
    location: DeviceLocation, parent: DeviceLocation?, stable: StableDeviceID, identity: UInt64,
    deviceClass: UInt32,
    group: UInt64?, mmio: [MmioAperture], wiredInterrupts: UInt16, powerStates: UInt8,
    wakeCapable: Bool
  ) {
    self.location = location
    self.parent = parent
    self.stable = stable
    self.identity = identity
    self.deviceClass = deviceClass
    self.group = group
    self.mmio = mmio
    self.wiredInterrupts = wiredInterrupts
    self.powerStates = powerStates
    self.wakeCapable = wakeCapable
  }
}
public struct RegistryNode: Equatable {
  public let id: UInt64, parentID: UInt64, device: HardwareDevice
}
public enum Unplug: Equatable { case orderly, surprise }
public enum RegistryEvent: Equatable {
  case removed(UInt64, Unplug)
  case added(RegistryNode)
}
public enum RegistryDelta: Equatable {
  case denied, transitioning, unchanged
  case snapshot(UInt64, [RegistryNode])
  case changes(UInt64, [RegistryEvent])
}
public struct GroupLease: Equatable, Sendable {
  public let node: UInt64, group: UInt64, process: UInt64, epoch: UInt64

  public init(node: UInt64, group: UInt64, process: UInt64, epoch: UInt64) {
    self.node = node
    self.group = group
    self.process = process
    self.epoch = epoch
  }
}
public protocol GroupTeardown: ~Copyable {
  mutating func maskInterrupts(group: UInt64) -> Bool
  mutating func revokeMaps(group: UInt64) -> Bool
  mutating func retireDma(group: UInt64) -> Bool
  mutating func reset(group: UInt64) -> Bool
}
private struct RegistryPlan {
  let next: [RegistryNode], events: [RegistryEvent], groups: [UInt64], last: UInt64
  var cursor = 0
}
/// Cold path under a single registry lock. No observer, slot operation or
/// assignment may race reconciliation. Stop new hardware DMA on a hotplug
/// notification before taking the snapshot, including every requester alias.
public struct HardwareRegistry: ~Copyable {
  private let limit: Int
  private var nodes: [RegistryNode] = [], slots: [DeviceSlotState] = [],
    events: [RegistryEvent] = []
  private var pending: RegistryPlan?
  private var frozen = false, superseded = false
  private var last: UInt64 = 0, lastSlotEpoch: UInt64 = 0
  public private(set) var revision: UInt64 = 0
  public init?(limit: Int) {
    guard (1...4096).contains(limit) else { return nil }
    self.limit = limit
  }
  /// after == nil requests a snapshot. A lapped consumer resnapshots instead
  /// of silently missing removals. deviceRoot is a kernel-resolved resource.
  public func changes(deviceRoot: Bool, after: UInt64?) -> RegistryDelta {
    guard deviceRoot else { return .denied }
    guard !frozen else { return .transitioning }
    if after == revision { return .unchanged }
    if revision > 0, after == revision - 1 { return .changes(revision, events) }
    return .snapshot(revision, nodes)
  }
  /// Freeze admission on the hardware notification, before enumeration.
  /// If a drain is already in flight, its commit must not thaw admission.
  public mutating func freeze() {
    frozen = true
    if pending != nil { superseded = true }
  }
  /// Input is a complete, parent-first platform snapshot. To represent a
  /// remove/reinsert at the same address with identical hardware, supply its
  /// known disappeared location in replaced. Changes cover the whole group.
  public mutating func stage(
    _ snapshot: [HardwareDevice], replaced: [DeviceLocation] = [], reason: Unplug
  ) -> Bool {
    freeze()
    guard pending == nil, revision < .max, snapshot.count <= limit, replaced.count <= limit else {
      return false
    }
    // Reconciliation is a rare cold path, but it runs under the registry lock
    // that also gates slot operations. Build exact membership and adjacency
    // indexes once rather than scanning the complete snapshot and current
    // registry for every device, parent, alias or descendant. The indexes are
    // local to this transaction; the canonical registry remains its node array.
    var ranges: [DeviceRange] = []
    var seenStable = Set<StableDeviceID>()
    var seenLocations = Set<DeviceLocation>()
    var snapshotIndexByLocation: [DeviceLocation: Int] = [:]
    seenStable.reserveCapacity(snapshot.count)
    seenLocations.reserveCapacity(snapshot.count)
    snapshotIndexByLocation.reserveCapacity(snapshot.count)
    ranges.reserveCapacity(snapshot.count * 2)
    for (snapshotIndex, d) in snapshot.enumerated() {
      guard d.stable.high != 0 || d.stable.low != 0, d.group != 0, d.mmio.count <= 16,
        d.powerStates & ~31 == 0, d.powerStates & DevicePowerState.d0.bit != 0,
        seenStable.insert(d.stable).inserted,
        seenLocations.insert(d.location).inserted,
        d.parent.map({ seenLocations.contains($0) }) ?? true
      else { return false }
      snapshotIndexByLocation[d.location] = snapshotIndex
      for a in d.mmio {
        guard a.range.valid() else { return false }
        ranges.append(a.range)
      }
    }
    ranges.sort { $0.base < $1.base }
    for i in ranges.indices.dropFirst() where ranges[i - 1].overlaps(ranges[i]) { return false }

    let replacedLocations = Set(replaced)
    var existingIndexByLocation: [DeviceLocation: Int] = [:]
    var childrenByParent: [UInt64: [Int]] = [:]
    var membersByGroup: [UInt64: [Int]] = [:]
    existingIndexByLocation.reserveCapacity(nodes.count)
    childrenByParent.reserveCapacity(nodes.count)
    membersByGroup.reserveCapacity(nodes.count)
    for i in nodes.indices {
      existingIndexByLocation[nodes[i].device.location] = i
      if nodes[i].parentID != 0 {
        childrenByParent[nodes[i].parentID, default: []].append(i)
      }
      if let group = nodes[i].device.group {
        membersByGroup[group, default: []].append(i)
      }
    }

    var revoked = [Bool](repeating: false, count: nodes.count)
    var work: [Int] = []
    func mark(_ i: Int) {
      if !revoked[i] {
        revoked[i] = true
        work.append(i)
      }
    }
    for (i, node) in nodes.enumerated() {
      let unchanged = snapshotIndexByLocation[node.device.location].map {
        snapshot[$0] == node.device
      } ?? false
      if replacedLocations.contains(node.device.location) || !unchanged { mark(i) }
    }
    // A newly attached group member changes the isolation boundary even if
    // every old member's individual firmware resources are unchanged. Expand
    // one group at most once: on a large replacement its members otherwise
    // rescan the same membership list once per member, making reconciliation
    // quadratic in the group population even though every duplicate mark is
    // a no-op.
    var boundaryChangedGroups = Set<UInt64>()
    for d in snapshot
    where existingIndexByLocation[d.location].map({ nodes[$0].device == d }) != true {
      if let g = d.group, boundaryChangedGroups.insert(g).inserted,
        let members = membersByGroup[g]
      {
        for i in members { mark(i) }
      }
    }
    var expandedGroups = boundaryChangedGroups
    var cursor = 0
    while cursor < work.count {
      let n = nodes[work[cursor]]
      cursor += 1
      if let children = childrenByParent[n.id] {
        for i in children { mark(i) }
      }
      if let group = n.device.group, expandedGroups.insert(group).inserted,
        let members = membersByGroup[group]
      {
        for i in members { mark(i) }
      }
    }
    var affected: [UInt64] = []
    var affectedGroups = Set<UInt64>()
    var changes: [RegistryEvent] = []
    var next: [RegistryNode] = []
    var nextIDByLocation: [DeviceLocation: UInt64] = [:]
    next.reserveCapacity(snapshot.count)
    nextIDByLocation.reserveCapacity(snapshot.count)
    var serial = last
    for i in nodes.indices.reversed() where revoked[i] {
      let n = nodes[i]
      changes.append(.removed(n.id, reason))
      if let g = n.device.group, affectedGroups.insert(g).inserted { affected.append(g) }
    }
    for d in snapshot {
      if let i = existingIndexByLocation[d.location], nodes[i].device == d, !revoked[i] {
        let preserved = nodes[i]
        next.append(preserved)
        nextIDByLocation[preserved.device.location] = preserved.id
        continue
      }
      guard serial < .max else { return false }
      serial += 1
      let parent = d.parent.flatMap { nextIDByLocation[$0] }
      let n = RegistryNode(id: serial, parentID: parent ?? 0, device: d)
      next.append(n)
      nextIDByLocation[d.location] = n.id
      changes.append(.added(n))
    }
    pending = RegistryPlan(next: next, events: changes, groups: affected, last: serial)
    return true
  }
  /// A failed drain keeps the transaction and all old mappings quarantined.
  /// Do not unmask/enable new requesters until the new slot is assigned.
  public mutating func commit<P: GroupTeardown & ~Copyable>(_ provider: inout P) -> Bool {
    guard var plan = pending else { return false }
    let survivingGroups = Set(plan.next.compactMap { $0.device.group })
    while plan.cursor < plan.groups.count {
      let g = plan.groups[plan.cursor]
      if let i = slots.firstIndex(where: { $0.group == g }) {
        guard
          slots[i].revoke(
            !survivingGroups.contains(g),
            { provider.maskInterrupts(group: g) }, { provider.revokeMaps(group: g) },
            { provider.retireDma(group: g) }, { provider.reset(group: g) })
        else {
          pending = plan
          return false
        }
        slots.remove(at: i)
      }
      plan.cursor += 1
    }
    pending = nil
    frozen = superseded
    superseded = false
    if !plan.events.isEmpty {
      last = plan.last
      nodes = plan.next
      events = plan.events
      revision += 1
    }
    return true
  }
  public mutating func assign(
    deviceRoot: Bool, node: UInt64, process: UInt64, isolate: (UInt64, UInt64) -> Bool
  ) -> GroupLease? {
    guard deviceRoot, !frozen, lastSlotEpoch < .max,
      let g = nodes.first(where: { $0.id == node })?.device.group
    else { return nil }
    let i = slots.firstIndex(where: { $0.group == g })
    var slot = i.map { slots[$0] } ?? DeviceSlotState(group: g)
    guard slot.phase == .vacant else { return nil }
    // Reconciliation can delete a group's old slot. Its DMA, interrupt and
    // driver records can outlive it; never recycle their epoch on hotplug.
    slot.epoch = lastSlotEpoch
    guard slot.assign(deviceRoot, process, isolate) else { return nil }
    lastSlotEpoch = slot.epoch
    if let i { slots[i] = slot } else { slots.append(slot) }
    return GroupLease(node: node, group: g, process: process, epoch: slot.epoch)
  }
  public func permits(_ lease: GroupLease, process: UInt64, node: UInt64) -> Bool {
    activeSlot(lease, process: process, node: node) != nil
  }

  /// Read one node under the registry lock. The boot-local identifier is not
  /// authority; callers still validate their resource lease separately.
  public func node(_ id: UInt64) -> RegistryNode? {
    nodes.first { $0.id == id }
  }

  /// Bind once when publishing the range handle; aperture geometry comes from
  /// enumeration, not the driver's designation list. The registry owner keeps
  /// the binding until its group has finished the CPU mapping teardown phase.
  public func bindDoorbellRange(
    _ range: UnsafePointer<ObjectHeader>, lease: GroupLease, node: UInt64, apertureIndex: Int,
    pageBytes: UInt64, designated: UnsafeMutableBufferPointer<DoorbellPage>
  ) -> RegisteredDoorbellRange? {
    guard let slot = activeSlot(lease, process: lease.process, node: node),
      let apertures = nodes.first(where: { $0.id == node })?.device.mmio,
      apertures.indices.contains(apertureIndex),
      let mappings = DoorbellMappings(
        range: range, slot: slot,
        aperture: apertures[apertureIndex].range, pageBytes: pageBytes, pages: designated)
    else { return nil }
    return RegisteredDoorbellRange(lease: lease, node: node, mappings: consume mappings)
  }
  public func activeSlot(_ lease: GroupLease, process: UInt64, node: UInt64) -> DeviceSlotState? {
    guard !frozen, process == lease.process,
      nodes.contains(where: { $0.id == lease.node && $0.device.group == lease.group }),
      nodes.contains(where: { $0.id == node && $0.device.group == lease.group })
    else { return nil }
    return slots.first { $0.group == lease.group && $0.owns(process, lease.epoch) }
  }
  public mutating func revoke<P: GroupTeardown & ~Copyable>(
    _ lease: GroupLease, deviceRoot: Bool, provider: inout P
  ) -> Bool {
    guard deviceRoot, pending == nil,
      nodes.contains(where: { $0.id == lease.node && $0.device.group == lease.group }),
      let i = slots.firstIndex(where: {
        $0.group == lease.group && $0.epoch == lease.epoch && $0.owner == lease.process
      })
    else { return false }
    let g = lease.group
    return slots[i].revoke(
      false, { provider.maskInterrupts(group: g) }, { provider.revokeMaps(group: g) },
      { provider.retireDma(group: g) }, { provider.reset(group: g) })
  }
}
