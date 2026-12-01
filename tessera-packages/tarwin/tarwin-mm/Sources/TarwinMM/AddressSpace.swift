import KCore

public enum MemoryProtection: UInt8, Equatable, Sendable {
  case none = 0
  case read = 1
  case readWrite = 3
  case readExecute = 5
}

public enum MemoryArchitecture: UInt8, Equatable, Sendable {
  case aarch64 = 0
  case x64 = 1
  case rv64 = 2
}

/// §13.1 user-address widths. x64 uses 47 bits without LA57 and 56 bits with
/// it; rv64 uses 47 bits for Sv48 and 56 bits for Sv57. The 16 KiB aarch64
/// granule profile in the spec is four-level/47-bit only.
public func validUserAddressWidth(_ architecture: MemoryArchitecture, userBits: UInt8) -> Bool {
  switch architecture {
  case .aarch64:
    return userBits == 47
  case .x64, .rv64:
    return userBits == 47 || userBits == 56
  }
}

/// Page-table depth implied by the §13.1 translation mode.
public func addressTranslationLevels(_ architecture: MemoryArchitecture, userBits: UInt8) -> UInt8? {
  guard validUserAddressWidth(architecture, userBits: userBits) else { return nil }
  if architecture == .aarch64 || userBits == 47 { return 4 }
  return 5
}

/// Canonical high-half kernel range for a translation width. User addresses
/// occupy the low `2^userBits` bytes; the kernel range is the equally sized
/// high canonical half. The architecture package performs sign-bit details;
/// this predicate only accepts addresses wholly inside that kernel half.
public func kernelAddressRangeContains(
  _ architecture: MemoryArchitecture, userBits: UInt8, address: UInt64, length: UInt64
) -> Bool {
  guard validUserAddressWidth(architecture, userBits: userBits), length != 0 else { return false }
  let lower = UInt64(0) &- (UInt64(1) << UInt64(userBits))
  return address >= lower && length <= UInt64.max - address + 1
}

public struct MappingRecord {
  fileprivate var active = false
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  fileprivate var object = MemoryObjectHandle(slot: -1, generation: 0)
  fileprivate var objectOffset: UInt64 = 0
  fileprivate var protection = MemoryProtection.read
  fileprivate var options: UInt32 = 0
  fileprivate var readRight = false
  fileprivate var writeRight = false
  fileprivate var executeRight = false
  fileprivate var guardBefore: UInt64 = 0
  fileprivate var guardAfter: UInt64 = 0
  /// Mapping-index links. While the record is inactive `indexNext` threads the
  /// caller-owned free list. While active, left/right and height form the AVL
  /// lookup tree; the free link is then unused.
  fileprivate var indexNext = -1
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexHeight: UInt8 = 0
  public init() {}
}

/// Caller-owned index state for one user address space. Active mappings form
/// a self-balancing AVL tree keyed by base address, while inactive records
/// form an intrusive free list. Lookup, insertion and removal are therefore
/// logarithmic or constant in unrelated mapping count; no mapping operation
/// rebuilds the index.
public struct UserAddressSpaceIndex {
  fileprivate var treeRoot = -1
  fileprivate var mappingFreeHead = -1
  public fileprivate(set) var activeMappings = 0
  public fileprivate(set) var freeMappings = 0
  public init() {}
}

public struct ReservationRecord {
  fileprivate var active = false
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  public init() {}
}

public struct MappingInfo: Equatable, Sendable {
  public let base: UInt64
  public let size: UInt64
  public let objectOffset: UInt64
  public let protection: MemoryProtection
  public let options: UInt32
  public let readRight: Bool
  public let writeRight: Bool
  public let executeRight: Bool
  public let object: MemoryObjectHandle
}

/// Fixed-capacity user address-space map. The records are policy and fault
/// routing metadata; architecture packages own the page-table writes and TLB
/// invalidation after a successful decision here.
public struct UserAddressSpace: ~Copyable {
  private let mappings: UnsafeMutableBufferPointer<MappingRecord>
  private let reservations: UnsafeMutableBufferPointer<ReservationRecord>
  private let index: UnsafeMutablePointer<UserAddressSpaceIndex>
  public let architecture: MemoryArchitecture
  public let pageSize: UInt64
  public let userBits: UInt8

  public init?(
    mappings: UnsafeMutableBufferPointer<MappingRecord>,
    reservations: UnsafeMutableBufferPointer<ReservationRecord>,
    index: UnsafeMutablePointer<UserAddressSpaceIndex>,
    architecture: MemoryArchitecture, userBits: UInt8
  ) {
    guard !mappings.isEmpty, !reservations.isEmpty,
      validUserAddressWidth(architecture, userBits: userBits)
    else { return nil }
    let pageSize: UInt64 = architecture == .aarch64 ? 16384 : 4096
    for i in mappings.indices { mappings[i] = MappingRecord() }
    for i in reservations.indices { reservations[i] = ReservationRecord() }
    index.pointee = UserAddressSpaceIndex()
    self.mappings = mappings
    self.reservations = reservations
    self.index = index
    self.architecture = architecture
    self.pageSize = pageSize
    self.userBits = userBits
    rebuildFreeMappingList()
  }

  /// Rebuild the intrusive free-list half of the index after wholesale record
  /// initialization or teardown. Ordinary insertions and removals update both
  /// halves incrementally and never scan the fixed mapping table.
  private func rebuildFreeMappingList() {
    var head = -1
    for slot in stride(from: mappings.count - 1, through: 0, by: -1) {
      mappings[slot].indexNext = head
      head = slot
    }
    index.pointee.mappingFreeHead = head
    index.pointee.freeMappings = mappings.count
    index.pointee.activeMappings = 0
  }

