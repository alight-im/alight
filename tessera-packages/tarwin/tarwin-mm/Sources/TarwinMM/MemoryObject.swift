import KCore

public enum MemoryObjectKind: UInt8, Equatable, Sendable {
  case empty = 0
  case anonymous = 1
  case file = 2
  case clone = 3
  case physical = 4
  case contiguous = 5
  case code = 6
  /// A window whose entries write through to another memory object. Shared is
  /// a view kind, not a backing kind; backing remains anonymous/file/clone/
  /// physical/contiguous/code in the target object.
  case shared = 7
}

/// The only clients permitted to create physical memory objects. The handle
/// type determines which DeviceKit or firmware owner may consume it; anonymous
/// RAM and DMA-contiguous memory never use this authority.
public enum PhysicalMemoryUse: UInt8, Equatable, Sendable {
  case mmioRange = 1
  case firmwareTable = 2
}

public typealias MemoryCachePolicy = KCore.MemoryCachePolicy

public struct MemoryObjectHandle: Equatable, Sendable {
  public let slot: Int
  fileprivate let generation: UInt64

  init(slot: Int, generation: UInt64) {
    self.slot = slot
    self.generation = generation
  }
}

/// Opaque identity of one resident physical frame, valid only while an object
/// entry continues to hold that frame. Equality lets a process integrator
/// deduplicate clone/slice aliases before applying cross-process ownership.
public struct ResidentPage: Equatable, Sendable {
  fileprivate let frame: Int
}

public struct MemoryObjectRecord {
  fileprivate var kind = MemoryObjectKind.empty
  fileprivate var pages = 0
  fileprivate var generation: UInt64 = 0
  fileprivate var physicalBase: UInt64 = 0
  fileprivate var physicalUse: PhysicalMemoryUse?
  fileprivate var cachePolicy = MemoryCachePolicy.writeBack
  fileprivate var cachePolicyGeneration: UInt64 = 0
  fileprivate var everMapped = false
  fileprivate var purge = PurgeState(isVolatile: false, lost: false)
  fileprivate var sealed = false
  fileprivate var fileObject: UInt64 = 0
  fileprivate var fileSize: UInt64 = 0
  /// Absolute file offset of page zero in a private file window.
  fileprivate var fileOffset: UInt64 = 0
  fileprivate var fileLastAccess = -1
  fileprivate var fileAccessStride: UInt64 = 0
  fileprivate var fileAccessPattern = FileAccessPattern.random
  /// Next record in the empty-object list while `kind` is empty; -1 ends it.
  fileprivate var freeNext = -1
  /// Number of shared-slice entries targeting this object. A positive count
  /// is an ownership reference: the object cannot be finalized while any
  /// window still aliases its entries.
  fileprivate var sliceReferences: UInt64 = 0
  public init() {}
}

public struct MemoryObjectPage {
  fileprivate var page = -1
  fileprivate var compressed: CompressedPage?
  fileprivate var compressedTagged = false
  fileprivate var swapSlot = -1
  fileprivate var swapNonce: UInt64 = 0
  fileprivate var fileLease: UInt64 = 0
  fileprivate var leasePhysical: UInt64 = 0
  fileprivate var leaseDirty = false
  fileprivate var leaseWritable = false
  /// A private file page explicitly reset to zero rather than the file.
  fileprivate var privateZero = false
  /// Pin count belonging to this object entry. For a shared-slice alias the
  /// count belongs to the slice; the backing lease or frame carries the total.
  fileprivate var filePins: UInt64 = 0
  /// Resident-frame pins belonging to this object entry. MemoryPageSlot.pins
  /// remains the backing-wide DMA wiring count.
  fileprivate var framePins: UInt64 = 0
  /// Live sealed shared slices that protect this backing page.
  fileprivate var writeSealReferences: UInt64 = 0
  /// File-lease DMA pins held through shared-slice aliases of this backing
  /// page. The aggregate is ownership metadata on the backing entry: pin and
  /// unpin update it in the same serialized operation as the owning view's
  /// count, so lease lifetime never scans unrelated objects.
  fileprivate var aliasFilePins: UInt64 = 0
  /// Shared-slice entries targeting this backing page. Unlike backing bytes,
  /// this ownership count survives decommit and volatile discard: a hole in a
  /// live shared window still pins the object's shape against resize.
  fileprivate var aliasReferences: UInt64 = 0
  /// Write-through alias target. Nonnegative object/page means this entry
  /// owns no backing fields itself; every access resolves the target entry.
  fileprivate var aliasObject = -1
  fileprivate var aliasPage = -1
  /// Transient mark for one serialized footprint pass. It is not backing
  /// state: a pass clears every mark it can set before returning, so no
  /// allocation or per-pass generation is needed.
  fileprivate var footprintMarked = false
  public init() {}
}

private struct ScratchFrameBuffer: ByteBuffer {
  let bytes: UnsafeMutableBufferPointer<UInt8>
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

/// Caller-injected file pager binding: pin one file-cache page lease for a
/// file object identity at a page-aligned offset, valid byte count, page size
/// and access type. The closure owns all TRFS interaction; the memory manager
/// only validates and holds the lease. A lease with token zero is a pin
/// failure.
public typealias FilePagePin = (
  _ object: UInt64, _ offset: UInt64, _ validBytes: UInt64, _ pageSize: UInt64, _ write: Bool
) -> FilePageLease

/// Release one file-cache lease. `dirty` reports whether the page was written
/// while leased, which is exactly the pager's writeback discipline.
public typealias FilePageUnpin = (_ token: UInt64, _ dirty: Bool) -> Void

/// Atomically upgrade one read lease to the pager's exclusive writable lease.
/// The token and frame identity are preserved. This is a distinct operation
/// because unpinning before unmapping/TLB invalidation would violate lease
/// lifetime; write access must never be implemented as release-plus-repin.
public typealias FilePageUpgrade = (_ token: UInt64) -> FilePageLease

public struct MemoryPageSlot {
  fileprivate var references = 0
  fileprivate var pins = 0
  fileprivate var dirty = false
  fileprivate var accessAge: UInt8 = 0
  /// Next slot in the ordinary free-page list while `references` is zero;
  /// -1 terminates the list. Reserved and physical frames never join it.
  fileprivate var ordinaryFreeNext = -1
  /// Length of a free contiguous-reserve run, duplicated at its first and
  /// last frame so release can merge both neighbours in constant time.
  fileprivate var contiguousRunLength = 0
  /// AVL links used only at the first frame of a free contiguous run. The
  /// tree is keyed by run length and then address, so allocation lower-bounds
  /// the required length instead of scanning unrelated holes.
  fileprivate var contiguousLeft = -1
  fileprivate var contiguousRight = -1
  fileprivate var contiguousHeight: UInt8 = 0
  fileprivate var tags = InlineArray<512, UInt8>(repeating: 0)
  public init() {}
}

/// Physical-memory allocator index in caller-owned storage. The space owns
/// no heap memory, so even the free-list head and count live outside the
/// noncopyable space value. Initialization builds the index once; allocation
/// and release then update it with each page operation.
public struct MemoryObjectSpaceIndex {
  public fileprivate(set) var ordinaryFreeHead = -1
  public fileprivate(set) var ordinaryFreeCount = 0
  public fileprivate(set) var objectFreeHead = -1
  public fileprivate(set) var objectFreeCount = 0
  /// Root of the contiguous-reserve free-run AVL; nodes are run-head page
  /// slots. -1 means no reserve run is free.
  public fileprivate(set) var contiguousFreeRoot = -1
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
  private let index: UnsafeMutablePointer<MemoryObjectSpaceIndex>
  private let contiguousReserve: UnsafeBufferPointer<UInt64>?
  private let physicalMemory: UnsafeBufferPointer<UInt64>?
  public let pageCapacity: Int
  public let pageSize: Int

  public init?(
    objects: UnsafeMutableBufferPointer<MemoryObjectRecord>,
    entries: UnsafeMutableBufferPointer<MemoryObjectPage>,
    pages: UnsafeMutableBufferPointer<MemoryPageSlot>,
    bytes: UnsafeMutableRawBufferPointer,
    index: UnsafeMutablePointer<MemoryObjectSpaceIndex>,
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
    var ordinaryFreeHead = -1
    var ordinaryFreeCount = 0
    for page in stride(from: pages.count - 1, through: 0, by: -1) {
      let reserved = contiguousReserve.map {
        $0[page / 64] & (UInt64(1) << UInt64(page % 64)) != 0
      } ?? false
      let physical = physicalMemory.map {
        $0[page / 64] & (UInt64(1) << UInt64(page % 64)) != 0
      } ?? false
      if !reserved && !physical {
        pages[page].ordinaryFreeNext = ordinaryFreeHead
        ordinaryFreeHead = page
        ordinaryFreeCount += 1
      }
    }
    index.pointee.ordinaryFreeHead = ordinaryFreeHead
    index.pointee.ordinaryFreeCount = ordinaryFreeCount
    var objectFreeHead = -1
    for object in stride(from: objects.count - 1, through: 0, by: -1) {
      objects[object].freeNext = objectFreeHead
      objectFreeHead = object
    }
    index.pointee.objectFreeHead = objectFreeHead
    index.pointee.objectFreeCount = objects.count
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
    self.index = index
    self.contiguousReserve = contiguousReserve
    self.physicalMemory = physicalMemory
    self.pageCapacity = pageCapacity
    self.pageSize = pageSize

    index.pointee.contiguousFreeRoot = -1
    var runStart = -1
    for page in 0...pages.count {
      let freeRunFrame = page < pages.count && pageReserved(page) && !pagePhysical(page)
      if freeRunFrame && runStart < 0 { runStart = page }
      if !freeRunFrame && runStart >= 0 {
        insertContiguousRun(start: runStart, length: page - runStart)
        runStart = -1
      }
    }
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

  /// First empty object record from the caller-owned index. The slot is not
  /// claimed until creation can no longer fail, so validation never has to
  /// roll allocator metadata back.
  private func emptyObjectSlot() -> Int? {
    let slot = index.pointee.objectFreeHead
    guard slot >= 0, objects.indices.contains(slot), objects[slot].kind == .empty,
      index.pointee.objectFreeCount != 0, objects[slot].generation != .max
    else { return nil }
    return slot
  }

  /// Claim a previously validated empty object record in constant time.
  private func claimEmptyObject(_ slot: Int) {
    index.pointee.objectFreeHead = objects[slot].freeNext
    index.pointee.objectFreeCount -= 1
    objects[slot].freeNext = -1
  }


  /// Resolve a possibly aliased object page to the object entry that owns its
  /// backing state. Shared slices are flattened at creation, so the loop is
  /// an invariant check rather than the expected representation.
  private func backingLocation(_ object: Int, page: Int) -> (object: Int, page: Int, index: Int)? {
    var currentObject = object
    var currentPage = page
    for _ in 0...objects.count {
      guard objects.indices.contains(currentObject), currentPage >= 0,
        currentPage < objects[currentObject].pages
      else { return nil }
      let index = entryIndex(currentObject, page: currentPage)
      let aliasObject = entries[index].aliasObject
      if aliasObject < 0 { return (currentObject, currentPage, index) }
      guard objects.indices.contains(aliasObject), entries[index].aliasPage >= 0 else { return nil }
      currentObject = aliasObject
      currentPage = entries[index].aliasPage
    }
    return nil
  }

  /// Whether every page in the view can be modified, including through a
  /// shared slice whose backing object has since been sealed.
  public borrowing func permitsWriting(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        !objects[location.object].sealed, entries[location.index].writeSealReferences == 0
      else { return false }
    }
    return true
  }

  /// Whether a file-cache lease is pinned by its owner or a shared slice.
  /// Alias pins are reverse ownership metadata on this backing entry, so the
  /// check is proportional to the page being examined rather than to every
  /// object in the space.
  private func fileLeaseIsPinned(_ object: Int, page: Int) -> Bool {
    let entry = entries[entryIndex(object, page: page)]
    return entry.filePins != 0 || entry.aliasFilePins != 0
  }

  /// Whether shrinking `object` to `newCount` would cut underneath any shared
  /// slice. Aliased pages stay live windows, so the resize is Busy rather
  /// than silently changing them into holes.
  private func aliasBlocksResize(_ object: Int, newCount: Int) -> Bool {
    // Reverse alias ownership lives on the backing entries themselves. The
    // check is therefore proportional to the portion of this object being
    // removed, never to unrelated objects or their pages.
    guard newCount < objects[object].pages else { return false }
    for page in newCount..<objects[object].pages {
      if entries[entryIndex(object, page: page)].aliasReferences != 0 { return true }
    }
    return false
  }

  /// Replace backing state while preserving shape ownership. Shared-slice
  /// reverse references are not data backing: decommit, volatile discard and
  /// file-lease release may empty the page, but they must not make a live
  /// window invisible to resize.
  private func replaceBackingEntry(_ index: Int, with replacement: MemoryObjectPage) {
    var entry = replacement
    entry.aliasReferences = entries[index].aliasReferences
    entries[index] = entry
  }

