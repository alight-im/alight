import Testing

@testable import TarwinArchAarch64

/// A CPU-local PMU model for general sessions. It implements the register
/// contract the session consumes: exact indexed writes, common-event support,
/// counting only while enabled and overflow publication when a 32-bit counter
/// wraps. Work is classified by the same EL0 exclusion and non-secure EL2
/// inclusion bits the architecture programs.
private struct CounterMachine: ArmPerformanceCounterMachine, ArmPerformanceCycleCounterMachine {
  var debugFeature0: UInt64 = UInt64(4) << 8
  var control: UInt64
  var support0: UInt64 = (1 << 0x08) | (1 << 0x11)
  var support1: UInt64 = 1
  var userEnable: UInt64 = 0
  var counters: [UInt64]
  var eventTypes: [UInt64]
  var cycleCounter: UInt64 = 0
  var cycleCounterFilter: UInt64 = 0
  var counterEnable: UInt64 = 0
  var interruptEnable: UInt64 = 0
  var overflowStatus: UInt64 = 0
  var dropsWrites = false

  init(counterCount: UInt8 = 6) {
    control = UInt64(counterCount) << 11
    counters = [UInt64](repeating: 0, count: Int(counterCount))
    eventTypes = [UInt64](repeating: 0, count: Int(counterCount))
  }

  mutating func readDebugFeature0() -> UInt64 { debugFeature0 }
  mutating func readControl() -> UInt64 { control }
  mutating func writeControl(_ value: UInt64) {
    guard !dropsWrites else { return }
    control = (control & (0x1f << 11))
      | (value & (ArmPMU.controlEnable | ArmPMU.controlLongCycleCounter | ArmPMU.controlLongEventCounters))
  }
  mutating func readCommonEventSupport0() -> UInt64 { support0 }
  mutating func readCommonEventSupport1() -> UInt64 { support1 }
  mutating func readUserEnable() -> UInt64 { userEnable }
  mutating func writeUserEnable(_ value: UInt64) { userEnable = value }
  mutating func readEventCounter(_ index: UInt8) -> UInt64 {
    index < counters.count ? counters[Int(index)] : 0
  }
  mutating func writeEventCounter(_ index: UInt8, _ value: UInt64) {
    guard index < counters.count, !dropsWrites else { return }
    counters[Int(index)] = control & ArmPMU.controlLongEventCounters != 0 ? value : value & ArmPMU.counterMask
  }
  mutating func readEventType(_ index: UInt8) -> UInt64 {
    index < eventTypes.count ? eventTypes[Int(index)] : 0
  }
  mutating func writeEventType(_ index: UInt8, _ value: UInt64) {
    guard index < eventTypes.count, !dropsWrites else { return }
    eventTypes[Int(index)] = value
  }
  mutating func readCounterEnable() -> UInt64 { counterEnable }
  mutating func writeCounterEnableSet(_ bits: UInt64) {
    if !dropsWrites { counterEnable |= bits }
  }
  mutating func writeCounterEnableClear(_ bits: UInt64) {
    if !dropsWrites { counterEnable &= ~bits }
  }
  mutating func readInterruptEnable() -> UInt64 { interruptEnable }
  mutating func writeInterruptEnableSet(_ bits: UInt64) {
    if !dropsWrites { interruptEnable |= bits }
  }
  mutating func writeInterruptEnableClear(_ bits: UInt64) {
    if !dropsWrites { interruptEnable &= ~bits }
  }
  mutating func readOverflowStatus() -> UInt64 { overflowStatus }
  mutating func writeOverflowClear(_ bits: UInt64) {
    if !dropsWrites { overflowStatus &= ~bits }
  }
  mutating func readCycleCounter() -> UInt64 { cycleCounter }
  mutating func writeCycleCounter(_ value: UInt64) {
    if !dropsWrites { cycleCounter = value }
  }
  mutating func readCycleCounterFilter() -> UInt64 { cycleCounterFilter }
  mutating func writeCycleCounterFilter(_ value: UInt64) {
    if !dropsWrites { cycleCounterFilter = value }
  }

  private func counts(filter: UInt64, mode: ArmPerformanceCounterScope) -> Bool {
    switch mode {
    case .user:
      return filter & ArmPMU.excludeEL0 == 0
    case .kernel:
      return filter & ArmPMU.includeEL2 != 0
    case .system:
      return (filter & ArmPMU.includeEL2 != 0) || (filter & ArmPMU.excludeEL0 == 0)
    }
  }

  /// Run processor cycles for the architected cycle counter alone. General
  /// event counters are instruction-event state in this model and are not
  /// advanced here.
  mutating func executeCycles(_ cycles: UInt64, mode: ArmPerformanceCounterScope) {
    guard control & ArmPMU.controlEnable != 0,
      counterEnable & ArmPMU.cycleCounterBit != 0,
      counts(filter: cycleCounterFilter, mode: mode)
    else { return }
    let old = cycleCounter
    let new = old &+ cycles
    cycleCounter = new
    if new < old { overflowStatus |= ArmPMU.cycleCounterBit }
  }

  mutating func execute(_ instructions: UInt64, mode: ArmPerformanceCounterScope) {
    guard control & ArmPMU.controlEnable != 0 else { return }
    for index in counters.indices where counterEnable & (UInt64(1) << index) != 0 {
      let type = eventTypes[index]
      guard type & 0xffff == 0x08 else { continue }
      let counts: Bool
      switch mode {
      case .user:
        counts = type & ArmPMU.excludeEL0 == 0
      case .kernel:
        counts = type & ArmPMU.includeEL2 != 0
      case .system:
        counts = (type & ArmPMU.includeEL2 != 0) || (type & ArmPMU.excludeEL0 == 0)
      }
      guard counts else { continue }
      let old = counters[index]
      let mask = control & ArmPMU.controlLongEventCounters != 0 ? UInt64.max : ArmPMU.counterMask
      let new = (old &+ instructions) & mask
      counters[index] = new
      if new < old { overflowStatus |= UInt64(1) << index }
    }
  }
}


