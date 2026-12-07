import TarwinArchAarch64
import Testing

/// AMCGCR_EL0 counter-group decode is exact: the architected group must
/// cover all four architected events, auxiliary counts are preserved rather
/// than clamped, and every reserved bit position refuses the whole register.
@Test func activityMonitorGroupsDecodeIsExactAndFailClosed() throws {
  // QEMU's virt machine AMU statement: four architected counters, sixteen
  // auxiliary counters.
  let groups = try #require(ArmActivityMonitorGroups(rawValue: 4 | (16 << 8)))
  #expect(groups.architectedCount == 4)
  #expect(groups.auxiliaryCount == 16)
  for event in [ArmArchitectedActivityEvent.processorCycles, .constantFrequencyCycles,
    .instructionsRetired, .memoryStallCycles]
  {
    #expect(groups.implements(event))
  }
  #expect(!groups.hasArchitectedCounter(4))
  #expect(groups.hasArchitectedCounter(3))

  // Every bit at or above bit 16 is reserved in AMCGCR_EL0.
  #expect(ArmActivityMonitorGroups(rawValue: 4 | (UInt64(1) << 16)) == nil)
  #expect(ArmActivityMonitorGroups(rawValue: 4 | (UInt64(1) << 63)) == nil)
  // A machine with fewer than the architected four group-zero counters
  // cannot supply the frequency evidence and is refused rather than
  // partially trusted.
  #expect(ArmActivityMonitorGroups(rawValue: 3) == nil)
  #expect(ArmActivityMonitorGroups(rawValue: 0) == nil)
  // More group-zero counters than the architected minimum remain exact
  // evidence; the architected events still occupy indices zero to three.
  let wider = try #require(ArmActivityMonitorGroups(rawValue: 8))
  #expect(wider.implements(.memoryStallCycles))
  #expect(wider.hasArchitectedCounter(7))
}

/// Frequency evidence is the exact widened ratio of delivered processor
/// cycles to constant-frequency reference cycles, including wraparound in
/// either counter and refusal of reference-empty windows.
@Test func frequencyRatioEvidenceIsExactAcrossWraparound() {
  let zero = ArmActivityCounterSample(
    processorCycles: 0, constantFrequencyCycles: 0,
    instructionsRetired: 0, memoryStallCycles: 0)
  // A processor running exactly at reference frequency for a million
  // reference cycles delivers ratio one.
  let atReference = ArmActivityCounterSample(
    processorCycles: 1_000_000, constantFrequencyCycles: 1_000_000,
    instructionsRetired: 500_000, memoryStallCycles: 100_000)
  let ratio = armFrequencyRatioEvidence(from: zero, to: atReference)
  #expect(ratio?.millionths == 1_000_000)
  #expect(ratio?.windowCycles == 1_000_000)

  // Half frequency is exact evidence of halving, not zero and not clipping.
  let half = ArmActivityCounterSample(
    processorCycles: 500_000, constantFrequencyCycles: 1_000_000,
    instructionsRetired: 250_000, memoryStallCycles: 50_000)
  #expect(armFrequencyRatioEvidence(from: zero, to: half)?.millionths == 500_000)

  // A window with no reference cycles is no evidence, never zero frequency.
  #expect(armFrequencyRatioEvidence(from: zero, to: zero) == nil)

  // Counter wraparound is ordinary modulo-2^64 evidence: a sample whose
  // later reading is numerically smaller still yields the exact delta.
  let beforeWrap = ArmActivityCounterSample(
    processorCycles: UInt64.max - 499_999, constantFrequencyCycles: UInt64.max - 999_999,
    instructionsRetired: 0, memoryStallCycles: 0)
  let afterWrap = ArmActivityCounterSample(
    processorCycles: 500_000, constantFrequencyCycles: 1_000_000,
    instructionsRetired: 0, memoryStallCycles: 0)
  // Delivered delta: (2^64 - 500000) -> 500000 is 1_000_000 cycles;
  // reference delta is 2_000_000 cycles, so the ratio is exactly one half.
  let wrapped = armFrequencyRatioEvidence(from: beforeWrap, to: afterWrap)
  #expect(wrapped?.millionths == 500_000)
  #expect(wrapped?.windowCycles == 2_000_000)
}

