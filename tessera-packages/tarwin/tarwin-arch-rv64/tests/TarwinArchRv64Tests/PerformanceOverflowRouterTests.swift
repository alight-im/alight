import TarwinArchRv64
import Testing

/// An hpmcounter/SBI model precise enough to expose stop, acknowledge and
/// restart ordering. Logical indices zero...31 name the same-numbered
/// hpmcounter CSRs in these tests, which keeps exact bit attribution simple.
private struct OverflowMachine: Rv64PerformanceCounterMachine {
  struct Counter {
    var csr: UInt16
    var width: UInt8
    var event: UInt64?
    var started = false
    var value: UInt64 = 0
    var overflowed = false

    var mask: UInt64 { width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1 }
    var modulus: UInt64? { width == 64 ? nil : UInt64(1) << UInt64(width) }
    var hpm: UInt8? { UInt8(csr - 0xc00) }
  }

  var counters: [Counter]
  var sip: UInt64 = 0
  var sie: UInt64 = 0
  var operations: [String] = []
  var failStarts = false
  var failStops = false
  var unreadableHpms: Set<UInt8> = []

  init(width: UInt8 = 32) {
    counters = (0..<32).map {
      Counter(csr: UInt16(0xc00 + $0), width: width, event: Rv64PerformanceEvent.general(.instructions).index)
    }
  }

  mutating func pmuPresent() -> Bool { true }
  mutating func pmuCounterCount() -> UInt64? { UInt64(counters.count) }
  mutating func pmuCounterInfo(_ counter: UInt64) -> UInt64? {
    guard counter < UInt64(counters.count) else { return nil }
    let one = counters[Int(counter)]
    return UInt64(one.csr) | (UInt64(one.width - 1) << 12)
  }
  mutating func pmuConfigureMatching(
    base: UInt64, mask: UInt64, flags: UInt64, event: UInt64, eventData: UInt64
  ) -> UInt64? {
    guard mask != 0, mask & (mask - 1) == 0 else { return nil }
    let logical = base + UInt64(mask.trailingZeroBitCount)
    guard logical < UInt64(counters.count) else { return nil }
    counters[Int(logical)].event = event
    return logical
  }

  mutating func pmuStartCounter(
    base: UInt64, mask: UInt64, flags: UInt64, initialValue: UInt64
  ) -> Int64 {
    guard !failStarts, mask != 0, mask & (mask - 1) == 0 else { return -3 }
    let index = Int(base) + mask.trailingZeroBitCount
    guard index >= 0, index < counters.count, counters[index].event != nil,
      !counters[index].started
    else { return -3 }
    if flags & Rv64PMU.startSetInitialValue != 0 {
      counters[index].value = initialValue & counters[index].mask
    }
    if sip & Rv64InterruptEnable.counterOverflow == 0 { counters[index].overflowed = false }
    counters[index].started = true
    operations.append("start\(index)")
    return 0
  }

  mutating func pmuStopCounter(base: UInt64, mask: UInt64, flags: UInt64) -> Int64 {
    guard !failStops, mask != 0, mask & (mask - 1) == 0 else { return -3 }
    let index = Int(base) + mask.trailingZeroBitCount
    guard index >= 0, index < counters.count, counters[index].started else {
      return Rv64PMU.errorAlreadyStopped
    }
    counters[index].started = false
    if flags & Rv64PMU.stopReset != 0 { counters[index].event = nil }
    operations.append("stop\(index)")
    return 0
  }

  mutating func readSCounterOverflow() -> UInt64 {
    var word: UInt64 = 0
    for counter in counters where counter.overflowed {
      word |= UInt64(1) << UInt64(counter.hpm ?? 0)
    }
    return word
  }

  mutating func readInterruptPending() -> UInt64 { sip }

  mutating func clearCounterOverflowPending() {
    sip &= ~Rv64InterruptEnable.counterOverflow
    operations.append("clear")
  }

  mutating func enableCounterOverflowInterrupt() {
    sie |= Rv64InterruptEnable.counterOverflow
  }

