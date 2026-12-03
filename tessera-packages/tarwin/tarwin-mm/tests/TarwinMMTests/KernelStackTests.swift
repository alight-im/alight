import TarwinMM
import Testing

@Test func kernelStackCapacitiesAndDepthBudgetsFollowTheArchitecture() {
  #expect(kernelStackBytes(for: .aarch64) == 32768)
  #expect(kernelStackBytes(for: .x64) == 24576)
  #expect(kernelStackBytes(for: .rv64) == 24576)
  #expect(kernelStackPageBytes(for: .aarch64) == 16384)
  #expect(kernelStackPageBytes(for: .x64) == 4096)
  #expect(kernelStackPageBytes(for: .rv64) == 4096)

  let armBudget = kernelStackDepthBudgetBytes(for: .aarch64)
  let x64Budget = kernelStackDepthBudgetBytes(for: .x64)
  #expect(armBudget == 26214)
  #expect(x64Budget == 19660)
  #expect(kernelStackDepthWithinBudget(.aarch64, measuredBytes: armBudget))
  #expect(!kernelStackDepthWithinBudget(.aarch64, measuredBytes: armBudget + 1))
  #expect(kernelStackDepthWithinBudget(.rv64, measuredBytes: x64Budget))
  #expect(!kernelStackDepthWithinBudget(.rv64, measuredBytes: x64Budget + 1))
}

@Test func kernelStackExtentPlacesGuardDataAndShadowExactly() {
  guard let x64 = KernelStackExtent(architecture: .x64, base: 0x10000, shadowBytes: 4096),
    let arm = KernelStackExtent(architecture: .aarch64, base: 0x200_0000, shadowBytes: 16384)
  else {
    Issue.record("valid kernel stack extents rejected")
    return
  }
  #expect(x64.totalBytes == 32768)
  #expect(x64.dataBase == 0x11000)
  #expect(x64.shadowBase == 0x17000)
  #expect(arm.totalBytes == 65536)
  #expect(arm.dataBase == 0x200_4000)
  #expect(arm.shadowBase == 0x200_c000)

  #expect(x64.ordinaryAccess(at: x64.base, length: 1) == .inaccessible)
  #expect(x64.ordinaryAccess(at: x64.dataBase, length: 1) == .data)
  #expect(x64.ordinaryAccess(at: x64.shadowBase - 1, length: 1) == .data)
  #expect(x64.ordinaryAccess(at: x64.shadowBase, length: 1) == .shadow)
  #expect(x64.ordinaryAccess(at: x64.end, length: 1) == .outside)
  #expect(x64.ordinaryAccess(at: x64.dataBase - 1, length: 2) == .crossesRegions)
  #expect(x64.ordinaryAccess(at: x64.shadowBase - 1, length: 2) == .crossesRegions)
  #expect(x64.shadowStorageContains(at: x64.shadowBase, length: x64.shadowBytes))
  #expect(!x64.shadowStorageContains(at: x64.shadowBase - 1, length: 2))

  #expect(KernelStackExtent(architecture: .x64, base: 0x10001, shadowBytes: 4096) == nil)
  #expect(KernelStackExtent(architecture: .x64, base: 0x10000, shadowBytes: 0) == nil)
  #expect(KernelStackExtent(architecture: .x64, base: 0x10000, shadowBytes: 2048) == nil)
  #expect(KernelStackExtent(architecture: .aarch64, base: 0x200_0000, shadowBytes: 4096) == nil)
}

@Test func kernelStackTableSeparatesOwnersAndGatesBackingReuseOnShootdowns() {
  var storage = [KernelStackSlot](repeating: KernelStackSlot(), count: 8)
  storage.withUnsafeMutableBufferPointer { slots in
    guard var table = KernelStackTable(slots: slots, architecture: .x64, cpuCount: 2) else {
      Issue.record("stack table")
      return
    }
    let thread = KernelStackOwner.thread(7)
    let interrupt = KernelStackOwner.interrupt(cpu: 0)
    let exception = KernelStackOwner.exception(cpu: 0)
    guard table.install(owner: thread, base: 0x10000, shadowBytes: 4096) != nil,
      table.install(owner: interrupt, base: 0x18000, shadowBytes: 4096) != nil,
      table.install(owner: exception, base: 0x20000, shadowBytes: 4096) != nil
    else {
      Issue.record("valid owners rejected")
      return
    }
    #expect(table.liveCount() == 3)
    let duplicateThread = table.install(owner: thread, base: 0x30000, shadowBytes: 4096)
    let overlappingThread = table.install(owner: .thread(8), base: 0x17000, shadowBytes: 4096)
    let invalidCpu = table.install(owner: .interrupt(cpu: 2), base: 0x30000, shadowBytes: 4096)
    #expect(duplicateThread == nil && overlappingThread == nil && invalidCpu == nil)
    #expect(table.extent(of: interrupt)?.shadowBase == 0x1f000)

    guard table.beginRetire(thread) != nil else {
      Issue.record("retire did not start")
      return
    }
    #expect(table.liveCount() == 3)
    let unboundCompletion = table.completeRetire(thread, evidence: .complete(1))
    #expect(!unboundCompletion)
    let evenTicket = table.attachRetireShootdown(thread, ticket: 2)
    let boundTicket = table.attachRetireShootdown(thread, ticket: 3)
    let olderTicket = table.attachRetireShootdown(thread, ticket: 1)
    #expect(!evenTicket && boundTicket && !olderTicket)
    let pendingCompletion = table.completeRetire(thread, evidence: .pending(3))
    let staleCompletion = table.completeRetire(thread, evidence: .complete(1))
    let overlapWhileRetiring = table.install(owner: .thread(9), base: 0x10000, shadowBytes: 4096)
    #expect(!pendingCompletion && !staleCompletion && overlapWhileRetiring == nil)
    let completed = table.completeRetire(thread, evidence: .complete(3))
    #expect(completed)
    #expect(table.liveCount() == 2)
    let reinstalled = table.install(owner: .thread(9), base: 0x10000, shadowBytes: 4096)
    #expect(reinstalled != nil)
  }
}