/// Retired-instruction and memory-stall rates are exact widened evidence of
/// the same windows and refuse the empty denominators that are machine
/// states rather than ratios.
@Test func instructionAndStallRatesRefuseEmptyDenominators() {
  let zero = ArmActivityCounterSample(
    processorCycles: 0, constantFrequencyCycles: 0,
    instructionsRetired: 0, memoryStallCycles: 0)
  let busy = ArmActivityCounterSample(
    processorCycles: 2_000_000, constantFrequencyCycles: 1_000_000,
    instructionsRetired: 1_000_000, memoryStallCycles: 500_000)
  // One instruction per reference cycle and a quarter of delivered cycles
  // stalled.
  #expect(armRetiredInstructionRate(from: zero, to: busy) == 1_000_000)
  #expect(armMemoryStallShare(from: zero, to: busy) == 250_000)
  // No reference time: no rate evidence at all.
  #expect(armRetiredInstructionRate(from: zero, to: zero) == nil)
  // No delivered cycles: the stall share of nothing is not zero, it is
  // stopped-counter or fully-idle evidence the composition must read itself.
  #expect(armMemoryStallShare(from: zero, to: zero) == nil)
}

/// Ratio arithmetic never saturates or truncates: windows whose widened
/// product cannot be represented are refused rather than clipped into a
/// falsely low delivery ratio.
@Test func frequencyRatioRefusesUnrepresentableWindows() {
  let zero = ArmActivityCounterSample(
    processorCycles: 0, constantFrequencyCycles: 0,
    instructionsRetired: 0, memoryStallCycles: 0)
  // A delivered cycle count near 2^54 overflows the times-one-million
  // widening; the evidence is refused rather than clipped.
  let huge = ArmActivityCounterSample(
    processorCycles: UInt64.max / 1_000_000 + 2, constantFrequencyCycles: 1_000_000,
    instructionsRetired: 0, memoryStallCycles: 0)
  #expect(armFrequencyRatioEvidence(from: zero, to: huge) == nil)
  // Just below the boundary the exact ratio is still produced.
  let largest = ArmActivityCounterSample(
    processorCycles: UInt64.max / 1_000_000 - 1, constantFrequencyCycles: 1_000,
    instructionsRetired: 0, memoryStallCycles: 0)
  #expect(armFrequencyRatioEvidence(from: zero, to: largest) != nil)
}

/// Ratio evaluation cost is constant per window and independent of the
/// machine's processor count or the number of windows already consumed.
@Test func frequencyRatioEvaluationScaleIsConstant() {
  var samples: [ArmActivityCounterSample] = []
  for index in 0..<4096 {
    samples.append(
      ArmActivityCounterSample(
        processorCycles: UInt64(index) * 1_000_000,
        constantFrequencyCycles: UInt64(index) * 1_000_000,
        instructionsRetired: UInt64(index) * 500_000,
        memoryStallCycles: UInt64(index) * 100_000))
  }
  let clock = ContinuousClock()
  var total: UInt64 = 0
  let elapsed = clock.measure {
    for index in 1..<4096 {
      if let ratio = armFrequencyRatioEvidence(from: samples[index - 1], to: samples[index]) {
        total &+= ratio.millionths
      }
    }
  }
  #expect(total == UInt64(4095) * 1_000_000)
  print("AMU ratio evidence: 4,095 windows evaluated in \(elapsed)")
  #expect(elapsed < .seconds(5))
}

/// Processor feature decode admits exactly the two architected AMU
/// encodings of ID_AA64PFR0 and no reserved one.
@Test func processorFeaturesDecodeActivityMonitorsExactly() throws {
  var v = [UInt64](repeating: 0, count: 17)
  v[1] |= 2 << 44  // FEAT_AMUv1p1
  let v1p1 = try #require(v.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(v1p1.optionalFeatures.contains(.activityMonitors))

  // Encoding one (FEAT_AMUv1) is the same admitted capability.
  v[1] &= ~(UInt64(0xf) << 44)
  v[1] |= 1 << 44
  let v1 = try #require(v.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(v1.optionalFeatures.contains(.activityMonitors))

  // Reserved encodings are never evidence a counter exists.
  v[1] &= ~(UInt64(0xf) << 44)
  v[1] |= 3 << 44
  let reserved = try #require(v.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(!reserved.optionalFeatures.contains(.activityMonitors))
  v[1] &= ~(UInt64(0xf) << 44)
  let absent = try #require(v.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(!absent.optionalFeatures.contains(.activityMonitors))
}
