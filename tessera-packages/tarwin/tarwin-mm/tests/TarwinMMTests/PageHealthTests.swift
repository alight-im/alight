import TarwinMM
import Testing

/// Zeroed CPU-availability storage owned by the test process for the lifetime
/// of one buddy set, mirroring the kernel's fixed storage.
private func pageHealthBuddyAvailability(_ cpuCount: Int) -> UnsafeMutableBufferPointer<UInt64> {
  let count = PerCPUBuddySet.availabilityWordCount(cpuCount: cpuCount) ?? 0
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
  storage.initialize(repeating: 0)
  return storage
}

/// A buddy set with health state installed and every leaf assigned. The
/// buffers remain borrowed for exactly the body, mirroring the kernel's
/// pinned fixed storage without allocating inside the mechanism itself.
private func withMonitoredBuddy<R>(
  arenas: inout [PageArena], cpuCount: Int,
  _ body: (inout PerCPUBuddySet) -> R
) -> R? {
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: arenas.count)
  var headStorage = [Int](repeating: -1, count: cpuCount * 14)
  var errorStorage = [MemoryErrorLeafState](repeating: MemoryErrorLeafState(), count: arenas.count)
  return arenas.withUnsafeMutableBufferPointer { arenaBuffer in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { heads in
        errorStorage.withUnsafeMutableBufferPointer { errors in
          guard var buddy = PerCPUBuddySet(
            arenas: arenaBuffer, assignments: assignments, listHeads: heads,
            cpuAvailability: pageHealthBuddyAvailability(cpuCount), cpuCount: cpuCount),
            buddy.installMemoryErrorStates(errors)
          else { return nil }
          for arena in arenaBuffer.indices {
            guard buddy.assign(arena, cpu: arena % cpuCount, use: .ordinary) else { return nil }
          }
          return body(&buddy)
        }
      }
    }
  }
}

@Test func retiresOnlyTheAffectedPageOfAnActiveBlock() {
  for size: UInt64 in [4096, 16384] {
    var slots = Array(repeating: UInt32.max, count: 64)
    slots.withUnsafeMutableBufferPointer { counts in
      let base = size * 64, target = base + size * 3
      guard var pages = MonitoredPageArena(fresh: makeArena(base, pageSize: size, usable: .max),
        counts: counts, threshold: 1) else { Issue.record("fresh arena refused"); return }
      let all = pages.take(order: 6)
      #expect(all.ok && all.address == base)
      #expect(pages.corrected(at: target + 8) == .counted)
      #expect(pages.corrected(at: target + size) == .counted)
      #expect(pages.corrected(at: target + size - 1) == .evacuate)
      #expect(pages.correctedCount(at: target) == 2)
      #expect(pages.give(address: target, order: 0) == false)
      #expect(pages.give(address: base, order: 6) == true)
      #expect(pages.take(order: 6).ok == false)
      var got = Set<UInt64>()
      for _ in 0..<63 {
        let one = pages.take(order: 0)
        #expect(one.ok && one.address != target)
        got.insert(one.address)
      }
      #expect(got.count == 63)
      #expect(pages.take(order: 0).ok == false)
    }
  }
}

@Test func fatalErrorsConsultOwnersOnlyForManagedAllocatedFrames() {
  var slots = Array(repeating: UInt32(0), count: 64)
  slots.withUnsafeMutableBufferPointer { counts in
    let base: UInt64 = 0x10_0000, size: UInt64 = 4096
    guard var pages = MonitoredPageArena(fresh: makeArena(base, pageSize: size, usable: 6),
      counts: counts, threshold: 0) else { Issue.record(); return }
    for address in [base - 1, base, base + size * 64, .max] {
      #expect(pages.corrected(at: address) == .notManaged)
      #expect(pages.uncorrectable(at: address, use: { _ in Issue.record(); return .kernelOrUnknown }) == .notManaged)
    }
    let one = pages.take(order: 0)
    #expect(one.ok && one.address == base + size)
    #expect(pages.uncorrectable(at: base + 2 * size, use: { _ in Issue.record(); return .kernelOrUnknown }) == .retiredFree)
    let action = pages.uncorrectable(at: one.address + 1) { p in
      #expect(p == one.address); return .userMappingsOnly
    }
    #expect(action == .terminateUserMappings)
    #expect(pages.corrected(at: one.address) == .alreadyPoisoned)
    #expect(pages.uncorrectable(at: one.address, use: { _ in .kernelOrUnknown }) == .kernelPanic)
    #expect(pages.give(address: one.address, order: 0) == true)
    #expect(pages.take(order: 0).ok == false)
  }
}

