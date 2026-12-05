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

@Test func decidePassComposesAgingSignalingAndPlan() {
  guard let marks = ReclaimWatermarks(critical: 100, warning: 200, target: 400)
  else { Issue.record(); return }
  var clock = AgingClock()
  // Critical memory, rungs populated: aging epoch, critical signal, plan.
  var decision = decidePass(
    clock: &clock, freePages: 50, watermarks: marks,
    availability: availability(purge: 5, compress: 100))
  #expect(decision.runAgingEpoch == true)
  #expect(decision.signal == .critical)
  #expect(decision.plan.goal == 350)
  #expect(decision.plan.count == 2)
  #expect(decision.escalation == .keepReclaiming)
  // Comfortable memory: no signal, no plan, aging at the slow stride.
  clock = AgingClock()
  decision = decidePass(
    clock: &clock, freePages: 1000, watermarks: marks, availability: availability())
  #expect(decision.signal == nil)
  #expect(decision.plan.count == 0)
  #expect(decision.escalation == .keepReclaiming)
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
