import TarwinObject

/// Physical locations and resources are supplied by trusted platform enumeration,
/// never by a driver or its match dictionary. A location is not a capability.
public enum DeviceLocation: Equatable, Hashable, Sendable {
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

/// The register and memory apertures of one device, held inline: a registry
/// node is a fixed-size value and publishing one never allocates. A device has
/// at most `capacity` apertures; a description with more is not representable
/// and is refused when the snapshot is staged.
public struct MmioApertureList: Equatable {
  public static let capacity = 16
  private var storage = InlineArray<16, MmioAperture>(
    repeating: MmioAperture(range: DeviceRange(base: 0, length: 0), frameBuffer: false))
  public private(set) var count = 0
  /// An aperture was offered beyond `capacity`. The list keeps the first
  /// sixteen so the value stays well formed, and staging refuses the device.
  public private(set) var overflowed = false

  public init() {}

  /// False, with the list unchanged apart from `overflowed`, when it is full.
  @discardableResult
  public mutating func append(_ aperture: MmioAperture) -> Bool {
    guard count < Self.capacity else {
      overflowed = true
      return false
    }
    storage[count] = aperture
    count += 1
    return true
  }

  public subscript(index: Int) -> MmioAperture {
    precondition(index >= 0 && index < count, "aperture index outside the list")
    return storage[index]
  }

  public static func == (left: MmioApertureList, right: MmioApertureList) -> Bool {
    guard left.count == right.count, left.overflowed == right.overflowed else { return false }
    for i in 0..<left.count where left.storage[i] != right.storage[i] { return false }
    return true
  }
}

/// Firmware's textual match evidence for one hardware node, carried as the
/// exact bytes enumeration decoded. The allocation-free registry never stores
/// this variable-length evidence inside a hardware record; the interpreter
/// carries it beside the inventory and the manager validates it as strict
/// UTF-8 before publishing `acpi.*` or `dt.*` properties.
public enum FirmwareMatchEvidence: Equatable, Sendable {
  /// ACPI `_HID`, `_CID`, `_UID` and `_ADR`. A nil `_HID` is legal for a
  /// device matched only through its compatible identifiers.
  case acpi(hardwareID: [UInt8]?, compatibleIDs: [[UInt8]], uniqueID: [UInt8]?, address: UInt64?)
  /// The canonical device-tree path and complete compatible string list,
  /// most specific first.
  case deviceTree(path: [UInt8], compatibleIDs: [[UInt8]])
}

public struct HardwareDevice: Equatable {
  public let location: DeviceLocation, parent: DeviceLocation?, stable: StableDeviceID
  public let identity: UInt64, deviceClass: UInt32, revision: UInt8, group: UInt64?
  public let mmio: MmioApertureList
  public let wiredInterrupts: UInt16, powerStates: UInt8, wakeCapable: Bool
  public init(
    location: DeviceLocation, parent: DeviceLocation?, stable: StableDeviceID, identity: UInt64,
    deviceClass: UInt32, revision: UInt8 = 0,
    group: UInt64?, mmio: MmioApertureList, wiredInterrupts: UInt16, powerStates: UInt8,
    wakeCapable: Bool
  ) {
    self.location = location
    self.parent = parent
    self.stable = stable
    self.identity = identity
    self.deviceClass = deviceClass
    self.revision = revision
    self.group = group
    self.mmio = mmio
    self.wiredInterrupts = wiredInterrupts
    self.powerStates = powerStates
    self.wakeCapable = wakeCapable
  }
}
public struct RegistryNode: Equatable {
  public let id: UInt64, parentID: UInt64, device: HardwareDevice

