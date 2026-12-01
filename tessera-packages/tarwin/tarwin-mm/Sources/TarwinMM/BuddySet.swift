import KCore

public enum ArenaUse: UInt8, Equatable, Sendable {
  case ordinary = 0
  case contiguousReserve = 1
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
/// general per-CPU supply. Interrupt/CPU exclusion is supplied by the caller.
///
/// Availability is indexed intrusively: each leaf is on at most one per-order
/// list (its immutable CPU/use class), and that list's head either satisfies
/// the order or is removed before allocation. Lookup of a free therefore does
/// not scan unrelated leaves. CPU fallback visits at most the architectural
/// fixed §32 bound of 4,096 CPUs, never memory size.
public struct PerCPUBuddySet: ~Copyable {
  private let arenas: UnsafeMutableBufferPointer<PageArena>
  private let assignments: UnsafeMutableBufferPointer<ArenaAssignment>
  public let cpuCount: Int
  /// Heads indexed as ((use * cpuCount + cpu) * 7 + order), in fixed
  /// caller-owned storage so the index supports the §32 CPU limit without
  /// heap allocation.
  private let heads: UnsafeMutableBufferPointer<Int>
  /// Diagnostic counts used by conformance evidence. A successful indexed
  /// allocation inspects one leaf; exact-address free inspection counts only
  /// hash-chain collisions for the queried exact 256 KiB slot bucket.
  public private(set) var lastAllocationArenaProbes = 0
  public private(set) var lastFreeLookupProbes = 0

  public init?(
    arenas: UnsafeMutableBufferPointer<PageArena>,
    assignments: UnsafeMutableBufferPointer<ArenaAssignment>,
    listHeads: UnsafeMutableBufferPointer<Int>, cpuCount: Int
  ) {
    guard !arenas.isEmpty, arenas.count == assignments.count, (1...4096).contains(cpuCount),
      listHeads.count == cpuCount * 14
    else { return nil }
    for i in assignments.indices { assignments[i] = ArenaAssignment() }
    for i in arenas.indices {
      arenas[i].freePrevious = InlineArray<7, Int>(repeating: -1)
      arenas[i].freeNext = InlineArray<7, Int>(repeating: -1)
      arenas[i].availabilityMask = 0
      arenas[i].lookupNext = InlineArray<4, Int>(repeating: -1)
    }
    for i in listHeads.indices { listHeads[i] = -1 }
    self.arenas = arenas
    self.assignments = assignments
    self.heads = listHeads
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
    heads[headAt] = arena
    arenas[arena].availabilityMask |= UInt8(1) << order
  }

