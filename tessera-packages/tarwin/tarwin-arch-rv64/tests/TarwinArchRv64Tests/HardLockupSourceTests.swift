import Testing

@testable import TarwinArchRv64

/// A hart's SBI PMU implementation, hpmcounters, sip/sie and scountovf. It
/// follows the architectural rules the source relies on: overflow sets the
/// counter's sticky OF bit and LCOFIP, and starting reopens OF only after
/// LCOFIP has been cleared.
private struct Machine: Rv64PerformanceMachine {
  struct Counter {
    var csr: UInt16
    var width: UInt8
    var firmware = false
    var reference = true
    var event: UInt64?
    var started = false
    var value: UInt64 = 0
    var overflowed = false
    var mask: UInt64 { width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1 }
    var hpm: UInt8? {
      guard !firmware, csr >= 0xc03, csr <= 0xc1f else { return nil }
      return UInt8(csr - 0xc00)
    }
  }

  var counters: [Counter]
  var supportsReference = true
  var present = true
  var sip: UInt64 = 0
  var sie: UInt64 = 0
  var delivered = 0
  var refuseStarts = false
  var stopError: Int64 = 0

  init(count: Int = 8, supportsReference: Bool = true) {
    counters = []
    // Logical indices and CSR offsets correspond on this machine, as in the
    // SBI reference implementation: 0 cycle, 2 instret, 3+ hpmcounters.
    for index in 0..<count { counters.append(Counter(csr: UInt16(0xc00 + index), width: 48)) }
    self.supportsReference = supportsReference
  }

  mutating func pmuPresent() -> Bool { present }
  mutating func pmuCounterCount() -> UInt64? { present ? UInt64(counters.count) : nil }
  mutating func pmuCounterInfo(_ counter: UInt64) -> UInt64? {
    guard counter < UInt64(counters.count) else { return nil }
    let one = counters[Int(counter)]
    return UInt64(one.csr) | UInt64(one.width - 1) << 12
      | (one.firmware ? UInt64(1) << 63 : 0)
  }

  mutating func pmuConfigureMatching(
    base: UInt64, mask: UInt64, flags: UInt64, event: UInt64, eventData: UInt64
  ) -> UInt64? {
    guard flags == Rv64PMU.supervisorOnlyConfigFlags, eventData == 0 else { return nil }
    if event == Rv64PMU.referenceCPUCyclesEvent, !supportsReference { return nil }
    var bit: UInt64 = 0
    while bit < 64 {
      let logical = base + bit
      if mask & (UInt64(1) << bit) != 0, logical < UInt64(counters.count),
        !counters[Int(logical)].started, counters[Int(logical)].event == nil,
        event != Rv64PMU.referenceCPUCyclesEvent || counters[Int(logical)].reference
      {
        counters[Int(logical)].event = event
        return logical
      }
      bit += 1
    }
    return nil
  }

  mutating func pmuStartCounter(
    base: UInt64, mask: UInt64, flags: UInt64, initialValue: UInt64
  ) -> Int64 {
    guard !refuseStarts, mask == 1, base < UInt64(counters.count),
      flags == Rv64PMU.startSetInitialValue, counters[Int(base)].event != nil
    else { return -3 }
    if counters[Int(base)].started { return -7 }
    counters[Int(base)].value = initialValue & counters[Int(base)].mask
    // SBI firmware clears OF here only when software has already cleared the
    // interrupt-pending bit; otherwise the old interrupt would be lost.
    if sip & Rv64InterruptEnable.counterOverflow == 0 { counters[Int(base)].overflowed = false }
    counters[Int(base)].started = true
    return 0
  }

  mutating func pmuStopCounter(base: UInt64, mask: UInt64, flags: UInt64) -> Int64 {
    if stopError != 0 { return stopError }
    guard mask == 1, base < UInt64(counters.count), flags & ~Rv64PMU.stopReset == 0 else { return -3 }
    guard counters[Int(base)].started else { return Rv64PMU.errorAlreadyStopped }
    counters[Int(base)].started = false
    if flags & Rv64PMU.stopReset != 0 { counters[Int(base)].event = nil }
    return 0
  }

  private func overflowWord() -> UInt64 {
    var word: UInt64 = 0
    for counter in counters where counter.overflowed {
      if let hpm = counter.hpm { word |= UInt64(1) << UInt64(hpm) }
    }
    return word
  }

  mutating func readSCounterOverflow() -> UInt64 { overflowWord() }
  mutating func readInterruptPending() -> UInt64 { sip }
  mutating func clearCounterOverflowPending() { sip &= ~Rv64InterruptEnable.counterOverflow }
  mutating func enableCounterOverflowInterrupt() { sie |= Rv64InterruptEnable.counterOverflow }