  public init(id: UInt64, parentID: UInt64, device: HardwareDevice) {
    self.id = id
    self.parentID = parentID
    self.device = device
  }
}
public enum Unplug: Equatable { case orderly, surprise }
public enum RegistryEvent: Equatable {
  case removed(UInt64, Unplug)
  case added(RegistryNode)
}
/// What a `DeviceRoot` reader is owed. The counted cases are read one record
/// at a time with `snapshotNode(at:)` and `event(at:)` under the same registry
/// lock, so a reader copies exactly the records it has room for.
public enum RegistryChange: Equatable {
  case denied, transitioning, unchanged
  case snapshot(revision: UInt64, nodes: Int)
  case changes(revision: UInt64, events: Int)
}
public protocol GroupTeardown: ~Copyable {
  mutating func maskInterrupts(group: UInt64) -> Bool
  mutating func revokeMaps(group: UInt64) -> Bool
  mutating func retireDma(group: UInt64) -> Bool
  mutating func reset(group: UInt64) -> Bool
}

private struct StoredEvent {
  var id: UInt64
  /// Index of the added node in the node array of the same revision, or -1
  /// for a removal.
  var node: Int32
  var surprise: Bool
}

@inline(__always)
private func hash(_ location: DeviceLocation) -> UInt64 {
  switch location {
  case .pci(let segment, let requester): mix(UInt64(segment) << 16 | UInt64(requester))
  case .firmware(let value): mix(value ^ 0x5a5a_5a5a_a5a5_a5a5)
  }
}
@inline(__always)
private func hash(_ stable: StableDeviceID) -> UInt64 { mix(stable.high ^ mix(stable.low)) }

/// Cold path under a single registry lock. No observer, slot operation or
/// assignment may race reconciliation. Stop new hardware DMA on a hotplug
/// notification before taking the snapshot, including every requester alias.
///
/// The registry never allocates. All of its records and indexes live in one
/// region sized by `storageBytes(limit:)` that the owner hands over at
/// construction, so reconciliation cannot fail for want of memory while
/// admission is frozen, and every lookup — a node by identifier, a group's
/// slot, a location's node — is one probe of an index instead of a walk over
/// the device population.
public struct HardwareRegistry: ~Copyable {
  private let limit: Int
  // Invariant for every pointer below: it addresses the stated number of
  // initialized elements inside the storage region given at construction,
  // which outlives the registry; regions do not overlap; every index used is
  // below the stated count.
  private var nodes: UnsafeMutablePointer<RegistryNode>  // limit; first `nodeCount` live
  private var staged: UnsafeMutablePointer<RegistryNode>  // limit
  private var events: UnsafeMutablePointer<StoredEvent>  // 2 * limit
  private var stagedEvents: UnsafeMutablePointer<StoredEvent>  // 2 * limit
  private let slots: UnsafeMutablePointer<DeviceSlotState>  // limit; first `slotCount` live
  private let byID: IndexTable, byLocation: IndexTable, groupIndex: IndexTable
  private let slotIndex: IndexTable
  private let snapshotIndex: IndexTable, stableIndex: IndexTable, replacedIndex: IndexTable
  private let snapshotGroups: IndexTable
  private let firstChild: UnsafeMutablePointer<Int32>, nextSibling: UnsafeMutablePointer<Int32>
  private let nextInGroup: UnsafeMutablePointer<Int32>, groupHead: UnsafeMutablePointer<Int32>
  private let work: UnsafeMutablePointer<Int32>
  private let groupKey: UnsafeMutablePointer<UInt64>, affected: UnsafeMutablePointer<UInt64>
  private let groupExpanded: UnsafeMutablePointer<Bool>, revoked: UnsafeMutablePointer<Bool>
  private let affectedSurvives: UnsafeMutablePointer<Bool>
  private let rangeKeys: UnsafeMutablePointer<UInt32>  // 16 * limit
  private let ownedStorage: UnsafeMutableRawPointer?

  private var nodeCount = 0, eventCount = 0, slotCount = 0, groupCount = 0
  private var pending = false
  private var stagedCount = 0, stagedEventCount = 0, affectedCount = 0, cursor = 0
  private var stagedLast: UInt64 = 0
  private var frozen = false, superseded = false
  private var last: UInt64 = 0, lastSlotEpoch: UInt64 = 0
  public private(set) var revision: UInt64 = 0

  public static let maximumLimit = 4096

  private static func tableSlots(_ limit: Int) -> Int {
    var size = 4
    while size < limit * 2 { size <<= 1 }
    return size
  }

