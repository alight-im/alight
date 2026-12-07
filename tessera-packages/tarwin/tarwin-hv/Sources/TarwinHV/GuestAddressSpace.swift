import TarwinMM

// §23.2/§23.3 guest physical address-space ownership. `GuestExtent` is the
// lifecycle of one backing pinning; this type is the fixed-memory index that
// makes a virtual machine an address space of many such extents rather than
// a single slot. Its radix lookup depth is fixed, so finding a page never
// scans unrelated mappings or machine history.

public enum GuestAddressSpaceMapOutcome: Equatable, Sendable {
  case mapped
  case invalid
  case overlap
  case capacity
  case backingRefused
  case corrupt
}

public enum GuestAddressSpaceUnmapOutcome: Equatable, Sendable {
  case unmapped
  case invalid
  case notFound
  case failed
  case corrupt
}

public enum GuestAddressSpaceAsyncUnmapOutcome: Equatable, Sendable {
  case complete
  case pending
  case busy
  case invalid
  case notFound
  case failed
  case corrupt
}

public enum GuestAddressSpaceMutationOutcome: Equatable, Sendable {
  case applied
  case absent
  case failed
  case corrupt
}

/// Write-trap metadata for one guest page. `trapped` means the architectural
/// translation is read-only because software dirty tracking owns the first
/// write; it says nothing about the guest's original permission, which remains
/// read/write in the backing extent.
public enum GuestPageWriteTrapLookup: Equatable, Sendable {
  case empty
  case untrapped
  case trapped
  case corrupt
}

/// Result of consuming one classified stage-two write fault against a
/// page-granular write trap. `.dirtyLogRefused` is backpressure, not loss:
/// the architectural trap and dirty information both remain in place.
public enum GuestAddressSpaceWriteRetryOutcome: Equatable, Sendable {
  case writeAllowed
  case absent
  case notTrapped
  case dirtyLogRefused
  case changeFailed
  case failed
  case corrupt
}

/// One decoded mapping lookup. The slot is stable only while the mapping is
/// live; it is diagnostic ownership evidence, not a userspace capability.
public struct GuestMappingLocation: Equatable, Sendable {
  public let slot: Int
  public let start: UInt64
  public let size: UInt64
  public let permissions: UInt64
  public let writeTrapped: Bool
  /// Exact backing lifecycle. Detached or invalidated occupancy is retirement
  /// quarantine, not permission to treat the backing as reusable memory.
  public let phase: ExtentPhase
}

public enum GuestMappingLookup: Equatable, Sendable {
  case empty
  case occupied(GuestMappingLocation)
  case corrupt
}

/// A fixed-capacity radix index of a virtual machine's guest physical pages.
///
/// The caller supplies two pieces of pinned memory: word storage for radix
/// nodes and an array of initially empty `GuestExtent` values. The first 512
/// words are the root node; every other node is allocated only when a
/// mapping needs it and recycled when it becomes empty. Five nine-bit levels
/// cover every page number representable below the 52-bit stage-two ceiling.
/// A lookup is therefore exactly five memory indirections however many
/// unrelated extents the machine has. Memory for metadata is machine-owned
/// and never comes from a heap allocation in the kernel profile.
///
/// Publication ordering is exact. Metadata insertion, backing pinning and
/// stage-two installation all occur on the serialized VM address-space lane.
/// If backing admission fails after metadata insertion, every inserted leaf
/// is rolled back before the call answers; if rollback itself is impossible
/// the table becomes corrupt and refuses further mutation rather than
/// guessing which pages name the backing. Unmap is exact-extent retirement:
/// a memory object's pin cannot be partially released, so a partial range is
/// `notFound` rather than a destructive split the backing contract cannot
/// represent.
///
/// For a confidential machine the optional geometry admits ordinary stage-two
/// mappings only in the shared upper half. Private memory belongs to
/// `ConfidentialGuestMachine` donation and measurement. This boundary stops a
/// host-controlled mapping from bypassing private-frame ownership or becoming
/// half confidential and half shared.
public struct GuestAddressSpace {
  public static let nodeSlots = 512
  public static let levels = 5
  /// Leaf metadata bit. Leaf values otherwise remain small positive extent
  /// slots, so this bit never collides with a valid slot encoding.
  private static let writeTrapBit: UInt64 = 1 << 63

