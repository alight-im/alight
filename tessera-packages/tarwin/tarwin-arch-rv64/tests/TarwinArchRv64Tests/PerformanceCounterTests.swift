import TarwinArchRv64
import Testing

/// An SBI PMU and hpmcounter machine precise enough to test profiling
/// ownership and accounting behavior. Logical counters are independent SBI
/// objects; a hardware counter may name hpmcounter3...31 through its CSR and
/// its sticky overflow state is reflected in scountovf and the shared sip
/// local-counter-overflow bit.
private struct PerformanceMachine: Rv64PerformanceCounterMachine {
  struct Counter {
    var csr: UInt16
    var width: UInt8
    var firmware = false
    var event: UInt64?
    var started = false
    var value: UInt64 = 0
    var overflowed = false

    var mask: UInt64 { width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1 }
    var modulus: UInt64? { width == 64 ? nil : UInt64(1) << UInt64(width) }
    var hpm: UInt8? {
      guard !firmware, csr >= 0xc03, csr <= 0xc1f else { return nil }
      return UInt8(csr - 0xc00)
    }
  }

  var counters: [Counter]
  var present = true
  var counterCountFailure = false
  var missingInfo: Set<UInt64> = []
  var malformedInfo: Set<UInt64> = []
  var unsupportedEvents: Set<UInt64> = []
  var unreadableHpms: Set<UInt8> = []
  var sip: UInt64 = 0
  var sie: UInt64 = 0
  var deliveredOverflows = 0
  var refuseStarts = false
  var stopError: Int64 = 0

  var lastConfigureBase: UInt64?
  var lastConfigureMask: UInt64?
  var lastConfigureFlags: UInt64?
  var lastConfigureEvent: UInt64?
  var lastConfigureData: UInt64?
  var configureCalls = 0

  init(count: Int = 32, width: UInt8 = 48) {
    counters = []
    for index in 0..<count {
      counters.append(Counter(csr: UInt16(0xc00 + (index % 32)), width: width))
    }
  }

  mutating func pmuPresent() -> Bool { present }

  mutating func pmuCounterCount() -> UInt64? {
    guard present, !counterCountFailure else { return nil }
    return UInt64(counters.count)
  }

  mutating func pmuCounterInfo(_ counter: UInt64) -> UInt64? {
    guard counter < UInt64(counters.count), !missingInfo.contains(counter) else { return nil }
    let one = counters[Int(counter)]
    var raw = UInt64(one.csr) | (UInt64(one.width - 1) << 12)
    if one.firmware { raw |= UInt64(1) << 63 }
    if malformedInfo.contains(counter) { raw |= UInt64(1) << 18 }
    return raw
  }

  mutating func pmuConfigureMatching(
    base: UInt64, mask: UInt64, flags: UInt64, event: UInt64, eventData: UInt64
  ) -> UInt64? {
    configureCalls += 1
    lastConfigureBase = base
    lastConfigureMask = mask
    lastConfigureFlags = flags
    lastConfigureEvent = event
    lastConfigureData = eventData
    guard !unsupportedEvents.contains(event), flags & ~UInt64(0xff) == 0 else { return nil }
    var bit: UInt64 = 0
    while bit < 64 {
      let logical = base + bit
      if mask & (UInt64(1) << bit) != 0, logical < UInt64(counters.count) {
        let index = Int(logical)
        if !counters[index].started, counters[index].hpm != nil {
          counters[index].event = event
          return logical
        }
      }
      bit += 1
    }
    return nil
  }

  mutating func pmuStartCounter(
    base: UInt64, mask: UInt64, flags: UInt64, initialValue: UInt64
  ) -> Int64 {
    guard !refuseStarts, mask != 0, mask & (mask - 1) == 0,
      base < UInt64(counters.count), flags & ~UInt64(1) == 0
    else { return -3 }
    let index = Int(base) + mask.trailingZeroBitCount
    guard index < counters.count, counters[index].event != nil else { return -3 }
    guard !counters[index].started else { return -7 }
    if flags & Rv64PMU.startSetInitialValue != 0 {
      counters[index].value = initialValue & counters[index].mask
    }
    // As in the Sscofpmf contract modeled by the lockup probe, starting
    // reopens the counter's OF bit only after software has cleared the
    // shared interrupt-pending bit.
    if sip & Rv64InterruptEnable.counterOverflow == 0 { counters[index].overflowed = false }
    counters[index].started = true
    return 0
  }