  /// Bytes of storage a registry of `limit` devices needs, aligned to 16.
  public static func storageBytes(limit: Int) -> Int? {
    guard (1...maximumLimit).contains(limit) else { return nil }
    func round(_ n: Int) -> Int { (n + 15) & ~15 }
    var total = 0
    total += round(MemoryLayout<RegistryNode>.stride * limit) * 2
    total += round(MemoryLayout<StoredEvent>.stride * limit * 2) * 2
    total += round(MemoryLayout<DeviceSlotState>.stride * limit)
    total += round(MemoryLayout<Int32>.stride * tableSlots(limit)) * 8
    total += round(MemoryLayout<Int32>.stride * limit) * 5
    total += round(MemoryLayout<UInt64>.stride * limit) * 2
    total += round(MemoryLayout<Bool>.stride * limit) * 3
    total += round(MemoryLayout<UInt32>.stride * limit * MmioApertureList.capacity)
    return total
  }

  /// `storage` is exclusively the registry's from here on: at least
  /// `storageBytes(limit:)` bytes at a 16-byte aligned address, kept mapped
  /// and untouched by anyone else for as long as the registry exists.
  public init?(limit: Int, storage: UnsafeMutableRawBufferPointer) {
    self.init(limit: limit, storage: storage, owned: nil)
  }

  private init?(
    limit: Int, storage: UnsafeMutableRawBufferPointer, owned: UnsafeMutableRawPointer?
  ) {
    guard let bytes = Self.storageBytes(limit: limit), let base = storage.baseAddress,
      storage.count >= bytes, UInt(bitPattern: base) & 15 == 0
    else { return nil }
    self.limit = limit
    var offset = 0
    // Invariant: each carve stays inside `storage` because the sizes summed
    // here are exactly the ones `storageBytes` summed; each region is bound
    // and fully initialized before first use, and each is 16-byte aligned,
    // which satisfies every element type stored.
    func carve<T>(_ type: T.Type, _ count: Int, _ value: T) -> UnsafeMutablePointer<T> {
      let pointer = (base + offset).bindMemory(to: T.self, capacity: count)
      pointer.initialize(repeating: value, count: count)
      offset += (MemoryLayout<T>.stride * count + 15) & ~15
      return pointer
    }
    let blankDevice = HardwareDevice(
      location: .firmware(0), parent: nil, stable: StableDeviceID(high: 0, low: 0), identity: 0,
      deviceClass: 0, group: nil, mmio: MmioApertureList(), wiredInterrupts: 0, powerStates: 0,
      wakeCapable: false)
    let blankNode = RegistryNode(id: 0, parentID: 0, device: blankDevice)
    let blankEvent = StoredEvent(id: 0, node: -1, surprise: false)
    let tableSlots = Self.tableSlots(limit)
    func table() -> IndexTable {
      IndexTable(slots: carve(Int32.self, tableSlots, -1), mask: tableSlots - 1)
    }
    nodes = carve(RegistryNode.self, limit, blankNode)
    staged = carve(RegistryNode.self, limit, blankNode)
    events = carve(StoredEvent.self, limit * 2, blankEvent)
    stagedEvents = carve(StoredEvent.self, limit * 2, blankEvent)
    slots = carve(DeviceSlotState.self, limit, DeviceSlotState(group: 0))
    byID = table()
    byLocation = table()
    groupIndex = table()
    slotIndex = table()
    snapshotIndex = table()
    stableIndex = table()
    replacedIndex = table()
    snapshotGroups = table()
    firstChild = carve(Int32.self, limit, -1)
    nextSibling = carve(Int32.self, limit, -1)
    nextInGroup = carve(Int32.self, limit, -1)
    groupHead = carve(Int32.self, limit, -1)
    work = carve(Int32.self, limit, 0)
    groupKey = carve(UInt64.self, limit, 0)
    affected = carve(UInt64.self, limit, 0)
    groupExpanded = carve(Bool.self, limit, false)
    revoked = carve(Bool.self, limit, false)
    affectedSurvives = carve(Bool.self, limit, false)
    rangeKeys = carve(UInt32.self, limit * MmioApertureList.capacity, 0)
    ownedStorage = owned
  }

