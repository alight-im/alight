import Testing

@testable import TarwinArchAarch64

/// A CPU-local PMUv3 model with instruction retirement in two privilege
/// modes. It models only the architectural behavior the meter consumes:
/// enabled counters count while PMCR.E is set, PMEVTYPER's EL0/EL1 exclusion
/// and non-secure EL2 inclusion decide whether work counts, and counter
/// values wrap at thirty-two bits when long counters are off.
private struct MeterMachine: ArmPerformanceMonitorMachine {
  var debugFeature0: UInt64
  var control: UInt64
  var commonEventSupport0: UInt64 = UInt64(1) << ArmInstructionMeterEvent.retiredInstructions
  var userEnable: UInt64 = 0xf
  var counters: [UInt64]
  var eventTypes: [UInt64]
  var counterEnable: UInt64 = 0
  var interruptEnable: UInt64 = 0
  var overflowStatus: UInt64 = 0
  var dropsWrites = false
  var writes = 0

  init(counterCount: UInt8 = 4, pmuVersion: UInt64 = 4) {
    debugFeature0 = pmuVersion << 8
    control = UInt64(counterCount) << 11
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

  private func countsKernelWork(_ type: UInt64) -> Bool {
    type & 0xffff == ArmInstructionMeterEvent.retiredInstructions
      && type & ArmPMU.includeEL2 != 0
  }

  private func countsUserWork(_ type: UInt64) -> Bool {
    type & 0xffff == ArmInstructionMeterEvent.retiredInstructions
      && type & ArmPMU.excludeEL0 == 0
  }

  /// The CPU retires `instructions` in kernel or user mode.
  mutating func retire(_ instructions: UInt64, user: Bool) {
    guard control & ArmPMU.controlEnable != 0 else { return }
    for index in counters.indices where counterEnable & (UInt64(1) << index) != 0 {
      let type = eventTypes[index]
      guard user ? countsUserWork(type) : countsKernelWork(type) else { continue }
      let old = counters[index]
      let mask = control & ArmPMU.controlLongEventCounters != 0 ? UInt64.max : ArmPMU.counterMask
      let new = (old &+ instructions) & mask
      counters[index] = new
      if new < old { overflowStatus |= UInt64(1) << index }
    }
  }
}

private func configuredMeter(
  _ machine: inout MeterMachine, reservedCounters: UInt64 = 0
) throws -> ArmInstructionMeter {
  try #require(ArmInstructionMeter.configure(reservedCounters: reservedCounters, machine: &machine))
}

@Test func meterDiscoveryUsesTheHighestUnreservedInstructionCapableCounter() throws {
  var machine = MeterMachine(counterCount: 4)
  let watchdogBit = UInt64(1) << 3
  let meter = try configuredMeter(&machine, reservedCounters: watchdogBit)
  #expect(meter.counter.index == 2)
  #expect(machine.eventTypes[2] == ArmInstructionMeterEvent.eventType)
  #expect(machine.eventTypes[0] == 0)
  #expect(machine.counterEnable == 0)
  #expect(machine.interruptEnable == 0)
  #expect(machine.userEnable == 0)

  #expect(ArmInstructionMeterCounter(
    debugFeature0: machine.debugFeature0, control: machine.control,
    commonEventSupport0: machine.commonEventSupport0,
    reservedCounters: watchdogBit | (UInt64(1) << 2) | (UInt64(1) << 1) | UInt64(1)) == nil)
  var noInstructions = MeterMachine()
  noInstructions.commonEventSupport0 = 0
  #expect(ArmInstructionMeter.configure(reservedCounters: 0, machine: &noInstructions) == nil)
  var noPMU = MeterMachine()
  noPMU.debugFeature0 = 0
  #expect(ArmInstructionMeter.configure(reservedCounters: 0, machine: &noPMU) == nil)
}