  /// Whether shrinking the object would cut off pages used by shared slices.
  public borrowing func sharedSliceBlocksResize(
    _ handle: MemoryObjectHandle, pages count: Int
  ) -> Bool {
    guard count >= 0, let object = objectIndex(handle) else { return false }
    return aliasBlocksResize(object, newCount: count)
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

  private func copyTagsToScratch(_ page: Int, scratch: UnsafeMutableBufferPointer<UInt8>) {
    for byte in 0..<(pageSize / 32) {
      scratch[pageSize + byte] = pages[page].tags[byte]
    }
  }

  private func copyTagsFromScratch(_ page: Int, scratch: UnsafeMutableBufferPointer<UInt8>) {
    for byte in 0..<(pageSize / 32) {
      pages[page].tags[byte] = scratch[pageSize + byte]
    }
  }

  private func tagsZero(_ page: Int) -> Bool {
    for byte in 0..<(pageSize / 32) where pages[page].tags[byte] != 0 { return false }
    return true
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
    index.pointee.ordinaryFreeCount
  }

  /// Allocate one ordinary frame in constant time. The free list is built
  /// once at initialization and threaded through otherwise unused metadata in
  /// free page slots; it never scans memory that is already in use.
  private func allocatePage() -> Int? {
    let page = index.pointee.ordinaryFreeHead
    guard page >= 0, pages.indices.contains(page), pages[page].references == 0,
      pageOrdinary(page), index.pointee.ordinaryFreeCount != 0
    else { return nil }
    index.pointee.ordinaryFreeHead = pages[page].ordinaryFreeNext
    index.pointee.ordinaryFreeCount -= 1
    pages[page].ordinaryFreeNext = -1
    pages[page].references = 1
    pages[page].pins = 0
    pages[page].dirty = false
    pages[page].accessAge = 255
    clearTags(page)
    zeroPage(page)
    return page
  }

  private func contiguousHeight(_ node: Int) -> Int {
    node < 0 ? 0 : Int(pages[node].contiguousHeight)
  }

  private func updateContiguousHeight(_ node: Int) {
    pages[node].contiguousHeight = UInt8(
      1 + max(
        contiguousHeight(pages[node].contiguousLeft),
        contiguousHeight(pages[node].contiguousRight)))
  }

  private func contiguousBefore(_ first: Int, _ second: Int) -> Bool {
    let firstLength = pages[first].contiguousRunLength
    let secondLength = pages[second].contiguousRunLength
    if firstLength != secondLength { return firstLength < secondLength }
    return first < second
  }

  private func rotateContiguousLeft(_ root: Int) -> Int {
    let right = pages[root].contiguousRight
    let transferred = pages[right].contiguousLeft
    pages[root].contiguousRight = transferred
    pages[right].contiguousLeft = root
    updateContiguousHeight(root)
    updateContiguousHeight(right)
    return right
  }

  private func rotateContiguousRight(_ root: Int) -> Int {
    let left = pages[root].contiguousLeft
    let transferred = pages[left].contiguousRight
    pages[root].contiguousLeft = transferred
    pages[left].contiguousRight = root
    updateContiguousHeight(root)
    updateContiguousHeight(left)
    return left
  }

  private func rebalancedContiguous(_ root: Int) -> Int {
    updateContiguousHeight(root)
    let balance = contiguousHeight(pages[root].contiguousLeft)
      - contiguousHeight(pages[root].contiguousRight)
    if balance > 1 {
      let left = pages[root].contiguousLeft
      if contiguousHeight(pages[left].contiguousLeft)
        < contiguousHeight(pages[left].contiguousRight)
      {
        pages[root].contiguousLeft = rotateContiguousLeft(left)
      }
      return rotateContiguousRight(root)
    }
    if balance < -1 {
      let right = pages[root].contiguousRight
      if contiguousHeight(pages[right].contiguousRight)
        < contiguousHeight(pages[right].contiguousLeft)
      {
        pages[root].contiguousRight = rotateContiguousRight(right)
      }
      return rotateContiguousLeft(root)
    }
    return root
  }

  /// Insert one free-run head ordered by length and then address. Physical
  /// memory is bounded well below 2^64 frames, so even a hugely fragmented
  /// reserve keeps this recursion inside the fixed kernel stack bound.
  private func insertContiguousNode(_ root: Int, node: Int) -> Int {
    guard root >= 0 else { return node }
    if contiguousBefore(node, root) {
      pages[root].contiguousLeft = insertContiguousNode(pages[root].contiguousLeft, node: node)
    } else {
      pages[root].contiguousRight = insertContiguousNode(pages[root].contiguousRight, node: node)
    }
    return rebalancedContiguous(root)
  }

  private func removeMinimumContiguous(_ root: Int) -> (minimum: Int, root: Int) {
    let left = pages[root].contiguousLeft
    guard left >= 0 else { return (root, pages[root].contiguousRight) }
    let removed = removeMinimumContiguous(left)
    pages[root].contiguousLeft = removed.root
    return (removed.minimum, rebalancedContiguous(root))
  }

  private func removeContiguousNode(_ root: Int, start: Int) -> Int {
    guard root >= 0 else { return -1 }
    if start != root {
      if contiguousBefore(start, root) {
        pages[root].contiguousLeft = removeContiguousNode(pages[root].contiguousLeft, start: start)
      } else {
        pages[root].contiguousRight = removeContiguousNode(pages[root].contiguousRight, start: start)
      }
      return rebalancedContiguous(root)
    }
    let left = pages[root].contiguousLeft
    let right = pages[root].contiguousRight
    if left < 0 { return right }
    if right < 0 { return left }
    let successor = removeMinimumContiguous(right)
    pages[successor.minimum].contiguousLeft = left
    pages[successor.minimum].contiguousRight = successor.root
    return rebalancedContiguous(successor.minimum)
  }

  /// Publish one maximal free run. Its length lives at both edges; only the
  /// head occupies the size-ordered AVL. Interior frames carry no index work.
  private func insertContiguousRun(start: Int, length: Int) {
    guard length > 0, start >= 0, start <= pages.count - length else { return }
    let end = start + length - 1
    pages[start].contiguousRunLength = length
    pages[end].contiguousRunLength = length
    pages[start].contiguousLeft = -1
    pages[start].contiguousRight = -1
    pages[start].contiguousHeight = 1
    index.pointee.contiguousFreeRoot = insertContiguousNode(
      index.pointee.contiguousFreeRoot, node: start)
  }

  private func removeContiguousRun(start: Int) -> Int? {
    guard pages.indices.contains(start) else { return nil }
    let length = pages[start].contiguousRunLength
    guard length > 0, start <= pages.count - length,
      pages[start + length - 1].contiguousRunLength == length
    else { return nil }
    index.pointee.contiguousFreeRoot = removeContiguousNode(
      index.pointee.contiguousFreeRoot, start: start)
    let end = start + length - 1
    pages[start].contiguousRunLength = 0
    pages[end].contiguousRunLength = 0
    pages[start].contiguousLeft = -1
    pages[start].contiguousRight = -1
    pages[start].contiguousHeight = 0
    return length
  }

  /// First run in length/address order whose length is at least `count`.
  /// The probe count is diagnostic evidence that allocation cost is tree
  /// depth, never the number of unrelated holes elsewhere in the reserve.
  private func contiguousCandidate(
    _ count: Int, probes: UnsafeMutablePointer<Int>? = nil
  ) -> Int? {
    var node = index.pointee.contiguousFreeRoot
    var candidate = -1
    while node >= 0 {
      probes?.pointee += 1
      if pages[node].contiguousRunLength >= count {
        candidate = node
        node = pages[node].contiguousLeft
      } else {
        node = pages[node].contiguousRight
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// Claim the head of one indexed free run, leaving any tail indexed as a
  /// shorter run. Validation and index removal happen before the first frame
  /// is marked owned, so failure cannot strand a half-claimed run.
  private func claimContiguousRunAt(_ start: Int, count: Int) -> Bool {
    guard count > 0, pages.indices.contains(start), start <= pages.count - count,
      pages[start].references == 0, pageReserved(start), !pagePhysical(start),
      pages[start].contiguousRunLength >= count,
      let length = removeContiguousRun(start: start)
    else { return false }
    for page in start..<start + count { claimContiguousPage(page) }
    if length > count {
      insertContiguousRun(start: start + count, length: length - count)
    }
    return true
  }

  /// Diagnostic evidence that contiguous allocation follows the AVL lower
  /// bound rather than scanning unrelated reserve holes. Production code does
  /// not expose or depend on this count.
  borrowing func contiguousAllocationProbeCount(_ count: Int) -> Int {
    var probes = 0
    _ = contiguousCandidate(count, probes: &probes)
    return probes
  }

  /// Allocate a contiguous reserve extent through the length-indexed free-run
  /// tree. This is a best-fit-by-length policy rather than a scan for the
  /// lowest address; either satisfies the reserve contract, and the indexed
  /// choice keeps cost logarithmic as fragmentation grows.
  private func allocateContiguousPages(_ count: Int) -> Int? {
    guard count > 0, count <= pages.count,
      let start = contiguousCandidate(count),
      claimContiguousRunAt(start, count: count)
    else { return nil }
    return start
  }

  /// Return one reserve frame, merging constant-time with the maximal free
  /// runs immediately before and after it. Edge duplication means neither
  /// merge nor a later split walks the run it changes.
  private func releaseContiguousPage(_ page: Int) {
    var start = page
    var length = 1
    if page > 0, pages[page - 1].references == 0, pageReserved(page - 1),
      !pagePhysical(page - 1)
    {
      let leftLength = pages[page - 1].contiguousRunLength
      guard leftLength > 0, leftLength <= page,
        let removedLeft = removeContiguousRun(start: page - leftLength)
      else { return }
      start = page - leftLength
      length += removedLeft
    }
    if page + 1 < pages.count, pages[page + 1].references == 0, pageReserved(page + 1),
      !pagePhysical(page + 1)
    {
      let rightStart = page + 1
      let rightLength = pages[rightStart].contiguousRunLength
      guard rightLength > 0, rightStart <= pages.count - rightLength,
        let removedRight = removeContiguousRun(start: rightStart)
      else { return }
      length += removedRight
    }
    insertContiguousRun(start: start, length: length)
  }

  private func claimContiguousPage(_ page: Int) {
    pages[page].references = 1
    pages[page].pins = 0
    pages[page].dirty = false
    clearTags(page)
    zeroPage(page)
  }

  /// Resize a physically contiguous object without moving its existing base.
  /// Shrinking releases exactly the removed tail back to the reserve. Growth
  /// is in-place: a DMA object cannot silently change physical addresses, so
  /// it succeeds only while the adjacent reserve frames are free. A zero-page
  /// object has no base to preserve and allocates a fresh run if grown again.
  private func resizeContiguous(_ object: Int, pages count: Int) -> Bool {
    let oldCount = objects[object].pages
    if count == oldCount { return true }
    if objects[object].physicalBase == 0,
      (0..<oldCount).allSatisfy({ entries[entryIndex(object, page: $0)].page < 0 })
    {
      if count < oldCount {
        for page in count..<oldCount { entries[entryIndex(object, page: page)] = MemoryObjectPage() }
        objects[object].pages = count
        return true
      }
      guard let start = allocateContiguousPages(count) else { return false }
      for page in 0..<count { entries[entryIndex(object, page: page)].page = start + page }
      objects[object].physicalBase = UInt64(start) * UInt64(pageSize)
      objects[object].pages = count
      return true
    }
    if count < oldCount {
      for page in count..<oldCount {
        let entry = entries[entryIndex(object, page: page)]
        guard entry.aliasObject < 0, entry.compressed == nil, entry.swapSlot < 0,
          entry.fileLease == 0, entry.framePins == 0, entry.filePins == 0,
          entry.page >= 0, pages[entry.page].pins == 0
        else { return false }
      }
      for page in count..<oldCount {
        let index = entryIndex(object, page: page)
        releasePage(entries[index].page)
        entries[index] = MemoryObjectPage()
      }
      objects[object].pages = count
      if count == 0 { objects[object].physicalBase = 0 }
      return true
    }

    let additional = count - oldCount
    if oldCount == 0 {
      guard let start = allocateContiguousPages(count) else { return false }
      for page in 0..<count {
        entries[entryIndex(object, page: page)].page = start + page
      }
      objects[object].physicalBase = UInt64(start * pageSize)
      objects[object].pages = count
      return true
    }

    guard objects[object].physicalBase % UInt64(pageSize) == 0 else { return false }
    let first = Int(objects[object].physicalBase / UInt64(pageSize))
    guard first <= pages.count - oldCount else { return false }
    for page in 0..<oldCount {
      let entry = entries[entryIndex(object, page: page)]
      guard entry.aliasObject < 0, entry.page == first + page else { return false }
    }
    let extensionStart = first + oldCount
    guard extensionStart <= pages.count - additional else { return false }
    guard claimContiguousRunAt(extensionStart, count: additional) else { return false }
    for page in oldCount..<count {
      entries[entryIndex(object, page: page)].page = first + page
    }
    objects[object].pages = count
    return true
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
      if pageOrdinary(page) {
        pages[page].ordinaryFreeNext = index.pointee.ordinaryFreeHead
        index.pointee.ordinaryFreeHead = page
        index.pointee.ordinaryFreeCount += 1
      } else if pageReserved(page) && !pagePhysical(page) {
        releaseContiguousPage(page)
      }
    }
  }

  public borrowing func create(
    kind: MemoryObjectKind, pages count: Int, physicalBase: UInt64? = nil,
    physicalUse: PhysicalMemoryUse? = nil, fileObject: UInt64 = 0, fileSize: UInt64 = 0
  ) -> MemoryObjectHandle? {
    // File objects must bind the TRFS pager object identity and byte size at
    // creation: a file object without its binding would silently serve
    // demand-zero pages as file content. The page count is exactly the size
    // rounding; the pager zeroes the final partial page tail.
    guard kind != .empty && kind != .clone, count >= 0, count <= pageCapacity,
      let slot = emptyObjectSlot()
    else { return nil }
    if kind == .file {
      guard fileObject != 0, fileSize != 0, physicalBase == nil, physicalUse == nil,
        count != 0, fileSize <= UInt64(count) * UInt64(pageSize),
        fileSize > UInt64(count - 1) * UInt64(pageSize)
      else { return nil }
    } else {
      guard fileObject == 0, fileSize == 0 else { return nil }
    }
    var physicalFirstPage = -1
    var contiguousFirstPage = -1
    if kind == .physical {
      guard let physicalBase, alignedTo(physicalBase, alignment: UInt64(pageSize)),
        physicalUse != nil, count != 0
      else { return nil }
      let first = physicalBase / UInt64(pageSize)
      guard first <= UInt64(Int.max), count <= pages.count else { return nil }
      physicalFirstPage = Int(first)
      guard physicalFirstPage <= pages.count - count else { return nil }
      for page in physicalFirstPage..<physicalFirstPage + count {
        guard pagePhysical(page), pages[page].references == 0 else { return nil }
      }
    } else if kind == .contiguous {
      // A contiguous object is the owner of whatever free reserve run the
      // object space selects. User creation cannot choose a physical base:
      // the base is derived from that run after allocation, never supplied
      // through the syscall surface.
      guard physicalBase == nil, physicalUse == nil, count != 0,
        let base = allocateContiguousPages(count)
      else { return nil }
      contiguousFirstPage = base
    } else if physicalBase != nil || physicalUse != nil { return nil }
    claimEmptyObject(slot)
    objects[slot].kind = kind
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = kind == .contiguous
      ? UInt64(contiguousFirstPage) * UInt64(pageSize) : physicalBase ?? 0
    objects[slot].physicalUse = physicalUse
    objects[slot].cachePolicy = kind == .physical ? .device : .writeBack
    objects[slot].everMapped = false
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    objects[slot].fileObject = kind == .file ? fileObject : 0
    objects[slot].fileSize = kind == .file ? fileSize : 0
    objects[slot].fileOffset = 0
    objects[slot].fileLastAccess = -1
    objects[slot].fileAccessStride = 0
    objects[slot].fileAccessPattern = .random
    if kind == .contiguous {
      for page in 0..<count {
        entries[entryIndex(slot, page: page)].page = contiguousFirstPage + page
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

  private func destroyInternal(
    _ handle: MemoryObjectHandle,
    validateCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    validateSwap: (Int, UInt64) -> Bool,
    dropSwap: (Int) -> Bool,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), objects[object].kind != .empty else { return false }
    // Shared slices are object-lifetime references. Finalizing the parent
    // while one exists would leave the child aliasing reused object storage,
    // so destruction is fail-closed until every window is destroyed first.
    guard objects[object].sliceReferences == 0 else { return false }
    for page in 0..<objects[object].pages {
      let entry = entries[entryIndex(object, page: page)]
      if entry.framePins != 0 || entry.filePins != 0 { return false }
      if entry.aliasObject >= 0 {
        guard let location = backingLocation(object, page: page),
          entries[location.index].aliasReferences != 0
        else { return false }
        if objects[object].sealed {
          guard entries[location.index].writeSealReferences != 0
          else { return false }
        }
        continue
      }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      if let compressed = entry.compressed, !validateCompressed(compressed) { return false }
      if entry.swapSlot >= 0, !validateSwap(entry.swapSlot, entry.swapNonce) { return false }
    }
    if objects[object].kind != .shared {
      if leaseBlocking(object, pageRange: 0..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: 0..<objects[object].pages, unpinFilePage: unpinFilePage)
      }
    }
    for page in 0..<objects[object].pages {
      let index = entryIndex(object, page: page)
      let entry = entries[index]
      if entry.aliasObject >= 0 {
        let backing = entryIndex(entry.aliasObject, page: entry.aliasPage)
        if objects[object].sealed {
          entries[backing].writeSealReferences -= 1
        }
        entries[backing].aliasReferences -= 1
        objects[entry.aliasObject].sliceReferences -= 1
      } else {
        if entry.page >= 0 { releasePage(entry.page) }
        if let compressed = entry.compressed { _ = dropCompressed(compressed) }
        if entry.swapSlot >= 0 { _ = dropSwap(entry.swapSlot) }
      }
      entries[index] = MemoryObjectPage()
    }
    objects[object].kind = .empty
    objects[object].pages = 0
    objects[object].physicalBase = 0
    objects[object].sealed = false
    objects[object].sliceReferences = 0
    objects[object].freeNext = index.pointee.objectFreeHead
    index.pointee.objectFreeHead = object
    index.pointee.objectFreeCount += 1
    return true
  }

  /// Destroy an object that does not reference compressed storage. Compressed
  /// objects must use the pool-aware overload so their final block reference
  /// is dropped rather than leaked.
  public borrowing func destroy(
    _ handle: MemoryObjectHandle, unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    destroyInternal(
      handle, validateCompressed: { _ in false }, dropCompressed: { _ in false },
      validateSwap: { _, _ in false }, dropSwap: { _ in false }, unpinFilePage: unpinFilePage)
  }

  public borrowing func destroy(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    destroyInternal(
      handle,
      validateCompressed: { pool.codec($0) != nil },
      dropCompressed: { pool.discard($0) },
      validateSwap: { _, _ in false },
      dropSwap: { _ in false },
      unpinFilePage: unpinFilePage
    )
  }

  /// Destroy an object whose pages may be compressed, swapped, or both. Swap
  /// references are validated against their publication nonce before anything
  /// is dropped, so a stale or reused slot can never be retired by mistake.
  public borrowing func destroy(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger, unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    destroyInternal(
      handle,
      validateCompressed: { pool.codec($0) != nil },
      dropCompressed: { pool.discard($0) },
      validateSwap: { slot, nonce in
        ledger.nonce(slot) == nonce && ledger.metadata(slot) != nil
      },
      dropSwap: { ledger.retire($0) },
      unpinFilePage: unpinFilePage
    )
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

  private func rollbackClone(
    _ slot: Int, before limit: Int, dropCompressed: (CompressedPage) -> Bool,
    dropSwap: (Int) -> Bool
  ) {
    for page in 0..<limit {
      let index = entryIndex(slot, page: page)
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = dropCompressed(compressed) }
      if entry.swapSlot >= 0 { _ = dropSwap(entry.swapSlot) }
      entries[index] = MemoryObjectPage()
    }
  }

  private func cloneInternal(
    _ parent: MemoryObjectHandle,
    retainCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    retainSwap: (Int) -> Bool,
    dropSwap: (Int) -> Bool
  ) -> MemoryObjectHandle? {
    cloneWindow(
      parent, offset: 0, count: nil,
      retainCompressed: retainCompressed, dropCompressed: dropCompressed,
      retainSwap: retainSwap, dropSwap: dropSwap)
  }

  /// Copy-on-write snapshot of the page window [offset, offset+count) of the
  /// parent. The clone's page i aliases the parent's page offset+i under the
  /// same copy-on-write discipline as a full clone: write faults and object
  /// writes snapshot into private frames, shared frames are never dirtied
  /// through either object. A nil count clones to the parent's end.
  private func cloneWindow(
    _ parent: MemoryObjectHandle, offset: Int, count requestedCount: Int?,
    retainCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    retainSwap: (Int) -> Bool,
    dropSwap: (Int) -> Bool
  ) -> MemoryObjectHandle? {
    // File-backed clones are private file mappings. Cache leases themselves
    // are not copied: doing so would hand two owners one lease token. A hole
    // in the clone names the same immutable file object and faults back
    // through the pager, while write faults snapshot the cache page into a
    // private anonymous frame.
    guard let source = objectIndex(parent),
      objects[source].kind != .physical,
      offset >= 0, offset <= objects[source].pages,
      let slot = emptyObjectSlot()
    else { return nil }
    let count = requestedCount ?? (objects[source].pages - offset)
    guard count >= 0, count <= objects[source].pages - offset, count <= pageCapacity
    else { return nil }
    // Shared slices resolve to their backing entries first. File windows
    // retain the corresponding absolute offset for later pager faults.
    let firstBacking = count == 0 ? nil : backingLocation(source, page: offset)
    var fileOffset: UInt64 = 0
    if count != 0 {
      guard let firstBacking else { return nil }
      if fileBacked(firstBacking.object) {
        guard let firstOffset = filePageOffset(firstBacking.object, page: firstBacking.page)
        else { return nil }
        fileOffset = firstOffset
        for page in 0..<count {
          guard let location = backingLocation(source, page: offset + page),
            location.object == firstBacking.object,
            location.page == firstBacking.page + page
          else { return nil }
        }
      }
    } else if fileBacked(source) {
      fileOffset = objects[source].fileOffset
    }
    for page in 0..<count {
      guard let location = backingLocation(source, page: offset + page),
        objects[location.object].kind != .physical
      else {
        rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
        return nil
      }
      var sourceEntry = entries[location.index]
      let destination = entryIndex(slot, page: page)
      entries[destination] = MemoryObjectPage()
      if sourceEntry.filePins != 0
        || (sourceEntry.fileLease != 0 && fileLeaseIsPinned(location.object, page: location.page))
      {
        rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
        return nil
      }
      var retainedCompressed: CompressedPage?
      if let compressed = sourceEntry.compressed {
        guard retainCompressed(compressed) else {
          rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
          return nil
        }
        retainedCompressed = compressed
      }
      var retainedSwap = false
      if sourceEntry.swapSlot >= 0 {
        guard retainSwap(sourceEntry.swapSlot) else {
          if let compressed = retainedCompressed { _ = dropCompressed(compressed) }
          rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
          return nil
        }
        retainedSwap = true
      }
      if sourceEntry.page >= 0 {
        // A pinned frame is wired for DMA by its owner. Cloning it would
        // share the pin count with an object that never took the pin, and
        // the clone unpin path could then drop the owner wiring while the
        // device is still using the frame. Clone fails closed instead.
        guard pages[sourceEntry.page].references != .max,
          pages[sourceEntry.page].pins == 0
        else {
          if let compressed = retainedCompressed { _ = dropCompressed(compressed) }
          if retainedSwap { _ = dropSwap(sourceEntry.swapSlot) }
          rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
          return nil
        }
        pages[sourceEntry.page].references += 1
      }
      sourceEntry.fileLease = 0
      sourceEntry.leasePhysical = 0
      sourceEntry.leaseDirty = false
      sourceEntry.leaseWritable = false
      sourceEntry.filePins = 0
      sourceEntry.framePins = 0
      sourceEntry.writeSealReferences = 0
      sourceEntry.aliasFilePins = 0
      sourceEntry.aliasReferences = 0
      entries[destination] = sourceEntry
    }
    claimEmptyObject(slot)
    objects[slot].kind = .clone
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = 0
    let metadataSource = firstBacking?.object ?? source
    objects[slot].fileObject = fileBacked(metadataSource) ? objects[metadataSource].fileObject : 0
    objects[slot].fileSize = fileBacked(metadataSource) ? objects[metadataSource].fileSize : 0
    objects[slot].fileOffset = fileOffset
    objects[slot].fileLastAccess = -1
    objects[slot].fileAccessStride = 0
    objects[slot].fileAccessPattern = .random
    objects[slot].cachePolicy = objects[source].cachePolicy
    objects[slot].everMapped = false
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    return MemoryObjectHandle(slot: slot, generation: objects[slot].generation)
  }

  /// Clone an object without compressed pages. The pool-aware overload is the
  /// general operation; this entry point deliberately fails rather than
  /// silently aliasing or dropping compressed-block ownership.
  public borrowing func clone(_ parent: MemoryObjectHandle) -> MemoryObjectHandle? {
    cloneInternal(
      parent, retainCompressed: { _ in false }, dropCompressed: { _ in false },
      retainSwap: { _ in false }, dropSwap: { _ in false })
  }

  public borrowing func clone(
    _ parent: MemoryObjectHandle, compressedPool pool: inout CompressedSegment
  ) -> MemoryObjectHandle? {
    cloneInternal(
      parent,
      retainCompressed: { pool.retain($0) },
      dropCompressed: { pool.discard($0) },
      retainSwap: { _ in false },
      dropSwap: { _ in false }
    )
  }

  /// Clone an object whose pages may be compressed, swapped, or both. Shared
  /// swap slots are retained exactly like shared compressed blocks.
  public borrowing func clone(
    _ parent: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger
  ) -> MemoryObjectHandle? {
    cloneInternal(
      parent,
      retainCompressed: { pool.retain($0) },
      dropCompressed: { pool.discard($0) },
      retainSwap: { ledger.retainSlot($0) },
      dropSwap: { ledger.retire($0) }
    )
  }

  /// Copy-on-write slice of the page window [offset, offset+count): the
  /// LibTessera SliceOptions.CopyOnWrite snapshot. Shared-window slices are
  /// not this operation — they alias without copy-on-write and the write
  /// path never silently drops that discipline. This entry point fails
  /// closed on compressed or swapped pages exactly like plain clone.
  public borrowing func sliceCopyOnWrite(
    _ parent: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    cloneWindow(
      parent, offset: offset, count: count,
      retainCompressed: { _ in false }, dropCompressed: { _ in false },
      retainSwap: { _ in false }, dropSwap: { _ in false })
  }

  /// Snapshot a page window while retaining compressed and swapped backing.
  public borrowing func sliceCopyOnWrite(
    _ parent: MemoryObjectHandle, offset: Int, count: Int,
    compressedPool pool: inout CompressedSegment, swapLedger ledger: inout SwapLedger
  ) -> MemoryObjectHandle? {
    cloneWindow(
      parent, offset: offset, count: count,
      retainCompressed: { pool.retain($0) }, dropCompressed: { pool.discard($0) },
      retainSwap: { ledger.retainSlot($0) }, dropSwap: { ledger.retire($0) })
  }


  /// Shared slice of the page window [offset, offset+count): every entry is
  /// a write-through alias of the ultimate parent entry. Unlike a clone this
  /// copies no backing reference, so holes materialized later through either
  /// object are the same backing. The alias references pin the parent object
  /// finalization, not the individual frames; DMA pins remain per object
  /// entry so one view can never release another view's wiring.
  public borrowing func sliceShared(
    _ parent: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    guard let source = objectIndex(parent), count > 0,
      offset >= 0, offset <= objects[source].pages,
      count <= objects[source].pages - offset, count <= pageCapacity,
      let slot = emptyObjectSlot()
    else { return nil }
    var physicalBase = objects[source].physicalBase
    if physicalBase != 0 {
      let byteOffset = UInt64(offset) * UInt64(pageSize)
      guard physicalBase <= UInt64.max - byteOffset else { return nil }
      physicalBase += byteOffset
    }
    var created = 0
    for page in 0..<count {
      guard let location = backingLocation(source, page: offset + page),
        objects[location.object].sliceReferences != .max
      else {
        for prior in 0..<created {
          let index = entryIndex(slot, page: prior)
          let target = entries[index].aliasObject
          if target >= 0 {
            objects[target].sliceReferences -= 1
            let backing = entryIndex(target, page: entries[index].aliasPage)
            entries[backing].aliasReferences -= 1
          }
          entries[index] = MemoryObjectPage()
        }
        return nil
      }
      var entry = MemoryObjectPage()
      entry.aliasObject = location.object
      entry.aliasPage = location.page
      guard entries[location.index].aliasReferences != .max else {
        for prior in 0..<created {
          let index = entryIndex(slot, page: prior)
          let target = entries[index].aliasObject
          if target >= 0 {
            objects[target].sliceReferences -= 1
            let backing = entryIndex(target, page: entries[index].aliasPage)
            entries[backing].aliasReferences -= 1
          }
          entries[index] = MemoryObjectPage()
        }
        return nil
      }
      objects[location.object].sliceReferences += 1
      entries[location.index].aliasReferences += 1
      entries[entryIndex(slot, page: page)] = entry
      created += 1
    }
    claimEmptyObject(slot)
    objects[slot].kind = .shared
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = physicalBase
    objects[slot].physicalUse = nil
    objects[slot].cachePolicy = objects[source].cachePolicy
    objects[slot].everMapped = false
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    objects[slot].fileObject = 0
    objects[slot].fileSize = 0
    objects[slot].fileOffset = 0
    objects[slot].fileLastAccess = -1
    objects[slot].fileAccessStride = 0
    objects[slot].fileAccessPattern = .random
    objects[slot].sliceReferences = 0
    return MemoryObjectHandle(slot: slot, generation: objects[slot].generation)
  }

  private func touch(_ page: Int) {
    if page >= 0 { pages[page].accessAge = 255 }
  }

  private func materialize(_ object: Int, page: Int) -> Int? {
    guard let location = backingLocation(object, page: page) else { return nil }
    let backingObject = location.object
    let entry = location.index
    let old = entries[entry].page
    if old < 0 {
      guard entries[entry].compressed == nil, entries[entry].swapSlot < 0 else { return nil }
      // File holes are file-cache content; zero-filling one would fabricate
      // file data. They become resident only through a pager lease.
      guard (!fileBacked(backingObject) || entries[entry].privateZero),
        entries[entry].fileLease == 0
      else { return nil }
      if objects[backingObject].kind == .contiguous {
        // Volatile contiguous discard is whole-object. Rematerialization must
        // therefore allocate one fresh run; partially filling holes would
        // silently break the object's physical contiguity.
        for residentPage in 0..<objects[backingObject].pages {
          let index = entryIndex(backingObject, page: residentPage)
          guard entries[index].page < 0, entries[index].compressed == nil,
            entries[index].swapSlot < 0, entries[index].fileLease == 0
          else { return nil }
        }
        guard let start = allocateContiguousPages(objects[backingObject].pages) else { return nil }
        for residentPage in 0..<objects[backingObject].pages {
          entries[entryIndex(backingObject, page: residentPage)].page = start + residentPage
        }
        objects[backingObject].physicalBase = UInt64(start) * UInt64(pageSize)
        return entries[entry].page
      }
      guard let allocated = allocatePage() else { return nil }
      entries[entry].page = allocated
      return allocated
    }
    if pages[old].references == 1 {
      touch(old)
      return old
    }
    if objects[backingObject].kind == .contiguous {
      // A write through the contiguous parent cannot move that parent to an
      // ordinary copy: every frame in the object must preserve its externally
      // meaningful contiguous placement. Preserve the snapshot instead by
      // retargeting every clone entry sharing this frame to one ordinary copy.
      var sharers = 0
      for owner in objects.indices where objects[owner].kind != .empty {
        for ownerPage in 0..<objects[owner].pages {
          if owner == backingObject && ownerPage == page { continue }
          let index = entryIndex(owner, page: ownerPage)
          if entries[index].aliasObject < 0 && entries[index].page == old { sharers += 1 }
        }
      }
      guard sharers != 0, pages[old].references == sharers + 1,
        let copy = allocatePage()
      else { return nil }
      pagePointer(copy).copyMemory(from: pagePointer(old), byteCount: pageSize)
      pages[copy].tags = pages[old].tags
      pages[copy].pins = 0
      pages[copy].dirty = false
      pages[copy].references = sharers
      for owner in objects.indices where objects[owner].kind != .empty {
        for ownerPage in 0..<objects[owner].pages {
          if owner == backingObject && ownerPage == page { continue }
          let index = entryIndex(owner, page: ownerPage)
          if entries[index].aliasObject < 0 && entries[index].page == old {
            entries[index].page = copy
          }
        }
      }
      pages[old].references = 1
      touch(old)
      return old
    }
    guard let copy = allocatePage() else { return nil }
    pagePointer(copy).copyMemory(from: pagePointer(old), byteCount: pageSize)
    pages[copy].tags = pages[old].tags
    pages[copy].pins = 0
    pages[copy].dirty = false
    pages[old].references -= 1
    entries[entry].page = copy
    return copy
  }

  /// Restore every compressed or swapped page in a range to residency.
  /// Demand-zero holes stay holes: restoration never materializes zero pages
  /// the caller did not ask for. Frame scratch is sliced per page because tag
  /// state — and therefore exact logical frame size — varies across entries.
  /// File-cache frame memory of a leased entry. In the host representation
  /// the lease's physical identity is the frame address itself: the kernel
  /// reads and writes frame memory directly, exactly like the hardware it
  /// models. The pager owns the frame and never reuses it while leased.
  private func leasePointer(_ physical: UInt64) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(bitPattern: UInt(physical))!
  }

  /// Lease validation for lifecycle operations: an entry holding a file-cache
  /// lease can only be released through the pager's unpin, so the operation
  /// fails closed when the caller supplies none. Unpinning cannot fail, so
  /// validation is the only gate.
  private func leaseBlocking(_ object: Int, pageRange: Range<Int>, unpinFilePage: FilePageUnpin?) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      let entry = entries[location.index]
      if entry.fileLease != 0
        && (fileLeaseIsPinned(location.object, page: location.page) || unpinFilePage == nil)
      { return true }
    }
    return false
  }

  private func releaseLeases(_ object: Int, pageRange: Range<Int>, unpinFilePage: FilePageUnpin) {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { continue }
      let index = location.index
      if entries[index].fileLease != 0 {
        unpinFilePage(entries[index].fileLease, entries[index].leaseDirty)
        entries[index].fileLease = 0
        entries[index].leasePhysical = 0
        entries[index].leaseDirty = false
        entries[index].leaseWritable = false
        entries[index].filePins = 0
        entries[index].framePins = 0
      }
    }
  }