  mutating func pmuReadHpmCounter(_ hpmIndex: UInt8) -> UInt64? {
    guard !unreadableHpms.contains(hpmIndex), hpmIndex < 32 else { return nil }
    return counters[Int(hpmIndex)].value
  }

  mutating func run(_ events: UInt64, hpm: UInt8? = nil) {
    for index in counters.indices where counters[index].started {
      if let hpm, index != Int(hpm) { continue }
      let mask = counters[index].mask
      let before = counters[index].value & mask
      let overflowed: Bool
      if let modulus = counters[index].modulus {
        let sum = before + events
        counters[index].value = sum & mask
        overflowed = sum >= modulus
      } else {
        let (sum, carry) = before.addingReportingOverflow(events)
        counters[index].value = sum
        overflowed = carry
      }
      if overflowed, !counters[index].overflowed {
        counters[index].overflowed = true
        sip |= Rv64InterruptEnable.counterOverflow
      }
    }
  }
}

private struct OverflowSink: Rv64PerformanceCounterOverflowSampleSink {
  var samples: [RvPerformanceSampleEvidence] = []
  var accepts = true

  mutating func consumeOverflowSample(_ sample: RvPerformanceSampleEvidence) -> Bool {
    guard accepts else { return false }
    samples.append(sample)
    return true
  }
}

private struct RouterChainMemory: RvCallChainMemory {
  var words: [UInt64: UInt64]
  var reads: [UInt64] = []

  mutating func readWord(at address: UInt64) -> UInt64? {
    reads.append(address)
    return words[address]
  }
}

private func routerUser(_ offset: UInt64) -> UInt64 { 0x0000_0001_0000_0000 + offset }

private func routerProgram(
  hpm: UInt8 = 3,
  width: UInt8 = 32,
  period: UInt64 = 100
) -> Rv64PerformanceCounterProgram? {
  guard let counter = Rv64PerformanceCounter(logicalIndex: UInt64(hpm), hpmIndex: hpm, width: width)
  else { return nil }
  return Rv64PerformanceCounterProgram(
    counter: counter,
    event: .general(.instructions),
    privilege: .user,
    period: period)
}

private func withRouterTrapFrame(
  pc: UInt64,
  fp: UInt64,
  ssp: UInt64,
  _ body: (borrowing Rv64TrapFrame) -> Void
) {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize,
    alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: storage.baseAddress!)))
  else {
    Issue.record("router trap-frame fixture construction failed")
    return
  }
  frame.storeWord(Rv64TrapLayout.sepc, pc)
  frame.storeWord(Rv64TrapLayout.s0, fp)
  frame.storeWord(Rv64TrapLayout.sstatus, 0)
  frame.storeWord(Rv64TrapLayout.userSSP, ssp)
  body(frame)
}

@Test func rv64OverflowRouterOwnsCounterLifecycle() throws {
  var machine = OverflowMachine()
  let program = try #require(routerProgram())
  let hpm = program.counter.hpmIndex
  var ownership = Rv64CounterOverflowOwnership()
  #expect({ ownership.acquireProfiling(hpm) }())
  var router = Rv64PerformanceCounterOverflowRouter()
  #expect({ router.install(Rv64ProfiledCounter(program: program)) }())
  #expect(!({ router.install(Rv64ProfiledCounter(program: program)) }()))
  #expect(router.contains(hpmIndex: hpm))

  #expect({ router.start(hpmIndex: hpm, machine: &machine) }())
  machine.run(40, hpm: hpm)
  #expect(({ router.read(hpmIndex: hpm, machine: &machine) }()) == 40)
  #expect(({ router.pause(hpmIndex: hpm, machine: &machine) }()) == 40)
  let stoppedValue = machine.counters[Int(hpm)].value
  machine.run(1000, hpm: hpm)
  #expect(machine.counters[Int(hpm)].value == stoppedValue)
  #expect({ router.resume(hpmIndex: hpm, machine: &machine) }())
  machine.run(5, hpm: hpm)
  #expect(({ router.read(hpmIndex: hpm, machine: &machine) }()) == 45)

  #expect({ router.release(hpmIndex: hpm, machine: &machine, ownership: &ownership) }())
  #expect(!router.contains(hpmIndex: hpm))
  #expect(ownership.owner(ofHpm: hpm) == .unowned)
}