  private mutating func unlinkArena(_ arena: Int, order: UInt8) {
    guard linked(arena, order: order), assignments[arena].assigned else { return }
    let orderIndex = Int(order)
    let previous = arenas[arena].freePrevious[orderIndex]
    let next = arenas[arena].freeNext[orderIndex]
    let headAt = headIndex(use: assignments[arena].use, cpu: assignments[arena].cpu, order: order)
    if previous >= 0 {
      guard arenas.indices.contains(previous) else { return }
      arenas[previous].freeNext[orderIndex] = next
    } else {
      heads[headAt] = next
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
    while heads[headAt] >= 0 {
      let arena = heads[headAt]
      guard arenas.indices.contains(arena) else {
        heads[headAt] = -1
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

  public mutating func allocate(cpu: Int, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount, order <= 6 else { return Allocation(ok: false, address: 0) }
    lastAllocationArenaProbes = 0
    let local = allocateFromClass(cpu: cpu, use: .ordinary, order: order)
    if local.ok { return local }
    for remote in 0..<cpuCount where remote != cpu {
      let result = allocateFromClass(cpu: remote, use: .ordinary, order: order)
      if result.ok { return result }
    }
    return Allocation(ok: false, address: 0)
  }

  public mutating func allocateContiguous(cpu: Int, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount, order <= 6 else { return Allocation(ok: false, address: 0) }
    lastAllocationArenaProbes = 0
    let local = allocateFromClass(cpu: cpu, use: .contiguousReserve, order: order)
    if local.ok { return local }
    for remote in 0..<cpuCount where remote != cpu {
      let result = allocateFromClass(cpu: remote, use: .contiguousReserve, order: order)
      if result.ok { return result }
    }
    return Allocation(ok: false, address: 0)
  }

  public mutating func free(address: UInt64, order: UInt8) -> Bool {
    lastFreeLookupProbes = 0
    guard let arena = lookupArenaCounting(address: address) else { return false }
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
  public init() {}
}

/// Individually guarded large-object mappings over one kernel VA reservation.
/// A retired range is reusable only for the same complete typeid, preserving
/// type isolation even after every page is freed. Guard bytes are never part
/// of the returned payload extent.
public struct LargeQuarantineBatch {
  fileprivate let owner: UInt
  fileprivate let serial: UInt64
}

public struct LargeObjectAllocator: ~Copyable {
  private let memory: UnsafeMutableRawBufferPointer
  private let slots: UnsafeMutableBufferPointer<LargeAllocationSlot>
  private var tail = 0
  public let pageSize: Int
  private let policy: HeapTagPolicy
  private let randomTag: (() -> UInt8)?
  private var epoch: UInt64 = 0
  private var inFlight = false

  public init?(memory: UnsafeMutableRawBufferPointer,
    slots: UnsafeMutableBufferPointer<LargeAllocationSlot>, pageSize: Int,
    policy: HeapTagPolicy = .noHardwareTags, randomTag: (() -> UInt8)? = nil)
  {
    guard !slots.isEmpty, pageSize == 4096 || pageSize == 16384,
      let base = memory.baseAddress, UInt(bitPattern: base) % UInt(pageSize) == 0
    else { return nil }
    if policy == .synchronousMTE && randomTag == nil { return nil }
    for i in slots.indices { slots[i] = LargeAllocationSlot() }
    self.memory = memory
    self.slots = slots
    self.pageSize = pageSize
    self.policy = policy
    self.randomTag = randomTag
  }

  public mutating func allocate(size: Int, alignment: Int, typeID: UInt64) -> UnsafeMutableRawPointer? {
    guard typeID != 0, let layout = largeAllocationLayout(
      size: UInt64(size), alignment: UInt64(alignment), pageSize: UInt64(pageSize))
    else { return nil }
    let needed = Int(layout.totalBytes)
    var selected = -1
    for i in slots.indices {
      if slots[i].everUsed && !slots[i].active && !slots[i].pending && !slots[i].draining
        && slots[i].typeID == typeID && slots[i].totalBytes == needed
        && slots[i].alignedBytes == Int(layout.alignedBytes) && slots[i].alignment == alignment
      {
        selected = i
        break
      }
    }
    if selected == -1 {
      guard let empty = slots.indices.first(where: { !slots[$0].everUsed }),
        needed <= memory.count - tail
      else { return nil }
      selected = empty
      slots[selected].everUsed = true
      slots[selected].typeID = typeID
      slots[selected].offset = tail
      slots[selected].totalBytes = needed
      slots[selected].alignment = alignment
      tail += needed
    }
    guard slots[selected].generation != .max else { return nil }
    let extent = UInt(bitPattern: memory.baseAddress!) + UInt(slots[selected].offset)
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
    let payload = memory.baseAddress! + slots[selected].offset + padding + pageSize
    payload.initializeMemory(as: UInt8.self, repeating: 0, count: Int(layout.alignedBytes))
    // Every non-payload byte is guard space in this logical model: alignment
    // slack is as inaccessible as the explicit guard pages. The architecture
    // layer owns actual unmapping, while zeroing here lets validation detect
    // any nonzero write anywhere outside the payload.
    let extentStart = payload - pageSize - padding
    let leadingBytes = pageSize + padding
    extentStart.initializeMemory(as: UInt8.self, repeating: 0, count: leadingBytes)
    let trailingStart = payload + Int(layout.alignedBytes)
    let trailingBytes = slots[selected].totalBytes - padding - pageSize - Int(layout.alignedBytes)
    trailingStart.initializeMemory(as: UInt8.self, repeating: 0, count: trailingBytes)
    if policy == .synchronousMTE {
      guard let randomTag else { return nil }
      if !slots[selected].tagged {
        slots[selected].tag = randomTag() & 15
        slots[selected].tagged = true
      }
      let taggedValue = HeapTags.tag(
        UInt(bitPattern: payload), tag: slots[selected].tag, mode: .synchronousMTE)
      guard let tagged = UnsafeMutableRawPointer(bitPattern: taggedValue) else { return nil }
      return tagged
    }
    return payload
  }

  /// Validate exact ownership of an active large allocation before the
  /// caller runs type destruction. This performs no mutation.
  public borrowing func canFree(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let base = UInt(bitPattern: memory.baseAddress!)
    let presented = UInt(bitPattern: ptr)
    let value = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard value >= base else { return false }
    let displacement = Int(value - base)
    for i in slots.indices where slots[i].active {
      if displacement == slots[i].offset + slots[i].paddingBytes + pageSize {
        if policy == .synchronousMTE,
          !HeapTags.check(presented, expected: slots[i].tag, mode: .synchronousMTE)
        {
          return false
        }
        return true
      }
    }
    return false
  }

  public borrowing func free(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let base = UInt(bitPattern: memory.baseAddress!)
    let presented = UInt(bitPattern: ptr)
    let value = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard value >= base else { return false }
    let displacement = Int(value - base)
    for i in slots.indices where slots[i].active {
      if displacement == slots[i].offset + slots[i].paddingBytes + pageSize {
        guard let payload = UnsafeMutableRawPointer(bitPattern: value) else { return false }
        if policy == .synchronousMTE {
          guard let randomTag,
            HeapTags.check(presented, expected: slots[i].tag, mode: .synchronousMTE)
          else { return false }
          slots[i].tag = HeapTags.retagged(slots[i].tag, random: randomTag())
        } else {
          slots[i].pending = true
        }
        slots[i].active = false
        let extent = payload - pageSize - slots[i].paddingBytes
        extent.initializeMemory(as: UInt8.self, repeating: 0, count: slots[i].totalBytes)
        return true
      }
    }
    return false
  }

  /// Freeze the current non-MTE large-free batch. Later frees join the next
  /// batch and can never be released early by this ticket.
  public mutating func beginQuarantine() -> LargeQuarantineBatch? {
    guard policy == .noHardwareTags, !inFlight, epoch < .max else { return nil }
    var any = false
    for i in slots.indices where slots[i].pending {
      slots[i].pending = false
      slots[i].draining = true
      any = true
    }
    guard any else { return nil }
    inFlight = true
    epoch += 1
    return LargeQuarantineBatch(owner: UInt(bitPattern: slots.baseAddress!), serial: epoch)
  }

  public mutating func completeQuarantine(_ ticket: LargeQuarantineBatch) -> Bool {
    guard inFlight, epoch == ticket.serial, ticket.owner == UInt(bitPattern: slots.baseAddress!)
    else { return false }
    for i in slots.indices where slots[i].draining {
      slots[i].draining = false
    }
    inFlight = false
    return true
  }

  public borrowing func guardsValidate(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let base = UInt(bitPattern: memory.baseAddress!)
    let presented = UInt(bitPattern: ptr)
    let value = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard value >= base else { return false }
    let displacement = Int(value - base)
    for i in slots.indices where slots[i].active {
      if displacement == slots[i].offset + slots[i].paddingBytes + pageSize {
        let padding = slots[i].paddingBytes
        let leadingBytes = padding + pageSize
        let trailingBytes = slots[i].totalBytes - padding - pageSize - slots[i].alignedBytes
        guard displacement >= leadingBytes, trailingBytes >= pageSize,
          let leading = UnsafeMutableRawPointer(bitPattern: value - UInt(leadingBytes)),
          let trailing = UnsafeMutableRawPointer(
            bitPattern: value + UInt(slots[i].alignedBytes))
        else { return false }
        for byte in 0..<leadingBytes {
          if leading.load(fromByteOffset: byte, as: UInt8.self) != 0 { return false }
        }
        for byte in 0..<trailingBytes {
          if trailing.load(fromByteOffset: byte, as: UInt8.self) != 0 { return false }
        }
        return true
      }
    }
    return false
  }
}