private struct SampleMemory: ArmCallChainMemory {
  var words: [UInt64: UInt64]
  var reads = 0
  mutating func readWord(at address: UInt64) -> UInt64? {
    reads += 1
    return words[address]
  }
}

private func evidence(_ machine: inout CounterMachine) -> ArmPerformanceCounterMachineEvidence {
  armDiscoverPerformanceCounterEvidence(machine: &machine)
}

private func retiredInstructions(
  _ scope: ArmPerformanceCounterScope
) throws -> ArmPerformanceCounterEvent {
  try #require(ArmPerformanceCounterEvent(rawEvent: 0x08, scope: scope))
}

@Test func discoveryAndAllocationUseImplementedCountersWithoutOvercommit() throws {
  var machine = CounterMachine(counterCount: 4)
  let evidence = evidence(&machine)
  #expect(evidence.counterCount == 4)
  #expect(evidence.supports(try retiredInstructions(.user)))
  #expect(!evidence.supports(try #require(ArmPerformanceCounterEvent(rawEvent: 1, scope: .user))))
  #expect(evidence.supports(try #require(ArmPerformanceCounterEvent(rawEvent: 32, scope: .user))))

  var allocator = try #require(ArmPerformanceCounterAllocator(
    evidence: evidence, reservedCounters: UInt64(1) << 3))
  #expect(allocator.claim() == 0)
  #expect(allocator.claim() == 1)
  #expect(allocator.claim() == 2)
  #expect(allocator.claim() == nil)
  let unclaimedReleaseRefused = !allocator.release(3)
  #expect(unclaimedReleaseRefused)
  let releaseAccepted = allocator.release(1)
  #expect(releaseAccepted)
  #expect(allocator.claim() == 1)

  #expect(ArmPerformanceCounterAllocator(evidence: evidence, reservedCounters: 0xf) == nil)
  #expect(ArmPerformanceCounterAllocator(evidence: evidence, reservedCounters: 0x10) == nil)
}

private struct OverflowSampleSink: ArmPerformanceCounterOverflowSampleSink {
  var capacity: Int
  private(set) var samples: [ArmPerformanceSampleEvidence] = []

  mutating func consumeOverflowSample(_ sample: ArmPerformanceSampleEvidence) -> Bool {
    guard samples.count < capacity else { return false }
    samples.append(sample)
    return true
  }
}

@Test func machineWideCounterEvidenceUsesOnlyCountersAndEventsPresentOnEveryCPU() throws {
  var firstMachine = CounterMachine(counterCount: 6)
  let first = evidence(&firstMachine)
  var secondMachine = CounterMachine(counterCount: 4)
  secondMachine.support0 = 1 << 0x08
  secondMachine.support1 = 0
  let second = evidence(&secondMachine)

  var processorSet = ArmPerformanceCounterProcessorSet()
  #expect(processorSet.machineWide == nil)
  processorSet.insert(first)
  processorSet.insert(second)
  #expect(processorSet.cpuCount == 2)
  #expect(!processorSet.evidenceOverflowed)
  let machineWide = try #require(processorSet.machineWide)
  #expect(machineWide.counterCount == 4)
  #expect(machineWide.supports(try retiredInstructions(.user)))
  #expect(!machineWide.supports(try #require(ArmPerformanceCounterEvent(
    rawEvent: 0x11, scope: .user))))
  #expect(!machineWide.supports(try #require(ArmPerformanceCounterEvent(
    rawEvent: 32, scope: .user))))
  #expect(ArmPerformanceCounterSession(
    counterIndex: 3,
    event: try retiredInstructions(.user),
    mode: .counting,
    evidence: machineWide) != nil)
  #expect(ArmPerformanceCounterSession(
    counterIndex: 4,
    event: try retiredInstructions(.user),
    mode: .counting,
    evidence: machineWide) == nil)
}

@Test func architecturalAndImplementationDefinedEventsHaveDistinctEvidenceRules() throws {
  let firstImplementationEncoding = try #require(ArmPerformanceCounterEvent(rawEvent: 64, scope: .user))
  let implementation = try #require(ArmPerformanceCounterEvent(
    rawEvent: 0x4000, scope: .kernel, implementationEvidence: 0xfeed))
  #expect(ArmPerformanceCounterEvent(rawEvent: 0x5000, scope: .kernel) != nil)
  #expect(!implementation.isArchitecturalCommonEvent)
  #expect(implementation.eventType & 0xffff == 0x4000)

  var implementationMachine = CounterMachine()
  implementationMachine.support0 = UInt64(1) << 32
  let implementationMachineEvidence = evidence(&implementationMachine)
  #expect(implementationMachineEvidence.supports(implementation))
  var noImplementationMachine = CounterMachine()
  let noImplementationEvidence = evidence(&noImplementationMachine)
  #expect(!noImplementationEvidence.supports(implementation))
  #expect(!noImplementationEvidence.supports(firstImplementationEncoding))
  #expect(!noImplementationEvidence.supports(try #require(ArmPerformanceCounterEvent(rawEvent: 0x5000, scope: .kernel))))

  let user = try retiredInstructions(.user)
  #expect(user.eventType & ArmPMU.excludeEL0 == 0)
  #expect(user.eventType & ArmPMU.includeEL2 == 0)
  let kernel = try retiredInstructions(.kernel)
  #expect(kernel.eventType & ArmPMU.excludeEL0 != 0)
  #expect(kernel.eventType & ArmPMU.includeEL2 != 0)
  let system = try retiredInstructions(.system)
  #expect(system.eventType & ArmPMU.excludeEL0 == 0)
  #expect(system.eventType & ArmPMU.includeEL2 != 0)
}