  private func fileBacked(_ object: Int) -> Bool {
    objects[object].kind == .file || objects[object].fileObject != 0
  }

  private func filePageOffset(_ object: Int, page: Int) -> UInt64? {
    let (relative, multiplied) = UInt64(page).multipliedReportingOverflow(by: UInt64(pageSize))
    let (offset, added) = objects[object].fileOffset.addingReportingOverflow(relative)
    return multiplied || added ? nil : offset
  }

  private func fileValidBytes(_ object: Int, offset: UInt64) -> UInt64 {
    return min(UInt64(pageSize), objects[object].fileSize - offset)
  }

  /// Install or upgrade the lease for a shared file-cache page. A read lease
  /// is never written through; write access atomically upgrades it in the pager.
  /// The lease token and frame stay owned across the write-fault gate; they
  /// are never release-plus-repinned before unmapping or TLB invalidation.
  private func installFileLease(
    _ object: Int, page: Int, write: Bool,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?,
    upgradeFilePage: FilePageUpgrade?
  ) -> Bool {
    let index = entryIndex(object, page: page)
    if entries[index].fileLease != 0 {
      guard !write || entries[index].leaseWritable else {
        guard let upgradeFilePage else { return false }
        let token = entries[index].fileLease
        let physical = entries[index].leasePhysical
        let upgraded = upgradeFilePage(token)
        guard upgraded.token == token, upgraded.physical == physical,
          alignedTo(upgraded.physical, alignment: UInt64(pageSize)),
          validExtent(upgraded.physical, length: UInt64(pageSize))
        else { return false }
        entries[index].leaseWritable = true
        return true
      }
      return true
    }
    guard let pinFilePage, let unpinFilePage else { return false }
    guard let offset = filePageOffset(object, page: page), offset < objects[object].fileSize
    else { return false }
    let validBytes = fileValidBytes(object, offset: offset)
    let lease = pinFilePage(
      objects[object].fileObject, offset, validBytes, UInt64(pageSize), write)
    guard lease.token != 0 else { return false }
    guard alignedTo(lease.physical, alignment: UInt64(pageSize)),
      validExtent(lease.physical, length: UInt64(pageSize))
    else {
      unpinFilePage(lease.token, false)
      return false
    }
    entries[index].fileLease = lease.token
    entries[index].leasePhysical = lease.physical
    entries[index].leaseDirty = false
    entries[index].leaseWritable = write
    return true
  }