  private let nodes: UnsafeMutableBufferPointer<UInt64>
  private let extents: UnsafeMutableBufferPointer<GuestExtent>
  public let pageSize: UInt64
  public let pageShift: UInt64
  public let addressBits: UInt64
  public let confidentialGeometry: ConfidentialGuestGeometry?
  private var allocatedNodes: Int
  private var freeNodes: UInt64
  private var freeNodeCount: Int
  /// Encoded head (slot + 1) of the intrusive fixed-capacity free-extent list.
  /// While an extent is empty its otherwise unused `pin` word is the encoded
  /// next link. This keeps slot allocation constant-time rather than a scan
  /// whose cost depends on machine-owned capacity.
  private var freeExtentSlots: UInt64
  private var freeExtentCount: Int
  public private(set) var liveMappingCount = 0
  public private(set) var corrupt = false

  public var addressLimit: UInt64 { UInt64(1) << addressBits }
  public var extentCapacity: Int { extents.count }
  public var allocatedNodeCount: Int { allocatedNodes - freeNodeCount }

  // Invariant: `radixStorage` and `extentStorage` remain pinned and exclusively
  // accessed on the caller's serialized virtual-machine address-space lane.
  public init?(
    radixStorage: UnsafeMutableBufferPointer<UInt64>,
    extentStorage: UnsafeMutableBufferPointer<GuestExtent>,
    pageSize: UInt64,
    addressBits: UInt64,
    confidentialGeometry: ConfidentialGuestGeometry? = nil
  ) {
    guard radixStorage.count >= Self.nodeSlots,
      !extentStorage.isEmpty,
      pageSize == 4096 || pageSize == 16384,
      addressBits >= 32 && addressBits <= 52
    else { return nil }
    if let geometry = confidentialGeometry {
      guard geometry.pageBytes == pageSize, geometry.addressBits == addressBits
      else { return nil }
    }
    for index in extentStorage.indices where extentStorage[index].phase != .empty {
      return nil
    }
    nodes = radixStorage
    extents = extentStorage
    self.pageSize = pageSize
    pageShift = pageSize == 4096 ? 12 : 14
    self.addressBits = addressBits
    self.confidentialGeometry = confidentialGeometry
    allocatedNodes = 1
    freeNodes = 0
    freeNodeCount = 0
    freeExtentSlots = 1
    freeExtentCount = extentStorage.count
    for index in extentStorage.indices {
      extentStorage[index].pin =
        index + 1 < extentStorage.count ? UInt64(index + 2) : 0
    }
    for index in 0..<Self.nodeSlots { radixStorage[index] = 0 }
  }

  private func nodeBase(_ node: Int) -> Int { node * Self.nodeSlots }

  private func childIndex(_ encoded: UInt64) -> Int? {
    guard encoded != 0, encoded <= UInt64(allocatedNodes) else { return nil }
    let index = Int(encoded - 1)
    return index > 0 && index < allocatedNodes ? index : nil
  }

  private func zeroNode(_ node: Int) {
    let base = nodeBase(node)
    for index in 0..<Self.nodeSlots { nodes[base + index] = 0 }
  }

  private mutating func allocateNode() -> Int? {
    let node: Int
    if freeNodes != 0 {
      guard freeNodeCount > 0, freeNodes <= UInt64(allocatedNodes) else {
        corrupt = true
        return nil
      }
      node = Int(freeNodes - 1)
      guard node > 0 && node < allocatedNodes else {
        corrupt = true
        return nil
      }
      let next = nodes[nodeBase(node)]
      guard next == 0 || next <= UInt64(allocatedNodes),
        (freeNodeCount == 1) == (next == 0)
      else {
        corrupt = true
        return nil
      }
      freeNodes = next
      freeNodeCount -= 1
    } else {
      guard freeNodeCount == 0 else {
        corrupt = true
        return nil
      }
      guard allocatedNodes < nodes.count / Self.nodeSlots else { return nil }
      node = allocatedNodes
      allocatedNodes += 1
    }
    zeroNode(node)
    return node
  }

