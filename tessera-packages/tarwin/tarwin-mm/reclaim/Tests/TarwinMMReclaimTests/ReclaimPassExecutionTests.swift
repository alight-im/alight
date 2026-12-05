import TarwinMM
import TarwinMMReclaim
import Testing

private func passAvailability(
  purge: UInt64 = 0, evict: UInt64 = 0, compress: UInt64 = 0, swap: UInt64 = 0,
  swapEnabled: Bool = true
) -> ReclaimAvailability {
  ReclaimAvailability(
    purgeVolatile: RungState(candidates: purge),
    evictCleanFile: RungState(candidates: evict),
    compressAnonymous: RungState(candidates: compress),
    swapCompressed: RungState(candidates: swap),
    swapEnabled: swapEnabled)
}

private func passWatermarks() -> ReclaimWatermarks? {
  ReclaimWatermarks(critical: 100, warning: 200, target: 400)
}

@Test func reclaimPassAgesBeforeSnapshottingAvailabilityAndPlanning() {
  guard let marks = passWatermarks() else {
    Issue.record("watermark ordering")
    return
  }
  var clock = AgingClock()
  var compressed: UInt64 = 0
  var events: [String] = []

  let report = executeReclaimPass(
    clock: &clock, freePages: 50, watermarks: marks,
    availability: {
      events.append("availability")
      return passAvailability(compress: compressed)
    },
    runAgingEpoch: {
      events.append("aging")
      compressed = 30
    },
    measureFreePages: {
      events.append("measure")
      return 400
    },
    step: { rung, pages in
      events.append("step-\(rung.rawValue)-\(pages)")
      return pages
    })

  // Critical memory opens an epoch immediately on a fresh clock. The epoch's
  // newly cold pages are candidates of this same plan, not evidence discovered
  // only by the next pass.
  #expect(events == ["aging", "availability", "step-2-30", "measure"])
  #expect(report.ranAgingEpoch)
  #expect(report.signal == .critical)
  #expect(report.plan.goal == 350)
  #expect(report.plan.assignment(0) == RungAssignment(rung: .compressAnonymous, pages: 30))
  #expect(report.outcome.compressed == 30)
  #expect(report.freePagesAfter == 400)
  #expect(report.escalation == .keepReclaiming)
}

@Test func reclaimPassInheritsUnderproductionInsideTheSameOrderedPass() {
  guard let marks = passWatermarks() else {
    Issue.record("watermark ordering")
    return
  }
  var clock = AgingClock()
  var compressionAsk: UInt64 = 0

  let report = executeReclaimPass(
    clock: &clock, freePages: 50, watermarks: marks,
    availability: { passAvailability(purge: 1, compress: 400) },
    runAgingEpoch: {},
    measureFreePages: { 400 },
    step: { rung, pages in
      if rung == .compressAnonymous { compressionAsk = pages }
      return rung == .purgeVolatile ? 0 : pages
    })

  // The one purgeable page was tried first and produced nothing. Compression
  // is then asked for the whole remaining deficit in the same serialized pass,
  // capped only by its own upper bound, rather than waiting for a replan.
  #expect(compressionAsk == 350)
  #expect(report.outcome.purged == 0)
  #expect(report.outcome.compressed == 350)
  #expect(report.outcome.produced == 350)
}

@Test func measuredReclaimPassStopsAfterAtomicVolatileOvershoot() {
  guard let marks = passWatermarks() else {
    Issue.record("watermark ordering")
    return
  }
  var clock = AgingClock()
  var compressionCalls = 0

  let report = executeMeasuredReclaimPass(
    clock: &clock, freePages: 390, watermarks: marks,
    availability: { passAvailability(purge: 12, compress: 400) },
    runAgingEpoch: {},
    measureFreePages: { 400 },
    step: { rung, pages in
      if rung == .compressAnonymous { compressionCalls += 1 }
      guard rung == .purgeVolatile else {
        return RungStepResult(produced: pages)
      }
      // The assignment is ten pages, but the volatile object that crosses it
      // contains twelve. All of its frames are genuinely gone, so the pass is
      // already above goal and must not spend compression work for nothing.
      return RungStepResult(produced: 12, atomicOvershoot: 2)
    })

  #expect(report.plan.goal == 10)
  #expect(report.outcome.purged == 12)
  #expect(report.outcome.compressed == 0)
  #expect(report.outcome.produced == 12)
  #expect(compressionCalls == 0)
}

