import Testing

@testable import TarwinCounters

/// Firmware with the SBI performance monitoring extension (SBI 2.0,
/// chapter 11) over `cycle`, `instret`, some programmable counters and one
/// firmware counter, with or without Sscofpmf.
final class RvModel: RvPmuAccess {
  struct Counter {
    var csr: UInt64
    var firmware = false
    var event: UInt64?
    var data: UInt64 = 0
    var flags: UInt64 = 0
    var value: UInt64 = 0
    var running = false
  }
  var counters: [Counter]
  let present: Bool
  let sscofpmf: Bool
  var overflowFlags: UInt64 = 0
  var pending = false
  var errors: [Int64] = []

  init(present: Bool = true, programmable: Int = 3, sscofpmf: Bool = true) {
    self.present = present
    self.sscofpmf = sscofpmf
    counters = [Counter(csr: 0xc00), Counter(csr: 0xc02)]
    for index in 0..<programmable { counters.append(Counter(csr: 0xc03 + UInt64(index))) }
    counters.append(Counter(csr: 0, firmware: true))
  }

  func fail(_ code: Int64) -> (Int64, UInt64) {
    errors.append(code)
    return (code, 0)
  }

  func sbi(
    _ function: UInt64, _ a0: UInt64, _ a1: UInt64, _ a2: UInt64, _ a3: UInt64, _ a4: UInt64
  ) -> (Int64, UInt64) {
    guard present else { return (-2, 0) }
    switch function {
    case 0: return (0, UInt64(counters.count))
    case 1:
      guard a0 < UInt64(counters.count) else { return fail(-3) }
      let counter = counters[Int(a0)]
      return (0, counter.firmware ? 1 << 63 : counter.csr | 63 << 12)
    case 2:
      // Counter base, mask, flags, event index, event data.
      for index in counters.indices where index >= Int(a0) && a1 & (1 << UInt64(index - Int(a0))) != 0 {
        let counter = counters[index]
        if counter.firmware || counter.event != nil { continue }
        // The fixed counters count only their own event.
        if counter.csr == 0xc00 && a3 != 1 { continue }
        if counter.csr == 0xc02 && a3 != 2 { continue }
        if a3 >> 16 == 0 && !(1...6).contains(a3) { continue }
        counters[index].event = a3
        counters[index].data = a4
        counters[index].flags = a2
        if a2 & 2 != 0 { counters[index].value = 0 }
        return (0, UInt64(index))
      }
      return fail(-2)
    case 3:
      var failed: Int64 = 0
      for index in counters.indices where index >= Int(a0) && a1 & (1 << UInt64(index - Int(a0))) != 0 {
        if counters[index].running { failed = -7; continue }
        if a2 & 1 != 0 { counters[index].value = a3 }
        counters[index].running = true
        overflowFlags &= ~(1 << (counters[index].csr & 0x1f))
      }
      return failed == 0 ? (0, 0) : fail(failed)
    case 4:
      var failed: Int64 = 0
      for index in counters.indices where index >= Int(a0) && a1 & (1 << UInt64(index - Int(a0))) != 0 {
        if !counters[index].running && a2 & 1 == 0 { failed = -8 }
        counters[index].running = false
        if a2 & 1 != 0 { counters[index].event = nil }
      }
      // Stopping a stopped counter is reported, not harmful.
      return failed == 0 ? (0, 0) : (failed, 0)
    default: return fail(-2)
    }
  }

  func readCounter(_ csr: UInt16) -> UInt64 {
    guard let counter = counters.first(where: { !$0.firmware && $0.csr == UInt64(csr) }) else {
      Issue.record("read of a counter the CPU does not have")
      return 0
    }
    return counter.value
  }
  func readOverflow() -> UInt64 {
    if !sscofpmf { Issue.record("scountovf read without Sscofpmf") }
    return overflowFlags
  }
  func clearOverflowPending() { pending = false }

  enum Mode { case user, supervisor, machine }

  /// `amount` occurrences of an event in a privilege mode. True when the
  /// counter-overflow interrupt is pending afterwards.
  @discardableResult
  func happen(_ event: UInt64, data: UInt64 = 0, _ amount: UInt64, _ mode: Mode) -> Bool {
    for index in counters.indices {
      let counter = counters[index]
      guard counter.running, counter.event == event, counter.data == data else { continue }
      let inhibited: Bool
      switch mode {
      case .user: inhibited = counter.flags & (1 << 5) != 0
      case .supervisor: inhibited = counter.flags & (1 << 6) != 0
      case .machine: inhibited = counter.flags & (1 << 7) != 0
      }
      if inhibited { continue }
      let (sum, wrapped) = counter.value.addingReportingOverflow(amount)
      counters[index].value = sum
      if wrapped, sscofpmf, counter.csr >= 0xc03 {
        overflowFlags |= 1 << (counter.csr & 0x1f)
        pending = true
      }
    }
    return pending
  }
}

