import Testing

@testable import TarwinArchX64

/// An x64 performance-monitoring machine model covering only the
/// architectural behavior the instruction meter consumes: fixed and
/// programmable counters count retired instructions when their exact kernel-
/// only controls and global enables are set, values wrap at their implemented
/// width, user-mode retirement does not count and ownership-significant MSR
/// writes read back exactly unless the model is told to drop them.
private struct MeterRegisters: X64PerformanceRegisters {
  var values: [UInt32: UInt64] = [:]
  var dropsWrites = false
  var writes = 0

  mutating func readMSR(_ number: UInt32) -> UInt64 { values[number] ?? 0 }

  mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
    writes += 1
    if !dropsWrites { values[number] = value }
  }

  private func intelFixedRunning() -> Bool {
    (values[X64InstructionMeterMSR.intelFixedControl] ?? 0) & 0xf == 1
      && (values[X64InstructionMeterMSR.intelGlobalControl] ?? 0) & (UInt64(1) << 32) != 0
  }

  private func intelGeneralRunning(_ index: UInt8) -> Bool {
    let select = X64InstructionMeterMSR.intelEventSelect0 + UInt32(index)
    return (values[select] ?? 0) == X64InstructionMeterEvent.armedControl
      && (values[X64InstructionMeterMSR.intelGlobalControl] ?? 0) & (UInt64(1) << index) != 0
  }

  private func amdRunning(index: UInt8, extended: Bool, global: Bool) -> Bool {
    let select = extended
      ? X64InstructionMeterMSR.amdExtendedEventSelect0 + 2 * UInt32(index)
      : X64InstructionMeterMSR.amdLegacyEventSelect0 + UInt32(index)
    guard (values[select] ?? 0) == X64InstructionMeterEvent.armedControl else { return false }
    return !global
      || (values[X64InstructionMeterMSR.amdGlobalControl] ?? 0) & (UInt64(1) << index) != 0
  }

  /// Retire `instructions` in kernel or user mode through the architectural
  /// controls the meter programmed. `counter` is independent evidence of
  /// which hardware counter the test expects the meter to own.
  mutating func retire(
    _ instructions: UInt64, user: Bool, counter: X64InstructionMeterCounter
  ) {
    let running: Bool
    let userCounts: Bool
    let msr: UInt32
    switch counter.kind {
    case .intelFixedInstructions:
      running = intelFixedRunning()
      userCounts = (values[X64InstructionMeterMSR.intelFixedControl] ?? 0) & 0x2 != 0
      msr = X64InstructionMeterMSR.intelFixedCounter0
    case .intelGeneral(let index):
      running = intelGeneralRunning(index)
      let select = X64InstructionMeterMSR.intelEventSelect0 + UInt32(index)
      userCounts = (values[select] ?? 0) & X64InstructionMeterEvent.countUser != 0
      msr = X64InstructionMeterMSR.intelCounter0 + UInt32(index)
    case .amdGeneral(let index, let extended):
      running = amdRunning(index: index, extended: extended, global: counter.amdGlobalRegisters)
      let select = extended
        ? X64InstructionMeterMSR.amdExtendedEventSelect0 + 2 * UInt32(index)
        : X64InstructionMeterMSR.amdLegacyEventSelect0 + UInt32(index)
      userCounts = (values[select] ?? 0) & X64InstructionMeterEvent.countUser != 0
      msr = extended
        ? X64InstructionMeterMSR.amdExtendedCounter0 + 2 * UInt32(index)
        : X64InstructionMeterMSR.amdLegacyCounter0 + UInt32(index)
    }
    guard running, !user || userCounts else { return }
    let old = values[msr] ?? 0
    values[msr] = (old &+ instructions) & counter.mask
  }
}

private func intelEvidence(
  generalCount: UInt32 = 4, generalWidth: UInt32 = 48, version: UInt32 = 5,
  fixedCount: UInt32 = 3, fixedWidth: UInt32 = 48, missingInstructionEvent: Bool = false
) -> X64InstructionMeterEvidence {
  X64InstructionMeterEvidence(
    vendor: .intel,
    leafAEAX: version | generalCount << 8 | generalWidth << 16 | 7 << 24,
    leafAEBX: missingInstructionEvent ? 1 << 1 : 0,
    leafAECX: 0,
    leafAEDX: fixedCount | fixedWidth << 5)
}

