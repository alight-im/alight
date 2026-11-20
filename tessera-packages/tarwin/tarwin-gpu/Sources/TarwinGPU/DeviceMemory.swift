import TarwinObject

/// Trusted platform description of one accelerator's device-local aperture.
/// The device and CPU windows use the same physical-address coordinates. The
/// CPU window is the resizable-BAR portion and must be a subrange of the
/// device aperture. Driver input never supplies these limits.
public struct GpuMemoryAperture: Equatable {
  public let deviceBase: UInt64, deviceBytes: UInt64
  public let cpuBase: UInt64, cpuBytes: UInt64, pageBytes: UInt64

  public init?(
    deviceBase: UInt64, deviceBytes: UInt64, cpuBase: UInt64 = 0, cpuBytes: UInt64 = 0,
    pageBytes: UInt64
  ) {
    guard pageBytes != 0, (pageBytes & (pageBytes - 1)) == 0,
      deviceBase % pageBytes == 0, deviceBytes != 0, deviceBytes % pageBytes == 0,
      deviceBytes - 1 <= UInt64.max - deviceBase
    else { return nil }
    if cpuBytes != 0 {
      guard cpuBase % pageBytes == 0, cpuBytes % pageBytes == 0,
        cpuBase >= deviceBase, cpuBase - deviceBase <= deviceBytes,
        cpuBytes <= deviceBytes - (cpuBase - deviceBase)
      else { return nil }
    }
    self.deviceBase = deviceBase
    self.deviceBytes = deviceBytes
    self.cpuBase = cpuBase
    self.cpuBytes = cpuBytes
    self.pageBytes = pageBytes
  }

  public func containsDevice(base: UInt64, bytes: UInt64) -> Bool {
    bytes != 0 && base % pageBytes == 0 && bytes % pageBytes == 0 && base >= deviceBase
      && base - deviceBase <= deviceBytes && bytes <= deviceBytes - (base - deviceBase)
  }

  public func containsCpu(base: UInt64, bytes: UInt64) -> Bool {
    cpuBytes != 0 && containsDevice(base: base, bytes: bytes) && base >= cpuBase
      && base - cpuBase <= cpuBytes && bytes <= cpuBytes - (base - cpuBase)
  }
}

/// CPU access requested for one device-local object. CPU mappings of device
/// memory are never executable; the platform mapping callback must enforce
/// that attribute together with the device's required uncached or
/// write-combining memory type.
public struct GpuDeviceCpuAccess: Equatable {
  public let read: Bool, write: Bool

  public init?(read: Bool, write: Bool) {
    guard read || write else { return nil }
    self.read = read
    self.write = write
  }
}

/// Validation proof for one CPU mapping of a complete registered device-local
/// object. The proof is not ownership: the virtual-memory owner invalidates
/// and drains the mapping before calling `unmapCpu`, and the allocation owner
/// retains the underlying physical object. It becomes stale with the device
/// slot epoch and must never be serialized to a client.
public struct GpuDeviceCpuMapping: Equatable {
  public let process: UInt64, context: UInt64, device: UInt64, allocation: UInt64
  public let base: UInt64, bytes: UInt64, slotEpoch: UInt64
  /// Unique table-generated alias ticket. The platform VM owner uses this
  /// value to distinguish otherwise identical aliases and must consume it
  /// exactly once during synchronized unmap.
  public let alias: UInt64
  public let access: GpuDeviceCpuAccess

  fileprivate init(
    process: UInt64, context: UInt64, device: UInt64, allocation: UInt64,
    base: UInt64, bytes: UInt64, slotEpoch: UInt64, alias: UInt64,
    access: GpuDeviceCpuAccess
  ) {
    self.process = process
    self.context = context
    self.device = device
    self.allocation = allocation
    self.base = base
    self.bytes = bytes
    self.slotEpoch = slotEpoch
    self.alias = alias
    self.access = access
  }
}

/// One caller-owned record. Free records carry intrusive free-list metadata;
/// live records carry intrusive AVL metadata. Neither kind is client input.
public struct DeviceMemoryRecord: Equatable {
  public var base: UInt64, bytes: UInt64, cpuVisible: Bool
  var allocation: UInt64
  var memoryObject: UInt64
  fileprivate var cpuMappings: UInt32
  fileprivate var left: Int
  fileprivate var right: Int
  fileprivate var parent: Int
  fileprivate var height: Int
  fileprivate var nextFree: Int

  public init() {
    base = 0
    bytes = 0
    cpuVisible = false
    allocation = 0
    memoryObject = 0
    cpuMappings = 0
    left = -1
    right = -1
    parent = -1
    height = 0
    nextFree = -1
  }

  /// Equality describes the authoritative memory payload. Tree and free-list
  /// links are table-private positions, not part of the object description.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.base == rhs.base && lhs.bytes == rhs.bytes && lhs.cpuVisible == rhs.cpuVisible
  }

  fileprivate var pristine: Bool {
    self == DeviceMemoryRecord() && allocation == 0 && memoryObject == 0 && cpuMappings == 0 && left == -1
      && right == -1 && parent == -1 && height == 0 && nextFree == -1
  }
}