@Test func reclaimPassWithNoProductiveRungsDoesNotRemeasureUnchangedMemory() {
  guard let marks = passWatermarks() else {
    Issue.record("watermark ordering")
    return
  }
  var clock = AgingClock()
  var availabilityCalls = 0
  var measurementCalls = 0

  let report = executeReclaimPass(
    clock: &clock, freePages: 50, watermarks: marks,
    availability: {
      availabilityCalls += 1
      return passAvailability()
    },
    runAgingEpoch: {},
    measureFreePages: {
      measurementCalls += 1
      return 50
    },
    step: { _, _ in 0 })

  // The empty post-aging snapshot itself is the exhaustion proof. No mechanism
  // ran, so memory cannot have changed under the caller's serialization and a
  // second measurement or availability snapshot would be pure cost.
  #expect(report.plan.count == 0)
  #expect(report.freePagesAfter == 50)
  #expect(report.escalation == .escalateToJetsam)
  #expect(availabilityCalls == 1)
  #expect(measurementCalls == 0)
}

@Test func reclaimPassRefreshesAvailabilityAfterProductionBeforeJetsam() {
  guard let marks = passWatermarks() else {
    Issue.record("watermark ordering")
    return
  }
  var clock = AgingClock()
  var compressed: UInt64 = 4
  var availabilityCalls = 0

  let report = executeReclaimPass(
    clock: &clock, freePages: 50, watermarks: marks,
    availability: {
      availabilityCalls += 1
      return passAvailability(compress: compressed)
    },
    runAgingEpoch: {},
    measureFreePages: { 50 },
    step: { rung, pages in
      #expect(rung == .compressAnonymous)
      compressed = 0
      return pages
    })

  // The pre-pass snapshot had means, but the bounded pass consumed them all
  // and memory remains critical. Rule 3 is evaluated after that work: the
  // exhausted rungs no longer suppress jetsam.
  #expect(availabilityCalls == 2)
  #expect(report.outcome.compressed == 4)
  #expect(report.freePagesAfter == 50)
  #expect(report.escalation == .escalateToJetsam)
}

@Test func reclaimPassDoesNotJetsamWhileBlockedMeansRemain() {
  guard let marks = passWatermarks() else {
    Issue.record("watermark ordering")
    return
  }
  var clock = AgingClock()
  let compressed: UInt64 = 4

  let report = executeReclaimPass(
    clock: &clock, freePages: 50, watermarks: marks,
    availability: { passAvailability(compress: compressed) },
    runAgingEpoch: {},
    measureFreePages: { 50 },
    step: { _, _ in 0 })

  // A pinned or revocation-blocked candidate produced nothing, but it is
  // still memory the mechanism may reclaim after the blocking state changes.
  // That is not exhaustion, so the pass keeps reclaiming rather than killing.
  #expect(report.outcome.produced == 0)
  #expect(report.escalation == .keepReclaiming)
}

@Test func reclaimPassLeavesIdleMemoryUnmeasuredOutsideAgingCadence() {
  guard let marks = passWatermarks() else {
    Issue.record("watermark ordering")
    return
  }
  var clock = AgingClock()
  _ = clock.advance(freePages: 1000, watermarks: marks)
  var agingCalls = 0
  var availabilityCalls = 0
  var measurementCalls = 0
  var stepCalls = 0

  let report = executeReclaimPass(
    clock: &clock, freePages: 1000, watermarks: marks,
    availability: {
      availabilityCalls += 1
      return passAvailability(compress: 100)
    },
    runAgingEpoch: { agingCalls += 1 },
    measureFreePages: {
      measurementCalls += 1
      return 1000
    },
    step: { _, _ in
      stepCalls += 1
      return 0
    })

  // This is the second comfortable pass of a fresh clock, so no epoch opens.
  // Above target there is no plan; the idle pass does not even snapshot or
  // measure availability merely to prove that it has no work.
  #expect(!report.ranAgingEpoch)
  #expect(report.plan.count == 0)
  #expect(report.outcome.produced == 0)
  #expect(report.freePagesAfter == 1000)
  #expect(report.escalation == .keepReclaiming)
  #expect(agingCalls == 0)
  #expect(availabilityCalls == 0)
  #expect(measurementCalls == 0)
  #expect(stepCalls == 0)
}
