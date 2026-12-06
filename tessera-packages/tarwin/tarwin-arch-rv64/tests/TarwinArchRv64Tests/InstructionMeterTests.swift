import Testing

@testable import TarwinArchRv64

/// A one-hart SBI PMU and hpmcounter model for the instruction meter. It
/// implements the architectural ownership facts the meter relies on:
/// configure binds one stopped counter to one event, start loads a value,
/// counting wraps at the counter's implemented width and hpmcounter reads
/// are available only under the model's mcounteren-shaped admission mask.
private struct MeterMachine: Rv64InstructionMeterMachine {
  struct Counter {
    var csr: UInt16
    var width: UInt8
    var firmware = false
    var malformedInfo = false
    var event: UInt64?
    var flags: UInt64 = 0
    var started = false
    var value: UInt64 = 0
    var mask: UInt64 { width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1 }
    var hpm: UInt8? {
      guard !firmware, csr >= 0xc03, csr <= 0xc1f else { return nil }
      return UInt8(csr - 0xc00)
    }
  }

  var counters: [Counter]
  var present = true
  var supportsInstructions = true
  var readableHPMask: UInt32 = 0xffff_fff8
  var refuseConfigure = false
  var refuseStarts = false
  var misselect = false
  var configuredBases: [UInt64] = []
  var configuredMasks: [UInt64] = []
  var configuredFlags: [UInt64] = []
  var startedBases: [UInt64] = []
  var startedMasks: [UInt64] = []
  var stoppedBases: [UInt64] = []
  var stoppedMasks: [UInt64] = []
  var userInstructions: UInt64 = 0

  init(count: Int = 8, width: UInt8 = 32) {
    counters = []
    for index in 0..<count { counters.append(Counter(csr: UInt16(0xc00 + index), width: width)) }
  }

  mutating func pmuPresent() -> Bool { present }
  mutating func pmuCounterCount() -> UInt64? { present ? UInt64(counters.count) : nil }
  mutating func pmuCounterInfo(_ counter: UInt64) -> UInt64? {
    guard counter < UInt64(counters.count) else { return nil }
    let one = counters[Int(counter)]
    var word = UInt64(one.csr) | UInt64(one.width - 1) << 12
      | (one.firmware ? UInt64(1) << 63 : 0)
    if one.malformedInfo { word |= UInt64(1) << 18 }
    return word
  }

  mutating func pmuConfigureMatching(
    base: UInt64, mask: UInt64, flags: UInt64, event: UInt64, eventData: UInt64
  ) -> UInt64? {
    configuredBases.append(base)
    configuredMasks.append(mask)
    configuredFlags.append(flags)
    guard !refuseConfigure, supportsInstructions,
      event == Rv64InstructionMeterEvent.retiredInstructions, eventData == 0,
      flags == Rv64InstructionMeterEvent.configurationFlags
    else { return nil }
    var bit: UInt64 = 0
    while bit < 64 {
      let logical = base + bit
      if mask & (UInt64(1) << bit) != 0, logical < UInt64(counters.count) {
        if misselect { return logical + 1 }
        guard !counters[Int(logical)].started, counters[Int(logical)].event == nil
        else { return nil }
        counters[Int(logical)].event = event
        counters[Int(logical)].flags = flags
        counters[Int(logical)].value = 0
        return logical
      }
      bit += 1
    }
    return nil
  }

  mutating func pmuStartCounter(
    base: UInt64, mask: UInt64, flags: UInt64, initialValue: UInt64
  ) -> Int64 {
    startedBases.append(base)
    startedMasks.append(mask)
    var bit: UInt64 = 0
    while bit < 64, mask & (UInt64(1) << bit) == 0 { bit += 1 }
    let logical = base + bit
    guard !refuseStarts, bit < 64, mask == UInt64(1) << bit,
      logical < UInt64(counters.count), flags == Rv64PMU.startSetInitialValue,
      counters[Int(logical)].event != nil
    else { return -3 }
    if counters[Int(logical)].started { return -7 }
    counters[Int(logical)].value = initialValue & counters[Int(logical)].mask
    counters[Int(logical)].started = true
    return 0
  }