@Test func aCountingSessionMeasuresOnlyItsProgrammedHostScopeAndWidensWraps() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let event = try retiredInstructions(.user)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: event, mode: .counting, evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  #expect(machine.interruptEnable & session.counterBit != 0)

  machine.execute(100, mode: .kernel)
  let kernelRead = session.read(&machine)
  #expect(kernelRead == 0)
  machine.execute(250, mode: .user)
  let userRead = session.read(&machine)
  #expect(userRead == 250)
  machine.execute(ArmPMU.counterMask - 200, mode: .user)
  #expect(machine.overflowStatus & session.counterBit != 0)
  #expect(session.serviceOverflow(&machine) == .restarted)
  machine.execute(7, mode: .user)
  let postWrapRead = session.read(&machine)
  #expect(postWrapRead == ArmPMU.counterMask + 57)
}

@Test func samplingOverflowIsOwnedExactlyRestartedAndAccumulated() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let event = try retiredInstructions(.kernel)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: event, mode: .sampling(period: 100), evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  #expect(machine.interruptEnable & session.counterBit != 0)

  machine.execute(130, mode: .kernel)
  #expect(machine.overflowStatus & session.counterBit != 0)
  let overflowClaim = session.serviceOverflow(&machine)
  #expect(overflowClaim == .restarted)
  #expect(session.overflows == 1)
  #expect(session.total == 130)
  #expect(machine.overflowStatus & session.counterBit == 0)
  #expect(machine.counterEnable & session.counterBit != 0)

  machine.execute(40, mode: .kernel)
  let foreignClaim = session.serviceOverflow(&machine)
  #expect(foreignClaim == .foreign)
  let postOverflowRead = session.read(&machine)
  #expect(postOverflowRead == 170)
}



@Test func samplingPeriodSurvivesStopAndRearmWithOnlyItsRemainderLoaded() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  machine.execute(30, mode: .kernel)
  let stopped = session.stop(&machine)
  #expect(stopped.verifiedTotal == 30)
  #expect(session.samplePeriodElapsed == 30)

  let rearmed = session.arm(&machine)
  #expect(rearmed)
  #expect(machine.counters[1] == (0 &- UInt64(70)) & ArmPMU.counterMask)
  machine.execute(70, mode: .kernel)
  #expect(machine.overflowStatus & session.counterBit != 0)
  #expect(session.serviceOverflow(&machine) == .restarted)
  #expect(session.total == 100)
  #expect(session.overflows == 1)
  #expect(session.samplePeriodElapsed == 0)
}

@Test func anOwnedSamplingOverflowCapturesItsInterruptedCallChainOnce() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  machine.execute(110, mode: .kernel)

  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(0x1800), toByteOffset: 29 * 8, as: UInt64.self)
  base.storeBytes(of: UInt64(0xcccc_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }
  let window = try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
  let walker = try #require(ArmFramePointerCallChainWalker(window: window, depth: 8))
  var memory = SampleMemory(words: [
    0x1800: 0,
    0x1808: 0xaaaa_0000,
  ])

  let result = session.serviceOverflowSample(
    &machine, frame: frame, walker: walker, memory: &memory)
  #expect(result.claim == .restarted)
  let sample = try #require(result.sample)
  #expect(sample.counterIndex == 1)
  #expect(sample.sampleOrdinal == 1)
  #expect(sample.callChain.termination == .complete)
  #expect(sample.callChain.count == 2)
  #expect(sample.callChain[0] == 0xcccc_0000)
  #expect(sample.callChain[1] == 0xaaaa_0000)

  let foreign = session.serviceOverflowSample(
    &machine, frame: frame, walker: walker, memory: &memory)
  #expect(foreign.claim == .foreign)
  #expect(foreign.sample == nil)
}


@Test func anOwnedSamplingOverflowCapturesGuardedControlCorroborationWithItsFrameChain() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  machine.execute(110, mode: .kernel)

  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(0x1800), toByteOffset: 29 * 8, as: UInt64.self)
  base.storeBytes(of: UInt64(0xcccc_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  base.storeBytes(of: UInt64(0x4800), toByteOffset: ArmTrapLayout.userGCSPointer, as: UInt64.self)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }

  let window = try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
  let walker = try #require(ArmFramePointerCallChainWalker(window: window, depth: 8))
  var memory = SampleMemory(words: [
    0x1800: 0,
    0x1808: 0xaaaa_0000,
  ])
  let guardedWindow = try #require(ArmGuardedControlStackWindow(baseAddress: 0x4800, length: 0x10))
  let guardedWalker = try #require(ArmGuardedControlCallChainWalker(window: guardedWindow, depth: 8))
  var guardedMemory = SampleMemory(words: [
    0x4800: 0xbbbb_0000,
    0x4808: 0xdddd_0000,
  ])

  let result = session.serviceOverflowSampleWithGuardedControl(
    &machine, frame: frame, walker: walker, memory: &memory,
    guardedWalker: guardedWalker, guardedMemory: &guardedMemory)
  #expect(result.claim == .restarted)
  let sample = try #require(result.sample)
  #expect(sample.callChain.count == 2)
  #expect(sample.callChain[1] == 0xaaaa_0000)
  let guarded = try #require(sample.guardedControlCallChain)
  #expect(guarded.termination == .complete)
  #expect(guarded.count == 2)
  #expect(guarded[0] == 0xbbbb_0000)
  #expect(guarded[1] == 0xdddd_0000)
}

