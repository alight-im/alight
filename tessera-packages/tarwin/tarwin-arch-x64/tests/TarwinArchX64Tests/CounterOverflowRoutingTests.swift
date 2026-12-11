import Testing

@testable import TarwinArchX64

private struct OverflowRegisterMachine: X64PerformanceRegisters {
  var values: [UInt32: UInt64] = [:]
  var droppedWrites: Set<UInt32> = []

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    values[number] ?? 0
  }

  mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
    guard !droppedWrites.contains(number) else { return }
    values[number] = value
    if number >= X64PerformanceCounterMSR.intelFullWidthCounter0,
      number < X64PerformanceCounterMSR.intelFullWidthCounter0 + 32
    {
      values[X64PerformanceCounterMSR.intelCounter0 + number - X64PerformanceCounterMSR.intelFullWidthCounter0] = value
    }
  }
}

private func overflowIntelEvidence(
  count: UInt32 = 4,
  width: UInt32 = 48,
  fixedCount: UInt32 = 3,
  fixedWidth: UInt32 = 48,
  fullWidthWrites: Bool = true
) -> X64PerformanceCounterMachineEvidence {
  X64PerformanceCounterMachineEvidence(
    evidence: X64InstructionMeterEvidence(
      vendor: .intel,
      leafAEAX: 2 | count << 8 | width << 16 | 8 << 24,
      leafAEBX: 0,
      leafAECX: 0,
      leafAEDX: fixedCount | fixedWidth << 5),
    fullWidthWrites: fullWidthWrites)
}

private func overflowAMDEvidence(
  global: Bool = false,
  count: UInt32 = 4
) -> X64PerformanceCounterMachineEvidence {
  X64PerformanceCounterMachineEvidence(
    evidence: X64InstructionMeterEvidence(
      vendor: .amd,
      extendedFeaturesECX: 0,
      performanceMonitorV2EAX: global ? 1 : 0,
      performanceMonitorV2EBX: count),
    amdFamily: global ? 0x19 : 0x17)
}

private func branchSession(
  evidence: X64PerformanceCounterMachineEvidence,
  slot: UInt8,
  period: UInt64 = 4096
) -> X64PerformanceCounterSession? {
  guard let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot) else { return nil }
  return X64PerformanceCounterSession(
    shape: shape, event: .branches, scope: .system, mode: .sampling(period: period))
}

private func branchCountingSession(
  evidence: X64PerformanceCounterMachineEvidence,
  slot: UInt8
) -> X64PerformanceCounterSession? {
  guard let shape = X64PerformanceCounterShape(evidence: evidence, slot: slot) else { return nil }
  return X64PerformanceCounterSession(
    shape: shape, event: .branches, scope: .system, mode: .counting)
}

@Test func x64CounterOverflowOwnershipKeepsExactDisjointSlotNamespace() {
  var ownership = X64CounterOverflowOwnership()
  #expect(ownership.owner(ofSlot: 0) == .unowned)
  #expect(ownership.owner(ofSlot: 35) == nil)
  let hardLockupReserved = ownership.reserveHardLockup(33)
  let secondHardLockupReserved = ownership.reserveHardLockup(0)
  let meterReserved = ownership.reserveInstructionMeter(32)
  let secondMeterReserved = ownership.reserveInstructionMeter(1)
  let meterProfilingConflict = ownership.acquireProfiling(32)
  let hardLockupProfilingConflict = ownership.acquireProfiling(33)
  let profilingZeroAcquired = ownership.acquireProfiling(0)
  let profilingTwoAcquired = ownership.acquireProfiling(2)
  let duplicateProfilingAcquired = ownership.acquireProfiling(2)
  #expect(hardLockupReserved)
  #expect(!secondHardLockupReserved)
  #expect(meterReserved)
  #expect(!secondMeterReserved)
  #expect(!meterProfilingConflict)
  #expect(!hardLockupProfilingConflict)
  #expect(profilingZeroAcquired)
  #expect(profilingTwoAcquired)
  #expect(!duplicateProfilingAcquired)
  #expect(ownership.owner(ofSlot: 33) == .hardLockup)
  #expect(ownership.owner(ofSlot: 32) == .instructionMeter)
  #expect(ownership.owner(ofSlot: 0) == .profiling)
  #expect(ownership.ownedMask == (UInt64(1) << 33) | (UInt64(1) << 32) | 1 | 4)
  let hardLockupReleased = ownership.releaseProfiling(33)
  let profilingZeroReleased = ownership.releaseProfiling(0)
  #expect(!hardLockupReleased)
  #expect(profilingZeroReleased)
  #expect(ownership.owner(ofSlot: 0) == .unowned)

  #expect(
    X64CounterOverflowOwnership(
      hardLockupSlot: 34, instructionMeterSlot: 32, profilingMask: 1) != nil)
  #expect(
    X64CounterOverflowOwnership(
      hardLockupSlot: 0, instructionMeterSlot: 1, profilingMask: 1) == nil)
  #expect(
    X64CounterOverflowOwnership(profilingMask: UInt64(1) << 35) == nil)
}

