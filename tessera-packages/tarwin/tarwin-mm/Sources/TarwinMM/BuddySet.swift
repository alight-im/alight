import KCore

public enum ArenaUse: UInt8, Equatable, Sendable {
  case ordinary = 0
  case contiguousReserve = 1
}

/// The boot contiguous reserve's share of the machine's whole buddy leaves.
/// Every machine with at least two leaves reserves one so even a small map
/// can satisfy a contiguous allocation; one leaf in sixteen otherwise keeps
/// the reserve proportional without consuming memory needed by ordinary
/// per-CPU allocation. A machine with only one leaf cannot give up its only
/// ordinary supply, so its reserve is empty and contiguous allocation simply
/// fails as resource exhaustion.
public func bootContiguousReserveLeafCount(arenaCount: Int) -> Int {
  guard arenaCount > 1 else { return 0 }
  return max(1, arenaCount / 16)
}

/// Validate the boot arena table as an ordered, disjoint physical-memory
/// sequence. `carvePhysicalMemoryArenas` produces that sequence from the
/// validated memory map; the boot assignment below refuses input in any
/// other order rather than guessing at ownership overlap.
private func validBootArenaSequence(_ arenas: borrowing RecordTable<PageArena>) -> Bool {
  var previousEnd: UInt64 = 0
  for index in arenas.indices {
    let arena = arenas[index]
    let pageSize = arena.pageSize
    guard pageSize == 4096 || pageSize == 16384, arena.usable != 0 else { return false }
    let span = pageSize * 64
    guard alignedTo(arena.base, alignment: span), validExtent(arena.base, length: span)
    else { return false }
    let end = arena.base + span
    if index != 0 {
      guard arena.base >= previousEnd else { return false }
    }
    previousEnd = end
  }
  return true
}

public struct ArenaAssignment {
  fileprivate var cpu = 0
  fileprivate var use = ArenaUse.ordinary
  fileprivate var assigned = false
  /// Head of the fixed exact-address hash bucket represented by this
  /// assignment slot. The chain nodes themselves live in PageArena metadata;
  /// keeping bucket heads in caller-owned records avoids implicit allocation.
  fileprivate var lookupBucketHead = -1
  public init() {}
}

/// A fixed set of 64-page buddy leaves with per-CPU ownership. Ordinary
/// allocation tries the caller's CPU list before remote leaves; contiguous DMA
/// order allocations come only from boot-reserved leaves and never consume the
/// general per-CPU supply. An order above one leaf is one aligned run of
/// adjacent whole reserve leaves, never a collection of disconnected blocks.
/// Interrupt/CPU exclusion is supplied by the caller.
///
/// Availability is indexed intrusively: each leaf is on at most one per-order
/// list (its immutable CPU/use class), and that list's head either satisfies
/// the order or is removed before allocation. Lookup of a free therefore does
/// not scan unrelated leaves. CPU fallback is indexed too: one bit per
/// (use, order, CPU) records a nonempty list, under a one-word summary of
/// the nonzero bitmap words, so finding a remote CPU that can serve an order
/// costs two bit scans at the §32 limit of 4,096 CPUs rather than a walk of
/// every CPU's list head.
public struct PerCPUBuddySet: ~Copyable {
  private let arenas: RecordTable<PageArena>
  private let assignments: RecordTable<ArenaAssignment>
  public let cpuCount: Int
  /// Heads indexed as ((use * cpuCount + cpu) * 7 + order), in fixed
  /// caller-owned storage so the index supports the §32 CPU limit without
  /// heap allocation.
  private let heads: RecordTable<Int>
  /// One bit per CPU for each (use, order) class, set exactly while that
  /// CPU's list head is nonempty. Class `c = use * 7 + order` owns the words
  /// `c * availabilityWords ..< (c + 1) * availabilityWords`.
  private let cpuAvailability: RecordTable<UInt64>
  private let availabilityWords: Int
  /// Bit `w` of entry `c` is set exactly while word `w` of class `c` is
  /// nonzero. 4,096 CPUs are 64 words, so one summary word per class.
  private var availabilitySummary = InlineArray<14, UInt64>(repeating: 0)
  /// Per-leaf memory-error accounting installed by the composition. Kept out
  /// of `PageArena` so allocation's hot copies stay small; one record still
  /// exists for every leaf, so error reports neither allocate nor scan memory.
  private var memoryErrorStates: RecordTable<MemoryErrorLeafState>?
  /// Exact-address hash-chain nodes inspected by the latest memory-error
  /// report lookup. This is the same scale evidence as `lastFreeLookupProbes`,
  /// kept separate so a health report cannot erase evidence of a free.
  public private(set) var lastMemoryErrorLookupProbes = 0
  /// Diagnostic counts used by conformance evidence. A successful indexed
  /// allocation inspects one leaf; exact-address free inspection counts only
  /// hash-chain collisions for the queried exact 256 KiB slot bucket.
  public private(set) var lastAllocationArenaProbes = 0
  public private(set) var lastFreeLookupProbes = 0
  /// CPUs whose lists the last allocation consulted, the caller's included.
  public private(set) var lastAllocationCPUProbes = 0
  /// The machine's validated memory-node topology and, beside it, one CPU
  /// membership bitmask per node in caller-owned storage, installed by the
  /// boot composition. While present, allocation fallback walks the nodes
  /// by distance from the allocating CPU's own rather than spreading
  /// cyclically over the machine: memory of a near node serves before
  /// memory of a far one (Tarwin section 5.2).
  private var nodeTopology: MemoryNodeTopology?
  private var nodeMembership: RecordTable<UInt64>?

