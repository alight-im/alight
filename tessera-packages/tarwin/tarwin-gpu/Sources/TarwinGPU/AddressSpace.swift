import TarwinObject

/// Trusted geometry of one process GPU address space. Driver-managed spaces
/// use the device family's address width and page size. A shared-virtual
/// space uses the process CPU addresses; composition chooses geometry matching
/// the architecture's user reservation. Geometry never comes from a client
/// command or writable memory.
public struct GpuAddressSpaceGeometry: Equatable {
  public let base: UInt64, bytes: UInt64, pageBytes: UInt64

  public init?(base: UInt64, bytes: UInt64, pageBytes: UInt64) {
    guard pageBytes != 0, (pageBytes & (pageBytes - 1)) == 0,
      base % pageBytes == 0, bytes != 0, bytes % pageBytes == 0,
      bytes - 1 <= UInt64.max - base
    else { return nil }
    self.base = base
    self.bytes = bytes
    self.pageBytes = pageBytes
  }

  public func contains(address: UInt64, bytes length: UInt64) -> Bool {
    length != 0 && address % pageBytes == 0 && length % pageBytes == 0
      && address >= base && address - base <= bytes
      && length <= bytes - (address - base)
  }
}

/// Translation ownership of one address space. The shared-virtual case records
/// the nonzero PASID chosen by the kernel's SVA provider. This type does not
/// attach or detach that PASID; tarwin-device owns those hardware steps.
public enum GpuAddressSpaceKind: Equatable {
  case driverManaged
  case sharedVirtual(pasid: UInt32)
}

/// Access a GPU translation permits. At least one bit must be present.
/// Execute is for verified family binaries admitted through the driver, never
/// a reason to make arbitrary writable memory executable.
public struct GpuTranslationAccess: Equatable {
  public let read: Bool, write: Bool, execute: Bool

  public init?(read: Bool, write: Bool, execute: Bool) {
    guard read || write || execute, !(write && execute) else { return nil }
    self.read = read
    self.write = write
    self.execute = execute
  }
}

/// One exact translation payload. The backing proof and allocation identity
/// are copied from trusted composition state; the record does not own them.
/// The allocation offset lets sparse binding map a subrange while the memory
/// owner retains the whole charged allocation.
public struct GpuTranslation: Equatable {
  public let gpuAddress: UInt64, bytes: UInt64
  public let allocation: UInt64, allocationOffset: UInt64
  public let backing: GpuMemoryBackingProof
  public let access: GpuTranslationAccess

  public init(
    gpuAddress: UInt64, bytes: UInt64, allocation: UInt64, allocationOffset: UInt64,
    backing: GpuMemoryBackingProof, access: GpuTranslationAccess
  ) {
    self.gpuAddress = gpuAddress
    self.bytes = bytes
    self.allocation = allocation
    self.allocationOffset = allocationOffset
    self.backing = backing
    self.access = access
  }
}

/// Caller-owned fixed record. Free records carry intrusive free-list metadata;
/// live records carry intrusive AVL metadata. Equality is payload equality;
/// links are table-private positions.
public struct GpuTranslationRecord: Equatable {
  public var payload: GpuTranslation?
  fileprivate var left: Int
  fileprivate var right: Int
  fileprivate var parent: Int
  fileprivate var height: Int
  fileprivate var nextFree: Int

  public init() {
    payload = nil
    left = -1
    right = -1
    parent = -1
    height = 0
    nextFree = -1
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.payload == rhs.payload
  }

  fileprivate var pristine: Bool {
    self == GpuTranslationRecord() && left == -1 && right == -1 && parent == -1
      && height == 0 && nextFree == -1
  }
}