  /// Claim one inactive mapping record in constant time.
  private func claimFreeMappingSlot() -> Int? {
    let slot = index.pointee.mappingFreeHead
    guard slot >= 0, mappings.indices.contains(slot), !mappings[slot].active,
      index.pointee.freeMappings != 0
    else { return nil }
    index.pointee.mappingFreeHead = mappings[slot].indexNext
    index.pointee.freeMappings -= 1
    mappings[slot].indexNext = -1
    return slot
  }

  /// Return a mapping record to the free list after its AVL node has already
  /// been unlinked. The record is fully reset before publication so no stale
  /// object or rights metadata can reach a later mapping.
  private func releaseMappingSlot(_ slot: Int) {
    mappings[slot] = MappingRecord()
    mappings[slot].indexNext = index.pointee.mappingFreeHead
    index.pointee.mappingFreeHead = slot
    index.pointee.freeMappings += 1
  }

  private func height(_ slot: Int) -> Int {
    slot < 0 ? 0 : Int(mappings[slot].indexHeight)
  }

  private func updateHeight(_ slot: Int) {
    mappings[slot].indexHeight = UInt8(
      1 + max(height(mappings[slot].indexLeft), height(mappings[slot].indexRight)))
  }

  private func rotateLeft(_ root: Int) -> Int {
    let right = mappings[root].indexRight
    let transferred = mappings[right].indexLeft
    mappings[root].indexRight = transferred
    mappings[right].indexLeft = root
    updateHeight(root)
    updateHeight(right)
    return right
  }

  private func rotateRight(_ root: Int) -> Int {
    let left = mappings[root].indexLeft
    let transferred = mappings[left].indexRight
    mappings[root].indexLeft = transferred
    mappings[left].indexRight = root
    updateHeight(root)
    updateHeight(left)
    return left
  }

  /// Restore the AVL height invariant at one node. Rotations move only the
  /// fixed record links; object handles, rights and backing state never copy.
  private func rebalanced(_ root: Int) -> Int {
    updateHeight(root)
    let balance = height(mappings[root].indexLeft) - height(mappings[root].indexRight)
    if balance > 1 {
      let left = mappings[root].indexLeft
      if height(mappings[left].indexLeft) < height(mappings[left].indexRight) {
        mappings[root].indexLeft = rotateLeft(left)
      }
      return rotateRight(root)
    }
    if balance < -1 {
      let right = mappings[root].indexRight
      if height(mappings[right].indexRight) < height(mappings[right].indexLeft) {
        mappings[root].indexRight = rotateRight(right)
      }
      return rotateLeft(root)
    }
    return root
  }

  /// Insert one active record keyed by its unique base. AVL height over the
  /// §32 maximum of 1,048,576 mappings is below 30, so the recursion has the
  /// static 64-frame kernel bound required by §8.1 even for any representable
  /// capacity on a 64-bit machine.
  private func insertNode(_ root: Int, slot: Int) -> Int {
    guard root >= 0 else { return slot }
    if mappings[slot].base < mappings[root].base {
      mappings[root].indexLeft = insertNode(mappings[root].indexLeft, slot: slot)
    } else {
      mappings[root].indexRight = insertNode(mappings[root].indexRight, slot: slot)
    }
    return rebalanced(root)
  }

  /// Remove and return the minimum node in a subtree, preserving the actual
  /// records rather than copying mapping payloads between slots.
  private func removeMinimum(_ root: Int) -> (minimum: Int, root: Int) {
    let left = mappings[root].indexLeft
    guard left >= 0 else {
      return (root, mappings[root].indexRight)
    }
    let removed = removeMinimum(left)
    mappings[root].indexLeft = removed.root
    return (removed.minimum, rebalanced(root))
  }

  /// Delete one node by base. Two-child deletion splices the inorder
  /// successor into the deleted node's position structurally; slot identity
  /// and payload ownership therefore remain stable for every live mapping.
  private func removeNode(_ root: Int, base: UInt64) -> Int {
    guard root >= 0 else { return -1 }
    if base < mappings[root].base {
      mappings[root].indexLeft = removeNode(mappings[root].indexLeft, base: base)
      return rebalanced(root)
    }
    if base > mappings[root].base {
      mappings[root].indexRight = removeNode(mappings[root].indexRight, base: base)
      return rebalanced(root)
    }
    let left = mappings[root].indexLeft
    let right = mappings[root].indexRight
    if left < 0 { return right }
    if right < 0 { return left }
    let successor = removeMinimum(right)
    mappings[successor.minimum].indexLeft = left
    mappings[successor.minimum].indexRight = successor.root
    return rebalanced(successor.minimum)
  }

  private func insertIndex(_ slot: Int) {
    mappings[slot].indexNext = -1
    mappings[slot].indexLeft = -1
    mappings[slot].indexRight = -1
    mappings[slot].indexHeight = 1
    index.pointee.treeRoot = insertNode(index.pointee.treeRoot, slot: slot)
    index.pointee.activeMappings += 1
  }

  private func removeIndex(_ slot: Int) {
    index.pointee.treeRoot = removeNode(index.pointee.treeRoot, base: mappings[slot].base)
    mappings[slot].indexNext = -1
    mappings[slot].indexLeft = -1
    mappings[slot].indexRight = -1
    mappings[slot].indexHeight = 0
    index.pointee.activeMappings -= 1
  }

