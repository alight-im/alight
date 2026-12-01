import KCore

public enum ArenaUse: UInt8, Equatable, Sendable {
  case ordinary = 0
  case contiguousReserve = 1
}

public struct ArenaAssignment {
  fileprivate var cpu = 0
  fileprivate var use = ArenaUse.ordinary
  fileprivate var assigned = false
  public init() {}
}

/// A fixed set of 64-page buddy leaves with per-CPU ownership. Ordinary
/// allocation tries the caller's CPU list before remote leaves; contiguous DMA
/// order allocations come only from boot-reserved leaves and never consume the
/// general per-CPU supply. Interrupt/CPU exclusion is supplied by the caller.
public struct PerCPUBuddySet: ~Copyable {
  private let arenas: UnsafeMutableBufferPointer<PageArena>
  private let assignments: UnsafeMutableBufferPointer<ArenaAssignment>
  public let cpuCount: Int

  public init?(
    arenas: UnsafeMutableBufferPointer<PageArena>,
    assignments: UnsafeMutableBufferPointer<ArenaAssignment>, cpuCount: Int
  ) {
    guard !arenas.isEmpty, arenas.count == assignments.count, (1...64).contains(cpuCount)
    else { return nil }
    self.arenas = arenas
    self.assignments = assignments
    self.cpuCount = cpuCount
  }

  /// Boot-time composition of one leaf. CPU ownership and reserve use are
  /// immutable because pages already issued under one class must never be
  /// reclassified into another allocator policy.
  public borrowing func assign(_ arena: Int, cpu: Int, use: ArenaUse) -> Bool {
    guard arenas.indices.contains(arena), cpu >= 0, cpu < cpuCount,
      !assignments[arena].assigned
    else { return false }
    assignments[arena].cpu = cpu
    assignments[arena].use = use
    assignments[arena].assigned = true
    return true
  }

  private func take(_ index: Int, order: UInt8) -> Allocation {
    takePages(&arenas[index], order: order)
  }

  public borrowing func allocate(cpu: Int, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount else { return Allocation(ok: false, address: 0) }
    for i in arenas.indices where assignments[i].assigned && assignments[i].cpu == cpu
      && assignments[i].use == .ordinary
    {
      let result = take(i, order: order)
      if result.ok { return result }
    }
    for i in arenas.indices where assignments[i].assigned && assignments[i].use == .ordinary {
      let result = take(i, order: order)
      if result.ok { return result }
    }
    return Allocation(ok: false, address: 0)
  }

  public borrowing func allocateContiguous(cpu: Int, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount else { return Allocation(ok: false, address: 0) }
    for i in arenas.indices where assignments[i].assigned && assignments[i].cpu == cpu
      && assignments[i].use == .contiguousReserve
    {
      let result = take(i, order: order)
      if result.ok { return result }
    }
    for i in arenas.indices where assignments[i].assigned && assignments[i].use == .contiguousReserve {
      let result = take(i, order: order)
      if result.ok { return result }
    }
    return Allocation(ok: false, address: 0)
  }

  public borrowing func free(address: UInt64, order: UInt8) -> Bool {
    for i in arenas.indices {
      let span = arenas[i].pageSize * 64
      if address >= arenas[i].base && address < arenas[i].base + span {
        return givePages(&arenas[i], address: address, order: order)
      }
    }
    return false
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