/// Bookkeeping for one driver-owned process GPU address space. The driver
/// remains responsible for device page tables or firmware translation; this
/// kernel table is the memory-lifetime and validation boundary. It proves
/// that every translation names a charged allocation of the owning process,
/// exact trusted backing and a nonoverlapping GPU virtual range. Hardware
/// invalidation is complete before a mapping leaves this table.
///
/// Records form an intrusive AVL tree keyed by GPU virtual base. Lookup,
/// insertion, exact removal and overlap-neighbor discovery are logarithmic in
/// live translations of this one address space; free-slot selection is
/// constant. No operation scans unrelated processes, devices or mappings.
public struct GpuAddressSpace: ~Copyable {
  public let process: ProcessKey
  public let context: UInt64, device: UInt64, slotEpoch: UInt64
  public let kind: GpuAddressSpaceKind
  public let geometry: GpuAddressSpaceGeometry
  private let records: UnsafeMutableBufferPointer<GpuTranslationRecord>
  private var root = -1
  private var freeHead = -1
  public private(set) var count: Int = 0
  public private(set) var disconnected = false

  public init?(
    process: ProcessKey, context: UInt64, device: UInt64, slotEpoch: UInt64,
    kind: GpuAddressSpaceKind, geometry: GpuAddressSpaceGeometry,
    storage: UnsafeMutableBufferPointer<GpuTranslationRecord>
  ) {
    guard process.id != 0, context != 0, device != 0, slotEpoch != 0,
      !storage.isEmpty
    else { return nil }
    if case .sharedVirtual(let pasid) = kind, pasid == 0 { return nil }
    for record in storage where !record.pristine { return nil }
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.kind = kind
    self.geometry = geometry
    records = storage
    var index = storage.count
    while index != 0 {
      index -= 1
      records[index].nextFree = freeHead
      freeHead = index
    }
  }

  public func lookup(gpuAddress: UInt64, bytes: UInt64) -> GpuTranslation? {
    guard let index = findIndex(gpuAddress), records[index].payload?.bytes == bytes
    else { return nil }
    return records[index].payload
  }

  private func allocationRangeValid(
    _ allocation: borrowing GpuAllocation, offset: UInt64, bytes: UInt64
  ) -> Bool {
    allocation.chargedProcess == process && offset <= allocation.bytes
      && bytes <= allocation.bytes - offset
  }

  private func translationRangeValid(_ gpuAddress: UInt64, _ bytes: UInt64) -> Bool {
    geometry.contains(address: gpuAddress, bytes: bytes)
  }

  /// The device-visible backing byte corresponding to allocation offset zero
  /// plus the translated allocation offset must land on this space's page
  /// granularity. `pageBytes` is a power of two, so wrapping addition preserves
  /// its low bits even for addresses near the top of the address space.
  private func backingAligned(backingBase: UInt64, allocationOffset: UInt64) -> Bool {
    (backingBase &+ allocationOffset) % geometry.pageBytes == 0
  }

  private func overlaps(_ firstBase: UInt64, _ firstBytes: UInt64, _ secondBase: UInt64,
    _ secondBytes: UInt64
  ) -> Bool {
    if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
    return firstBase - secondBase < secondBytes
  }

  private func insertionIndex(gpuAddress: UInt64, bytes: UInt64) -> Int? {
    guard freeHead >= 0 else { return nil }
    let successor = ceilingIndex(gpuAddress)
    if successor >= 0, let existing = records[successor].payload,
      overlaps(existing.gpuAddress, existing.bytes, gpuAddress, bytes)
    { return nil }
    let predecessor = predecessorIndex(gpuAddress)
    if predecessor >= 0, let existing = records[predecessor].payload,
      overlaps(existing.gpuAddress, existing.bytes, gpuAddress, bytes)
    { return nil }
    return freeHead
  }