private func amdEvidence(
  count: UInt32 = 4, extended: Bool = false, global: Bool = false,
  hypervisor: Bool = false
) -> X64InstructionMeterEvidence {
  X64InstructionMeterEvidence(
    vendor: .amd,
    hypervisor: hypervisor,
    extendedFeaturesECX: extended ? 1 << 23 : 0,
    performanceMonitorV2EAX: global ? 1 : 0,
    performanceMonitorV2EBX: global ? count : 0)
}

@Test func instructionMeterDiscoveryPrefersFixedCounterAndHonoursReservations() throws {
  let fixed = try #require(
    X64InstructionMeterCounter(evidence: intelEvidence(), reservedSlots: 0))
  #expect(fixed.kind == .intelFixedInstructions)
  #expect(fixed.slot == 32)
  #expect(fixed.width == 48)

  let general = try #require(
    X64InstructionMeterCounter(evidence: intelEvidence(), reservedSlots: UInt64(1) << 32))
  #expect(general.kind == .intelGeneral(index: 3))

  let reservedGeneral = try #require(
    X64InstructionMeterCounter(
      evidence: intelEvidence(), reservedSlots: UInt64(1) << 32 | UInt64(1) << 3))
  #expect(reservedGeneral.kind == .intelGeneral(index: 2))

  #expect(
    X64InstructionMeterCounter(
      evidence: intelEvidence(missingInstructionEvent: true), reservedSlots: 0) == nil)
  #expect(
    X64InstructionMeterCounter(
      evidence: intelEvidence(generalCount: 0, fixedCount: 0), reservedSlots: 0) == nil)
}

@Test func amdInstructionMeterDiscoveryUsesCPUIDNamedCountersExactly() throws {
  let legacy = try #require(
    X64InstructionMeterCounter(evidence: amdEvidence(), reservedSlots: 0))
  #expect(legacy.kind == .amdGeneral(index: 3, extended: false))
  #expect(!legacy.amdGlobalRegisters)

  let extendedGlobal = try #require(
    X64InstructionMeterCounter(
      evidence: amdEvidence(count: 6, extended: true, global: true, hypervisor: true),
      reservedSlots: UInt64(1) << 5))
  #expect(extendedGlobal.kind == .amdGeneral(index: 4, extended: true))
  #expect(extendedGlobal.amdGlobalRegisters)

  #expect(
    X64InstructionMeterCounter(
      evidence: amdEvidence(hypervisor: true), reservedSlots: 0) == nil)
  let oneCounter = amdEvidence(count: 1, extended: true, global: true, hypervisor: true)
  #expect(
    X64InstructionMeterCounter(evidence: oneCounter, reservedSlots: 1) == nil)
}

@Test func configuredIntelFixedMeterCountsKernelInstructionsAndExcludesUserInstructions() throws {
  var registers = MeterRegisters()
  var meter = try #require(
    X64InstructionMeter.configure(
      evidence: intelEvidence(), reservedSlots: 0, registers: &registers))
  #expect(meter.counter.kind == .intelFixedInstructions)
  #expect(registers.readMSR(X64InstructionMeterMSR.intelFixedControl) & 0xf == 1)
  #expect(registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & meter.counter.globalBit == 0)

  do { let armed = meter.arm(&registers); #expect(armed) }
  #expect(registers.readMSR(X64InstructionMeterMSR.intelFixedControl) & 0xf == 1)
  #expect(registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & meter.counter.globalBit != 0)

  registers.retire(1_000, user: true, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == 0) }
  registers.retire(250, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == 250) }
  registers.retire(7_000, user: true, counter: meter.counter)
  registers.retire(50, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == 300) }
  #expect(meter.total == 300)
}

@Test func programmableIntelMeterWideningCrossesTheCounterWrapExactly() throws {
  var registers = MeterRegisters()
  var meter = try #require(
    X64InstructionMeter.configure(
      evidence: intelEvidence(generalWidth: 32), reservedSlots: UInt64(1) << 32,
      registers: &registers))
  #expect(meter.counter.kind == .intelGeneral(index: 3))
  #expect(meter.counter.width == 32)
  do { let armed = meter.arm(&registers); #expect(armed) }

  registers.retire(100, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == 100) }
  registers.retire(UInt64(UInt32.max) - 100, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == UInt64(UInt32.max)) }
  registers.retire(7, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == UInt64(UInt32.max) + 7) }
  #expect(
    X64InstructionMeter.advance(before: UInt64(UInt32.max), after: 4, width: 32) == 5)
}

