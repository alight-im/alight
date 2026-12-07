import TarwinMM
import TarwinMMReclaim
import Testing

private func availability(
  purge: UInt64 = 0, evict: UInt64 = 0, compress: UInt64 = 0, swap: UInt64 = 0,
  swapEnabled: Bool = true
) -> ReclaimAvailability {
  return ReclaimAvailability(
    purgeVolatile: RungState(candidates: purge),
    evictCleanFile: RungState(candidates: evict),
    compressAnonymous: RungState(candidates: compress),
    swapCompressed: RungState(candidates: swap),
    swapEnabled: swapEnabled)
}

@Test func planAssignsRungsInLadderOrderUpToGoal() {
  // Goal smaller than the first rung: only purging, for the goal alone.
  var plan = planReclaimPass(goal: 5, availability: availability(purge: 100))
  #expect(plan.count == 1)
  #expect(plan.assignment(0) == RungAssignment(rung: .purgeVolatile, pages: 5))
  // Productive rungs carry upper bounds in strict order. The goal is not
  // pre-divided: every rung can repay underproduction left by the cheaper
  // rungs, while the executor caps each invocation at the deficit still owed.
  plan = planReclaimPass(
    goal: 100, availability: availability(purge: 10, evict: 20, compress: 30, swap: 100))
  #expect(plan.count == 4)
  #expect(plan.assignment(0) == RungAssignment(rung: .purgeVolatile, pages: 10))
  #expect(plan.assignment(1) == RungAssignment(rung: .evictCleanFile, pages: 20))
  #expect(plan.assignment(2) == RungAssignment(rung: .compressAnonymous, pages: 30))
  #expect(plan.assignment(3) == RungAssignment(rung: .swapCompressed, pages: 100))
  // A zero goal is an empty plan: an idle machine pays nothing.
  plan = planReclaimPass(goal: 0, availability: availability(purge: 100))
  #expect(plan.count == 0)
  // Swapless devices never see the swap assignment.
  plan = planReclaimPass(
    goal: 100, availability: availability(compress: 10, swap: 90, swapEnabled: false))
  #expect(plan.count == 1)
  #expect(plan.assignment(0)?.rung == .compressAnonymous)
}

@Test func escalationOnlyWhenCriticalAndExhausted() {
  guard let marks = ReclaimWatermarks(critical: 100, warning: 200, target: 400)
  else { Issue.record(); return }
  // Above critical: never jetsam, even with empty rungs.
  #expect(
    escalationAfterPass(freePages: 150, watermarks: marks, availability: availability())
      == .keepReclaiming)
  // Critical with productive rungs: keep reclaiming — the means exist.
  #expect(
    escalationAfterPass(
      freePages: 50, watermarks: marks, availability: availability(compress: 10))
      == .keepReclaiming)
  // Critical and every rung empty: section 13.10 rule 3's condition.
  #expect(
    escalationAfterPass(freePages: 50, watermarks: marks, availability: availability())
      == .escalateToJetsam)
  // Critical on a swapless device whose only memory is swappable: exhausted,
  // because swap is not a means this device has.
  #expect(
    escalationAfterPass(
      freePages: 50, watermarks: marks,
      availability: availability(swap: 1000, swapEnabled: false)) == .escalateToJetsam)
}

@Test func swapGeometryIsFixedStrideAndBounded() {
  let stride = swapSlotStride(pageBytes: 16384, tagged: true)
  #expect(stride > 16384)  // tags travel with their page
  #expect(stride == swapSlotStride(pageBytes: 16384, tagged: true))
  guard let geometry = SwapFileGeometry(stride: stride, slots: 100, ceiling: 200)
  else { Issue.record(); return }
  // Offsets are exact multiples inside the file, nil outside it.
  #expect(geometry.offset(ofSlot: 0) == 0)
  #expect(geometry.offset(ofSlot: 1) == stride)
  #expect(geometry.offset(ofSlot: 99) == stride * 99)
  #expect(geometry.offset(ofSlot: 100) == nil)
  #expect(geometry.byteCount() == stride * 100)
  // Malformed geometries are refused.
  #expect(SwapFileGeometry(stride: 0, slots: 1, ceiling: 1) == nil)
  #expect(SwapFileGeometry(stride: stride, slots: 5, ceiling: 4) == nil)
}