  /// The hart runs in supervisor mode for `cycles` cycles.
  mutating func run(_ cycles: UInt64) {
    for index in counters.indices where counters[index].started {
      let mask = counters[index].mask
      let (sum, carry) = (counters[index].value | ~mask).addingReportingOverflow(cycles)
      counters[index].value = sum & mask
      if carry, !counters[index].overflowed {
        counters[index].overflowed = true
        sip |= Rv64InterruptEnable.counterOverflow
        if sie & Rv64InterruptEnable.counterOverflow != 0 { delivered += 1 }
      }
    }
  }
}

private func configuredSource(
  _ machine: inout Machine, period: UInt64 = 1000
) throws -> Rv64HardLockupSource {
  try #require(
    Rv64HardLockupSource.configure(
      nanoseconds: period, countsPerSecond: 1_000_000_000, machine: &machine))
}

@Test func configurationChoosesAnOverflowCapableCounterAndEvent() throws {
  var machine = Machine()
  // Fixed cycle and instret counters can count the event but have no
  // scountovf bit; a firmware counter is not a hardware hpmcounter.
  machine.counters[3].firmware = true
  let source = try configuredSource(&machine)
  #expect(source.counter.logicalIndex == 4)
  #expect(source.counter.hpmIndex == 4)
  #expect(source.event == .referenceCPUCycles)
  #expect(machine.counters[0].event == nil && machine.counters[2].event == nil)
  #expect(machine.counters[4].event == Rv64PMU.referenceCPUCyclesEvent)

  var noReference = Machine(supportsReference: false)
  let fallback = try configuredSource(&noReference)
  #expect(fallback.event == .cpuCycles)
  #expect(noReference.counters[Int(fallback.counter.logicalIndex)].event == Rv64PMU.cpuCyclesEvent)

  var mixed = Machine()
  mixed.counters[3].reference = false
  let preferred = try configuredSource(&mixed)
  #expect(preferred.counter.logicalIndex == 4)
  #expect(preferred.event == .referenceCPUCycles)

  var high = Machine(count: 72)
  for index in high.counters.indices { high.counters[index].firmware = true }
  high.counters[70].firmware = false
  high.counters[70].csr = 0xc1f
  let highSource = try configuredSource(&high)
  #expect(highSource.counter.logicalIndex == 70)
  #expect(highSource.counter.hpmIndex == 31)
  #expect(highSource.arm(&high))
  high.run(1000)
  #expect(highSource.claim(&high) == .heartbeat)

  var absent = Machine()
  absent.present = false
  #expect(Rv64HardLockupSource.configure(nanoseconds: 1, countsPerSecond: 1, machine: &absent) == nil)
}

@Test func reservedCounterInfoBitsAreNotHpmEvidence() {
  let width47 = UInt64(47) << 12
  let hardware = Rv64PMUCounterInfo(rawValue: 0xc03 | width47)
  #expect(hardware.isWellFormed)
  #expect(hardware.hpmIndex == 3)
  let malformed = Rv64PMUCounterInfo(rawValue: 0xc03 | width47 | (UInt64(1) << 18))
  #expect(!malformed.isWellFormed)
  #expect(malformed.hpmIndex == nil)
  #expect(Rv64LockupCounter(logicalIndex: 4, info: malformed) == nil)
}

@Test func anExactlyHalfWidthPeriodIsValidCounterEvidence() throws {
  let width32 = UInt64(31) << 12
  let info = Rv64PMUCounterInfo(rawValue: 0xc03 | width32)
  let counter = try #require(Rv64LockupCounter(logicalIndex: 3, info: info))
  #expect(counter.longestPeriod == (UInt64(1) << 31))
  #expect(Rv64HardLockupSource(
    counter: counter, event: .cpuCycles, period: UInt64(1) << 31) != nil)
  #expect(Rv64HardLockupSource(
    counter: counter, event: .cpuCycles, period: (UInt64(1) << 31) + 1) == nil)
}

@Test func aPeriodIsTheIntervalAtTheCountersRate() {
  #expect(Rv64HardLockupSource.period(nanoseconds: 4_500_000_000, countsPerSecond: 3_000_000_000) == 13_500_000_000)
  #expect(Rv64HardLockupSource.period(nanoseconds: 1_500_000_001, countsPerSecond: 2_999_999_999) == 4_500_000_001)
  #expect(Rv64HardLockupSource.period(nanoseconds: 0, countsPerSecond: 1) == nil)
  #expect(Rv64HardLockupSource.period(nanoseconds: 1, countsPerSecond: 0) == nil)
  #expect(Rv64HardLockupSource.period(nanoseconds: 1, countsPerSecond: 1) == nil)
  #expect(Rv64HardLockupSource.period(nanoseconds: .max, countsPerSecond: .max) == nil)
}