@Test func rv64OverflowServiceStopsCapturesAcknowledgesThenRestartsSamplingCounter() throws {
  var machine = OverflowMachine()
  let program = try #require(routerProgram(period: 100))
  let hpm = program.counter.hpmIndex
  var router = Rv64PerformanceCounterOverflowRouter()
  #expect({ router.install(Rv64ProfiledCounter(program: program)) }())
  #expect({ router.start(hpmIndex: hpm, machine: &machine) }())
  machine.run(235, hpm: hpm)
  let pending = UInt32(machine.readSCounterOverflow())
  #expect(pending == program.counter.overflowBit)

  let stackBase = routerUser(0x4000_0000)
  let shadowBase = routerUser(0x5000_0000)
  let fp = stackBase + 0x500
  let ssp = shadowBase + 0x100
  let frameWalker = try #require(
    RvFramePointerCallChainWalker(
      stack: stackBase..<(stackBase + 0x1000), privilege: .user, depth: 8))
  let shadowWalker = try #require(
    RvShadowCallChainWalker(
      shadow: shadowBase..<(shadowBase + 0x108), privilege: .user, depth: 8))
  var memory = RouterChainMemory(words: [
    fp - 16: 0,
    fp - 8: routerUser(0x3100),
    ssp: routerUser(0x4100),
  ])
  var shadowMemory = RouterChainMemory(words: [ssp: routerUser(0x4100)])
  var sink = OverflowSink()

  var summary = Rv64PerformanceCounterOverflowServiceSummary()
  withRouterTrapFrame(pc: routerUser(0x1200), fp: fp, ssp: ssp) { frame in
    summary = router.serviceOverflowSamplesWithShadow(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      frameWalker: frameWalker,
      frameMemory: &memory,
      shadowWalker: shadowWalker,
      shadowMemory: &shadowMemory,
      sink: &sink)
  }

  #expect(summary.pendingBits == program.counter.overflowBit)
  #expect(summary.stoppedBits == program.counter.overflowBit)
  #expect(summary.acknowledgedSharedInterrupt)
  #expect(summary.restartedBits == program.counter.overflowBit)
  #expect(summary.acceptedSampleBits == program.counter.overflowBit)
  #expect(summary.lostSampleBits == 0)
  #expect(machine.sip & Rv64InterruptEnable.counterOverflow == 0)
  #expect(machine.counters[Int(hpm)].started)
  #expect(machine.operations == ["start3", "stop3", "clear", "start3"])

  let sample = try #require(sink.samples.first)
  #expect(sample.hpmIndex == hpm)
  #expect(sample.sampleOrdinal == 2)
  #expect(sample.frameCallChain.termination == .completed)
  #expect(sample.frameCallChain.count == 2)
  #expect(sample.frameCallChain[0] == routerUser(0x1200))
  #expect(sample.frameCallChain[1] == routerUser(0x3100))
  #expect(sample.shadowCallChain?.termination == .completed)
  #expect(sample.shadowCallChain?.count == 1)
  #expect(sample.shadowCallChain?[0] == routerUser(0x4100))

  machine.run(65, hpm: hpm)
  #expect(machine.readSCounterOverflow() & UInt64(program.counter.overflowBit) != 0)
}