@Test func kernelStackFaultDiagnosisNamesOverflowOwnerAndRegion() {
  var storage = [KernelStackSlot](repeating: KernelStackSlot(), count: 4)
  storage.withUnsafeMutableBufferPointer { slots in
    guard var table = KernelStackTable(slots: slots, architecture: .x64, cpuCount: 1),
      let thread = table.install(owner: .thread(7), base: 0x10000, shadowBytes: 4096),
      let exception = table.install(
        owner: .exception(cpu: 0), base: thread.end, shadowBytes: 4096)
    else {
      Issue.record("stack table")
      return
    }
    // A push below the data stack lands in that stack's own guard, even
    // though another stack's shadow region may end right there.
    let overflow = table.diagnoseFault(at: thread.dataBase - 8)
    #expect(overflow?.kind == .overflow && overflow?.owner == .thread(7))
    #expect(table.diagnoseFault(at: thread.base)?.kind == .overflow)
    let adjacent = table.diagnoseFault(at: exception.base + 1)
    #expect(adjacent?.kind == .overflow && adjacent?.owner == .exception(cpu: 0))
    #expect(table.diagnoseFault(at: thread.end - 1)?.owner == .thread(7))
    #expect(table.diagnoseFault(at: thread.end - 1)?.kind == .shadowStack)
    #expect(table.diagnoseFault(at: thread.dataBase)?.kind == .dataStack)
    // Addresses no stack owns are not stack faults.
    #expect(table.diagnoseFault(at: thread.base - 1) == nil)
    #expect(table.diagnoseFault(at: exception.end) == nil)

    // A retired stack stays attributable until its backing is released,
    // then stops being a stack at all.
    guard table.beginRetire(.thread(7)) != nil else {
      Issue.record("retire")
      return
    }
    #expect(table.diagnoseFault(at: thread.dataBase - 8)?.kind == .retiredStack)
    #expect(table.diagnoseFault(at: thread.dataBase + 64)?.kind == .retiredStack)
    let bound = table.attachRetireShootdown(.thread(7), ticket: 1)
    let done = table.completeRetire(.thread(7), evidence: .complete(1))
    #expect(bound && done)
    #expect(table.diagnoseFault(at: thread.dataBase - 8) == nil)
  }
}

@Test func kernelStackFaultDiagnosisCostFollowsTreeDepth() {
  var worst = [Int]()
  for count in [64, 4096] {
    var storage = [KernelStackSlot](repeating: KernelStackSlot(), count: count)
    storage.withUnsafeMutableBufferPointer { slots in
      guard var table = KernelStackTable(slots: slots, architecture: .x64, cpuCount: 1) else {
        Issue.record("stack table")
        return
      }
      var bases = [UInt64]()
      var next = UInt64(0x10_0000)
      for thread in 0..<count {
        guard
          let extent = table.install(
            owner: .thread(UInt64(thread + 1)), base: next, shadowBytes: 4096)
        else {
          Issue.record("install \(thread)")
          return
        }
        bases.append(extent.base)
        next = extent.end + 4096
      }
      var deepest = 0
      for (thread, base) in bases.enumerated() {
        var probes = 0
        let fault = table.diagnoseFault(at: base + 100, probes: &probes)
        var gapProbes = 0
        let gap = table.diagnoseFault(at: base - 1, probes: &gapProbes)
        if fault?.owner != .thread(UInt64(thread + 1)) || fault?.kind != .overflow || gap != nil {
          Issue.record("thread \(thread) of \(count)")
          return
        }
        deepest = deepest > probes ? deepest : probes
        deepest = deepest > gapProbes ? deepest : gapProbes
      }
      worst.append(deepest)
    }
  }
  // 64 times the stacks, a few more levels: never a walk of the table.
  #expect(worst.count == 2 && worst[1] < worst[0] * 3)
}