  private func clearIndex() {
    index.pointee.treeRoot = -1
    rebuildFreeMappingList()
  }

  /// Balanced-tree lookup. Because mappings never overlap, ordering by base is
  /// sufficient: an address below this base goes left, one at or after the end
  /// goes right, and anything else is inside this mapping.
  private func lookupSlot(_ address: UInt64, probes: UnsafeMutablePointer<Int>? = nil) -> Int? {
    var slot = index.pointee.treeRoot
    while slot >= 0 {
      probes?.pointee += 1
      if address < mappings[slot].base {
        slot = mappings[slot].indexLeft
      } else if address >= mappings[slot].base + mappings[slot].size {
        slot = mappings[slot].indexRight
      } else {
        return slot
      }
    }
    return nil
  }

  /// Diagnostic evidence that lookup cost is tree depth, not unrelated mapping
  /// count. Conformance tests use this; production fault handling does not.
  borrowing func lookupProbeCount(_ address: UInt64) -> Int {
    var probes = 0
    _ = lookupSlot(address, probes: &probes)
    return probes
  }

  /// Visit every live mapping overlapping `[base, end)`. The AVL ordering and
  /// the no-overlap invariant make the pruning exact: everything in the left
  /// subtree ends no later than this mapping starts, and everything in the
  /// right subtree starts no earlier than this mapping ends. The cost is tree
  /// depth plus overlapping mappings, never unrelated mappings elsewhere in
  /// the address space.
  private func walkOverlappingMappings(
    _ node: Int, base: UInt64, end: UInt64, visit: (Int) -> Void
  ) {
    guard node >= 0 else { return }
    let mappingBase = mappings[node].base
    let mappingEnd = mappings[node].base + mappings[node].size
    if base < mappingBase {
      walkOverlappingMappings(mappings[node].indexLeft, base: base, end: end, visit: visit)
    }
    if base < mappingEnd && end > mappingBase { visit(node) }
    if end > mappingEnd {
      walkOverlappingMappings(mappings[node].indexRight, base: base, end: end, visit: visit)
    }
  }

  private func forEachOverlappingMapping(
    base: UInt64, size: UInt64, visit: (Int) -> Void
  ) {
    guard size != 0, validExtent(base, length: size) else { return }
    walkOverlappingMappings(
      index.pointee.treeRoot, base: base, end: base + size, visit: visit)
  }