  mutating func pmuStopCounter(base: UInt64, mask: UInt64, flags: UInt64) -> Int64 {
    stoppedBases.append(base)
    stoppedMasks.append(mask)
    var bit: UInt64 = 0
    while bit < 64, mask & (UInt64(1) << bit) == 0 { bit += 1 }
    let logical = base + bit
    guard bit < 64, mask == UInt64(1) << bit, logical < UInt64(counters.count),
      flags & ~Rv64PMU.stopReset == 0
    else { return -3 }
    guard counters[Int(logical)].started else { return Rv64PMU.errorAlreadyStopped }
    counters[Int(logical)].started = false
    if flags & Rv64PMU.stopReset != 0 { counters[Int(logical)].event = nil }
    return 0
  }

  mutating func readSCounterOverflow() -> UInt64 { 0 }
  mutating func readInterruptPending() -> UInt64 { 0 }
  mutating func clearCounterOverflowPending() {}
  mutating func enableCounterOverflowInterrupt() {}

  mutating func pmuReadHpmCounter(_ hpmIndex: UInt8) -> UInt64? {
    guard hpmIndex >= 3, hpmIndex <= 31,
      readableHPMask & (UInt32(1) << hpmIndex) != 0
    else { return nil }
    for counter in counters where counter.csr == UInt16(0xc00) + UInt16(hpmIndex) {
      return counter.value
    }
    return nil
  }

  /// Retire `count` supervisor-mode instructions. Only a counter configured
  /// for instructions with SINH clear counts them. User work is deliberately
  /// separate so the exact inhibit flags are observable in the model.
  mutating func retireKernelInstructions(_ count: UInt64) {
    for index in counters.indices where counters[index].started
      && counters[index].event == Rv64InstructionMeterEvent.retiredInstructions
      && counters[index].flags & (UInt64(1) << 6) == 0
    {
      counters[index].value = (counters[index].value &+ count) & counters[index].mask
    }
  }

  mutating func retireUserInstructions(_ count: UInt64) {
    userInstructions &+= count
    for index in counters.indices where counters[index].started
      && counters[index].event == Rv64InstructionMeterEvent.retiredInstructions
      && counters[index].flags & (UInt64(1) << 5) == 0
    {
      counters[index].value = (counters[index].value &+ count) & counters[index].mask
    }
  }
}

private func meterEvidence(mask: UInt64 = 0xffff_fff8) -> Rv64InstructionMeterMachineEvidence {
  guard let evidence = Rv64InstructionMeterMachineEvidence(
    machineCounterAccess: mask, exactPrivilegeFiltering: true)
  else { preconditionFailure("test evidence must be well formed") }
  return evidence
}

private func configuredMeter(
  _ machine: inout MeterMachine, reserved: UInt32 = 0
) throws -> Rv64InstructionMeter {
  try #require(Rv64InstructionMeter.configure(
    evidence: meterEvidence(), reservedHPMask: reserved, machine: &machine))
}

private func configurationFailure<M: Rv64InstructionMeterMachine>(
  evidence: Rv64InstructionMeterMachineEvidence, reserved: UInt32 = 0, machine: inout M
) -> Rv64InstructionMeterConfigurationFailure? {
  guard case .failure(let failure) = Rv64InstructionMeter.configureResult(
    evidence: evidence, reservedHPMask: reserved, machine: &machine)
  else { return nil }
  return failure
}

@Test func instructionMeterEventIsTheExactSupervisorOnlySBIConfiguration() {
  #expect(Rv64InstructionMeterEvent.retiredInstructions == 2)
  #expect(Rv64InstructionMeterEvent.configurationFlags & (1 << 1) != 0)
  #expect(Rv64InstructionMeterEvent.configurationFlags & (1 << 3) != 0)
  #expect(Rv64InstructionMeterEvent.configurationFlags & (1 << 4) != 0)
  #expect(Rv64InstructionMeterEvent.configurationFlags & (1 << 5) != 0)
  #expect(Rv64InstructionMeterEvent.configurationFlags & (1 << 6) == 0)
  #expect(Rv64InstructionMeterEvent.configurationFlags & (1 << 7) != 0)
  #expect(Rv64InstructionMeterEvent.configurationFlags & ~UInt64(0xff) == 0)
}