  /// Words of `cpuAvailability` storage a set of `cpuCount` CPUs needs.
  public static func availabilityWordCount(cpuCount: Int) -> Int? {
    guard (1...4096).contains(cpuCount) else { return nil }
    return 14 * ((cpuCount + 63) / 64)
  }

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    arenas: UnsafeMutableBufferPointer<PageArena>,
    assignments: UnsafeMutableBufferPointer<ArenaAssignment>,
    listHeads: UnsafeMutableBufferPointer<Int>,
    cpuAvailability: UnsafeMutableBufferPointer<UInt64>, cpuCount: Int
  ) {
    guard !arenas.isEmpty, arenas.count == assignments.count,
      let availabilityCount = Self.availabilityWordCount(cpuCount: cpuCount),
      listHeads.count == cpuCount * 14, cpuAvailability.count == availabilityCount
    else { return nil }
    for i in cpuAvailability.indices { unsafe cpuAvailability[i] = 0 }
    self.cpuAvailability = unsafe RecordTable(cpuAvailability)
    self.availabilityWords = availabilityCount / 14
    for i in assignments.indices { unsafe assignments[i] = ArenaAssignment() }
    for i in arenas.indices {
      unsafe arenas[i].freePrevious = InlineArray<7, Int>(repeating: -1)
      unsafe arenas[i].freeNext = InlineArray<7, Int>(repeating: -1)
      unsafe arenas[i].availabilityMask = 0
      unsafe arenas[i].lookupNext = InlineArray<4, Int>(repeating: -1)
      unsafe arenas[i].contiguousOrder = 0
    }
    for i in listHeads.indices { unsafe listHeads[i] = -1 }
    self.arenas = unsafe RecordTable(arenas)
    self.assignments = unsafe RecordTable(assignments)
    self.heads = unsafe RecordTable(listHeads)
    self.cpuCount = cpuCount
  }

  private static func avalanche(_ input: UInt64) -> UInt64 {
    var x = input
    x ^= x >> 30
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 27
    x &*= 0x94d0_49bb_1331_11eb
    x ^= x >> 31
    return x
  }

  /// Every leaf is aligned to its 64-page span, and both architectural
  /// spans are multiples of 256 KiB. Hashing that exact slot index lets an
  /// interior address select the same chain as its owning leaf. A 1 MiB leaf
  /// is linked into its four constituent slots, so lookup never guesses
  /// whether the set uses 4 KiB or 16 KiB pages.
  private func lookupBucket(slotIndex: UInt64) -> Int {
    Int(Self.avalanche(slotIndex) % UInt64(assignments.count))
  }

  private func headIndex(use: ArenaUse, cpu: Int, order: UInt8) -> Int {
    let useIndex = use == .ordinary ? 0 : 1
    return ((useIndex * cpuCount + cpu) * 7) + Int(order)
  }

  private static func classIndex(use: ArenaUse, order: UInt8) -> Int {
    (use == .ordinary ? 0 : 7) + Int(order)
  }

  /// Every write of a list head goes through here so the CPU bitmap and its
  /// summary cannot disagree with the heads they index.
  private mutating func setHead(use: ArenaUse, cpu: Int, order: UInt8, to arena: Int) {
    heads[headIndex(use: use, cpu: cpu, order: order)] = arena
    let classAt = Self.classIndex(use: use, order: order)
    let word = cpu >> 6
    let at = classAt * availabilityWords + word
    let bit = UInt64(1) << UInt64(cpu & 63)
    if arena >= 0 {
      cpuAvailability[at] |= bit
      availabilitySummary[classAt] |= UInt64(1) << UInt64(word)
    } else {
      cpuAvailability[at] &= ~bit
      if cpuAvailability[at] == 0 {
        availabilitySummary[classAt] &= ~(UInt64(1) << UInt64(word))
      }
    }
  }

  /// The first CPU after `cpu`, cyclically, whose list for this class is
  /// nonempty; nil when no CPU, or only `cpu` itself, has one. Starting
  /// after the caller spreads fallback instead of draining CPU 0 first.
  private func nextAvailableCPU(after cpu: Int, use: ArenaUse, order: UInt8) -> Int? {
    let classAt = Self.classIndex(use: use, order: order)
    let first = classAt * availabilityWords
    let word = cpu >> 6
    let bit = cpu & 63
    // Later bits of the caller's own word.
    if bit < 63 {
      let later = cpuAvailability[first + word] & (~UInt64(0) << UInt64(bit + 1))
      if later != 0 { return (word << 6) + later.trailingZeroBitCount }
    }
    // Later words, then wrap to the earlier ones.
    let summary = availabilitySummary[classAt]
    if word < 63 {
      let laterWords = summary & (~UInt64(0) << UInt64(word + 1))
      if laterWords != 0 {
        let w = laterWords.trailingZeroBitCount
        return (w << 6) + cpuAvailability[first + w].trailingZeroBitCount
      }
    }
    let earlierWords = summary & ((UInt64(1) << UInt64(word)) &- 1)
    if earlierWords != 0 {
      let w = earlierWords.trailingZeroBitCount
      return (w << 6) + cpuAvailability[first + w].trailingZeroBitCount
    }
    // Earlier bits of the caller's own word.
    let earlier = cpuAvailability[first + word] & ((UInt64(1) << UInt64(bit)) &- 1)
    return earlier != 0 ? (word << 6) + earlier.trailingZeroBitCount : nil
  }

  /// Install the machine's memory-node topology for distance-ordered
  /// fallback. `membership` is caller-owned storage of exactly one bitmap
  /// row per node, `availabilityWords` long each, which this fills with one
  /// bit per CPU in the CPU's node. The same storage contract as the
  /// initializer's applies: initialized memory kept allocated and reached
  /// through nothing else while the set is used. False — installing
  /// nothing — when the topology describes another CPU population or the
  /// storage is not exactly the rows the nodes need. Installation is
  /// independent of leaf assignment and may happen in either order around
  /// `assignBoot(nodes:)`, as long as both precede the first allocation.
  // Invariant: `membership` is the caller's own initialized storage of its
  // count, handed over for the set's whole life; the table kept here holds
  // exactly that base and count, and every position written is inside it.
  @discardableResult
  public mutating func installNodeTopology(
    _ topology: MemoryNodeTopology, membership: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard topology.cpuCount == cpuCount,
      membership.count == topology.nodeCount * availabilityWords
    else { return false }
    for i in membership.indices { unsafe membership[i] = 0 }
    for cpu in 0..<cpuCount {
      guard let node = topology.node(ofCPU: cpu) else { return false }
      let at = node * availabilityWords + (cpu >> 6)
      unsafe membership[at] |= UInt64(1) << UInt64(cpu & 63)
    }
    nodeTopology = topology
    nodeMembership = unsafe RecordTable(membership)
    return true
  }

  /// The first CPU of `node` after `cpu`, cyclically over the population,
  /// whose availability bit for this class is set — the same indexed scan
  /// as `nextAvailableCPU`, with every word masked to the node's membership
  /// so memory placement reaches exactly the CPUs of one node. Nil when no
  /// CPU of the node can presently serve the order.
  private func nextAvailableCPUInNode(
    node: Int, after cpu: Int, use: ArenaUse, order: UInt8,
    membership: borrowing RecordTable<UInt64>
  ) -> Int? {
    let classAt = Self.classIndex(use: use, order: order)
    let first = classAt * availabilityWords
    let memberBase = node * availabilityWords
    func masked(_ word: Int) -> UInt64 {
      cpuAvailability[first + word] & membership[memberBase + word]
    }
    let word = cpu >> 6
    let bit = cpu & 63
    // Later bits of the caller's own word.
    if bit < 63 {
      let later = masked(word) & (~UInt64(0) << UInt64(bit + 1))
      if later != 0 { return (word << 6) + later.trailingZeroBitCount }
    }
    // Later words, then wrap to the earlier ones.
    if word + 1 < availabilityWords {
      var scan = word + 1
      while scan < availabilityWords {
        let value = masked(scan)
        if value != 0 { return (scan << 6) + value.trailingZeroBitCount }
        scan += 1
      }
    }
    var wrap = 0
    while wrap < word {
      let value = masked(wrap)
      if value != 0 { return (wrap << 6) + value.trailingZeroBitCount }
      wrap += 1
    }
    // Earlier bits of the caller's own word.
    let earlier = masked(word) & ((UInt64(1) << UInt64(bit)) &- 1)
    return earlier != 0 ? (word << 6) + earlier.trailingZeroBitCount : nil
  }

  private func linked(_ arena: Int, order: UInt8) -> Bool {
    (arenas[arena].availabilityMask & (UInt8(1) << order)) != 0
  }

  private mutating func linkArena(_ arena: Int, order: UInt8) {
    guard !linked(arena, order: order), assignments[arena].assigned else { return }
    let headAt = headIndex(use: assignments[arena].use, cpu: assignments[arena].cpu, order: order)
    let oldHead = heads[headAt]
    arenas[arena].freePrevious[Int(order)] = -1
    arenas[arena].freeNext[Int(order)] = oldHead
    if oldHead >= 0 {
      guard arenas.indices.contains(oldHead) else { return }
      arenas[oldHead].freePrevious[Int(order)] = arena
    }
    setHead(use: assignments[arena].use, cpu: assignments[arena].cpu, order: order, to: arena)
    arenas[arena].availabilityMask |= UInt8(1) << order
  }

  private mutating func unlinkArena(_ arena: Int, order: UInt8) {
    guard linked(arena, order: order), assignments[arena].assigned else { return }
    let orderIndex = Int(order)
    let previous = arenas[arena].freePrevious[orderIndex]
    let next = arenas[arena].freeNext[orderIndex]
    if previous >= 0 {
      guard arenas.indices.contains(previous) else { return }
      arenas[previous].freeNext[orderIndex] = next
    } else {
      setHead(use: assignments[arena].use, cpu: assignments[arena].cpu, order: order, to: next)
    }
    if next >= 0 {
      guard arenas.indices.contains(next) else { return }
      arenas[next].freePrevious[orderIndex] = previous
    }
    arenas[arena].freePrevious[orderIndex] = -1
    arenas[arena].freeNext[orderIndex] = -1
    arenas[arena].availabilityMask &= ~(UInt8(1) << order)
  }

  /// Bring the intrusive availability lists back into exact agreement with
  /// one leaf after an allocation or release. Seven fixed orders times the
  /// leaf's 64-bit bitmap is constant work; no unrelated leaf is visited.
  private mutating func refreshArena(_ arena: Int) {
    for order in UInt8(0)...UInt8(6) {
      let available = arenaCanTake(arenas[arena], order: order)
      if available && !linked(arena, order: order) {
        linkArena(arena, order: order)
      } else if !available && linked(arena, order: order) {
        unlinkArena(arena, order: order)
      }
    }
  }

  /// Boot-time composition of the whole validated arena table. Ordinary
  /// leaves keep their per-CPU round-robin ownership; the highest-address
  /// suffix of exactly `bootContiguousReserveLeafCount` leaves becomes the
  /// contiguous reserve (MM-237). The input must be the ordered, disjoint
  /// sequence produced from the boot memory map, with no leaf already
  /// assigned. Those rules are all proved before the first assignment, so a
  /// refusal publishes no partial allocator ownership. True means every leaf
  /// was assigned; false means none was.
  @discardableResult
  public mutating func assignBoot() -> Bool {
    guard validBootArenaSequence(arenas) else { return false }
    for index in assignments.indices {
      guard !assignments[index].assigned else { return false }
    }
    let reserveCount = bootContiguousReserveLeafCount(arenaCount: arenas.count)
    let firstReserve = arenas.count - reserveCount
    for arena in arenas.indices {
      let use: ArenaUse = arena >= firstReserve ? .contiguousReserve : .ordinary
      guard assign(arena, cpu: arena % cpuCount, use: use) else { return false }
    }
    return true
  }

  /// `assignBoot` under a validated memory-node topology. The reserve split
  /// is unchanged; what changes is which CPU owns a leaf. A leaf wholly
  /// inside one node's memory goes to the CPUs of that node round-robin, so
  /// the first-touch allocation a processor makes is memory near it (Tarwin
  /// section 5.2: the kernel places memory by the firmware node statement).
  /// Leaf ownership round-robins within the node rather than always landing
  /// on its first CPU, because the boot memory of one node is still shared
  /// by every processor of the node. A leaf no node owns entirely — memory
  /// outside every range, or memory straddling two nodes — and a leaf of a
  /// node with no CPUs keep the machine-wide round-robin of `assignBoot`:
  /// no CPU is near them, so spreading them is the exact same placement the
  /// machine without nodes receives. The topology must cover exactly this
  /// set's CPU population; a mismatch refuses the whole assignment before
  /// any leaf is taken, as every other refusal here does.
  @discardableResult
  public mutating func assignBoot(nodes: borrowing MemoryNodeTopology) -> Bool {
    guard nodes.cpuCount == cpuCount else { return false }
    guard validBootArenaSequence(arenas) else { return false }
    for index in assignments.indices {
      guard !assignments[index].assigned else { return false }
    }
    let reserveCount = bootContiguousReserveLeafCount(arenaCount: arenas.count)
    let firstReserve = arenas.count - reserveCount
    // Round-robin cursors within each node's own CPU list, in fixed inline
    // storage because nodes are bounded by section 32.
    var nodeCursors = InlineArray<64, UInt16>(repeating: 0)
    for arena in arenas.indices {
      let use: ArenaUse = arena >= firstReserve ? .contiguousReserve : .ordinary
      var cpu = arena % cpuCount
      let leaf = arenas[arena]
      let span = leaf.pageSize * 64
      if let node = nodes.node(forMemoryBase: leaf.base, length: span) {
        let population = nodes.cpuCount(ofNode: node)
        if population != 0 {
          let position = Int(nodeCursors[node]) % population
          cpu = nodes.cpu(ofNode: node, position: position)
          nodeCursors[node] &+= 1
        }
      }
      guard assign(arena, cpu: cpu, use: use) else { return false }
    }
    return true
  }

  /// Boot-time composition of one leaf. CPU ownership and reserve use are
  /// immutable because pages already issued under one class must never be
  /// reclassified into another allocator policy.
  public mutating func assign(_ arena: Int, cpu: Int, use: ArenaUse) -> Bool {
    guard arenas.indices.contains(arena), cpu >= 0, cpu < cpuCount,
      !assignments[arena].assigned
    else { return false }
    assignments[arena].cpu = cpu
    assignments[arena].use = use
    assignments[arena].assigned = true

    let firstSlot = arenas[arena].base >> 18
    let slotCount = arenas[arena].pageSize == 16384 ? 4 : 1
    for slotOffset in 0..<slotCount {
      let bucket = lookupBucket(slotIndex: firstSlot + UInt64(slotOffset))
      let node = arena * 4 + slotOffset
      arenas[arena].lookupNext[slotOffset] = assignments[bucket].lookupBucketHead
      assignments[bucket].lookupBucketHead = node
    }

    for order in UInt8(0)...UInt8(6) {
      if arenaCanTake(arenas[arena], order: order) { linkArena(arena, order: order) }
    }
    return true
  }

  private mutating func allocateFromClass(cpu: Int, use: ArenaUse, order: UInt8) -> Allocation {
    let headAt = headIndex(use: use, cpu: cpu, order: order)
    lastAllocationCPUProbes += 1
    while heads[headAt] >= 0 {
      let arena = heads[headAt]
      guard arenas.indices.contains(arena) else {
        setHead(use: use, cpu: cpu, order: order, to: -1)
        return Allocation(ok: false, address: 0)
      }
      lastAllocationArenaProbes += 1
      let result = takePages(&arenas[arena], order: order)
      if result.ok {
        refreshArena(arena)
        return result
      }
      // A stale head is outside the allocator's serialized invariant, but
      // fail safe by resynchronizing it rather than looping forever if the
      // caller violated that ownership boundary.
      refreshArena(arena)
      if heads[headAt] == arena { break }
    }
    return Allocation(ok: false, address: 0)
  }

  /// The caller's CPU first, then the CPUs the availability index names.
  /// A named CPU either serves the order or loses its bit (its head was
  /// stale), so the loop ends after at most one visit per indexed CPU and
  /// normally after one.
  private mutating func allocate(cpu: Int, use: ArenaUse, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount, order <= 6 else { return Allocation(ok: false, address: 0) }
    lastAllocationArenaProbes = 0
    lastAllocationCPUProbes = 0
    let local = allocateFromClass(cpu: cpu, use: use, order: order)
    if local.ok { return local }
    if let topology = nodeTopology, let membership = nodeMembership,
      let ownNode = topology.node(ofCPU: cpu)
    {
      // Nodes by distance from the allocating CPU's own, nearest first:
      // the node itself again for its other CPUs, then every reachable
      // node before any unreachable one. Inside one node the scan is the
      // same indexed availability bitmap masked to the node's membership,
      // so the cost stays a function of the section 32 bounds, not of
      // memory. A CPU that cannot serve the order loses its bit exactly as
      // in the machine-wide scan, which is what terminates each node's
      // walk.
      for rank in 0..<topology.nodeCount {
        let candidate = topology.rankedNode(ownNode, position: rank)
        while let remote = nextAvailableCPUInNode(
          node: candidate, after: cpu, use: use, order: order, membership: membership)
        {
          let result = allocateFromClass(cpu: remote, use: use, order: order)
          if result.ok { return result }
          if heads[headIndex(use: use, cpu: remote, order: order)] >= 0 {
            setHead(use: use, cpu: remote, order: order, to: -1)
          }
        }
      }
      return Allocation(ok: false, address: 0)
    }
    while let remote = nextAvailableCPU(after: cpu, use: use, order: order) {
      let result = allocateFromClass(cpu: remote, use: use, order: order)
      if result.ok { return result }
      // A head that could not serve its order must have been unlinked; if
      // the serialized invariant was violated, drop the bit rather than spin.
      if heads[headIndex(use: use, cpu: remote, order: order)] >= 0 {
        setHead(use: use, cpu: remote, order: order, to: -1)
      }
    }
    return Allocation(ok: false, address: 0)
  }

  public mutating func allocate(cpu: Int, order: UInt8) -> Allocation {
    allocate(cpu: cpu, use: .ordinary, order: order)
  }

  public mutating func allocateContiguous(cpu: Int, order: UInt8) -> Allocation {
    if order <= 6 { return allocate(cpu: cpu, use: .contiguousReserve, order: order) }
    return allocateContiguousAcrossLeaves(cpu: cpu, order: order)
  }

  /// Number of adjacent whole leaves a contiguous allocation above the leaf
  /// order needs, or nil when no representable extent of that order can exist
  /// in this fixed arena table. Rejecting an order whose byte extent cannot
  /// fit in the 64-bit physical-address model is not an arbitrary size cap:
  /// such an allocation could never be described by the interface itself.
  private func contiguousLeafCount(order: UInt8) -> Int? {
    guard order > 6 else { return nil }
    let leafShift = Int(order) - 6
    guard leafShift < 63 else { return nil }
    let count = UInt64(1) << UInt64(leafShift)
    guard count <= UInt64(arenas.count) else { return nil }
    return Int(count)
  }

  private func wholeLeafFree(_ arena: Int, cpuUse: ArenaUse) -> Bool {
    arenas.indices.contains(arena) && assignments[arena].assigned
      && assignments[arena].use == cpuUse && arenas[arena].usable == .max
      && arenas[arena].occupied == 0 && arenas[arena].retired == 0
  }

  /// Prove that the aligned run beginning at `startArena` is present as
  /// adjacent, wholly free reserve leaves. Every hop after the first is an
  /// exact-address hash lookup, never a scan of unrelated memory.
  private mutating func contiguousRunReady(
    startArena: Int, leafCount: Int, leafBytes: UInt64
  ) -> Bool {
    guard wholeLeafFree(startArena, cpuUse: .contiguousReserve) else { return false }
    let (totalBytes, overflow) = UInt64(leafCount).multipliedReportingOverflow(by: leafBytes)
    let base = arenas[startArena].base
    guard !overflow, totalBytes != 0, alignedTo(base, alignment: totalBytes),
      validExtent(base, length: totalBytes)
    else { return false }
    let pageSize = arenas[startArena].pageSize
    for leaf in 1..<leafCount {
      let expected = base + UInt64(leaf) * leafBytes
      guard let arena = lookupArenaCounting(address: expected), wholeLeafFree(arena, cpuUse: .contiguousReserve),
        arenas[arena].base == expected, arenas[arena].pageSize == pageSize
      else { return false }
    }
    return true
  }

  /// Allocate one aligned run of whole reserve leaves. Candidate leaves come
  /// only from the reserve's order-6 availability lists: ordinary memory and
  /// fragmented reserve leaves are never inspected. The scan therefore visits
  /// only reserve leaves that are themselves whole free allocation candidates.
  private mutating func allocateContiguousAcrossLeaves(cpu: Int, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount, let leafCount = contiguousLeafCount(order: order)
    else { return Allocation(ok: false, address: 0) }
    lastAllocationArenaProbes = 0
    lastAllocationCPUProbes = 0

    func scanList(cpu listCPU: Int) -> Allocation {
      lastAllocationCPUProbes += 1
      var cursor = heads[headIndex(use: .contiguousReserve, cpu: listCPU, order: 6)]
      var visited = 0
      while cursor >= 0, visited < arenas.count {
        guard arenas.indices.contains(cursor) else {
          return Allocation(ok: false, address: 0)
        }
        visited += 1
        lastAllocationArenaProbes += 1
        let leafBytes = arenas[cursor].pageSize * 64
        if contiguousRunReady(startArena: cursor, leafCount: leafCount, leafBytes: leafBytes) {
          let base = arenas[cursor].base
          var taken = 0
          var complete = true
          for leaf in 0..<leafCount {
            let address = base + UInt64(leaf) * leafBytes
            guard let arena = lookupArenaCounting(address: address) else {
              complete = false
              break
            }
            let result = takePages(&arenas[arena], order: 6)
            guard result.ok, result.address == address else {
              complete = false
              break
            }
            arenas[arena].contiguousOrder = order
            refreshArena(arena)
            taken += 1
          }
          if complete {
            return Allocation(ok: true, address: base)
          }
          // Validation and allocation are serialized, so this rollback is
          // only the fail-safe path for a caller that violated that ownership
          // boundary. Never leave a half-published multi-leaf allocation.
          for leaf in 0..<taken {
            let address = base + UInt64(leaf) * leafBytes
            if let arena = lookupArenaCounting(address: address),
              givePages(&arenas[arena], address: address, order: 6)
            {
              arenas[arena].contiguousOrder = 0
              refreshArena(arena)
            }
          }
          return Allocation(ok: false, address: 0)
        }
        cursor = arenas[cursor].freeNext[6]
      }
      return Allocation(ok: false, address: 0)
    }

    let local = scanList(cpu: cpu)
    if local.ok { return local }
    var firstRemote = -1
    var cursorCPU = cpu
    while let remote = nextAvailableCPU(after: cursorCPU, use: .contiguousReserve, order: 6) {
      if remote == cpu || remote == firstRemote { break }
      if firstRemote < 0 { firstRemote = remote }
      let result = scanList(cpu: remote)
      if result.ok { return result }
      cursorCPU = remote
    }
    return Allocation(ok: false, address: 0)
  }

  /// Validate every leaf of a multi-leaf contiguous allocation before any of
  /// it is released, making the free atomic at the allocator's serialized
  /// boundary. A whole allocated leaf has exactly the order-6 start/end bits
  /// and every page occupied.
  private mutating func contiguousRunAllocated(
    base: UInt64, leafCount: Int, leafBytes: UInt64, pageSize: UInt64, order: UInt8
  ) -> Bool {
    for leaf in 0..<leafCount {
      let expected = base + UInt64(leaf) * leafBytes
      guard let arena = lookupArenaCounting(address: expected),
        arenas[arena].base == expected, arenas[arena].pageSize == pageSize,
        assignments[arena].assigned, assignments[arena].use == .contiguousReserve,
        arenas[arena].usable == .max, arenas[arena].occupied == .max,
        arenas[arena].starts == 1, arenas[arena].ends == UInt64(1) << 63,
        arenas[arena].contiguousOrder == order
      else { return false }
    }
    return true
  }

  private mutating func freeContiguousAcrossLeaves(address: UInt64, order: UInt8) -> Bool {
    guard let leafCount = contiguousLeafCount(order: order),
      let first = lookupArenaCounting(address: address),
      arenas[first].base == address
    else { return false }
    let leafBytes = arenas[first].pageSize * 64
    let (totalBytes, overflow) = UInt64(leafCount).multipliedReportingOverflow(by: leafBytes)
    guard !overflow, alignedTo(address, alignment: totalBytes), validExtent(address, length: totalBytes),
      contiguousRunAllocated(
        base: address, leafCount: leafCount, leafBytes: leafBytes,
        pageSize: arenas[first].pageSize, order: order)
    else { return false }
    for leaf in 0..<leafCount {
      let leafAddress = address + UInt64(leaf) * leafBytes
      guard let arena = lookupArenaCounting(address: leafAddress),
        givePages(&arenas[arena], address: leafAddress, order: 6)
      else { return false }
      arenas[arena].contiguousOrder = 0
      refreshArena(arena)
    }
    return true
  }

  public mutating func free(address: UInt64, order: UInt8) -> Bool {
    lastFreeLookupProbes = 0
    if order > 6 { return freeContiguousAcrossLeaves(address: address, order: order) }
    guard let arena = lookupArenaCounting(address: address), arenas[arena].contiguousOrder == 0
    else { return false }
    guard givePages(&arenas[arena], address: address, order: order) else { return false }
    refreshArena(arena)
    return true
  }

  private mutating func lookupArenaCounting(address: UInt64) -> Int? {
    let slotIndex = address >> 18
    var cursor = assignments[lookupBucket(slotIndex: slotIndex)].lookupBucketHead
    var probes = 0
    let probeLimit = assignments.count * 4
    while cursor >= 0 && probes < probeLimit {
      let slotOffset = cursor & 3
      let arenaIndex = cursor >> 2
      guard arenas.indices.contains(arenaIndex) else {
        lastFreeLookupProbes = probes
        return nil
      }
      probes += 1
      let arena = arenas[arenaIndex]
      let arenaSpan = arena.pageSize * 64
      if address >= arena.base && address < arena.base + arenaSpan {
        lastFreeLookupProbes = probes
        return arenaIndex
      }
      let slotsInArena = arena.pageSize == 16384 ? 4 : 1
      guard slotOffset < slotsInArena else {
        // An impossible replica link means the caller mutated the fixed
        // metadata outside the allocator's serialized ownership boundary.
        lastFreeLookupProbes = probes
        return nil
      }
      // Hash collisions are ordinary: the encoded replica identifies the
      // insertion whose chain is being followed, regardless of which slot
      // the caller is looking up.
      cursor = arena.lookupNext[slotOffset]
    }
    lastFreeLookupProbes = probes
    return nil
  }

  /// Install one memory-error record per arena. The buffer is caller-pinned
  /// for the life of the kernel and initialized here so no stale bytes can
  /// become error evidence. False when the table does not exactly cover the
  /// arenas or monitoring was already installed; repeated installation is
  /// refused because reconstructing health state would erase the retirement
  /// history that makes an old frame permanently unavailable.
  @discardableResult
  public mutating func installMemoryErrorStates(
    _ states: UnsafeMutableBufferPointer<MemoryErrorLeafState>
  ) -> Bool {
    guard states.count == arenas.count, memoryErrorStates == nil else { return false }
    for index in states.indices { unsafe states[index] = MemoryErrorLeafState() }  // Invariant: the count check above makes the write inside the caller-owned table storage.
    memoryErrorStates = unsafe RecordTable(states)  // Invariant: the buffer is the caller's, kept allocated and exclusively owned for the table's life; nothing written outside its count.
    return true
  }

  /// Page index of `physical` inside `arena`, or nil when the address names
  /// an unusable hole of the leaf. The machine-check address need not be page
  /// aligned: the error is attributed to the whole containing page, as
  /// section 18.5 counts and retires pages rather than bytes.
  private func memoryErrorPageIndex(arena: Int, physical: UInt64) -> Int? {
    let leaf = arenas[arena]
    guard physical >= leaf.base else { return nil }
    let index = (physical - leaf.base) / leaf.pageSize
    guard index < 64 else { return nil }
    let bit = UInt64(1) << index
    guard leaf.usable & bit != 0 else { return nil }
    return Int(index)
  }

  /// Resolve one report to its arena and page through the exact fixed hash
  /// table. Memory-error state absent means the physical memory is unmanaged
  /// for health purposes; composition must install the table before enabling
  /// machine-check or corrected-error interrupt delivery.
  private mutating func memoryErrorLocation(physical: UInt64) -> (arena: Int, page: Int)? {
    guard memoryErrorStates != nil else {
      lastMemoryErrorLookupProbes = 0
      return nil
    }
    guard let arena = lookupArenaCounting(address: physical) else {
      lastMemoryErrorLookupProbes = lastFreeLookupProbes
      return nil
    }
    lastMemoryErrorLookupProbes = lastFreeLookupProbes
    guard let page = memoryErrorPageIndex(arena: arena, physical: physical) else { return nil }
    return (arena, page)
  }

  /// The saturating corrected-error count of the page containing `physical`,
  /// or nil when the page is outside the validated allocator inventory or is
  /// an unusable hole. This lookup is indexed exactly like allocation free:
  /// however much memory the machine has, it follows one hash chain rather
  /// than walking leaves or pages.
  public mutating func correctedMemoryErrorCount(at physical: UInt64) -> UInt32? {
    guard let location = memoryErrorLocation(physical: physical),
      let states = memoryErrorStates
    else { return nil }
    return states[location.arena].corrected[location.page]
  }

  /// Account one corrected memory error in the page containing `physical`.
  /// Crossing `threshold` retires the page permanently before answering:
  /// a free page is `.retiredFree`, while an occupied page is `.evacuate` so
  /// the memory-object owner can move its backing. The retirement bit is not
  /// rolled back if that evacuation refuses; reuse would otherwise race the
  /// error owner. A corrected report after fatal poisoning is evidence only,
  /// never permission to copy bytes that were already declared invalid.
  ///
  /// The caller serializes this with buddy allocation, object evacuation and
  /// physical retirement. Work is one exact-address lookup and one leaf; it
  /// does not scale with memory size, allocations or prior error history.
  public mutating func correctedMemoryError(at physical: UInt64, threshold: UInt32) -> PageErrorAction {
    guard let location = memoryErrorLocation(physical: physical),
      let states = memoryErrorStates
    else { return .notManaged }
    let bit = UInt64(1) << UInt64(location.page)
    if states[location.arena].corrected[location.page] < .max {
      states[location.arena].corrected[location.page] += 1
    }
    if states[location.arena].poisoned & bit != 0 { return .alreadyPoisoned }
    let count = states[location.arena].corrected[location.page]
    guard count > threshold || arenas[location.arena].retired & bit != 0 else { return .counted }
    arenas[location.arena].retired |= bit
    refreshArena(location.arena)
    return arenas[location.arena].occupied & bit == 0 ? .retiredFree : .evacuate
  }

  /// Account one uncorrectable memory error in the page containing
  /// `physical`. The page is poisoned and retired before classification, so
  /// even a caller that mishandles the result cannot reallocate it. `use` is
  /// the authoritative reverse-ownership classifier and receives the aligned
  /// physical page address; only `.userMappingsOnly` may enter the user-
  /// termination path. Unknown, mixed or kernel ownership remains panic
  /// evidence exactly as section 18.5 requires.
  public mutating func uncorrectableMemoryError(
    at physical: UInt64, use: (UInt64) -> FrameUse
  ) -> PageErrorAction {
    guard let location = memoryErrorLocation(physical: physical),
      let states = memoryErrorStates
    else { return .notManaged }
    let bit = UInt64(1) << UInt64(location.page)
    states[location.arena].poisoned |= bit
    arenas[location.arena].retired |= bit
    refreshArena(location.arena)
    guard arenas[location.arena].occupied & bit != 0 else { return .retiredFree }
    let pageAddress = arenas[location.arena].base + UInt64(location.page) * arenas[location.arena].pageSize
    return use(pageAddress) == .userMappingsOnly ? .terminateUserMappings : .kernelPanic
  }
}

