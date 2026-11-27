import KCore

public enum MemoryObjectKind: UInt8, Equatable, Sendable {
  case empty = 0
  case anonymous = 1
  case file = 2
  case clone = 3
  case physical = 4
  case contiguous = 5
  case code = 6
}

/// The only clients permitted to create physical memory objects. The handle
/// type determines which DeviceKit or firmware owner may consume it; anonymous
/// RAM and DMA-contiguous memory never use this authority.
public enum PhysicalMemoryUse: UInt8, Equatable, Sendable {
  case mmioRange = 1
  case firmwareTable = 2
}

public enum MemoryCachePolicy: UInt8, Equatable, Sendable {
  case writeBack = 0
  case writeCombining = 1
  case uncached = 2
  case device = 3
}

public struct MemoryObjectHandle: Equatable, Sendable {
  public let slot: Int
  fileprivate let generation: UInt64

  init(slot: Int, generation: UInt64) {
    self.slot = slot
    self.generation = generation
  }
}

public struct MemoryObjectRecord {
  fileprivate var kind = MemoryObjectKind.empty
  fileprivate var pages = 0
  fileprivate var generation: UInt64 = 0
  fileprivate var physicalBase: UInt64 = 0
  fileprivate var physicalUse: PhysicalMemoryUse?
  fileprivate var cachePolicy = MemoryCachePolicy.writeBack
  fileprivate var purge = PurgeState(isVolatile: false, lost: false)
  fileprivate var sealed = false
  public init() {}
}

public struct MemoryObjectPage {
  fileprivate var page = -1
  public init() {}
}

public struct MemoryPageSlot {
  fileprivate var references = 0
  fileprivate var pins = 0
  fileprivate var dirty = false
  fileprivate var tags = InlineArray<512, UInt8>(repeating: 0)
  public init() {}
}

/// Copy-on-write memory-object storage over caller-owned physical page slots.
/// Object records, per-object page entries and page bytes are separate, so a
/// dangling payload pointer never carries object metadata or a reference count.
/// The object capacity is fixed when the space is constructed; resize changes
/// only the visible length inside that capacity. The contiguous-reserve bitmap
/// is fixed at boot and borrowed read-only for the space's lifetime.
public struct MemoryObjectSpace: ~Copyable {
  private let objects: UnsafeMutableBufferPointer<MemoryObjectRecord>
  private let entries: UnsafeMutableBufferPointer<MemoryObjectPage>
  private let pages: UnsafeMutableBufferPointer<MemoryPageSlot>
  private let bytes: UnsafeMutableRawBufferPointer
  private let contiguousReserve: UnsafeBufferPointer<UInt64>?
  private let physicalMemory: UnsafeBufferPointer<UInt64>?
  public let pageCapacity: Int
  public let pageSize: Int

  public init?(
    objects: UnsafeMutableBufferPointer<MemoryObjectRecord>,
    entries: UnsafeMutableBufferPointer<MemoryObjectPage>,
    pages: UnsafeMutableBufferPointer<MemoryPageSlot>,
    bytes: UnsafeMutableRawBufferPointer,
    pageCapacity: Int, pageSize: Int,
    contiguousReserve: UnsafeBufferPointer<UInt64>? = nil,
    physicalMemory: UnsafeBufferPointer<UInt64>? = nil
  ) {
    guard objects.count > 0, pageCapacity > 0, pageCapacity <= 4096,
      entries.count == objects.count * pageCapacity,
      pages.count > 0, pageSize == 4096 || pageSize == 16384,
      bytes.count == pages.count * pageSize,
      UInt(bitPattern: bytes.baseAddress) % UInt(pageSize) == 0
    else { return nil }
    if let contiguousReserve {
      guard Self.validPageBitmap(contiguousReserve, pages: pages.count) else { return nil }
    }
    if let physicalMemory {
      guard Self.validPageBitmap(physicalMemory, pages: pages.count) else { return nil }
    }
    if let contiguousReserve, let physicalMemory {
      for word in contiguousReserve.indices {
        guard contiguousReserve[word] & physicalMemory[word] == 0 else { return nil }
      }
    }
    for i in objects.indices { objects[i] = MemoryObjectRecord() }
    for i in entries.indices { entries[i] = MemoryObjectPage() }
    for i in pages.indices { pages[i] = MemoryPageSlot() }
    for page in pages.indices {
      let physical = physicalMemory.map {
        $0[page / 64] & (UInt64(1) << UInt64(page % 64)) != 0
      } ?? false
      if !physical {
        let start = page * pageSize
        for byte in start..<start + pageSize { bytes[byte] = 0 }
      }
    }
    self.objects = objects
    self.entries = entries
    self.pages = pages
    self.bytes = bytes
    self.contiguousReserve = contiguousReserve
    self.physicalMemory = physicalMemory
    self.pageCapacity = pageCapacity
    self.pageSize = pageSize
  }