  private mutating func deallocateNode(_ node: Int) {
    guard node > 0 && node < allocatedNodes else { return }
    zeroNode(node)
    nodes[nodeBase(node)] = freeNodes
    freeNodes = UInt64(node + 1)
    freeNodeCount += 1
  }

  private func pageKey(_ address: UInt64) -> UInt64? {
    guard address < addressLimit else { return nil }
    let key = address >> pageShift
    return key >> 45 == 0 ? key : nil
  }

  private func slot(_ key: UInt64, level: Int) -> Int {
    Int((key >> UInt64(level * 9)) & UInt64(Self.nodeSlots - 1))
  }

  private enum LeafLookup {
    case empty
    case extent(Int)
    case corrupt
  }

  private enum LeafPosition {
    case empty
    case at(position: Int, extent: Int)
    case corrupt
  }

  /// Locate one leaf word without interpreting its write-trap metadata bit.
  /// Returning the word position lets a serialized mutation update that bit
  /// exactly once rather than walking the fixed path a second time speculatively.
  private func leafPosition(at address: UInt64) -> LeafPosition {
    guard let key = pageKey(address) else { return .empty }
    var node = 0
    var level = Self.levels - 1
    while level > 0 {
      let encoded = nodes[nodeBase(node) + slot(key, level: level)]
      guard encoded != 0 else { return .empty }
      guard let child = childIndex(encoded) else { return .corrupt }
      node = child
      level -= 1
    }
    let position = nodeBase(node) + slot(key, level: 0)
    let raw = nodes[position]
    let encoded = raw & ~Self.writeTrapBit
    guard encoded != 0 else { return raw == 0 ? .empty : .corrupt }
    guard encoded <= UInt64(extents.count) else { return .corrupt }
    return .at(position: position, extent: Int(encoded - 1))
  }

  private func leaf(at address: UInt64) -> LeafLookup {
    switch leafPosition(at: address) {
    case .empty: return .empty
    case .corrupt: return .corrupt
    case .at(_, let extent): return .extent(extent)
    }
  }

  /// Look up the mapping containing the page of `address`. The input need not
  /// be page aligned; the radix index is by page number. Structural corruption
  /// is distinct from absence because reusing the table would be unsafe.
  public func mapping(at address: UInt64) -> GuestMappingLookup {
    switch leaf(at: address) {
    case .empty: return .empty
    case .corrupt: return .corrupt
    case .extent(let slot):
      let extent = extents[slot]
      guard extent.phase != .empty, extent.size != 0,
        address >= extent.start, address - extent.start < extent.size
      else { return .corrupt }
      return .occupied(GuestMappingLocation(
        slot: slot, start: extent.start, size: extent.size,
        permissions: extent.guestPermissions, writeTrapped: extent.writeTrapped,
        phase: extent.phase))
    }
  }

  private enum LeafInsert {
    case inserted
    case occupied
    case capacity
    case corrupt
  }

  /// Roll back nodes allocated by one failed insertion, deepest first. Only
  /// nodes this insertion allocated are removed; an existing path shared with
  /// earlier pages is never part of the recorded chain.
  private mutating func rollbackNodeAllocations(
    count: Int,
    parents: InlineArray<4, Int>,
    parentSlots: InlineArray<4, Int>,
    children: InlineArray<4, Int>
  ) {
    var index = count
    while index > 0 {
      index -= 1
      nodes[nodeBase(parents[index]) + parentSlots[index]] = 0
      deallocateNode(children[index])
    }
  }