  deinit {
    // Invariant: `ownedStorage` is non-nil only for the hosted constructor,
    // which allocated exactly this region and gave it to no one else.
    ownedStorage?.deallocate()
  }

  // MARK: Indexed lookups

  private func nodeIndex(id: UInt64) -> Int32? {
    guard id != 0 else { return nil }
    return byID.find(mix(id)) { nodes[Int($0)].id == id }
  }
  private func nodeIndex(location: DeviceLocation) -> Int32? {
    byLocation.find(hash(location)) { nodes[Int($0)].device.location == location }
  }
  private func groupEntry(_ group: UInt64) -> Int32? {
    groupIndex.find(mix(group)) { groupKey[Int($0)] == group }
  }
  private func slotEntry(_ group: UInt64) -> Int32? {
    slotIndex.find(mix(group)) { slots[Int($0)].group == group }
  }

  /// Rebuild the indexes over the committed node array. Linear in the device
  /// population, and run only when a reconciliation changed it.
  private mutating func reindex() {
    byID.clear()
    byLocation.clear()
    groupIndex.clear()
    groupCount = 0
    for i in 0..<nodeCount {
      firstChild[i] = -1
      nextSibling[i] = -1
      nextInGroup[i] = -1
    }
    for i in 0..<nodeCount {
      byID.insert(mix(nodes[i].id), Int32(i))
      byLocation.insert(hash(nodes[i].device.location), Int32(i))
    }
    // Walk backwards so each chain, built by pushing at its head, lists its
    // members in ascending node order.
    var i = nodeCount - 1
    while i >= 0 {
      let node = nodes[i]
      if node.parentID != 0, let parent = nodeIndex(id: node.parentID) {
        nextSibling[i] = firstChild[Int(parent)]
        firstChild[Int(parent)] = Int32(i)
      }
      if let group = node.device.group {
        let entry: Int
        if let found = groupEntry(group) {
          entry = Int(found)
        } else {
          entry = groupCount
          groupCount += 1
          groupKey[entry] = group
          groupHead[entry] = -1
          groupIndex.insert(mix(group), Int32(entry))
        }
        nextInGroup[i] = groupHead[entry]
        groupHead[entry] = Int32(i)
      }
      i -= 1
    }
  }

  // MARK: Reading

  /// after == nil requests a snapshot. A lapped consumer resnapshots instead
  /// of silently missing removals. deviceRoot is a kernel-resolved resource.
  public func change(deviceRoot: Bool, after: UInt64?) -> RegistryChange {
    guard deviceRoot else { return .denied }
    guard !frozen else { return .transitioning }
    if after == revision { return .unchanged }
    if revision > 0, after == revision - 1 {
      return .changes(revision: revision, events: eventCount)
    }
    return .snapshot(revision: revision, nodes: nodeCount)
  }

  /// One node of the current revision's parent-first snapshot.
  public func snapshotNode(at index: Int) -> RegistryNode? {
    guard index >= 0, index < nodeCount else { return nil }
    return nodes[index]
  }

  /// One event of the step from the previous revision to the current one:
  /// removals leaf first, then additions parent first.
  public func event(at index: Int) -> RegistryEvent? {
    guard index >= 0, index < eventCount else { return nil }
    let stored = events[index]
    if stored.node < 0 { return .removed(stored.id, stored.surprise ? .surprise : .orderly) }
    return .added(nodes[Int(stored.node)])
  }

  /// Freeze admission on the hardware notification, before enumeration.
  /// If a drain is already in flight, its commit must not thaw admission.
  public mutating func freeze() {
    frozen = true
    if pending { superseded = true }
  }

  // MARK: Reconciliation

  private func rangeBase(_ snapshot: UnsafeBufferPointer<HardwareDevice>, _ key: UInt32) -> UInt64 {
    snapshot[Int(key >> 4)].mmio[Int(key & 15)].range.base
  }