  private static func validPageBitmap(_ bitmap: UnsafeBufferPointer<UInt64>, pages: Int) -> Bool {
    let words = (pages + 63) / 64
    guard bitmap.count == words else { return false }
    let used = pages % 64
    if used != 0 {
      let valid = (UInt64(1) << UInt64(used)) - 1
      guard bitmap[words - 1] & ~valid == 0 else { return false }
    }
    return true
  }

  private func objectIndex(_ handle: MemoryObjectHandle) -> Int? {
    guard objects.indices.contains(handle.slot),
      objects[handle.slot].generation == handle.generation,
      objects[handle.slot].kind != .empty
    else { return nil }
    return handle.slot
  }

  private func entryIndex(_ object: Int, page: Int) -> Int {
    object * pageCapacity + page
  }

  private func pagePointer(_ page: Int) -> UnsafeMutableRawPointer {
    bytes.baseAddress! + page * pageSize
  }

  private func zeroPage(_ page: Int) {
    pagePointer(page).initializeMemory(as: UInt8.self, repeating: 0, count: pageSize)
  }

  private func clearTags(_ page: Int) {
    for byte in 0..<(pageSize / 32) { pages[page].tags[byte] = 0 }
  }

  private func pageReserved(_ page: Int) -> Bool {
    guard let contiguousReserve else { return false }
    return contiguousReserve[page / 64] & (UInt64(1) << UInt64(page % 64)) != 0
  }

  private func pagePhysical(_ page: Int) -> Bool {
    guard let physicalMemory else { return false }
    return physicalMemory[page / 64] & (UInt64(1) << UInt64(page % 64)) != 0
  }

  private func pageOrdinary(_ page: Int) -> Bool {
    !pageReserved(page) && !pagePhysical(page)
  }

  private func ordinaryFreeCount() -> Int {
    pages.indices.reduce(0) { $0 + (pages[$1].references == 0 && pageOrdinary($1) ? 1 : 0) }
  }

  private func allocatePage() -> Int? {
    guard let page = pages.indices.first(where: { pages[$0].references == 0 && pageOrdinary($0) })
    else { return nil }
    pages[page].references = 1
    pages[page].pins = 0
    pages[page].dirty = false
    clearTags(page)
    zeroPage(page)
    return page
  }

  private func allocateContiguousPages(_ count: Int) -> Int? {
    guard count > 0, count <= pages.count else { return nil }
    var start = 0
    while start <= pages.count - count {
      var end = start
      while end < start + count && pages[end].references == 0 && pageReserved(end) && !pagePhysical(end) { end += 1 }
      if end == start + count {
        for page in start..<start + count {
          pages[page].references = 1
          pages[page].pins = 0
          pages[page].dirty = false
          clearTags(page)
          zeroPage(page)
        }
        return start
      }
      start = end + 1
    }
    return nil
  }

  private func releasePage(_ page: Int) {
    guard pages.indices.contains(page), pages[page].references != 0 else { return }
    pages[page].references -= 1
    if pages[page].references == 0 {
      pages[page].pins = 0
      pages[page].dirty = false
      if !pagePhysical(page) {
        clearTags(page)
        zeroPage(page)
      }
    }
  }

