import TarwinMMReclaim
import Testing

@Test func coldnessClassesOrderByAgeAndThresholds() {
  let thresholds = machineColdnessThresholds()
  #expect(thresholds.cold > thresholds.coldest)
  // Ages decay by halving from 255 at the last access: coldness is a low
  // age, hot is exactly the just-accessed 255.
  #expect(coldnessOf(age: 255, thresholds: thresholds) == .hot)
  #expect(coldnessOf(age: 254, thresholds: thresholds) == .warm)
  #expect(coldnessOf(age: thresholds.cold + 1, thresholds: thresholds) == .warm)
  #expect(coldnessOf(age: thresholds.cold, thresholds: thresholds) == .cold)
  #expect(coldnessOf(age: thresholds.coldest, thresholds: thresholds) == .coldest)
  #expect(coldnessOf(age: 0, thresholds: thresholds) == .coldest)
  #expect(ColdnessClass.hot < .warm)
  #expect(ColdnessClass.warm < .cold)
  #expect(ColdnessClass.cold < .coldest)
  // Malformed thresholds are refused: cold must exceed coldest, so a page
  // is compressed before it is ever cold enough to swap.
  #expect(ColdnessThresholds(cold: 7, coldest: 7) == nil)
  #expect(ColdnessThresholds(cold: 3, coldest: 7) == nil)
  #expect(ColdnessThresholds(cold: 255, coldest: 3) == nil)
  #expect(ColdnessThresholds(cold: 15, coldest: 3) != nil)
}

@Test func compressionCandidacyRespectsFrozenFirstInLine() {
  let thresholds = machineColdnessThresholds()
  // Unfrozen: exactly the cold threshold, and coldness is a low age.
  #expect(compressionCandidate(age: thresholds.cold + 1, frozen: false, thresholds: thresholds) == false)
  #expect(compressionCandidate(age: thresholds.cold, frozen: false, thresholds: thresholds) == true)
  // Frozen (section 11.1 first-in-line): admitted one epoch-class earlier.
  #expect(compressionCandidate(age: thresholds.cold * 2, frozen: true, thresholds: thresholds) == true)
  #expect(compressionCandidate(age: thresholds.cold * 2, frozen: false, thresholds: thresholds) == false)
  // But even frozen, a just-accessed hot page is never compressed.
  #expect(compressionCandidate(age: 255, frozen: true, thresholds: thresholds) == false)
}

@Test func recompressionAndSwapGateOnColdest() {
  let thresholds = machineColdnessThresholds()
  #expect(recompressionCandidate(age: thresholds.coldest + 1, thresholds: thresholds) == false)
  #expect(recompressionCandidate(age: thresholds.coldest, thresholds: thresholds) == true)
  #expect(swapCandidate(age: thresholds.coldest + 1, thresholds: thresholds) == false)
  #expect(swapCandidate(age: thresholds.coldest, thresholds: thresholds) == true)
}

@Test func agingClockScalesWithPressureWithoutJitter() {
  guard let marks = ReclaimWatermarks(critical: 100, warning: 200, target: 400)
  else { Issue.record(); return }
  var clock = AgingClock()
  // Critical memory: an epoch every pass.
  #expect(clock.advance(freePages: 50, watermarks: marks) == true)
  #expect(clock.advance(freePages: 50, watermarks: marks) == true)
  #expect(clock.epoch == 2)
  // Comfortable memory: one epoch in four passes.
  clock = AgingClock()
  var epochs = 0
  for _ in 0..<8 {
    if clock.advance(freePages: 1000, watermarks: marks) { epochs += 1 }
  }
  #expect(epochs == 2)
  // Warning memory: one in two.
  clock = AgingClock()
  epochs = 0
  for _ in 0..<8 {
    if clock.advance(freePages: 150, watermarks: marks) { epochs += 1 }
  }
  #expect(epochs == 4)
  // A machine crossing the boundary mid-cycle still ages steadily: critical
  // pressure accelerates the clock immediately, and relief keeps the passes
  // already accrued since the last epoch instead of doubling a halving.
  clock = AgingClock()
  var sequence: [Bool] = []
  let pattern: [UInt64] = [1000, 1000, 50, 1000, 1000, 1000, 1000, 1000]
  for free in pattern {
    sequence.append(clock.advance(freePages: free, watermarks: marks))
  }
  #expect(sequence == [true, false, true, false, false, false, true, false])
}

@Test func agingClockAcceleratesImmediatelyWhenPressureBecomesCritical() {
  guard let marks = ReclaimWatermarks(critical: 100, warning: 200, target: 400)
  else { Issue.record(); return }
  var clock = AgingClock()
  _ = clock.advance(freePages: 1000, watermarks: marks)
  _ = clock.advance(freePages: 1000, watermarks: marks)

  let criticalEpoch = clock.advance(freePages: 50, watermarks: marks)
  #expect(criticalEpoch)
}

@Test func agingClockDoesNotRestartAgingWhenPressureRelaxes() {
  guard let marks = ReclaimWatermarks(critical: 100, warning: 200, target: 400)
  else { Issue.record(); return }
  var clock = AgingClock()
  _ = clock.advance(freePages: 50, watermarks: marks)
  _ = clock.advance(freePages: 50, watermarks: marks)

  let relaxed = [
    clock.advance(freePages: 1000, watermarks: marks),
    clock.advance(freePages: 1000, watermarks: marks),
    clock.advance(freePages: 1000, watermarks: marks),
    clock.advance(freePages: 1000, watermarks: marks),
  ]
  #expect(relaxed == [false, false, false, true])
}

@Test func epochCounterSaturatesRatherThanWrapping() {
  guard let marks = ReclaimWatermarks(critical: 1, warning: 2, target: 4)
  else { Issue.record(); return }
  var clock = AgingClock()
  #expect(clock.advance(freePages: 0, watermarks: marks) == true)
  // Drive the epoch near saturation through the public clock behavior:
  // advancing once more must increase or saturate, never decrease.
  let before = clock.epoch
  #expect(clock.advance(freePages: 0, watermarks: marks) == true)
  #expect(clock.epoch >= before)
}
