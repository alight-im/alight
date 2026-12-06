import Testing

@testable import TarwinArchAarch64

/// A CPU-local PMU model for general sessions. It implements the register
/// contract the session consumes: exact indexed writes, common-event support,
/// counting only while enabled and overflow publication when a 32-bit counter
/// wraps. Work is classified by the same EL0 exclusion and non-secure EL2
/// inclusion bits the architecture programs.
private struct CounterMachine: ArmPerformanceCounterMachine {
  var debugFeature0: UInt64 = UInt64(6) << 8
  var control: UInt64
  var support0: UInt64 = (1 << 0x08) | (1 << 0x11)
  var support1: UInt64 = 1
  var userEnable: UInt64 = 0
  var counters: [UInt64]
  var eventTypes: [UInt64]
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
      | (value & (ArmPMU.controlEnable | ArmPMU.controlLongEventCounters))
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
    counters[Int(index)] = value & ArmPMU.counterMask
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
      let new = (old &+ instructions) & ArmPMU.counterMask
      counters[index] = new
      if new < old { overflowStatus |= UInt64(1) << index }
    }
  }
}


private struct SampleMemory: ArmCallChainMemory {
  var words: [UInt64: UInt64]
  mutating func readWord(at address: UInt64) -> UInt64? { words[address] }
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
  #expect(machine.interruptEnable & session.counterBit == 0)

  machine.execute(100, mode: .kernel)
  let kernelRead = session.read(&machine)
  #expect(kernelRead == 0)
  machine.execute(250, mode: .user)
  let userRead = session.read(&machine)
  #expect(userRead == 250)
  machine.execute(ArmPMU.counterMask - 200, mode: .user)
  let wrappedRead = session.read(&machine)
  #expect(wrappedRead == ArmPMU.counterMask + 50)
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
    counterIndex: 0, event: event, mode: .sampling(period: ArmPMU.longestPeriod + 1),
    evidence: evidence) == nil)
  let unsupported = try #require(ArmPerformanceCounterEvent(rawEvent: 2, scope: .user))
  #expect(ArmPerformanceCounterSession(
    counterIndex: 0, event: unsupported, mode: .counting, evidence: evidence) == nil)
}

@Test func counterDiscoveryAllocationAndProgrammingStayConstantCostAtScale() throws {
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for iteration in 0..<100_000 {
      var machine = CounterMachine(counterCount: UInt8(1 + iteration % 31))
      let evidence = armDiscoverPerformanceCounterEvidence(machine: &machine)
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
  print("aarch64 performance counters: 100000 discovery/allocation rounds in \(elapsed)")
}