  private mutating func insertLeaf(address: UInt64, extentSlot: Int) -> LeafInsert {
    guard address & (pageSize - 1) == 0, let key = pageKey(address),
      extentSlot >= 0, extentSlot < extents.count
    else { return .corrupt }
    var allocationParents = InlineArray<4, Int>(repeating: 0)
    var allocationParentSlots = InlineArray<4, Int>(repeating: 0)
    var allocationChildren = InlineArray<4, Int>(repeating: 0)
    var allocationCount = 0
    var node = 0
    var level = Self.levels - 1
    while level > 0 {
      let selectedSlot = slot(key, level: level)
      let parent = nodeBase(node) + selectedSlot
      let encoded = nodes[parent]
      if encoded == 0 {
        guard let child = allocateNode() else {
          rollbackNodeAllocations(
            count: allocationCount, parents: allocationParents,
            parentSlots: allocationParentSlots, children: allocationChildren)
          return .capacity
        }
        nodes[parent] = UInt64(child + 1)
        allocationParents[allocationCount] = node
        allocationParentSlots[allocationCount] = selectedSlot
        allocationChildren[allocationCount] = child
        allocationCount += 1
        node = child
      } else {
        guard let child = childIndex(encoded) else {
          rollbackNodeAllocations(
            count: allocationCount, parents: allocationParents,
            parentSlots: allocationParentSlots, children: allocationChildren)
          return .corrupt
        }
        node = child
      }
      level -= 1
    }
    let leaf = nodeBase(node) + slot(key, level: 0)
    guard nodes[leaf] == 0 else {
      rollbackNodeAllocations(
        count: allocationCount, parents: allocationParents,
        parentSlots: allocationParentSlots, children: allocationChildren)
      return .occupied
    }
    nodes[leaf] = UInt64(extentSlot + 1)
    return .inserted
  }

  private func nodeIsEmpty(_ node: Int) -> Bool {
    let base = nodeBase(node)
    for index in 0..<Self.nodeSlots where nodes[base + index] != 0 { return false }
    return true
  }

  private mutating func clearLeaf(address: UInt64) -> Bool {
    guard address & (pageSize - 1) == 0, let key = pageKey(address) else { return false }
    var pathNodes = InlineArray<5, Int>(repeating: 0)
    var pathSlots = InlineArray<5, Int>(repeating: 0)
    var node = 0
    var level = Self.levels - 1
    pathNodes[level] = node
    while level > 0 {
      let selected = slot(key, level: level)
      pathSlots[level] = selected
      let encoded = nodes[nodeBase(node) + selected]
      guard encoded != 0, let child = childIndex(encoded) else { return false }
      node = child
      level -= 1
      pathNodes[level] = node
    }
    let leafSlot = slot(key, level: 0)
    pathSlots[0] = leafSlot
    guard nodes[nodeBase(node) + leafSlot] != 0 else { return false }
    nodes[nodeBase(node) + leafSlot] = 0

    var trimLevel = 0
    while trimLevel < Self.levels - 1 {
      let child = pathNodes[trimLevel]
      guard nodeIsEmpty(child) else { break }
      let parent = pathNodes[trimLevel + 1]
      nodes[nodeBase(parent) + pathSlots[trimLevel + 1]] = 0
      deallocateNode(child)
      trimLevel += 1
    }
    return true
  }

  @discardableResult
  private mutating func clearRange(start: UInt64, length: UInt64) -> Bool {
    var cursor = start
    var remaining = length
    while remaining != 0 {
      guard clearLeaf(address: cursor) else { return false }
      cursor &+= pageSize
      remaining &-= pageSize
    }
    return true
  }

  private enum RangePublication {
    case published
    case overlap
    case capacity
    case corrupt
  }

  /// Insert every page leaf of one range. Insertion is rollbackable because
  /// backing admission has not yet happened and the VM lane is serialized:
  /// no other actor can observe the private transient metadata.
  private mutating func publishRange(
    start: UInt64, length: UInt64, extentSlot: Int
  ) -> RangePublication {
    var cursor = start
    var remaining = length
    var insertedBytes: UInt64 = 0
    while remaining != 0 {
      switch insertLeaf(address: cursor, extentSlot: extentSlot) {
      case .inserted:
        insertedBytes &+= pageSize
      case .occupied:
        if insertedBytes != 0 {
          if !clearRange(start: start, length: insertedBytes) { corrupt = true }
        }
        return .overlap
      case .capacity:
        if insertedBytes != 0 {
          if !clearRange(start: start, length: insertedBytes) { corrupt = true }
        }
        return .capacity
      case .corrupt:
        if insertedBytes != 0 {
          if !clearRange(start: start, length: insertedBytes) { corrupt = true }
        }
        corrupt = true
        return .corrupt
      }
      cursor &+= pageSize
      remaining &-= pageSize
    }
    return .published
  }