  mutating func pmuStopCounter(base: UInt64, mask: UInt64, flags: UInt64) -> Int64 {
    if stopError != 0 { return stopError }
    guard mask != 0, mask & (mask - 1) == 0,
      base < UInt64(counters.count), flags & ~Rv64PMU.stopReset == 0
    else { return -3 }
    let index = Int(base) + mask.trailingZeroBitCount
    guard index < counters.count else { return -3 }
    guard counters[index].started else { return Rv64PMU.errorAlreadyStopped }
    counters[index].started = false
    if flags & Rv64PMU.stopReset != 0 { counters[index].event = nil }
    return 0
  }

  mutating func readSCounterOverflow() -> UInt64 {
    var word: UInt64 = 0
    for counter in counters where counter.overflowed {
      if let hpm = counter.hpm { word |= UInt64(1) << UInt64(hpm) }
    }
    return word
  }

  mutating func readInterruptPending() -> UInt64 { sip }

  mutating func clearCounterOverflowPending() {
    sip &= ~Rv64InterruptEnable.counterOverflow
  }

  mutating func enableCounterOverflowInterrupt() {
    sie |= Rv64InterruptEnable.counterOverflow
  }

  mutating func pmuReadHpmCounter(_ hpmIndex: UInt8) -> UInt64? {
    guard !unreadableHpms.contains(hpmIndex) else { return nil }
    for counter in counters where counter.csr == UInt16(0xc00 + UInt16(hpmIndex)) && !counter.firmware {
      return counter.value
    }
    return nil
  }

  /// Run every started counter forward by the same event count. Overflow
  /// publication follows Sscofpmf: scountovf is sticky and sip.LCOFIP is the
  /// shared pending bit, whether or not the interrupt is currently enabled.
  mutating func run(_ events: UInt64) {
    for index in counters.indices where counters[index].started {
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
        if sie & Rv64InterruptEnable.counterOverflow != 0 { deliveredOverflows += 1 }
      }
    }
  }
}

private func filteringEvidence(mask: UInt64 = 0xffff_fff8) -> Rv64PerformanceFilteringEvidence {
  guard let evidence = Rv64PerformanceFilteringEvidence(
    machineCounterAccess: mask, exactPrivilegeFiltering: true)
  else {
    Issue.record("test evidence must be constructible")
    fatalError()
  }
  return evidence
}

private func lifetimeOwnership() -> Rv64CounterOverflowOwnership {
  var ownership = Rv64CounterOverflowOwnership()
  #expect({ ownership.reserveHardLockup(31) }())
  #expect({ ownership.reserveInstructionMeter(30) }())
  return ownership
}

private func probedInventory(
  _ machine: inout PerformanceMachine
) -> Rv64PerformanceCounterInventory? {
  switch Rv64PerformanceCounterInventory.probe(machine: &machine) {
  case .success(let inventory): return inventory
  case .failure(let failure):
    Issue.record("inventory probe failed: \(failure)")
    return nil
  }
}

private func inventoryProbeFailure(
  _ machine: inout PerformanceMachine
) -> Rv64PerformanceCounterInventoryFailure? {
  guard case .failure(let failure) = Rv64PerformanceCounterInventory.probe(machine: &machine)
  else { return nil }
  return failure
}

private func acquiredProgram(
  machine: inout PerformanceMachine,
  inventory: Rv64PerformanceCounterInventory,
  ownership: inout Rv64CounterOverflowOwnership,
  event: Rv64PerformanceEvent = .general(.instructions),
  privilege: Rv64PerformancePrivilege = .user,
  period: UInt64 = 100
) -> Rv64PerformanceCounterProgram? {
  switch Rv64PerformanceCounterAcquisition.acquire(
    event: event,
    privilege: privilege,
    period: period,
    inventory: inventory,
    evidence: filteringEvidence(),
    ownership: &ownership,
    machine: &machine)
  {
  case .success(let program): return program
  case .failure(let failure):
    Issue.record("counter acquisition failed: \(failure)")
    return nil
  }
}