@Test func swapSizingScalesWithMemoryAndGrowthIsLogarithmic() {
  // Small machines: a slot per page from the start.
  #expect(swapFileSizing(totalPages: 8) == (8, 8))
  // Real machines: half of memory initially, memory as the ceiling.
  #expect(swapFileSizing(totalPages: 1 << 20) == ((1 << 20) / 2, 1 << 20))
  // Growth: plenty of free slots, no growth.
  guard let geometry = SwapFileGeometry(stride: 4096, slots: 1024, ceiling: 2048)
  else { Issue.record(); return }
  #expect(swapGrowthTarget(geometry: geometry, freeSlots: 200) == 1024)
  // Below an eighth free: doubling, bounded by the ceiling.
  #expect(swapGrowthTarget(geometry: geometry, freeSlots: 100) == 2048)
  guard let atCeiling = SwapFileGeometry(stride: 4096, slots: 2048, ceiling: 2048)
  else { Issue.record(); return }
  #expect(swapGrowthTarget(geometry: atCeiling, freeSlots: 0) == 2048)
  // Huge-machine scale must not wrap the ratio multiplication into a false
  // "enough slack" answer: one slot below the exact eighth threshold grows.
  guard let huge = SwapFileGeometry(
    stride: 4096, slots: UInt64(1) << 61, ceiling: UInt64(1) << 62)
  else { Issue.record(); return }
  #expect(
    swapGrowthTarget(geometry: huge, freeSlots: (UInt64(1) << 58) - 1)
      == UInt64(1) << 62)
  #expect(
    swapGrowthTarget(geometry: huge, freeSlots: UInt64(1) << 58) == UInt64(1) << 61)
}

@Test func swapBatchingIsBoundedBySegment() {
  // Owed fewer pages than free slots: the debt, capped at a segment.
  #expect(swapBatchSize(owedPages: 10, freeSlots: 100, segmentPages: 64) == 10)
  #expect(swapBatchSize(owedPages: 100, freeSlots: 100, segmentPages: 64) == 64)
  // Never more than the free slots.
  #expect(swapBatchSize(owedPages: 100, freeSlots: 5, segmentPages: 64) == 5)
  #expect(swapBatchSize(owedPages: 0, freeSlots: 100, segmentPages: 64) == 0)
  // Configuration gating: class first, then presence of a file.
  guard let geometry = SwapFileGeometry(stride: 4096, slots: 10, ceiling: 10)
  else { Issue.record(); return }
  #expect(swapConfigured(device: .server, geometry: geometry) == true)
  #expect(swapConfigured(device: .phone, geometry: geometry) == false)
  #expect(swapConfigured(device: .server, geometry: nil) == false)
}

@Test func swapGovernorGrowsBeforeWriteoutAndAccountsSlotOwnershipExactly() {
  guard let geometry = SwapFileGeometry(stride: 4096 + 128, slots: 4, ceiling: 8)
  else { Issue.record(); return }
  guard var governor = SwapFileGovernor(device: .server, geometry: geometry)
  else { Issue.record(); return }
  var slotStorage = [SwapSlot](repeating: SwapSlot(), count: 8)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    var ledger = SwapLedger(slots: slots, publishedSlots: 4)
    #expect(governor.occupancy(ledger: ledger) == SwapOccupancy(usedSlots: 0, freeSlots: 4))
    #expect(governor.writeBatchSize(owedPages: 10, segmentPages: 64, ledger: ledger) == 4)

    for _ in 0..<4 {
      guard ledger.publish(
        compressedBytes: 128, logicalBytes: 4096 + 128, tagged: true, codec: .lz4Reclaim) != nil
      else { Issue.record(); return }
    }
    #expect(governor.occupancy(ledger: ledger) == SwapOccupancy(usedSlots: 4, freeSlots: 0))

    // The fourth fixed slot is ledger capacity but not file capacity before
    // growth; a provider sink built from this governor cannot write it yet.
    var fileBacking = [UInt8](repeating: 0, count: 8 * (4096 + 128))
    fileBacking.withUnsafeMutableBufferPointer { backing in
      #expect(governor.writeWindow(backing: backing, slot: 4) == nil)
      #expect(governor.writeWindow(backing: backing, slot: 3) != nil)
    }

    var extensionRequests: [(slots: UInt64, bytes: UInt64)] = []
    let preparation = governor.prepareWrite(ledger: &ledger) { targetSlots, targetBytes in
      extensionRequests.append((targetSlots, targetBytes))
      return true
    }
    guard case .grew(let grown, from: let oldSlots, to: let newSlots) = preparation else {
      Issue.record("expected successful growth"); return
    }
    #expect(oldSlots == 4)
    #expect(newSlots == 8)
    #expect(grown == SwapOccupancy(usedSlots: 4, freeSlots: 4))
    #expect(extensionRequests.count == 1)
    #expect(extensionRequests.first?.slots == 8)
    #expect(extensionRequests.first?.bytes == 8 * (4096 + 128))
    #expect(governor.geometry.slots == 8)
    fileBacking.withUnsafeMutableBufferPointer { backing in
      #expect(governor.writeWindow(backing: backing, slot: 4) != nil)
    }

    guard let fifth = ledger.publish(
      compressedBytes: 128, logicalBytes: 4096 + 128, tagged: true, codec: .lz4Reclaim)
    else { Issue.record(); return }
    #expect(fifth >= 4)
    #expect(governor.publishes(slot: fifth))
    #expect(governor.occupancy(ledger: ledger) == SwapOccupancy(usedSlots: 5, freeSlots: 3))
    #expect(governor.writeBatchSize(owedPages: 10, segmentPages: 2, ledger: ledger) == 2)

    // Clone references retain ciphertext but do not consume another file
    // slot: occupancy changes only when the final reference retires.
    let retainedFifth = ledger.retainSlot(fifth)
    #expect(retainedFifth)
    let sharedRetire = ledger.retire(fifth)
    #expect(sharedRetire)
    #expect(governor.occupancy(ledger: ledger) == SwapOccupancy(usedSlots: 5, freeSlots: 3))
    let finalRetire = ledger.retire(fifth)
    #expect(finalRetire)
    #expect(governor.occupancy(ledger: ledger) == SwapOccupancy(usedSlots: 4, freeSlots: 4))
  }
}