public struct LargeAllocationSlot {
  fileprivate var active = false
  fileprivate var everUsed = false
  fileprivate var typeID: UInt64 = 0
  fileprivate var offset = 0
  fileprivate var paddingBytes = 0
  fileprivate var totalBytes = 0
  fileprivate var payloadBytes = 0
  fileprivate var alignedBytes = 0
  fileprivate var alignment = 0
  fileprivate var generation: UInt64 = 0
  fileprivate var pending = false
  fileprivate var draining = false
  fileprivate var tagged = false
  fileprivate var tag: UInt8 = 0
  /// Exact-key reuse chain membership. A slot joins only after its free or
  /// quarantine completion makes it reusable and leaves before publication of
  /// the next allocation, so the chain never contains active or quarantined
  /// slots in the allocator's serialized state.
  fileprivate var reuseLinked = false
  fileprivate var reusePrevious = -1
  fileprivate var reuseNext = -1
  /// Active payload-displacement chain membership. Exact ownership checks use
  /// this index instead of scanning unrelated large allocation slots.
  fileprivate var activeLinked = false
  fileprivate var activePrevious = -1
  fileprivate var activeNext = -1
  /// Singly linked quarantine batch membership and never-used slot chain.
  fileprivate var quarantineNext = -1
  fileprivate var emptyNext = -1
  /// Bucket-head storage for the fixed reuse and active indexes. Every slot
  /// carries one bucket of each table whether or not its allocation payload
  /// is active; these fields survive state transitions and reuse.
  fileprivate var reuseBucketHead = -1
  fileprivate var activeBucketHead = -1
  public init() {}
}