  public borrowing func create(
    kind: MemoryObjectKind, pages count: Int, physicalBase: UInt64? = nil,
    physicalUse: PhysicalMemoryUse? = nil
  ) -> MemoryObjectHandle? {
    guard kind != .empty && kind != .clone, count >= 0, count <= pageCapacity,
      let slot = objects.indices.first(where: { objects[$0].kind == .empty }),
      objects[slot].generation != .max
    else { return nil }
    var physicalFirstPage = -1
    if kind == .physical || kind == .contiguous {
      guard let physicalBase, alignedTo(physicalBase, alignment: UInt64(pageSize)) else { return nil }
      if kind == .physical {
        guard physicalUse != nil, count != 0 else { return nil }
        let first = physicalBase / UInt64(pageSize)
        guard first <= UInt64(Int.max), count <= pages.count else { return nil }
        physicalFirstPage = Int(first)
        guard physicalFirstPage <= pages.count - count else { return nil }
        for page in physicalFirstPage..<physicalFirstPage + count {
          guard pagePhysical(page), pages[page].references == 0 else { return nil }
        }
      } else {
        guard physicalUse == nil else { return nil }
      }
      if kind == .contiguous {
        let byteCount = UInt64(count) * UInt64(pageSize)
        guard count != 0,
          let order = contiguousOrder(bytes: byteCount, pageSize: UInt64(pageSize)),
          alignedTo(physicalBase, alignment: UInt64(pageSize) << UInt64(order))
        else { return nil }
      }
    } else if physicalBase != nil || physicalUse != nil { return nil }
    objects[slot].kind = kind
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = physicalBase ?? 0
    objects[slot].physicalUse = physicalUse
    objects[slot].cachePolicy = kind == .physical ? .device : .writeBack
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    if kind == .contiguous {
      guard let base = allocateContiguousPages(count) else {
        objects[slot] = MemoryObjectRecord()
        return nil
      }
      for page in 0..<count {
        entries[entryIndex(slot, page: page)].page = base + page
      }
    } else if kind == .physical {
      for page in 0..<count {
        let backing = physicalFirstPage + page
        pages[backing].references = 1
        pages[backing].pins = 0
        pages[backing].dirty = false
        entries[entryIndex(slot, page: page)].page = backing
      }
    }
    return MemoryObjectHandle(slot: slot, generation: objects[slot].generation)
  }

  public borrowing func destroy(_ handle: MemoryObjectHandle) -> Bool {
    guard let object = objectIndex(handle), objects[object].kind != .empty else { return false }
    for page in 0..<objects[object].pages {
      let entry = entryIndex(object, page: page)
      if entries[entry].page >= 0 && pages[entries[entry].page].pins != 0 { return false }
    }
    for page in 0..<objects[object].pages {
      let entry = entryIndex(object, page: page)
      if entries[entry].page >= 0 { releasePage(entries[entry].page) }
      entries[entry] = MemoryObjectPage()
    }
    objects[object].kind = .empty
    objects[object].pages = 0
    objects[object].physicalBase = 0
    objects[object].sealed = false
    return true
  }

  public borrowing func info(_ handle: MemoryObjectHandle) -> (
    kind: MemoryObjectKind, pages: Int, cachePolicy: MemoryCachePolicy, sealed: Bool,
    volatile: Bool, physicalBase: UInt64
  )? {
    guard let object = objectIndex(handle) else { return nil }
    return (
      objects[object].kind, objects[object].pages, objects[object].cachePolicy,
      objects[object].sealed, objects[object].purge.isVolatile, objects[object].physicalBase
    )
  }

  public borrowing func physicalUse(_ handle: MemoryObjectHandle) -> PhysicalMemoryUse? {
    guard let object = objectIndex(handle), objects[object].kind == .physical else { return nil }
    return objects[object].physicalUse
  }

  public borrowing func clone(_ parent: MemoryObjectHandle) -> MemoryObjectHandle? {
    guard let source = objectIndex(parent),
      objects[source].kind != .physical, objects[source].kind != .contiguous,
      let slot = objects.indices.first(where: { objects[$0].kind == .empty }),
      objects[slot].generation != .max
    else { return nil }
    let count = objects[source].pages
    for page in 0..<count {
      let old = entries[entryIndex(source, page: page)].page
      entries[entryIndex(slot, page: page)].page = old
      if old >= 0 {
        guard pages[old].references != .max else {
          for earlier in 0..<page {
            let prior = entries[entryIndex(slot, page: earlier)].page
            if prior >= 0 { releasePage(prior) }
            entries[entryIndex(slot, page: earlier)] = MemoryObjectPage()
          }
          return nil
        }
        pages[old].references += 1
      }
    }
    objects[slot].kind = .clone
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = objects[source].physicalBase
    objects[slot].cachePolicy = objects[source].cachePolicy
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    return MemoryObjectHandle(slot: slot, generation: objects[slot].generation)
  }

  private func materialize(_ object: Int, page: Int) -> Int? {
    let entry = entryIndex(object, page: page)
    let old = entries[entry].page
    if old < 0 {
      guard let allocated = allocatePage() else { return nil }
      entries[entry].page = allocated
      return allocated
    }
    if pages[old].references == 1 { return old }
    guard let copy = allocatePage() else { return nil }
    pagePointer(copy).copyMemory(from: pagePointer(old), byteCount: pageSize)
    pages[copy].tags = pages[old].tags
    pages[copy].pins = 0
    pages[copy].dirty = false
    pages[old].references -= 1
    entries[entry].page = copy
    return copy
  }