  private mutating func insert(_ translation: GpuTranslation) -> Bool {
    guard !disconnected, translationRangeValid(translation.gpuAddress, translation.bytes),
      let index = insertionIndex(gpuAddress: translation.gpuAddress, bytes: translation.bytes)
    else { return false }
    let next = records[index].nextFree
    records[index].payload = translation
    records[index].left = -1
    records[index].right = -1
    records[index].height = 1
    records[index].nextFree = -1

    guard root >= 0 else {
      records[index].parent = -1
      root = index
      freeHead = next
      count += 1
      return true
    }

    var parent = -1
    var cursor = root
    while cursor >= 0 {
      parent = cursor
      cursor = translation.gpuAddress < records[cursor].payload!.gpuAddress
        ? records[cursor].left : records[cursor].right
    }
    records[index].parent = parent
    if translation.gpuAddress < records[parent].payload!.gpuAddress {
      records[parent].left = index
    } else {
      records[parent].right = index
    }
    rebalanceUpward(from: parent)
    freeHead = next
    count += 1
    return true
  }

  /// Publish a system-memory translation after validating the charged exact
  /// Memory/DmaBuffer/IOMMU composition. `allocationOffset` and `bytes` name
  /// the translated subrange of the charged allocation; the DMA proof still
  /// covers the whole allocation. The caller installs device translation only
  /// after this validation and holds the object references whose teardown
  /// invalidates it.
  public mutating func mapSystem(
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    buffer: UnsafePointer<ObjectHeader>, domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts,
    allocationOffset: UInt64, bytes: UInt64,
    gpuAddress: UInt64, access: GpuTranslationAccess
  ) -> GpuTranslation? {
    guard kind == .driverManaged,
      allocationRangeValid(allocation, offset: allocationOffset, bytes: bytes),
      let system = allocation.validateSystemBinding(
        memory: memory, memoryBytes: memoryBytes, buffer: buffer, domain: domain,
        facts: facts),
      system.device == device,
      backingAligned(backingBase: system.offset, allocationOffset: allocationOffset),
      backingAligned(backingBase: system.ioAddress, allocationOffset: allocationOffset)
    else { return nil }
    let deviceReads = system.access == .deviceRead || system.access == .both
    let deviceWrites = system.access == .deviceWrite || system.access == .both
    guard (!(access.read || access.execute) || deviceReads), (!access.write || deviceWrites)
    else { return nil }
    let translation = GpuTranslation(
      gpuAddress: gpuAddress, bytes: bytes, allocation: allocation.id,
      allocationOffset: allocationOffset, backing: .system(system), access: access)
    guard insert(translation) else { return nil }
    return translation
  }

  /// Publish a device-local translation. The physical object must be the
  /// exact registered aperture object, but it need not be CPU-visible: this
  /// operation concerns device translation. CPU exposure is validated
  /// separately at the CPU mapping boundary.
  public mutating func mapDeviceLocal(
    allocation: borrowing GpuAllocation,
    memoryBase: UInt64, memoryBytes: UInt64,
    table: borrowing DeviceMemoryTable,
    allocationOffset: UInt64, bytes: UInt64,
    gpuAddress: UInt64, access: GpuTranslationAccess
  ) -> GpuTranslation? {
    guard kind == .driverManaged, allocation.backing == .deviceLocal,
      allocationRangeValid(allocation, offset: allocationOffset, bytes: bytes),
      allocation.bytes == memoryBytes, allocation.deviceMemoryBase == memoryBase,
      allocation.deviceMemoryDevice == device,
      backingAligned(backingBase: memoryBase, allocationOffset: allocationOffset),
      table.device == device,
      table.lookup(base: memoryBase, bytes: memoryBytes)?.allocation == allocation.id
    else { return nil }
    let translation = GpuTranslation(
      gpuAddress: gpuAddress, bytes: bytes, allocation: allocation.id,
      allocationOffset: allocationOffset,
      backing: .deviceLocal(base: memoryBase, bytes: memoryBytes), access: access)
    guard insert(translation) else { return nil }
    return translation
  }