/// The kernel's mapping of the range large allocations are placed in, as
/// `LargeObjectAllocator` drives it (section 14.4, "mapped individually with
/// guard pages"; decision MM-218). With it, the only pages of the range any
/// processor can reach are the payloads of live allocations: the allocator
/// withdraws the whole range when it is constructed, exposes a payload when
/// it allocates it and withdraws it again when it is freed, so the guard
/// page on either side of an allocation, its alignment slack and every
/// freed payload fault at the access.
///
/// Three C-convention functions and a context word are the composition's
/// boundary, as for `MemoryTagPlatform`. Addresses carry no tag; every
/// address and length is a whole number of the allocator's pages, the
/// length is not zero and the range lies inside the allocator's memory.
///
/// - `expose`: when it returns, the pages are mapped read-write and not
///   executable, over the frames they had when they were last reachable,
///   and an access on any processor succeeds. (An architecture whose
///   processors may remember that a translation was absent settles that
///   here or in its fault path.) It cannot fail: the composition maps the
///   range with page leaves before it constructs the allocator, so no
///   change needs a table.
/// - `withdraw`: when it returns, an access by the calling processor
///   faults. Other processors may keep the old translation until `settle`.
/// - `settle`: when it returns, every earlier `withdraw` is in effect on
///   every processor. It is called outside the heap's lock, with whatever
///   interrupt state its caller has, so it may wait for other processors.
@safe
public struct LargeMappingPlatform {
  public typealias Change = @convention(c) (UnsafeRawPointer?, UInt, UInt) -> Void
  public typealias Settle = @convention(c) (UnsafeRawPointer?) -> Void