@Test func machineEvidenceRequiresExactFilteringAndSupervisorCounterAccess() {
  #expect(Rv64InstructionMeterMachineEvidence(
    machineCounterAccess: 0xffff_fff8, exactPrivilegeFiltering: false) == nil)
  #expect(Rv64InstructionMeterMachineEvidence(
    machineCounterAccess: UInt64(1) << 32, exactPrivilegeFiltering: true) == nil)
  let evidence = meterEvidence(mask: UInt64(1) << 4)
  #expect(!evidence.admitsHpm(2))
  #expect(!evidence.admitsHpm(3))
  #expect(evidence.admitsHpm(4))
  #expect(!evidence.admitsHpm(32))
  #expect(Rv64InstructionMeterCounter.reservationBit(2) == nil)
  #expect(Rv64InstructionMeterCounter.reservationBit(3) == 8)
  #expect(Rv64InstructionMeterCounter.reservationBit(31) == 0x8000_0000)
  #expect(Rv64InstructionMeterCounter.reservationBit(32) == nil)
}

@Test func configurationChoosesTheHighestUnreservedReadableSparseHpmCounter() throws {
  var machine = MeterMachine(count: 72)
  for index in machine.counters.indices { machine.counters[index].firmware = true }
  machine.counters[4].firmware = false
  machine.counters[4].csr = 0xc04
  machine.counters[70].firmware = false
  machine.counters[70].csr = 0xc1f
  machine.readableHPMask = (1 << 4) | (UInt32(1) << 31)
  var meter = try #require(Rv64InstructionMeter.configure(
    evidence: meterEvidence(mask: (1 << 4) | (UInt64(1) << 31)),
    reservedHPMask: 0, machine: &machine))
  #expect(meter.counter.logicalIndex == 70)
  #expect(meter.counter.hpmIndex == 31)
  #expect(machine.counters[70].event == Rv64InstructionMeterEvent.retiredInstructions)
  #expect(machine.counters[70].flags == Rv64InstructionMeterEvent.configurationFlags)
  #expect(machine.configuredBases.first == 64)
  #expect(machine.configuredMasks.first == UInt64(1) << 6)
  #expect(machine.counters[4].event == nil)
  let sparseArmed = meter.arm(&machine)
  #expect(sparseArmed)
  #expect(machine.startedBases.first == 64)
  #expect(machine.startedMasks.first == UInt64(1) << 6)
  #expect(machine.counters[70].started)
}

@Test func reservationsAndMachineAdmissionRemoveCountersFromMeterDiscovery() throws {
  var machine = MeterMachine()
  // hpmcounter7 is the highest programmable counter in the model. Reserving
  // it and hpmcounter5 leaves hpmcounter6; withholding mcounteren for every
  // hpmcounter leaves no meter.
  machine.counters[3].csr = 0xc03
  machine.counters[4].csr = 0xc04
  machine.counters[5].csr = 0xc05
  machine.counters[6].csr = 0xc06
  machine.counters[7].csr = 0xc07
  let reservedBit = try #require(Rv64InstructionMeterCounter.reservationBit(5))
  var reserved = UInt32(1) << 7
  reserved |= reservedBit
  let meter = try #require(Rv64InstructionMeter.configure(
    evidence: meterEvidence(mask: 0xffff_fff8), reservedHPMask: reserved, machine: &machine))
  #expect(meter.counter.hpmIndex == 6)

  var unreadable = MeterMachine()
  #expect(configurationFailure(
    evidence: meterEvidence(mask: 0), machine: &unreadable) == .noUnreservedCounter)
}

@Test func malformedCounterEvidenceIsRefusedBeforeMeterConfiguration() {
  var malformed = MeterMachine()
  malformed.counters[4].malformedInfo = true
  #expect(configurationFailure(evidence: meterEvidence(), machine: &malformed) == .malformedCounterInfo)
  #expect(malformed.configuredMasks.isEmpty)

  var duplicate = MeterMachine()
  duplicate.counters[4].csr = 0xc03
  #expect(configurationFailure(evidence: meterEvidence(), machine: &duplicate) == .malformedCounterInfo)

  var machine = MeterMachine()
  #expect(configurationFailure(
    evidence: meterEvidence(), reserved: 1, machine: &machine) == .malformedReservation)
  #expect(machine.configuredMasks.isEmpty)
}

