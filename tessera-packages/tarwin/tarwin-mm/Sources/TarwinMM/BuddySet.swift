import KCore

public enum ArenaUse: UInt8, Equatable, Sendable {
  case ordinary = 0
  case contiguousReserve = 1
}

public struct ArenaAssignment {
  fileprivate var cpu = 0
  fileprivate var use = ArenaUse.ordinary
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

  public borrowing func assign(_ arena: Int, cpu: Int, use: ArenaUse) -> Bool {
    guard arenas.indices.contains(arena), cpu >= 0, cpu < cpuCount else { return false }
    assignments[arena].cpu = cpu
    assignments[arena].use = use
    return true
  }

  private func take(_ index: Int, order: UInt8) -> Allocation {
    takePages(&arenas[index], order: order)
  }

  public borrowing func allocate(cpu: Int, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount else { return Allocation(ok: false, address: 0) }
    for i in arenas.indices where assignments[i].cpu == cpu && assignments[i].use == .ordinary {
      let result = take(i, order: order)
      if result.ok { return result }
    }
    for i in arenas.indices where assignments[i].use == .ordinary {
      let result = take(i, order: order)
      if result.ok { return result }
    }
    return Allocation(ok: false, address: 0)
  }

  public borrowing func allocateContiguous(cpu: Int, order: UInt8) -> Allocation {
    guard cpu >= 0, cpu < cpuCount else { return Allocation(ok: false, address: 0) }
    for i in arenas.indices where assignments[i].cpu == cpu && assignments[i].use == .contiguousReserve {
      let result = take(i, order: order)
      if result.ok { return result }
    }
    for i in arenas.indices where assignments[i].use == .contiguousReserve {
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
  fileprivate var totalBytes = 0
  fileprivate var payloadBytes = 0
  fileprivate var generation: UInt64 = 0
  public init() {}
}

/// Individually guarded large-object mappings over one kernel VA reservation.
/// A retired range is reusable only for the same complete typeid, preserving
/// type isolation even after every page is freed. Guard bytes are never part
/// of the returned payload extent.
public struct LargeObjectAllocator: ~Copyable {
  private let memory: UnsafeMutableRawBufferPointer
  private let slots: UnsafeMutableBufferPointer<LargeAllocationSlot>
  private var tail = 0
  private let pageSize: Int

  public init?(memory: UnsafeMutableRawBufferPointer,
    slots: UnsafeMutableBufferPointer<LargeAllocationSlot>, pageSize: Int)
  {
    guard !slots.isEmpty, pageSize == 4096 || pageSize == 16384,
      let base = memory.baseAddress, UInt(bitPattern: base) % UInt(pageSize) == 0
    else { return nil }
    for i in slots.indices { slots[i] = LargeAllocationSlot() }
    self.memory = memory
    self.slots = slots
    self.pageSize = pageSize
  }

  public mutating func allocate(size: Int, alignment: Int, typeID: UInt64) -> UnsafeMutableRawPointer? {
    guard typeID != 0, let layout = largeAllocationLayout(
      size: UInt64(size), alignment: UInt64(alignment), pageSize: UInt64(pageSize))
    else { return nil }
    let needed = Int(layout.totalBytes)
    var selected = -1
    for i in slots.indices {
      if slots[i].everUsed && !slots[i].active && slots[i].typeID == typeID
        && slots[i].totalBytes == needed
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
      tail += needed
    }
    guard slots[selected].generation != .max else { return nil }
    slots[selected].active = true
    slots[selected].payloadBytes = size
    slots[selected].generation += 1
    let payload = memory.baseAddress! + slots[selected].offset + pageSize
    payload.initializeMemory(as: UInt8.self, repeating: 0, count: Int(layout.alignedBytes))
    return payload
  }

  public borrowing func free(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let base = UInt(bitPattern: memory.baseAddress!)
    let value = UInt(bitPattern: ptr)
    guard value >= base else { return false }
    let displacement = Int(value - base)
    for i in slots.indices where slots[i].active {
      if displacement == slots[i].offset + pageSize {
        slots[i].active = false
        ptr.initializeMemory(as: UInt8.self, repeating: 0, count: slots[i].totalBytes - 2 * pageSize)
        return true
      }
    }
    return false
  }

  public borrowing func guardsValidate(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let base = UInt(bitPattern: memory.baseAddress!)
    let value = UInt(bitPattern: ptr)
    guard value >= base else { return false }
    let displacement = Int(value - base)
    for i in slots.indices where slots[i].active {
      if displacement == slots[i].offset + pageSize {
        return displacement >= pageSize && slots[i].totalBytes >= 2 * pageSize
      }
    }
    return false
  }
}