  private let context: UnsafeRawPointer?
  private let exposeOperation: Change
  private let withdrawOperation: Change
  private let settleOperation: Settle

  // Invariant: the callbacks and the context word are supplied together by
  // the composition, which keeps the context valid for as long as any
  // callback can run; they are only stored here.
  @_semantics("tarwin.context.any")
  public init(
    context: UnsafeRawPointer? = nil, expose: Change, withdraw: Change, settle: Settle
  ) {
    unsafe self.context = context
    unsafe exposeOperation = expose
    unsafe withdrawOperation = withdraw
    unsafe settleOperation = settle
  }

  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the address is passed as a number and not accessed.
  func expose(address: UInt, length: Int) {
    unsafe exposeOperation(context, address, UInt(length))
  }

  // Invariant: as for `expose`.
  func withdraw(address: UInt, length: Int) {
    unsafe withdrawOperation(context, address, UInt(length))
  }

  // Invariant: as for `expose`; no address is passed.
  public func settle() {
    unsafe settleOperation(context)
  }
}

/// Individually guarded large-object mappings over one kernel VA reservation.
/// A retired range is reusable only for the same complete typeid, preserving
/// type isolation even after every page is freed. Guard bytes are never part
/// of the returned payload extent.
public struct LargeQuarantineBatch {
  fileprivate let owner: UInt
  fileprivate let serial: UInt64
}