@Test func performanceEventEncodingsAreExactSbiContracts() {
  let instructions = Rv64PerformanceEvent.general(.instructions)
  #expect(instructions.index == 2)
  #expect(instructions.data == 0)

  let branchMisses = Rv64PerformanceEvent.general(.branchMisses)
  #expect(branchMisses.index == 6)

  let l1dWriteMiss = Rv64PerformanceEvent.cache(
    target: .level1Data, operation: .write, result: .miss)
  #expect(l1dWriteMiss.index == (UInt64(1) << 16) | 0b011)
  #expect(l1dWriteMiss.data == 0)

  let itlbPrefetchAccess = Rv64PerformanceEvent.cache(
    target: .instructionTLB, operation: .prefetch, result: .access)
  #expect(itlbPrefetchAccess.index == (UInt64(1) << 16) | (UInt64(4) << 3) | (UInt64(2) << 1))

  let rawMask = (UInt64(1) << 56) - 1
  #expect(Rv64PerformanceEvent.rawV2(eventData: rawMask)?.index == UInt64(3) << 16)
  #expect(Rv64PerformanceEvent.rawV2(eventData: rawMask)?.data == rawMask)
  #expect(Rv64PerformanceEvent.rawV2(eventData: UInt64(1) << 56) == nil)
  #expect(Rv64PerformanceEvent.rawV2(eventData: .max) == nil)
}

@Test func privilegeFiltersAlwaysExcludeGuestAndMachineModes() {
  let fixed = Rv64PMU.configInhibitVirtualUser
    | Rv64PMU.configInhibitVirtualSupervisor
    | Rv64PMU.configInhibitMachine

  #expect(Rv64PerformancePrivilege.user.configurationFlags == fixed | Rv64PMU.configInhibitSupervisor)
  #expect(Rv64PerformancePrivilege.supervisor.configurationFlags == fixed | Rv64PMU.configInhibitUser)
  #expect(Rv64PerformancePrivilege.userAndSupervisor.configurationFlags == fixed)
  #expect(Rv64PerformancePrivilege.user.countsUser)
  #expect(!Rv64PerformancePrivilege.user.countsSupervisor)
  #expect(Rv64PerformancePrivilege.supervisor.countsSupervisor)
  #expect(!Rv64PerformancePrivilege.supervisor.countsUser)
  #expect(Rv64PerformancePrivilege.userAndSupervisor.countsUser)
  #expect(Rv64PerformancePrivilege.userAndSupervisor.countsSupervisor)

  #expect(Rv64PerformanceFilteringEvidence(machineCounterAccess: 1, exactPrivilegeFiltering: true) != nil)
  #expect(Rv64PerformanceFilteringEvidence(machineCounterAccess: 0, exactPrivilegeFiltering: false) == nil)
  #expect(Rv64PerformanceFilteringEvidence(machineCounterAccess: UInt64(1) << 32, exactPrivilegeFiltering: true) == nil)
}

@Test func inventoryFindsSparseHpmCountersAndRejectsMalformedEvidence() throws {
  var machine = PerformanceMachine(count: 80)
  for index in machine.counters.indices { machine.counters[index].firmware = true }
  machine.counters[70].firmware = false
  machine.counters[70].csr = 0xc1f
  machine.counters[71].firmware = false
  machine.counters[71].csr = 0xc03

  let inventory = try #require(probedInventory(&machine))
  #expect(inventory.logicalIndex(ofHpm: 31) == 70)
  #expect(inventory.logicalIndex(ofHpm: 3) == 71)
  #expect(inventory.width(ofHpm: 31) == 48)
  #expect(inventory.containsHpm(4) == false)
  #expect(inventory.programmableHpmMask == (UInt32(1) << 31) | (UInt32(1) << 3))

  var malformed = PerformanceMachine()
  malformed.malformedInfo.insert(9)
  #expect(inventoryProbeFailure(&malformed) == .malformedCounterInfo)

  var duplicate = PerformanceMachine()
  duplicate.counters[10].csr = 0xc03
  #expect(inventoryProbeFailure(&duplicate) == .malformedCounterInfo)

  var missing = PerformanceMachine()
  missing.missingInfo.insert(4)
  #expect(inventoryProbeFailure(&missing) == .counterInfoUnavailable)

  var unavailable = PerformanceMachine()
  unavailable.present = false
  #expect(inventoryProbeFailure(&unavailable) == .pmuUnavailable)
}

