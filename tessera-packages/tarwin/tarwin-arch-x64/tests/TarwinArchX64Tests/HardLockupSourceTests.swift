import Testing

@testable import TarwinArchX64

/// A CPU's performance-monitoring registers: an Intel CPU with three fixed
/// counters, an AMD CPU with or without PerfMonV2, or a hypervisor that
/// names counters and drops what is written to them.
private struct Machine: X64PerformanceRegisters {
  /// `mute` keeps a counter's value and drops its control.
  enum Model { case intel, amd, amdV2, deaf, mute }
  let model: Model
  var width: UInt64 = 48
  var msr: [UInt32: UInt64] = [:]
  var writes: [UInt32] = []
  /// NMIs the local APIC delivered for a counter overflow.
  var delivered = 0

  init(_ model: Model) {
    self.model = model
    // Reset state: the performance entry masked, AMD's global enables set.
    msr[X64X2APICMSR.lvtPerformance] = 1 << 16
    if model == .amdV2 { msr[X64PerformanceMSR.amdGlobalControl] = 0x3f }
  }

  var mask: UInt64 { (1 << width) - 1 }

  mutating func readMSR(_ number: UInt32) -> UInt64 { msr[number, default: 0] }

  mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
    writes.append(number)
    if model == .deaf, number != X64X2APICMSR.lvtPerformance { return }
    if model == .mute, number == X64PerformanceMSR.amdEventSelect0 { return }
    switch number {
    case X64PerformanceMSR.intelGlobalStatusReset:
      msr[X64PerformanceMSR.intelGlobalStatus, default: 0] &= ~value
    case X64PerformanceMSR.amdGlobalStatusClear:
      msr[X64PerformanceMSR.amdGlobalStatus, default: 0] &= ~value
    default:
      msr[number] = value
    }
  }

  private func counting(_ fixed: UInt32) -> Bool {
    let control = msr[X64PerformanceMSR.intelFixedControl, default: 0] >> UInt64(4 * fixed)
    let global = msr[X64PerformanceMSR.intelGlobalControl, default: 0] >> UInt64(32 + fixed)
    return control & 3 != 0 && global & 1 != 0
  }

  private mutating func overflowed(statusBit: UInt64?, status: UInt32) {
    if let statusBit { msr[status, default: 0] |= statusBit }
    let entry = msr[X64X2APICMSR.lvtPerformance, default: 0]
    guard entry & (1 << 16) == 0 else { return }
    delivered += 1
    // An Intel local APIC masks the entry as it delivers.
    if model == .intel { msr[X64X2APICMSR.lvtPerformance] = entry | (1 << 16) }
  }

  /// The CPU runs, not halted, for `cycles` counts of every counter.
  mutating func run(_ cycles: UInt64) {
    switch model {
    case .intel:
      for fixed: UInt32 in 0...2 where counting(fixed) {
        let number = X64PerformanceMSR.intelFixedCounter0 + fixed
        let (sum, carry) = (msr[number, default: 0] | ~mask).addingReportingOverflow(cycles)
        msr[number] = sum & mask
        let interrupts =
          msr[X64PerformanceMSR.intelFixedControl, default: 0] >> UInt64(4 * fixed + 3) & 1 != 0
        if carry, interrupts {
          overflowed(
            statusBit: 1 << UInt64(32 + fixed), status: X64PerformanceMSR.intelGlobalStatus)
        }
      }
    case .amd, .amdV2:
      let select = msr[X64PerformanceMSR.amdEventSelect0, default: 0]
      let enabled =
        select & (1 << 22) != 0
        && (model == .amd || msr[X64PerformanceMSR.amdGlobalControl, default: 0] & 1 != 0)
      guard enabled else { return }
      let number = X64PerformanceMSR.amdCounter0
      let (sum, carry) = (msr[number, default: 0] | ~mask).addingReportingOverflow(cycles)
      msr[number] = sum & mask
      if carry, select & (1 << 20) != 0 {
        overflowed(
          statusBit: model == .amdV2 ? 1 : nil, status: X64PerformanceMSR.amdGlobalStatus)
      }
    case .deaf, .mute:
      break
    }
  }
}

/// CPUID leaf 0xA of an Intel CPU: version, fixed counters, their width,
/// and the events it says it does not count.
private func leafA(
  version: UInt32 = 5, fixed: UInt32 = 3, width: UInt32 = 48, absent: UInt32 = 0,
  bitmap: UInt32 = 0
) -> (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32) {
  (version | 8 << 8 | 48 << 16 | 7 << 24, absent, bitmap, fixed | width << 5)
}

private let none: (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32) = (0, 0, 0, 0)

private func counter(for model: Machine.Model) throws -> X64LockupCounter {
  switch model {
  case .intel: return try #require(X64LockupCounter(vendor: .intel, leafA: leafA()))
  case .amd, .deaf, .mute: return try #require(X64LockupCounter(vendor: .amd, leafA: none))
  case .amdV2:
    return try #require(X64LockupCounter(vendor: .amd, leafA: none, perfMonV2EAX: 1))
  }
}