@Test func rv64OverflowSampleLossIsExactButCounterStillRestarts() throws {
  var machine = OverflowMachine()
  let program = try #require(routerProgram(period: 100))
  let hpm = program.counter.hpmIndex
  var router = Rv64PerformanceCounterOverflowRouter()
  #expect({ router.install(Rv64ProfiledCounter(program: program)) }())
  #expect({ router.start(hpmIndex: hpm, machine: &machine) }())
  machine.run(100, hpm: hpm)
  let pending = UInt32(machine.readSCounterOverflow())

  let stackBase = routerUser(0x4100_0000)
  let fp = stackBase + 0x500
  let walker = try #require(
    RvFramePointerCallChainWalker(
      stack: stackBase..<(stackBase + 0x1000), privilege: .user, depth: 8))
  // No frame words are readable, so the frame chain terminates as unreadable
  // evidence rather than becoming a complete caller chain.
  var memory = RouterChainMemory(words: [:])
  var sink = OverflowSink()
  sink.accepts = false
  var summary = Rv64PerformanceCounterOverflowServiceSummary()
  withRouterTrapFrame(pc: routerUser(0x1200), fp: fp, ssp: 0) { frame in
    summary = router.serviceOverflowSamples(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      frameWalker: walker,
      frameMemory: &memory,
      sink: &sink)
  }

  #expect(summary.stoppedBits == program.counter.overflowBit)
  #expect(summary.restartedBits == program.counter.overflowBit)
  #expect(summary.acceptedSampleBits == 0)
  #expect(summary.lostSampleBits == program.counter.overflowBit)
  #expect(machine.counters[Int(hpm)].started)
  #expect(sink.samples.isEmpty)
}

@Test func rv64CountingOverflowServiceRefusesSamplingAndFoldsCountingCheckpoints() throws {
  var machine = OverflowMachine()
  let samplingProgram = try #require(routerProgram(hpm: 3, period: 100))
  var samplingRouter = Rv64PerformanceCounterOverflowRouter()
  #expect({ samplingRouter.install(Rv64ProfiledCounter(program: samplingProgram)) }())
  #expect({ samplingRouter.start(hpmIndex: 3, machine: &machine) }())
  machine.run(100, hpm: 3)
  let samplingPending = UInt32(machine.readSCounterOverflow())
  let refused = samplingRouter.serviceCountingOverflows(
    pendingOverflows: samplingPending, machine: &machine)
  #expect(refused.sampleCaptureRequiredBits == samplingProgram.counter.overflowBit)
  #expect(refused.stoppedBits == 0)
  #expect(!refused.acknowledgedSharedInterrupt)
  #expect(machine.counters[3].started)

  var countingMachine = OverflowMachine()
  let countingProgram = try #require(routerProgram(hpm: 4, period: 0))
  var countingRouter = Rv64PerformanceCounterOverflowRouter()
  #expect({ countingRouter.install(Rv64ProfiledCounter(program: countingProgram)) }())
  #expect({ countingRouter.start(hpmIndex: 4, machine: &countingMachine) }())
  countingMachine.run(countingProgram.overflowPeriod + 35, hpm: 4)
  let countingPending = UInt32(countingMachine.readSCounterOverflow())
  let summary = countingRouter.serviceCountingOverflows(
    pendingOverflows: countingPending, machine: &countingMachine)
  #expect(summary.sampleCaptureRequiredBits == 0)
  #expect(summary.stoppedBits == countingProgram.counter.overflowBit)
  #expect(summary.restartedBits == countingProgram.counter.overflowBit)
  #expect(summary.acceptedSampleBits == 0)
  #expect(summary.lostSampleBits == 0)
  #expect(summary.acknowledgedSharedInterrupt)
  #expect(countingRouter.counter(hpmIndex: 4)?.total == countingProgram.overflowPeriod + 35)
  #expect(countingMachine.counters[4].started)
}

@Test func rv64OverflowRouterDoesNotAcknowledgeForeignOnlyEvidence() throws {
  var machine = OverflowMachine()
  let program = try #require(routerProgram(hpm: 3, period: 0))
  var router = Rv64PerformanceCounterOverflowRouter()
  #expect({ router.install(Rv64ProfiledCounter(program: program)) }())
  #expect({ router.start(hpmIndex: 3, machine: &machine) }())
  machine.counters[4].overflowed = true
  machine.sip |= Rv64InterruptEnable.counterOverflow
  let foreignBit = UInt32(1) << 4
  let summary = router.serviceCountingOverflows(
    pendingOverflows: foreignBit, machine: &machine)
  #expect(summary.pendingBits == foreignBit)
  #expect(summary.unownedOverflowBits == foreignBit)
  #expect(summary.stoppedBits == 0)
  #expect(!summary.acknowledgedSharedInterrupt)
  #expect(machine.sip & Rv64InterruptEnable.counterOverflow != 0)
}