@Test func swapGovernorRefusesUnsafeGeometryAndFailedGrowth() {
  guard let geometry = SwapFileGeometry(stride: 4096, slots: 4, ceiling: 8)
  else { Issue.record(); return }
  #expect(SwapFileGovernor(device: .phone, geometry: geometry) == nil)
  guard var governor = SwapFileGovernor(device: .laptop, geometry: geometry)
  else { Issue.record(); return }

  var shortStorage = [SwapSlot](repeating: SwapSlot(), count: 4)
  shortStorage.withUnsafeMutableBufferPointer { slots in
    var ledger = SwapLedger(slots: slots)
    #expect(governor.occupancy(ledger: ledger) == nil)
    #expect(governor.prepareWrite(ledger: &ledger) { _, _ in true } == .inconsistentGeometry)
  }

  var slotStorage = [SwapSlot](repeating: SwapSlot(), count: 8)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    var ledger = SwapLedger(slots: slots, publishedSlots: 4)
    for _ in 0..<4 {
      guard ledger.publish(
        compressedBytes: 100, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim) != nil
      else { Issue.record(); return }
    }
    let before = governor.geometry
    #expect(governor.prepareWrite(ledger: &ledger) { _, _ in false } == .growthRefused(targetSlots: 8))
    #expect(governor.geometry == before)
  }
}

@Test func compactorPrefersRecompressionThenCompactionThenIdle() {
  let thresholds = machineColdnessThresholds()
  var storage = [SegmentRecord](repeating: SegmentRecord(), count: 4)
  storage.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    guard let segment = directory.register(capacity: 4096) else { Issue.record(); return }
    directory.noteStored(segment, liveBytes: 1000, pageCount: 4)
    // A recompression candidate exists: recompress it, within budget.
    let work = planCompactorPass(
      directory: directory, thresholds: thresholds, recompressCandidateSegment: segment)
    #expect(work == .recompress(segment: segment, blocks: compactorPassBudget()))
    // No recompression candidate, and the pool is half empty: compact.
    let compacted = planCompactorPass(
      directory: directory, thresholds: thresholds, recompressCandidateSegment: nil)
    #expect(compacted == .compact(victim: segment, blocks: compactorPassBudget()))
    // A full segment is nobody's compaction victim: idle.
    directory.noteStored(segment, liveBytes: 4000, pageCount: 20)
    #expect(
      planCompactorPass(
        directory: directory, thresholds: thresholds, recompressCandidateSegment: nil) == .idle)
  }
  // Fragmentation is a ratio of the pool, bounded by construction.
  storage.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    guard let a = directory.register(capacity: 4096) else { Issue.record(); return }
    directory.noteStored(a, liveBytes: 2048, pageCount: 5)
    let fragmentation = poolFragmentation(directory)
    #expect(fragmentation <= 256)
    #expect(fragmentation > 0)
  }
}