@Test func anArmedSourceInterruptsOncePerPeriodOfSupervisorCycles() throws {
  var machine = Machine()
  let source = try configuredSource(&machine, period: 1000)
  machine.run(2000)
  #expect(machine.delivered == 0)
  #expect(source.claim(&machine) == .anotherOverflow)

  #expect(source.arm(&machine))
  #expect(machine.sie & Rv64InterruptEnable.counterOverflow != 0)
  for round in 1...3 {
    machine.run(999)
    #expect(machine.delivered == round - 1)
    machine.sip |= Rv64InterruptEnable.counterOverflow
    #expect(source.claim(&machine) == .anotherOverflow)
    machine.clearCounterOverflowPending()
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
  machine.run(999)
  #expect(machine.delivered == 3)
  machine.run(1)
  #expect(machine.delivered == 4)
  #expect(source.claim(&machine) == .heartbeat)
}

@Test func anotherCountersOverflowIsLeftForItsOwner() throws {
  var machine = Machine()
  let source = try configuredSource(&machine, period: 1000)
  #expect(source.arm(&machine))
  let watchdog = Int(source.counter.logicalIndex)
  let other = watchdog == 4 ? 5 : 4
  machine.counters[other].event = Rv64PMU.cpuCyclesEvent
  machine.counters[other].started = true
  machine.counters[other].value = machine.counters[other].mask - 3
  machine.run(4)
  #expect(machine.counters[other].overflowed)
  let pending = machine.sip
  let overflow = machine.readSCounterOverflow()
  #expect(source.claim(&machine) == .anotherOverflow)
  #expect(machine.sip == pending)
  #expect(machine.readSCounterOverflow() == overflow)
  #expect(machine.counters[other].started)

  machine.run(996)
  #expect(source.claim(&machine) == .heartbeat)
  #expect(machine.counters[other].started)
  #expect(machine.counters[other].overflowed)
}

@Test func aDisarmedOrRefusedCounterIsNotRestartedByTheHandler() throws {
  var machine = Machine()
  let source = try configuredSource(&machine, period: 100)
  #expect(source.arm(&machine))
  machine.run(100)
  source.disarm(&machine)
  let pending = machine.sip
  #expect(source.claim(&machine) == .anotherOverflow)
  #expect(machine.sip == pending)
  #expect(!machine.counters[Int(source.counter.logicalIndex)].started)

  var refused = Machine()
  let second = try configuredSource(&refused, period: 100)
  #expect(second.arm(&refused))
  refused.run(100)
  refused.refuseStarts = true
  #expect(second.claim(&refused) == .heartbeatWithoutRestart)
  #expect(!refused.counters[Int(second.counter.logicalIndex)].started)
  #expect(refused.sip & Rv64InterruptEnable.counterOverflow == 0)

  var broken = Machine()
  let third = try configuredSource(&broken, period: 100)
  #expect(third.arm(&broken))
  broken.run(100)
  broken.stopError = -3
  #expect(third.claim(&broken) == .heartbeatWithoutRestart)
  #expect(broken.sip & Rv64InterruptEnable.counterOverflow != 0)
  #expect(broken.counters[Int(third.counter.logicalIndex)].started)
}

@Test func aRefusedArmLeavesTheSharedOverflowEnableAsItWas() throws {
  var machine = Machine()
  let source = try configuredSource(&machine, period: 100)
  machine.refuseStarts = true
  machine.sie |= Rv64InterruptEnable.counterOverflow
  #expect(!source.arm(&machine))
  #expect(machine.sie & Rv64InterruptEnable.counterOverflow != 0)

  machine.sie &= ~Rv64InterruptEnable.counterOverflow
  #expect(!source.arm(&machine))
  #expect(machine.sie & Rv64InterruptEnable.counterOverflow == 0)
}

@Test func counterConfigurationRunsAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<100_000 {
      var machine = Machine()
      machine.supportsReference = i & 1 == 0
      if let source = Rv64HardLockupSource.configure(
        nanoseconds: UInt64(1000 + i % 100), countsPerSecond: 1_000_000_000, machine: &machine)
      {
        sum &+= UInt64(source.counter.logicalIndex) &+ source.period
      }
    }
  }
  #expect(sum != 0)
  print("rv64 hard-lockup source: 100000 configurations in \(elapsed)")
}