/// Validator for the physical memory objects a driver creates over one BAR
/// aperture. Fixed storage belongs to the device slot. The table accepts only
/// aligned, bounded, non-overlapping ranges; a CPU-visible object must also
/// fit in the resizable-BAR window. Registrations are serialized by the slot
/// lock and disappear wholesale with that slot.
///
/// Records form an intrusive AVL tree keyed by physical base. Lookup,
/// insertion, exact removal and overlap-neighbor discovery are logarithmic in
/// live objects of this one aperture; free-slot selection is constant. No
/// operation scans live records or moves their payloads.
public struct DeviceMemoryTable: ~Copyable {
  /// The nonzero kernel device identity whose slot supplied this trusted
  /// aperture. Composition checks compare it with the context device so one
  /// GPU's registered aperture object can never validate on another GPU.
  public let device: UInt64
  public let aperture: GpuMemoryAperture
  private let records: UnsafeMutableBufferPointer<DeviceMemoryRecord>
  private var root = -1
  private var freeHead = -1
  private var nextCpuMapping: UInt64 = 1
  public private(set) var count: Int = 0

  public init?(
    storage: UnsafeMutableBufferPointer<DeviceMemoryRecord>, aperture: GpuMemoryAperture,
    device: UInt64
  ) {
    guard device != 0, !storage.isEmpty else { return nil }
    for record in storage where !record.pristine { return nil }
    records = storage
    self.device = device
    self.aperture = aperture
    var index = storage.count
    while index != 0 {
      index -= 1
      records[index].nextFree = freeHead
      freeHead = index
    }
  }

  /// The registered authoritative description, including whether the range
  /// may be exposed for CPU access through the resizable-BAR window. Callers
  /// must use this lookup when validating a later CPU mapping request rather
  /// than trusting the driver to repeat the same cpuVisible bit.
  public func lookup(base: UInt64, bytes: UInt64) -> DeviceMemoryRecord? {
    guard let index = findIndex(base), records[index].bytes == bytes else { return nil }
    return records[index]
  }

  public func contains(base: UInt64, bytes: UInt64) -> Bool {
    lookup(base: base, bytes: bytes) != nil
  }

  /// Bind the unique charged allocation to its exact registered physical
  /// object. One registered object has at most one allocation identity; aliases
  /// share that allocation instead of binding again. The binding is part of the
  /// object lifetime and blocks unregistration until terminal retirement.
  public mutating func bindAllocation(
    _ allocation: inout GpuAllocation, base: UInt64,
    memoryObject memory: UnsafePointer<ObjectHeader>
  ) -> Bool {
    guard allocation.backing == .deviceLocal, allocation.chargedProcess != nil,
      allocation.deviceMemoryBase == nil, allocation.deviceMemoryObject == nil,
      allocation.deviceMemoryDevice == nil,
      memory.pointee.kind == TarwinKind.memory, memory.pointee.koid != 0,
      let index = findIndex(base), records[index].bytes == allocation.bytes,
      records[index].allocation == 0, records[index].memoryObject == 0
    else { return false }
    records[index].allocation = allocation.id
    records[index].memoryObject = memory.pointee.koid
    allocation.deviceMemoryBase = base
    allocation.deviceMemoryObject = memory.pointee.koid
    allocation.deviceMemoryDevice = device
    return true
  }

  /// Terminal retirement of the allocation/object pair, after CPU aliases,
  /// GPU translations, queue use and device execution references have drained
  /// through their owners. Unbinding is what permits exact unregistration.
  public mutating func unbindAllocation(
    _ allocation: inout GpuAllocation,
    deviceReferencesDrained: (UInt64) -> Bool
  ) -> Bool {
    guard allocation.backing == .deviceLocal, let base = allocation.deviceMemoryBase,
      let index = findIndex(base), records[index].bytes == allocation.bytes,
      records[index].allocation == allocation.id,
      records[index].memoryObject == allocation.deviceMemoryObject,
      allocation.deviceMemoryDevice == device,
      records[index].memoryObject != 0,
      records[index].cpuMappings == 0,
      deviceReferencesDrained(allocation.id)
    else { return false }
    records[index].allocation = 0
    records[index].memoryObject = 0
    allocation.deviceMemoryBase = nil
    allocation.deviceMemoryObject = nil
    allocation.deviceMemoryDevice = nil
    return true
  }

  private func bound(_ allocation: borrowing GpuAllocation, base: UInt64, bytes: UInt64) -> Bool {
    guard allocation.deviceMemoryBase == base, allocation.bytes == bytes,
      let index = findIndex(base)
    else { return false }
    return records[index].bytes == bytes && records[index].allocation == allocation.id
      && records[index].memoryObject == allocation.deviceMemoryObject
      && records[index].memoryObject != 0
  }