@Test func rv64OverflowRouterRestartAndReadFailuresRemainExact() throws {
  var machine = OverflowMachine()
  let program = try #require(routerProgram(hpm: 3, period: 0))
  var router = Rv64PerformanceCounterOverflowRouter()
  #expect({ router.install(Rv64ProfiledCounter(program: program)) }())
  #expect({ router.start(hpmIndex: 3, machine: &machine) }())
  machine.run(program.overflowPeriod, hpm: 3)
  machine.failStarts = true
  let summary = router.serviceCountingOverflows(
    pendingOverflows: UInt32(machine.readSCounterOverflow()), machine: &machine)
  #expect(summary.stoppedBits == program.counter.overflowBit)
  #expect(summary.acknowledgedSharedInterrupt)
  #expect(summary.restartFailedBits == program.counter.overflowBit)
  #expect(summary.restartedBits == 0)
  #expect(!machine.counters[3].started)

  var unreadableMachine = OverflowMachine()
  let unreadableProgram = try #require(routerProgram(hpm: 3, period: 0))
  var unreadableRouter = Rv64PerformanceCounterOverflowRouter()
  #expect({ unreadableRouter.install(Rv64ProfiledCounter(program: unreadableProgram)) }())
  #expect({ unreadableRouter.start(hpmIndex: 3, machine: &unreadableMachine) }())
  unreadableMachine.run(unreadableProgram.overflowPeriod, hpm: 3)
  unreadableMachine.unreadableHpms.insert(3)
  let unreadableSummary = unreadableRouter.serviceCountingOverflows(
    pendingOverflows: UInt32(unreadableMachine.readSCounterOverflow()),
    machine: &unreadableMachine)
  #expect(unreadableSummary.stopFailedBits == unreadableProgram.counter.overflowBit)
  #expect(unreadableSummary.stoppedBits == 0)
  #expect(!unreadableSummary.acknowledgedSharedInterrupt)
}

@Test func rv64SharedInterruptClaimsWatchdogBeforeServicingSameGenerationProfiling() throws {
  var machine = OverflowMachine()
  var ownership = Rv64CounterOverflowOwnership()
  #expect({ ownership.reserveHardLockup(31) }())
  #expect({ ownership.acquireProfiling(3) }())

  let widthMinusOne = UInt64(31) << 12
  let info = Rv64PMUCounterInfo(rawValue: 0xc1f | widthMinusOne)
  let lockupCounter = try #require(Rv64LockupCounter(logicalIndex: 31, info: info))
  let watchdog = try #require(
    Rv64HardLockupSource(counter: lockupCounter, event: .cpuCycles, period: 100))
  machine.counters[31].event = Rv64PMU.cpuCyclesEvent
  #expect(watchdog.arm(&machine))

  let program = try #require(routerProgram(hpm: 3, period: 100))
  var router = Rv64PerformanceCounterOverflowRouter()
  #expect({ router.install(Rv64ProfiledCounter(program: program)) }())
  #expect({ router.start(hpmIndex: 3, machine: &machine) }())
  machine.run(100, hpm: 31)
  machine.run(235, hpm: 3)

  let stackBase = routerUser(0x4300_0000)
  let walker = try #require(
    RvFramePointerCallChainWalker(
      stack: stackBase..<(stackBase + 0x1000), privilege: .user, depth: 8))
  var memory = RouterChainMemory(words: [:])
  var sink = OverflowSink()
  var result = Rv64CounterOverflowInterruptResult.spurious
  withRouterTrapFrame(pc: routerUser(0x1200), fp: 0, ssp: 0) { frame in
    result = router.serviceInterruptSamples(
      ownership: ownership,
      hardLockup: watchdog,
      machine: &machine,
      frame: frame,
      frameWalker: walker,
      frameMemory: &memory,
      sink: &sink)
  }

  guard case .completed(let summary) = result else {
    Issue.record("combined watchdog/profiling generation was not exactly completed")
    return
  }
  #expect(summary.attribution.hardLockup)
  #expect(summary.attribution.profilingMask == program.counter.overflowBit)
  #expect(summary.hardLockupClaim == .heartbeat)
  #expect(!summary.missingHardLockupOwner)
  #expect(summary.counterSummary.acceptedSampleBits == program.counter.overflowBit)
  #expect(summary.counterSummary.restartedBits == program.counter.overflowBit)
  #expect(machine.counters[31].started)
  #expect(machine.counters[3].started)
  #expect(machine.operations == [
    "start31", "start3", "stop31", "clear", "start31", "stop3", "clear", "start3",
  ])
  #expect(sink.samples.count == 1)
  #expect(sink.samples[0].hpmIndex == 3)
  #expect(sink.samples[0].sampleOrdinal == 2)
}