/// The production buddy inventory, not only the one-leaf monitor, counts
/// corrected errors per page and permanently excludes exactly the affected
/// page from every later allocation order.
@Test func buddyCorrectedErrorsRetirePagesAcrossTheWholeInventory() {
  var arenas = [makeArena(0x100000, pageSize: 4096, usable: .max)]
  let outcome: Bool? = withMonitoredBuddy(arenas: &arenas, cpuCount: 1) { buddy in
    let allocation = buddy.allocate(cpu: 0, order: 0)
    guard allocation.ok else { return false }
    let target = allocation.address
    guard buddy.correctedMemoryError(at: target + 8, threshold: 1) == .counted,
      buddy.correctedMemoryError(at: target + 1, threshold: 1) == .evacuate,
      buddy.correctedMemoryErrorCount(at: target) == 2,
      buddy.free(address: target, order: 0)
    else { return false }

    var seen = Set<UInt64>()
    for _ in 0..<63 {
      let page = buddy.allocate(cpu: 0, order: 0)
      guard page.ok, page.address != target else { return false }
      seen.insert(page.address)
    }
    return seen.count == 63 && !buddy.allocate(cpu: 0, order: 0).ok
      && buddy.correctedMemoryError(at: target - 1, threshold: 1) == .notManaged
  }
  #expect(outcome == true)
}

/// Fatal reports poison before ownership classification: user-only memory
/// enters exact victim handling, kernel or unknown memory remains panic
/// evidence, and neither kind can later be reinterpreted as a correctable
/// data-copying evacuation.
@Test func buddyUncorrectableErrorsPoisonAndClassifyExactOwnership() {
  var arenas = [makeArena(0x100000, pageSize: 4096, usable: .max)]
  let outcome: Bool? = withMonitoredBuddy(arenas: &arenas, cpuCount: 1) { buddy in
    let user = buddy.allocate(cpu: 0, order: 0)
    let kernel = buddy.allocate(cpu: 0, order: 0)
    guard user.ok, kernel.ok else { return false }
    var classified: UInt64 = 0
    let userAction = buddy.uncorrectableMemoryError(at: user.address + 17) { physical in
      classified = physical
      return .userMappingsOnly
    }
    guard userAction == .terminateUserMappings, classified == user.address,
      buddy.correctedMemoryError(at: user.address, threshold: 0) == .alreadyPoisoned,
      buddy.uncorrectableMemoryError(at: kernel.address, use: { _ in .kernelOrUnknown }) == .kernelPanic,
      buddy.uncorrectableMemoryError(at: user.address + 2 * 4096, use: { _ in .kernelOrUnknown }) == .retiredFree
    else { return false }

    guard buddy.free(address: user.address, order: 0), buddy.free(address: kernel.address, order: 0)
    else { return false }
    for _ in 0..<61 {
      let page = buddy.allocate(cpu: 0, order: 0)
      guard page.ok, page.address != user.address, page.address != kernel.address,
        page.address != user.address + 2 * 4096
      else { return false }
    }
    return !buddy.allocate(cpu: 0, order: 0).ok
  }
  #expect(outcome == true)
}

/// A 16 KiB leaf occupies four exact 256 KiB lookup slots. A report inside
/// any of those replicas still resolves to the one owning leaf rather than
/// scanning or confusing the replica for a separate arena.
@Test func buddyMemoryErrorLookupHandlesSixteenKiBInteriorPages() {
  var arenas = [makeArena(0x200000, pageSize: 16384, usable: .max)]
  let outcome: Bool? = withMonitoredBuddy(arenas: &arenas, cpuCount: 1) { buddy in
    let first = buddy.allocate(cpu: 0, order: 0)
    guard first.ok else { return false }
    var last: Allocation? = nil
    for _ in 0..<62 {
      let page = buddy.allocate(cpu: 0, order: 0)
      guard page.ok else { return false }
      last = page
    }
    guard let final = last, final.address == 0x200000 + 62 * 16384 else { return false }
    let action = buddy.correctedMemoryError(at: final.address + 8191, threshold: 0)
    return action == .evacuate && buddy.correctedMemoryErrorCount(at: final.address) == 1
      && buddy.lastMemoryErrorLookupProbes < 8
  }
  #expect(outcome == true)
}

/// Memory-error reporting uses the buddy set's exact-address hash inventory:
/// distributing reports over a thousand leaves keeps every lookup on one
/// statistical collision chain instead of scanning memory or prior reports.
@Test func buddyMemoryErrorLookupStaysProbeBoundedAtScale() {
  let arenaCount = 1024
  var arenas = (0..<arenaCount).map { index in
    makeArena(0x100000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
  }
  let outcome: Bool? = withMonitoredBuddy(arenas: &arenas, cpuCount: 8) { buddy in
    var probeTotal = 0
    var probeMaximum = 0
    for report in 0..<256 {
      let leaf = (report * 37) % arenaCount
      let address = 0x100000 + UInt64(leaf) * 0x40000 + UInt64((report * 11) % 64) * 4096
      guard buddy.correctedMemoryError(at: address, threshold: .max) == .counted else { return false }
      probeTotal += buddy.lastMemoryErrorLookupProbes
      probeMaximum = max(probeMaximum, buddy.lastMemoryErrorLookupProbes)
    }
    return probeTotal < 256 * 4 && probeMaximum < 64
  }
  #expect(outcome == true)
}