@safe
public struct LargeObjectAllocator: ~Copyable {
  private let memory: UnsafeMutableRawBufferPointer
  private let slots: RecordTable<LargeAllocationSlot>
  private var tail = 0
  public let pageSize: Int
  private let policy: HeapTagPolicy
  private let tags: MemoryTagPlatform?
  /// The mapping of `memory`, when the composition gave one: guard pages
  /// and freed payloads are then unreachable rather than zero-checked.
  private let mapping: LargeMappingPlatform?
  private var epoch: UInt64 = 0
  private var inFlight = false
  private var emptyHead = -1
  private var pendingHead = -1
  private var drainingHead = -1
  /// Exact-key reuse probes from the last allocation attempt. Successful
  /// reuse normally inspects one slot; other results are fixed hash-chain
  /// collisions rather than unrelated-slot scans.
  public private(set) var lastReuseLookupProbes = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(memory: UnsafeMutableRawBufferPointer,
    slots: UnsafeMutableBufferPointer<LargeAllocationSlot>, pageSize: Int,
    policy: HeapTagPolicy = .noHardwareTags, tags: MemoryTagPlatform? = nil,
    mapping: LargeMappingPlatform? = nil) {
    guard !slots.isEmpty, pageSize == 4096 || pageSize == 16384,
      let base = memory.baseAddress, UInt(bitPattern: base) % UInt(pageSize) == 0
    else { return nil }
    if policy == .synchronousMTE && tags == nil { return nil }
    if let mapping {
      // Nothing of the range is reachable until it is a live payload.
      guard memory.count >= pageSize, memory.count % pageSize == 0 else { return nil }
      mapping.withdraw(address: UInt(bitPattern: base), length: memory.count)
    }
    for i in slots.indices {
      unsafe slots[i] = LargeAllocationSlot()
      unsafe slots[i].emptyNext = i + 1 == slots.count ? -1 : i + 1
    }
    unsafe self.memory = memory
    self.slots = unsafe RecordTable(slots)
    self.pageSize = pageSize
    self.policy = policy
    self.tags = tags
    self.mapping = mapping
    self.emptyHead = 0
  }

  #if !hasFeature(Embedded)
    /// Hosted-test convenience; kernel composition uses explicit
    /// `MemoryTagPlatform` function-pointer binding.
    public init?(memory: UnsafeMutableRawBufferPointer,
      slots: UnsafeMutableBufferPointer<LargeAllocationSlot>, pageSize: Int,
      policy: HeapTagPolicy = .noHardwareTags,
      randomTag: @escaping () -> UInt8, storeTag: @escaping (UInt, UInt, UInt8) -> Void) {
      self.init(
        memory: memory, slots: slots, pageSize: pageSize, policy: policy,
        tags: MemoryTagPlatform(draw: randomTag, store: storeTag))
    }
  #endif

  private static func avalanche(_ input: UInt64) -> UInt64 {
    var value = input
    value ^= value >> 30
    value = value &* 0xbf58_476d_1ce4_e5b9
    value ^= value >> 27
    value = value &* 0x94d0_49bb_1331_11eb
    value ^= value >> 31
    return value
  }