  /// First mapping whose base is not below `base`. Mappings do not overlap,
  /// so after edge splitting repeated lower-bound removal visits exactly the
  /// mappings contained in a range without scanning holes or unrelated slots.
  private func lowerBoundSlot(_ base: UInt64) -> Int? {
    var node = index.pointee.treeRoot
    var candidate = -1
    while node >= 0 {
      if mappings[node].base >= base {
        candidate = node
        node = mappings[node].indexLeft
      } else {
        node = mappings[node].indexRight
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// Exact collision test over guarded mapping extents. Guard intervals are
  /// part of the same non-overlapping ordered extents as their mappings, so
  /// the AVL tree prunes this search in the same way as an access lookup.
  private func occupiedNode(_ node: Int, base: UInt64, end: UInt64) -> Bool {
    guard node >= 0 else { return false }
    let first = mappings[node].base - mappings[node].guardBefore
    let last = mappings[node].base + mappings[node].size + mappings[node].guardAfter
    if base < first,
      occupiedNode(mappings[node].indexLeft, base: base, end: end)
    { return true }
    if base < last && end > first { return true }
    if end > last {
      return occupiedNode(mappings[node].indexRight, base: base, end: end)
    }
    return false
  }

  private func occupied(_ base: UInt64, length: UInt64) -> Bool {
    guard validExtent(base, length: length) else { return true }
    return occupiedNode(index.pointee.treeRoot, base: base, end: base + length)
  }

  /// Furthest end of any guarded mapping extent overlapping `[base, end)`.
  /// The tree pruning is the same as `occupiedNode`: guarded extents are
  /// non-overlapping and therefore ordered with their mapping bases. Placement
  /// uses this to skip directly over blockers rather than scanning unrelated
  /// mappings elsewhere in the fixed table.
  private func overlappingOccupiedEndNode(_ node: Int, base: UInt64, end: UInt64) -> UInt64? {
    guard node >= 0 else { return nil }
    let first = mappings[node].base - mappings[node].guardBefore
    let last = mappings[node].base + mappings[node].size + mappings[node].guardAfter
    var result: UInt64? = nil
    if base < first,
      let left = overlappingOccupiedEndNode(mappings[node].indexLeft, base: base, end: end)
    { result = left }
    if base < last && end > first { result = max(result ?? 0, last) }
    if end > last,
      let right = overlappingOccupiedEndNode(mappings[node].indexRight, base: base, end: end)
    { result = max(result ?? 0, right) }
    return result
  }

  private func overlappingOccupiedEnd(_ base: UInt64, length: UInt64) -> UInt64? {
    guard validExtent(base, length: length) else { return nil }
    return overlappingOccupiedEndNode(index.pointee.treeRoot, base: base, end: base + length)
  }

  private func reserved(_ base: UInt64, length: UInt64) -> Bool {
    guard validExtent(base, length: length) else { return false }
    let end = base + length
    for i in reservations.indices where reservations[i].active {
      let rEnd = reservations[i].base + reservations[i].size
      if base < rEnd && end > reservations[i].base { return true }
    }
    return false
  }

  private func reservationContains(_ base: UInt64, length: UInt64) -> Bool {
    for i in reservations.indices where reservations[i].active {
      if fitsReservation(
        base, size: length, reservedBase: reservations[i].base,
        reservedSize: reservations[i].size)
      {
        return true
      }
    }
    return false
  }

  /// Reserve a fixed-address interval. The reservation itself owns no object;
  /// it only authorizes later fixed mappings inside it and excludes the range
  /// from dynamic placement.
  public borrowing func reserve(base: UInt64, size: UInt64) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      userRegion(base, length: size, pageSize: pageSize, userBits: userBits) != 0,
      !occupied(base, length: size), !reserved(base, length: size),
      let slot = reservations.indices.first(where: { !reservations[$0].active })
    else { return false }
    reservations[slot].active = true
    reservations[slot].base = base
    reservations[slot].size = size
    return true
  }

  public borrowing func unreserve(base: UInt64) -> Bool {
    guard let slot = reservations.indices.first(where: {
      reservations[$0].active && reservations[$0].base == base
    }) else { return false }
    var hasMapping = false
    forEachOverlappingMapping(
      base: reservations[slot].base, size: reservations[slot].size
    ) { _ in hasMapping = true }
    if hasMapping { return false }
    reservations[slot] = ReservationRecord()
    return true
  }

  private func validateObject(
    _ space: borrowing MemoryObjectSpace, object: MemoryObjectHandle, offset: UInt64,
    size: UInt64, protection: MemoryProtection, readRight: Bool, writeRight: Bool, executeRight: Bool
  ) -> Bool {
    // One architecture has exactly one page size: object and address space
    // must agree, or offset and alignment arithmetic diverges silently.
    guard space.pageSize == Int(pageSize),
      let info = space.info(object), alignedTo(offset, alignment: pageSize),
      alignedTo(size, alignment: pageSize), offset <= UInt64(info.pages * space.pageSize),
      size <= UInt64(info.pages * space.pageSize) - offset
    else { return false }
    switch protection {
    case .none:
      return true
    case .read:
      return readRight
    case .readWrite:
      return readRight && writeRight && space.permitsWriting(
        object, pageRange: Int(offset / pageSize)..<Int((offset + size) / pageSize))
    case .readExecute:
      return readRight && executeRight && info.kind == .code && info.sealed
    }
  }

  /// Map an object range. A fixed base is valid only inside a reservation;
  /// dynamic placement never uses reservations. Guard extents are part of the
  /// collision check but are never represented as accessible mappings.
  public borrowing func map(
    space: borrowing MemoryObjectSpace, object: MemoryObjectHandle, objectOffset: UInt64,
    size: UInt64, fixedBase: UInt64?, dynamicBase: UInt64, protection: MemoryProtection,
    writeRight: Bool, executeRight: Bool, readRight: Bool = true,
    guardBefore: UInt64 = 0, guardAfter: UInt64 = 0, options: UInt32 = 0
  ) -> UInt64? {
    let (sizeWithBefore, beforeOverflow) = size.addingReportingOverflow(guardBefore)
    let (guardedSize, afterOverflow) = sizeWithBefore.addingReportingOverflow(guardAfter)
    guard size != 0, options & ~UInt32(31) == 0, alignedTo(dynamicBase, alignment: pageSize),
      !beforeOverflow, !afterOverflow,
      alignedTo(guardBefore, alignment: pageSize), alignedTo(guardAfter, alignment: pageSize),
      validateObject(
        space, object: object, offset: objectOffset, size: size, protection: protection,
        readRight: readRight, writeRight: writeRight, executeRight: executeRight)
    else { return nil }
    let base: UInt64
    if let fixed = fixedBase {
      guard alignedTo(fixed, alignment: pageSize), reservationContains(fixed, length: size),
        fixed >= guardBefore, validExtent(fixed - guardBefore, length: guardedSize),
        !occupied(fixed - guardBefore, length: guardedSize)
      else { return nil }
      base = fixed
    } else {
      guard dynamicBase >= guardBefore,
        validExtent(dynamicBase - guardBefore, length: guardedSize),
        userRegion(dynamicBase - guardBefore, length: guardedSize,
          pageSize: pageSize, userBits: userBits) != 0,
        !occupied(dynamicBase - guardBefore, length: guardedSize),
        !reserved(dynamicBase - guardBefore, length: guardedSize)
      else { return nil }
      base = dynamicBase
    }
    // Claim capacity only after every placement rule has passed. A failed
    // fixed or dynamic placement must not consume a fixed mapping record.
    guard let slot = claimFreeMappingSlot() else { return nil }
    mappings[slot].active = true
    mappings[slot].base = base
    mappings[slot].size = size
    mappings[slot].object = object
    mappings[slot].objectOffset = objectOffset
    mappings[slot].protection = protection
    mappings[slot].options = options & UInt32(
      MemoryCallConstants.mapPrivate | MemoryCallConstants.mapHugePages)
    if fixedBase != nil { mappings[slot].options |= UInt32(MemoryCallConstants.mapFixed) }
    if guardBefore != 0 { mappings[slot].options |= UInt32(MemoryCallConstants.mapGuardBelow) }
    if guardAfter != 0 { mappings[slot].options |= UInt32(MemoryCallConstants.mapGuardAbove) }
    mappings[slot].readRight = readRight
    mappings[slot].writeRight = writeRight
    mappings[slot].executeRight = executeRight
    mappings[slot].guardBefore = guardBefore
    mappings[slot].guardAfter = guardAfter
    insertIndex(slot)
    return base
  }

  public borrowing func lookup(_ address: UInt64, write: Bool, execute: Bool) -> MappingInfo? {
    guard let i = lookupSlot(address) else { return nil }
    let offset = address - mappings[i].base
    let protection = mappings[i].protection
    if protection == .none { return nil }
    if execute && protection != .readExecute { return nil }
    if write && protection != .readWrite { return nil }
    if !execute && protection == .readExecute && write { return nil }
    return MappingInfo(
      base: mappings[i].base, size: mappings[i].size,
      objectOffset: mappings[i].objectOffset + offset, protection: protection,
      options: mappings[i].options,
      readRight: mappings[i].readRight, writeRight: mappings[i].writeRight,
      executeRight: mappings[i].executeRight,
      object: mappings[i].object)
  }

  /// §13.5 end-to-end user fault composition: the architecture layer supplies
  /// the faulting address and access type; the mapping lookup validates the
  /// protection, the object fault driver restores compressed or swapped
  /// backing, and the result is exactly the translation permission that may
  /// be published. An unmapped or protection-violating access is an
  /// exception; no backing state ever falls back to zero-filled data.
  public borrowing func resolveFault(
    space: borrowing MemoryObjectSpace, address: UInt64, write: Bool, execute: Bool,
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
    guard space.pageSize == Int(pageSize),
      let info = lookup(address, write: write, execute: execute)
    else { return .exception }
    let page = Int(info.objectOffset / UInt64(space.pageSize))
    let writable = write && info.protection == .readWrite
    return space.resolveFault(
      info.object, page: page, writable: writable,
      frameScratch: frameScratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: swapInput,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
      upgradeFilePage: upgradeFilePage, fileReadAhead: fileReadAhead)
  }

  /// §13.2/§13.5 transparent large-page promotion decision for the faulting
  /// address. This is the mm-visible half of the predicate: the whole large
  /// page must lie inside one mapping (which is uniform in protection by
  /// construction) and every base page in the extent must be backed by a
  /// resident frame — holes, compressed pages and swapped pages are not
  /// populated. Physical contiguity of the frames is the allocator's
  /// property; copy-on-write frames count as populated because the large
  /// translation is split again before any private copy replaces part of the
  /// extent.
  public borrowing func largePagePromotion(
    space: borrowing MemoryObjectSpace, address: UInt64, kind: LargePageKind
  ) -> Bool {
    guard space.pageSize == Int(pageSize),
      let info = lookup(address, write: false, execute: false)
    else { return false }
    let size = largePageSize(architecture, kind: kind)
    guard size != 0, size % pageSize == 0 else { return false }
    let largeBase = address - address % size
    guard withinRange(largeBase, length: size, lower: info.base, upper: info.base + info.size)
    else { return false }
    let pagesPerLarge = Int(size / pageSize)
    // `info.objectOffset` is the object offset of the faulting address, so
    // the large extent's first byte is that offset minus the distance the
    // faulting address sits above the extent base.
    let firstPage = Int((info.objectOffset - (address - largeBase)) / UInt64(space.pageSize))
    var populated = 0
    for page in firstPage..<(firstPage + pagesPerLarge) {
      guard let backing = space.faultBacking(info.object, page: page),
        backing == .resident || backing == .copyOnWrite
      else { return false }
      populated += 1
    }
    // Population alone is insufficient: one transparent large translation is
    // one physical extent. The frame allocator normally supplies contiguous
    // runs, while reclaim, decommit and recommit may fragment them; in that
    // state the correct action is to retain base translations until a merge
    // can recreate contiguity.
    guard space.residentPhysicallyContiguous(
      info.object, pageRange: firstPage..<(firstPage + pagesPerLarge))
    else { return false }
    return canPromoteLargePage(
      architecture: architecture, kind: kind, mappingBase: info.base, mappingSize: info.size,
      largeBase: largeBase, populatedBytes: UInt64(populated) * pageSize,
      uniformPermissions: true)
  }

  /// Unmap a whole mapping. Partial unmap is rejected because it would split
  /// object-offset accounting and any transparent large-page state without an
  /// explicit spec operation.
  public borrowing func unmap(base: UInt64) -> Bool {
    guard let slot = lookupSlot(base), mappings[slot].base == base else { return false }
    removeIndex(slot)
    releaseMappingSlot(slot)
    return true
  }

  /// The mapping record holding a bisected fragment, for range operations.
  private func freeMappingSlots() -> Int {
    index.pointee.freeMappings
  }

  /// Split the mapping in slot at the interior boundary `at`, keeping the
  /// head in place and moving the tail into a free slot. Returns the tail
  /// slot or nil when no capacity remains. No aliases: the tail's object
  /// offset advances exactly by the head length.
  private func splitMapping(_ slot: Int, at boundary: UInt64) -> Int? {
    let headLength = boundary - mappings[slot].base
    guard headLength != 0, headLength < mappings[slot].size,
      let tail = claimFreeMappingSlot()
    else { return nil }
    mappings[tail] = mappings[slot]
    mappings[tail].base = boundary
    mappings[tail].size = mappings[slot].size - headLength
    mappings[tail].objectOffset = mappings[slot].objectOffset + headLength
    mappings[slot].size = headLength
    // Guards belong to the outer edges of the original extent only: the
    // interior boundary the split creates is never guarded.
    mappings[slot].guardAfter = 0
    mappings[tail].guardBefore = 0
    mappings[slot].options &= ~UInt32(MemoryCallConstants.mapGuardAbove)
    mappings[tail].options &= ~UInt32(MemoryCallConstants.mapGuardBelow)
    insertIndex(tail)
    return tail
  }

  /// Number of additional records needed to make `base` and `end` exact
  /// mapping boundaries. One original straddler consumes two records: the
  /// first split creates the in-range tail and the second divides that tail.
  private func edgeSplitCount(base: UInt64, end: UInt64) -> Int {
    var extra = 0
    if let head = lookupSlot(base), mappings[head].base < base { extra += 1 }
    if let tail = lookupSlot(end - 1), mappings[tail].base < end,
      mappings[tail].base + mappings[tail].size > end
    { extra += 1 }
    return extra
  }

  /// Split the at-most-two mappings crossed by the range boundaries. After
  /// this succeeds every overlapping mapping either lies wholly inside the
  /// range or wholly outside it.
  private func splitRangeEdges(base: UInt64, end: UInt64) -> Bool {
    if let head = lookupSlot(base), mappings[head].base < base {
      guard splitMapping(head, at: base) != nil else { return false }
    }
    if let tail = lookupSlot(end - 1), mappings[tail].base < end,
      mappings[tail].base + mappings[tail].size > end
    {
      guard splitMapping(tail, at: end) != nil else { return false }
    }
    return true
  }

  /// Unmap every page of [base, base+size), splitting partial edge mappings
  /// exactly once each. Capacity and alignment are validated before any record
  /// changes. Removal repeatedly uses the first mapping at or after the range
  /// base, so the cost is logarithmic index work plus the mappings actually
  /// removed — never a scan of unrelated mappings or empty fixed slots.
  public borrowing func unmapRange(
    base: UInt64, size: UInt64,
    removedMapping: ((MemoryObjectHandle, UInt64) -> Void)? = nil
  ) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      validExtent(base, length: size)
    else { return false }
    let end = base + size
    var hitCount = 0
    forEachOverlappingMapping(base: base, size: size) { _ in hitCount += 1 }
    if hitCount == 0 { return true }
    guard edgeSplitCount(base: base, end: end) <= freeMappingSlots(),
      splitRangeEdges(base: base, end: end)
    else { return false }
    while let slot = lowerBoundSlot(base), mappings[slot].base < end {
      let mappingEnd = mappings[slot].base + mappings[slot].size
      // Edge splitting makes every overlapping fragment wholly interior. A
      // partial fragment here is internal index corruption; stop rather than
      // widening the removal beyond the caller's exact range.
      guard mappingEnd <= end else { return false }
      if let removedMapping { removedMapping(mappings[slot].object, mappings[slot].size) }
      removeIndex(slot)
      releaseMappingSlot(slot)
    }
    return true
  }

  /// Unmap and release exactly the requested portion of each reservation.
  /// Both mapping and reservation capacity are checked before mutation.
  public borrowing func unmapAndReleaseRange(
    base: UInt64, size: UInt64,
    removedMapping: ((MemoryObjectHandle, UInt64) -> Void)? = nil
  ) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      validExtent(base, length: size)
    else { return false }
    let end = base + size
    var inactive = 0
    var whole = 0
    var splits = 0
    for i in reservations.indices {
      let reservation = reservations[i]
      if !reservation.active {
        inactive += 1
        continue
      }
      let reservationEnd = reservation.base + reservation.size
      guard base < reservationEnd && end > reservation.base else { continue }
      if base <= reservation.base && end >= reservationEnd {
        whole += 1
      } else if reservation.base < base && reservationEnd > end {
        splits += 1
      }
    }
    // Split reservations need one fresh record each. Completely covered
    // reservations become fresh records before any split is consumed, so the
    // capacity check is exact regardless of their order in the fixed table.
    guard splits <= inactive + whole,
      unmapRange(base: base, size: size, removedMapping: removedMapping)
    else { return false }
    for i in reservations.indices where reservations[i].active {
      let reservationEnd = reservations[i].base + reservations[i].size
      if base <= reservations[i].base && end >= reservationEnd {
        reservations[i] = ReservationRecord()
      }
    }
    for i in reservations.indices {
      guard reservations[i].active else { continue }
      let reservationEnd = reservations[i].base + reservations[i].size
      guard base < reservationEnd && end > reservations[i].base else { continue }
      if reservations[i].base < base && reservationEnd > end {
        guard let tail = reservations.indices.first(where: { !reservations[$0].active })
        else { return false }
        reservations[tail].active = true
        reservations[tail].base = end
        reservations[tail].size = reservationEnd - end
        reservations[i].size = base - reservations[i].base
      } else if reservations[i].base < base {
        reservations[i].size = base - reservations[i].base
      } else {
        reservations[i].base = end
        reservations[i].size = reservationEnd - end
      }
    }
    return true
  }

