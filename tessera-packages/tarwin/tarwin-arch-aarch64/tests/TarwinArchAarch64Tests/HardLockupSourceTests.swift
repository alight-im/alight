import Testing

@testable import TarwinArchAarch64

/// A CPU-local PMUv3 model. It implements only the architectural behavior the
/// watchdog relies on: general counters are 32 bits, enabled counters count
/// while PMCR.E is set, overflow is sticky in PMOVS and the per-counter
/// interrupt enable decides whether that overflow is delivered.
private struct Machine: ArmPerformanceMonitorMachine {
  var debugFeature0: UInt64
  var control: UInt64
  var commonEventSupport0: UInt64 = UInt64(1) << ArmPMU.cpuCyclesEvent
  var userEnable: UInt64 = 0xf
  var counters: [UInt64]
  var eventTypes: [UInt64]
  var counterEnable: UInt64 = 0
  var interruptEnable: UInt64 = 0
  var overflowStatus: UInt64 = 0
  var delivered = 0
  var dropsWrites = false
  var writes = 0

  init(counterCount: UInt8 = 4, pmuVersion: UInt64 = 4) {
    debugFeature0 = pmuVersion << 8
    control = (UInt64(counterCount) << 11) | ArmPMU.controlLongEventCounters
    counters = [UInt64](repeating: 0, count: Int(counterCount))
    eventTypes = [UInt64](repeating: 0, count: Int(counterCount))
  }

  mutating func readDebugFeature0() -> UInt64 { debugFeature0 }
  mutating func readControl() -> UInt64 { control }
  mutating func writeControl(_ value: UInt64) {
    writes += 1
    if !dropsWrites {
      control = (control & (0x1f << 11))
        | (value & (ArmPMU.controlEnable | ArmPMU.controlLongEventCounters))
    }
  }
  mutating func readCommonEventSupport0() -> UInt64 { commonEventSupport0 }
  mutating func readUserEnable() -> UInt64 { userEnable }
  mutating func writeUserEnable(_ value: UInt64) {
    writes += 1
    if !dropsWrites { userEnable = value }
  }
  mutating func readEventCounter(_ index: UInt8) -> UInt64 {
    index < counters.count ? counters[Int(index)] : 0
  }
  mutating func writeEventCounter(_ index: UInt8, _ value: UInt64) {
    guard index < counters.count else { return }
    writes += 1
    if !dropsWrites { counters[Int(index)] = control & ArmPMU.controlLongEventCounters != 0 ? value : value & ArmPMU.counterMask }
  }
  mutating func readEventType(_ index: UInt8) -> UInt64 {
    index < eventTypes.count ? eventTypes[Int(index)] : 0
  }
  mutating func writeEventType(_ index: UInt8, _ value: UInt64) {
    guard index < eventTypes.count else { return }
    writes += 1
    if !dropsWrites { eventTypes[Int(index)] = value }
  }
  mutating func readCounterEnable() -> UInt64 { counterEnable }
  mutating func writeCounterEnableSet(_ bits: UInt64) {
    writes += 1
    if !dropsWrites { counterEnable |= bits }
  }
  mutating func writeCounterEnableClear(_ bits: UInt64) {
    writes += 1
    if !dropsWrites { counterEnable &= ~bits }
  }
  mutating func readInterruptEnable() -> UInt64 { interruptEnable }
  mutating func writeInterruptEnableSet(_ bits: UInt64) {
    writes += 1
    if !dropsWrites { interruptEnable |= bits }
  }
  mutating func writeInterruptEnableClear(_ bits: UInt64) {
    writes += 1
    if !dropsWrites { interruptEnable &= ~bits }
  }
  mutating func readOverflowStatus() -> UInt64 { overflowStatus }
  mutating func writeOverflowClear(_ bits: UInt64) {
    writes += 1
    if !dropsWrites { overflowStatus &= ~bits }
  }

  /// The CPU runs for `cycles` processor cycles.
  mutating func run(_ cycles: UInt64) {
    guard control & ArmPMU.controlEnable != 0 else { return }
    for index in counters.indices where counterEnable & (UInt64(1) << index) != 0 {
      let old = counters[index]
      let mask = control & ArmPMU.controlLongEventCounters != 0 ? UInt64.max : ArmPMU.counterMask
      let new = (old &+ cycles) & mask
      counters[index] = new
      if new < old {
        overflowStatus |= UInt64(1) << index
        if interruptEnable & (UInt64(1) << index) != 0 { delivered += 1 }
      }
    }
  }
}

