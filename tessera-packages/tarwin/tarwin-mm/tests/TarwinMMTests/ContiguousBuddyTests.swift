import TarwinMM
import Testing

private func withBuddy<R>(
  arenas: inout [PageArena], cpuCount: Int,
  _ body: (inout PerCPUBuddySet) -> R
) -> R? {
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: arenas.count)
  var headStorage = [Int](repeating: -1, count: cpuCount * 14)
  return arenas.withUnsafeMutableBufferPointer { arenaBuffer in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { heads in
        guard var buddy = PerCPUBuddySet(
          arenas: arenaBuffer, assignments: assignments, listHeads: heads,
          cpuAvailability: buddyAvailability(cpuCount), cpuCount: cpuCount)
        else { return nil }
        return body(&buddy)
      }
    }
  }
}

@Test func contiguousBuddyAllocatesAndFreesAlignedRunsAcrossLeaves() {
  var arenaStorage = (0..<4).map { index in
    makeArena(0x100000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
  }
  let outcome: Bool? = withBuddy(arenas: &arenaStorage, cpuCount: 2) { buddy in
    for arena in 0..<4 {
      guard buddy.assign(arena, cpu: arena % 2, use: .contiguousReserve) else { return false }
    }
    let pair = buddy.allocateContiguous(cpu: 0, order: 7)
    guard pair.ok, pair.address % 0x80000 == 0,
      pair.address >= 0x100000, pair.address + 0x80000 <= 0x200000
    else { return false }
    // Half of a multi-leaf run is not an independent order-6 allocation.
    guard !buddy.free(address: pair.address, order: 6) else { return false }
    guard !buddy.free(address: pair.address + 0x40000, order: 6) else { return false }
    guard buddy.free(address: pair.address, order: 7) else { return false }

    let whole = buddy.allocateContiguous(cpu: 1, order: 8)
    guard whole.ok, whole.address == 0x100000 else { return false }
    guard !buddy.free(address: whole.address, order: 7) else { return false }
    return buddy.free(address: whole.address, order: 8)
  }
  #expect(outcome == true)
}

@Test func contiguousBuddyFindsTheAlignedRunAndRefusesFragmentedRuns() {
  var arenaStorage = (0..<4).map { index in
    makeArena(0x140000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
  }
  let outcome: Bool? = withBuddy(arenas: &arenaStorage, cpuCount: 1) { buddy in
    for arena in 0..<4 {
      guard buddy.assign(arena, cpu: 0, use: .contiguousReserve) else { return false }
    }
    // The first two 256 KiB leaves do not start on a 512 KiB boundary; the
    // aligned pair at 0x180000 does.
    let pair = buddy.allocateContiguous(cpu: 0, order: 7)
    guard pair.ok, pair.address == 0x180000, buddy.free(address: pair.address, order: 7)
    else { return false }
    // No aligned one-megabyte run of four leaves exists inside this extent.
    guard !buddy.allocateContiguous(cpu: 0, order: 8).ok else { return false }

    // Small allocations in the pair fragment it until those pages return;
    // fragmentation never makes the allocator take ordinary memory. Take the
    // first page of every leaf so the pair is certainly interrupted wherever
    // the reserve list happens to start.
    var smalls: [UInt64] = []
    for _ in 0..<4 {
      let small = buddy.allocateContiguous(cpu: 0, order: 0)
      guard small.ok else { return false }
      smalls.append(small.address)
    }
    guard !buddy.allocateContiguous(cpu: 0, order: 7).ok else { return false }
    for address in smalls {
      guard buddy.free(address: address, order: 0) else { return false }
    }
    let restored = buddy.allocateContiguous(cpu: 0, order: 7)
    guard restored.ok, restored.address == 0x180000 else { return false }
    return buddy.free(address: restored.address, order: 7)
  }
  #expect(outcome == true)
}

@Test func contiguousBuddyRunCostIgnoresOrdinaryMemory() {
  var arenaStorage = [PageArena]()
  for index in 0..<80 {
    arenaStorage.append(
      makeArena(0x100000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max))
  }
  let outcome: Bool? = withBuddy(arenas: &arenaStorage, cpuCount: 2) { buddy in
    // Interleave two ordinary leaves in CPU ownership with two reserve
    // leaves. Ordinary leaves are a separate class and must never be probed
    // for reserve allocation even when they outnumber it.
    for arena in 0..<76 {
      guard buddy.assign(arena, cpu: arena % 2, use: .ordinary) else { return false }
    }
    guard buddy.assign(76, cpu: 0, use: .contiguousReserve),
      buddy.assign(77, cpu: 1, use: .contiguousReserve),
      buddy.assign(78, cpu: 0, use: .contiguousReserve),
      buddy.assign(79, cpu: 1, use: .contiguousReserve)
    else { return false }
    let aligned = buddy.allocateContiguous(cpu: 0, order: 7)
    guard aligned.ok else { return false }
    let probesWithReserve = buddy.lastAllocationArenaProbes
    guard buddy.free(address: aligned.address, order: 7) else { return false }

    // Occupy most ordinary memory; a repeated reserve allocation still sees
    // only the four reserve leaves, not the ordinary supply beside them.
    var ordinary: [UInt64] = []
    for _ in 0..<76 {
      let page = buddy.allocate(cpu: 0, order: 6)
      guard page.ok else { return false }
      ordinary.append(page.address)
    }
    let again = buddy.allocateContiguous(cpu: 0, order: 7)
    guard again.ok, buddy.lastAllocationArenaProbes == probesWithReserve,
      buddy.free(address: again.address, order: 7)
    else { return false }
    for address in ordinary {
      guard buddy.free(address: address, order: 6) else { return false }
    }
    return true
  }
  #expect(outcome == true)
}

@Test func contiguousBuddyAllocatesAcrossSixteenKiBLeaves() {
  var arenaStorage = (0..<2).map { index in
    makeArena(0x200000 + UInt64(index) * 0x100000, pageSize: 16384, usable: .max)
  }
  let outcome: Bool? = withBuddy(arenas: &arenaStorage, cpuCount: 1) { buddy in
    guard buddy.assign(0, cpu: 0, use: .contiguousReserve),
      buddy.assign(1, cpu: 0, use: .contiguousReserve)
    else { return false }
    let pair = buddy.allocateContiguous(cpu: 0, order: 7)
    guard pair.ok, pair.address == 0x200000 else { return false }
    guard !buddy.free(address: pair.address + 0x100000, order: 6) else { return false }
    guard buddy.free(address: pair.address, order: 7) else { return false }
    let independent = buddy.allocateContiguous(cpu: 0, order: 6)
    guard independent.ok else { return false }
    return buddy.free(address: independent.address, order: 6)
  }
  #expect(outcome == true)
}

@Test func bootReserveSizingKeepsOrdinaryMemoryAndServesContiguousAllocation() {
  #expect(bootContiguousReserveLeafCount(arenaCount: 0) == 0)
  #expect(bootContiguousReserveLeafCount(arenaCount: 1) == 0)
  var arenaStorage = (0..<32).map { index in
    makeArena(0x100000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
  }
  let arenaCount = arenaStorage.count
  let outcome: Bool? = withBuddy(arenas: &arenaStorage, cpuCount: 2) { buddy in
    let reserveCount = bootContiguousReserveLeafCount(arenaCount: arenaCount)
    guard reserveCount > 0, reserveCount < arenaCount, buddy.assignBoot() else { return false }
    let firstReserve = arenaCount - reserveCount
    let ordinary = buddy.allocate(cpu: 0, order: 6)
    let contiguous = buddy.allocateContiguous(cpu: 0, order: 6)
    guard ordinary.ok, contiguous.ok else { return false }
    let reserveBase = UInt64(firstReserve) * 0x40000 + 0x100000
    guard ordinary.address < reserveBase, contiguous.address >= reserveBase else { return false }
    guard buddy.free(address: ordinary.address, order: 6),
      buddy.free(address: contiguous.address, order: 6)
    else { return false }
    return true
  }
  #expect(outcome == true)
}

@Test func bootAssignmentSelectsTheHighestSuffixOrPublishesNothing() {
  var arenaStorage = (0..<8).map { index in
    makeArena(0x400000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
  }
  let arenaCount = arenaStorage.count
  let assigned: Bool? = withBuddy(arenas: &arenaStorage, cpuCount: 2) { buddy in
    guard buddy.assignBoot() else { return false }
    let reserveCount = bootContiguousReserveLeafCount(arenaCount: arenaCount)
    guard reserveCount == 1 else { return false }
    let contiguous = buddy.allocateContiguous(cpu: 0, order: 6)
    guard contiguous.ok, contiguous.address == 0x400000 + UInt64(7) * 0x40000 else { return false }
    guard buddy.free(address: contiguous.address, order: 6) else { return false }
    let ordinary = buddy.allocate(cpu: 0, order: 6)
    guard ordinary.ok, ordinary.address < 0x400000 + UInt64(7) * 0x40000 else { return false }
    return buddy.free(address: ordinary.address, order: 6)
  }
  #expect(assigned == true)

  var unordered = [
    makeArena(0x800000, pageSize: 4096, usable: .max),
    makeArena(0x400000, pageSize: 4096, usable: .max),
  ]
  let refused: Bool? = withBuddy(arenas: &unordered, cpuCount: 1) { buddy in
    guard !buddy.assignBoot() else { return false }
    // The refusal is atomic: neither leaf was assigned before the ordering
    // failure, so explicit composition can still assign one correctly.
    guard buddy.assign(0, cpu: 0, use: .ordinary) else { return false }
    let page = buddy.allocate(cpu: 0, order: 0)
    guard page.ok, page.address == 0x800000 else { return false }
    return buddy.free(address: page.address, order: 0)
  }
  #expect(refused == true)
}