@Test func anArmedMeterCountsKernelInstructionsAndExcludesUserInstructions() throws {
  var machine = MeterMachine()
  var meter = try configuredMeter(&machine)
  let armed = meter.arm(&machine)
  #expect(armed)
  #expect(machine.control & ArmPMU.controlEnable != 0)
  #expect(machine.control & ArmPMU.controlLongEventCounters == 0)
  #expect(machine.counterEnable & meter.counter.bit != 0)
  #expect(machine.interruptEnable & meter.counter.bit == 0)

  machine.retire(1000, user: true)
  #expect(meter.read(&machine) == 0)
  machine.retire(250, user: false)
  #expect(meter.read(&machine) == 250)
  machine.retire(7000, user: true)
  machine.retire(50, user: false)
  #expect(meter.read(&machine) == 300)
  #expect(meter.total == 300)
}

@Test func meterWideningCrossesThe32BitCounterWrapExactly() throws {
  var machine = MeterMachine()
  var meter = try configuredMeter(&machine)
  let armed = meter.arm(&machine)
  #expect(armed)
  machine.retire(100, user: false)
  #expect(meter.read(&machine) == 100)
  machine.retire(ArmPMU.counterMask - 100, user: false)
  #expect(meter.read(&machine) == ArmPMU.counterMask)
  machine.retire(7, user: false)
  #expect(meter.read(&machine) == ArmPMU.counterMask + 7)
  #expect(ArmInstructionMeter.advance(before: ArmPMU.counterMask, after: 4, width: .bits32) == 5)
}

@Test func aMeterWithBrokenOwnershipEvidenceRefusesToAdvance() throws {
  var machine = MeterMachine()
  var meter = try configuredMeter(&machine)
  let armed = meter.arm(&machine)
  #expect(armed)
  machine.retire(100, user: false)
  #expect(meter.read(&machine) == 100)

  machine.interruptEnable |= meter.counter.bit
  machine.retire(50, user: false)
  #expect(meter.read(&machine) == nil)
  #expect(meter.total == 100)
  machine.interruptEnable &= ~meter.counter.bit

  machine.eventTypes[Int(meter.counter.index)] |= 1 << 28
  machine.retire(50, user: false)
  #expect(meter.read(&machine) == nil)
  #expect(meter.total == 100)
}

@Test func aDroppedArmWriteLeavesTheMeterAndItsInterruptOff() throws {
  var machine = MeterMachine()
  var meter = try configuredMeter(&machine)
  machine.dropsWrites = true
  let armed = meter.arm(&machine)
  #expect(!armed)
  #expect(machine.counterEnable == 0)
  #expect(machine.interruptEnable == 0)
}

@Test func instructionMeterDiscoveryAndConfigurationRunAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<100_000 {
      var machine = MeterMachine(counterCount: UInt8(1 + i % 31), pmuVersion: [1, 4, 5, 6, 7, 8, 9][i % 7])
      if let meter = ArmInstructionMeter.configure(
        reservedCounters: UInt64(i & 1), machine: &machine)
      {
        sum &+= UInt64(meter.counter.index) &+ meter.counter.bit
      }
    }
  }
  #expect(sum != 0)
  print("aarch64 instruction meter: 100000 configurations in \(elapsed)")
}



@Test func machineWideWidthPolicyCanConstrainTheMeterAndNeverInventsLongSupport() throws {
  var wideMachine = MeterMachine(pmuVersion: 6)
  var meter = try #require(ArmInstructionMeter.configure(
    reservedCounters: 0, machine: &wideMachine, requiredWidth: .bits32))
  #expect(meter.counter.width == .bits32)
  let armed = meter.arm(&wideMachine)
  #expect(armed)
  #expect(wideMachine.control & ArmPMU.controlLongEventCounters == 0)

  var narrowMachine = MeterMachine(pmuVersion: 4)
  #expect(ArmInstructionMeter.configure(
    reservedCounters: 0, machine: &narrowMachine, requiredWidth: .bits64) == nil)
}

@Test func pmuv3p5InstructionMeterCountsAcrossThirtyTwoBitsWithoutWrapping() throws {
  var machine = MeterMachine(pmuVersion: 6)
  var meter = try configuredMeter(&machine)
  #expect(meter.counter.width == .bits64)
  let armed = meter.arm(&machine)
  #expect(armed)
  #expect(machine.control & ArmPMU.controlLongEventCounters != 0)
  machine.retire(UInt64(1) << 33, user: false)
  let longRead = meter.read(&machine)
  #expect(longRead == UInt64(1) << 33)
  #expect(machine.overflowStatus == 0)
}