  /// A write to a private file mapping snapshots the cache page into an
  /// anonymous frame and drops the cache lease. The cache frame itself is
  /// never made writable for a clone.
  private func privatizeFilePage(
    _ object: Int, page: Int,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?,
    upgradeFilePage: FilePageUpgrade?
  ) -> Bool {
    let index = entryIndex(object, page: page)
    guard entries[index].page < 0, entries[index].compressed == nil,
      entries[index].swapSlot < 0
    else { return entries[index].fileLease == 0 }
    if entries[index].fileLease == 0 {
      guard installFileLease(
        object, page: page, write: false, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
      else { return false }
    }
    guard let unpinFilePage, let copy = allocatePage() else { return false }
    pagePointer(copy).copyMemory(
      from: UnsafeRawPointer(leasePointer(entries[index].leasePhysical)), byteCount: pageSize)
    unpinFilePage(entries[index].fileLease, entries[index].leaseDirty)
    entries[index].fileLease = 0
    entries[index].leasePhysical = 0
    entries[index].leaseDirty = false
    entries[index].leaseWritable = false
    entries[index].page = copy
    return true
  }

  /// Track file-fault locality. One forward adjacent move is sequential;
  /// a repeated forward stride larger than one is strided; backward or
  /// changing movement is random. Readahead is forward-only because prefetching
  /// before the current fault would be speculation unsupported by the access.
  private func noteFileFault(_ object: Int, page: Int) {
    let last = objects[object].fileLastAccess
    guard last != page else { return }
    if last < 0 {
      objects[object].fileAccessPattern = .random
      objects[object].fileAccessStride = 0
    } else if page == last + 1 {
      objects[object].fileAccessPattern = .sequential
      objects[object].fileAccessStride = 1
    } else if page > last {
      let delta = UInt64(page - last)
      if delta == objects[object].fileAccessStride && delta > 1 {
        objects[object].fileAccessPattern = .strided
      } else {
        objects[object].fileAccessPattern = .random
        objects[object].fileAccessStride = delta
      }
    } else {
      objects[object].fileAccessPattern = .random
      objects[object].fileAccessStride = 0
    }
    objects[object].fileLastAccess = page
  }

  /// Opportunistically warm the file cache at predicted forward positions.
  /// The prefetched lease is released immediately: readahead must never become
  /// demand-resident memory or transfer a second lease owner into the object.
  /// Pin failure stops the opportunistic scan without affecting the real fault.
  private func prefetchFileReadAhead(
    _ object: Int, page: Int, context: FileReadAheadContext?,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?
  ) {
    guard let context, let pinFilePage, let unpinFilePage else { return }
    let pattern = objects[object].fileAccessPattern
    let stride = objects[object].fileAccessStride
    let wanted = readAheadPages(
      pattern: pattern, qos: context.qos, stridePages: stride,
      freePages: UInt64(ordinaryFreeCount()), reservePages: context.reservePages)
    guard wanted != 0 else { return }
    for step in UInt64(1)...wanted {
      var ahead = step
      if pattern == .strided {
        guard stride != 0, step <= UInt64.max / stride else { break }
        ahead = stride * step
      }
      guard UInt64(page) <= UInt64.max - ahead else { break }
      let target64 = UInt64(page) + ahead
      guard target64 < UInt64(objects[object].pages), target64 <= UInt64(Int.max) else { break }
      let target = Int(target64)
      let entry = entries[entryIndex(object, page: target)]
      if entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0
        || entry.fileLease != 0 || entry.privateZero
      {
        continue
      }
      guard let offset = filePageOffset(object, page: target), offset < objects[object].fileSize
      else { break }
      let lease = pinFilePage(
        objects[object].fileObject, offset, fileValidBytes(object, offset: offset),
        UInt64(pageSize), false)
      guard lease.token != 0 else { break }
      unpinFilePage(lease.token, false)
    }
  }

  private func noteFileFaultAndReadAhead(
    _ object: Int, page: Int, context: FileReadAheadContext?,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?
  ) {
    noteFileFault(object, page: page)
    prefetchFileReadAhead(
      object, page: page, context: context, pinFilePage: pinFilePage,
      unpinFilePage: unpinFilePage)
  }

  /// Prepare file-backed access. Shared file objects use the pager lease for
  /// both reads and writes; clones pin read-only for reads and copy on write.
  private func prepareFileAccess(
    _ object: Int, page: Int, write: Bool,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?,
    upgradeFilePage: FilePageUpgrade?
  ) -> Bool {
    guard fileBacked(object) else { return false }
    if objects[object].kind == .clone, write {
      return privatizeFilePage(
        object, page: page, pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage)
    }
    return installFileLease(
      object, page: page, write: write, pinFilePage: pinFilePage,
      unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
  }

  private func resolveBackingPages(
    _ object: Int, pageRange: Range<Int>,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    writable: Bool = false,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil
  ) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let backingObject = location.object
      let backingPage = location.page
      let handle = MemoryObjectHandle(slot: backingObject, generation: objects[backingObject].generation)
      let entry = entries[location.index]
      if entry.compressed != nil {
        let logical = Int(frameBytes(UInt64(pageSize), tagged: entry.compressedTagged))
        guard frameScratch.count >= logical else { return false }
        let frame = UnsafeMutableBufferPointer(start: frameScratch.baseAddress, count: logical)
        guard decompressPage(handle, page: backingPage, scratch: frame, pool: &pool) else { return false }
      } else if entry.swapSlot >= 0 {
        guard let backing = swapInput(entry.swapSlot) else { return false }
        guard swapInPage(
          handle, page: backingPage, ledger: &ledger, key: key, swapInput: backing,
          frameScratch: frameScratch, compressedScratch: compressedScratch,
          nonceScratch: nonceScratch)
        else { return false }
      } else if entry.fileLease != 0
        || (entry.page < 0 && fileBacked(backingObject) && !entry.privateZero)
      {
        // File holes restore through the pager, never through zero-fill. A
        // clone write restores into a private copy rather than the cache.
        guard prepareFileAccess(
          backingObject, page: backingPage, write: writable, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
        else { return false }
      }
    }
    return true
  }

  private func validRange(_ object: Int, offset: Int, count: Int) -> Bool {
    count >= 0 && offset >= 0 && offset <= objects[object].pages * pageSize
      && count <= objects[object].pages * pageSize - offset
  }

  private func compressedInRange(_ object: Int, pageRange: Range<Int>) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      if entries[location.index].compressed != nil { return true }
    }
    return false
  }

  private func compressedInByteRange(_ object: Int, offset: Int, count: Int) -> Bool {
    if count == 0 { return false }
    let first = offset / pageSize
    let last = (offset + count - 1) / pageSize
    return compressedInRange(object, pageRange: first..<(last + 1))
  }

  private func hasCompressed(_ object: Int) -> Bool {
    compressedInRange(object, pageRange: 0..<objects[object].pages)
  }