  /// Visit the bytes actually mapped in a range, independent of reservations
  /// and holes. The visit occurs before any range transformation.
  public borrowing func forEachMappedOverlap(
    base: UInt64, size: UInt64, _ visit: (MemoryObjectHandle, UInt64) -> Void
  ) {
    guard size != 0, validExtent(base, length: size) else { return }
    let end = base + size
    forEachOverlappingMapping(base: base, size: size) { slot in
      let mappingEnd = mappings[slot].base + mappings[slot].size
      let start = max(base, mappings[slot].base)
      let finish = min(end, mappingEnd)
      visit(mappings[slot].object, finish - start)
    }
  }

  /// Change protection on every page of [base, base+size), splitting partial
  /// edge mappings as unmapRange does. Validation and coverage traversal are
  /// proportional to tree depth plus overlapping mappings. Every fragment
  /// must satisfy the same object-state validation as a fresh map with the
  /// new protection; any validation failure leaves all records unchanged.
  public borrowing func protectRange(
    base: UInt64, size: UInt64, protection: MemoryProtection,
    space: borrowing MemoryObjectSpace
  ) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      validExtent(base, length: size)
    else { return false }
    let end = base + size
    var hitCount = 0
    var covered: UInt64 = 0
    var coverageOverflow = false
    forEachOverlappingMapping(base: base, size: size) { slot in
      hitCount += 1
      let start = max(base, mappings[slot].base)
      let finish = min(end, mappings[slot].base + mappings[slot].size)
      let (sum, overflow) = covered.addingReportingOverflow(finish - start)
      if overflow { coverageOverflow = true } else { covered = sum }
    }
    // The whole range must be covered: protecting an unmapped page is never
    // a silent partial success. Non-overlapping mappings make the exact byte
    // sum equivalent to contiguous coverage, without sorting or allocating.
    guard hitCount != 0, !coverageOverflow, covered == size else { return false }
    var valid = true
    forEachOverlappingMapping(base: base, size: size) { slot in
      let overlapStart = max(base, mappings[slot].base)
      let overlapEnd = min(end, mappings[slot].base + mappings[slot].size)
      if !validateObject(
        space, object: mappings[slot].object,
        offset: mappings[slot].objectOffset + overlapStart - mappings[slot].base,
        size: overlapEnd - overlapStart,
        protection: protection, readRight: mappings[slot].readRight,
        writeRight: mappings[slot].writeRight, executeRight: mappings[slot].executeRight)
      { valid = false }
    }
    guard valid,
      edgeSplitCount(base: base, end: end) <= freeMappingSlots(),
      splitRangeEdges(base: base, end: end)
    else { return false }
    forEachOverlappingMapping(base: base, size: size) { slot in
      mappings[slot].protection = protection
    }
    return true
  }

  /// Whether any live mapping of `object` covers part of the object byte
  /// range [offset, offset+length). Resize uses this exact object-interval
  /// test; virtual address layout and mapping splits are irrelevant.
  public borrowing func objectRangeIsMapped(
    _ object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool {
    guard length != 0, offset <= UInt64.max - length else { return false }
    let end = offset + length
    for i in mappings.indices where mappings[i].active && mappings[i].object == object {
      let mappedEnd = mappings[i].objectOffset + mappings[i].size
      if offset < mappedEnd && end > mappings[i].objectOffset { return true }
    }
    return false
  }

  /// Describe the mapping or reservation containing `address` without
  /// access-type filtering: nil when nothing covers it.
  public borrowing func queryMapping(_ address: UInt64) -> MappingInfo? {
    guard let i = lookupSlot(address) else { return nil }
    return MappingInfo(
      base: mappings[i].base, size: mappings[i].size,
      objectOffset: mappings[i].objectOffset, protection: mappings[i].protection,
      options: mappings[i].options,
      readRight: mappings[i].readRight, writeRight: mappings[i].writeRight,
      executeRight: mappings[i].executeRight,
      object: mappings[i].object)
  }

  /// Retire every mapping when its owning address space is torn down.
  public borrowing func drainMappings(_ visit: (MemoryObjectHandle, UInt64) -> Void) {
    for i in mappings.indices where mappings[i].active {
      visit(mappings[i].object, mappings[i].size)
      mappings[i] = MappingRecord()
    }
    clearIndex()
  }

  /// The reservation extent containing `address`, for query and release
  /// composition. nil when no active reservation covers it.
  public borrowing func queryReservation(_ address: UInt64) -> (base: UInt64, size: UInt64)? {
    for i in reservations.indices where reservations[i].active {
      if address >= reservations[i].base && address < reservations[i].base + reservations[i].size {
        return (reservations[i].base, reservations[i].size)
      }
    }
    return nil
  }

  /// §13.13 process memory accounting for ProcessInfo production. mapped is
  /// the sum of active mapping extents, excluding guard pages because they
  /// own no object bytes; reservations are unmapped address space and count
  /// in neither total. resident is private resident memory: clone-shared
  /// frames belong to the object, not to this process's private footprint,
  /// and duplicate mappings of one frame in this same address space are
  /// counted once rather than once per virtual alias.
  public borrowing func mappedAndResidentBytes(
    objects: borrowing MemoryObjectSpace
  ) -> (mapped: UInt64, resident: UInt64) {
    var mapped: UInt64 = 0
    var residentPages = 0
    for i in mappings.indices where mappings[i].active {
      mapped = addCharge(mapped, b: mappings[i].size)
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      for page in firstPage..<lastPage {
        if objects.claimPrivateResidentPageForFootprint(mappings[i].object, page: page) {
          residentPages += 1
        }
      }
    }
    for i in mappings.indices where mappings[i].active {
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      objects.clearFootprintMarks(mappings[i].object, pageRange: firstPage..<lastPage)
    }
    return (mapped, UInt64(residentPages) * pageSize)
  }

  /// Find a gap for the mapping and its guards at or above `floor`. The
  /// returned mapping base, rather than the lower guard, is aligned.
  public borrowing func firstFit(
    size: UInt64, floor: UInt64, guardBefore: UInt64 = 0, guardAfter: UInt64 = 0,
    alignment: UInt64? = nil
  ) -> UInt64? {
    let (sizeWithBefore, beforeOverflow) = size.addingReportingOverflow(guardBefore)
    let (guardedSize, afterOverflow) = sizeWithBefore.addingReportingOverflow(guardAfter)
    let alignment = alignment ?? pageSize
    guard size != 0, !beforeOverflow, !afterOverflow,
      alignment >= pageSize, alignment & (alignment - 1) == 0,
      alignedTo(floor, alignment: pageSize), alignedTo(size, alignment: pageSize),
      alignedTo(guardBefore, alignment: pageSize), alignedTo(guardAfter, alignment: pageSize),
      validExtent(floor, length: guardedSize),
      userRegion(floor, length: guardedSize, pageSize: pageSize, userBits: userBits) != 0
    else { return nil }
    func alignedCandidate(_ start: UInt64) -> UInt64? {
      let (mappingBase, baseOverflow) = start.addingReportingOverflow(guardBefore)
      guard !baseOverflow else { return nil }
      let remainder = mappingBase % alignment
      let increment = remainder == 0 ? 0 : alignment - remainder
      let (result, overflow) = start.addingReportingOverflow(increment)
      return overflow ? nil : result
    }
    guard var candidate = alignedCandidate(floor) else { return nil }
    while validExtent(candidate, length: guardedSize)
      && userRegion(candidate, length: guardedSize, pageSize: pageSize, userBits: userBits) != 0
    {
      var blocked = false
      var skip = candidate
      if let occupiedEnd = overlappingOccupiedEnd(candidate, length: guardedSize) {
        blocked = true
        skip = max(skip, occupiedEnd)
      }
      for i in reservations.indices where reservations[i].active {
        let rEnd = reservations[i].base + reservations[i].size
        if candidate < rEnd && candidate + guardedSize > reservations[i].base {
          blocked = true
          skip = max(skip, rEnd)
        }
      }
      if !blocked { return candidate + guardBefore }
      guard skip > candidate, let next = alignedCandidate(skip) else { return nil }
      candidate = next
    }
    return nil
  }
}