  /// In-place heap sort of the first `count` aperture keys by base address.
  private func sortRanges(_ snapshot: UnsafeBufferPointer<HardwareDevice>, count: Int) {
    func sift(_ start: Int, _ end: Int) {
      var root = start
      while true {
        var child = root * 2 + 1
        if child >= end { return }
        if child + 1 < end,
          rangeBase(snapshot, rangeKeys[child]) < rangeBase(snapshot, rangeKeys[child + 1])
        {
          child += 1
        }
        if rangeBase(snapshot, rangeKeys[root]) >= rangeBase(snapshot, rangeKeys[child]) { return }
        let moved = rangeKeys[root]
        rangeKeys[root] = rangeKeys[child]
        rangeKeys[child] = moved
        root = child
      }
    }
    var start = count / 2
    while start > 0 {
      start -= 1
      sift(start, count)
    }
    var end = count
    while end > 1 {
      end -= 1
      let moved = rangeKeys[0]
      rangeKeys[0] = rangeKeys[end]
      rangeKeys[end] = moved
      sift(0, end)
    }
  }

  /// Input is a complete, parent-first platform snapshot. To represent a
  /// remove/reinsert at the same address with identical hardware, supply its
  /// known disappeared location in replaced. Changes cover the whole group.
  ///
  /// The work is linear in the snapshot and the current population (plus the
  /// sort of the snapshot's apertures): membership and adjacency come from
  /// the registry's indexes, never from a scan per device.
  public mutating func stage(
    _ snapshot: UnsafeBufferPointer<HardwareDevice>,
    replaced: UnsafeBufferPointer<DeviceLocation>, reason: Unplug
  ) -> Bool {
    freeze()
    // `UInt64.max` is the DeviceRoot wire's snapshot-request sentinel, never
    // a revision a reader can have consumed.
    guard !pending, revision < .max - 1, snapshot.count <= limit, replaced.count <= limit else {
      return false
    }
    snapshotIndex.clear()
    stableIndex.clear()
    snapshotGroups.clear()
    var rangeCount = 0
    for index in 0..<snapshot.count {
      let d = snapshot[index]
      guard d.stable.high != 0 || d.stable.low != 0, d.group != 0, !d.mmio.overflowed,
        d.powerStates & ~31 == 0, d.powerStates & DevicePowerState.d0.bit != 0,
        stableIndex.find(hash(d.stable), { snapshot[Int($0)].stable == d.stable }) == nil,
        snapshotIndex.find(hash(d.location), { snapshot[Int($0)].location == d.location }) == nil
      else { return false }
      if let parent = d.parent {
        guard snapshotIndex.find(hash(parent), { snapshot[Int($0)].location == parent }) != nil
        else { return false }
      }
      stableIndex.insert(hash(d.stable), Int32(index))
      snapshotIndex.insert(hash(d.location), Int32(index))
      if let group = d.group,
        snapshotGroups.find(mix(group), { snapshot[Int($0)].group == group }) == nil
      {
        snapshotGroups.insert(mix(group), Int32(index))
      }
      for a in 0..<d.mmio.count {
        guard d.mmio[a].range.valid() else { return false }
        rangeKeys[rangeCount] = UInt32(index) << 4 | UInt32(a)
        rangeCount += 1
      }
    }
    sortRanges(snapshot, count: rangeCount)
    if rangeCount > 1 {
      for i in 1..<rangeCount {
        let before = rangeKeys[i - 1], after = rangeKeys[i]
        let left = snapshot[Int(before >> 4)].mmio[Int(before & 15)].range
        let right = snapshot[Int(after >> 4)].mmio[Int(after & 15)].range
        if left.overlaps(right) { return false }
      }
    }

    replacedIndex.clear()
    for index in 0..<replaced.count {
      let location = replaced[index]
      if replacedIndex.find(hash(location), { replaced[Int($0)] == location }) == nil {
        replacedIndex.insert(hash(location), Int32(index))
      }
    }
    func snapshotDevice(at location: DeviceLocation) -> Int32? {
      snapshotIndex.find(hash(location)) { snapshot[Int($0)].location == location }
    }

    for i in 0..<nodeCount { revoked[i] = false }
    for i in 0..<groupCount { groupExpanded[i] = false }
    var queued = 0
    func mark(_ i: Int) {
      if !revoked[i] {
        revoked[i] = true
        work[queued] = Int32(i)
        queued += 1
      }
    }
    func markGroup(_ group: UInt64) {
      // Expand one group at most once, however many of its members ask.
      guard let entry = groupEntry(group), !groupExpanded[Int(entry)] else { return }
      groupExpanded[Int(entry)] = true
      var member = groupHead[Int(entry)]
      while member >= 0 {
        mark(Int(member))
        member = nextInGroup[Int(member)]
      }
    }
    for i in 0..<nodeCount {
      let location = nodes[i].device.location
      let unchanged = snapshotDevice(at: location).map { snapshot[Int($0)] == nodes[i].device }
        ?? false
      let isReplaced =
        replacedIndex.find(hash(location), { replaced[Int($0)] == location }) != nil
      if isReplaced || !unchanged { mark(i) }
    }
    // A newly attached group member changes the isolation boundary even if
    // every old member's individual firmware resources are unchanged.
    for index in 0..<snapshot.count {
      let d = snapshot[index]
      let same = nodeIndex(location: d.location).map { nodes[Int($0)].device == d } ?? false
      if !same, let group = d.group { markGroup(group) }
    }
    var visited = 0
    while visited < queued {
      let i = Int(work[visited])
      visited += 1
      var child = firstChild[i]
      while child >= 0 {
        mark(Int(child))
        child = nextSibling[Int(child)]
      }
      if let group = nodes[i].device.group { markGroup(group) }
    }

    // Removals leaf first: the node array is parent first, so walk it back.
    // `groupExpanded` is reused as "already listed as affected": every group
    // of a revoked node was expanded above.
    var eventTotal = 0
    var affectedTotal = 0
    var i = nodeCount - 1
    while i >= 0 {
      if revoked[i] {
        stagedEvents[eventTotal] = StoredEvent(
          id: nodes[i].id, node: -1, surprise: reason == .surprise)
        eventTotal += 1
        if let group = nodes[i].device.group, let entry = groupEntry(group),
          groupExpanded[Int(entry)]
        {
          groupExpanded[Int(entry)] = false
          affected[affectedTotal] = group
          affectedSurvives[affectedTotal] =
            snapshotGroups.find(mix(group), { snapshot[Int($0)].group == group }) != nil
          affectedTotal += 1
        }
      }
      i -= 1
    }
    var serial = last
    for index in 0..<snapshot.count {
      let d = snapshot[index]
      if let existing = nodeIndex(location: d.location), nodes[Int(existing)].device == d,
        !revoked[Int(existing)]
      {
        staged[index] = nodes[Int(existing)]
        continue
      }
      guard serial < .max else { return false }
      serial += 1
      // A parent precedes its children, so its staged record already exists.
      let parent = d.parent.flatMap { snapshotDevice(at: $0) }.map { staged[Int($0)].id }
      staged[index] = RegistryNode(id: serial, parentID: parent ?? 0, device: d)
      stagedEvents[eventTotal] = StoredEvent(id: serial, node: Int32(index), surprise: false)
      eventTotal += 1
    }
    stagedCount = snapshot.count
    stagedEventCount = eventTotal
    affectedCount = affectedTotal
    stagedLast = serial
    cursor = 0
    pending = true
    return true
  }