  /// Validate and publish one CPU mapping of the complete registered object
  /// backing `allocation`. The platform callback must reserve the process
  /// address range, install it never-executable with the required device-memory
  /// cache attributes, and clean every partial installation before returning
  /// false. Only after it reports success is the object accounted as CPU-mapped.
  /// Repeating this operation for another CPU alias does not charge or copy the
  /// allocation again; each successful alias needs its own `unmapCpu` drain.
  public mutating func mapCpu(
    allocation: borrowing GpuAllocation,
    memoryBase: UInt64, memoryBytes: UInt64,
    process: ProcessKey, context: UInt64, slotEpoch: UInt64,
    access: GpuDeviceCpuAccess,
    installNeverExecutableDeviceMemory: (GpuDeviceCpuMapping) -> Bool
  ) -> GpuDeviceCpuMapping? {
    guard process.id != 0, context != 0, slotEpoch != 0,
      allocation.backing == .deviceLocal, allocation.chargedProcess == process,
      allocation.bytes == memoryBytes, bound(allocation, base: memoryBase, bytes: memoryBytes),
      let index = findIndex(memoryBase), records[index].bytes == memoryBytes,
      records[index].cpuVisible, records[index].cpuMappings != .max,
      nextCpuMapping != 0, nextCpuMapping != .max
    else { return nil }
    let mapping = GpuDeviceCpuMapping(
      process: process.id, context: context, device: device, allocation: allocation.id,
      base: memoryBase, bytes: memoryBytes, slotEpoch: slotEpoch,
      alias: nextCpuMapping, access: access)
    guard installNeverExecutableDeviceMemory(mapping) else { return nil }
    nextCpuMapping += 1
    records[index].cpuMappings += 1
    return mapping
  }

  /// Retire one CPU alias after the platform has unmapped it and synchronized
  /// every CPU translation that could still reach the physical object. The
  /// callback owns the exact alias ticket and must consume it exactly once: a
  /// repeated proof, another process's proof or a mapping whose uninstall only
  /// partly failed must return false. A false result leaves the alias counted,
  /// so the object cannot be unregistered and
  /// its physical pages cannot be reused while stale CPU access may remain.
  public mutating func unmapCpu(
    _ mapping: GpuDeviceCpuMapping,
    unmapAndSynchronize: (GpuDeviceCpuMapping) -> Bool
  ) -> Bool {
    guard mapping.device == device, mapping.alias != 0,
      let index = findIndex(mapping.base),
      records[index].bytes == mapping.bytes, records[index].allocation == mapping.allocation,
      records[index].cpuMappings != 0,
      unmapAndSynchronize(mapping)
    else { return false }
    records[index].cpuMappings -= 1
    return true
  }

  public mutating func register(base: UInt64, bytes: UInt64, cpuVisible: Bool) -> Bool {
    guard freeHead >= 0, aperture.containsDevice(base: base, bytes: bytes),
      !cpuVisible || aperture.containsCpu(base: base, bytes: bytes)
    else { return false }

    let successor = ceilingIndex(base)
    if successor >= 0,
      overlaps(records[successor].base, records[successor].bytes, base, bytes)
    { return false }
    let predecessor = predecessorIndex(base)
    if predecessor >= 0,
      overlaps(records[predecessor].base, records[predecessor].bytes, base, bytes)
    { return false }

    let index = freeHead
    let next = records[index].nextFree
    records[index].base = base
    records[index].bytes = bytes
    records[index].cpuVisible = cpuVisible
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
      cursor = base < records[cursor].base ? records[cursor].left : records[cursor].right
    }
    records[index].parent = parent
    if base < records[parent].base {
      records[parent].left = index
    } else {
      records[parent].right = index
    }
    rebalanceUpward(from: parent)
    freeHead = next
    count += 1
    return true
  }

  /// Exact removal by the physical memory object's terminal destruction
  /// path. Partial or resized driver descriptions never match. A live CPU
  /// alias blocks removal until `unmapCpu` has synchronized and drained it;
  /// GPU execution references must likewise be drained by the address-space
  /// owner before this terminal path is invoked.
  public mutating func unregister(base: UInt64, bytes: UInt64) -> Bool {
    guard let index = findIndex(base), records[index].bytes == bytes,
      records[index].allocation == 0, records[index].cpuMappings == 0
    else { return false }
    removeTreeNode(index)
    records[index] = DeviceMemoryRecord()
    records[index].nextFree = freeHead
    freeHead = index
    count -= 1
    return true
  }

  private func findIndex(_ base: UInt64) -> Int? {
    var index = root
    while index >= 0 {
      let key = records[index].base
      if key == base { return index }
      index = base < key ? records[index].left : records[index].right
    }
    return nil
  }

  private func ceilingIndex(_ base: UInt64) -> Int {
    var index = root
    var result = -1
    while index >= 0 {
      if records[index].base >= base {
        result = index
        index = records[index].left
      } else {
        index = records[index].right
      }
    }
    return result
  }

  private func predecessorIndex(_ base: UInt64) -> Int {
    var index = root
    var result = -1
    while index >= 0 {
      if records[index].base < base {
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

  private func overlaps(_ firstBase: UInt64, _ firstBytes: UInt64, _ secondBase: UInt64,
    _ secondBytes: UInt64
  ) -> Bool {
    // Compare half-open ranges by distance rather than end addition: an
    // aperture may legitimately end at the top of the physical address space.
    if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
    return firstBase - secondBase < secondBytes
  }
}