private func configuredSource(
  _ machine: inout Machine, nanoseconds: UInt64 = 1000
) throws -> ArmHardLockupSource {
  try #require(
    ArmHardLockupSource.configure(
      nanoseconds: nanoseconds, countsPerSecond: 1_000_000_000, machine: &machine))
}

@Test func discoveryUsesTheHighestImplementedCycleCapableEventCounter() throws {
  var machine = Machine(counterCount: 4)
  let source = try configuredSource(&machine)
  #expect(source.counter.index == 3)
  #expect(source.period == 1000)
  #expect(machine.userEnable == 0)
  #expect(machine.eventTypes[3] == ArmPMU.lockupEventType)
  #expect(machine.eventTypes[0...2].allSatisfy { $0 == 0 })
  #expect(machine.counterEnable == 0)
  #expect(machine.interruptEnable == 0)

  var noPMU = Machine()
  noPMU.debugFeature0 = 0
  #expect(ArmHardLockupSource.configure(nanoseconds: 1, countsPerSecond: 1, machine: &noPMU) == nil)
  var implementationDefined = Machine()
  implementationDefined.debugFeature0 = 0xf << 8
  #expect(
    ArmHardLockupSource.configure(nanoseconds: 1, countsPerSecond: 1, machine: &implementationDefined)
      == nil)
  var noCounters = Machine(counterCount: 0)
  #expect(ArmHardLockupSource.configure(nanoseconds: 1, countsPerSecond: 1, machine: &noCounters) == nil)
  var noCycles = Machine()
  noCycles.commonEventSupport0 = 0
  #expect(ArmHardLockupSource.configure(nanoseconds: 1, countsPerSecond: 1, machine: &noCycles) == nil)
}


@Test func machineWideWidthPolicyCanConstrainLongHardwareAndNeverInventsLongSupport() throws {
  var wideMachine = Machine(pmuVersion: 6)
  let constrained = try #require(ArmHardLockupSource.configure(
    nanoseconds: 1000, countsPerSecond: 1_000_000_000,
    machine: &wideMachine, requiredWidth: .bits32))
  #expect(constrained.counter.width == .bits32)
  #expect(constrained.arm(&wideMachine))
  #expect(wideMachine.control & ArmPMU.controlLongEventCounters == 0)

  var narrowMachine = Machine(pmuVersion: 4)
  #expect(ArmHardLockupSource.configure(
    nanoseconds: 1000, countsPerSecond: 1_000_000_000,
    machine: &narrowMachine, requiredWidth: .bits64) == nil)
}

@Test func periodConversionIsExactAndFailClosed() {
  #expect(ArmHardLockupSource.period(nanoseconds: 4_500_000_000, countsPerSecond: 3_000_000_000) == 13_500_000_000)
  #expect(ArmHardLockupSource.period(nanoseconds: 1_500_000_001, countsPerSecond: 2_999_999_999) == 4_500_000_001)
  #expect(ArmHardLockupSource.period(nanoseconds: 0, countsPerSecond: 1) == nil)
  #expect(ArmHardLockupSource.period(nanoseconds: 1, countsPerSecond: 0) == nil)
  #expect(ArmHardLockupSource.period(nanoseconds: 1, countsPerSecond: 1) == nil)
  #expect(ArmHardLockupSource.period(nanoseconds: .max, countsPerSecond: .max) == nil)
}


@Test func pmuv3p5HeartbeatUsesLongCounterMode() throws {
  var machine = Machine(pmuVersion: 6)
  let source = try configuredSource(&machine)
  #expect(source.counter.width == .bits64)
  #expect(source.arm(&machine))
  #expect(machine.control & ArmPMU.controlLongEventCounters != 0)
  machine.writeEventCounter(source.counter.index, UInt64.max - source.period)
  machine.writeOverflowClear(source.counter.bit)
  machine.writeInterruptEnableSet(source.counter.bit)
  machine.writeCounterEnableSet(source.counter.bit)
  machine.run(source.period + 1)
  #expect(machine.delivered == 1)
  #expect(machine.counters[Int(source.counter.index)] == 0)
}