  private mutating func removeSlot(at index: Int) {
    let group = slots[index].group
    slotIndex.remove(mix(group), Int32(index)) { mix(slots[Int($0)].group) }
    let lastIndex = slotCount - 1
    if index != lastIndex {
      slots[index] = slots[lastIndex]
      slotIndex.rename(mix(slots[index].group), from: Int32(lastIndex), to: Int32(index))
    }
    slotCount -= 1
  }

  /// A failed drain keeps the transaction and all old mappings quarantined.
  /// Do not unmask/enable new requesters until the new slot is assigned.
  /// `revoked` runs once for each group whose assigned lease completely
  /// finished the mandatory teardown order in this transaction, before the
  /// cursor advances; it is synchronous, non-escaping and constant-work.
  public mutating func commit<P: GroupTeardown & ~Copyable>(
    _ provider: inout P, revoked: (UInt64) -> Void = { _ in }
  ) -> Bool {
    guard pending else { return false }
    while cursor < affectedCount {
      let g = affected[cursor]
      if let entry = slotEntry(g) {
        let i = Int(entry)
        guard
          slots[i].revoke(
            !affectedSurvives[cursor],
            { provider.maskInterrupts(group: g) }, { provider.revokeMaps(group: g) },
            { provider.retireDma(group: g) }, { provider.reset(group: g) })
        else { return false }
        removeSlot(at: i)
        revoked(g)
      }
      cursor += 1
    }
    pending = false
    frozen = superseded
    superseded = false
    if stagedEventCount != 0 {
      last = stagedLast
      let oldNodes = nodes
      nodes = staged
      staged = oldNodes
      nodeCount = stagedCount
      let oldEvents = events
      events = stagedEvents
      stagedEvents = oldEvents
      eventCount = stagedEventCount
      revision += 1
      reindex()
    }
    return true
  }