@Test func acquisitionUsesExactCounterAndInstallsOverflowOwnership() throws {
  var machine = PerformanceMachine()
  var ownership = lifetimeOwnership()
  let inventory = try #require(probedInventory(&machine))
  let program = try #require(acquiredProgram(
    machine: &machine,
    inventory: inventory,
    ownership: &ownership,
    event: .cache(target: .lastLevel, operation: .read, result: .miss),
    privilege: .userAndSupervisor,
    period: 1234))

  #expect(program.counter.logicalIndex == 3)
  #expect(program.counter.hpmIndex == 3)
  #expect(program.period == 1234)
  #expect(machine.lastConfigureBase == 0)
  #expect(machine.lastConfigureMask == UInt64(1) << 3)
  #expect(machine.lastConfigureFlags == Rv64PerformancePrivilege.userAndSupervisor.configurationFlags)
  #expect(machine.lastConfigureEvent == (UInt64(1) << 16) | (UInt64(2) << 3) | 1)
  #expect(machine.lastConfigureData == 0)
  #expect(ownership.owner(ofHpm: 3) == .profiling)
}

@Test func acquisitionUsesWindowedLogicalIndicesForSparseCounters() throws {
  var machine = PerformanceMachine(count: 80)
  for index in machine.counters.indices { machine.counters[index].firmware = true }
  machine.counters[70].firmware = false
  machine.counters[70].csr = 0xc1f
  var ownership = Rv64CounterOverflowOwnership()
  let inventory = try #require(probedInventory(&machine))

  let program = try #require(acquiredProgram(
    machine: &machine, inventory: inventory, ownership: &ownership))
  #expect(program.counter.logicalIndex == 70)
  #expect(program.counter.hpmIndex == 31)
  #expect(program.counter.sbiBase == 64)
  #expect(program.counter.sbiMask == UInt64(1) << 6)
  #expect(machine.lastConfigureBase == 64)
  #expect(machine.lastConfigureMask == UInt64(1) << 6)
  #expect(ownership.owner(ofHpm: 31) == .profiling)
}

@Test func acquisitionHonoursOwnershipWidthAccessAndEventSupport() throws {
  var machine = PerformanceMachine()
  machine.counters[3].width = 31
  machine.counters[4].width = 32
  var ownership = lifetimeOwnership()
  #expect({ ownership.acquireProfiling(4) }())
  let inventory = try #require(probedInventory(&machine))

  let result = Rv64PerformanceCounterAcquisition.acquire(
    event: .general(.instructions),
    privilege: .user,
    period: 100,
    inventory: inventory,
    evidence: filteringEvidence(),
    ownership: &ownership,
    machine: &machine)
  guard case .success(let program) = result else {
    Issue.record("wide unowned counter should accept a 100-event period")
    return
  }
  // hpmcounter3 is below the session-counter width floor and hpmcounter4 is
  // already owned; the exact first usable counter is hpmcounter5.
  #expect(program.counter.hpmIndex == 5)

  var noAccess = PerformanceMachine()
  let noAccessInventory = try #require(probedInventory(&noAccess))
  var noAccessOwnership = Rv64CounterOverflowOwnership()
  let inaccessible = Rv64PerformanceCounterAcquisition.acquire(
    event: .general(.instructions),
    privilege: .user,
    period: 100,
    inventory: noAccessInventory,
    evidence: filteringEvidence(mask: 0),
    ownership: &noAccessOwnership,
    machine: &noAccess)
  #expect(inaccessible == .failure(.noUnownedCounter))

  var unsupported = PerformanceMachine()
  unsupported.unsupportedEvents.insert(Rv64PerformanceEvent.general(.busCycles).index)
  let unsupportedInventory = try #require(probedInventory(&unsupported))
  var unsupportedOwnership = Rv64CounterOverflowOwnership()
  let unsupportedResult = Rv64PerformanceCounterAcquisition.acquire(
    event: .general(.busCycles),
    privilege: .user,
    period: 100,
    inventory: unsupportedInventory,
    evidence: filteringEvidence(),
    ownership: &unsupportedOwnership,
    machine: &unsupported)
  #expect(unsupportedResult == .failure(.eventUnsupported))
  #expect(unsupportedOwnership.profilingMask == 0)

  var narrow = PerformanceMachine(width: 8)
  let narrowInventory = try #require(probedInventory(&narrow))
  var narrowOwnership = Rv64CounterOverflowOwnership()
  let narrowResult = Rv64PerformanceCounterAcquisition.acquire(
    event: .general(.instructions),
    privilege: .user,
    period: 1000,
    inventory: narrowInventory,
    evidence: filteringEvidence(),
    ownership: &narrowOwnership,
    machine: &narrow)
  #expect(narrowResult == .failure(.periodExceedsCounters))

  var oneBit = PerformanceMachine(width: 1)
  let oneBitInventory = try #require(probedInventory(&oneBit))
  var oneBitOwnership = Rv64CounterOverflowOwnership()
  let countingResult = Rv64PerformanceCounterAcquisition.acquire(
    event: .general(.instructions),
    privilege: .user,
    period: 0,
    inventory: oneBitInventory,
    evidence: filteringEvidence(),
    ownership: &oneBitOwnership,
    machine: &oneBit)
  #expect(countingResult == .failure(.periodExceedsCounters))

  // The architecture-neutral maximum sampling period is exactly half of a
  // 32-bit counter's modulus. That boundary is valid: the reload value is
  // the top-bit pattern, which stays set until the overflow clears it.
  var exactHalf = PerformanceMachine(width: 32)
  let exactHalfInventory = try #require(probedInventory(&exactHalf))
  var exactHalfOwnership = Rv64CounterOverflowOwnership()
  let exactHalfResult = Rv64PerformanceCounterAcquisition.acquire(
    event: .general(.instructions),
    privilege: .user,
    period: UInt64(1) << 31,
    inventory: exactHalfInventory,
    evidence: filteringEvidence(),
    ownership: &exactHalfOwnership,
    machine: &exactHalf)
  guard case .success(let exactHalfProgram) = exactHalfResult else {
    Issue.record("a 32-bit counter rejected a period occupying exactly its upper half")
    return
  }
  #expect(exactHalfProgram.initialValue == (UInt64(1) << 31))
}