  private mutating func allocateExtentSlot() -> Int? {
    guard freeExtentSlots != 0 else { return nil }
    guard freeExtentSlots <= UInt64(extents.count), freeExtentCount > 0 else {
      corrupt = true
      return nil
    }
    let slot = Int(freeExtentSlots - 1)
    guard extents[slot].phase == .empty else {
      corrupt = true
      return nil
    }
    let next = extents[slot].pin
    guard next == 0 || next <= UInt64(extents.count),
      (freeExtentCount == 1) == (next == 0)
    else {
      corrupt = true
      return nil
    }
    freeExtentSlots = next
    freeExtentCount -= 1
    return slot
  }

  private mutating func releaseExtentSlot(_ slot: Int) {
    guard slot >= 0, slot < extents.count, extents[slot].phase == .empty,
      freeExtentCount < extents.count
    else {
      corrupt = true
      return
    }
    extents[slot].pin = freeExtentSlots
    freeExtentSlots = UInt64(slot + 1)
    freeExtentCount += 1
  }

  /// Map one backing extent. `pinMemory` and `install` have exactly the
  /// ownership contract of `GuestExtent.map`: pinning precedes installation,
  /// installation is all-or-nothing, and an installation refusal unpins the
  /// token. Range metadata capacity is represented exactly as `.capacity`;
  /// overlap never mutates either mapping.
  public mutating func map(
    guest: UInt64, offset: UInt64, length: UInt64,
    memorySize: UInt64, permissions: UInt64, rights: UInt64,
    pinMemory: (UInt64, UInt64) -> UInt64,
    install: (UInt64, UInt64, UInt64, UInt64) -> Bool,
    unpin: (UInt64) -> Void
  ) -> GuestAddressSpaceMapOutcome {
    guard !corrupt else { return .corrupt }
    guard validMapping(
      guest, offset, length, addressLimit, memorySize, pageSize, permissions, rights)
    else { return .invalid }
    if let geometry = confidentialGeometry,
      !geometry.isSharedRange(base: guest, length: length)
    {
      return .invalid
    }
    guard let slot = allocateExtentSlot() else {
      return corrupt ? .corrupt : .capacity
    }

    switch publishRange(start: guest, length: length, extentSlot: slot) {
    case .published: break
    case .overlap:
      releaseExtentSlot(slot)
      return corrupt ? .corrupt : .overlap
    case .capacity:
      releaseExtentSlot(slot)
      return corrupt ? .corrupt : .capacity
    case .corrupt:
      releaseExtentSlot(slot)
      return .corrupt
    }

    var extent = GuestExtent()
    guard extent.map(
      guest, offset, length, addressLimit, memorySize, pageSize,
      permissions, rights, pinMemory, install, unpin)
    else {
      if !clearRange(start: guest, length: length) { corrupt = true }
      releaseExtentSlot(slot)
      return corrupt ? .corrupt : .backingRefused
    }
    extents[slot] = extent
    liveMappingCount += 1
    return .mapped
  }

  /// Whether the page containing `address` is write-trapped by page-granular
  /// software dirty tracking. This metadata is independent of the backing
  /// extent's legacy whole-extent trap bit so multi-page mappings do not lose
  /// the untouched pages' first-write evidence.
  public func pageWriteTrap(at address: UInt64) -> GuestPageWriteTrapLookup {
    switch leafPosition(at: address) {
    case .empty: return .empty
    case .corrupt: return .corrupt
    case .at(let position, let slot):
      let extent = extents[slot]
      guard extent.phase != .empty, extent.size != 0,
        address >= extent.start, address - extent.start < extent.size
      else { return .corrupt }
      return nodes[position] & Self.writeTrapBit != 0 ? .trapped : .untrapped
    }
  }

  private mutating func setPageWriteTrap(position: Int, enabled: Bool) {
    if enabled {
      nodes[position] |= Self.writeTrapBit
    } else {
      nodes[position] &= ~Self.writeTrapBit
    }
  }

