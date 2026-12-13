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

/// Kernel high-half width implied by the §13.1 translation mode. x64 and
/// rv64 scale their canonical kernel half with the user mode; aarch64 uses
/// 47 bits unless the machine has FEAT_LPA2, whose opt-in TTBR1 range is
/// 52 bits. Passing the LPA2 flag for another ISA is invalid evidence.
public func kernelAddressWidth(
  _ architecture: MemoryArchitecture, userBits: UInt8, aarch64LPA2: Bool = false
) -> UInt8? {
  guard validUserAddressWidth(architecture, userBits: userBits) else { return nil }
  if aarch64LPA2 {
    guard architecture == .aarch64 else { return nil }
    return 52
  }
  return userBits
}

/// Canonical high-half kernel range for a translation width. User addresses
/// occupy the low `2^userBits` bytes; the kernel range is the high canonical
/// range of `kernelAddressWidth` bytes. The architecture package performs
/// sign-bit details; this predicate only accepts addresses wholly inside
/// that kernel high half.
public func kernelAddressRangeContains(
  _ architecture: MemoryArchitecture, userBits: UInt8, address: UInt64, length: UInt64,
  aarch64LPA2: Bool = false
) -> Bool {
  guard let kernelBits = kernelAddressWidth(
    architecture, userBits: userBits, aarch64LPA2: aarch64LPA2), length != 0
  else { return false }
  let lower = UInt64(0) &- (UInt64(1) << UInt64(kernelBits))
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
  /// Doubly linked exact-object reverse chain. Object resize uses this chain
  /// to inspect only mappings that can reference the object (plus fixed-hash
  /// collisions), rather than scanning unrelated mappings in the space.
  fileprivate var objectNext = -1
  fileprivate var objectPrevious = -1
  /// Fixed bucket-head storage for the exact-object reverse index. Every slot
  /// carries one bucket whether active or not, so this field survives payload
  /// teardown and reuse just as it does in the shared-virtual binding table.
  fileprivate var objectBucketHead = -1
  public init() {}
}

/// Caller-owned index state for one user address space. Active mappings form
/// a self-balancing AVL tree keyed by base address, while inactive records
/// form an intrusive free list. Lookup, insertion and removal are therefore
/// logarithmic or constant in unrelated mapping count; no mapping operation
/// rebuilds the index. No AVL helper recurses (§8.1 rule 5): each keeps its way down the tree in a
/// `TreePath` in its own frame, so the stack an operation takes is fixed
/// whatever the tree holds (§8.3).
public struct UserAddressSpaceIndex {
  fileprivate var treeRoot = -1
  fileprivate var mappingFreeHead = -1
  public fileprivate(set) var activeMappings = 0
  public fileprivate(set) var freeMappings = 0
  /// Reservation indexes. Active reservations form the same kind of
  /// base-address AVL as mappings; inactive records form an intrusive free
  /// list. The counters make capacity validation constant-time.
  fileprivate var reservationTreeRoot = -1
  fileprivate var reservationFreeHead = -1
  public fileprivate(set) var activeReservations = 0
  public fileprivate(set) var freeReservations = 0
  /// Live mapping nodes visited by the most recent footprint accounting pass.
  /// Footprint needs two active-tree traversals (mark, then clear), so the
  /// count is exactly twice the active mapping count and independent of the
  /// fixed mapping-table capacity.
  public fileprivate(set) var lastFootprintMappingVisits = 0
  /// Active nodes visited by the most recent teardown. Teardown must be
  /// proportional to mappings that exist, never to provisioned empty slots.
  public fileprivate(set) var lastDrainMappingVisits = 0
  /// Generation of the mapping tree's shape and protection state (section
  /// 13.5, MM-245): every successful map, split, removal or protection
  /// change advances it. A fault whose backing I/O left the memory owner's
  /// serialization validates the generation again before publication, so a
  /// translation is never published into a mapping that was unmapped,
  /// protected or split while the operation was outstanding. Zero is never
  /// a live generation.
  public fileprivate(set) var mappingEpoch: UInt64 = 1
  public init() {}
}

public struct ReservationRecord {
  fileprivate var active = false
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  /// While inactive `indexNext` threads the reservation free list. While
  /// active, left/right and height form the base-address AVL tree.
  fileprivate var indexNext = -1
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexHeight: UInt8 = 0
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

/// §32: the mappings one process may hold. An address space is given the
/// storage for its mapping records, so the limit is a bound on that storage:
/// storage for more is an invalid configuration, and a process that fills
/// what it was given is refused the next mapping as resource exhaustion.
public let maximumMappingsPerProcess = 1_048_576

/// Fixed-capacity user address-space map. The records are policy and fault
/// routing metadata; architecture packages own the page-table writes and TLB
/// invalidation after a successful decision here.
public struct UserAddressSpace: ~Copyable {
  private let mappings: RecordTable<MappingRecord>
  private let reservations: RecordTable<ReservationRecord>
  private let index: RecordCell<UserAddressSpaceIndex>
  public let architecture: MemoryArchitecture
  public let pageSize: UInt64
  public let userBits: UInt8

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    mappings: UnsafeMutableBufferPointer<MappingRecord>,
    reservations: UnsafeMutableBufferPointer<ReservationRecord>,
    index: UnsafeMutablePointer<UserAddressSpaceIndex>,
    architecture: MemoryArchitecture, userBits: UInt8
  ) {
    guard !mappings.isEmpty, mappings.count <= maximumMappingsPerProcess,
      !reservations.isEmpty, validUserAddressWidth(architecture, userBits: userBits)
    else { return nil }
    let pageSize: UInt64 = architecture == .aarch64 ? 16384 : 4096
    for i in mappings.indices { unsafe mappings[i] = MappingRecord() }
    for i in reservations.indices { unsafe reservations[i] = ReservationRecord() }
    unsafe index.pointee = UserAddressSpaceIndex()
    self.mappings = unsafe RecordTable(mappings)
    self.reservations = unsafe RecordTable(reservations)
    self.index = unsafe RecordCell(index)
    self.architecture = architecture
    self.pageSize = pageSize
    self.userBits = userBits
    rebuildFreeMappingList()
    rebuildFreeReservationList()
  }