@Test func counterAccountingSurvivesPauseResumeAndWidthWrap() throws {
  var machine = PerformanceMachine(width: 32)
  var ownership = Rv64CounterOverflowOwnership()
  let inventory = try #require(probedInventory(&machine))
  let program = try #require(acquiredProgram(
    machine: &machine, inventory: inventory, ownership: &ownership, period: 100))
  var counter = Rv64ProfiledCounter(program: program)

  let started = counter.start(&machine)
  #expect(started)
  #expect(machine.sie & Rv64InterruptEnable.counterOverflow != 0)
  machine.run(80)
  let afterEighty = counter.read(&machine)
  #expect(afterEighty == 80)
  let pausedTotal = counter.pause(&machine)
  #expect(pausedTotal == 80)
  let pausedValue = machine.counters[3].value
  machine.run(400)
  #expect(machine.counters[3].value == pausedValue)
  let resumed = counter.resume(&machine)
  #expect(resumed)
  machine.run(15)
  let afterNinetyFive = counter.read(&machine)
  #expect(afterNinetyFive == 95)
  #expect(counter.total == 95)

  machine.run(5)
  #expect(machine.readSCounterOverflow() & UInt64(program.counter.overflowBit) != 0)
  let atWidthBoundary = counter.read(&machine)
  #expect(atWidthBoundary == 100)
  #expect(counter.completedSamples == 0)
}