@Test func rvFirmwareWithoutTheExtensionHasNoCounters() {
  #expect(RvPmu(access: RvModel(present: false), overflowInterrupt: false) == nil)
}

@Test(arguments: [true, false])
func rvSessionsCountTheirModesAndNeverMachineMode(sscofpmf: Bool) throws {
  let table = try #require(Table(capacity: 64))
  let model = RvModel(sscofpmf: sscofpmf)
  model.counters[2].running = true  // left by an earlier kernel
  model.counters[2].event = 5
  let unit = try #require(RvPmu(access: model, overflowInterrupt: sscofpmf))
  #expect(!model.counters[2].running && model.counters[2].event == nil)
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let own = cpu.start(.thread, target: 4, try selection(.instructions))
  let system = cpu.start(.system, target: 0, try selection(.instructions, kernel: true))
  let branches = cpu.start(.thread, target: 4, try selection(.branches))
  let raw = cpu.start(.thread, target: 4, try selection(.raw, raw: 0x77))
  for _ in 0..<10 {
    model.happen(2, 1_000, .user)
    model.happen(2, 200, .supervisor)
    model.happen(2, 50, .machine)
    model.happen(5, 30, .user)
    model.happen(2 << 16, data: 0x77, 4, .user)
    cpu.switched(thread: 5, process: 2)
    model.happen(2, 600, .user)  // another thread
    cpu.switched(thread: 4, process: 2)
  }
  #expect(cpu.read(own) == 10_000)
  #expect(cpu.read(system) == 18_000)
  #expect(cpu.read(branches) == 300)
  #expect(cpu.read(raw) == 40)
  for token in [own, system, branches, raw] { _ = cpu.stop(token, elsewhere: {}) }
  #expect(model.counters.allSatisfy { !$0.running && $0.event == nil })
  #expect(model.errors.isEmpty)
}

@Test func rvSamplingUsesAProgrammableCounterAndNeedsSscofpmf() throws {
  let table = try #require(Table(capacity: 64))
  let model = RvModel()
  let unit = try #require(RvPmu(access: model, overflowInterrupt: true))
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let sampling = cpu.start(.thread, target: 4, try selection(.cycles, period: 100_000))
  // `cycle` cannot report an overflow, so it was left for a counting session.
  #expect(!model.counters[0].running)
  let counting = cpu.start(.thread, target: 4, try selection(.cycles))
  var samples = 0
  for _ in 0..<30 {
    if model.happen(1, 50_000, .user) { cpu.overflow { _, _ in samples += 1 } }
    #expect(!model.pending && model.overflowFlags == 0)
  }
  #expect(samples == 15)
  #expect(cpu.read(sampling) == 1_500_000)
  #expect(cpu.read(counting) == 1_500_000)
  #expect(model.errors.isEmpty)

  let plain = RvModel(sscofpmf: false)
  let other = try #require(RvPmu(access: plain, overflowInterrupt: false))
  var second = CpuCounters(hardware: other, sessions: table.sessions)
  second.switched(thread: 9, process: 3)
  let refused = second.start(.thread, target: 9, try selection(.cycles, period: 100_000))
  #expect(second.scheduledCount == 0)
  #expect((table.sessions.unscheduled(refused) ?? 0) >= 1)
}

@Test func rvExternallyReservedCounterSurvivesDiscoveryAndIsNeverServiced() throws {
  let model = RvModel(programmable: 3)
  let reserved = UInt64(1) << 2  // slot 2 reads hpmcounter3.
  model.counters[2].event = 1
  model.counters[2].value = 0x1234_5678
  model.counters[2].running = true
  var unit = try #require(
    RvPmu(access: model, overflowInterrupt: true, externallyReservedSlots: reserved))
  #expect(model.counters[2].event == 1)
  #expect(model.counters[2].value == 0x1234_5678)
  #expect(model.counters[2].running)

  // A sampling selection cannot use cycle or instret; with hpmcounter3
  // reserved it must choose hpmcounter4 rather than stealing the owner.
  let sampling = try selection(.cycles, period: 4_096)
  #expect(unit.claim(sampling, busy: 0) == 3)
  model.pending = true
  model.overflowFlags = 1 << 3
  #expect(unit.overflowed() == 0)
  #expect(model.pending)
  model.pending = true
  model.overflowFlags = 1 << 4
  #expect(unit.overflowed() == 1 << 3)
  #expect(!model.pending)

  let impossible = RvModel(programmable: 3)
  #expect(
    RvPmu(access: impossible, overflowInterrupt: true, externallyReservedSlots: 1 << 5) == nil)
}