@Test func aForeignOverflowDoesNotSpendInterruptTimeWalkingOrdinaryOrGuardedMemory() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  machine.execute(110, mode: .kernel)
  // Another owner rewrote the counter after the overflow was posted. The
  // interrupt handler must classify it as foreign before touching either
  // memory authority: walking one would cost interrupt time and the other
  // could expose guarded-control evidence across ownership boundaries.
  machine.eventTypes[1] ^= ArmPMU.includeEL2

  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }
  let window = try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
  let walker = try #require(ArmFramePointerCallChainWalker(window: window, depth: 8))
  var memory = SampleMemory(words: [0x1800: 0, 0x1808: 0xaaaa_0000])
  let guardedWindow = try #require(ArmGuardedControlStackWindow(baseAddress: 0x4800, length: 0x10))
  let guardedWalker = try #require(ArmGuardedControlCallChainWalker(window: guardedWindow, depth: 8))
  var guardedMemory = SampleMemory(words: [0x4800: 0xbbbb_0000])

  let result = session.serviceOverflowSampleWithGuardedControl(
    &machine, frame: frame, walker: walker, memory: &memory,
    guardedWalker: guardedWalker, guardedMemory: &guardedMemory)
  #expect(result.claim == .foreign)
  #expect(result.sample == nil)
  #expect(memory.reads == 0)
  #expect(guardedMemory.reads == 0)
}

@Test func brokenOwnershipEvidenceStopsReadsWithoutErasingPriorEvidence() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.system), mode: .counting,
    evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  machine.execute(90, mode: .user)
  let verifiedRead = session.read(&machine)
  #expect(verifiedRead == 90)

  machine.eventTypes[Int(session.counterIndex)] ^= ArmPMU.includeEL2
  machine.execute(50, mode: .user)
  let unverifiedRead = session.read(&machine)
  #expect(unverifiedRead == nil)
  #expect(session.total == 90)

  let stopped = session.stop(&machine)
  #expect(stopped.verifiedTotal == nil)
  #expect(machine.counterEnable & session.counterBit == 0)
  #expect(!session.running)
}

@Test func droppedWritesNeverProduceAHalfArmedCounter() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.kernel), mode: .sampling(period: 10),
    evidence: evidence))
  machine.dropsWrites = true
  let armRefused = !session.arm(&machine)
  #expect(armRefused)
  #expect(machine.counterEnable == 0)
  #expect(machine.interruptEnable == 0)
  #expect(!session.running)
}

@Test func invalidCounterEventAndSamplingShapeAreRefusedBeforeProgramming() throws {
  var machine = CounterMachine(counterCount: 2)
  let evidence = evidence(&machine)
  let event = try retiredInstructions(.user)
  #expect(ArmPerformanceCounterSession(
    counterIndex: 2, event: event, mode: .counting, evidence: evidence) == nil)
  #expect(ArmPerformanceCounterSession(
    counterIndex: 0, event: event, mode: .sampling(period: 0), evidence: evidence) == nil)
  #expect(ArmPerformanceCounterSession(
    counterIndex: 0, event: event, mode: .sampling(period: ArmPerformanceCounterWidth.bits32.longestPeriod + 1),
    evidence: evidence) == nil)
  let unsupported = try #require(ArmPerformanceCounterEvent(rawEvent: 2, scope: .user))
  #expect(ArmPerformanceCounterSession(
    counterIndex: 0, event: unsupported, mode: .counting, evidence: evidence) == nil)
}


@Test func pmuv3p5UsesLongCountingCountersWithoutOverflowService() throws {
  var machine = CounterMachine()
  machine.debugFeature0 = UInt64(6) << 8
  let evidence = evidence(&machine)
  #expect(evidence.eventCounterWidth == .bits64)
  let event = try retiredInstructions(.user)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: event, mode: .counting, evidence: evidence))
  #expect(session.width == .bits64)
  #expect(!session.usesOverflowService)
  let armed = session.arm(&machine)
  #expect(armed)
  #expect(machine.control & ArmPMU.controlLongEventCounters != 0)
  #expect(machine.interruptEnable & session.counterBit == 0)

  machine.execute(UInt64(1) << 33, mode: .user)
  #expect(machine.overflowStatus & session.counterBit == 0)
  let longRead = session.read(&machine)
  #expect(longRead == UInt64(1) << 33)
  #expect(session.serviceOverflow(&machine) == .foreign)
}


@Test func counterEvidenceWidthConstraintFollowsMachineWidePolicyExactly() throws {
  var wideMachine = CounterMachine()
  wideMachine.debugFeature0 = UInt64(6) << 8
  let wide = evidence(&wideMachine)
  let constrained = try #require(wide.constrainingEventCounterWidth(.bits32))
  #expect(constrained.eventCounterWidth == .bits32)
  #expect(wide.constrainingEventCounterWidth(.bits64) != nil)

  var narrowMachine = CounterMachine()
  narrowMachine.debugFeature0 = UInt64(4) << 8
  let narrow = evidence(&narrowMachine)
  #expect(narrow.constrainingEventCounterWidth(.bits64) == nil)
  let narrowSessionEvidence = try #require(narrow.constrainingEventCounterWidth(.bits32))
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.user), mode: .counting,
    evidence: narrowSessionEvidence))
  #expect(session.width == .bits32)
}

@Test func mixedCPUPMUVersionsIntersectMachineWideSessionsToTheNarrowWidth() throws {
  var narrowMachine = CounterMachine()
  narrowMachine.debugFeature0 = UInt64(4) << 8
  var wideMachine = CounterMachine()
  wideMachine.debugFeature0 = UInt64(6) << 8
  var processorSet = ArmPerformanceCounterProcessorSet()
  processorSet.insert(evidence(&narrowMachine))
  processorSet.insert(evidence(&wideMachine))
  let machineWide = try #require(processorSet.machineWide)
  #expect(machineWide.eventCounterWidth == .bits32)
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.user), mode: .counting,
    evidence: machineWide))
  #expect(session.width == .bits32)
  #expect(session.usesOverflowService)
}