  /// Rebuild the reservation free list after wholesale initialization. All
  /// ordinary reservation operations update the list and tree incrementally.
  private func rebuildFreeReservationList() {
    var head = -1
    for slot in stride(from: reservations.count - 1, through: 0, by: -1) {
      reservations[slot].indexNext = head
      head = slot
    }
    index.pointee.reservationFreeHead = head
    index.pointee.freeReservations = reservations.count
    index.pointee.activeReservations = 0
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
  /// object or rights metadata can reach a later mapping. The slot's reverse
  /// bucket head is index storage rather than payload and survives the reset:
  /// other live mappings may still be chained through this bucket.
  private func releaseMappingSlot(_ slot: Int) {
    let objectBucketHead = mappings[slot].objectBucketHead
    mappings[slot] = MappingRecord()
    mappings[slot].objectBucketHead = objectBucketHead
    mappings[slot].indexNext = index.pointee.mappingFreeHead
    index.pointee.mappingFreeHead = slot
    index.pointee.freeMappings += 1
    noteMappingMutation()
  }

  /// Advance the mapping generation, never producing zero: an in-flight
  /// fault snapshot taken before this mutation can no longer validate.
  private func noteMappingMutation() {
    index.pointee.mappingEpoch &+= 1
    if index.pointee.mappingEpoch == 0 { index.pointee.mappingEpoch = 1 }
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

  /// Insert one active record keyed by its unique base. The path down is
  /// relinked and rebalanced from the new leaf up; the side a subtree hangs
  /// on is read from the keys again, which rotations below do not change.
  private func insertNode(_ root: Int, slot: Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      path.push(node)
      node = mappings[slot].base < mappings[node].base ? mappings[node].indexLeft : mappings[node].indexRight
    }
    var subtree = slot
    while let parent = path.pop() {
      if mappings[slot].base < mappings[parent].base {
        mappings[parent].indexLeft = subtree
      } else {
        mappings[parent].indexRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  /// Remove and return the minimum node in a subtree, preserving the actual
  /// records rather than copying mapping payloads between slots.
  private func removeMinimum(
    _ root: Int, path: inout TreePath
  ) -> (minimum: Int, root: Int) {
    let floor = path.count
    var minimum = root
    while mappings[minimum].indexLeft >= 0 {
      path.push(minimum)
      minimum = mappings[minimum].indexLeft
    }
    var subtree = mappings[minimum].indexRight
    while path.count > floor, let parent = path.pop() {
      mappings[parent].indexLeft = subtree
      subtree = rebalanced(parent)
    }
    return (minimum, subtree)
  }

  /// Delete one node by base. Two-child deletion splices the inorder
  /// successor into the deleted node's position structurally; slot identity
  /// and payload ownership therefore remain stable for every live mapping.
  private func removeNode(_ root: Int, base: UInt64) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      let ordering = base == mappings[node].base ? 0 : (base < mappings[node].base ? -1 : 1)
      if ordering == 0 { break }
      path.push(node)
      node = ordering < 0 ? mappings[node].indexLeft : mappings[node].indexRight
    }
    guard node >= 0 else { return root }
    let left = mappings[node].indexLeft
    let right = mappings[node].indexRight
    var subtree: Int
    if left < 0 {
      subtree = right
    } else if right < 0 {
      subtree = left
    } else {
      let successor = removeMinimum(right, path: &path)
      mappings[successor.minimum].indexLeft = left
      mappings[successor.minimum].indexRight = successor.root
      subtree = rebalanced(successor.minimum)
    }
    while let parent = path.pop() {
      if (base == mappings[parent].base ? 0 : (base < mappings[parent].base ? -1 : 1)) < 0 {
        mappings[parent].indexLeft = subtree
      } else {
        mappings[parent].indexRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  /// SplitMix-style finalizer. Kernel-controlled object slots and generations
  /// are avalanche-mixed so sequential handles do not collect in one fixed
  /// bucket. There is one bucket per mapping slot, keeping mean chain length
  /// independent of active mapping count rather than proportional to it.
  private static func avalanche(_ input: UInt64) -> UInt64 {
    var value = input
    value ^= value >> 30
    value = value &* 0xbf58_476d_1ce4_e5b9
    value ^= value >> 27
    value = value &* 0x94d0_49bb_1331_11eb
    value ^= value >> 31
    return value
  }

  private func objectBucket(_ object: MemoryObjectHandle) -> Int {
    let slotBits = UInt64(UInt(bitPattern: object.slot))
    let mixed = slotBits ^ (object.generation &* 0x9e37_79b9_7f4a_7c15)
    return Int(Self.avalanche(mixed) % UInt64(mappings.count))
  }

  private func linkObjectChain(_ slot: Int) {
    let bucket = objectBucket(mappings[slot].object)
    let old = mappings[bucket].objectBucketHead
    mappings[slot].objectPrevious = -1
    mappings[slot].objectNext = old
    if old >= 0 { mappings[old].objectPrevious = slot }
    mappings[bucket].objectBucketHead = slot
  }

  private func unlinkObjectChain(_ slot: Int) {
    let bucket = objectBucket(mappings[slot].object)
    let previous = mappings[slot].objectPrevious
    let next = mappings[slot].objectNext
    if previous == -1 {
      mappings[bucket].objectBucketHead = next
    } else {
      mappings[previous].objectNext = next
    }
    if next >= 0 { mappings[next].objectPrevious = previous }
    mappings[slot].objectPrevious = -1
    mappings[slot].objectNext = -1
  }

  private func insertIndex(_ slot: Int) {
    mappings[slot].indexNext = -1
    mappings[slot].indexLeft = -1
    mappings[slot].indexRight = -1
    mappings[slot].indexHeight = 1
    index.pointee.treeRoot = insertNode(index.pointee.treeRoot, slot: slot)
    linkObjectChain(slot)
    index.pointee.activeMappings += 1
  }

  private func removeIndex(_ slot: Int) {
    unlinkObjectChain(slot)
    index.pointee.treeRoot = removeNode(index.pointee.treeRoot, base: mappings[slot].base)
    mappings[slot].indexNext = -1
    mappings[slot].indexLeft = -1
    mappings[slot].indexRight = -1
    mappings[slot].indexHeight = 0
    index.pointee.activeMappings -= 1
  }

  /// Drain helper. The first pass unlinks object-owner chains while every
  /// payload is still intact; the second releases tree nodes. Traversal is
  /// proportional to active mappings, never provisioned empty capacity.
  private func forEachActiveTreeNode(_ slot: Int, visit: (Int) -> Void) {
    var path = TreePath()
    var node = slot
    while true {
      while node >= 0 {
        path.push(node)
        node = mappings[node].indexLeft
      }
      guard let current = path.pop() else { return }
      // Capture the right link before the callback: the release pass
      // deliberately resets the node's intrusive links when returning its
      // slot to the free list, and must not lose the right subtree as a
      // consequence. The left subtree was visited before this node, and the
      // nodes still on the path have not been handed to the callback.
      let right = mappings[current].indexRight
      visit(current)
      node = right
    }
  }

  private func unlinkAllObjectChains() {
    forEachActiveTreeNode(index.pointee.treeRoot) { slot in
      unlinkObjectChain(slot)
    }
  }

  private func releaseActiveTreeNodes(visit: (MemoryObjectHandle, UInt64) -> Void) {
    forEachActiveTreeNode(index.pointee.treeRoot) { slot in
      index.pointee.lastDrainMappingVisits += 1
      visit(mappings[slot].object, mappings[slot].size)
      releaseMappingSlot(slot)
      index.pointee.activeMappings -= 1
    }
  }

  /// Claim one inactive reservation record in constant time.
  private func claimFreeReservationSlot() -> Int? {
    let slot = index.pointee.reservationFreeHead
    guard slot >= 0, reservations.indices.contains(slot), !reservations[slot].active,
      index.pointee.freeReservations != 0
    else { return nil }
    index.pointee.reservationFreeHead = reservations[slot].indexNext
    index.pointee.freeReservations -= 1
    reservations[slot].indexNext = -1
    return slot
  }

  /// Return a reservation record after its tree node has been removed.
  private func releaseReservationSlot(_ slot: Int) {
    reservations[slot] = ReservationRecord()
    reservations[slot].indexNext = index.pointee.reservationFreeHead
    index.pointee.reservationFreeHead = slot
    index.pointee.freeReservations += 1
  }

  private func reservationHeight(_ slot: Int) -> Int {
    slot < 0 ? 0 : Int(reservations[slot].indexHeight)
  }

  private func updateReservationHeight(_ slot: Int) {
    reservations[slot].indexHeight = UInt8(
      1 + max(reservationHeight(reservations[slot].indexLeft),
        reservationHeight(reservations[slot].indexRight)))
  }

  private func rotateReservationLeft(_ root: Int) -> Int {
    let right = reservations[root].indexRight
    let transferred = reservations[right].indexLeft
    reservations[root].indexRight = transferred
    reservations[right].indexLeft = root
    updateReservationHeight(root)
    updateReservationHeight(right)
    return right
  }

  private func rotateReservationRight(_ root: Int) -> Int {
    let left = reservations[root].indexLeft
    let transferred = reservations[left].indexRight
    reservations[root].indexLeft = transferred
    reservations[left].indexRight = root
    updateReservationHeight(root)
    updateReservationHeight(left)
    return left
  }

  private func rebalancedReservation(_ root: Int) -> Int {
    updateReservationHeight(root)
    let balance = reservationHeight(reservations[root].indexLeft)
      - reservationHeight(reservations[root].indexRight)
    if balance > 1 {
      let left = reservations[root].indexLeft
      if reservationHeight(reservations[left].indexLeft)
        < reservationHeight(reservations[left].indexRight) {
        reservations[root].indexLeft = rotateReservationLeft(left)
      }
      return rotateReservationRight(root)
    }
    if balance < -1 {
      let right = reservations[root].indexRight
      if reservationHeight(reservations[right].indexRight)
        < reservationHeight(reservations[right].indexLeft) {
        reservations[root].indexRight = rotateReservationRight(right)
      }
      return rotateReservationLeft(root)
    }
    return root
  }

  private func insertReservationNode(_ root: Int, slot: Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      path.push(node)
      node = reservations[slot].base < reservations[node].base ? reservations[node].indexLeft : reservations[node].indexRight
    }
    var subtree = slot
    while let parent = path.pop() {
      if reservations[slot].base < reservations[parent].base {
        reservations[parent].indexLeft = subtree
      } else {
        reservations[parent].indexRight = subtree
      }
      subtree = rebalancedReservation(parent)
    }
    return subtree
  }

  private func removeReservationMinimum(
    _ root: Int, path: inout TreePath
  ) -> (minimum: Int, root: Int) {
    let floor = path.count
    var minimum = root
    while reservations[minimum].indexLeft >= 0 {
      path.push(minimum)
      minimum = reservations[minimum].indexLeft
    }
    var subtree = reservations[minimum].indexRight
    while path.count > floor, let parent = path.pop() {
      reservations[parent].indexLeft = subtree
      subtree = rebalancedReservation(parent)
    }
    return (minimum, subtree)
  }

  private func removeReservationNode(_ root: Int, base: UInt64) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      let ordering = base == reservations[node].base ? 0 : (base < reservations[node].base ? -1 : 1)
      if ordering == 0 { break }
      path.push(node)
      node = ordering < 0 ? reservations[node].indexLeft : reservations[node].indexRight
    }
    guard node >= 0 else { return root }
    let left = reservations[node].indexLeft
    let right = reservations[node].indexRight
    var subtree: Int
    if left < 0 {
      subtree = right
    } else if right < 0 {
      subtree = left
    } else {
      let successor = removeReservationMinimum(right, path: &path)
      reservations[successor.minimum].indexLeft = left
      reservations[successor.minimum].indexRight = successor.root
      subtree = rebalancedReservation(successor.minimum)
    }
    while let parent = path.pop() {
      if (base == reservations[parent].base ? 0 : (base < reservations[parent].base ? -1 : 1)) < 0 {
        reservations[parent].indexLeft = subtree
      } else {
        reservations[parent].indexRight = subtree
      }
      subtree = rebalancedReservation(parent)
    }
    return subtree
  }

  private func insertReservationIndex(_ slot: Int) {
    reservations[slot].indexNext = -1
    reservations[slot].indexLeft = -1
    reservations[slot].indexRight = -1
    reservations[slot].indexHeight = 1
    index.pointee.reservationTreeRoot = insertReservationNode(
      index.pointee.reservationTreeRoot, slot: slot)
    index.pointee.activeReservations += 1
  }

  private func removeReservationIndex(_ slot: Int) {
    index.pointee.reservationTreeRoot = removeReservationNode(
      index.pointee.reservationTreeRoot, base: reservations[slot].base)
    reservations[slot].indexNext = -1
    reservations[slot].indexLeft = -1
    reservations[slot].indexRight = -1
    reservations[slot].indexHeight = 0
    index.pointee.activeReservations -= 1
  }

  /// First reservation whose base is not below `base`.
  private func lowerBoundReservationSlot(
    _ base: UInt64
  ) -> Int? {
    var probes = 0
    return lowerBoundReservationSlot(base, probes: &probes)
  }

  private func lowerBoundReservationSlot(
    _ base: UInt64, probes: inout Int
  ) -> Int? {
    var node = index.pointee.reservationTreeRoot
    var candidate = -1
    while node >= 0 {
      probes += 1
      if reservations[node].base >= base {
        candidate = node
        node = reservations[node].indexLeft
      } else {
        node = reservations[node].indexRight
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// Greatest reservation whose base is strictly below `base`.
  private func strictPredecessorReservationSlot(
    _ base: UInt64
  ) -> Int? {
    var probes = 0
    return strictPredecessorReservationSlot(base, probes: &probes)
  }

  private func strictPredecessorReservationSlot(
    _ base: UInt64, probes: inout Int
  ) -> Int? {
    var node = index.pointee.reservationTreeRoot
    var candidate = -1
    while node >= 0 {
      probes += 1
      if reservations[node].base < base {
        candidate = node
        node = reservations[node].indexRight
      } else {
        node = reservations[node].indexLeft
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  private func reservationEnd(_ slot: Int) -> UInt64 {
    reservations[slot].base + reservations[slot].size
  }

  /// Reservation containing `address`, if one exists. Reservations do not
  /// overlap, so only the exact lower bound or its strict predecessor can.
  private func reservationSlotContaining(
    _ address: UInt64
  ) -> Int? {
    var probes = 0
    return reservationSlotContaining(address, probes: &probes)
  }

  private func reservationSlotContaining(
    _ address: UInt64, probes: inout Int
  ) -> Int? {
    if let lower = lowerBoundReservationSlot(address, probes: &probes),
      reservations[lower].base == address
    { return lower }
    guard let predecessor = strictPredecessorReservationSlot(address, probes: &probes),
      address < reservationEnd(predecessor)
    else { return nil }
    return predecessor
  }

  /// First reservation overlapping `[base, end)`. The predecessor is the only
  /// extent that can overlap from the left; the lower bound is the first that
  /// can overlap from inside or to the right.
  private func firstOverlappingReservationSlot(
    base: UInt64, end: UInt64
  ) -> Int? {
    var probes = 0
    return firstOverlappingReservationSlot(base: base, end: end, probes: &probes)
  }

  private func firstOverlappingReservationSlot(
    base: UInt64, end: UInt64, probes: inout Int
  ) -> Int? {
    if let predecessor = strictPredecessorReservationSlot(base, probes: &probes),
      reservationEnd(predecessor) > base
    { return predecessor }
    if let lower = lowerBoundReservationSlot(base, probes: &probes),
      reservations[lower].base < end
    { return lower }
    return nil
  }

  private func nextReservationSlot(after slot: Int) -> Int? {
    guard reservations[slot].base != .max else { return nil }
    return lowerBoundReservationSlot(reservations[slot].base + 1)
  }

  /// Furthest end of reservations overlapping the candidate extent. Iteration
  /// visits only overlapping reservations; disjoint reservations elsewhere in
  /// the address space stay in untouched AVL subtrees.
  private func overlappingReservationEnd(base: UInt64, end: UInt64) -> UInt64? {
    var result: UInt64? = nil
    var cursor = firstOverlappingReservationSlot(base: base, end: end)
    while let slot = cursor, reservations[slot].base < end {
      result = max(result ?? 0, reservationEnd(slot))
      cursor = nextReservationSlot(after: slot)
    }
    return result
  }

  /// Diagnostic tree depth evidence for reservation containment lookup.
  borrowing func reservationContainmentProbeCount(base: UInt64, length: UInt64) -> Int {
    var probes = 0
    if let slot = reservationSlotContaining(base, probes: &probes),
      fitsReservation(
        base, size: length, reservedBase: reservations[slot].base,
        reservedSize: reservations[slot].size) {
      return probes
    }
    return probes
  }

  /// Balanced-tree lookup. Because mappings never overlap, ordering by base is
  /// sufficient: an address below this base goes left, one at or after the end
  /// goes right, and anything else is inside this mapping.
  private func lookupSlot(_ address: UInt64) -> Int? {
    var probes = 0
    return lookupSlot(address, probes: &probes)
  }

  private func lookupSlot(_ address: UInt64, probes: inout Int) -> Int? {
    var slot = index.pointee.treeRoot
    while slot >= 0 {
      probes += 1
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
    _ root: Int, base: UInt64, end: UInt64, visit: (Int) -> Void
  ) {
    var path = TreePath()
    var node = root
    while true {
      while node >= 0 {
        path.push(node)
        node = base < mappings[node].base ? mappings[node].indexLeft : -1
      }
      guard let current = path.pop() else { return }
      let mappingBase = mappings[current].base
      let mappingEnd = mappings[current].base + mappings[current].size
      if base < mappingEnd && end > mappingBase { visit(current) }
      node = end > mappingEnd ? mappings[current].indexRight : -1
    }
  }

  private func forEachOverlappingMapping(
    base: UInt64, size: UInt64, visit: (Int) -> Void
  ) {
    guard size != 0, validExtent(base, length: size) else { return }
    walkOverlappingMappings(
      index.pointee.treeRoot, base: base, end: base + size, visit: visit)
  }

  /// Inorder traversal of only the active mapping AVL. The tree height is
  /// logarithmic in live mappings, so this walk never scans the
  /// fixed table's inactive slots. Callers that need every mapping (process
  /// footprint accounting and teardown) remain proportional to live mappings.
  private func walkActiveMappings(_ root: Int, visit: (Int) -> Void) {
    var path = TreePath()
    var node = root
    while true {
      while node >= 0 {
        path.push(node)
        node = mappings[node].indexLeft
      }
      guard let current = path.pop() else { return }
      visit(current)
      node = mappings[current].indexRight
    }
  }

  private func forEachActiveMapping(_ visit: (Int) -> Void) {
    walkActiveMappings(index.pointee.treeRoot, visit: visit)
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
  private func occupiedNode(_ root: Int, base: UInt64, end: UInt64) -> Bool {
    var path = TreePath()
    var node = root
    while true {
      while node >= 0 {
        path.push(node)
        let first = mappings[node].base - mappings[node].guardBefore
        node = base < first ? mappings[node].indexLeft : -1
      }
      guard let current = path.pop() else { return false }
      let first = mappings[current].base - mappings[current].guardBefore
      let last =
        mappings[current].base + mappings[current].size + mappings[current].guardAfter
      if base < last && end > first { return true }
      node = end > last ? mappings[current].indexRight : -1
    }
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
  private func overlappingOccupiedEndNode(_ root: Int, base: UInt64, end: UInt64) -> UInt64? {
    var path = TreePath()
    var node = root
    var result: UInt64? = nil
    while true {
      while node >= 0 {
        path.push(node)
        let first = mappings[node].base - mappings[node].guardBefore
        node = base < first ? mappings[node].indexLeft : -1
      }
      guard let current = path.pop() else { return result }
      let first = mappings[current].base - mappings[current].guardBefore
      let last =
        mappings[current].base + mappings[current].size + mappings[current].guardAfter
      if base < last && end > first { result = max(result ?? 0, last) }
      node = end > last ? mappings[current].indexRight : -1
    }
  }

  private func overlappingOccupiedEnd(_ base: UInt64, length: UInt64) -> UInt64? {
    guard validExtent(base, length: length) else { return nil }
    return overlappingOccupiedEndNode(index.pointee.treeRoot, base: base, end: base + length)
  }

  private func reserved(_ base: UInt64, length: UInt64) -> Bool {
    guard validExtent(base, length: length) else { return false }
    return firstOverlappingReservationSlot(base: base, end: base + length) != nil
  }

  private func reservationContains(_ base: UInt64, length: UInt64) -> Bool {
    guard validExtent(base, length: length),
      let slot = reservationSlotContaining(base)
    else { return false }
    return fitsReservation(
      base, size: length, reservedBase: reservations[slot].base,
      reservedSize: reservations[slot].size)
  }

  /// Reserve a fixed-address interval. The reservation itself owns no object;
  /// it only authorizes later fixed mappings inside it and excludes the range
  /// from dynamic placement.
  public borrowing func reserve(base: UInt64, size: UInt64) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      userRegion(base, length: size, pageSize: pageSize, userBits: userBits) != 0,
      !occupied(base, length: size), !reserved(base, length: size),
      let slot = claimFreeReservationSlot()
    else { return false }
    reservations[slot].active = true
    reservations[slot].base = base
    reservations[slot].size = size
    insertReservationIndex(slot)
    return true
  }

  public borrowing func unreserve(base: UInt64) -> Bool {
    guard let slot = lowerBoundReservationSlot(base), reservations[slot].base == base
    else { return false }
    var hasMapping = false
    forEachOverlappingMapping(
      base: reservations[slot].base, size: reservations[slot].size
    ) { _ in hasMapping = true }
    if hasMapping { return false }
    removeReservationIndex(slot)
    releaseReservationSlot(slot)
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
      // The fixed-address authority must cover the whole occupied extent,
      // including its guards. Otherwise a one-page reservation at the edge of
      // an unreserved range could still exclude adjacent addresses the
      // process never reserved.
      guard alignedTo(fixed, alignment: pageSize), fixed >= guardBefore,
        validExtent(fixed - guardBefore, length: guardedSize),
        reservationContains(fixed - guardBefore, length: guardedSize),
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
    noteMappingMutation()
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
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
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
    fileReadAhead: FileReadAheadContext? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> ObjectFaultResolution {
    guard space.pageSize == Int(pageSize),
      let info = lookup(address, write: write, execute: execute)
    else { return .exception }
    let page = Int(info.objectOffset / UInt64(space.pageSize))
    let writable = write && info.protection == .readWrite
    return unsafe space.resolveFault(
      info.object, page: page, writable: writable,
      frameScratch: frameScratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: swapInput,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
      upgradeFilePage: upgradeFilePage, fileReadAhead: fileReadAhead,
      compressedPools: population)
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
  public borrowing func largePagePromotionProof(
    space: borrowing MemoryObjectSpace, address: UInt64, kind: LargePageKind
  ) -> LargePagePromotionProof? {
    guard space.pageSize == Int(pageSize),
      let info = lookup(address, write: false, execute: false)
    else { return nil }
    let size = largePageSize(architecture, kind: kind)
    guard size != 0, size % pageSize == 0 else { return nil }
    let largeBase = address - address % size
    guard withinRange(largeBase, length: size, lower: info.base, upper: info.base + info.size)
    else { return nil }
    let pagesPerLarge = Int(size / pageSize)
    // `info.objectOffset` is the object offset of the faulting address, so
    // the large extent's first byte is that offset minus the distance the
    // faulting address sits above the extent base.
    let firstPage = Int((info.objectOffset - (address - largeBase)) / UInt64(space.pageSize))
    var populated = 0
    for page in firstPage..<(firstPage + pagesPerLarge) {
      guard let backing = space.faultBacking(info.object, page: page),
        backing == .resident || backing == .copyOnWrite
      else { return nil }
      populated += 1
    }
    // Population alone is insufficient: one transparent large translation is
    // one physical extent. The frame allocator normally supplies contiguous
    // runs, while reclaim, decommit and recommit may fragment them; in that
    // state the correct action is to retain base translations until a merge
    // can recreate contiguity.
    guard space.residentPhysicallyContiguous(
      info.object, pageRange: firstPage..<(firstPage + pagesPerLarge))
    else { return nil }
    guard canPromoteLargePage(
      architecture: architecture, kind: kind, mappingBase: info.base, mappingSize: info.size,
      largeBase: largeBase, populatedBytes: UInt64(populated) * pageSize,
      uniformPermissions: true)
    else { return nil }
    return LargePagePromotionProof(base: largeBase, kind: kind, size: size)
  }

  /// Boolean compatibility wrapper for callers that only need the promotion
  /// decision. Translation owners use `largePagePromotionProof` and consume
  /// the returned proof when merging translations.
  public borrowing func largePagePromotion(
    space: borrowing MemoryObjectSpace, address: UInt64, kind: LargePageKind
  ) -> Bool {
    largePagePromotionProof(space: space, address: address, kind: kind) != nil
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
    // The tail slot's distributed reverse-index bucket may serve unrelated
    // live mappings. Copying the head payload must not overwrite that index
    // storage; object-chain links themselves are rebuilt by insertIndex.
    let tailObjectBucketHead = mappings[tail].objectBucketHead
    mappings[tail] = mappings[slot]
    mappings[tail].objectBucketHead = tailObjectBucketHead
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
    noteMappingMutation()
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
    removedMapping: ((MemoryObjectHandle, UInt64, UInt64) -> Void)? = nil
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
      let object = mappings[slot].object
      let objectOffset = mappings[slot].objectOffset
      let removed = mappings[slot].size
      removeIndex(slot)
      releaseMappingSlot(slot)
      // The fragment is out of the index when its owner hears of it, so
      // what the owner then reads of this address space is what remains.
      if let removedMapping { removedMapping(object, objectOffset, removed) }
    }
    return true
  }

  /// Unmap and release exactly the requested portion of each reservation.
  /// Both mapping and reservation capacity are checked before mutation. The
  /// reservation transformation uses the same ordered-interval index as the
  /// mapping transformation: work is tree depth plus overlapping reservations,
  /// never unrelated reservations elsewhere in the address space.
  public borrowing func unmapAndReleaseRange(
    base: UInt64, size: UInt64,
    removedMapping: ((MemoryObjectHandle, UInt64, UInt64) -> Void)? = nil
  ) -> Bool {
    guard size != 0, alignedTo(base, alignment: pageSize), alignedTo(size, alignment: pageSize),
      validExtent(base, length: size)
    else { return false }
    let end = base + size

    // A reservation spanning the whole release range is the only case that
    // needs a fresh record: its head remains in the original slot and its
    // tail needs one more. Because reservations never overlap, no wholly
    // covered reservation can exist in that case to recycle first.
    var spanningSlot: Int? = nil
    if let candidate = reservationSlotContaining(base),
      reservations[candidate].base < base, reservationEnd(candidate) > end
    {
      spanningSlot = candidate
    }
    guard spanningSlot == nil || index.pointee.freeReservations != 0,
      unmapRange(base: base, size: size, removedMapping: removedMapping)
    else { return false }

    if let head = spanningSlot {
      guard let tail = claimFreeReservationSlot() else { return false }
      let headEnd = reservationEnd(head)
      reservations[tail].active = true
      reservations[tail].base = end
      reservations[tail].size = headEnd - end
      reservations[head].size = base - reservations[head].base
      insertReservationIndex(tail)
      return true
    }

    // Trim a partial head in place. Its key does not change, so the tree
    // stays valid. A spanning head was handled above; every other head ends
    // inside the release range.
    if let head = reservationSlotContaining(base), reservations[head].base < base {
      reservations[head].size = base - reservations[head].base
    }

    // Remove wholly covered reservations in ascending order. The first
    // reservation crossing `end` is the partial tail; changing its base
    // requires a remove/update/insertion of exactly that node.
    while let slot = lowerBoundReservationSlot(base), reservations[slot].base < end {
      let endOfReservation = reservationEnd(slot)
      if endOfReservation <= end {
        removeReservationIndex(slot)
        releaseReservationSlot(slot)
      } else {
        removeReservationIndex(slot)
        reservations[slot].base = end
        reservations[slot].size = endOfReservation - end
        insertReservationIndex(slot)
        break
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
    noteMappingMutation()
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
    var slot = mappings[objectBucket(object)].objectBucketHead
    while slot >= 0 {
      if mappings[slot].object == object {
        let mappedEnd = mappings[slot].objectOffset + mappings[slot].size
        if offset < mappedEnd && end > mappings[slot].objectOffset { return true }
      }
      slot = mappings[slot].objectNext
    }
    return false
  }

  /// Visit the virtual extent of every mapping that covers part of the
  /// object byte range [offset, offset+length): the addresses at which the
  /// frames of that range may be published in this address space. Work is
  /// the object's chain of the reverse index, as for `objectRangeIsMapped`.
  public borrowing func forEachMapping(
    of object: MemoryObjectHandle, offset: UInt64, length: UInt64,
    _ visit: (_ base: UInt64, _ size: UInt64) -> Void
  ) {
    guard length != 0, offset <= UInt64.max - length else { return }
    let end = offset + length
    var slot = mappings[objectBucket(object)].objectBucketHead
    while slot >= 0 {
      let next = mappings[slot].objectNext
      if mappings[slot].object == object {
        let mappedStart = mappings[slot].objectOffset
        let mappedEnd = mappedStart + mappings[slot].size
        if offset < mappedEnd && end > mappedStart {
          let lower = max(offset, mappedStart)
          let upper = min(end, mappedEnd)
          visit(mappings[slot].base + (lower - mappedStart), upper - lower)
        }
      }
      slot = next
    }
  }

  /// Diagnostic reverse-index chain length evidence for conformance. The scan
  /// is exact-object lookup work plus hash collisions, never the fixed mapping
  /// table or unrelated active mappings outside the object's bucket.
  borrowing func objectMappingProbeCount(_ object: MemoryObjectHandle) -> Int {
    var probes = 0
    var slot = mappings[objectBucket(object)].objectBucketHead
    while slot >= 0 {
      probes += 1
      slot = mappings[slot].objectNext
    }
    return probes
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

  /// Generation of the mapping tree's shape and protection state (MM-245).
  /// Fault coordination snapshots take this with the mapping evidence and
  /// validate it again before publication; every successful mutation of a
  /// mapping's extent, split or protection advances it.
  public var mappingEpoch: UInt64 { index.pointee.mappingEpoch }

  /// Whether `address` lies in a guard extent of a live mapping, and on
  /// which side. Guards are unmapped by construction (§13.4.2), so a guard
  /// hit is exactly: no mapping contains the address, and it is within
  /// `guardAfter` bytes above the nearest mapping below it or within
  /// `guardBefore` bytes below the nearest mapping above it. One descent of
  /// the base-address AVL finds both neighbours; unrelated mappings are never
  /// visited. The returned base names the guarded mapping so the thread layer
  /// can tell a stack guard from an allocator-span guard.
  public borrowing func guardRegion(
    containing address: UInt64
  ) -> (mappingBase: UInt64, below: Bool)? {
    var descentSteps = 0
    return guardRegion(containing: address, descentSteps: &descentSteps)
  }

  public borrowing func guardRegion(
    containing address: UInt64, descentSteps: inout Int
  ) -> (mappingBase: UInt64, below: Bool)? {
    var slot = index.pointee.treeRoot
    var floor = -1
    var ceiling = -1
    while slot >= 0 {
      descentSteps += 1
      if address < mappings[slot].base {
        ceiling = slot
        slot = mappings[slot].indexLeft
      } else {
        floor = slot
        slot = mappings[slot].indexRight
      }
    }
    if floor >= 0 {
      let end = mappings[floor].base + mappings[floor].size
      if address < end { return nil }
      if address - end < mappings[floor].guardAfter {
        return (mappings[floor].base, false)
      }
    }
    if ceiling >= 0, mappings[ceiling].base - address <= mappings[ceiling].guardBefore {
      return (mappings[ceiling].base, true)
    }
    return nil
  }

  /// Retire every mapping when its owning address space is torn down.
  public borrowing func drainMappings(_ visit: (MemoryObjectHandle, UInt64) -> Void) {
    index.pointee.lastDrainMappingVisits = 0
    unlinkAllObjectChains()
    releaseActiveTreeNodes(visit: visit)
    index.pointee.treeRoot = -1
    index.pointee.activeMappings = 0
  }

  /// §11.1: a frozen process is first in line for memory reclamation. The
  /// job layer calls this with `true` once the process's threads are stopped
  /// by `Job.freeze` and with `false` at `Job.thaw`. Every resident page the
  /// process maps is marked (or unmarked) in the object space, where
  /// reclamation compresses marked pages before any other (MM-189). Returns
  /// the number of frames whose mark changed. The work is this process's
  /// mapped pages, as for its footprint.
  @discardableResult
  public borrowing func setFrozen(_ frozen: Bool, objects: borrowing MemoryObjectSpace) -> Int {
    var changed = 0
    forEachActiveMapping { i in
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      changed += objects.setReclaimFirst(
        mappings[i].object, pageRange: firstPage..<lastPage, frozen)
    }
    return changed
  }

  /// Conservatively mark every writable mapped object page as written. This
  /// is not the normal evidence path: it exists for teardown or another
  /// operation whose translation-table scan has already failed closed, where
  /// the alternative would be losing writes a hardware leaf observed but
  /// software can no longer decode.
  @discardableResult
  public borrowing func markWritableMappedPagesDirty(
    objects: borrowing MemoryObjectSpace
  ) -> Int {
    var marked = 0
    forEachActiveMapping { i in
      guard mappings[i].protection == .readWrite else { return }
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      for page in firstPage..<lastPage {
        if objects.noteWrite(mappings[i].object, page: page) { marked += 1 }
      }
    }
    return marked
  }

  /// The reservation extent containing `address`, for query and release
  /// composition. nil when no active reservation covers it.
  public borrowing func queryReservation(_ address: UInt64) -> (base: UInt64, size: UInt64)? {
    guard let slot = reservationSlotContaining(address) else { return nil }
    return (reservations[slot].base, reservations[slot].size)
  }

  /// Complete §13.13 footprint accounting for one serialized process memory
  /// query. The first active-mapping pass claims each private resident frame
  /// once and inserts every compressed backing reference into the caller-owned
  /// exact deduplication set; the second pass clears the transient resident
  /// marks. Compressed storage is charged at stored size only once per exact
  /// immutable block, however many clone entries or virtual aliases in this
  /// process reference it. GPU and kernel-memory components are ownership
  /// evidence supplied by their respective owners.
  ///
  /// nil means the deduplication set exhausted its fixed capacity. The set is
  /// still cleared and every resident mark is removed before returning, so a
  /// failed query publishes no transient accounting state.
  public borrowing func processFootprint(
    objects: borrowing MemoryObjectSpace,
    compressedDeduplication deduplication: inout CompressedFootprintSet,
    gpuBytes: UInt64, kernelBytes: UInt64
  ) -> ProcessFootprint? {
    var mapped: UInt64 = 0
    var residentPages = 0
    var compressedStored: UInt64 = 0
    var compressedCapacityFailed = false
    index.pointee.lastFootprintMappingVisits = 0
    forEachActiveMapping { i in
      index.pointee.lastFootprintMappingVisits += 1
      mapped = addCharge(mapped, b: mappings[i].size)
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      for page in firstPage..<lastPage {
        if objects.claimPrivateResidentPageForFootprint(mappings[i].object, page: page) {
          residentPages += 1
        }
        guard !compressedCapacityFailed,
          let compressed = objects.compressedReference(mappings[i].object, page: page)
        else { continue }
        switch deduplication.insert(compressed) {
        case .added:
          compressedStored = addCharge(compressedStored, b: compressed.storedBytes)
        case .alreadyPresent:
          break
        case .capacityExhausted:
          compressedCapacityFailed = true
        }
      }
    }
    forEachActiveMapping { i in
      index.pointee.lastFootprintMappingVisits += 1
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      objects.clearFootprintMarks(mappings[i].object, pageRange: firstPage..<lastPage)
    }
    deduplication.clear()
    guard !compressedCapacityFailed else { return nil }
    let resident = UInt64(residentPages) * pageSize
    return ProcessFootprint(
      mappedBytes: mapped, residentPrivateBytes: resident,
      compressedStoredBytes: compressedStored, gpuBytes: gpuBytes, kernelBytes: kernelBytes,
      totalBytes: footprint(
        resident, compressedStored: compressedStored, gpu: gpuBytes, kernel: kernelBytes))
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
    index.pointee.lastFootprintMappingVisits = 0
    forEachActiveMapping { i in
      index.pointee.lastFootprintMappingVisits += 1
      mapped = addCharge(mapped, b: mappings[i].size)
      let firstPage = Int(mappings[i].objectOffset / pageSize)
      let lastPage = Int((mappings[i].objectOffset + mappings[i].size) / pageSize)
      for page in firstPage..<lastPage {
        if objects.claimPrivateResidentPageForFootprint(mappings[i].object, page: page) {
          residentPages += 1
        }
      }
    }
    forEachActiveMapping { i in
      index.pointee.lastFootprintMappingVisits += 1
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
    alignment: UInt64? = nil, ceiling: UInt64 = .max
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
      && guardedSize <= ceiling && candidate <= ceiling - guardedSize
      && userRegion(candidate, length: guardedSize, pageSize: pageSize, userBits: userBits) != 0
    {
      var blocked = false
      var skip = candidate
      if let occupiedEnd = overlappingOccupiedEnd(candidate, length: guardedSize) {
        blocked = true
        skip = max(skip, occupiedEnd)
      }
      if let reservationEnd = overlappingReservationEnd(
        base: candidate, end: candidate + guardedSize) {
        blocked = true
        skip = max(skip, reservationEnd)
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
  // §13.2 reserves aarch64's 64 GiB block form for the kernel direct map.
  // Transparent user/file-cache promotion may use the contiguous 2 MiB and
  // block 32 MiB forms, but never the direct-map-only extent.
  guard kind != .aarch64Direct64GiB else { return false }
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