  private func reuseBucket(typeID: UInt64, totalBytes: Int, alignedBytes: Int, alignment: Int) -> Int {
    let mixed = typeID ^ (UInt64(UInt(totalBytes)) &* 0x9e37_79b9_7f4a_7c15)
      ^ (UInt64(UInt(alignedBytes)) << 21) ^ (UInt64(UInt(alignment)) << 42)
    return Int(Self.avalanche(mixed) % UInt64(slots.count))
  }

  private func activeBucket(displacement: Int) -> Int {
    Int(Self.avalanche(UInt64(UInt(displacement))) % UInt64(slots.count))
  }

  private func payloadDisplacement(_ slot: Int) -> Int {
    slots[slot].offset + slots[slot].paddingBytes + pageSize
  }

  private mutating func linkReusable(_ slot: Int) {
    guard slots.indices.contains(slot), slots[slot].everUsed, !slots[slot].active,
      !slots[slot].pending, !slots[slot].draining, !slots[slot].reuseLinked
    else { return }
    let bucket = reuseBucket(
      typeID: slots[slot].typeID, totalBytes: slots[slot].totalBytes,
      alignedBytes: slots[slot].alignedBytes, alignment: slots[slot].alignment)
    let old = slots[bucket].reuseBucketHead
    slots[slot].reusePrevious = -1
    slots[slot].reuseNext = old
    if old >= 0 {
      guard slots.indices.contains(old) else { return }
      slots[old].reusePrevious = slot
    }
    slots[bucket].reuseBucketHead = slot
    slots[slot].reuseLinked = true
  }

  private mutating func unlinkReusable(_ slot: Int) {
    guard slots.indices.contains(slot), slots[slot].reuseLinked else { return }
    let bucket = reuseBucket(
      typeID: slots[slot].typeID, totalBytes: slots[slot].totalBytes,
      alignedBytes: slots[slot].alignedBytes, alignment: slots[slot].alignment)
    let previous = slots[slot].reusePrevious
    let next = slots[slot].reuseNext
    if previous >= 0 {
      guard slots.indices.contains(previous) else { return }
      slots[previous].reuseNext = next
    } else {
      slots[bucket].reuseBucketHead = next
    }
    if next >= 0 {
      guard slots.indices.contains(next) else { return }
      slots[next].reusePrevious = previous
    }
    slots[slot].reusePrevious = -1
    slots[slot].reuseNext = -1
    slots[slot].reuseLinked = false
  }

  private mutating func linkActive(_ slot: Int) {
    guard slots.indices.contains(slot), slots[slot].active, !slots[slot].activeLinked else { return }
    let bucket = activeBucket(displacement: payloadDisplacement(slot))
    let old = slots[bucket].activeBucketHead
    slots[slot].activePrevious = -1
    slots[slot].activeNext = old
    if old >= 0 {
      guard slots.indices.contains(old) else { return }
      slots[old].activePrevious = slot
    }
    slots[bucket].activeBucketHead = slot
    slots[slot].activeLinked = true
  }

  private mutating func unlinkActive(_ slot: Int) {
    guard slots.indices.contains(slot), slots[slot].activeLinked else { return }
    let bucket = activeBucket(displacement: payloadDisplacement(slot))
    let previous = slots[slot].activePrevious
    let next = slots[slot].activeNext
    if previous >= 0 {
      guard slots.indices.contains(previous) else { return }
      slots[previous].activeNext = next
    } else {
      slots[bucket].activeBucketHead = next
    }
    if next >= 0 {
      guard slots.indices.contains(next) else { return }
      slots[next].activePrevious = previous
    }
    slots[slot].activePrevious = -1
    slots[slot].activeNext = -1
    slots[slot].activeLinked = false
  }

  private mutating func takeReusable(
    typeID: UInt64, totalBytes: Int, alignedBytes: Int, alignment: Int
  ) -> Int {
    let bucket = reuseBucket(
      typeID: typeID, totalBytes: totalBytes, alignedBytes: alignedBytes, alignment: alignment)
    var cursor = slots[bucket].reuseBucketHead
    var probes = 0
    while cursor >= 0, probes < slots.count {
      probes += 1
      let next = slots[cursor].reuseNext
      if slots[cursor].typeID == typeID && slots[cursor].totalBytes == totalBytes
        && slots[cursor].alignedBytes == alignedBytes && slots[cursor].alignment == alignment
      {
        unlinkReusable(cursor)
        lastReuseLookupProbes = probes
        return cursor
      }
      cursor = next
    }
    lastReuseLookupProbes = probes
    return -1
  }

  private func activeSlot(displacement: Int) -> Int? {
    var probes = 0
    return activeSlot(displacement: displacement, probes: &probes)
  }