@Test func x64CounterOverflowMaskIteratorConsumesOnlyNamespaceBitsInOrder() {
  var iterator = X64CounterOverflowMaskIterator(
    mask: 1 | (UInt64(1) << 2) | (UInt64(1) << 34) | (UInt64(1) << 35))
  let first = iterator.next()
  let second = iterator.next()
  #expect(first == 0)
  #expect(second == 2)
  #expect(iterator.remainingMask == UInt64(1) << 34)
  let third = iterator.next()
  let end = iterator.next()
  #expect(third == 34)
  #expect(end == nil)
  #expect(iterator.remainingMask == 0)
}

@Test func x64CounterOverflowRouteAttributesOwnersWithoutConsumingForeignEvidence() {
  let evidence = overflowIntelEvidence(count: 4, fixedCount: 3)
  let ownership = X64CounterOverflowOwnership(
    hardLockupSlot: 33,
    instructionMeterSlot: 32,
    profilingMask: 1 | 4)
  guard let ownership else {
    Issue.record("ownership construction failed")
    return
  }

  let hardAndProfiling = x64CounterOverflowRoute(
    interruptPending: true,
    counterOverflowWord: (UInt64(1) << 33) | 1,
    evidence: evidence,
    ownership: ownership)
  guard case .hardLockupFirst(let attribution) = hardAndProfiling else {
    Issue.record("expected hard-lockup-first route")
    return
  }
  #expect(attribution.hardLockup)
  #expect(attribution.profilingMask == 1)
  #expect(attribution.profilingDrainRequired)

  let profiling = x64CounterOverflowRoute(
    interruptPending: true,
    counterOverflowWord: 4,
    evidence: evidence,
    ownership: ownership)
  guard case .profiling(let profilingAttribution) = profiling else {
    Issue.record("expected profiling route")
    return
  }
  #expect(profilingAttribution.overflowMask == 4)
  #expect(!profilingAttribution.machineEvidenceRequiresDiagnosis)

  let meterOnly = x64CounterOverflowRoute(
    interruptPending: true,
    counterOverflowWord: UInt64(1) << 32,
    evidence: evidence,
    ownership: ownership)
  guard case .machineFault(let meterAttribution) = meterOnly else {
    Issue.record("expected machine-fault route")
    return
  }
  #expect(meterAttribution.instructionMeterMask == UInt64(1) << 32)

  let malformed = x64CounterOverflowRoute(
    interruptPending: true,
    counterOverflowWord: UInt64(1) << 5,
    evidence: evidence,
    ownership: ownership)
  #expect(malformed == .malformedOverflowWord(UInt64(1) << 5))

  #expect(
    x64CounterOverflowRoute(
      interruptPending: true, counterOverflowWord: 0,
      evidence: evidence, ownership: ownership) == .spurious)
  guard case .quiescent(let quiescent) = x64CounterOverflowRoute(
    interruptPending: false,
    counterOverflowWord: 1,
    evidence: evidence,
    ownership: ownership)
  else {
    Issue.record("expected quiescent route")
    return
  }
  #expect(quiescent.overflowMask == 1)
}

@Test func x64LegacyAMDOverflowClassifierRefusesInventedBitmap() {
  let evidence = overflowAMDEvidence(global: false)
  let route = x64CounterOverflowRoute(
    interruptPending: true,
    counterOverflowWord: 0,
    evidence: evidence,
    ownership: X64CounterOverflowOwnership())
  #expect(route == .malformedOverflowWord(0))
}

@Test func x64PerformanceInterruptRouteProgramsOnlyValidSharedEntryShape() {
  #expect(X64PerformanceInterruptRoute(delivery: .fixedVector(31)) == nil)
  #expect(X64PerformanceInterruptRoute(delivery: .fixedVector(252)) == nil)
  guard let fixed = X64PerformanceInterruptRoute(delivery: .fixedVector(48)),
    let nmi = X64PerformanceInterruptRoute(delivery: .nonMaskable)
  else {
    Issue.record("valid route construction failed")
    return
  }

  var machine = OverflowRegisterMachine()
  let installedRoute = fixed.installMasked(&machine)
  #expect(installedRoute)
  let installed = machine.values[X64X2APICMSR.lvtPerformance] ?? 0
  #expect(installed & (UInt64(1) << 16) != 0)
  #expect(installed & 0xff == 48)
  #expect(fixed.origin(vector: 48, lvtEntry: installed) == .owned)
  #expect(fixed.origin(vector: 49, lvtEntry: installed) == .foreignInterrupt)
  #expect(fixed.origin(vector: 48, lvtEntry: nmi.entry(masked: true)) == .deliveryMismatch)
  #expect(nmi.entry(masked: false) & 0xff == 0)
  #expect(nmi.entry(masked: false) & (UInt64(4) << 8) != 0)

  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = 1
  let start = fixed.beginService(
    vector: 48,
    evidence: overflowIntelEvidence(),
    registers: &machine)
  #expect(start == .pending(1))
  let masked = machine.values[X64X2APICMSR.lvtPerformance] ?? 0
  #expect(masked & (UInt64(1) << 16) != 0)
  let reenabled = fixed.finishService(reenable: true, registers: &machine)
  #expect(reenabled)
  let unmasked = machine.values[X64X2APICMSR.lvtPerformance] ?? 0
  #expect(unmasked & (UInt64(1) << 16) == 0)
  let maskedFinish = fixed.finishService(reenable: false, registers: &machine)
  #expect(maskedFinish)

  machine.values[X64X2APICMSR.lvtPerformance] = 0
  #expect(
    fixed.beginService(
      vector: 48, evidence: overflowIntelEvidence(), registers: &machine) == .deliveryMismatch)
  machine.values[X64X2APICMSR.lvtPerformance] = fixed.entry(masked: true)
  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = 0
  #expect(
    fixed.beginService(
      vector: 48, evidence: overflowIntelEvidence(), registers: &machine) == .quiescent)
}