@Test func theCounterIsChosenFromWhatTheProcessorEnumerates() throws {
  let reference = try #require(X64LockupCounter(vendor: .intel, leafA: leafA()))
  #expect(reference.kind == .intelReferenceCycles)
  #expect(reference.slot == 34)
  #expect(reference.bit == UInt64(1) << 34)
  #expect(reference.countsAtFixedRate)
  // Reference cycles not counted, or no third fixed counter: core cycles.
  for leaf in [leafA(absent: 1 << 2), leafA(fixed: 2)] {
    let core = try #require(X64LockupCounter(vendor: .intel, leafA: leaf))
    #expect(core.kind == .intelCoreCycles)
    #expect(core.slot == 33)
    #expect(!core.countsAtFixedRate)
  }
  // The version 5 bitmap names a fixed counter the count does not reach.
  #expect(
    X64LockupCounter(vendor: .intel, leafA: leafA(fixed: 0, bitmap: 1 << 2))?.kind
      == .intelReferenceCycles)
  // No fixed counters or global registers before version 2, none on a
  // virtual CPU without a PMU, none that counts neither kind of cycle.
  #expect(X64LockupCounter(vendor: .intel, leafA: leafA(version: 1)) == nil)
  #expect(X64LockupCounter(vendor: .intel, leafA: none) == nil)
  #expect(X64LockupCounter(vendor: .intel, leafA: leafA(fixed: 1)) == nil)
  #expect(X64LockupCounter(vendor: .intel, leafA: leafA(absent: 0b101)) == nil)

  // AMD: the base counters on hardware; under a hypervisor only where
  // CPUID names counters.
  #expect(X64LockupCounter(vendor: .amd, leafA: none)?.kind == .amdCoreCycles)
  #expect(X64LockupCounter(vendor: .amd, leafA: none)?.slot == 0)
  #expect(X64LockupCounter(vendor: .amd, leafA: none, hypervisor: true) == nil)
  #expect(
    X64LockupCounter(vendor: .amd, leafA: none, hypervisor: true, extendedFeaturesECX: 1 << 23)
      != nil)
  let v2 = try #require(
    X64LockupCounter(vendor: .amd, leafA: none, hypervisor: true, perfMonV2EAX: 1))
  #expect(v2.amdGlobalRegisters)
}

@Test func aPeriodIsTheIntervalAtTheCountersRate() throws {
  let counter = try #require(X64LockupCounter(vendor: .intel, leafA: leafA()))
  let source = try #require(
    X64HardLockupSource(counter: counter, nanoseconds: 4_500_000_000, countsPerSecond: 3_000_000_000))
  #expect(source.period == 13_500_000_000)
  // A rate that is not a whole number of counts a nanosecond.
  #expect(
    X64HardLockupSource(counter: counter, nanoseconds: 1_500_000_001, countsPerSecond: 2_999_999_999)?
      .period == 4_500_000_001)
  #expect(X64HardLockupSource(counter: counter, nanoseconds: 0, countsPerSecond: 1) == nil)
  #expect(X64HardLockupSource(counter: counter, nanoseconds: 1, countsPerSecond: 0) == nil)
  // Shorter than one count, longer than the counter, beyond 64 bits.
  #expect(X64HardLockupSource(counter: counter, nanoseconds: 1, countsPerSecond: 1) == nil)
  #expect(X64HardLockupSource(counter: counter, period: counter.longestPeriod) != nil)
  #expect(X64HardLockupSource(counter: counter, period: counter.longestPeriod + 1) == nil)
  #expect(
    X64HardLockupSource(counter: counter, nanoseconds: .max, countsPerSecond: .max) == nil)
}

@Test(arguments: [Machine.Model.intel, .amd, .amdV2])
private func anArmedSourceInterruptsOncePerPeriodOfUnhaltedCycles(model: Machine.Model) throws {
  var machine = Machine(model)
  let source = try #require(X64HardLockupSource(counter: try counter(for: model), period: 1000))
  // Nothing armed: an NMI is someone else's and nothing is written.
  #expect(!source.claim(&machine))
  #expect(machine.writes.isEmpty)

  #expect(source.arm(&machine))
  for round in 1...3 {
    machine.run(999)
    #expect(machine.delivered == round - 1)
    // An NMI with another cause before the period is over is not claimed.
    let before = machine.writes.count
    #expect(!source.claim(&machine))
    #expect(machine.writes.count == before)
    machine.run(1)
    #expect(machine.delivered == round)
    #expect(source.claim(&machine))
    // Acknowledged: a second NMI is not the counter's.
    #expect(!source.claim(&machine))
  }
  // A halted CPU counts nothing, so it is never interrupted: no run, no NMI.
  #expect(machine.delivered == 3)

  source.disarm(&machine)
  machine.run(1_000_000)
  #expect(machine.delivered == 3)
  #expect(!source.claim(&machine))
  // Armed again (after resume, or coming back online) it starts a whole period.
  #expect(source.arm(&machine))
  machine.run(999)
  #expect(machine.delivered == 3)
  machine.run(1)
  #expect(machine.delivered == 4)
  #expect(source.claim(&machine))
}