@Test func missingOrNoncompliantFirmwareEvidenceIsFailClosed() {
  var absent = MeterMachine()
  absent.present = false
  #expect(configurationFailure(evidence: meterEvidence(), machine: &absent) == .pmuUnavailable)

  var unsupported = MeterMachine()
  unsupported.supportsInstructions = false
  #expect(configurationFailure(
    evidence: meterEvidence(), machine: &unsupported) == .instructionsUnsupported)

  var misselecting = MeterMachine()
  misselecting.misselect = true
  #expect(configurationFailure(
    evidence: meterEvidence(), machine: &misselecting) == .malformedFirmwareSelection)
}

@Test func armingStartsAtZeroAndReadingWidensExactWraparoundDifferences() throws {
  var machine = MeterMachine(width: 32)
  var meter = try configuredMeter(&machine)
  let armed = meter.arm(&machine)
  #expect(armed)
  let logical = Int(meter.counter.logicalIndex)
  #expect(machine.counters[logical].started)
  #expect(machine.counters[logical].value == 0)

  machine.retireKernelInstructions(100)
  let firstRead = meter.read(&machine)
  #expect(firstRead == 100)
  machine.retireUserInstructions(1_000)
  machine.retireKernelInstructions(23)
  let secondRead = meter.read(&machine)
  #expect(secondRead == 123)
  #expect(machine.userInstructions == 1_000)

  machine.retireKernelInstructions((UInt64(1) << 32) - 1)
  let wrappedRead = meter.read(&machine)
  #expect(wrappedRead == 123 + (UInt64(1) << 32) - 1)
  machine.retireKernelInstructions(0xffff_ff00)
  let finalRead = meter.read(&machine)
  #expect(finalRead == 123 + (UInt64(1) << 32) - 1 + 0xffff_ff00)
}

@Test func anUnreadableCounterCannotArmOrAdvanceAsZeroCostEvidence() throws {
  var machine = MeterMachine()
  var meter = try configuredMeter(&machine)
  machine.readableHPMask &= ~(UInt32(1) << meter.counter.hpmIndex)
  let unreadableArmed = meter.arm(&machine)
  #expect(!unreadableArmed)
  #expect(!machine.counters[Int(meter.counter.logicalIndex)].started)
  #expect(machine.counters[Int(meter.counter.logicalIndex)].event == nil)

  var readable = MeterMachine()
  var second = try configuredMeter(&readable)
  let secondArmed = second.arm(&readable)
  #expect(secondArmed)
  readable.retireKernelInstructions(77)
  let beforeLoss = second.read(&readable)
  #expect(beforeLoss == 77)
  readable.readableHPMask = 0
  let lostRead = second.read(&readable)
  #expect(lostRead == nil)
  #expect(second.total == 77)
  readable.readableHPMask = 0xffff_fff8
  readable.retireKernelInstructions(3)
  let regainedRead = second.read(&readable)
  #expect(regainedRead == 80)
}

@Test func instructionMeterAdvanceIsExactAtEveryWidthBoundary() {
  #expect(Rv64InstructionMeter.advance(before: 0xffff_fffe, after: 2, width: 32) == 4)
  #expect(Rv64InstructionMeter.advance(before: 2, after: 0xffff_fffe, width: 32) == 0xffff_fffc)
  #expect(Rv64InstructionMeter.advance(
    before: UInt64.max - 3, after: 2, width: 64) == 6)
  #expect(Rv64InstructionMeter.advance(
    before: (UInt64(1) << 48) - 1, after: 1, width: 48) == 2)
}

@Test func instructionMeterDiscoveryAndWideningRunAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for round in 0..<20_000 {
      var machine = MeterMachine(width: UInt8(32 + round % 33))
      if var meter = Rv64InstructionMeter.configure(
        evidence: meterEvidence(), reservedHPMask: UInt32(round % 2 == 0 ? 8 : 0),
        machine: &machine), meter.arm(&machine)
      {
        machine.retireKernelInstructions(UInt64(round % 997) + 1)
        sum &+= meter.read(&machine) ?? 0
      }
      sum &+= Rv64InstructionMeter.advance(
        before: UInt64(round), after: UInt64(round &+ 17), width: UInt8(32 + round % 33))
    }
  }
  #expect(sum != 0)
  print("rv64 instruction meter: 20000 configure/arm/read rounds in \(elapsed)")
}