@Test func x64CounterOverflowRouterOwnsLifecycleAndExactBitmapService() throws {
  let evidence = overflowIntelEvidence(count: 4)
  guard let session = branchSession(evidence: evidence, slot: 0),
    var foreignSession = branchSession(evidence: evidence, slot: 1)
  else {
    Issue.record("session construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installedZero = router.install(session)
  let duplicateInstall = router.install(session)
  #expect(installedZero)
  #expect(!duplicateInstall)
  #expect(router.contains(slot: 0))
  #expect(router.registeredCounters == 1)

  var machine = OverflowRegisterMachine()
  let armedZero = router.arm(slot: 0, registers: &machine)
  let runningRemoval = router.removeStopped(slot: 0)
  #expect(armedZero)
  #expect(router.session(slot: 0)?.running == true)
  #expect(runningRemoval == .running)

  // Program one foreign registration separately. It is not installed in the
  // router, so bit two must remain unowned even if hardware control happens
  // to be valid for its independent owner.
  var foreignMachine = OverflowRegisterMachine()
  let foreignArmed = foreignSession.arm(&foreignMachine)
  #expect(foreignArmed)
  _ = foreignMachine

  let summary = router.serviceOverflows(pendingOverflows: 1 | 2, registers: &machine)
  #expect(summary.pendingBits == 3)
  #expect(summary.restartedBits == 1)
  #expect(summary.unownedOverflowBits == 2)
  #expect(summary.foreignSessionBits == 0)
  #expect(summary.restartFailedBits == 0)
  #expect(router.session(slot: 0)?.overflows == 1)

  let stoppedZero = router.stop(slot: 0, registers: &machine)
  #expect(stoppedZero != nil)
  guard case .removed(let removed) = router.removeStopped(slot: 0) else {
    Issue.record("stopped removal failed")
    return
  }
  #expect(removed.shape.slot == 0)
  #expect(router.registeredCounters == 0)
  let absentRemoval = router.removeStopped(slot: 0)
  #expect(absentRemoval == .absent)
}

@Test func x64CounterOverflowRouterInfersOnlyRegisteredLegacyAMDCounters() throws {
  let evidence = overflowAMDEvidence(global: false, count: 4)
  guard let zero = branchSession(evidence: evidence, slot: 0, period: 2048),
    let one = branchSession(evidence: evidence, slot: 1, period: 2048)
  else {
    Issue.record("legacy AMD sessions missing")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installedLegacyZero = router.install(zero)
  let installedLegacyOne = router.install(one)
  #expect(installedLegacyZero)
  #expect(installedLegacyOne)
  var machine = OverflowRegisterMachine()
  let armedLegacyZero = router.arm(slot: 0, registers: &machine)
  let armedLegacyOne = router.arm(slot: 1, registers: &machine)
  #expect(armedLegacyZero)
  #expect(armedLegacyOne)

  // Slot zero is lower-half overflow evidence; slot one remains in the upper
  // half. A foreign slot-two low value is irrelevant because it is not a
  // registered counter and therefore has no signed-load invariant.
  machine.values[X64PerformanceCounterMSR.amdLegacyCounter0] = 0
  machine.values[X64PerformanceCounterMSR.amdLegacyCounter0 + 1] = UInt64(1) << 47
  machine.values[X64PerformanceCounterMSR.amdLegacyCounter0 + 2] = 0
  let summary = router.serviceAMDInferredOverflows(&machine)
  #expect(summary.pendingBits == 1)
  #expect(summary.restartedBits == 1)
  #expect(summary.unownedOverflowBits == 0)
  #expect(summary.foreignSessionBits == 0)
  #expect(router.session(slot: 0)?.overflows == 1)
  #expect(router.session(slot: 1)?.overflows == 0)
}

private func sampleUser(_ offset: UInt64) -> UInt64 { 0x1_0000_0000 + offset }

private struct SampleChainMemory: X64CallChainMemory {
  var words: [UInt64: UInt64]

  mutating func readWord(at address: UInt64) -> UInt64? {
    words[address]
  }
}

private struct SampleSink: X64PerformanceCounterOverflowSampleSink {
  var samples: [X64PerformanceSampleEvidence] = []
  var capacity: Int = 4

  mutating func consumeOverflowSample(_ sample: X64PerformanceSampleEvidence) -> Bool {
    guard samples.count < capacity else { return false }
    samples.append(sample)
    return true
  }
}

private func withUserSampleFrame(
  rip: UInt64,
  rbp: UInt64,
  shadowStackPointer: UInt64,
  _ body: (borrowing X64TrapFrame) -> Void
) {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize,
    alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard let frame = X64TrapFrame(bytes: storage) else {
    Issue.record("sample frame construction failed")
    return
  }
  storage.baseAddress!.storeBytes(of: rip, toByteOffset: X64TrapLayout.rip, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: rbp, toByteOffset: X64TrapLayout.rbp, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: UInt64(1), toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)
  storage.baseAddress!.storeBytes(
    of: shadowStackPointer, toByteOffset: X64TrapLayout.userSSP, as: UInt64.self)
  body(frame)
}

@Test func x64OverflowSampleCapturePairsExactFrameAndShadowEvidence() throws {
  let evidence = overflowIntelEvidence(count: 4)
  guard let session = branchSession(evidence: evidence, slot: 0) else {
    Issue.record("sample session construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installedSampleSession = router.install(session)
  #expect(installedSampleSession)
  var machine = OverflowRegisterMachine()
  let armedSampleSession = router.arm(slot: 0, registers: &machine)
  #expect(armedSampleSession)

  let bounds = try #require(
    X64FrameChainBounds(
      lowerBound: sampleUser(0x1000), upperBound: sampleUser(0x5000), space: .user))
  guard let frameWalker = X64FramePointerCallChainWalker(
    bounds: bounds, depth: 8, space: .user),
    let shadowWalker = X64UserShadowChainWalker(end: sampleUser(0x4ff8), depth: 8)
  else {
    Issue.record("walker construction failed")
    return
  }
  var frameMemory = SampleChainMemory(words: [
    sampleUser(0x1100): sampleUser(0x1200), sampleUser(0x1108): sampleUser(0x31),
    sampleUser(0x1200): 0, sampleUser(0x1208): sampleUser(0x71),
  ])
  var shadowMemory = SampleChainMemory(words: [
    sampleUser(0x4fe8): sampleUser(0x31),
    sampleUser(0x4ff0): sampleUser(0x71),
  ])
  var sink = SampleSink()

  withUserSampleFrame(
    rip: sampleUser(0x200),
    rbp: sampleUser(0x1100),
    shadowStackPointer: sampleUser(0x4fe8)
  ) { frame in
    let summary = router.serviceOverflowSamplesWithShadow(
      pendingOverflows: 1,
      registers: &machine,
      frame: frame,
      walker: frameWalker,
      memory: &frameMemory,
      shadowWalker: shadowWalker,
      shadowMemory: &shadowMemory,
      sink: &sink)
    #expect(summary.restartedBits == 1)
    #expect(summary.acceptedSampleBits == 1)
    #expect(summary.lostSampleBits == 0)
  }

  #expect(sink.samples.count == 1)
  guard let sample = sink.samples.first else { return }
  #expect(sample.counterSlot == 0)
  #expect(sample.event == .branches)
  #expect(sample.scope == .system)
  #expect(sample.sampleOrdinal == 1)
  #expect(sample.frameCallChain.count == 3)
  #expect(sample.frameCallChain[0] == sampleUser(0x200))
  #expect(sample.frameCallChain[1] == sampleUser(0x31))
  #expect(sample.frameCallChain[2] == sampleUser(0x71))
  #expect(sample.frameCallChain.termination == .completed)
  #expect(sample.shadowCallChain?.count == 2)
  #expect(sample.shadowCallChain?[0] == sampleUser(0x31))
  #expect(sample.shadowCallChain?[1] == sampleUser(0x71))
  #expect(sample.shadowCallChain?.termination == .completed)
}

@Test func x64OverflowSampleSinkRefusalAndBrokenFrameAreExactLossEvidence() throws {
  let evidence = overflowIntelEvidence(count: 4)
  guard let first = branchSession(evidence: evidence, slot: 0),
    let second = branchSession(evidence: evidence, slot: 1)
  else {
    Issue.record("loss-test sessions missing")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installedFirst = router.install(first)
  let installedSecond = router.install(second)
  #expect(installedFirst)
  #expect(installedSecond)
  var machine = OverflowRegisterMachine()
  let armedFirst = router.arm(slot: 0, registers: &machine)
  let armedSecond = router.arm(slot: 1, registers: &machine)
  #expect(armedFirst)
  #expect(armedSecond)

  let bounds = try #require(
    X64FrameChainBounds(
      lowerBound: sampleUser(0x1000), upperBound: sampleUser(0x5000), space: .user))
  guard let walker = X64FramePointerCallChainWalker(bounds: bounds, depth: 8, space: .user)
  else {
    Issue.record("loss-test walker missing")
    return
  }
  var memory = SampleChainMemory(words: [:])
  var sink = SampleSink(capacity: 1)

  withUserSampleFrame(
    rip: sampleUser(0x200), rbp: sampleUser(0x1100), shadowStackPointer: 0
  ) { frame in
    let summary = router.serviceOverflowSamples(
      pendingOverflows: 1 | 2,
      registers: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    #expect(summary.restartedBits == 3)
    // Slot zero produces seed-only evidence and fills the one-entry sink;
    // slot one's sample is then explicit loss. Both counters still restart.
    #expect(summary.acceptedSampleBits == 1)
    #expect(summary.lostSampleBits == 2)
  }
  #expect(sink.samples.count == 1)
  #expect(sink.samples[0].frameCallChain.count == 1)
  #expect(sink.samples[0].frameCallChain.termination == .unreadableMemory)
}

private func sharedLockupSource() -> X64HardLockupSource? {
  let leafAEAX: UInt32 = 2 | 8 << 8 | 48 << 16 | 7 << 24
  let leafAEDX: UInt32 = 3 | 48 << 5
  guard let counter = X64LockupCounter(
    vendor: .intel,
    leafA: (eax: leafAEAX, ebx: 0, ecx: 0, edx: leafAEDX))
  else { return nil }
  return X64HardLockupSource(counter: counter, period: 1024)
}

@Test func x64SharedExplicitOverflowServiceOrdersWatchdogBeforeProfilingAndReopensOnce() {
  let evidence = overflowIntelEvidence(count: 4, fixedCount: 3)
  guard let session = branchCountingSession(evidence: evidence, slot: 0),
    let hardLockup = sharedLockupSource(),
    let route = X64PerformanceInterruptRoute(delivery: .nonMaskable),
    let ownership = X64CounterOverflowOwnership(
      hardLockupSlot: hardLockup.counter.slot, profilingMask: 1)
  else {
    Issue.record("shared-service construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installed = router.install(session)
  #expect(installed)
  var machine = OverflowRegisterMachine()
  let profilingArmed = router.arm(slot: 0, registers: &machine)
  let watchdogArmed = hardLockup.arm(&machine)
  #expect(profilingArmed)
  #expect(watchdogArmed)
  let installedRoute = route.installMasked(&machine)
  #expect(installedRoute)

  let watchdogBit = UInt64(1) << 34
  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = watchdogBit | 1
  let result = route.serviceExplicitOverflow(
    vector: 2,
    evidence: evidence,
    ownership: ownership,
    counterRouter: &router,
    hardLockup: hardLockup,
    registers: &machine)
  guard case .completed(let summary) = result else {
    Issue.record("shared overflow service did not complete")
    return
  }
  #expect(summary.pendingBits == watchdogBit | 1)
  #expect(summary.hardLockupClaimed == true)
  #expect(!summary.unattributableHardLockup)
  #expect(summary.counterSummary.restartedBits == 1)
  #expect(summary.counterSummary.unownedOverflowBits == 0)
  #expect(summary.machineEvidenceBits == 0)
  #expect(summary.reenableRequested)
  let finalEntry = machine.values[X64X2APICMSR.lvtPerformance] ?? 0
  #expect(finalEntry & (UInt64(1) << 16) == 0)
  #expect(finalEntry == X64HardLockupSource.performanceEntry)
}

@Test func x64SharedExplicitOverflowServiceFailsClosedForForeignAndLifetimeOverlap() {
  let evidence = overflowIntelEvidence(count: 4, fixedCount: 3)
  guard let session = branchCountingSession(evidence: evidence, slot: 0),
    let route = X64PerformanceInterruptRoute(delivery: .fixedVector(48)),
    let ownership = X64CounterOverflowOwnership(profilingMask: 1)
  else {
    Issue.record("foreign shared-service construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installed = router.install(session)
  #expect(installed)
  var machine = OverflowRegisterMachine()
  let armed = router.arm(slot: 0, registers: &machine)
  #expect(armed)
  let installedRoute = route.installMasked(&machine)
  #expect(installedRoute)

  // Bit two is implemented but has no owner. The profiling bit is still
  // serviced, yet the line remains masked because foreign overflow evidence
  // can never be consumed safely.
  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = 1 | 4
  let foreignResult = route.serviceExplicitOverflow(
    vector: 48,
    evidence: evidence,
    ownership: ownership,
    counterRouter: &router,
    hardLockup: nil,
    registers: &machine)
  guard case .foreignSource(let foreignSummary) = foreignResult else {
    Issue.record("foreign overflow did not fail closed")
    return
  }
  #expect(foreignSummary.counterSummary.restartedBits == 1)
  #expect(foreignSummary.machineEvidenceBits == 4)
  #expect(!foreignSummary.reenableRequested)
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) != 0)

  guard let overlappingOwnership = X64CounterOverflowOwnership(
    hardLockupSlot: 0, profilingMask: 0)
  else {
    Issue.record("overlapping ownership construction failed")
    return
  }
  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = 1
  let overlapResult = route.serviceExplicitOverflow(
    vector: 48,
    evidence: evidence,
    ownership: overlappingOwnership,
    counterRouter: &router,
    hardLockup: nil,
    registers: &machine)
  #expect(overlapResult == .ownershipConflict)
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) != 0)

  guard let watchdogOwnership = X64CounterOverflowOwnership(
    hardLockupSlot: 34, profilingMask: 1)
  else {
    Issue.record("watchdog ownership construction failed")
    return
  }
  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = 1
  let overflowsBeforeDeliveryConflict = router.session(slot: 0)?.overflows
  let deliveryResult = route.serviceExplicitOverflow(
    vector: 48,
    evidence: evidence,
    ownership: watchdogOwnership,
    counterRouter: &router,
    hardLockup: nil,
    registers: &machine)
  #expect(deliveryResult == .hardLockupDeliveryConflict)
  #expect(router.session(slot: 0)?.overflows == overflowsBeforeDeliveryConflict)
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) != 0)
}

@Test func x64SharedExplicitOverflowServiceRequiresAndThenCapturesSamplingEvidence() throws {
  let evidence = overflowIntelEvidence(count: 4)
  guard let session = branchSession(evidence: evidence, slot: 0),
    let route = X64PerformanceInterruptRoute(delivery: .fixedVector(48)),
    let ownership = X64CounterOverflowOwnership(profilingMask: 1)
  else {
    Issue.record("shared sampling construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installed = router.install(session)
  #expect(installed)
  var machine = OverflowRegisterMachine()
  let armed = router.arm(slot: 0, registers: &machine)
  #expect(armed)
  let installedRoute = route.installMasked(&machine)
  #expect(installedRoute)
  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = 1

  let noCapture = route.serviceExplicitOverflow(
    vector: 48,
    evidence: evidence,
    ownership: ownership,
    counterRouter: &router,
    hardLockup: nil,
    registers: &machine)
  #expect(noCapture == .sampleCaptureRequired(1))
  #expect(router.session(slot: 0)?.overflows == 0)
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) != 0)

  let bounds = try #require(
    X64FrameChainBounds(
      lowerBound: sampleUser(0x1000), upperBound: sampleUser(0x5000), space: .user))
  guard let walker = X64FramePointerCallChainWalker(bounds: bounds, depth: 8, space: .user)
  else {
    Issue.record("shared sampling walker missing")
    return
  }
  var memory = SampleChainMemory(words: [sampleUser(0x1100): 0, sampleUser(0x1108): sampleUser(0x31)])
  var sink = SampleSink()

  withUserSampleFrame(
    rip: sampleUser(0x200), rbp: sampleUser(0x1100), shadowStackPointer: 0
  ) { frame in
    let sampled = route.serviceExplicitOverflowSamples(
      vector: 48,
      evidence: evidence,
      ownership: ownership,
      counterRouter: &router,
      hardLockup: nil,
      registers: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    guard case .completed(let summary) = sampled else {
      Issue.record("shared sampling service did not complete")
      return
    }
    #expect(summary.counterSummary.acceptedSampleBits == 1)
    #expect(summary.counterSummary.lostSampleBits == 0)
    #expect(summary.reenableRequested)
  }
  #expect(router.session(slot: 0)?.overflows == 1)
  #expect(sink.samples.count == 1)
  #expect(sink.samples.first?.frameCallChain.count == 2)
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) == 0)
}

@Test func x64SharedExplicitOverflowServiceCapturesShadowCorroboration() throws {
  let evidence = overflowIntelEvidence(count: 4)
  guard let session = branchSession(evidence: evidence, slot: 0),
    let route = X64PerformanceInterruptRoute(delivery: .fixedVector(48)),
    let ownership = X64CounterOverflowOwnership(profilingMask: 1)
  else {
    Issue.record("shared shadow construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installed = router.install(session)
  #expect(installed)
  var machine = OverflowRegisterMachine()
  let armed = router.arm(slot: 0, registers: &machine)
  #expect(armed)
  #expect(route.installMasked(&machine))
  machine.values[X64PerformanceCounterMSR.intelGlobalStatus] = 1

  let bounds = try #require(
    X64FrameChainBounds(
      lowerBound: sampleUser(0x1000), upperBound: sampleUser(0x5000), space: .user))
  guard let frameWalker = X64FramePointerCallChainWalker(
    bounds: bounds, depth: 8, space: .user),
    let shadowWalker = X64UserShadowChainWalker(end: sampleUser(0x4ff8), depth: 8)
  else {
    Issue.record("shared shadow walkers missing")
    return
  }
  var frameMemory = SampleChainMemory(words: [
    sampleUser(0x1100): 0, sampleUser(0x1108): sampleUser(0x31),
  ])
  var shadowMemory = SampleChainMemory(words: [
    sampleUser(0x4fe8): sampleUser(0x31),
  ])
  var sink = SampleSink()

  withUserSampleFrame(
    rip: sampleUser(0x200),
    rbp: sampleUser(0x1100),
    shadowStackPointer: sampleUser(0x4fe8)
  ) { frame in
    let sampled = route.serviceExplicitOverflowSamplesWithShadow(
      vector: 48,
      evidence: evidence,
      ownership: ownership,
      counterRouter: &router,
      hardLockup: nil,
      registers: &machine,
      frame: frame,
      walker: frameWalker,
      memory: &frameMemory,
      shadowWalker: shadowWalker,
      shadowMemory: &shadowMemory,
      sink: &sink)
    guard case .completed(let summary) = sampled else {
      Issue.record("shared shadow service did not complete")
      return
    }
    #expect(summary.counterSummary.acceptedSampleBits == 1)
    #expect(summary.counterSummary.lostSampleBits == 0)
    #expect(summary.reenableRequested)
  }
  #expect(sink.samples.count == 1)
  #expect(sink.samples.first?.frameCallChain.count == 2)
  #expect(sink.samples.first?.shadowCallChain?.count == 1)
  #expect(sink.samples.first?.shadowCallChain?[0] == sampleUser(0x31))
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) == 0)
}