/// Random slide within the requested entropy, page aligned. The caller mixes
/// boot entropy separately for executable images, stacks and heap spans; this
/// function never derives one region's slide from another's.
public func randomSlide(_ entropyBits: UInt8, pageSize: UInt64, random: UInt64) -> UInt64? {
  guard entropyBits <= 32, pageSize == 4096 || pageSize == 16384 else { return nil }
  let quantum = pageSize << UInt64(entropyBits)
  guard quantum >= pageSize else { return nil }
  return (random % (UInt64(1) << UInt64(entropyBits))) * pageSize
}

public enum LargePageKind: UInt8, Equatable, Sendable {
  case none = 0
  case aarch64Contiguous2MiB = 1
  case aarch64Block32MiB = 2
  case aarch64Direct64GiB = 3
  case x64Page2MiB = 4
  case x64Page1GiB = 5
  case rv64Napot64KiB = 6
  case rv64Page2MiB = 7
  case rv64Page1GiB = 8
}

public func largePageSize(_ architecture: MemoryArchitecture, kind: LargePageKind) -> UInt64 {
  switch (architecture, kind) {
  case (.aarch64, .aarch64Contiguous2MiB): return 2 * 1024 * 1024
  case (.aarch64, .aarch64Block32MiB): return 32 * 1024 * 1024
  case (.aarch64, .aarch64Direct64GiB): return 64 * 1024 * 1024 * 1024
  case (.x64, .x64Page2MiB), (.rv64, .rv64Page2MiB): return 2 * 1024 * 1024
  case (.x64, .x64Page1GiB), (.rv64, .rv64Page1GiB): return 1024 * 1024 * 1024
  case (.rv64, .rv64Napot64KiB): return 64 * 1024
  default: return 0
  }
}