  private func swappedInRange(_ object: Int, pageRange: Range<Int>) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      if entries[location.index].swapSlot >= 0 { return true }
    }
    return false
  }

  private func swappedInByteRange(_ object: Int, offset: Int, count: Int) -> Bool {
    if count == 0 { return false }
    let first = offset / pageSize
    let last = (offset + count - 1) / pageSize
    return swappedInRange(object, pageRange: first..<(last + 1))
  }

  private func hasSwapped(_ object: Int) -> Bool {
    swappedInRange(object, pageRange: 0..<objects[object].pages)
  }

  /// File-backed holes that have no lease yet. Their content lives in the
  /// file cache; reading them as zero or zero-filling them on write would
  /// fabricate file data, so every kernel operation must either restore them
  /// through the pager or fail.
  private func unrestoredFileHoleInRange(_ object: Int, pageRange: Range<Int>) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      guard fileBacked(location.object) else { continue }
      let entry = entries[location.index]
      if entry.page < 0, entry.compressed == nil, entry.swapSlot < 0,
        entry.fileLease == 0, !entry.privateZero
      {
        return true
      }
    }
    return false
  }

  private func unrestoredFileHoleInByteRange(_ object: Int, offset: Int, count: Int) -> Bool {
    if count == 0 { return false }
    let first = offset / pageSize
    let last = (offset + count - 1) / pageSize
    return unrestoredFileHoleInRange(object, pageRange: first..<(last + 1))
  }

  private func resolveCompressedPages(
    _ object: Int, pageRange: Range<Int>, scratch: UnsafeMutableBufferPointer<UInt8>,
    pool: inout CompressedSegment
  ) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      guard entries[location.index].compressed != nil else { continue }
      let handle = MemoryObjectHandle(
        slot: location.object, generation: objects[location.object].generation)
      guard decompressPage(handle, page: location.page, scratch: scratch, pool: &pool) else { return false }
    }
    return true
  }

  /// Compress one private, unpinned anonymous/clone page into the reclaim
  /// pool. The caller owns scratch for the logical frame. Tagged frames carry
  /// the complete packed granule-tag area immediately after the page bytes.
  public borrowing func compressPage<H: MatchTable>(
    _ handle: MemoryObjectHandle, page: Int, tagged: Bool,
    scratch: UnsafeMutableBufferPointer<UInt8>, pool: inout CompressedSegment,
    table: inout H
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      objects[object].kind == .anonymous || objects[object].kind == .clone,
      scratch.count == Int(frameBytes(UInt64(pageSize), tagged: tagged))
    else { return false }
    let entry = entryIndex(object, page: page)
    let resident = entries[entry].page
    guard resident >= 0, entries[entry].compressed == nil,
      pages[resident].references == 1, pages[resident].pins == 0,
      tagged || tagsZero(resident)
    else { return false }
    UnsafeMutableRawPointer(scratch.baseAddress!).copyMemory(from: pagePointer(resident), byteCount: pageSize)
    if tagged { copyTagsToScratch(resident, scratch: scratch) }
    let frame = ScratchFrameBuffer(bytes: scratch)
    guard let compressed = pool.store(frame, tagged: tagged, table: &table) else { return false }
    entries[entry].compressed = compressed
    entries[entry].compressedTagged = tagged
    entries[entry].page = -1
    releasePage(resident)
    return true
  }

  /// Restore one compressed page to residency and drop this object's reference
  /// to the compressed block. Failure leaves the compressed representation
  /// intact and does not publish a partially restored page.
  public borrowing func decompressPage(
    _ handle: MemoryObjectHandle, page: Int,
    scratch: UnsafeMutableBufferPointer<UInt8>, pool: inout CompressedSegment
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    guard let compressed = entries[entry].compressed, entries[entry].page < 0 else { return false }
    let tagged = entries[entry].compressedTagged
    guard scratch.count == Int(frameBytes(UInt64(pageSize), tagged: tagged)),
      let resident = allocatePage()
    else { return false }
    var frame = ScratchFrameBuffer(bytes: scratch)
    guard pool.restore(compressed, into: &frame, tagged: tagged) else {
      releasePage(resident)
      return false
    }
    pagePointer(resident).copyMemory(from: UnsafeRawPointer(scratch.baseAddress!), byteCount: pageSize)
    if tagged { copyTagsFromScratch(resident, scratch: scratch) }
    guard pool.discard(compressed) else {
      releasePage(resident)
      return false
    }
    entries[entry].page = resident
    entries[entry].compressed = nil
    entries[entry].compressedTagged = false
    return true
  }

  /// §13.7: migrate one compressed page into the encrypted swap file. Only a
  /// privately held compressed block migrates; a clone-shared block keeps its
  /// compressed references until the sharing ends, because the compressed
  /// pool cannot enumerate its owners. The swap image is written and the
  /// ledger published before the compressed reference is dropped, and any
  /// failure leaves the compressed representation untouched.
  public borrowing func swapOutCompressedPage(
    _ handle: MemoryObjectHandle, page: Int,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    pool: inout CompressedSegment,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    swapOutput: SwapFrameSink,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    guard let compressed = entries[entry].compressed, entries[entry].swapSlot < 0,
      pool.references(compressed) == 1, let codec = pool.codec(compressed)
    else { return false }
    let stored = Int(compressed.storedBytes)
    let tagged = entries[entry].compressedTagged
    let logical = Int(frameBytes(UInt64(pageSize), tagged: tagged))
    guard compressedScratch.count >= stored else { return false }
    let source = UnsafeMutableBufferPointer(start: compressedScratch.baseAddress, count: stored)
    guard pool.copyStoredBytes(compressed, into: source) else { return false }
    guard let slot = swapWriteFrame(
      ledger: &ledger, key: key, compressed: UnsafeRawBufferPointer(source),
      logicalBytes: logical, tagged: tagged, codec: codec,
      swapOutput: swapOutput, nonceScratch: nonceScratch),
      let nonce = ledger.nonce(slot)
    else { return false }
    guard pool.discard(compressed) else {
      _ = ledger.retire(slot)
      return false
    }
    entries[entry].compressed = nil
    entries[entry].compressedTagged = false
    entries[entry].swapSlot = slot
    entries[entry].swapNonce = nonce
    return true
  }

  /// §13.5/13.7 swap-in: decrypt the compressed frame, decompress it directly
  /// to a resident page and drop this object's swap reference only after the
  /// page is fully installed. Frame and compressed scratch must be disjoint;
  /// decryption writes the compressed scratch before decompression reads it.
  /// Every failure leaves the swap publication
  /// intact; the only copy of the page is never lost.
  public borrowing func swapInPage(
    _ handle: MemoryObjectHandle, page: Int,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: UnsafeRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    let slot = entries[entry].swapSlot
    guard slot >= 0, entries[entry].page < 0, entries[entry].compressed == nil,
      ledger.nonce(slot) == entries[entry].swapNonce,
      let metadata = ledger.metadata(slot),
      compressedScratch.count >= metadata.compressedBytes,
      swapInput.count >= metadata.compressedBytes
    else { return false }
    let tagged = metadata.tagged
    guard metadata.logicalBytes == Int(frameBytes(UInt64(pageSize), tagged: tagged)),
      frameScratch.count >= metadata.logicalBytes
    else { return false }
    let cipherOut = UnsafeMutableBufferPointer(
      start: compressedScratch.baseAddress, count: metadata.compressedBytes)
    let cipherIn = UnsafeRawBufferPointer(
      start: swapInput.baseAddress, count: metadata.compressedBytes)
    guard swapReadFrame(
      ledger: ledger, key: key, slot: slot, swapInput: cipherIn,
      output: cipherOut, nonceScratch: nonceScratch) != nil
    else { return false }
    guard let resident = allocatePage() else { return false }
    let source = ScratchFrameBuffer(bytes: cipherOut)
    let logical = UInt64(metadata.logicalBytes)
    let frame = UnsafeMutableBufferPointer(
      start: frameScratch.baseAddress, count: metadata.logicalBytes)
    var frameBuffer = ScratchFrameBuffer(bytes: frame)
    let decompressed: Bool
    if metadata.codec == .lz4Reclaim {
      decompressed = TarwinMM.decompressPage(
        source, stored: UInt64(metadata.compressedBytes), output: &frameBuffer, logical: logical)
    } else {
      decompressed = zstdDecompress(
        source, stored: UInt64(metadata.compressedBytes), output: &frameBuffer, logical: logical)
    }
    guard decompressed else {
      releasePage(resident)
      return false
    }
    pagePointer(resident).copyMemory(from: UnsafeRawPointer(frameScratch.baseAddress!), byteCount: pageSize)
    if tagged { copyTagsFromScratch(resident, scratch: frame) }
    entries[entry].page = resident
    entries[entry].swapSlot = -1
    entries[entry].swapNonce = 0
    _ = ledger.retire(slot)
    return true
  }

  public borrowing func pageSwapped(_ handle: MemoryObjectHandle, page: Int) -> Bool? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    return entries[location.index].swapSlot >= 0
  }

  public borrowing func pageCompressed(_ handle: MemoryObjectHandle, page: Int) -> Bool? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    return entries[location.index].compressed != nil
  }

  /// §13.6 coldness aging. The pressure monitor runs this scan on its aging
  /// epoch; every access saturates a frame's age to 255 and each scan halves
  /// it, so a frame turns cold after a bounded number of epochs without
  /// access. Physical frames are never aged out of their fixed backing.
  public borrowing func ageResidentPages() {
    for i in pages.indices where pages[i].references != 0 {
      pages[i].accessAge >>= 1
    }
  }

  /// The fault handler and mapping installation paths report accesses the
  /// kernel copy routines do not see.
  public borrowing func noteAccess(_ handle: MemoryObjectHandle, page: Int) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    guard let location = backingLocation(object, page: page) else { return false }
    let resident = entries[location.index].page
    guard resident >= 0 else { return false }
    touch(resident)
    return true
  }

  /// First object with volatile pages eligible for reclamation. The purge
  /// step of §13.10 runs before compression, so the reclaim scan finds any
  /// volatile object that still holds memory in any backing state.
  public borrowing func volatileReclaimCandidate() -> MemoryObjectHandle? {
    for object in objects.indices {
      if objects[object].kind == .empty || objects[object].sealed
        || !objects[object].purge.isVolatile
      { continue }
      if !fileBacked(object) && !canDiscardWholeObject(object) { continue }
      for page in 0..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        if entry.writeSealReferences != 0 { continue }
        if entry.page >= 0 && pages[entry.page].pins != 0 { continue }
        if entry.fileLease != 0 && fileLeaseIsPinned(object, page: page) { continue }
        if entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0 || entry.fileLease != 0 {
          return MemoryObjectHandle(slot: object, generation: objects[object].generation)
        }
      }
    }
    return nil
  }

  private func swapAge(
    _ object: Int, page: Int, pool: borrowing CompressedSegment, threshold: UInt8
  ) -> UInt8? {
    guard objects[object].kind == .anonymous || objects[object].kind == .clone else { return nil }
    let entry = entries[entryIndex(object, page: page)]
    guard let compressed = entry.compressed, pool.references(compressed) == 1,
      let age = pool.accessAge(compressed), age <= threshold
    else { return nil }
    return age
  }

  /// Coldest compressed page eligible for swap-out: privately held compressed
  /// blocks whose access age is at most `coldThreshold`, matching
  /// `swapOutCompressedPage`. §13.7 swaps the compressed pool's coldest
  /// segments, so warm blocks are never swap candidates.
  public borrowing func swapCandidate(
    pool: borrowing CompressedSegment, coldThreshold: UInt8
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    var best: (object: Int, page: Int, age: UInt8)? = nil
    for object in objects.indices {
      if objects[object].kind != .anonymous && objects[object].kind != .clone { continue }
      for page in 0..<objects[object].pages {
        guard let age = swapAge(object, page: page, pool: pool, threshold: coldThreshold) else { continue }
        if best == nil || age < best!.age { best = (object, page, age) }
      }
    }
    guard let found = best else { return nil }
    return (MemoryObjectHandle(slot: found.object, generation: objects[found.object].generation),
      found.page)
  }

  /// Recompress one compressed page's block with the background zstd codec.
  /// The object's reference converts in place: the pool atomically drops the
  /// old lz4 reference only after publishing the replacement, so a failure
  /// keeps the original compressed representation intact. Clone-shared blocks
  /// convert only this object's reference; other sharers keep valid
  /// references to the old block.
  public borrowing func recompressCompressedPage<H: MatchTable>(
    _ handle: MemoryObjectHandle, page: Int,
    pool: inout CompressedSegment, scratch: UnsafeMutableBufferPointer<UInt8>, table: inout H
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    let logical = Int(frameBytes(UInt64(pageSize), tagged: entries[entry].compressedTagged))
    guard entries[entry].compressed != nil, scratch.count >= logical, scratch.baseAddress != nil
    else { return false }
    let scratchPrefix = UnsafeMutableBufferPointer(start: scratch.baseAddress, count: logical)
    var frame = ScratchFrameBuffer(bytes: scratchPrefix)
    guard let compressed = entries[entry].compressed,
      let replacement = pool.recompressZstd(compressed, scratch: &frame, table: &table)
    else { return false }
    entries[entry].compressed = replacement
    return true
  }

  /// Coldest zstd recompression candidate across the space: a compressed page
  /// whose block is a cold reclaim-path block in the caller's pool. Returns
  /// the object handle and page index so the background compactor can call
  /// `recompressCompressedPage`.
  public borrowing func zstdRecompressionCandidate(
    pool: borrowing CompressedSegment, coldThreshold: UInt8
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    var best: (object: Int, page: Int, age: UInt8)? = nil
    for object in objects.indices {
      if objects[object].kind != .anonymous && objects[object].kind != .clone { continue }
      for page in 0..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        guard let compressed = entry.compressed,
          pool.isZstdRecompressCandidate(compressed, coldThreshold: coldThreshold),
          let age = pool.accessAge(compressed)
        else { continue }
        if best == nil || age < best!.age { best = (object, page, age) }
      }
    }
    guard let found = best else { return nil }
    return (MemoryObjectHandle(slot: found.object, generation: objects[found.object].generation),
      found.page)
  }

  private func compressionAge(_ object: Int, page: Int, threshold: UInt8) -> UInt8? {
    guard objects[object].kind == .anonymous || objects[object].kind == .clone else { return nil }
    let entry = entries[entryIndex(object, page: page)]
    guard entry.page >= 0, entry.compressed == nil, entry.swapSlot < 0,
      pages[entry.page].references == 1, pages[entry.page].pins == 0,
      pages[entry.page].accessAge <= threshold
    else { return nil }
    return pages[entry.page].accessAge
  }

  /// Coldest compression candidate across the space: an exclusively owned,
  /// unpinned resident page of an anonymous or clone object whose access age
  /// is at most `coldThreshold`. Shared, pinned, compressed, swapped,
  /// contiguous and physical pages are never candidates. Returns the object
  /// handle and page index so the reclaim path can call `compressPage`.
  public borrowing func compressionCandidate(coldThreshold: UInt8) -> (
    handle: MemoryObjectHandle, page: Int
  )? {
    var best: (object: Int, page: Int, age: UInt8)? = nil
    for object in objects.indices {
      if objects[object].kind != .anonymous && objects[object].kind != .clone { continue }
      for page in 0..<objects[object].pages {
        guard let age = compressionAge(object, page: page, threshold: coldThreshold) else { continue }
        if best == nil || age < best!.age {
          best = (object, page, age)
        }
      }
    }
    guard let found = best else { return nil }
    return (MemoryObjectHandle(slot: found.object, generation: objects[found.object].generation),
      found.page)
  }

  private func faultTranslation(_ object: Int, writable: Bool) -> ObjectFaultResolution {
    let base: ObjectFaultResolution = writable ? .mapWritable : .mapReadOnly
    return base.withCachePolicy(objects[object].cachePolicy)
  }

  /// §13.5 fault driver: resolve one logical page and report the translation
  /// the architecture layer may publish. Backing state determines the
  /// mechanism through `faultAction`: demand-zero and copy-on-write writes
  /// materialize an exclusively owned frame, compressed pages decompress,
  /// swapped pages decrypt and decompress through the ledger, and a read on
  /// a clone-shared frame resolves read-only without copying. Restoration
  /// failure is an exception, never a fallback to zero-filled data. Scratch
  /// buffers are consumed only by the backing states that need them; an
  /// undersized scratch fails the fault instead of corrupting the object.
  public borrowing func resolveFault(
    _ handle: MemoryObjectHandle, page: Int, writable: Bool,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    fileReadAhead: FileReadAheadContext? = nil
  ) -> ObjectFaultResolution {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      let backing = faultBacking(handle, page: page),
      let location = backingLocation(object, page: page)
    else { return .exception }
    let backingObject = location.object
    let backingPage = location.page
    let backingIndex = location.index
    guard !writable || (!objects[object].sealed && !objects[backingObject].sealed
      && entries[backingIndex].writeSealReferences == 0)
    else { return .exception }
    let backingHandle = MemoryObjectHandle(
      slot: backingObject, generation: objects[backingObject].generation)
    switch faultAction(backing, writable: writable, executable: false) {
    case .exception:
      return .exception
    case .filePage:
      // §13.3/§20.3: a file page faults through the pager, never through
      // fabricated zero-filled memory. Shared file objects publish the
      // pager lease with exactly the fault's access; a private file mapping
      // reads through a shared lease but copies it into an anonymous frame
      // before a writable translation may be published.
      guard prepareFileAccess(
        backingObject, page: backingPage, write: writable, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
      else { return .exception }
      noteFileFaultAndReadAhead(
        backingObject, page: backingPage, context: fileReadAhead, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage)
      if writable {
        let index = backingIndex
        if entries[index].fileLease != 0 {
          // Writable publication means the user may write without another
          // kernel copy operation. Conservatively carry dirty state from the
          // write fault itself so lease release can never drop a writeback.
          entries[index].leaseDirty = true
        } else if entries[index].page >= 0 {
          pages[entries[index].page].dirty = true
        }
      }
      return faultTranslation(object, writable: writable)
    case .zeroFill, .privateCopy:
      // Publication matches the fault: a read fault never publishes a
      // writable translation, or a later write would bypass the write fault
      // and its dirty accounting even though the frame is privately owned.
      guard materialize(backingObject, page: backingPage) != nil else { return .exception }
      return faultTranslation(object, writable: writable)
    case .mapResident:
      let entryPosition = backingIndex
      let entry = entries[entryPosition]
      if entry.fileLease != 0 {
        // A present read lease is still only read-only backing. Writable
        // publication must be gated by a new write fault: shared mappings
        // upgrade through the pager's exclusive write lease, while private
        // file mappings copy the cache page first.
        guard prepareFileAccess(
          backingObject, page: backingPage, write: writable, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
        else { return .exception }
        noteFileFaultAndReadAhead(
          backingObject, page: backingPage, context: fileReadAhead, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage)
        if writable {
          let current = entries[backingIndex]
          if current.fileLease != 0 {
            entries[backingIndex].leaseDirty = true
          } else if current.page >= 0 {
            pages[current.page].dirty = true
          }
        }
        return faultTranslation(object, writable: writable)
      }
      guard entry.page >= 0 else { return .exception }
      touch(entry.page)
      if backing == .copyOnWrite || !writable {
        return faultTranslation(object, writable: false)
      }
      return faultTranslation(object, writable: true)
    case .decompress:
      // The exact logical-frame size depends on the entry tag state, which
      // the caller cannot know before resolving; slice the scratch here.
      let tagged = entries[backingIndex].compressedTagged
      let logical = Int(frameBytes(UInt64(pageSize), tagged: tagged))
      guard frameScratch.count >= logical else { return .exception }
      let frame = UnsafeMutableBufferPointer(start: frameScratch.baseAddress, count: logical)
      guard decompressPage(backingHandle, page: backingPage, scratch: frame, pool: &pool) else {
        return .exception
      }
      return faultTranslation(object, writable: writable)
    case .swapIn:
      let slot = entries[backingIndex].swapSlot
      guard slot >= 0, let backing = swapInput(slot) else { return .exception }
      guard swapInPage(
        backingHandle, page: backingPage, ledger: &ledger, key: key, swapInput: backing,
        frameScratch: frameScratch, compressedScratch: compressedScratch,
        nonceScratch: nonceScratch)
      else { return .exception }
      return faultTranslation(object, writable: writable)
    }
  }

  /// §13.10.3 one reclamation step in mechanism order: purge volatile pages
  /// first, then compress the coldest resident candidate, then swap the
  /// coldest compressed candidate where the device class allows. A mechanism
  /// whose operation fails — pinned volatile pages, a full compressed pool —
  /// falls through to the next; the order is never skipped while an earlier
  /// mechanism actually reclaims. `exhausted` is the exact precondition for
  /// jetsam escalation. Scratch buffers follow the backing operations;
  /// `frameScratch` must fit a full tagged logical frame.
  public borrowing func reclaimStep<H: MatchTable>(
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    device: SwapDeviceClass, coldThreshold: UInt8,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    swapOutput: SwapFrameSink,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    table: inout H,
    unpinFilePage: FilePageUnpin? = nil
  ) -> ReclaimMechanism {
    for object in objects.indices
    where objects[object].kind != .empty && !objects[object].sealed && objects[object].purge.isVolatile {
      let victim = MemoryObjectHandle(slot: object, generation: objects[object].generation)
      if discardVolatile(
        victim, compressedPool: &pool, swapLedger: &ledger, unpinFilePage: unpinFilePage) > 0
      {
        return .purgeVolatile
      }
    }
    // Try each eligible age from coldest to warmest without allocating
    // scratch metadata; a failed page must not hide another candidate.
    var age = 0
    while age <= Int(coldThreshold) {
      var nextAge = 256
      for object in objects.indices {
        if objects[object].kind != .anonymous && objects[object].kind != .clone { continue }
        for page in 0..<objects[object].pages {
          guard let candidateAge = compressionAge(object, page: page, threshold: coldThreshold) else {
            continue
          }
          let value = Int(candidateAge)
          if value > age {
            nextAge = min(nextAge, value)
            continue
          }
          if value != age { continue }
          let resident = entries[entryIndex(object, page: page)].page
          let tagged = !tagsZero(resident)
          let logical = Int(frameBytes(UInt64(pageSize), tagged: tagged))
          guard frameScratch.count >= logical else { continue }
          let frame = UnsafeMutableBufferPointer(start: frameScratch.baseAddress, count: logical)
          let handle = MemoryObjectHandle(slot: object, generation: objects[object].generation)
          if compressPage(handle, page: page, tagged: tagged, scratch: frame, pool: &pool, table: &table) {
            return .compress
          }
        }
      }
      age = nextAge
    }
    if swapAllowed(device) {
      age = 0
      while age <= Int(coldThreshold) {
        var nextAge = 256
        for object in objects.indices {
          if objects[object].kind != .anonymous && objects[object].kind != .clone { continue }
          for page in 0..<objects[object].pages {
            guard let candidateAge = swapAge(object, page: page, pool: pool, threshold: coldThreshold) else {
              continue
            }
            let value = Int(candidateAge)
            if value > age {
              nextAge = min(nextAge, value)
              continue
            }
            if value != age { continue }
            let handle = MemoryObjectHandle(slot: object, generation: objects[object].generation)
            if swapOutCompressedPage(
              handle, page: page, ledger: &ledger, key: key, pool: &pool,
              compressedScratch: compressedScratch, swapOutput: swapOutput,
              nonceScratch: nonceScratch)
            {
              return .swap
            }
          }
        }
        age = nextAge
      }
    }
    return .exhausted
  }

  /// Opaque identity of one compressed entry, for §13.13 footprint
  /// accounting. A process integrator deduplicates these references across
  /// every object it owns and sums each distinct block's `storedBytes` once.
  /// The reference is valid only while the object entry continues to hold it.
  public borrowing func compressedReference(
    _ handle: MemoryObjectHandle, page: Int
  ) -> CompressedPage? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    return entries[location.index].compressed
  }

  /// Opaque identity of one resident anonymous frame, including copy-on-write
  /// shared frames. File leases, compressed entries, swapped entries and
  /// nonresident entries have no resident-process frame identity. Shared
  /// slices resolve to the backing entry, so aliases produce equal identities.
  public borrowing func residentReference(
    _ handle: MemoryObjectHandle, page: Int
  ) -> ResidentPage? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    let entry = entries[location.index]
    guard entry.fileLease == 0, entry.compressed == nil, entry.swapSlot < 0, entry.page >= 0
    else { return nil }
    return ResidentPage(frame: entry.page)
  }

  /// Resident private bytes of one object: only exclusively owned resident
  /// frames count. Clone-shared frames are not private memory; swapped and
  /// compressed pages are not resident.
  public borrowing func residentPrivateBytes(_ handle: MemoryObjectHandle) -> UInt64? {
    guard let object = objectIndex(handle), objects[object].kind != .empty else { return nil }
    return residentPrivateBytes(handle, pageRange: 0..<objects[object].pages)
  }

  /// Resident private bytes in one logical page window. Only an exclusively
  /// owned resident frame counts: clone/shared frames have references above
  /// one, file leases are cache ownership rather than private memory, and
  /// compressed or swapped pages are not resident. Shared slices resolve to
  /// the backing entry so aliasing the view cannot manufacture private bytes.
  public borrowing func residentPrivateBytes(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) -> UInt64? {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound >= pageRange.lowerBound,
      pageRange.upperBound <= objects[object].pages
    else { return nil }
    var total: UInt64 = 0
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return nil }
      let entry = entries[location.index]
      if entry.fileLease == 0, entry.compressed == nil, entry.swapSlot < 0,
        entry.page >= 0, pages[entry.page].references == 1
      {
        total = addCharge(total, b: UInt64(pageSize))
      }
    }
    return total
  }


  /// Claim one resident, exclusively owned backing page for the caller's
  /// serialized footprint pass. The backing entry, rather than its virtual
  /// mapping, carries the mark; because an exclusive frame cannot have a
  /// second backing entry, that is sufficient deduplication for every alias
  /// in one process. File leases, clone-shared frames, compressed blocks,
  /// swap slots and holes deliberately have no private-footprint claim.
  public borrowing func claimPrivateResidentPageForFootprint(
    _ handle: MemoryObjectHandle, page: Int
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      let location = backingLocation(object, page: page)
    else { return false }
    let entry = entries[location.index]
    guard entry.fileLease == 0, entry.compressed == nil, entry.swapSlot < 0,
      entry.page >= 0, pages[entry.page].references == 1,
      !entries[location.index].footprintMarked
    else { return false }
    entries[location.index].footprintMarked = true
    return true
  }

  /// Clear footprint-pass marks in one object-page range. The caller clears
  /// exactly the ranges it scanned; the bit is transient pass state and must
  /// never alter backing ownership or survive the accounting operation.
  public borrowing func clearFootprintMarks(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages
    else { return }
    for page in pageRange {
      if let location = backingLocation(object, page: page) {
        entries[location.index].footprintMarked = false
      }
    }
  }

  /// §13.5 backing state for one logical page. The fault handler uses this
  /// classification with `faultAction`; a compressed page must be restored
  /// with `decompressPage` before its translation can be published, and a
  /// copy-on-write page requires the private-copy materialization path on
  /// write faults.
  public borrowing func faultBacking(_ handle: MemoryObjectHandle, page: Int) -> FaultBacking? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    let entry = entries[location.index]
    if entry.compressed != nil { return .compressed }
    if entry.swapSlot >= 0 { return .swapped }
    if entry.fileLease != 0 { return .resident }
    guard entry.page >= 0 else {
      return fileBacked(location.object) && !entry.privateZero ? .file : .demandZero
    }
    return pages[entry.page].references > 1 ? .copyOnWrite : .resident
  }

  /// Whether every page in the range is resident in one aligned, consecutive
  /// physical frame extent. Copy-on-write frames count because they are
  /// resident now; file leases do not because their physical identities belong
  /// to the pager and cannot be ordered here. Shared slices resolve to the
  /// backing entries that own their frames. Large-page extents are powers of
  /// two on every Tarwin architecture, so the frame-slot index modulo the
  /// page count exactly models the architected physical-address alignment.
  public borrowing func residentPhysicallyContiguous(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) -> Bool {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound > pageRange.lowerBound,
      pageRange.upperBound <= objects[object].pages
    else { return false }
    let count = pageRange.count
    guard count & (count - 1) == 0 else { return false }
    var expected = -1
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      guard entry.compressed == nil, entry.swapSlot < 0, entry.fileLease == 0,
        entry.page >= 0
      else { return false }
      if expected < 0 {
        guard entry.page % count == 0 else { return false }
        expected = entry.page
      } else {
        guard entry.page == expected else { return false }
      }
      expected += 1
    }
    return true
  }

  /// Bytes in the range whose current backing is a resident physical frame.
  /// File leases and copy-on-write frames count because their bytes are in
  /// RAM now; file holes, demand-zero holes, compressed blocks and swap slots
  /// do not. Shared slices resolve to their backing entries through
  /// faultBacking, so the result is the caller-visible window exactly.
  public borrowing func committedBytes(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> UInt64? {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound >= pageRange.lowerBound,
      pageRange.upperBound <= objects[object].pages
    else { return nil }
    var total: UInt64 = 0
    for page in pageRange {
      guard let backing = faultBacking(handle, page: page) else { return nil }
      if backing == .resident || backing == .copyOnWrite {
        total = addCharge(total, b: UInt64(pageSize))
      }
    }
    return total
  }

  /// Read object bytes without installing a user mapping. Missing pages read
  /// as zero. Compressed or swapped pages must be made resident by the fault
  /// path before the kernel copy routine reaches this operation.
  public borrowing func read(
    _ handle: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count),
      !compressedInByteRange(object, offset: offset, count: output.count),
      !swappedInByteRange(object, offset: offset, count: output.count),
      !unrestoredFileHoleInByteRange(object, offset: offset, count: output.count)
    else { return false }
    for index in output.indices {
      let position = offset + index
      let page = position / pageSize
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      if entry.fileLease != 0 {
        output[index] = leasePointer(entry.leasePhysical)
          .load(fromByteOffset: position % pageSize, as: UInt8.self)
      } else {
        if entry.page >= 0 { touch(entry.page) }
        output[index] = entry.page < 0
          ? 0 : pagePointer(entry.page).load(fromByteOffset: position % pageSize, as: UInt8.self)
      }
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
    if input.count != 0 {
      let first = offset / pageSize
      let last = (offset + input.count - 1) / pageSize
      guard permitsWriting(handle, pageRange: first..<(last + 1)) else { return false }
    }
    var index = 0
    while index < input.count {
      let position = offset + index
      let pageNumber = position / pageSize
      guard let location = backingLocation(object, page: pageNumber) else { return false }
      let entryIndex = location.index
      let backingObject = location.object
      let backingPage = location.page
      let interior = position % pageSize
      let amount = min(pageSize - interior, input.count - index)
      if entries[entryIndex].fileLease != 0 {
        // Shared file mapping writes require the pager's writable lease. A
        // read lease is never silently dirtied; the backing-transparent write
        // or a write fault must upgrade it first.
        guard entries[entryIndex].leaseWritable else { return false }
        leasePointer(entries[entryIndex].leasePhysical).advanced(by: interior)
          .copyMemory(from: input.baseAddress! + index, byteCount: amount)
        if amount != 0 { entries[entryIndex].leaseDirty = true }
        index += amount
        continue
      }
      // A file hole without a lease is file content, not a demand-zero hole;
      // materializing it would silently fabricate zeros over the file.
      if fileBacked(backingObject), entries[entryIndex].page < 0,
        !entries[entryIndex].privateZero
      { return false }
      guard let page = materialize(backingObject, page: backingPage) else { return false }
      pagePointer(page).advanced(by: interior).copyMemory(from: input.baseAddress! + index, byteCount: amount)
      if amount != 0 { pages[page].dirty = true }
      index += amount
    }
    return true
  }

  /// Fully backing-transparent kernel read: compressed and swapped pages in
  /// the byte range are restored to residency first, then the ordinary copy
  /// runs. Demand-zero holes still read as zero without materializing. Any
  /// restoration failure copies nothing.
  public borrowing func read(
    _ handle: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count)
    else { return false }
    if output.count != 0 {
      let first = offset / pageSize
      let last = (offset + output.count - 1) / pageSize
      guard resolveBackingPages(
        object, pageRange: first..<(last + 1), frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage)
      else { return false }
    }
    return read(handle, offset: offset, into: output)
  }

  /// Fully backing-transparent kernel write. Compressed and swapped pages
  /// are restored before copy-on-write materialization, so no backing state
  /// is ever mistaken for a demand-zero hole.
  public borrowing func write(
    _ handle: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: input.count)
    else { return false }
    if input.count != 0 {
      let first = offset / pageSize
      let last = (offset + input.count - 1) / pageSize
      guard permitsWriting(handle, pageRange: first..<(last + 1)),
        resolveBackingPages(
        object, pageRange: first..<(last + 1), frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        writable: true, pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage)
      else { return false }
    }
    return write(handle, offset: offset, from: input)
  }

  /// Fully backing-transparent pin: compressed, swapped and file pages in
  /// the range are restored before pinning, so a DMA pin never fails on
  /// backing state the caller cannot observe. File restoration is writable
  /// because DMA may write: shared file pages upgrade to the pager's
  /// writable lease, and private file mappings copy into anonymous memory.
  public borrowing func pin(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound,
      resolveBackingPages(
        object, pageRange: pageRange, frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        writable: true, pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage)
    else { return false }
    return pin(handle, pageRange: pageRange)
  }

  /// Fault-transparent kernel read: restore compressed pages in the byte
  /// range first, then perform the ordinary resident-page copy. Restoration
  /// itself is representation-only; failure copies nothing.
  public borrowing func read(
    _ handle: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer,
    scratch: UnsafeMutableBufferPointer<UInt8>, compressedPool pool: inout CompressedSegment
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count)
    else { return false }
    if output.count != 0 {
      let first = offset / pageSize
      let last = (offset + output.count - 1) / pageSize
      guard resolveCompressedPages(object, pageRange: first..<(last + 1), scratch: scratch, pool: &pool)
      else { return false }
    }
    return read(handle, offset: offset, into: output)
  }

  /// Fault-transparent kernel write. Compressed pages are restored before
  /// copy-on-write materialization, so compressed data is never mistaken for
  /// a demand-zero hole.
  public borrowing func write(
    _ handle: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer,
    scratch: UnsafeMutableBufferPointer<UInt8>, compressedPool pool: inout CompressedSegment
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: input.count)
    else { return false }
    if input.count != 0 {
      let first = offset / pageSize
      let last = (offset + input.count - 1) / pageSize
      guard permitsWriting(handle, pageRange: first..<(last + 1)),
        resolveCompressedPages(object, pageRange: first..<(last + 1), scratch: scratch, pool: &pool)
      else { return false }
    }
    return write(handle, offset: offset, from: input)
  }

  public borrowing func resize(
    _ handle: MemoryObjectHandle, pages count: Int, unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      count >= 0, count <= pageCapacity, !fileBacked(object),
      objects[object].kind != .physical,
      objects[object].kind != .shared,
      count >= objects[object].pages || !aliasBlocksResize(object, newCount: count)
    else { return false }
    if objects[object].kind == .contiguous { return resizeContiguous(object, pages: count) }
    if count < objects[object].pages {
      for page in count..<objects[object].pages {
        let entry = entryIndex(object, page: page)
        if entries[entry].compressed != nil || entries[entry].swapSlot >= 0 { return false }
        if entries[entry].page >= 0 {
          if pages[entries[entry].page].pins != 0 { return false }
        }
      }
      if leaseBlocking(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage)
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

  /// Resize an object that may own compressed pages. Compressed references in
  /// the truncated tail are validated before any resident page is released,
  /// then dropped exactly once.
  public borrowing func resize(
    _ handle: MemoryObjectHandle, pages count: Int, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      count >= 0, count <= pageCapacity, !fileBacked(object),
      objects[object].kind != .physical,
      objects[object].kind != .shared,
      count >= objects[object].pages || !aliasBlocksResize(object, newCount: count)
    else { return false }
    if objects[object].kind == .contiguous { return resizeContiguous(object, pages: count) }
    if count < objects[object].pages {
      for page in count..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        if entry.swapSlot >= 0 { return false }
        if let compressed = entry.compressed, pool.codec(compressed) == nil { return false }
        if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      }
      if leaseBlocking(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage)
      }
      for page in count..<objects[object].pages {
        let index = entryIndex(object, page: page)
        let entry = entries[index]
        if entry.page >= 0 { releasePage(entry.page) }
        if let compressed = entry.compressed { _ = pool.discard(compressed) }
        entries[index] = MemoryObjectPage()
      }
    }
    objects[object].pages = count
    return true
  }

  /// Resize an object that may reference compressed blocks and swap slots.
  /// Truncated compressed and swap references are validated before any
  /// resident page is released and dropped exactly once.
  public borrowing func resize(
    _ handle: MemoryObjectHandle, pages count: Int, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger, unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      count >= 0, count <= pageCapacity, !fileBacked(object),
      objects[object].kind != .physical,
      objects[object].kind != .shared,
      count >= objects[object].pages || !aliasBlocksResize(object, newCount: count)
    else { return false }
    if objects[object].kind == .contiguous { return resizeContiguous(object, pages: count) }
    if count < objects[object].pages {
      for page in count..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        if let compressed = entry.compressed, pool.codec(compressed) == nil { return false }
        if entry.swapSlot >= 0,
          ledger.nonce(entry.swapSlot) != entry.swapNonce || ledger.metadata(entry.swapSlot) == nil
        { return false }
        if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      }
      if leaseBlocking(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage)
      }
      for page in count..<objects[object].pages {
        let index = entryIndex(object, page: page)
        let entry = entries[index]
        if entry.page >= 0 { releasePage(entry.page) }
        if let compressed = entry.compressed { _ = pool.discard(compressed) }
        if entry.swapSlot >= 0 { _ = ledger.retire(entry.swapSlot) }
        entries[index] = MemoryObjectPage()
      }
    }
    objects[object].pages = count
    return true
  }

  public borrowing func commit(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    // File holes need a pager, which this entry point does not have. A
    // resident file lease or private file copy already satisfies commitment.
    guard let object = objectIndex(handle),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    var needed = 0
    var contiguousOwner: Int?
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      // This entry point has no pool or swap provider with which to restore
      // nonresident data; claiming success would violate commit's guarantee.
      guard entry.compressed == nil, entry.swapSlot < 0 else { return false }
      if fileBacked(location.object) && !entry.privateZero {
        guard entry.page >= 0 || entry.fileLease != 0 else { return false }
        continue
      }
      if entry.page < 0 && objects[location.object].kind == .contiguous {
        if let owner = contiguousOwner, owner != location.object { return false }
        if contiguousOwner == nil {
          for index in 0..<objects[location.object].pages {
            let backing = entries[entryIndex(location.object, page: index)]
            guard backing.page < 0, backing.compressed == nil, backing.swapSlot < 0,
              backing.fileLease == 0
            else { return false }
          }
          guard contiguousCandidate(objects[location.object].pages) != nil else { return false }
          contiguousOwner = location.object
        }
      } else if entry.page < 0 && entry.fileLease == 0 {
        needed += 1
      }
    }
    let free = ordinaryFreeCount()
    guard free >= needed else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if entries[location.index].page < 0 && entries[location.index].compressed == nil
        && entries[location.index].swapSlot < 0 && entries[location.index].fileLease == 0
      {
        if objects[location.object].kind == .contiguous {
          guard materialize(location.object, page: location.page) != nil else { return false }
        } else {
          guard let allocated = allocatePage() else { return false }
          entries[location.index].page = allocated
        }
      }
    }
    return true
  }

  /// Restore nonresident file, compressed and swapped backing before
  /// guaranteeing physical residency for every page in the range.
  public borrowing func commit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil
  ) -> Bool {
    guard let object = objectIndex(handle),
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound,
      resolveBackingPages(
        object, pageRange: pageRange, frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        pinFilePage: pinFilePage, unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
    else { return false }
    return commit(handle, pageRange: pageRange)
  }

  private func decommittedPage(_ object: Int) -> MemoryObjectPage {
    var entry = MemoryObjectPage()
    entry.privateZero = objects[object].kind == .clone && fileBacked(object)
    return entry
  }

  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      objects[object].kind != .contiguous, objects[object].kind != .physical,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical,
        objects[location.object].kind != .file
      else { return false }
      let entry = location.index
      if entries[entry].compressed != nil || entries[entry].swapSlot >= 0 { return false }
      if entries[entry].page >= 0 && pages[entries[entry].page].pins != 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    if let unpinFilePage { releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage) }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = location.index
      if entries[entry].page >= 0 { releasePage(entries[entry].page) }
      replaceBackingEntry(entry, with: decommittedPage(location.object))
    }
    return true
  }

  /// Decommit with a pager capable of obtaining and releasing writable file
  /// leases. Shared file pages are zeroed through those leases before they
  /// are released; private pages become anonymous zero holes. The caller
  /// must first revoke published translations to the affected backing.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    pinFilePage: @escaping FilePagePin, unpinFilePage: @escaping FilePageUnpin,
    upgradeFilePage: @escaping FilePageUpgrade
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical
      else { return false }
      let entry = entries[location.index]
      guard entry.compressed == nil, entry.swapSlot < 0,
        entry.page < 0 || pages[entry.page].pins == 0
      else { return false }
      if objects[location.object].kind == .file && entry.page >= 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    // Acquire all exclusive file leases before changing any contents.
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        guard prepareFileAccess(
          location.object, page: location.page, write: true, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
        else { return false }
      }
    }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        let index = location.index
        leasePointer(entries[index].leasePhysical).initializeMemory(
          as: UInt8.self, repeating: 0, count: pageSize)
        entries[index].leaseDirty = true
      }
    }
    releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage)
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      if entries[index].page >= 0 { releasePage(entries[index].page) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    return true
  }

  /// Decommit a range that may contain compressed pages. Every compressed
  /// reference is first validated; only after validation are resident pages
  /// and compressed references released.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      objects[object].kind != .contiguous, objects[object].kind != .physical,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical,
        objects[location.object].kind != .file
      else { return false }
      let entry = entries[location.index]
      if entry.swapSlot >= 0 { return false }
      if let compressed = entry.compressed, pool.codec(compressed) == nil { return false }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    if let unpinFilePage { releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage) }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = pool.discard(compressed) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    return true
  }

  /// Decommit a range that may reference compressed blocks and swap slots.
  /// All references are validated before anything is released; each is then
  /// dropped exactly once.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    compressedPool pool: inout CompressedSegment, swapLedger ledger: inout SwapLedger,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      objects[object].kind != .contiguous, objects[object].kind != .physical,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical,
        objects[location.object].kind != .file
      else { return false }
      let entry = entries[location.index]
      if let compressed = entry.compressed, pool.codec(compressed) == nil { return false }
      if entry.swapSlot >= 0,
        ledger.nonce(entry.swapSlot) != entry.swapNonce || ledger.metadata(entry.swapSlot) == nil
      { return false }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    if let unpinFilePage { releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage) }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = pool.discard(compressed) }
      if entry.swapSlot >= 0 { _ = ledger.retire(entry.swapSlot) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    return true
  }

  /// Decommit with the composition's complete backing ownership. Shared file
  /// pages are zeroed through exclusive pager leases; private file copies and
  /// anonymous pages become zero holes; compressed and swap references are
  /// validated before any resident backing is released and dropped exactly
  /// once. Validation of the whole range precedes all mutation.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    compressedPool pool: inout CompressedSegment, swapLedger ledger: inout SwapLedger,
    pinFilePage: @escaping FilePagePin, unpinFilePage: @escaping FilePageUnpin,
    upgradeFilePage: @escaping FilePageUpgrade
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical
      else { return false }
      let entry = entries[location.index]
      if let compressed = entry.compressed, pool.codec(compressed) == nil { return false }
      if entry.swapSlot >= 0,
        ledger.nonce(entry.swapSlot) != entry.swapNonce || ledger.metadata(entry.swapSlot) == nil
      { return false }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      if objects[location.object].kind == .file && entry.page >= 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    // Acquire every exclusive file lease before changing any contents or
    // dropping backing references. A failed acquisition leaves the range and
    // already-owned leases unchanged.
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        guard prepareFileAccess(
          location.object, page: location.page, write: true, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
        else { return false }
      }
    }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        let index = location.index
        leasePointer(entries[index].leasePhysical).initializeMemory(
          as: UInt8.self, repeating: 0, count: pageSize)
        entries[index].leaseDirty = true
      }
    }
    releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage)
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = pool.discard(compressed) }
      if entry.swapSlot >= 0 { _ = ledger.retire(entry.swapSlot) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    return true
  }

  public borrowing func pin(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    // DMA may write the pinned memory. File-backed pages therefore pin only
    // writable backing: shared file pages need the pager's writable lease and
    // are conservatively dirty, while private file mappings pin their
    // anonymous copy. Holes and read leases require the backing-transparent
    // pin path so the pager can supply or upgrade writable backing first.
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    if compressedInRange(object, pageRange: pageRange) || swappedInRange(object, pageRange: pageRange) {
      return false
    }
    var needed = 0
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerIndex = entryIndex(object, page: page)
      let entry = entries[location.index]
      if entry.fileLease != 0 {
        let alias = entries[ownerIndex].aliasObject >= 0
        guard entry.leaseWritable, entries[ownerIndex].filePins != .max,
          !alias || entry.aliasFilePins != .max
        else { return false }
      } else if entry.page >= 0 {
        if entries[ownerIndex].framePins == .max || pages[entry.page].pins == .max { return false }
        if pages[entry.page].references > 1 { needed += 1 }
      } else {
        if fileBacked(location.object) && !entry.privateZero { return false }
        if objects[location.object].kind != .contiguous { needed += 1 }
      }
    }
    let free = ordinaryFreeCount()
    guard free >= needed else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerIndex = entryIndex(object, page: page)
      if entries[location.index].fileLease != 0 {
        entries[ownerIndex].filePins += 1
        if entries[ownerIndex].aliasObject >= 0 {
          entries[location.index].aliasFilePins += 1
        }
        entries[location.index].leaseDirty = true
      } else {
        guard let slot = materialize(location.object, page: location.page), pages[slot].pins != .max,
          entries[ownerIndex].framePins != .max
        else { return false }
        pages[slot].pins += 1
        entries[ownerIndex].framePins += 1
      }
    }
    return true
  }

  /// Pinning requires DMA-visible resident frames. Restore compressed pages
  /// in the range before applying the ordinary atomic pin accounting.
  public borrowing func pin(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    scratch: UnsafeMutableBufferPointer<UInt8>, compressedPool pool: inout CompressedSegment
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound,
      resolveCompressedPages(object, pageRange: pageRange, scratch: scratch, pool: &pool)
    else { return false }
    return pin(handle, pageRange: pageRange)
  }

  public borrowing func unpin(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerEntry = entries[entryIndex(object, page: page)]
      let entry = entries[location.index]
      if entry.fileLease != 0 {
        if ownerEntry.filePins == 0 { return false }
        if ownerEntry.aliasObject >= 0 && entry.aliasFilePins == 0 { return false }
      } else if ownerEntry.framePins == 0 || entry.page < 0 || pages[entry.page].pins == 0 {
        return false
      }
    }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerIndex = entryIndex(object, page: page)
      let entry = entries[location.index]
      if entry.fileLease != 0 {
        entries[ownerIndex].filePins -= 1
        if entries[ownerIndex].aliasObject >= 0 {
          entries[location.index].aliasFilePins -= 1
        }
      } else {
        entries[ownerIndex].framePins -= 1
        pages[entry.page].pins -= 1
      }
    }
    return true
  }

  private func cachePolicyOwner(_ object: Int) -> Int? {
    guard objects[object].kind == .shared else { return object }
    guard objects[object].pages > 0, let location = backingLocation(object, page: 0) else {
      return nil
    }
    return location.object
  }

  /// Whether the object or its shared backing is device MMIO rather than RAM.
  public borrowing func isDeviceMemory(_ handle: MemoryObjectHandle) -> Bool {
    guard let object = objectIndex(handle), let owner = cachePolicyOwner(object) else { return false }
    return objects[owner].kind == .physical && objects[owner].physicalUse == .mmioRange
  }

  /// Record the first mapping of an object or any shared view of its backing.
  public borrowing func noteMapping(_ handle: MemoryObjectHandle) {
    guard let object = objectIndex(handle), let owner = cachePolicyOwner(object) else { return }
    objects[owner].everMapped = true
  }

  /// Shared views have the same first-mapping gate as their backing object.
  public borrowing func hasEverBeenMapped(_ handle: MemoryObjectHandle) -> Bool {
    guard let object = objectIndex(handle), let owner = cachePolicyOwner(object) else { return true }
    return objects[owner].everMapped
  }

  public borrowing func setCachePolicy(
    _ handle: MemoryObjectHandle, policy: MemoryCachePolicy
  ) -> Bool {
    guard let object = objectIndex(handle), let owner = cachePolicyOwner(object),
      !objects[owner].sealed
    else { return false }
    if objects[owner].kind == .physical && policy == .writeBack { return false }
    for candidate in objects.indices where objects[candidate].kind != .empty {
      guard cachePolicyOwner(candidate) == owner else { continue }
      guard !objects[candidate].sealed, objects[candidate].cachePolicyGeneration != .max else {
        return false
      }
    }
    if objects[owner].cachePolicy != policy {
      // Independent COW snapshots must not map one frame with different
      // attributes. The caller excludes published mappings of this domain.
      guard !fileBacked(owner) else { return false }
      var copies = 0
      for page in 0..<objects[owner].pages {
        let entry = entries[entryIndex(owner, page: page)]
        if entry.fileLease != 0 || (entry.page >= 0 && pages[entry.page].pins != 0) { return false }
        guard entry.page >= 0, pages[entry.page].references > 1 else { continue }
        guard objects[owner].kind != .contiguous, objects[owner].kind != .physical
        else { return false }
        copies += 1
      }
      guard copies <= ordinaryFreeCount() else { return false }
      for page in 0..<objects[owner].pages {
        let index = entryIndex(owner, page: page)
        let old = entries[index].page
        guard old >= 0, pages[old].references > 1 else { continue }
        guard let copy = allocatePage() else { return false }
        pagePointer(copy).copyMemory(from: pagePointer(old), byteCount: pageSize)
        pages[copy].tags = pages[old].tags
        pages[copy].dirty = pages[old].dirty
        pages[copy].accessAge = pages[old].accessAge
        entries[index].page = copy
        releasePage(old)
      }
    }
    for candidate in objects.indices where objects[candidate].kind != .empty {
      guard cachePolicyOwner(candidate) == owner else { continue }
      objects[candidate].cachePolicy = policy
      objects[candidate].cachePolicyGeneration += 1
    }
    return true
  }

  /// Monotonic change evidence for the architecture layer: any successful
  /// policy mutation increments the generation, so already-published
  /// translations carrying an older attribute can be invalidated exactly once.
  public borrowing func cachePolicyGeneration(_ handle: MemoryObjectHandle) -> UInt64? {
    guard let object = objectIndex(handle) else { return nil }
    return objects[object].cachePolicyGeneration
  }

  public borrowing func markPurgeable(_ handle: MemoryObjectHandle, volatile: Bool) -> Bool? {
    guard let object = objectIndex(handle),
      objects[object].kind == .anonymous || objects[object].kind == .clone
        || objects[object].kind == .file || objects[object].kind == .contiguous
    else { return nil }
    if volatile {
      objects[object].purge.isVolatile = true
      return true
    }
    return makeNonvolatile(&objects[object].purge)
  }

  private func canDiscardWholeObject(_ object: Int) -> Bool {
    for page in 0..<objects[object].pages {
      let entry = entries[entryIndex(object, page: page)]
      let backed = entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0
      if entry.writeSealReferences != 0 && (backed || objects[object].kind == .contiguous) {
        return false
      }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
    }
    return true
  }

  private func discardVolatileInternal(
    _ handle: MemoryObjectHandle,
    validateCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    validateSwap: (Int, UInt64) -> Bool,
    dropSwap: (Int) -> Bool,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Int {
    guard let object = objectIndex(handle), !objects[object].sealed,
      mayDiscard(objects[object].purge, pinCount: 0)
    else {
      return 0
    }
    if objects[object].kind == .contiguous {
      // Contiguous backing cannot be discarded page-by-page without destroying
      // the object's defining layout. The only coherent volatile discard is
      // all-or-nothing; any wired page vetoes the entire discard.
      for page in 0..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        guard entry.compressed == nil, entry.swapSlot < 0, entry.fileLease == 0,
          entry.framePins == 0, entry.filePins == 0, entry.writeSealReferences == 0,
          entry.page < 0 || pages[entry.page].pins == 0
        else { return 0 }
      }
      var discarded = 0
      for page in 0..<objects[object].pages {
        let index = entryIndex(object, page: page)
        if entries[index].page >= 0 {
          releasePage(entries[index].page)
          discarded += 1
        }
        replaceBackingEntry(index, with: MemoryObjectPage())
      }
      objects[object].physicalBase = 0
      if discarded != 0 { noteDiscard(&objects[object].purge) }
      return discarded
    }
    if objects[object].kind == .clone && fileBacked(object)
      && (0..<objects[object].pages).contains(where: {
        let entry = entries[entryIndex(object, page: $0)]
        return entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0
      })
    {
      // Losing any private contents makes the whole object's survival result
      // false, so every page must become zero, including untouched file holes.
      for page in 0..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        guard entry.writeSealReferences == 0,
          entry.page < 0 || pages[entry.page].pins == 0
        else { return 0 }
        if entry.fileLease != 0
          && (fileLeaseIsPinned(object, page: page) || unpinFilePage == nil)
        { return 0 }
        if let compressed = entry.compressed, !validateCompressed(compressed) { return 0 }
        if entry.swapSlot >= 0, !validateSwap(entry.swapSlot, entry.swapNonce) { return 0 }
      }
      var discarded = 0
      for page in 0..<objects[object].pages {
        let index = entryIndex(object, page: page)
        let entry = entries[index]
        if entry.fileLease != 0, let unpinFilePage {
          unpinFilePage(entry.fileLease, entry.leaseDirty)
          discarded += 1
        } else if entry.page >= 0 {
          releasePage(entry.page)
          discarded += 1
        } else if let compressed = entry.compressed {
          _ = dropCompressed(compressed)
          discarded += 1
        } else if entry.swapSlot >= 0 {
          _ = dropSwap(entry.swapSlot)
          discarded += 1
        }
        replaceBackingEntry(index, with: decommittedPage(object))
      }
      noteDiscard(&objects[object].purge)
      return discarded
    }
    // Discardable anonymous contents have one survival result: a loss must
    // leave the entire object zero, not only its unpinned pages.
    if !fileBacked(object) && !canDiscardWholeObject(object) { return 0 }
    for page in 0..<objects[object].pages {
      let entry = entries[entryIndex(object, page: page)]
      if entry.writeSealReferences != 0 { continue }
      if entry.fileLease != 0 && !fileLeaseIsPinned(object, page: page) && unpinFilePage == nil {
        return 0
      }
      if let compressed = entry.compressed, !validateCompressed(compressed) { return 0 }
      if entry.swapSlot >= 0, !validateSwap(entry.swapSlot, entry.swapNonce) { return 0 }
    }
    var discarded = 0
    var dataLost = false
    for page in 0..<objects[object].pages {
      let index = entryIndex(object, page: page)
      let entry = entries[index]
      if entry.writeSealReferences != 0 { continue }
      if entry.fileLease != 0 && !fileLeaseIsPinned(object, page: page), let unpinFilePage {
        unpinFilePage(entry.fileLease, entry.leaseDirty)
        replaceBackingEntry(index, with: MemoryObjectPage())
        discarded += 1
      } else if entry.page >= 0 && pages[entry.page].pins == 0 {
        releasePage(entry.page)
        replaceBackingEntry(index, with: decommittedPage(object))
        discarded += 1
        dataLost = true
      } else if entry.page < 0, let compressed = entry.compressed {
        _ = dropCompressed(compressed)
        replaceBackingEntry(index, with: decommittedPage(object))
        discarded += 1
        dataLost = true
      } else if entry.page < 0, entry.swapSlot >= 0 {
        _ = dropSwap(entry.swapSlot)
        replaceBackingEntry(index, with: decommittedPage(object))
        discarded += 1
        dataLost = true
      }
    }
    if dataLost { noteDiscard(&objects[object].purge) }
    return discarded
  }

  /// Discard every unpinned volatile backing reference. Objects containing
  /// compressed pages require the pool-aware overload; this conservative entry
  /// point does nothing rather than discarding only part of the volatile data.
  public borrowing func discardVolatile(
    _ handle: MemoryObjectHandle, unpinFilePage: FilePageUnpin? = nil
  ) -> Int {
    guard let object = objectIndex(handle), !hasCompressed(object), !hasSwapped(object) else { return 0 }
    return discardVolatileInternal(
      handle, validateCompressed: { _ in false }, dropCompressed: { _ in false },
      validateSwap: { _, _ in false }, dropSwap: { _ in false }, unpinFilePage: unpinFilePage)
  }

  public borrowing func discardVolatile(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Int {
    discardVolatileInternal(
      handle,
      validateCompressed: { pool.codec($0) != nil },
      dropCompressed: { pool.discard($0) },
      validateSwap: { _, _ in false },
      dropSwap: { _ in false },
      unpinFilePage: unpinFilePage
    )
  }

  public borrowing func discardVolatile(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger, unpinFilePage: FilePageUnpin? = nil
  ) -> Int {
    discardVolatileInternal(
      handle,
      validateCompressed: { pool.codec($0) != nil },
      dropCompressed: { pool.discard($0) },
      validateSwap: { slot, nonce in
        ledger.nonce(slot) == nonce && ledger.metadata(slot) != nil
      },
      dropSwap: { ledger.retire($0) },
      unpinFilePage: unpinFilePage
    )
  }


  private func memoryTagsValid(_ object: Int, offset: Int, count: Int, tag: UInt8) -> Bool {
    guard validRange(object, offset: offset, count: count) else { return false }
    if count == 0 { return true }
    let end = offset + count
    var position = offset
    while position < end {
      let page = position / pageSize
      guard let location = backingLocation(object, page: page) else { return false }
      let slot = entries[location.index].page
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
    if objects[object].sealed { return true }
    for page in 0..<objects[object].pages {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      if entry.fileLease != 0 && fileLeaseIsPinned(location.object, page: location.page) {
        return false
      }
      if objects[object].kind == .shared && entry.writeSealReferences == .max { return false }
    }
    if objects[object].kind == .shared {
      for page in 0..<objects[object].pages {
        guard let location = backingLocation(object, page: page) else { return false }
        entries[location.index].writeSealReferences += 1
      }
    }
    objects[object].sealed = true
    return true
  }

  /// Architecture memory tags belong to the resident backing page, not to an
  /// object entry. They are packed four bits per 16-byte granule, even granule
  /// low nibble first; only the first `pageSize / 32` bytes are meaningful.
  /// Retagging follows the same seal and copy-on-write rules as byte writes.
  public borrowing func setMemoryTag(
    _ handle: MemoryObjectHandle, page: Int, granule: Int, tag: UInt8
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      granule >= 0, granule < pageSize / 16
    else { return false }
    guard permitsWriting(handle, pageRange: page..<(page + 1)),
      let location = backingLocation(object, page: page),
      entries[location.index].page >= 0,
      let slot = materialize(location.object, page: location.page)
    else { return false }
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
    guard let location = backingLocation(object, page: page) else { return nil }
    let slot = entries[location.index].page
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
    guard let location = backingLocation(object, page: page) else { return nil }
    let slot = entries[location.index].page
    if slot < 0 { return (false, false, false, false) }
    return (true, pages[slot].references > 1, pages[slot].pins != 0, pages[slot].dirty)
  }
}