@Test func x64SharedLegacyAMDOverflowServiceInfersSamplesAndFailsClosedWhenSpurious() throws {
  let evidence = overflowAMDEvidence(global: false, count: 4)
  guard let session = branchSession(evidence: evidence, slot: 0, period: 2048),
    let route = X64PerformanceInterruptRoute(delivery: .fixedVector(48)),
    let ownership = X64CounterOverflowOwnership(profilingMask: 1)
  else {
    Issue.record("legacy AMD shared construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installed = router.install(session)
  #expect(installed)
  var machine = OverflowRegisterMachine()
  let armed = router.arm(slot: 0, registers: &machine)
  #expect(armed)
  let installedRoute = route.installMasked(&machine)
  #expect(installedRoute)

  let bounds = try #require(
    X64FrameChainBounds(
      lowerBound: sampleUser(0x1000), upperBound: sampleUser(0x5000), space: .user))
  guard let walker = X64FramePointerCallChainWalker(bounds: bounds, depth: 8, space: .user)
  else {
    Issue.record("legacy AMD walker missing")
    return
  }
  var memory = SampleChainMemory(words: [sampleUser(0x1100): 0, sampleUser(0x1108): sampleUser(0x31)])
  var sink = SampleSink()
  machine.values[X64PerformanceCounterMSR.amdLegacyCounter0] = 0

  withUserSampleFrame(
    rip: sampleUser(0x200), rbp: sampleUser(0x1100), shadowStackPointer: 0
  ) { frame in
    let sampled = route.serviceAMDInferredOverflowSamples(
      vector: 48,
      evidence: evidence,
      ownership: ownership,
      counterRouter: &router,
      hardLockup: nil,
      registers: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    guard case .completed(let summary) = sampled else {
      Issue.record("legacy AMD overflow did not complete")
      return
    }
    #expect(summary.pendingBits == 1)
    #expect(summary.counterSummary.restartedBits == 1)
    #expect(summary.counterSummary.acceptedSampleBits == 1)
    #expect(summary.machineEvidenceBits == 0)
    #expect(summary.reenableRequested)
  }
  #expect(sink.samples.count == 1)
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) == 0)

  // The restart loaded the counter back into its upper half. A second
  // interrupt with no registered lower-half evidence is spurious or foreign;
  // legacy AMD cannot distinguish those, so the exact fail-closed state is a
  // masked shared entry.
  withUserSampleFrame(
    rip: sampleUser(0x200), rbp: sampleUser(0x1100), shadowStackPointer: 0
  ) { frame in
    let spurious = route.serviceAMDInferredOverflowSamples(
      vector: 48,
      evidence: evidence,
      ownership: ownership,
      counterRouter: &router,
      hardLockup: nil,
      registers: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    guard case .foreignSource(let summary) = spurious else {
      Issue.record("legacy AMD spurious interrupt did not fail closed")
      return
    }
    #expect(summary.pendingBits == 0)
    #expect(!summary.reenableRequested)
  }
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) != 0)
  #expect(sink.samples.count == 1)
}