@Test func countingOnlyCounterUsesOverflowCheckpointsWithoutProducingSamples() throws {
  var machine = PerformanceMachine(width: 32)
  var ownership = Rv64CounterOverflowOwnership()
  let inventory = try #require(probedInventory(&machine))
  let program = try #require(acquiredProgram(
    machine: &machine, inventory: inventory, ownership: &ownership, period: 0))
  #expect(!program.samplesOverflow)
  let checkpoint = UInt64(1) << 31
  #expect(program.overflowPeriod == checkpoint)
  #expect(program.initialValue == checkpoint)
  var counter = Rv64ProfiledCounter(program: program)
  let started = counter.start(&machine)
  #expect(started)

  machine.run(checkpoint + 35)
  let stopped = counter.stopForOverflow(&machine)
  guard case .stopped(let account) = stopped else {
    Issue.record("counting checkpoint did not stop: \(stopped)")
    return
  }
  #expect(account.total == checkpoint + 35)
  #expect(account.periods == 0)
  #expect(account.excess == 0)
  #expect(!account.inconsistent)
  #expect(counter.completedSamples == 0)

  machine.clearCounterOverflowPending()
  let restarted = counter.restartAfterOverflow(&machine)
  #expect(restarted)
  #expect(machine.counters[3].value == program.initialValue)

  machine.run(checkpoint)
  let second = counter.stopForOverflow(&machine)
  guard case .stopped(let secondAccount) = second else {
    Issue.record("restarted counting checkpoint did not stop: \(second)")
    return
  }
  #expect(secondAccount.delta == checkpoint)
  #expect(secondAccount.total == (UInt64(1) << 32) + 35)
  #expect(secondAccount.periods == 0)
  #expect(counter.completedSamples == 0)

  var wide = PerformanceMachine(width: 64)
  var wideOwnership = Rv64CounterOverflowOwnership()
  let wideInventory = try #require(probedInventory(&wide))
  let wideProgram = try #require(acquiredProgram(
    machine: &wide, inventory: wideInventory, ownership: &wideOwnership, period: 0))
  var wideCounter = Rv64ProfiledCounter(program: wideProgram)
  let wideStarted = wideCounter.start(&wide)
  #expect(wideStarted)
  wide.run(123)
  let wideTotal = wideCounter.read(&wide)
  #expect(wideTotal == 123)
}

@Test func overflowStopAccountsDelayedPeriodsAndRestartCarriesExcess() throws {
  var machine = PerformanceMachine(width: 32)
  machine.enableCounterOverflowInterrupt()
  var ownership = Rv64CounterOverflowOwnership()
  let inventory = try #require(probedInventory(&machine))
  let program = try #require(acquiredProgram(
    machine: &machine, inventory: inventory, ownership: &ownership, period: 100))
  var counter = Rv64ProfiledCounter(program: program)
  let started = counter.start(&machine)
  #expect(started)

  machine.run(235)
  #expect(machine.deliveredOverflows == 1)
  let stopped = counter.stopForOverflow(&machine)
  guard case .stopped(let account) = stopped else {
    Issue.record("overflowing counter did not stop: \(stopped)")
    return
  }
  #expect(account.delta == 235)
  #expect(account.total == 235)
  #expect(account.periods == 2)
  #expect(account.excess == 35)
  #expect(!account.inconsistent)
  #expect(counter.completedSamples == 2)
  #expect(counter.awaitingOverflowRestart)
  #expect(!counter.running)

  machine.clearCounterOverflowPending()
  let restarted = counter.restartAfterOverflow(&machine)
  #expect(restarted)
  // Thirty-five events are already credited to the next hundred-event
  // period, so sixty-five new events reach the next boundary exactly.
  machine.run(65)
  let second = counter.stopForOverflow(&machine)
  guard case .stopped(let secondAccount) = second else {
    Issue.record("restarted counter did not stop for its overflow: \(second)")
    return
  }
  #expect(secondAccount.delta == 65)
  #expect(secondAccount.periods == 1)
  #expect(secondAccount.excess == 0)
  #expect(secondAccount.total == 300)
  #expect(counter.completedSamples == 3)
}

@Test func inconsistentOverflowAndUnreadableCounterDoNotBecomeExactEvidence() throws {
  var machine = PerformanceMachine(width: 32)
  var ownership = Rv64CounterOverflowOwnership()
  let inventory = try #require(probedInventory(&machine))
  let program = try #require(acquiredProgram(
    machine: &machine, inventory: inventory, ownership: &ownership, period: 100))
  var counter = Rv64ProfiledCounter(program: program)
  let started = counter.start(&machine)
  #expect(started)

  // Simulate machine state outside the owner rewriting the counter after
  // some valid progress. The modular distance since the checkpoint is then
  // smaller than the period even though scountovf says an overflow happened.
  machine.run(40)
  let checkpoint = counter.read(&machine)
  #expect(checkpoint == 40)
  machine.counters[3].value =
    (machine.counters[3].value + 5) & machine.counters[3].mask
  machine.counters[3].overflowed = true
  machine.sip |= Rv64InterruptEnable.counterOverflow
  let stopped = counter.stopForOverflow(&machine)
  guard case .stopped(let account) = stopped else {
    Issue.record("inconsistent overflow did not stop")
    return
  }
  #expect(account.inconsistent)
  #expect(account.periods == 0)
  #expect(counter.inconsistentOverflows == 1)

  var unreadable = PerformanceMachine(width: 32)
  var unreadableOwnership = Rv64CounterOverflowOwnership()
  let unreadableInventory = try #require(probedInventory(&unreadable))
  let unreadableProgram = try #require(acquiredProgram(
    machine: &unreadable,
    inventory: unreadableInventory,
    ownership: &unreadableOwnership,
    period: 100))
  var lostCounter = Rv64ProfiledCounter(program: unreadableProgram)
  let lostStarted = lostCounter.start(&unreadable)
  #expect(lostStarted)
  unreadable.run(120)
  unreadable.unreadableHpms.insert(unreadableProgram.counter.hpmIndex)
  let lostStop = lostCounter.stopForOverflow(&unreadable)
  #expect(lostStop == .counterUnreadable)
  #expect(lostCounter.measurementLost)
  let lostRestart = lostCounter.restartAfterOverflow(&unreadable)
  #expect(!lostRestart)
}