@Test func pmuv3p5LongEventCounterWritesUseTheArchitecturalWidthBeforeEnabling() throws {
  var machine = CounterMachine()
  machine.debugFeature0 = UInt64(6) << 8
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.user),
    mode: .sampling(period: UInt64(1) << 32), evidence: evidence))
  let longSamplingArmed = session.arm(&machine)
  #expect(longSamplingArmed)
  #expect(machine.control & ArmPMU.controlLongEventCounters != 0)
  #expect(machine.counters[0] == UInt64.max - (UInt64(1) << 32) + 1)
}

@Test func overflowRouterAdmitsOverflowOwningCountersAndNeverRemovesARunningOwner() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let counting = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.kernel), mode: .counting,
    evidence: evidence))
  let sampling = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))

  var router = ArmPerformanceCounterOverflowRouter()
  let countingInstalled = router.install(counting)
  let samplingInstalled = router.install(sampling)
  let duplicateInstalled = router.install(sampling)
  #expect(countingInstalled)
  #expect(samplingInstalled)
  #expect(!duplicateInstalled)
  #expect(router.contains(counterIndex: 1))
  #expect(!router.contains(counterIndex: 2))

  let armed = router.arm(counterIndex: 1, machine: &machine)
  #expect(armed)
  #expect(machine.counterEnable & (UInt64(1) << 1) != 0)
  let runningRemoval = router.removeStopped(counterIndex: 1)
  #expect(runningRemoval == .running)
  let stopped = router.stop(counterIndex: 1, machine: &machine)
  #expect(stopped != nil)
  guard case .removed(let removed) = router.removeStopped(counterIndex: 1) else {
    Issue.record("stopped sampling session was not removable")
    return
  }
  #expect(removed.counterIndex == 1)
  let absentRemoval = router.removeStopped(counterIndex: 1)
  #expect(absentRemoval == .absent)
  let absentCycleIndexRemoval = router.removeStopped(counterIndex: 31)
  #expect(absentCycleIndexRemoval == .absent)
  #expect(!router.contains(counterIndex: 1))
}

@Test func overflowRouterAttributesSharedPendingBitsWithoutScanningForeignCounters() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let first = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  let second = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))

  var router = ArmPerformanceCounterOverflowRouter()
  let firstInstalled = router.install(first)
  let secondInstalled = router.install(second)
  let firstArmed = router.arm(counterIndex: 0, machine: &machine)
  let secondArmed = router.arm(counterIndex: 1, machine: &machine)
  #expect(firstInstalled)
  #expect(secondInstalled)
  #expect(firstArmed)
  #expect(secondArmed)
  machine.execute(130, mode: .kernel)
  let summary = router.serviceOverflows(&machine)
  #expect(summary.pendingBits == 0b11)
  #expect(summary.restartedBits == 0b11)
  #expect(summary.unownedOverflowBits == 0)
  #expect(summary.foreignSessionBits == 0)
  #expect(summary.restartFailedBits == 0)
  #expect(machine.overflowStatus == 0)

  machine.overflowStatus = UInt64(1) << 2
  let unowned = router.serviceOverflows(&machine)
  #expect(unowned.pendingBits == UInt64(1) << 2)
  #expect(unowned.unownedOverflowBits == UInt64(1) << 2)
  #expect(unowned.restartedBits == 0)

  machine.overflowStatus = 0
  machine.interruptEnable &= ~first.counterBit
  machine.execute(130, mode: .kernel)
  let mixed = router.serviceOverflows(&machine)
  #expect(mixed.foreignSessionBits == first.counterBit)
  #expect(mixed.restartedBits == second.counterBit)
  #expect(machine.overflowStatus == first.counterBit)

  machine.interruptEnable |= second.counterBit
  machine.overflowStatus = second.counterBit
  machine.dropsWrites = true
  let failed = router.serviceOverflows(&machine)
  #expect(failed.restartFailedBits == second.counterBit)
  #expect(failed.restartedBits == 0)
}

@Test func overflowRouterReportsOnlySamplingBitsAsRequiringCapture() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let counting = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.kernel), mode: .counting,
    evidence: evidence))
  let sampling = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  let cycle = try #require(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .sampling(period: 100), evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let countingInstalled = router.install(counting)
  let samplingInstalled = router.install(sampling)
  let cycleInstalled = router.installCycleCounter(cycle)
  #expect(countingInstalled)
  #expect(samplingInstalled)
  #expect(cycleInstalled)

  let pending = counting.counterBit | sampling.counterBit | ArmPMU.cycleCounterBit | (UInt64(1) << 2)
  #expect(router.samplingServiceRequiredBits(pendingOverflows: pending) ==
    sampling.counterBit | ArmPMU.cycleCounterBit)
  #expect(router.samplingServiceRequiredBits(pendingOverflows: counting.counterBit) == 0)
  #expect(router.samplingServiceRequiredBits(pendingOverflows: UInt64(1) << 2) == 0)
}