@Test func x64SharedLegacyAMDOverflowServiceCapturesShadowCorroboration() throws {
  let evidence = overflowAMDEvidence(global: false, count: 4)
  guard let session = branchSession(evidence: evidence, slot: 0, period: 2048),
    let route = X64PerformanceInterruptRoute(delivery: .fixedVector(48)),
    let ownership = X64CounterOverflowOwnership(profilingMask: 1)
  else {
    Issue.record("legacy AMD shadow construction failed")
    return
  }
  var router = X64PerformanceCounterOverflowRouter()
  let installed = router.install(session)
  #expect(installed)
  var machine = OverflowRegisterMachine()
  let armed = router.arm(slot: 0, registers: &machine)
  #expect(armed)
  #expect(route.installMasked(&machine))

  let bounds = try #require(
    X64FrameChainBounds(
      lowerBound: sampleUser(0x1000), upperBound: sampleUser(0x5000), space: .user))
  guard let frameWalker = X64FramePointerCallChainWalker(
    bounds: bounds, depth: 8, space: .user),
    let shadowWalker = X64UserShadowChainWalker(end: sampleUser(0x4ff8), depth: 8)
  else {
    Issue.record("legacy AMD shadow walkers missing")
    return
  }
  var frameMemory = SampleChainMemory(words: [
    sampleUser(0x1100): 0, sampleUser(0x1108): sampleUser(0x31),
  ])
  var shadowMemory = SampleChainMemory(words: [
    sampleUser(0x4fe8): sampleUser(0x31),
  ])
  var sink = SampleSink()
  machine.values[X64PerformanceCounterMSR.amdLegacyCounter0] = 0

  withUserSampleFrame(
    rip: sampleUser(0x200),
    rbp: sampleUser(0x1100),
    shadowStackPointer: sampleUser(0x4fe8)
  ) { frame in
    let sampled = route.serviceAMDInferredOverflowSamplesWithShadow(
      vector: 48,
      evidence: evidence,
      ownership: ownership,
      counterRouter: &router,
      hardLockup: nil,
      registers: &machine,
      frame: frame,
      walker: frameWalker,
      memory: &frameMemory,
      shadowWalker: shadowWalker,
      shadowMemory: &shadowMemory,
      sink: &sink)
    guard case .completed(let summary) = sampled else {
      Issue.record("legacy AMD shadow service did not complete")
      return
    }
    #expect(summary.pendingBits == 1)
    #expect(summary.counterSummary.acceptedSampleBits == 1)
    #expect(summary.counterSummary.lostSampleBits == 0)
    #expect(summary.reenableRequested)
  }
  #expect(sink.samples.count == 1)
  #expect(sink.samples.first?.frameCallChain.count == 2)
  #expect(sink.samples.first?.shadowCallChain?.count == 1)
  #expect(sink.samples.first?.shadowCallChain?[0] == sampleUser(0x31))
  #expect((machine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) == 0)
}