  /// Change write trapping for exactly the page containing `address` inside a
  /// multi-page extent. `change` receives `(extentStart, pageBase, extentPin,
  /// permissions)` and is the architecture composition's exact translation
  /// transition: it may use `pageBase - extentStart` to locate the backing
  /// subrange, but must return true only when every walker observes precisely
  /// the requested permission after the required invalidation evidence. The
  /// requested permission is the guest permission with only write removed, so
  /// execute authority survives dirty tracking. A
  /// false return leaves both metadata and backing ownership quarantined in
  /// the caller's existing failure state; this index never guesses whether a
  /// partial hardware edit happened.
  public mutating func trapWritesForPage(
    containing address: UInt64,
    enabled: Bool,
    change: (UInt64, UInt64, UInt64, UInt64) -> Bool
  ) -> GuestAddressSpaceMutationOutcome {
    guard !corrupt else { return .corrupt }
    switch leafPosition(at: address) {
    case .empty: return .absent
    case .corrupt:
      corrupt = true
      return .corrupt
    case .at(let position, let slot):
      let extent = extents[slot]
      guard extent.phase == .mapped,
        extent.guestPermissions == 3 || extent.guestPermissions == 7
      else { return .failed }
      let currentlyTrapped = nodes[position] & Self.writeTrapBit != 0
      guard currentlyTrapped != enabled else { return .applied }
      let pageBase = address & ~(pageSize - 1)
      let untrappedPermissions = extent.guestPermissions
      guard change(
        extent.start, pageBase, extent.pin,
        enabled ? untrappedPermissions & ~UInt64(2) : untrappedPermissions)
      else { return .failed }
      setPageWriteTrap(position: position, enabled: enabled)
      return .applied
    }
  }

  /// Consume one classified stage-two write fault against a page-level trap.
  /// `mark` is the dirty bitmap or ring publication for the faulting page
  /// number and runs before the architectural permission transition. If it
  /// refuses (for example a lossless dirty ring is full), the write remains
  /// trapped and no hardware transition is attempted. If the later transition
  /// fails, the conservatively dirty page is copied again while backing remains
  /// quarantined by the architecture composition.
  public mutating func retryWriteForPage(
    at address: UInt64,
    mark: (UInt64) -> Bool,
    change: (UInt64, UInt64, UInt64, UInt64) -> Bool
  ) -> GuestAddressSpaceWriteRetryOutcome {
    guard !corrupt else { return .corrupt }
    switch leafPosition(at: address) {
    case .empty: return .absent
    case .corrupt:
      corrupt = true
      return .corrupt
    case .at(let position, let slot):
      let extent = extents[slot]
      guard extent.phase == .mapped,
        extent.guestPermissions == 3 || extent.guestPermissions == 7
      else { return .failed }
      guard nodes[position] & Self.writeTrapBit != 0 else { return .notTrapped }
      let pageBase = address & ~(pageSize - 1)
      guard mark(pageBase >> pageShift) else { return .dirtyLogRefused }
      guard change(extent.start, pageBase, extent.pin, extent.guestPermissions)
      else { return .changeFailed }
      setPageWriteTrap(position: position, enabled: false)
      return .writeAllowed
    }
  }

  /// Look up the live extent containing `address` and apply one write-trap
  /// transition through its exact detach/invalidate/install contract. The
  /// stage-two operations remain architecture-owned; this type supplies only
  /// exact extent selection and corruption-sensitive lookup. Prefer
  /// `trapWritesForPage` for multi-page extents; this whole-extent form remains
  /// for the established one-page tracking composition.
  public mutating func trapWrites(
    containing address: UInt64,
    enabled: Bool,
    detach: (UInt64, UInt64) -> Bool,
    invalidate: (UInt64, UInt64) -> Bool,
    install: (UInt64, UInt64, UInt64, UInt64) -> Bool
  ) -> GuestAddressSpaceMutationOutcome {
    guard !corrupt else { return .corrupt }
    switch mapping(at: address) {
    case .empty: return .absent
    case .corrupt:
      corrupt = true
      return .corrupt
    case .occupied(let location):
      let changed = extents[location.slot].trapWrites(
        enabled, detach: detach, invalidate: invalidate, install: install)
      return changed ? .applied : .failed
    }
  }

