import KCore

/// §8.3 kernel data-stack capacity. The 24 KiB x64/rv64 stacks are six
/// 4 KiB pages; the 32 KiB aarch64 stack is two 16 KiB pages.
public func kernelStackBytes(for architecture: MemoryArchitecture) -> UInt64 {
  architecture == .aarch64 ? 32768 : 24576
}

public func kernelStackPageBytes(for architecture: MemoryArchitecture) -> UInt64 {
  architecture == .aarch64 ? 16384 : 4096
}

/// Largest static depth the build may admit. Exactly 80% does not "exceed"
/// the §8.3 limit; integer truncation is exact for the capacities above.
public func kernelStackDepthBudgetBytes(for architecture: MemoryArchitecture) -> UInt64 {
  kernelStackBytes(for: architecture) * 4 / 5
}

public func kernelStackDepthWithinBudget(
  _ architecture: MemoryArchitecture, measuredBytes: UInt64
) -> Bool {
  measuredBytes <= kernelStackDepthBudgetBytes(for: architecture)
}

public enum KernelStackAccess: UInt8, Equatable, Sendable {
  case outside = 0
  case inaccessible = 1
  case data = 2
  case shadow = 3
  case crossesRegions = 4
}

/// One kernel stack extent in the canonical memory-side layout:
///
///   guard page | data stack | supervisor shadow stack
///
/// The guard is immediately below the data stack, as required for the
/// downward-growing kernel stack. The shadow stack is beside it above the
/// data top; it is page-aligned storage whose architecture-specific paging
/// mode (GCS, CET supervisor shadow stack or Zicfiss) makes ordinary data
/// accesses invalid. Architecture packages own those encodings and the shadow
/// instructions; this layout owns the memory extent, bounds and lifetime.
public struct KernelStackExtent: Equatable, Sendable {
  public let architecture: MemoryArchitecture
  public let base: UInt64
  public let guardBytes: UInt64
  public let dataBase: UInt64
  public let dataBytes: UInt64
  public let shadowBase: UInt64
  public let shadowBytes: UInt64
  public let totalBytes: UInt64

  public init?(architecture: MemoryArchitecture, base: UInt64, shadowBytes: UInt64) {
    let page = kernelStackPageBytes(for: architecture)
    let dataBytes = kernelStackBytes(for: architecture)
    guard base != 0, alignedTo(base, alignment: page), shadowBytes != 0,
      alignedTo(shadowBytes, alignment: page)
    else { return nil }
    let (afterGuard, guardOverflow) = base.addingReportingOverflow(page)
    let (afterData, dataOverflow) = afterGuard.addingReportingOverflow(dataBytes)
    let (end, shadowOverflow) = afterData.addingReportingOverflow(shadowBytes)
    guard !guardOverflow, !dataOverflow, !shadowOverflow,
      validExtent(base, length: end - base)
    else { return nil }
    self.architecture = architecture
    self.base = base
    guardBytes = page
    dataBase = afterGuard
    self.dataBytes = dataBytes
    shadowBase = afterData
    self.shadowBytes = shadowBytes
    totalBytes = end - base
  }

  public var end: UInt64 { base + totalBytes }

  /// Classify an ordinary load/store extent. A range touching two different
  /// regions is invalid rather than partially permitted. Shadow-stack
  /// instructions are not ordinary accesses and are validated by the
  /// architecture package against `shadowBase...shadowBase+shadowBytes`.
  public func ordinaryAccess(at address: UInt64, length: UInt64) -> KernelStackAccess {
    guard length != 0, validExtent(address, length: length) else { return .crossesRegions }
    if withinRange(address, length: length, lower: base, upper: dataBase) {
      return .inaccessible
    }
    if withinRange(address, length: length, lower: dataBase, upper: shadowBase) {
      return .data
    }
    if withinRange(address, length: length, lower: shadowBase, upper: end) {
      return .shadow
    }
    if address < end && base < address + length { return .crossesRegions }
    return .outside
  }

  /// Whether architecture-specific shadow storage may use this exact byte
  /// extent. It must lie wholly inside the shadow stack; crossing into either
  /// the data stack or outside memory is never shadow storage.
  public func shadowStorageContains(at address: UInt64, length: UInt64) -> Bool {
    length != 0 && validExtent(address, length: length)
      && withinRange(address, length: length, lower: shadowBase, upper: end)
  }
}

public enum KernelStackOwner: Equatable, Sendable {
  case thread(UInt64)
  case interrupt(cpu: Int)
  case exception(cpu: Int)
}

private enum KernelStackSlotState: UInt8 {
  case empty = 0
  case active = 1
  case retiring = 2
}