  // MARK: Slots

  public mutating func assign(
    deviceRoot: Bool, node: UInt64, process: UInt64, isolate: (UInt64, UInt64) -> Bool
  ) -> GroupLease? {
    guard deviceRoot, !frozen, lastSlotEpoch < .max, let index = nodeIndex(id: node),
      let g = nodes[Int(index)].device.group
    else { return nil }
    let existing = slotEntry(g)
    guard existing != nil || slotCount < limit else { return nil }
    var slot = existing.map { slots[Int($0)] } ?? DeviceSlotState(group: g)
    guard slot.phase == .vacant else { return nil }
    // Reconciliation can delete a group's old slot. Its DMA, interrupt and
    // driver records can outlive it; never recycle their epoch on hotplug.
    slot.epoch = lastSlotEpoch
    guard slot.assign(deviceRoot, process, isolate) else { return nil }
    lastSlotEpoch = slot.epoch
    if let existing {
      slots[Int(existing)] = slot
    } else {
      slots[slotCount] = slot
      slotIndex.insert(mix(g), Int32(slotCount))
      slotCount += 1
    }
    return GroupLease(node: node, group: g, process: process, epoch: slot.epoch)
  }
  public func permits(_ lease: GroupLease, process: UInt64, node: UInt64) -> Bool {
    activeSlot(lease, process: process, node: node) != nil
  }

  /// Read one node under the registry lock. The boot-local identifier is not
  /// authority; callers still validate their resource lease separately.
  public func node(_ id: UInt64) -> RegistryNode? {
    nodeIndex(id: id).map { nodes[Int($0)] }
  }

