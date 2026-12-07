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

@Test func executorWalksThePlanInLadderOrderAndStopsAtGoal() {
  let plan = planReclaimPass(
    goal: 8, availability: availability(purge: 4, evict: 4, compress: 10, swap: 10))
  var calls: [(ReclaimRung, UInt64)] = []
  let outcome = executePlan(plan: plan) { rung, pages in
    calls.append((rung, pages))
    return pages
  }
  // Purging and clean-file eviction cover the goal exactly; the higher-cost
  // rungs are never invoked for memory the pass does not owe.
  #expect(calls.count == 2)
  #expect(calls[0].0 == .purgeVolatile)
  #expect(calls[0].1 == 4)
  #expect(calls[1].0 == .evictCleanFile)
  #expect(calls[1].1 == 4)
  #expect(outcome.purged == 4)
  #expect(outcome.evicted == 4)
  #expect(outcome.compressed == 0)
  #expect(outcome.swapped == 0)
  #expect(outcome.produced == 8)
}

@Test func executorInheritsUnderproductionDownTheLadderWithoutOvershoot() {
  let plan = planReclaimPass(
    goal: 10, availability: availability(purge: 6, evict: 6, compress: 6))
  var calls: [(ReclaimRung, UInt64)] = []
  let outcome = executePlan(plan: plan) { rung, pages in
    calls.append((rung, pages))
    // Purge underproduces because its pages are pinned. The same serialized
    // pass still observes strict order: eviction is tried next, and compression
    // is asked only for the deficit those cheaper rungs left.
    return rung == .purgeVolatile ? 1 : pages
  }
  #expect(calls.count == 3)
  #expect(calls[0].0 == .purgeVolatile)
  #expect(calls[0].1 == 6)
  #expect(calls[1].0 == .evictCleanFile)
  #expect(calls[1].1 == 6)
  #expect(calls[2].0 == .compressAnonymous)
  #expect(calls[2].1 == 3)
  #expect(outcome.produced == 10)
}

@Test func executorClampsAMechanismThatOverreports() {
  let plan = planReclaimPass(goal: 3, availability: availability(compress: 3))
  let outcome = executePlan(plan: plan) { _, _ in 100 }
  // Overreporting is a mechanism defect; the pass's accounting never lets it
  // overshoot the bounded assignment the rest of the pressure thread relies on.
  #expect(outcome.compressed == 3)
  #expect(outcome.produced == 3)
}

@Test func measuredExecutorHonoursCertifiedAtomicOvershoot() {
  let plan = planReclaimPass(
    goal: 10, availability: availability(purge: 6, compress: 10))
  var calls: [(ReclaimRung, UInt64)] = []
  let outcome = executeMeasuredPlan(plan: plan) { rung, pages in
    calls.append((rung, pages))
    // The first volatile object genuinely released twelve pages even though
    // the rung's page ask was six. Object-granular discard cannot split that
    // terminal unit, so the excess is certified rather than overreported.
    return RungStepResult(produced: rung == .purgeVolatile ? 12 : pages, atomicOvershoot: 6)
  }
  #expect(calls.count == 1)
  #expect(calls[0].0 == .purgeVolatile)
  #expect(outcome.purged == 12)
  #expect(outcome.compressed == 0)
  #expect(outcome.produced == 12)
}

@Test func measuredExecutorClampsProductionBeyondCertifiedAtomicOvershoot() {
  let plan = planReclaimPass(goal: 10, availability: availability(purge: 6))
  let outcome = executeMeasuredPlan(plan: plan) { _, _ in
    RungStepResult(produced: 20, atomicOvershoot: 6)
  }
  // Six pages beyond the six-page ask were certified indivisible; production
  // past that point is still mechanism-defect evidence and never counted.
  #expect(outcome.purged == 12)
  #expect(outcome.produced == 12)
}

@Test func executorCostIsTheFixedPlanNotReclaimHistory() {
  var plan = planReclaimPass(
    goal: 4, availability: availability(purge: 1, evict: 1, compress: 1, swap: 1))
  var probes = 0
  _ = executePlan(plan: plan) { _, _ in
    probes += 1
    return 0
  }
  #expect(probes == 4)
  // A fifth assignment cannot exist: fixed inline storage is part of the
  // bounded-memory contract.
  plan.assign(rung: .purgeVolatile, pages: 1)
  #expect(plan.count == 4)
}

@Test func purgeSweepCoversOnlyExistingVolatilePages() {
  #expect(purgeSweepPages(assigned: 10, volatileCandidates: 4) == 4)
  #expect(purgeSweepPages(assigned: 3, volatileCandidates: 4) == 3)
  #expect(purgeSweepPages(assigned: 0, volatileCandidates: 4) == 0)
}

@Test func compressionBatchOrdersColdestThenFrozen() {
  let warmFrozen = CompressionOrder(age: 20, frozen: true)
  let coldUnfrozen = CompressionOrder(age: 10, frozen: false)
  let coldFrozen = CompressionOrder(age: 10, frozen: true)
  // Colder memory compresses first even when the warmer page is frozen.
  #expect(compressesBefore(coldUnfrozen, warmFrozen))
  #expect(!compressesBefore(warmFrozen, coldUnfrozen))
  // At equal coldness, section 11.1's frozen-first rule decides.
  #expect(compressesBefore(coldFrozen, coldUnfrozen))
  #expect(!compressesBefore(coldUnfrozen, coldFrozen))
  #expect(!compressesBefore(coldFrozen, coldFrozen))
}