@Test func overflowRouterPublishesSamplesAndLossEvidenceWithoutInterruptStackStorage() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let installed = router.install(session)
  let armed = router.arm(counterIndex: 1, machine: &machine)
  #expect(installed)
  #expect(armed)
  machine.execute(110, mode: .kernel)

  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(0x1800), toByteOffset: 29 * 8, as: UInt64.self)
  base.storeBytes(of: UInt64(0xcccc_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }
  let window = try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
  let walker = try #require(ArmFramePointerCallChainWalker(window: window, depth: 8))
  var memory = SampleMemory(words: [
    0x1800: 0,
    0x1808: 0xaaaa_0000,
  ])
  var sink = OverflowSampleSink(capacity: 1)

  let summary = router.serviceOverflowSamples(
    &machine, frame: frame, walker: walker, memory: &memory, sink: &sink)
  #expect(summary.restartedBits == session.counterBit)
  #expect(summary.acceptedSampleBits == session.counterBit)
  #expect(summary.lostSampleBits == 0)
  let sample = try #require(sink.samples.first)
  #expect(sample.counterIndex == 1)
  #expect(sample.callChain[0] == 0xcccc_0000)
  #expect(sample.callChain[1] == 0xaaaa_0000)

  machine.execute(110, mode: .kernel)
  let loss = router.serviceOverflowSamples(
    &machine, frame: frame, walker: walker, memory: &memory, sink: &sink)
  #expect(loss.restartedBits == session.counterBit)
  #expect(loss.acceptedSampleBits == 0)
  #expect(loss.lostSampleBits == session.counterBit)
  #expect(sink.samples.count == 1)
}


@Test func narrowCountingOverflowFoldsWithoutBecomingSampleLoss() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 0, event: try retiredInstructions(.user), mode: .counting,
    evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let installed = router.install(session)
  let armed = router.arm(counterIndex: 0, machine: &machine)
  #expect(installed)
  #expect(armed)
  machine.execute(ArmPMU.counterMask, mode: .user)

  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let frameBase = try #require(bytes.baseAddress)
  frameBase.storeBytes(of: UInt64(0xcccc_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }
  let window = try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
  let walker = try #require(ArmFramePointerCallChainWalker(window: window, depth: 2))
  var memory = SampleMemory(words: [:])
  var sink = OverflowSampleSink(capacity: 1)
  let summary = router.serviceOverflowSamples(
    &machine, frame: frame, walker: walker, memory: &memory, sink: &sink)
  #expect(summary.restartedBits == session.counterBit)
  #expect(summary.acceptedSampleBits == 0)
  #expect(summary.lostSampleBits == 0)
  #expect(sink.samples.isEmpty)
  let folded = try #require(router.read(counterIndex: 0, machine: &machine))
  #expect(folded == ArmPMU.counterMask)
}

@Test func overflowRouterCarriesGuardedControlCorroborationBesideFrameEvidence() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let installed = router.install(session)
  let armed = router.arm(counterIndex: 1, machine: &machine)
  #expect(installed)
  #expect(armed)
  machine.execute(110, mode: .kernel)

  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(0x1800), toByteOffset: 29 * 8, as: UInt64.self)
  base.storeBytes(of: UInt64(0xcccc_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  base.storeBytes(of: UInt64(0x4800), toByteOffset: ArmTrapLayout.userGCSPointer, as: UInt64.self)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }
  let window = try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
  let walker = try #require(ArmFramePointerCallChainWalker(window: window, depth: 8))
  var memory = SampleMemory(words: [0x1800: 0, 0x1808: 0xaaaa_0000])
  let guardedWindow = try #require(ArmGuardedControlStackWindow(baseAddress: 0x4800, length: 0x10))
  let guardedWalker = try #require(ArmGuardedControlCallChainWalker(window: guardedWindow, depth: 8))
  var guardedMemory = SampleMemory(words: [0x4800: 0xbbbb_0000, 0x4808: 0xdddd_0000])
  var sink = OverflowSampleSink(capacity: 1)

  let summary = router.serviceOverflowSamplesWithGuardedControl(
    &machine, frame: frame, walker: walker, memory: &memory,
    guardedWalker: guardedWalker, guardedMemory: &guardedMemory, sink: &sink)
  #expect(summary.restartedBits == session.counterBit)
  #expect(summary.acceptedSampleBits == session.counterBit)
  let sample = try #require(sink.samples.first)
  #expect(sample.callChain[1] == 0xaaaa_0000)
  let guarded = try #require(sample.guardedControlCallChain)
  #expect(guarded[0] == 0xbbbb_0000)
  #expect(guarded[1] == 0xdddd_0000)
}

@Test func overflowRouterRegistrationStaysFixedCostAtScale() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let session = try #require(ArmPerformanceCounterSession(
    counterIndex: 1, event: try retiredInstructions(.kernel), mode: .sampling(period: 100),
    evidence: evidence))
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  var router = ArmPerformanceCounterOverflowRouter()
  let elapsed = clock.measure {
    for _ in 0..<100_000 {
      if router.install(session), case .removed(let removed) = router.removeStopped(counterIndex: 1) {
        checksum &+= UInt64(removed.counterIndex)
      }
    }
  }
  #expect(checksum != 0)
  let summary = router.serviceOverflows(&machine)
  #expect(summary.pendingBits == 0)
  print("aarch64 PMU overflow router: 100000 install/remove rounds in \(elapsed)")
}

@Test func counterDiscoveryAllocationAndProgrammingStayConstantCostAtScale() throws {
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  var processorSet = ArmPerformanceCounterProcessorSet()
  let elapsed = clock.measure {
    for iteration in 0..<100_000 {
      var machine = CounterMachine(counterCount: UInt8(1 + iteration % 31))
      let evidence = armDiscoverPerformanceCounterEvidence(machine: &machine)
      processorSet.insert(evidence)
      if var allocator = ArmPerformanceCounterAllocator(
        evidence: evidence, reservedCounters: UInt64(iteration & 1)),
        let claimed = allocator.claim(),
        let event = ArmPerformanceCounterEvent(rawEvent: 0x08, scope: .user),
        let session = ArmPerformanceCounterSession(
          counterIndex: claimed, event: event, mode: .counting, evidence: evidence)
      {
        checksum &+= UInt64(session.counterIndex) &+ event.eventType &+ allocator.freeCounters
      }
    }
  }
  #expect(checksum != 0)
  #expect(processorSet.cpuCount == 100_000)
  #expect(processorSet.machineWide != nil)
  print("aarch64 performance counters: 100000 discovery/allocation rounds in \(elapsed)")
}