  /// Bind once when publishing the range handle; aperture geometry comes from
  /// enumeration, not the driver's designation list. The registry owner keeps
  /// the binding until its group has finished the CPU mapping teardown phase.
  public func bindDoorbellRange(
    _ range: UnsafePointer<ObjectHeader>, lease: GroupLease, node: UInt64, apertureIndex: Int,
    pageBytes: UInt64, designated: UnsafeMutableBufferPointer<DoorbellPage>
  ) -> RegisteredDoorbellRange? {
    guard let slot = activeSlot(lease, process: lease.process, node: node),
      let index = nodeIndex(id: node)
    else { return nil }
    let apertures = nodes[Int(index)].device.mmio
    guard apertureIndex >= 0, apertureIndex < apertures.count,
      let mappings = DoorbellMappings(
        range: range, slot: slot,
        aperture: apertures[apertureIndex].range, pageBytes: pageBytes, pages: designated)
    else { return nil }
    return RegisteredDoorbellRange(lease: lease, node: node, mappings: consume mappings)
  }
  private func inGroup(_ node: UInt64, _ group: UInt64) -> Bool {
    nodeIndex(id: node).map { nodes[Int($0)].device.group == group } ?? false
  }
  public func activeSlot(_ lease: GroupLease, process: UInt64, node: UInt64) -> DeviceSlotState? {
    guard !frozen, process == lease.process, inGroup(lease.node, lease.group),
      inGroup(node, lease.group), let entry = slotEntry(lease.group),
      slots[Int(entry)].owns(process, lease.epoch)
    else { return nil }
    return slots[Int(entry)]
  }
  /// True while `lease` is still the assignment of its group, in any phase
  /// of its teardown and also while a reconciliation is staged. Once it is
  /// false nothing is left for `revoke` to do: the group was revoked to the
  /// end, reassigned, or left the machine and was torn down by `commit`.
  public func holds(_ lease: GroupLease) -> Bool {
    guard lease.process != 0, let entry = slotEntry(lease.group) else { return false }
    return slots[Int(entry)].epoch == lease.epoch && slots[Int(entry)].owner == lease.process
  }
  public mutating func revoke<P: GroupTeardown & ~Copyable>(
    _ lease: GroupLease, deviceRoot: Bool, provider: inout P
  ) -> Bool {
    guard deviceRoot, !pending, inGroup(lease.node, lease.group),
      let entry = slotEntry(lease.group), slots[Int(entry)].epoch == lease.epoch,
      slots[Int(entry)].owner == lease.process
    else { return false }
    let g = lease.group
    return slots[Int(entry)].revoke(
      false, { provider.maskInterrupts(group: g) }, { provider.revokeMaps(group: g) },
      { provider.retireDma(group: g) }, { provider.reset(group: g) })
  }
}

#if !hasFeature(Embedded)
  // Hosted conveniences for tools and tests, which describe machines with
  // Swift arrays. They own nothing the kernel build contains: each one calls
  // the allocation-free entry point above.
  extension MmioApertureList: RandomAccessCollection {
    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    public init(_ apertures: [MmioAperture]) {
      self.init()
      for aperture in apertures { append(aperture) }
    }
  }
  extension HardwareDevice {
    public init(
      location: DeviceLocation, parent: DeviceLocation?, stable: StableDeviceID, identity: UInt64,
      deviceClass: UInt32, revision: UInt8 = 0,
      group: UInt64?, mmio: [MmioAperture], wiredInterrupts: UInt16, powerStates: UInt8,
      wakeCapable: Bool
    ) {
      self.init(
        location: location, parent: parent, stable: stable, identity: identity,
        deviceClass: deviceClass, revision: revision, group: group, mmio: MmioApertureList(mmio),
        wiredInterrupts: wiredInterrupts, powerStates: powerStates, wakeCapable: wakeCapable)
    }
  }
  public enum RegistryDelta: Equatable {
    case denied, transitioning, unchanged
    case snapshot(UInt64, [RegistryNode])
    case changes(UInt64, [RegistryEvent])
  }
  extension HardwareRegistry {
    /// A registry over storage it allocates and frees itself.
    public init?(limit: Int) {
      guard let bytes = Self.storageBytes(limit: limit) else { return nil }
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16)
      self.init(limit: limit, storage: storage, owned: storage.baseAddress)
    }

    public func changes(deviceRoot: Bool, after: UInt64?) -> RegistryDelta {
      switch change(deviceRoot: deviceRoot, after: after) {
      case .denied: .denied
      case .transitioning: .transitioning
      case .unchanged: .unchanged
      case .snapshot(let revision, let count):
        .snapshot(revision, (0..<count).compactMap { snapshotNode(at: $0) })
      case .changes(let revision, let count):
        .changes(revision, (0..<count).compactMap { event(at: $0) })
      }
    }

    public mutating func stage(
      _ snapshot: [HardwareDevice], replaced: [DeviceLocation] = [], reason: Unplug
    ) -> Bool {
      snapshot.withUnsafeBufferPointer { devices in
        replaced.withUnsafeBufferPointer { locations in
          stage(devices, replaced: locations, reason: reason)
        }
      }
    }
  }
#endif