public struct KernelStackSlot {
  fileprivate var state: KernelStackSlotState = .empty
  fileprivate var owner: KernelStackOwner? = nil
  fileprivate var extent: KernelStackExtent? = nil
  fileprivate var shootdownTicket: UInt64 = 0
  /// Intrusive empty-slot chain. Installation pops one known-empty record
  /// rather than scanning active and retiring stack extents.
  fileprivate var freeNext = -1
  /// AVL links while active or retiring. The tree is keyed by extent base;
  /// because occupied extents never overlap, predecessor/successor queries
  /// decide overlap without visiting unrelated stacks.
  fileprivate var treeLeft = -1
  fileprivate var treeRight = -1
  fileprivate var treeHeight: UInt8 = 0
  /// Exact-owner hash chain. Bucket heads live in fixed slot records and
  /// survive owner/state transitions; chain links exist only while occupied.
  fileprivate var ownerLinked = false
  fileprivate var ownerPrevious = -1
  fileprivate var ownerNext = -1
  fileprivate var ownerBucketHead = -1
  public init() {}
}

/// Fixed table of live kernel stack extents. Interrupt and exception stacks
/// are separate owners for each CPU even though their capacities are the
/// same, so an interrupt entry cannot reuse or overlap the exception stack.
/// Retirement is two-phase: detaching the owner is not backing-reuse
/// evidence. The slot is released only after translation-shootdown completion
/// evidence is supplied; until then it continues to overlap-reserve its memory.
///
/// Occupied slots form a base-address AVL tree and an exact-owner hash table;
/// empty slots form an intrusive free list. Lookup, installation, retirement
/// completion and overlap rejection therefore cost tree depth or a fixed hash
/// chain rather than a scan of unrelated kernel stacks. No AVL helper recurses (§8.1 rule 5): each keeps its way down the tree in a
/// `TreePath` in its own frame, so the stack an operation takes is fixed
/// whatever the tree holds (§8.3).
public struct KernelStackTable: ~Copyable {
  private let slots: RecordTable<KernelStackSlot>
  public let architecture: MemoryArchitecture
  public let cpuCount: Int
  private var freeHead = -1
  private var treeRoot = -1
  private var live = 0
  /// Tree nodes inspected by the last installation's predecessor/successor
  /// overlap proof. The bound is two AVL search paths, not table cardinality.
  public private(set) var lastInstallOverlapProbes = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    slots: UnsafeMutableBufferPointer<KernelStackSlot>, architecture: MemoryArchitecture,
    cpuCount: Int
  ) {
    guard (1...4096).contains(cpuCount), !slots.isEmpty else { return nil }
    for i in slots.indices {
      unsafe slots[i] = KernelStackSlot()
      unsafe slots[i].freeNext = i + 1 == slots.count ? -1 : i + 1
    }
    self.slots = unsafe RecordTable(slots)
    self.architecture = architecture
    self.cpuCount = cpuCount
    self.freeHead = 0
  }

  private func valid(_ owner: KernelStackOwner) -> Bool {
    switch owner {
    case .thread(let thread): return thread != 0
    case .interrupt(let cpu), .exception(let cpu): return cpu >= 0 && cpu < cpuCount
    }
  }

  private static func avalanche(_ input: UInt64) -> UInt64 {
    var value = input
    value ^= value >> 30
    value = value &* 0xbf58_476d_1ce4_e5b9
    value ^= value >> 27
    value = value &* 0x94d0_49bb_1331_11eb
    value ^= value >> 31
    return value
  }

  private func ownerBucket(_ owner: KernelStackOwner) -> Int {
    let key: UInt64
    switch owner {
    case .thread(let thread):
      key = thread ^ 0x5468_7265_6164_4f77
    case .interrupt(let cpu):
      key = UInt64(UInt(cpu)) ^ 0x496e_7465_7272_7570
    case .exception(let cpu):
      key = UInt64(UInt(cpu)) ^ 0x4578_6365_7074_696f
    }
    return Int(Self.avalanche(key) % UInt64(slots.count))
  }

  private func ownerIndex(
    of owner: KernelStackOwner
  ) -> Int? {
    var probes = 0
    return ownerIndex(of: owner, probes: &probes)
  }

  private func ownerIndex(
    of owner: KernelStackOwner, probes: inout Int
  ) -> Int? {
    var cursor = slots[ownerBucket(owner)].ownerBucketHead
    var seen = 0
    while cursor >= 0, seen < slots.count {
      seen += 1
      probes += 1
      if slots[cursor].owner == owner { return cursor }
      cursor = slots[cursor].ownerNext
    }
    return nil
  }

  /// Diagnostic evidence for exact-owner lookup. Production paths do not use
  /// the count; conformance scale tests use it to reject table-wide scans.
  borrowing func ownerLookupProbeCount(_ owner: KernelStackOwner) -> Int {
    var probes = 0
    _ = ownerIndex(of: owner, probes: &probes)
    return probes
  }

  private mutating func linkOwner(_ slot: Int) {
    guard slots.indices.contains(slot), let owner = slots[slot].owner,
      slots[slot].state != .empty, !slots[slot].ownerLinked
    else { return }
    let bucket = ownerBucket(owner)
    let old = slots[bucket].ownerBucketHead
    slots[slot].ownerPrevious = -1
    slots[slot].ownerNext = old
    if old >= 0 { slots[old].ownerPrevious = slot }
    slots[bucket].ownerBucketHead = slot
    slots[slot].ownerLinked = true
  }

  private mutating func unlinkOwner(_ slot: Int) {
    guard slots.indices.contains(slot), slots[slot].ownerLinked,
      let owner = slots[slot].owner
    else { return }
    let bucket = ownerBucket(owner)
    let previous = slots[slot].ownerPrevious
    let next = slots[slot].ownerNext
    if previous >= 0 {
      slots[previous].ownerNext = next
    } else {
      slots[bucket].ownerBucketHead = next
    }
    if next >= 0 { slots[next].ownerPrevious = previous }
    slots[slot].ownerPrevious = -1
    slots[slot].ownerNext = -1
    slots[slot].ownerLinked = false
  }

  private mutating func claimEmptySlot() -> Int? {
    guard freeHead >= 0, slots.indices.contains(freeHead),
      slots[freeHead].state == .empty
    else { return nil }
    let slot = freeHead
    freeHead = slots[slot].freeNext
    slots[slot].freeNext = -1
    return slot
  }

  private func height(_ slot: Int) -> Int {
    slot < 0 ? 0 : Int(slots[slot].treeHeight)
  }

  private func updateHeight(_ slot: Int) {
    slots[slot].treeHeight = UInt8(
      1 + max(height(slots[slot].treeLeft), height(slots[slot].treeRight)))
  }

  private func rotateLeft(_ root: Int) -> Int {
    let right = slots[root].treeRight
    let transferred = slots[right].treeLeft
    slots[root].treeRight = transferred
    slots[right].treeLeft = root
    updateHeight(root)
    updateHeight(right)
    return right
  }

  private func rotateRight(_ root: Int) -> Int {
    let left = slots[root].treeLeft
    let transferred = slots[left].treeRight
    slots[root].treeLeft = transferred
    slots[left].treeRight = root
    updateHeight(root)
    updateHeight(left)
    return left
  }

  private func rebalanced(_ root: Int) -> Int {
    updateHeight(root)
    let balance = height(slots[root].treeLeft) - height(slots[root].treeRight)
    if balance > 1 {
      let left = slots[root].treeLeft
      if height(slots[left].treeLeft) < height(slots[left].treeRight) {
        slots[root].treeLeft = rotateLeft(left)
      }
      return rotateRight(root)
    }
    if balance < -1 {
      let right = slots[root].treeRight
      if height(slots[right].treeRight) < height(slots[right].treeLeft) {
        slots[root].treeRight = rotateRight(right)
      }
      return rotateLeft(root)
    }
    return root
  }

  /// Insert one occupied slot keyed by its unique non-overlapping base.
  private func insertNode(_ root: Int, slot: Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      path.push(node)
      node = slots[slot].extent!.base < slots[node].extent!.base ? slots[node].treeLeft : slots[node].treeRight
    }
    var subtree = slot
    while let parent = path.pop() {
      if slots[slot].extent!.base < slots[parent].extent!.base {
        slots[parent].treeLeft = subtree
      } else {
        slots[parent].treeRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  private func removeMinimum(
    _ root: Int, path: inout TreePath
  ) -> (minimum: Int, root: Int) {
    let floor = path.count
    var minimum = root
    while slots[minimum].treeLeft >= 0 {
      path.push(minimum)
      minimum = slots[minimum].treeLeft
    }
    var subtree = slots[minimum].treeRight
    while path.count > floor, let parent = path.pop() {
      slots[parent].treeLeft = subtree
      subtree = rebalanced(parent)
    }
    return (minimum, subtree)
  }

  /// Remove a node by base without moving owner or extent payloads between
  /// fixed slots. Two-child deletion splices the inorder successor's links.
  private func removeNode(_ root: Int, base: UInt64) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      let ordering = base == slots[node].extent!.base ? 0 : (base < slots[node].extent!.base ? -1 : 1)
      if ordering == 0 { break }
      path.push(node)
      node = ordering < 0 ? slots[node].treeLeft : slots[node].treeRight
    }
    guard node >= 0 else { return root }
    let left = slots[node].treeLeft
    let right = slots[node].treeRight
    var subtree: Int
    if left < 0 {
      subtree = right
    } else if right < 0 {
      subtree = left
    } else {
      let successor = removeMinimum(right, path: &path)
      slots[successor.minimum].treeLeft = left
      slots[successor.minimum].treeRight = successor.root
      subtree = rebalanced(successor.minimum)
    }
    while let parent = path.pop() {
      if (base == slots[parent].extent!.base ? 0 : (base < slots[parent].extent!.base ? -1 : 1)) < 0 {
        slots[parent].treeLeft = subtree
      } else {
        slots[parent].treeRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  private mutating func insertTree(_ slot: Int) {
    slots[slot].treeLeft = -1
    slots[slot].treeRight = -1
    slots[slot].treeHeight = 1
    treeRoot = insertNode(treeRoot, slot: slot)
  }

  private mutating func removeTree(_ slot: Int) {
    guard let extent = slots[slot].extent else { return }
    treeRoot = removeNode(treeRoot, base: extent.base)
    slots[slot].treeLeft = -1
    slots[slot].treeRight = -1
    slots[slot].treeHeight = 0
  }

  /// First occupied extent whose base is not below `base`.
  private func lowerBoundSlot(_ base: UInt64) -> Int? {
    var probes = 0
    return lowerBoundSlot(base, probes: &probes)
  }

  private func lowerBoundSlot(_ base: UInt64, probes: inout Int) -> Int? {
    var node = treeRoot
    var candidate = -1
    while node >= 0 {
      probes += 1
      let nodeBase = slots[node].extent!.base
      if nodeBase >= base {
        candidate = node
        node = slots[node].treeLeft
      } else {
        node = slots[node].treeRight
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// Greatest occupied extent whose base is strictly below `base`.
  private func strictPredecessorSlot(
    _ base: UInt64
  ) -> Int? {
    var probes = 0
    return strictPredecessorSlot(base, probes: &probes)
  }

  private func strictPredecessorSlot(
    _ base: UInt64, probes: inout Int
  ) -> Int? {
    var node = treeRoot
    var candidate = -1
    while node >= 0 {
      probes += 1
      let nodeBase = slots[node].extent!.base
      if nodeBase < base {
        candidate = node
        node = slots[node].treeRight
      } else {
        node = slots[node].treeLeft
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// Occupied extents never overlap, so only the ordered neighbors of the
  /// proposed base can overlap it: the predecessor may extend into it and the
  /// successor may start before it ends. Both searches are one AVL path.
  private func overlaps(
    base: UInt64, end: UInt64
  ) -> Bool {
    var probes = 0
    return overlaps(base: base, end: end, probes: &probes)
  }

  private func overlaps(
    base: UInt64, end: UInt64, probes: inout Int
  ) -> Bool {
    if let successor = lowerBoundSlot(base, probes: &probes),
      slots[successor].extent!.base < end
    { return true }
    if let predecessor = strictPredecessorSlot(base, probes: &probes),
      slots[predecessor].extent!.end > base
    { return true }
    return false
  }

  /// Install one stack extent. Every active or retiring extent remains
  /// overlap-reserved, so physical/virtual backing can never pass to a new
  /// thread, interrupt stack or exception stack while stale translations or
  /// destruction evidence are still in flight.
  public mutating func install(
    owner: KernelStackOwner, base: UInt64, shadowBytes: UInt64
  ) -> KernelStackExtent? {
    lastInstallOverlapProbes = 0
    guard valid(owner), ownerIndex(of: owner) == nil,
      let extent = KernelStackExtent(
        architecture: architecture, base: base, shadowBytes: shadowBytes)
    else { return nil }
    var probes = 0
    guard !overlaps(base: extent.base, end: extent.end, probes: &probes) else {
      lastInstallOverlapProbes = probes
      return nil
    }
    lastInstallOverlapProbes = probes
    guard let free = claimEmptySlot() else { return nil }
    slots[free].state = .active
    slots[free].owner = owner
    slots[free].extent = extent
    slots[free].shootdownTicket = 0
    insertTree(free)
    linkOwner(free)
    live += 1
    return extent
  }

  /// The table architecture is fixed by kernel composition. Every owner in
  /// one table uses it; direct `KernelStackExtent` tests exercise the other
  /// ISA geometries.
  public borrowing func extent(of owner: KernelStackOwner) -> KernelStackExtent? {
    guard let index = ownerIndex(of: owner) else { return nil }
    return slots[index].extent
  }

  /// Move an active owner into retiring and return the exact extent that must
  /// be unmapped. Retiring memory remains overlap-reserved and cannot be
  /// completed until cross-core translation evidence exists.
  public mutating func beginRetire(_ owner: KernelStackOwner) -> KernelStackExtent? {
    guard let index = ownerIndex(of: owner), slots[index].state == .active,
      let extent = slots[index].extent
    else { return nil }
    slots[index].state = .retiring
    return extent
  }

  /// Bind the shootdown generation started for this retirement. A retry may
  /// replace the ticket only with a later odd generation: shootdowns are
  /// serialized, so completion of a later generation necessarily means every
  /// earlier invalidation finished. Without this binding an old completion
  /// token from an unrelated generation is not backing-reuse evidence.
  @discardableResult
  public mutating func attachRetireShootdown(_ owner: KernelStackOwner, ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, let index = ownerIndex(of: owner),
      slots[index].state == .retiring, ticket > slots[index].shootdownTicket
    else { return false }
    slots[index].shootdownTicket = ticket
    return true
  }

  /// Release the table slot only after the unmap's bound shootdown has
  /// completed. `.pending`, `.idle`, `.invalid`, `.busy` and `.failed`
  /// evidence leaves the slot retiring; the backing is still reserved and
  /// owner reuse is not possible. A later complete ticket is valid because
  /// the serialized coordinator cannot start it before finishing this one.
  @discardableResult
  public mutating func completeRetire(
    _ owner: KernelStackOwner, evidence: TranslationShootdownCompletion
  ) -> Bool {
    guard let index = ownerIndex(of: owner), slots[index].state == .retiring,
      slots[index].shootdownTicket != 0,
      case .complete(let ticket) = evidence,
      ticket >= slots[index].shootdownTicket
    else { return false }
    unlinkOwner(index)
    removeTree(index)
    slots[index].state = .empty
    slots[index].owner = nil
    slots[index].extent = nil
    slots[index].shootdownTicket = 0
    slots[index].freeNext = freeHead
    freeHead = index
    live -= 1
    return true
  }

  public borrowing func liveCount() -> Int {
    live
  }

  /// What a faulting kernel address means to the stack table (§8.3). Kernel
  /// memory is wired, so every kernel-address fault is fatal; this names the
  /// reason and the owner so the trap handler, already on the per-CPU
  /// exception stack, can report a stack overflow as one instead of as a wild
  /// access. Extents never overlap, so the only extent that can contain the
  /// address is the one with the greatest base not above it: one AVL path.
  public borrowing func diagnoseFault(
    at address: UInt64
  ) -> KernelStackFault? {
    var probes = 0
    return diagnoseFault(at: address, probes: &probes)
  }

  public borrowing func diagnoseFault(
    at address: UInt64, probes: inout Int
  ) -> KernelStackFault? {
    var node = treeRoot
    var candidate = -1
    while node >= 0 {
      probes += 1
      if slots[node].extent!.base <= address {
        candidate = node
        node = slots[node].treeRight
      } else {
        node = slots[node].treeLeft
      }
    }
    guard candidate >= 0, let extent = slots[candidate].extent,
      let owner = slots[candidate].owner, address < extent.end
    else { return nil }
    let kind: KernelStackFaultKind
    if slots[candidate].state == .retiring {
      kind = .retiredStack
    } else if address < extent.dataBase {
      kind = .overflow
    } else if address < extent.shadowBase {
      kind = .dataStack
    } else {
      kind = .shadowStack
    }
    return KernelStackFault(owner: owner, kind: kind, extent: extent)
  }
}

public enum KernelStackFaultKind: UInt8, Equatable, Sendable {
  /// The guard page below the data stack: the stack overflowed.
  case overflow = 0
  /// The shadow stack, which ordinary loads and stores may not touch and
  /// which faults on a shadow-stack instruction only when control flow is
  /// corrupt.
  case shadowStack = 1
  /// A stack whose owner is gone and whose translations are being removed.
  case retiredStack = 2
  /// The data stack of a live owner, which is mapped: the translation is
  /// missing or wrong, which is a kernel page-table fault, not an overflow.
  case dataStack = 3
}

public struct KernelStackFault: Equatable, Sendable {
  public let owner: KernelStackOwner
  public let kind: KernelStackFaultKind
  public let extent: KernelStackExtent
}