  private func exactMappingSlot(guest: UInt64, length: UInt64) -> Int?? {
    guard validGuestRange(guest, length, addressLimit, pageSize) else { return nil }
    switch leaf(at: guest) {
    case .empty: return .some(nil)
    case .corrupt: return nil
    case .extent(let slot):
      let extent = extents[slot]
      guard extent.start == guest, extent.size == length else { return .some(nil) }
      return .some(slot)
    }
  }

  /// Prove every page in a range still names the exact extent being retired.
  /// This runs before backing release: once `GuestExtent` has unpinned its
  /// backing there must be no remaining possibility that radix corruption can
  /// make leaf removal fail. The scan is proportional only to the range being
  /// retired and, on the serialized lane, makes the later clear operation
  /// structurally incapable of failing in a well-formed table.
  private func rangeLeavesResolve(start: UInt64, length: UInt64, slot expected: Int) -> Bool {
    var cursor = start
    var remaining = length
    while remaining != 0 {
      guard case .at(_, let actual) = leafPosition(at: cursor), actual == expected else {
        return false
      }
      let extent = extents[actual]
      guard extent.size != 0, cursor >= extent.start, cursor - extent.start < extent.size
      else { return false }
      cursor &+= pageSize
      remaining &-= pageSize
    }
    return true
  }

  /// Retire exactly one earlier mapping. A request that names only part of an
  /// extent, several extents or no extent is `.notFound`: backing pins are
  /// whole-extent ownership and cannot be split safely. The backing pin is
  /// released only after detachment and synchronous invalidation complete.
  public mutating func unmap(
    guest: UInt64, length: UInt64,
    detach: (UInt64, UInt64) -> Bool,
    shootdown: (UInt64, UInt64) -> Bool,
    unpin: (UInt64) -> Void
  ) -> GuestAddressSpaceUnmapOutcome {
    guard !corrupt else { return .corrupt }
    guard validGuestRange(guest, length, addressLimit, pageSize) else { return .invalid }
    guard let exact = exactMappingSlot(guest: guest, length: length) else { return .corrupt }
    guard let slot = exact else { return .notFound }
    guard rangeLeavesResolve(start: guest, length: length, slot: slot) else {
      corrupt = true
      return .corrupt
    }
    guard extents[slot].retire(detach, shootdown, unpin) else { return .failed }
    guard clearRange(start: guest, length: length) else {
      corrupt = true
      return .corrupt
    }
    releaseExtentSlot(slot)
    liveMappingCount -= 1
    return corrupt ? .corrupt : .unmapped
  }

  /// Poll asynchronous retirement of exactly one earlier mapping through
  /// tarwin-mm's ticketed shootdown lifecycle. `.pending` and `.busy` retain
  /// both metadata and backing quarantine; `.complete` is reported only after
  /// the same ticket's completion evidence has released the pin and every
  /// radix leaf has been removed.
  public mutating func unmapAsync(
    guest: UInt64, length: UInt64,
    detach: (UInt64, UInt64) -> Bool,
    begin: (UInt64, UInt64) -> TranslationShootdownStart,
    completion: () -> TranslationShootdownCompletion,
    unpin: (UInt64) -> Void
  ) -> GuestAddressSpaceAsyncUnmapOutcome {
    guard !corrupt else { return .corrupt }
    guard validGuestRange(guest, length, addressLimit, pageSize) else { return .invalid }
    guard let exact = exactMappingSlot(guest: guest, length: length) else { return .corrupt }
    guard let slot = exact else { return .notFound }
    guard rangeLeavesResolve(start: guest, length: length, slot: slot) else {
      corrupt = true
      return .corrupt
    }

    switch extents[slot].retireAsync(
      detach: detach, begin: begin, completion: completion, unpin: unpin)
    {
    case .complete:
      guard clearRange(start: guest, length: length) else {
        corrupt = true
        return .corrupt
      }
      releaseExtentSlot(slot)
      liveMappingCount -= 1
      return corrupt ? .corrupt : .complete
    case .pending: return .pending
    case .busy: return .busy
    case .invalid: return .invalid
    case .failed: return .failed
    }
  }
}