  /// Admit an object range into a shared-virtual space (Tarwin.md sections
  /// 13.12 and 22.7). The device translates through the process's page tables, so the
  /// GPU address is not chosen: it is the CPU address of the process's own
  /// mapping of the allocation's Memory object, plus `allocationOffset`.
  /// Shared virtual addressing does not replace object admission: a command
  /// address that no admitted range covers stays invalid although the
  /// device could translate it. The mapping must belong to this space's
  /// process, cover the whole charged allocation, and permit what the
  /// device is asked to do: device reads need a CPU-readable mapping,
  /// device writes a CPU-writable one and device fetches a CPU-executable
  /// one.
  public mutating func mapShared(
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    mapping: GpuProcessMappingFacts,
    allocationOffset: UInt64, bytes: UInt64, access: GpuTranslationAccess
  ) -> GpuTranslation? {
    guard case .sharedVirtual = kind, allocation.backing == .system, bytes != 0,
      allocationRangeValid(allocation, offset: allocationOffset, bytes: bytes),
      mapping.process == process, mapping.bytes == allocation.bytes,
      mapping.offset < memoryBytes, mapping.bytes <= memoryBytes - mapping.offset,
      memory.pointee.kind == TarwinKind.memory, mapping.memory == memory.pointee.koid,
      backingAligned(backingBase: mapping.address, allocationOffset: allocationOffset),
      backingAligned(backingBase: mapping.offset, allocationOffset: allocationOffset),
      !access.read || mapping.read, !access.write || mapping.write,
      !access.execute || mapping.execute
    else { return nil }
    let translation = GpuTranslation(
      gpuAddress: mapping.address + allocationOffset, bytes: bytes, allocation: allocation.id,
      allocationOffset: allocationOffset,
      backing: .processMapping(
        memory: mapping.memory, address: mapping.address, bytes: mapping.bytes),
      access: access)
    guard insert(translation) else { return nil }
    return translation
  }

  /// Resolve the admitted translation covering one command range for one
  /// kind of device access. A retired space resolves nothing, so a command
  /// validated after shared virtual addressing was revoked fails instead of
  /// running through translations that are being withdrawn.
  public func resolve(gpuAddress: UInt64, bytes: UInt64, access: GpuTranslationAccess)
    -> GpuTranslation?
  {
    guard !disconnected, bytes != 0 else { return nil }
    var index = findIndex(gpuAddress) ?? -1
    if index < 0 { index = predecessorIndex(gpuAddress) }
    guard index >= 0, let translation = records[index].payload,
      gpuAddress >= translation.gpuAddress,
      bytes <= translation.bytes, gpuAddress - translation.gpuAddress <= translation.bytes - bytes,
      !access.read || translation.access.read, !access.write || translation.access.write,
      !access.execute || translation.access.execute
    else { return nil }
    return translation
  }

  /// Remove an exact translation only after the platform reports that GPU,
  /// device-cache and any relevant IOMMU/ATC invalidation finished. Failure
  /// leaves the translation in force so backing cannot be reused while the
  /// device may still reach it.
  public mutating func unmap(
    gpuAddress: UInt64, bytes: UInt64,
    invalidate: (GpuTranslation) -> Bool
  ) -> Bool {
    guard let index = findIndex(gpuAddress), let translation = records[index].payload,
      translation.bytes == bytes, invalidate(translation)
    else { return false }
    removeTreeNode(index)
    records[index] = GpuTranslationRecord()
    records[index].nextFree = freeHead
    freeHead = index
    count -= 1
    return true
  }

  /// Retire the space. New mappings stop immediately; existing translations
  /// remain visible to the drain evidence until each invalidation completes.
  public mutating func disconnect() {
    disconnected = true
  }

  /// Drain every live translation in ascending GPU-address order. This is a
  /// teardown operation whose cost is proportional to affected live
  /// translations times tree height; it never scans empty caller storage or
  /// unrelated spaces. A failed invalidation preserves that translation and
  /// every translation not yet invalidated.
  public mutating func drain(invalidate: (GpuTranslation) -> Bool) -> Bool {
    disconnected = true
    while root >= 0 {
      let index = lowest(from: root)
      guard let translation = records[index].payload, invalidate(translation)
      else { return false }
      removeTreeNode(index)
      records[index] = GpuTranslationRecord()
      records[index].nextFree = freeHead
      freeHead = index
      count -= 1
    }
    return true
  }