  private func activeSlot(displacement: Int, probes: inout Int) -> Int? {
    var cursor = slots[activeBucket(displacement: displacement)].activeBucketHead
    var seen = 0
    while cursor >= 0, seen < slots.count {
      seen += 1
      probes += 1
      if slots[cursor].active && payloadDisplacement(cursor) == displacement { return cursor }
      cursor = slots[cursor].activeNext
    }
    return nil
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func lookupActive(_ ptr: UnsafeMutableRawPointer) -> Int? {
    var probes = 0
    return unsafe lookupActive(ptr, probes: &probes)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func lookupActive(_ ptr: UnsafeMutableRawPointer, probes: inout Int) -> Int? {
    let base = unsafe UInt(bitPattern: memory.baseAddress!)
    let presented = UInt(bitPattern: ptr)
    let value = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard value >= base else { return nil }
    let distance = value - base
    // Every legitimate payload displacement lies inside the caller-owned
    // backing extent. Rejecting wider distances before conversion keeps a
    // malformed kernel pointer from trapping Int conversion instead of
    // failing ownership validation closed.
    guard unsafe distance < UInt(memory.count) else { return nil }
    return activeSlot(displacement: Int(distance), probes: &probes)
  }

  /// Diagnostic evidence for the fixed active-address index: the number of
  /// exact-hash chain nodes inspected to prove ownership of this pointer.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  borrowing func addressLookupProbeCount(_ ptr: UnsafeMutableRawPointer) -> Int {
    var probes = 0
    _ = unsafe lookupActive(ptr, probes: &probes)
    return probes
  }

  // Invariant: every address touched here lies in the storage this
  // allocator's creator handed over and keeps allocated: it is formed from
  // the allocator's own slab, extent or token records, or is a pointer the
  // callers found live in those records first. The byte counts used are those
  // records' sizes, so no access leaves the storage.
  public mutating func allocate(size: Int, alignment: Int, typeID: UInt64) -> UnsafeMutableRawPointer? {
    guard typeID != 0, let layout = largeAllocationLayout(
      size: UInt64(size), alignment: UInt64(alignment), pageSize: UInt64(pageSize))
    else { return nil }
    let needed = Int(layout.totalBytes)
    var selected = takeReusable(
      typeID: typeID, totalBytes: needed, alignedBytes: Int(layout.alignedBytes), alignment: alignment)
    if selected == -1 {
      guard emptyHead >= 0, unsafe needed <= memory.count - tail else { return nil }
      selected = emptyHead
      emptyHead = slots[selected].emptyNext
      slots[selected].emptyNext = -1
      slots[selected].everUsed = true
      slots[selected].typeID = typeID
      slots[selected].offset = tail
      slots[selected].totalBytes = needed
      slots[selected].alignment = alignment
      tail += needed
    }
    guard slots[selected].generation != .max else { return nil }
    let extent = unsafe UInt(bitPattern: memory.baseAddress!) + UInt(slots[selected].offset)
    let unit = UInt(max(alignment, pageSize))
    let firstPayload = extent + UInt(pageSize)
    let padding = Int((unit - firstPayload % unit) % unit)
    guard padding <= slots[selected].totalBytes - Int(layout.alignedBytes) - 2 * pageSize
    else { return nil }
    slots[selected].active = true
    slots[selected].payloadBytes = size
    slots[selected].alignedBytes = Int(layout.alignedBytes)
    slots[selected].alignment = alignment
    slots[selected].paddingBytes = padding
    slots[selected].generation += 1
    linkActive(selected)
    let payload = unsafe memory.baseAddress! + slots[selected].offset + padding + pageSize
    if let mapping {
      // The payload alone becomes reachable. The guard page on either side
      // and the alignment slack stay withdrawn, as they have been since the
      // allocator was constructed, so a write past the payload faults.
      mapping.expose(address: UInt(bitPattern: payload), length: Int(layout.alignedBytes))
      unsafe payload.initializeMemory(as: UInt8.self, repeating: 0, count: Int(layout.alignedBytes))
    } else {
      unsafe payload.initializeMemory(as: UInt8.self, repeating: 0, count: Int(layout.alignedBytes))
      // Without a mapping platform every non-payload byte is guard space in
      // a logical model only: alignment slack is treated like the explicit
      // guard pages, and zeroing here lets validation detect any nonzero
      // write anywhere outside the payload.
      let extentStart = unsafe payload - pageSize - padding
      let leadingBytes = pageSize + padding
      unsafe extentStart.initializeMemory(as: UInt8.self, repeating: 0, count: leadingBytes)
      let trailingStart = unsafe payload + Int(layout.alignedBytes)
      let trailingBytes = slots[selected].totalBytes - padding - pageSize - Int(layout.alignedBytes)
      unsafe trailingStart.initializeMemory(as: UInt8.self, repeating: 0, count: trailingBytes)
    }
    if policy == .synchronousMTE {
      guard let tags else { return nil }
      // An extent's first tag is stored on its payload before any pointer
      // to it exists. An extent is reused only for the same size and
      // alignment, so its payload is the one its tag was stored on at free.
      if !slots[selected].tagged {
        slots[selected].tag = HeapTags.allocationTag(
          at: UInt(bitPattern: payload), random: tags.drawTag(), replacing: nil)
        tags.storeTag(
          slots[selected].tag, address: UInt(bitPattern: payload), length: UInt(layout.alignedBytes))
        slots[selected].tagged = true
      }
      let taggedValue = HeapTags.tag(
        UInt(bitPattern: payload), tag: slots[selected].tag, mode: .synchronousMTE)
      guard let tagged = unsafe UnsafeMutableRawPointer(bitPattern: taggedValue) else { return nil }
      return unsafe tagged
    }
    return unsafe payload
  }

  /// Validate exact ownership of an active large allocation before the
  /// caller runs type destruction. This performs no mutation.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func canFree(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let presented = UInt(bitPattern: ptr)
    guard let slot = unsafe lookupActive(ptr) else { return false }
    if policy == .synchronousMTE,
      !HeapTags.check(presented, expected: slots[slot].tag, mode: .synchronousMTE) {
      return false
    }
    return true
  }

  // Invariant: every address touched here lies in the storage this
  // allocator's creator handed over and keeps allocated: it is formed from
  // the allocator's own slab, extent or token records, or is a pointer the
  // callers found live in those records first. The byte counts used are those
  // records' sizes, so no access leaves the storage.
  public mutating func free(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let presented = UInt(bitPattern: ptr)
    let value = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard let slot = unsafe lookupActive(ptr),
      let payload = unsafe UnsafeMutableRawPointer(bitPattern: value)
    else { return false }
    if policy == .synchronousMTE {
      guard let tags,
        HeapTags.check(presented, expected: slots[slot].tag, mode: .synchronousMTE)
      else { return false }
      // The new tag goes on the payload now, so every later use of the
      // freed pointer is a tag fault.
      slots[slot].tag = HeapTags.allocationTag(
        at: value, random: tags.drawTag(), replacing: slots[slot].tag)
      tags.storeTag(slots[slot].tag, address: value, length: UInt(slots[slot].alignedBytes))
    }
    unlinkActive(slot)
    slots[slot].active = false
    if let mapping {
      // The contents go, then the payload itself: from here a use of the
      // freed pointer faults on this processor, and on every other one once
      // the composition has settled the withdrawal.
      unsafe payload.initializeMemory(as: UInt8.self, repeating: 0, count: slots[slot].alignedBytes)
      mapping.withdraw(address: value, length: slots[slot].alignedBytes)
    } else {
      let extent = unsafe payload - pageSize - slots[slot].paddingBytes
      unsafe extent.initializeMemory(as: UInt8.self, repeating: 0, count: slots[slot].totalBytes)
    }
    if policy == .synchronousMTE {
      linkReusable(slot)
    } else {
      slots[slot].pending = true
      slots[slot].quarantineNext = pendingHead
      pendingHead = slot
    }
    return true
  }

  /// Freeze the current non-MTE large-free batch. Later frees join the next
  /// batch and can never be released early by this ticket.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func beginQuarantine() -> LargeQuarantineBatch? {
    guard policy == .noHardwareTags, !inFlight, epoch < .max, pendingHead >= 0,
      drainingHead == -1
    else { return nil }
    var cursor = pendingHead
    while cursor >= 0 {
      slots[cursor].pending = false
      slots[cursor].draining = true
      cursor = slots[cursor].quarantineNext
    }
    drainingHead = pendingHead
    pendingHead = -1
    inFlight = true
    epoch += 1
    return unsafe LargeQuarantineBatch(owner: UInt(bitPattern: slots.baseAddress!), serial: epoch)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func completeQuarantine(_ ticket: LargeQuarantineBatch) -> Bool {
    guard inFlight, epoch == ticket.serial, unsafe ticket.owner == UInt(bitPattern: slots.baseAddress!)
    else { return false }
    var cursor = drainingHead
    while cursor >= 0 {
      let next = slots[cursor].quarantineNext
      slots[cursor].draining = false
      slots[cursor].quarantineNext = -1
      linkReusable(cursor)
      cursor = next
    }
    drainingHead = -1
    inFlight = false
    return true
  }

  // Invariant: every address touched here lies in the storage this
  // allocator's creator handed over and keeps allocated: it is formed from
  // the allocator's own slab, extent or token records, or is a pointer the
  // callers found live in those records first. The byte counts used are those
  // records' sizes, so no access leaves the storage.
  public borrowing func guardsValidate(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let value = policy == .synchronousMTE ? HeapTags.untag(UInt(bitPattern: ptr)) : UInt(bitPattern: ptr)
    guard let slot = unsafe lookupActive(ptr) else { return false }
    // Withdrawn guard pages cannot have been written, and cannot be read.
    if mapping != nil { return true }
    let padding = slots[slot].paddingBytes
    let leadingBytes = padding + pageSize
    let trailingBytes = slots[slot].totalBytes - padding - pageSize - slots[slot].alignedBytes
    let displacement = unsafe Int(value - UInt(bitPattern: memory.baseAddress!))
    guard displacement >= leadingBytes, trailingBytes >= pageSize,
      let leading = unsafe UnsafeMutableRawPointer(bitPattern: value - UInt(leadingBytes)),
      let trailing = unsafe UnsafeMutableRawPointer(
        bitPattern: value + UInt(slots[slot].alignedBytes))
    else { return false }
    for byte in 0..<leadingBytes {
      if unsafe leading.load(fromByteOffset: byte, as: UInt8.self) != 0 { return false }
    }
    for byte in 0..<trailingBytes {
      if unsafe trailing.load(fromByteOffset: byte, as: UInt8.self) != 0 { return false }
    }
    return true
  }
}