@Test func x64SharedLegacyAMDOverflowServiceSeparatesCountingAndSamplingForms() {
  let evidence = overflowAMDEvidence(global: false, count: 4)
  guard let counting = branchCountingSession(evidence: evidence, slot: 0),
    let sampling = branchSession(evidence: evidence, slot: 0, period: 2048),
    let route = X64PerformanceInterruptRoute(delivery: .fixedVector(48)),
    let ownership = X64CounterOverflowOwnership(profilingMask: 1)
  else {
    Issue.record("legacy AMD no-capture construction failed")
    return
  }

  var countingRouter = X64PerformanceCounterOverflowRouter()
  let countingInstalled = countingRouter.install(counting)
  #expect(countingInstalled)
  var countingMachine = OverflowRegisterMachine()
  let countingArmed = countingRouter.arm(slot: 0, registers: &countingMachine)
  #expect(countingArmed)
  #expect(route.installMasked(&countingMachine))
  countingMachine.values[X64PerformanceCounterMSR.amdLegacyCounter0] = 0
  let counted = route.serviceAMDInferredOverflow(
    vector: 48,
    evidence: evidence,
    ownership: ownership,
    counterRouter: &countingRouter,
    hardLockup: nil,
    registers: &countingMachine)
  guard case .completed(let countingSummary) = counted else {
    Issue.record("legacy AMD counting overflow did not complete")
    return
  }
  #expect(countingSummary.pendingBits == 1)
  #expect(countingSummary.counterSummary.restartedBits == 1)
  #expect(countingSummary.reenableRequested)
  #expect(countingRouter.session(slot: 0)?.overflows == 1)
  #expect(
    (countingMachine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) == 0)

  var samplingRouter = X64PerformanceCounterOverflowRouter()
  let samplingInstalled = samplingRouter.install(sampling)
  #expect(samplingInstalled)
  var samplingMachine = OverflowRegisterMachine()
  let samplingArmed = samplingRouter.arm(slot: 0, registers: &samplingMachine)
  #expect(samplingArmed)
  #expect(route.installMasked(&samplingMachine))
  samplingMachine.values[X64PerformanceCounterMSR.amdLegacyCounter0] = 0
  let refused = route.serviceAMDInferredOverflow(
    vector: 48,
    evidence: evidence,
    ownership: ownership,
    counterRouter: &samplingRouter,
    hardLockup: nil,
    registers: &samplingMachine)
  #expect(refused == .sampleCaptureRequired(1))
  #expect(samplingRouter.session(slot: 0)?.overflows == 0)
  #expect(
    (samplingMachine.values[X64X2APICMSR.lvtPerformance] ?? 0) & (UInt64(1) << 16) != 0)
}