@Test func amdLegacyAndPerfMonV2MetersCountThroughTheirExactRegisterForms() throws {
  var legacyRegisters = MeterRegisters()
  var legacy = try #require(
    X64InstructionMeter.configure(
      evidence: amdEvidence(), reservedSlots: 0, registers: &legacyRegisters))
  do { let armed = legacy.arm(&legacyRegisters); #expect(armed) }
  legacyRegisters.retire(64, user: false, counter: legacy.counter)
  do { let reading = legacy.read(&legacyRegisters); #expect(reading == 64) }
  #expect(legacyRegisters.readMSR(X64InstructionMeterMSR.amdGlobalControl) == 0)

  var globalRegisters = MeterRegisters()
  var globalMeter = try #require(
    X64InstructionMeter.configure(
      evidence: amdEvidence(count: 6, extended: true, global: true, hypervisor: true),
      reservedSlots: 0, registers: &globalRegisters))
  #expect(globalMeter.counter.kind == .amdGeneral(index: 5, extended: true))
  do { let armed = globalMeter.arm(&globalRegisters); #expect(armed) }
  globalRegisters.retire(96, user: false, counter: globalMeter.counter)
  do { let reading = globalMeter.read(&globalRegisters); #expect(reading == 96) }
  #expect(
    globalRegisters.readMSR(X64InstructionMeterMSR.amdGlobalControl)
      & globalMeter.counter.globalBit != 0)
}

@Test func aMeterWithBrokenOwnershipEvidenceRefusesToAdvance() throws {
  var registers = MeterRegisters()
  var meter = try #require(
    X64InstructionMeter.configure(
      evidence: intelEvidence(), reservedSlots: UInt64(1) << 32, registers: &registers))
  do { let armed = meter.arm(&registers); #expect(armed) }
  registers.retire(100, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == 100) }

  let select = X64InstructionMeterMSR.intelEventSelect0 + UInt32(meter.counter.slot)
  registers.writeMSR(select, X64InstructionMeterEvent.armedControl | X64InstructionMeterEvent.interruptEnable)
  registers.retire(50, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == nil) }
  #expect(meter.total == 100)

  registers.writeMSR(select, X64InstructionMeterEvent.armedControl)
  registers.writeMSR(
    X64InstructionMeterMSR.intelGlobalControl,
    registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & ~meter.counter.globalBit)
  registers.retire(50, user: false, counter: meter.counter)
  do { let reading = meter.read(&registers); #expect(reading == nil) }
  #expect(meter.total == 100)
}

@Test func aDroppedArmWriteLeavesTheMeterAndItsInterruptOff() throws {
  var registers = MeterRegisters()
  var meter = try #require(
    X64InstructionMeter.configure(
      evidence: intelEvidence(), reservedSlots: 0, registers: &registers))
  registers.dropsWrites = true
  do { let armed = meter.arm(&registers); #expect(!armed) }
  #expect(registers.readMSR(X64InstructionMeterMSR.intelFixedControl) & 0x8 == 0)
  #expect(registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & meter.counter.globalBit == 0)
}

@Test func instructionMeterDiscoveryConfigurationAndWideningRunAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<100_000 {
      let width = UInt32(32 + i % 17)
      let evidence = intelEvidence(
        generalCount: UInt32(1 + i % 8), generalWidth: width,
        version: UInt32(2 + i % 5), fixedCount: UInt32(i % 4),
        fixedWidth: width)
      if let counter = X64InstructionMeterCounter(
        evidence: evidence, reservedSlots: UInt64(i & 1))
      {
        sum &+= UInt64(counter.slot) &+ UInt64(counter.width)
        sum &+= X64InstructionMeter.advance(
          before: counter.mask, after: UInt64(i % 13), width: counter.width)
      }
    }
  }
  #expect(sum != 0)
  print("x64 instruction meter: 100000 discovery and widening iterations in \(elapsed)")
}