@Test func anArmedSourceInterruptsOncePerPeriodOfUnhaltedCycles() throws {
  var machine = Machine()
  let source = try configuredSource(&machine)
  machine.control |= ArmPMU.controlEnable
  machine.run(2000)
  #expect(machine.delivered == 0)
  #expect(source.claim(&machine) == .anotherOverflow)

  #expect(source.arm(&machine))
  #expect(machine.control & ArmPMU.controlEnable != 0)
  #expect(machine.control & ArmPMU.controlLongEventCounters == 0)
  #expect(machine.counterEnable & source.counter.bit != 0)
  #expect(machine.interruptEnable & source.counter.bit != 0)
  for round in 1...3 {
    machine.run(999)
    #expect(machine.delivered == round - 1)
    machine.run(1)
    #expect(machine.delivered == round)
    #expect(source.claim(&machine) == .heartbeat)
    #expect(source.claim(&machine) == .anotherOverflow)
  }

  source.disarm(&machine)
  machine.run(1_000_000)
  #expect(machine.delivered == 3)
  #expect(source.claim(&machine) == .anotherOverflow)
  #expect(source.arm(&machine))
  machine.run(1000)
  #expect(machine.delivered == 4)
  #expect(source.claim(&machine) == .heartbeat)
}

@Test func anotherCountersOverflowIsLeftForItsOwner() throws {
  var machine = Machine()
  let source = try configuredSource(&machine)
  #expect(source.arm(&machine))
  let other = source.counter.index == 0 ? UInt8(1) : 0
  machine.counterEnable |= UInt64(1) << other
  machine.interruptEnable |= UInt64(1) << other
  machine.counters[Int(other)] = ArmPMU.counterMask
  machine.run(1)
  #expect(machine.overflowStatus & (UInt64(1) << other) != 0)

  let writes = machine.writes
  let overflow = machine.overflowStatus
  let counterEnable = machine.counterEnable
  #expect(source.claim(&machine) == .anotherOverflow)
  #expect(machine.writes == writes)
  #expect(machine.overflowStatus == overflow)
  #expect(machine.counterEnable == counterEnable)

  machine.run(999)
  #expect(source.claim(&machine) == .heartbeat)
  #expect(machine.overflowStatus & (UInt64(1) << other) != 0)
}

@Test func aDisarmedOrRefusedCounterIsNotRestartedByTheHandler() throws {
  var machine = Machine()
  let source = try configuredSource(&machine, nanoseconds: 100)
  #expect(source.arm(&machine))
  machine.run(100)
  source.disarm(&machine)
  let writes = machine.writes
  #expect(source.claim(&machine) == .anotherOverflow)
  #expect(machine.writes == writes)
  #expect(machine.overflowStatus & source.counter.bit != 0)

  var refused = Machine()
  let second = try configuredSource(&refused, nanoseconds: 100)
  #expect(second.arm(&refused))
  refused.run(100)
  refused.control &= ~ArmPMU.controlEnable
  refused.control |= ArmPMU.controlLongEventCounters
  #expect(second.claim(&refused) == .heartbeat)
  #expect(refused.control & ArmPMU.controlEnable != 0)
  #expect(refused.control & ArmPMU.controlLongEventCounters == 0)

  refused.run(100)
  refused.dropsWrites = true
  #expect(second.claim(&refused) == .heartbeatWithoutRestart)
  #expect(refused.overflowStatus & second.counter.bit != 0)

  var filteredOut = Machine()
  let third = try configuredSource(&filteredOut, nanoseconds: 100)
  #expect(third.arm(&filteredOut))
  filteredOut.run(100)
  filteredOut.eventTypes[Int(third.counter.index)] |= 1 << 28
  #expect(third.claim(&filteredOut) == .anotherOverflow)
  #expect(filteredOut.overflowStatus & third.counter.bit != 0)
}

@Test func aDroppedArmWriteLeavesTheCounterAndInterruptOff() throws {
  var machine = Machine()
  let source = try configuredSource(&machine)
  machine.dropsWrites = true
  #expect(!source.arm(&machine))
  #expect(machine.counterEnable == 0)
  #expect(machine.interruptEnable == 0)
}

@Test func watchdogCounterConfigurationRunsAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<100_000 {
      var machine = Machine(counterCount: UInt8(1 + i % 31), pmuVersion: [1, 4, 5, 6, 7, 8, 9][i % 7])
      if let source = ArmHardLockupSource.configure(
        nanoseconds: UInt64(1000 + i % 100), countsPerSecond: 1_000_000_000, machine: &machine)
      {
        sum &+= UInt64(source.counter.index) &+ source.period
      }
    }
  }
  #expect(sum != 0)
  print("aarch64 hard-lockup source: 100000 configurations in \(elapsed)")
}