@Test func unreadableFirstStartRollsBackCounterAndCanReleaseOwnership() throws {
  var machine = PerformanceMachine(width: 32)
  var ownership = Rv64CounterOverflowOwnership()
  let inventory = try #require(probedInventory(&machine))
  let program = try #require(acquiredProgram(
    machine: &machine, inventory: inventory, ownership: &ownership, period: 100))
  machine.unreadableHpms.insert(program.counter.hpmIndex)
  var counter = Rv64ProfiledCounter(program: program)

  let started = counter.start(&machine)
  #expect(!started)
  let logical = Int(program.counter.logicalIndex)
  #expect(!machine.counters[logical].started)
  #expect(machine.counters[logical].event == nil)
  #expect(ownership.owner(ofHpm: program.counter.hpmIndex) == .profiling)

  // The failed first start never became measurement evidence, but the
  // acquisition token is still owned and must be returnable without a
  // counterfeit successful pause.
  let released = counter.release(&machine, ownership: &ownership)
  #expect(released)
  #expect(counter.total == 0)
  #expect(ownership.owner(ofHpm: program.counter.hpmIndex) == .unowned)
}

@Test func releaseStopsCountingAndReturnsProfilingOwnership() throws {
  var machine = PerformanceMachine(width: 32)
  var ownership = Rv64CounterOverflowOwnership()
  let inventory = try #require(probedInventory(&machine))
  let program = try #require(acquiredProgram(
    machine: &machine, inventory: inventory, ownership: &ownership, period: 100))
  var counter = Rv64ProfiledCounter(program: program)
  let started = counter.start(&machine)
  #expect(started)
  machine.run(70)

  #expect(ownership.owner(ofHpm: program.counter.hpmIndex) == .profiling)
  let released = counter.release(&machine, ownership: &ownership)
  #expect(released)
  #expect(counter.total == 70)
  #expect(ownership.owner(ofHpm: program.counter.hpmIndex) == .unowned)
  let stoppedValue = machine.counters[Int(program.counter.logicalIndex)].value
  machine.run(1000)
  #expect(machine.counters[Int(program.counter.logicalIndex)].value == stoppedValue)
}

@Test func acquisitionAndOverflowAccountingStayFlatAtCounterScale() throws {
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for round in 0..<20_000 {
      var machine = PerformanceMachine(width: 32)
      var ownership = Rv64CounterOverflowOwnership()
      guard let inventory = probedInventory(&machine),
        let program = acquiredProgram(
          machine: &machine,
          inventory: inventory,
          ownership: &ownership,
          period: 64)
      else {
        Issue.record("scale acquisition failed")
        return
      }
      var counter = Rv64ProfiledCounter(program: program)
      let started = counter.start(&machine)
      #expect(started)
      machine.run(UInt64(64 + (round % 29)))
      guard case .stopped(let account) = counter.stopForOverflow(&machine) else {
        Issue.record("scale overflow did not stop")
        return
      }
      checksum &+= account.total &+ UInt64(account.periods) &+ account.excess
      machine.clearCounterOverflowPending()
      let restarted = counter.restartAfterOverflow(&machine)
      #expect(restarted)
      let released = counter.release(&machine, ownership: &ownership)
      #expect(released)
    }
  }
  #expect(checksum != 0)
  print("rv64 profiling counters: 20000 acquire/overflow/release rounds in \(elapsed)")
}