@Test func architectedCycleCounterIsAdmittedEvenWithoutGeneralCountersAndKeepsExactScope() throws {
  var machine = CounterMachine(counterCount: 0)
  let evidence = evidence(&machine)
  #expect(evidence.hasArchitectedPMU)
  #expect(evidence.counterCount == 0)
  var session = try #require(ArmPerformanceCycleCounterSession(
    scope: .user, mode: .counting, evidence: evidence))
  let userCycleArmed = session.arm(&machine)
  #expect(userCycleArmed)
  #expect(machine.control & ArmPMU.controlLongCycleCounter != 0)
  #expect(machine.control & ArmPMU.controlLongEventCounters == 0)
  #expect(machine.interruptEnable & ArmPMU.cycleCounterBit == 0)
  #expect(machine.counterEnable & ArmPMU.cycleCounterBit != 0)

  machine.executeCycles(100, mode: .kernel)
  let kernelCycleRead = session.read(&machine)
  #expect(kernelCycleRead == 0)
  machine.executeCycles(250, mode: .user)
  let userCycleRead = session.read(&machine)
  #expect(userCycleRead == 250)
  machine.cycleCounterFilter ^= ArmPMU.includeEL2
  machine.executeCycles(50, mode: .user)
  let unscopedCycleRead = session.read(&machine)
  #expect(unscopedCycleRead == nil)
  #expect(session.total == 250)
  let stopped = session.stop(&machine)
  #expect(stopped.verifiedTotal == nil)
  #expect(machine.counterEnable & ArmPMU.cycleCounterBit == 0)
  #expect(!session.running)
}

@Test func architectedCycleCounterSamplingOverflowIsOwnedAndRestartedInSixtyFourBits() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .sampling(period: 100), evidence: evidence))
  let samplingCycleArmed = session.arm(&machine)
  #expect(samplingCycleArmed)
  let initialLoad = machine.cycleCounter
  #expect(initialLoad == UInt64.max - 99)
  #expect(machine.interruptEnable & ArmPMU.cycleCounterBit != 0)

  machine.executeCycles(130, mode: .user)
  #expect(machine.overflowStatus & ArmPMU.cycleCounterBit == 0)
  machine.executeCycles(130, mode: .kernel)
  #expect(machine.overflowStatus & ArmPMU.cycleCounterBit != 0)
  let cycleOverflowClaim = session.serviceOverflow(&machine)
  #expect(cycleOverflowClaim == .restarted)
  #expect(session.overflows == 1)
  #expect(session.total == 130)
  // Thirty cycles past the overflow boundary were already consumed in this
  // period, so the reload carries only the seventy-cycle unexpired remainder:
  // the next overflow lands exactly one period after the boundary, never a
  // fresh hundred cycles after service.
  #expect(machine.cycleCounter == 0 &- UInt64(70))
  #expect(machine.cycleCounter != initialLoad)
  #expect(machine.overflowStatus & ArmPMU.cycleCounterBit == 0)
  #expect(machine.counterEnable & ArmPMU.cycleCounterBit != 0)

  machine.executeCycles(40, mode: .kernel)
  let foreignCycleClaim = session.serviceOverflow(&machine)
  #expect(foreignCycleClaim == .foreign)
  let postCycleOverflowRead = session.read(&machine)
  #expect(postCycleOverflowRead == 170)
}

@Test func invalidCycleCounterEvidenceAndSamplingShapeAreRefusedBeforeProgramming() throws {
  var machine = CounterMachine()
  let presentEvidence = evidence(&machine)
  #expect(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .sampling(period: 0), evidence: presentEvidence) == nil)
  #expect(ArmPerformanceCycleCounterSession(
    scope: .kernel,
    mode: .sampling(period: ArmPerformanceCycleCounterSession.longestPeriod + 1),
    evidence: presentEvidence) == nil)
  machine.debugFeature0 = 0
  machine.support0 = 0
  machine.support1 = 0
  let absentEvidence = evidence(&machine)
  #expect(!absentEvidence.hasArchitectedPMU)
  #expect(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .counting, evidence: absentEvidence) == nil)
}

@Test func overflowRouterOwnsCycleCounterLifecycleWithoutIndexingItAsAGeneralCounter() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let counting = try #require(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .counting, evidence: evidence))
  let sampling = try #require(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .sampling(period: 100), evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let countingCycleInstalled = router.installCycleCounter(counting)
  #expect(!countingCycleInstalled)
  let samplingCycleInstalled = router.installCycleCounter(sampling)
  #expect(samplingCycleInstalled)
  let duplicateCycleInstalled = router.installCycleCounter(sampling)
  #expect(!duplicateCycleInstalled)
  #expect(router.contains(counterIndex: 31))
  #expect(router.registeredCounters & ArmPMU.cycleCounterBit != 0)
  #expect(router.session(counterIndex: 31) == nil)
  let indexedCycleArmRefused = !router.arm(counterIndex: 31, machine: &machine)
  #expect(indexedCycleArmRefused)
  let indexedCycleRead = router.read(counterIndex: 31, machine: &machine)
  #expect(indexedCycleRead == nil)
  let indexedCycleStop = router.stop(counterIndex: 31, machine: &machine)
  #expect(indexedCycleStop == nil)

  let cycleArmed = router.armCycleCounter(machine: &machine)
  #expect(cycleArmed)
  let runningCycleRemoval = router.removeStoppedCycleCounter()
  #expect(runningCycleRemoval == .running)
  let stoppedCycle = router.stopCycleCounter(machine: &machine)
  #expect(stoppedCycle != nil)
  guard case .removed(let removed) = router.removeStoppedCycleCounter() else {
    Issue.record("stopped cycle-counter session was not removable")
    return
  }
  #expect(removed.counterIndex == 31)
  let absentCycleRemoval = router.removeStoppedCycleCounter()
  #expect(absentCycleRemoval == .absent)
  #expect(router.registeredCounters & ArmPMU.cycleCounterBit == 0)
}

