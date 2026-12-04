import KCore

// One aligned 64-page leaf of the physical allocator. Each order-n block
// is the union of two aligned order-(n-1) buddies. Occupancy is stored
// only at the leaves: clearing a block immediately coalesces free buddies.
// A caller serializes access and supplies backing pages from validated RAM.
public struct PageArena {
  public internal(set) var base: UInt64
  public internal(set) var pageSize: UInt64
  public internal(set) var usable: UInt64
  public internal(set) var retired: UInt64 = 0
  public internal(set) var occupied: UInt64
  public internal(set) var starts: UInt64
  public internal(set) var ends: UInt64

  /// Intrusive per-order availability-list links owned by PerCPUBuddySet.
  /// They live in the fixed arena metadata because the kernel allocator may
  /// not allocate index storage implicitly. Bit n of `availabilityMask` is
  /// set exactly while the arena is linked for order n.
  var freePrevious = InlineArray<7, Int>(repeating: -1)
  var freeNext = InlineArray<7, Int>(repeating: -1)
  var availabilityMask: UInt8 = 0
  /// Intrusive collision-chain links for the buddy set's exact 256 KiB
  /// slot lookup. A 16 KiB-page leaf covers four such slots and is linked
  /// into each; a 4 KiB-page leaf uses only link zero.
  var lookupNext = InlineArray<4, Int>(repeating: -1)
  /// The contiguous multi-leaf order this whole leaf belongs to, or zero
  /// when its order-6 blocks are independent. Kept in fixed leaf metadata
  /// because a caller may not free half of one physically contiguous run.
  var contiguousOrder: UInt8 = 0
}

/// Carve one aligned 64-page leaf out of a caller-owned physical extent.
/// The caller retains the padding. A firmware map descriptor alone is not ownership.
public func arenaFromReservation(base: UInt64, length: UInt64, pageSize: UInt64) -> PageArena? {
  guard base != 0, validExtent(base, length: length), pageSize == 4096 || pageSize == 16384
  else { return nil }
  let span = 64 * pageSize
  let skip = (0 &- base) & (span - 1)
  guard skip <= length, span <= length - skip else { return nil }
  return makeArena(base + skip, pageSize: pageSize, usable: .max)
}

public func makeArena(_ base: UInt64, pageSize: UInt64, usable: UInt64) -> PageArena {
  var eligible = usable
  if (pageSize != 4096 && pageSize != 16384) || !alignedTo(base, alignment: pageSize * 64)
    || !validExtent(base, length: pageSize * 64)
  {
    eligible = 0
  }
  return PageArena(
    base: base, pageSize: pageSize, usable: eligible, occupied: 0, starts: 0, ends: 0)
}

func pageMask(_ pages: UInt64) -> UInt64 {
  if pages == 64 { return 0xffff_ffff_ffff_ffff }
  return (UInt64(1) << pages) - 1
}

public struct Allocation {
  public internal(set) var ok: Bool
  public internal(set) var address: UInt64
}

/// First aligned free run of `order` in one fixed 64-page leaf, without
/// mutating it. The scan is bounded by the leaf's architectural 64-entry
/// bitmap, so its cost is constant rather than proportional to memory size.
func firstFreeRun(_ arena: PageArena, order: UInt8) -> UInt64? {
  guard order <= 6 else { return nil }
  let pages = UInt64(1) << UInt64(order)
  var index: UInt64 = 0
  while index < 64 {
    let mask = pageMask(pages) << index
    if (arena.usable & mask) == mask && ((arena.occupied | arena.retired) & mask) == 0 {
      return index
    }
    index += pages
  }
  return nil
}

func arenaCanTake(_ arena: PageArena, order: UInt8) -> Bool {
  firstFreeRun(arena, order: order) != nil
}

public func takePages(_ arena: inout PageArena, order: UInt8) -> Allocation {
  guard order <= 6, let index = firstFreeRun(arena, order: order) else {
    return Allocation(ok: false, address: 0)
  }
  let pages = UInt64(1) << UInt64(order)
  let mask = pageMask(pages) << index
  arena.occupied = arena.occupied | mask
  arena.starts = arena.starts | (UInt64(1) << index)
  arena.ends = arena.ends | (UInt64(1) << (index + pages - 1))
  return Allocation(ok: true, address: arena.base + index * arena.pageSize)
}

public func givePages(_ arena: inout PageArena, address: UInt64, order: UInt8) -> Bool {
  if order > 6 || address < arena.base || arena.usable == 0
    || !alignedTo(address, alignment: arena.pageSize)
  {
    return false
  }
  let index = (address - arena.base) / arena.pageSize
  let pages = UInt64(1) << UInt64(order)
  if index >= 64 || !alignedTo(index, alignment: pages) { return false }
  let mask = pageMask(pages) << index
  if (arena.occupied & mask) != mask || (arena.starts & mask) != UInt64(1) << index
    || (arena.ends & mask) != UInt64(1) << (index + pages - 1)
  {
    return false
  }
  arena.occupied = arena.occupied ^ mask
  arena.starts = arena.starts ^ (UInt64(1) << index)
  arena.ends = arena.ends ^ (UInt64(1) << (index + pages - 1))
  return true
}