@Test func rv64SharedInterruptKeepsMissingWatchdogAndForeignEvidenceExact() throws {
  var machine = OverflowMachine()
  var ownership = Rv64CounterOverflowOwnership()
  #expect({ ownership.reserveHardLockup(31) }())
  #expect({ ownership.acquireProfiling(3) }())
  machine.counters[31].event = Rv64PMU.cpuCyclesEvent
  machine.counters[31].started = true
  machine.counters[31].value = UInt64.max - 99

  let program = try #require(routerProgram(hpm: 3, period: 100))
  var router = Rv64PerformanceCounterOverflowRouter()
  #expect({ router.install(Rv64ProfiledCounter(program: program)) }())
  #expect({ router.start(hpmIndex: 3, machine: &machine) }())
  machine.run(100, hpm: 31)
  machine.run(100, hpm: 3)

  let stackBase = routerUser(0x4400_0000)
  let walker = try #require(
    RvFramePointerCallChainWalker(
      stack: stackBase..<(stackBase + 0x1000), privilege: .user, depth: 8))
  var memory = RouterChainMemory(words: [:])
  var sink = OverflowSink()
  var result = Rv64CounterOverflowInterruptResult.spurious
  withRouterTrapFrame(pc: routerUser(0x1200), fp: 0, ssp: 0) { frame in
    result = router.serviceInterruptSamples(
      ownership: ownership,
      hardLockup: nil,
      machine: &machine,
      frame: frame,
      frameWalker: walker,
      frameMemory: &memory,
      sink: &sink)
  }

  guard case .foreignSource(let summary) = result else {
    Issue.record("missing watchdog owner did not remain foreign evidence")
    return
  }
  #expect(summary.missingHardLockupOwner)
  #expect(summary.hardLockupClaim == nil)
  #expect(summary.counterSummary.acceptedSampleBits == program.counter.overflowBit)
  #expect(sink.samples.count == 1)

  var foreignMachine = OverflowMachine()
  foreignMachine.counters[4].overflowed = true
  foreignMachine.sip |= Rv64InterruptEnable.counterOverflow
  var foreignRouter = Rv64PerformanceCounterOverflowRouter()
  var foreignMemory = RouterChainMemory(words: [:])
  var foreignSink = OverflowSink()
  var foreignResult = Rv64CounterOverflowInterruptResult.spurious
  withRouterTrapFrame(pc: routerUser(0x1200), fp: 0, ssp: 0) { frame in
    foreignResult = foreignRouter.serviceInterruptSamples(
      ownership: Rv64CounterOverflowOwnership(),
      hardLockup: nil,
      machine: &foreignMachine,
      frame: frame,
      frameWalker: walker,
      frameMemory: &foreignMemory,
      sink: &foreignSink)
  }
  guard case .machineFault(let attribution) = foreignResult else {
    Issue.record("foreign-only counter evidence was not a machine fault")
    return
  }
  #expect(attribution.foreignMask == (UInt32(1) << 4))
  #expect(foreignMachine.sip & Rv64InterruptEnable.counterOverflow != 0)
}