@Test func armingLeavesOtherCountersAsTheyWere() throws {
  var machine = Machine(.intel)
  // A profiler counts instructions on fixed counter 0 and on a general counter.
  machine.msr[X64PerformanceMSR.intelFixedControl] = 0xb
  machine.msr[X64PerformanceMSR.intelGlobalControl] = 1 << 32 | 1
  machine.msr[X64PerformanceMSR.intelGlobalStatus] = 1
  let source = try #require(X64HardLockupSource(counter: try counter(for: .intel), period: 50))
  #expect(source.arm(&machine))
  #expect(machine.msr[X64PerformanceMSR.intelFixedControl]! & 0xf == 0xb)
  #expect(machine.msr[X64PerformanceMSR.intelGlobalControl]! & (1 << 32 | 1) == 1 << 32 | 1)
  // The profiler's overflow is not claimed and stays recorded for it.
  #expect(!source.claim(&machine))
  machine.run(50)
  #expect(source.claim(&machine))
  #expect(machine.msr[X64PerformanceMSR.intelGlobalStatus]! & 1 == 1)
  source.disarm(&machine)
  #expect(machine.msr[X64PerformanceMSR.intelFixedControl]! == 0xb)
  #expect(machine.msr[X64PerformanceMSR.intelGlobalControl]! == 1 << 32 | 1)
  machine.run(50)
  #expect(!source.claim(&machine))
}

@Test(arguments: [Machine.Model.deaf, .mute])
private func aProcessorThatDropsTheWritesIsNotArmed(model: Machine.Model) throws {
  var machine = Machine(model)
  let source = try #require(X64HardLockupSource(counter: try counter(for: model), period: 1000))
  #expect(!source.arm(&machine))
  #expect(!source.claim(&machine))
  // The performance entry was not opened for a counter that does not count.
  #expect(machine.msr[X64X2APICMSR.lvtPerformance]! & (1 << 16) != 0)
}

@Test(arguments: [Machine.Model.intel, .amd])
private func everyNMIAsksTheCounterAtScale(model: Machine.Model) throws {
  var machine = Machine(model)
  let source = try #require(X64HardLockupSource(counter: try counter(for: model), period: 1000))
  #expect(source.arm(&machine))
  let armed = machine.writes.count
  let clock = ContinuousClock()
  var claimed = 0
  let elapsed = clock.measure {
    // NMIs with another cause (stop requests, hardware): answered from reads alone.
    for _ in 0..<1_000_000 where source.claim(&machine) { claimed += 1 }
  }
  #expect(claimed == 0)
  #expect(machine.writes.count == armed)
  var periods = 0
  let rearm = clock.measure {
    for _ in 0..<2_000 {
      machine.run(1000)
      if source.claim(&machine) { periods += 1 }
    }
  }
  #expect(periods == 2_000)
  #expect(machine.delivered == 2_000)
  print("x64 hard-lockup source (\(model)): 1000000 foreign NMIs asked in \(elapsed), 2000 periods claimed in \(rearm)")
}

@Test func sharedOverflowServiceClaimKeepsThePerformanceEntryMasked() throws {
  var machine = Machine(.intel)
  let source = try #require(X64HardLockupSource(counter: try counter(for: .intel), period: 1000))
  #expect(source.arm(&machine))
  machine.run(1000)
  #expect(machine.delivered == 1)
  let deliveredEntry = machine.msr[X64X2APICMSR.lvtPerformance, default: 0]
  #expect(deliveredEntry & (1 << 16) != 0)

  #expect(source.claimDuringSharedOverflowService(&machine))
  // The watchdog counter is restarted and acknowledged, but reopening the
  // shared interrupt remains the router's single decision after simultaneous
  // profiling bits have been serviced.
  #expect(machine.msr[X64X2APICMSR.lvtPerformance, default: 0] == deliveredEntry)
  #expect(machine.msr[X64PerformanceMSR.intelGlobalStatus, default: 0]
    & (UInt64(1) << 34) == 0)

  machine.run(1000)
  // The masked entry cannot deliver a second interrupt, although the counter
  // overflowed. The ordinary NMI-owner claim remains the form that reopens
  // delivery when no shared router is in control.
  #expect(machine.delivered == 1)
  #expect(source.claim(&machine))
  #expect(
    machine.msr[X64X2APICMSR.lvtPerformance, default: 0] == X64HardLockupSource.performanceEntry)
}