/// Transparent promotion is legal only when the whole large page is inside
/// one mapping, aligned, fully populated and uniform in permission. Otherwise
/// the kernel keeps or reinstalls base pages; faults use the same predicate
/// for merge and COW/decommit use it negatively for split.
public func canPromoteLargePage(
  architecture: MemoryArchitecture, kind: LargePageKind, mappingBase: UInt64,
  mappingSize: UInt64, largeBase: UInt64, populatedBytes: UInt64, uniformPermissions: Bool
) -> Bool {
  let size = largePageSize(architecture, kind: kind)
  guard size != 0, uniformPermissions, alignedTo(largeBase, alignment: size),
    validExtent(largeBase, length: size), populatedBytes == size,
    withinRange(largeBase, length: size, lower: mappingBase, upper: mappingBase + mappingSize)
  else { return false }
  return true
}

public enum MemoryRandomizationRegion: UInt8, Equatable, Sendable {
  case executableImage = 0
  case frameworkImage = 1
  case stack = 2
  case heapSpan = 3
  case gpuAddressSpace = 4
  case kernelImage = 5
}

public func requiredRandomEntropy(_ region: MemoryRandomizationRegion) -> UInt8 {
  switch region {
  case .executableImage, .frameworkImage: return 28
  case .stack, .heapSpan: return 30
  case .gpuAddressSpace: return 24
  case .kernelImage: return 18
  }
}

/// The architecture tables give the same entropy on all three reference ISAs.
/// A slide may be zero; entropy is a property of the draw width, not of the
/// resulting displacement.
public func validRandomDraw(
  _ region: MemoryRandomizationRegion, entropyBits: UInt8, draw: UInt64
) -> Bool {
  let required = requiredRandomEntropy(region)
  return entropyBits == required && required < 64 && draw < (UInt64(1) << UInt64(required))
}