  private func validRange(_ object: Int, offset: Int, count: Int) -> Bool {
    count >= 0 && offset >= 0 && offset <= objects[object].pages * pageSize
      && count <= objects[object].pages * pageSize - offset
  }

  /// Read object bytes without installing a user mapping. Missing pages read
  /// as zero. Compressed or swapped pages must be made resident by the fault
  /// path before the kernel copy routine reaches this operation.
  public borrowing func read(
    _ handle: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count)
    else { return false }
    for index in output.indices {
      let position = offset + index
      let page = position / pageSize
      let entry = entries[entryIndex(object, page: page)]
      output[index] = entry.page < 0
        ? 0 : pagePointer(entry.page).load(fromByteOffset: position % pageSize, as: UInt8.self)
    }
    return true
  }

  /// Write object bytes without installing a user mapping. Writes are private
  /// copy-on-write for clones, zero-fill holes and are refused after sealing.
  public borrowing func write(
    _ handle: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      validRange(object, offset: offset, count: input.count)
    else { return false }
    var index = 0
    while index < input.count {
      let position = offset + index
      let pageNumber = position / pageSize
      guard let page = materialize(object, page: pageNumber) else { return false }
      let interior = position % pageSize
      let amount = min(pageSize - interior, input.count - index)
      pagePointer(page).copyMemory(from: input.baseAddress! + index, byteCount: amount)
      if amount != 0 { pages[page].dirty = true }
      index += amount
    }
    return true
  }

  public borrowing func resize(_ handle: MemoryObjectHandle, pages count: Int) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      count >= 0, count <= pageCapacity,
      objects[object].kind != .contiguous, objects[object].kind != .physical
    else { return false }
    if count < objects[object].pages {
      for page in count..<objects[object].pages {
        let entry = entryIndex(object, page: page)
        if entries[entry].page >= 0 {
          if pages[entries[entry].page].pins != 0 { return false }
        }
      }
      for page in count..<objects[object].pages {
        let entry = entryIndex(object, page: page)
        if entries[entry].page >= 0 { releasePage(entries[entry].page) }
        entries[entry] = MemoryObjectPage()
      }
    }
    objects[object].pages = count
    return true
  }

  public borrowing func commit(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed, pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    var needed = 0
    for page in pageRange where entries[entryIndex(object, page: page)].page < 0 {
      needed += 1
    }
    let free = ordinaryFreeCount()
    guard free >= needed else { return false }
    for page in pageRange where entries[entryIndex(object, page: page)].page < 0 {
      guard let allocated = allocatePage() else { return false }
      entries[entryIndex(object, page: page)].page = allocated
    }
    return true
  }

  public borrowing func decommit(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      objects[object].kind != .contiguous, objects[object].kind != .physical,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      let entry = entryIndex(object, page: page)
      if entries[entry].page >= 0 && pages[entries[entry].page].pins != 0 { return false }
    }
    for page in pageRange {
      let entry = entryIndex(object, page: page)
      if entries[entry].page >= 0 { releasePage(entries[entry].page) }
      entries[entry] = MemoryObjectPage()
    }
    return true
  }

  public borrowing func pin(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    var needed = 0
    for page in pageRange {
      let entry = entries[entryIndex(object, page: page)].page
      if entry >= 0 {
        if pages[entry].references == 1 && pages[entry].pins == .max { return false }
        if pages[entry].references > 1 { needed += 1 }
      } else {
        needed += 1
      }
    }
    let free = ordinaryFreeCount()
    guard free >= needed else { return false }
    for page in pageRange {
      guard let slot = materialize(object, page: page), pages[slot].pins != .max else {
        return false
      }
      pages[slot].pins += 1
    }
    return true
  }

  public borrowing func unpin(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      let entry = entries[entryIndex(object, page: page)]
      if entry.page < 0 || pages[entry.page].pins == 0 { return false }
    }
    for page in pageRange {
      pages[entries[entryIndex(object, page: page)].page].pins -= 1
    }
    return true
  }

  public borrowing func setCachePolicy(
    _ handle: MemoryObjectHandle, policy: MemoryCachePolicy
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed else { return false }
    if objects[object].kind == .physical && policy == .writeBack { return false }
    objects[object].cachePolicy = policy
    return true
  }

  public borrowing func markPurgeable(_ handle: MemoryObjectHandle, volatile: Bool) -> Bool? {
    guard let object = objectIndex(handle), !objects[object].sealed,
      objects[object].kind == .anonymous || objects[object].kind == .clone
    else { return nil }
    if volatile {
      objects[object].purge.isVolatile = true
      return true
    }
    return makeNonvolatile(&objects[object].purge)
  }

  /// Discard every unpinned volatile page. The next transition to nonvolatile
  /// reports false even when some pinned pages survived.
  public borrowing func discardVolatile(_ handle: MemoryObjectHandle) -> Int {
    guard let object = objectIndex(handle), mayDiscard(objects[object].purge, pinCount: 0) else {
      return 0
    }
    var discarded = 0
    for page in 0..<objects[object].pages {
      let entry = entryIndex(object, page: page)
      if entries[entry].page >= 0 && pages[entries[entry].page].pins == 0 {
        releasePage(entries[entry].page)
        entries[entry] = MemoryObjectPage()
        discarded += 1
      }
    }
    if discarded != 0 { noteDiscard(&objects[object].purge) }
    return discarded
  }


  private func memoryTagsValid(_ object: Int, offset: Int, count: Int, tag: UInt8) -> Bool {
    guard validRange(object, offset: offset, count: count) else { return false }
    if count == 0 { return true }
    let end = offset + count
    var position = offset
    while position < end {
      let page = position / pageSize
      let slot = entries[entryIndex(object, page: page)].page
      guard slot >= 0 else { return false }
      let granule = (position % pageSize) / 16
      let byte = pages[slot].tags[granule / 2]
      let actual = granule % 2 == 0 ? byte & 15 : byte >> 4
      guard actual == tag & 15 else { return false }
      let next = (position & ~15) + 16
      position = min(next, end)
    }
    return true
  }

  /// Kernel copy from a user-tagged object. Every touched granule is checked
  /// before any byte is copied; a mismatch copies nothing.
  public borrowing func readTagged(
    _ handle: MemoryObjectHandle, offset: Int, tag: UInt8,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle),
      memoryTagsValid(object, offset: offset, count: output.count, tag: tag)
    else { return false }
    return read(handle, offset: offset, into: output)
  }

  /// Kernel copy to a user-tagged object. Every touched granule is checked
  /// before any byte is written; a mismatch writes nothing.
  public borrowing func writeTagged(
    _ handle: MemoryObjectHandle, offset: Int, tag: UInt8,
    from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle),
      memoryTagsValid(object, offset: offset, count: input.count, tag: tag)
    else { return false }
    return write(handle, offset: offset, from: input)
  }

  /// Seal the object's contents and shape. Code objects must be sealed before
  /// any execute mapping; sealing never makes non-code memory executable.
  public borrowing func seal(_ handle: MemoryObjectHandle) -> Bool {
    guard let object = objectIndex(handle) else { return false }
    objects[object].sealed = true
    return true
  }

  /// Architecture memory tags belong to the resident backing page, not to an
  /// object entry. They are packed four bits per 16-byte granule, even granule
  /// low nibble first; only the first `pageSize / 32` bytes are meaningful.
  public borrowing func setMemoryTag(
    _ handle: MemoryObjectHandle, page: Int, granule: Int, tag: UInt8
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      granule >= 0, granule < pageSize / 16
    else { return false }
    let slot = entries[entryIndex(object, page: page)].page
    guard slot >= 0 else { return false }
    let byte = granule / 2
    let low = granule % 2 == 0
    let masked = tag & 15
    if low {
      pages[slot].tags[byte] = (pages[slot].tags[byte] & 0xf0) | masked
    } else {
      pages[slot].tags[byte] = (pages[slot].tags[byte] & 0x0f) | (masked << 4)
    }
    return true
  }

  public borrowing func memoryTag(_ handle: MemoryObjectHandle, page: Int, granule: Int) -> UInt8? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      granule >= 0, granule < pageSize / 16
    else { return nil }
    let slot = entries[entryIndex(object, page: page)].page
    guard slot >= 0 else { return nil }
    let byte = pages[slot].tags[granule / 2]
    return granule % 2 == 0 ? byte & 15 : byte >> 4
  }

  public borrowing func pageDebugState(_ handle: MemoryObjectHandle, page: Int) -> (
    resident: Bool, shared: Bool, pinned: Bool, dirty: Bool
  )? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    let slot = entries[entryIndex(object, page: page)].page
    if slot < 0 { return (false, false, false, false) }
    return (true, pages[slot].references > 1, pages[slot].pins != 0, pages[slot].dirty)
  }
}