  private func findIndex(_ gpuAddress: UInt64) -> Int? {
    var index = root
    while index >= 0 {
      guard let key = records[index].payload?.gpuAddress else { return nil }
      if key == gpuAddress { return index }
      index = gpuAddress < key ? records[index].left : records[index].right
    }
    return nil
  }

  private func ceilingIndex(_ gpuAddress: UInt64) -> Int {
    var index = root
    var result = -1
    while index >= 0 {
      guard let key = records[index].payload?.gpuAddress else { return -1 }
      if key >= gpuAddress {
        result = index
        index = records[index].left
      } else {
        index = records[index].right
      }
    }
    return result
  }

  private func predecessorIndex(_ gpuAddress: UInt64) -> Int {
    var index = root
    var result = -1
    while index >= 0 {
      guard let key = records[index].payload?.gpuAddress else { return -1 }
      if key < gpuAddress {
        result = index
        index = records[index].right
      } else {
        index = records[index].left
      }
    }
    return result
  }

  private func heightOf(_ index: Int) -> Int {
    index >= 0 ? records[index].height : 0
  }

  private mutating func updateHeight(_ index: Int) {
    records[index].height = 1 + max(
      heightOf(records[index].left), heightOf(records[index].right))
  }

  private mutating func replaceChild(of parent: Int, old: Int, new: Int) {
    if parent == -1 {
      root = new
    } else if records[parent].left == old {
      records[parent].left = new
    } else {
      records[parent].right = new
    }
  }

  private mutating func rotateLeft(_ index: Int) -> Int {
    let pivot = records[index].right
    let moved = records[pivot].left
    let parent = records[index].parent
    records[pivot].left = index
    records[pivot].parent = parent
    records[index].parent = pivot
    records[index].right = moved
    if moved >= 0 { records[moved].parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  private mutating func rotateRight(_ index: Int) -> Int {
    let pivot = records[index].left
    let moved = records[pivot].right
    let parent = records[index].parent
    records[pivot].right = index
    records[pivot].parent = parent
    records[index].parent = pivot
    records[index].left = moved
    if moved >= 0 { records[moved].parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  private mutating func rebalanced(_ index: Int) -> Int {
    updateHeight(index)
    let balance = heightOf(records[index].left) - heightOf(records[index].right)
    if balance > 1 {
      let left = records[index].left
      if heightOf(records[left].left) < heightOf(records[left].right) {
        _ = rotateLeft(left)
      }
      return rotateRight(index)
    }
    if balance < -1 {
      let right = records[index].right
      if heightOf(records[right].left) > heightOf(records[right].right) {
        _ = rotateRight(right)
      }
      return rotateLeft(index)
    }
    return index
  }

  private mutating func rebalanceUpward(from start: Int) {
    var index = start
    while index >= 0 {
      let repaired = rebalanced(index)
      index = records[repaired].parent
    }
  }

  private func lowest(from start: Int) -> Int {
    var index = start
    while records[index].left >= 0 { index = records[index].left }
    return index
  }

  private mutating func transplant(_ old: Int, _ new: Int) {
    let parent = records[old].parent
    if new >= 0 { records[new].parent = parent }
    replaceChild(of: parent, old: old, new: new)
  }

  private mutating func removeTreeNode(_ index: Int) {
    var repair = -1
    let left = records[index].left
    let right = records[index].right
    if left < 0 || right < 0 {
      let child = left >= 0 ? left : right
      repair = records[index].parent
      transplant(index, child)
    } else {
      let successor = lowest(from: right)
      if records[successor].parent != index {
        repair = records[successor].parent
        transplant(successor, records[successor].right)
        records[successor].right = right
        records[right].parent = successor
      } else {
        repair = successor
      }
      transplant(index, successor)
      records[successor].left = left
      records[left].parent = successor
      records[successor].height = records[index].height
    }
    records[index].left = -1
    records[index].right = -1
    records[index].parent = -1
    records[index].height = 0
    if repair >= 0 { rebalanceUpward(from: repair) }
  }
}