@Test func overflowRouterAttributesCycleAndGeneralCounterBitsInOneArchitecturalBitmap() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let general = try #require(ArmPerformanceCounterSession(
    counterIndex: 0,
    event: try retiredInstructions(.kernel),
    mode: .sampling(period: 100),
    evidence: evidence))
  let cycle = try #require(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .sampling(period: 100), evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let generalInstalled = router.install(general)
  #expect(generalInstalled)
  let cycleInstalled = router.installCycleCounter(cycle)
  #expect(cycleInstalled)
  let generalArmed = router.arm(counterIndex: 0, machine: &machine)
  #expect(generalArmed)
  let cycleArmed = router.armCycleCounter(machine: &machine)
  #expect(cycleArmed)

  machine.execute(130, mode: .kernel)
  machine.executeCycles(130, mode: .kernel)
  let summary = router.serviceOverflowsWithCycleCounter(&machine)
  let expected = general.counterBit | ArmPMU.cycleCounterBit
  #expect(summary.pendingBits == expected)
  #expect(summary.restartedBits == expected)
  #expect(summary.unownedOverflowBits == 0)
  #expect(summary.foreignSessionBits == 0)
  #expect(summary.restartFailedBits == 0)
  #expect(machine.overflowStatus == 0)

  machine.overflowStatus = ArmPMU.cycleCounterBit | 2
  let runningCycleRemoval = router.removeStoppedCycleCounter()
  #expect(runningCycleRemoval == .running)
  machine.dropsWrites = true
  let stopped = router.stopCycleCounter(machine: &machine)
  #expect(stopped != nil)
  machine.dropsWrites = false
  guard case .removed = router.removeStoppedCycleCounter() else {
    Issue.record("cycle owner could not be removed for the unattributed-bit check")
    return
  }
  let unowned = router.serviceOverflowsWithCycleCounter(&machine)
  #expect(unowned.unownedOverflowBits & ArmPMU.cycleCounterBit != 0)
  #expect(machine.overflowStatus & ArmPMU.cycleCounterBit != 0)
}


@Test func cycleCounterPreservesIndexedLongWidthAndSamplingRemainderAcrossRearm() throws {
  var machine = CounterMachine()
  machine.debugFeature0 = UInt64(6) << 8
  machine.control |= ArmPMU.controlLongEventCounters
  let evidence = evidence(&machine)
  var session = try #require(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .sampling(period: 100), evidence: evidence))
  let armed = session.arm(&machine)
  #expect(armed)
  #expect(machine.control & ArmPMU.controlLongEventCounters != 0)
  machine.executeCycles(30, mode: .kernel)
  let stopped = session.stop(&machine)
  #expect(stopped.verifiedTotal == 30)
  #expect(session.samplePeriodElapsed == 30)
  let rearmed = session.arm(&machine)
  #expect(rearmed)
  #expect(machine.control & ArmPMU.controlLongEventCounters != 0)
  #expect(machine.cycleCounter == 0 &- UInt64(70))
  machine.executeCycles(70, mode: .kernel)
  #expect(machine.overflowStatus & ArmPMU.cycleCounterBit != 0)
  let restartedAfterRearm = session.serviceOverflow(&machine)
  #expect(restartedAfterRearm == .restarted)
  #expect(session.total == 100)
  #expect(session.samplePeriodElapsed == 0)
}

@Test func cycleCounterSamplingPublishesFrameEvidenceUnderArchitecturalBit31() throws {
  var machine = CounterMachine()
  let evidence = evidence(&machine)
  let cycle = try #require(ArmPerformanceCycleCounterSession(
    scope: .kernel, mode: .sampling(period: 100), evidence: evidence))
  var router = ArmPerformanceCounterOverflowRouter()
  let cycleInstalled = router.installCycleCounter(cycle)
  #expect(cycleInstalled)
  let cycleArmed = router.armCycleCounter(machine: &machine)
  #expect(cycleArmed)
  machine.executeCycles(110, mode: .kernel)

  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(0x1800), toByteOffset: 29 * 8, as: UInt64.self)
  base.storeBytes(of: UInt64(0xcccc_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }
  let window = try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
  let walker = try #require(ArmFramePointerCallChainWalker(window: window, depth: 8))
  var memory = SampleMemory(words: [0x1800: 0, 0x1808: 0xaaaa_0000])
  var sink = OverflowSampleSink(capacity: 1)
  let summary = router.serviceOverflowSamplesWithCycleCounter(
    &machine, frame: frame, walker: walker, memory: &memory, sink: &sink)
  #expect(summary.restartedBits == ArmPMU.cycleCounterBit)
  #expect(summary.acceptedSampleBits == ArmPMU.cycleCounterBit)
  let sample = try #require(sink.samples.first)
  #expect(sample.counterIndex == 31)
  #expect(sample.event.rawEvent == UInt16(ArmPMU.cpuCyclesEvent))
  #expect(sample.callChain[0] == 0xcccc_0000)
  #expect(sample.callChain[1] == 0xaaaa_0000)
}
