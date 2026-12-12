import Testing

@testable import TarwinCounters

/// An x64 CPU's counters as the Intel SDM (volume 3, chapter 20) and the
/// AMD APM (volume 2, 13.2) describe them. A read or write of a register
/// the modelled CPU does not have is the general-protection fault it would
/// be, recorded in `faults`.
final class X64Model: X64PmuAccess {
  enum Kind { case intel, amd, other }
  let kind: Kind
  var general: Int
  var fixed: Int
  var version: UInt32
  var fullWidth: Bool
  var missingEvents: UInt32 = 0
  var amdExtended: Bool
  var amdGlobal: Bool
  var amdFamily: UInt32 = 0x19

  var select = [UInt64](repeating: 0, count: 8)
  var value = [UInt64](repeating: 0, count: 8)
  var fixedValue = [UInt64](repeating: 0, count: 3)
  var fixedControl: UInt64 = 0
  var globalControl: UInt64 = 0
  var status: UInt64 = 0
  var faults: [UInt32] = []
  /// The local APIC's performance-counter interrupt, latched.
  var interrupt = false
  let mask: UInt64 = (1 << 48) - 1

  // Intel PEBS (SDM 20.3.1.1, 20.9.2) and AMD IBS operation sampling (APM
  // 13.3). Format 0: the CPU has neither.
  var pebsFormat: UInt64 = 0
  var pebsBaseline = false
  var pebsUnavailable = false
  var pebsEnable: UInt64 = 0
  var pebsConfiguration: UInt64 = 0
  var debugStore: UInt64 = 0
  var ibs = false
  /// The CPUID feature bits of leaf 8000_001B.
  var ibsFeatures: UInt32 = 0b1101_1101
  var ibsControl: UInt64 = 0
  var ibsAddress: UInt64 = 0
  var ibsData: UInt64 = 0
  var ibsData3: UInt64 = 0
  var ibsLinear: UInt64 = 0

  init(
    _ kind: Kind, general: Int = 4, fixed: Int = 3, version: UInt32 = 4, fullWidth: Bool = true,
    amdExtended: Bool = true, amdGlobal: Bool = true
  ) {
    self.kind = kind
    self.general = general
    self.fixed = kind == .intel ? fixed : 0
    self.version = version
    self.fullWidth = fullWidth
    self.amdExtended = amdExtended
    self.amdGlobal = amdGlobal
    if kind == .amd && !amdGlobal { self.general = amdExtended ? 6 : 4 }
  }

  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> (UInt32, UInt32, UInt32, UInt32) {
    switch (kind, leaf) {
    case (.intel, 0): return (0x1b, 0x756e_6547, 0x6c65_746e, 0x4965_6e69)
    case (.intel, 1):
      return (
        0x000a_06a0, 0, (fullWidth ? 1 << 15 : 0) | (pebsFormat != 0 ? 1 << 2 : 0),
        pebsFormat != 0 ? 1 << 21 : 0
      )
    case (.intel, 0xa):
      return (version | UInt32(general) << 8 | 48 << 16 | 7 << 24, missingEvents, 0, UInt32(fixed) | 48 << 5)
    case (.amd, 0): return (0x10, 0x6874_7541, 0x444d_4163, 0x6974_6e65)
    case (.amd, 1):
      return amdFamily >= 0xf ? (0xf00 | (amdFamily - 0xf) << 20, 0, 0, 0) : (amdFamily << 8, 0, 0, 0)
    case (.amd, 0x8000_0000): return (amdGlobal ? 0x8000_0022 : 0x8000_001f, 0, 0, 0)
    case (.amd, 0x8000_0001): return (0, 0, (amdExtended ? 1 << 23 : 0) | (ibs ? 1 << 10 : 0), 0)
    case (.amd, 0x8000_001b): return (ibs ? ibsFeatures : 0, 0, 0, 0)
    case (.amd, 0x8000_0022): return (amdGlobal ? 1 : 0, UInt32(general), 0, 0)
    case (.other, 0): return (0x1b, 0x746e_6543, 0x736c_7561, 0x4872_7561)
    default: return (0, 0, 0, 0)
    }
  }

  enum Register { case select(Int), counter(Int), fullCounter(Int), fixed(Int), fixedControl, status, globalControl, clear, capabilities }

  func decode(_ msr: UInt32) -> Register? {
    func index(_ base: UInt32, _ count: Int, step: UInt32 = 1) -> Int? {
      guard msr >= base, (msr - base) % step == 0, Int((msr - base) / step) < count else { return nil }
      return Int((msr - base) / step)
    }
    if kind == .intel {
      if let i = index(0x186, general) { return .select(i) }
      if let i = index(0xc1, general) { return .counter(i) }
      if fullWidth, let i = index(0x4c1, general) { return .fullCounter(i) }
      if let i = index(0x309, fixed) { return .fixed(i) }
      switch msr {
      case 0x38d: return .fixedControl
      case 0x38e: return .status
      case 0x38f: return .globalControl
      case 0x390: return .clear
      case 0x345: return fullWidth ? .capabilities : nil
      default: return nil
      }
    }
    if kind == .amd {
      if amdExtended {
        if let i = index(0xc001_0200, general, step: 2) { return .select(i) }
        if let i = index(0xc001_0201, general, step: 2) { return .fullCounter(i) }
      }
      if let i = index(0xc001_0000, 4) { return .select(i) }
      if let i = index(0xc001_0004, 4) { return .fullCounter(i) }
      if amdGlobal {
        switch msr {
        case 0xc000_0300: return .status
        case 0xc000_0301: return .globalControl
        case 0xc000_0302: return .clear
        default: return nil
        }
      }
    }
    return nil
  }

  func readMSR(_ msr: UInt32) -> UInt64 {
    if kind == .intel && pebsFormat != 0 {
      switch msr {
      case 0x1a0: return pebsUnavailable ? 1 << 12 : 0
      case 0x3f1: return pebsEnable
      case 0x3f2 where pebsFormat >= 4: return pebsConfiguration
      case 0x600: return debugStore
      case 0x345: return 1 << 13 | pebsFormat << 8 | (pebsBaseline ? 1 << 14 : 0)
      default: break
      }
    }
    if kind == .amd && ibs {
      switch msr {
      case 0xc001_1033: return ibsControl
      case 0xc001_1034: return ibsAddress
      case 0xc001_1035: return ibsData
      case 0xc001_1037: return ibsData3
      case 0xc001_1038: return ibsLinear
      default: break
      }
    }
    switch decode(msr) {
    case .select(let i): return select[i]
    case .counter(let i), .fullCounter(let i): return value[i]
    case .fixed(let i): return fixedValue[i]
    case .fixedControl: return fixedControl
    case .status: return status
    case .globalControl: return globalControl
    case .capabilities: return 1 << 13
    case .clear, nil:
      faults.append(msr)
      return 0
    }
  }

  func writeMSR(_ msr: UInt32, _ word: UInt64) {
    if kind == .intel && pebsFormat != 0 {
      switch msr {
      case 0x3f1:
        pebsEnable = word
        return
      case 0x3f2 where pebsFormat >= 4:
        pebsConfiguration = word
        return
      case 0x600:
        debugStore = word
        return
      default: break
      }
    }
    if kind == .amd && ibs && msr == 0xc001_1033 {
      ibsControl = word
      return
    }
    switch decode(msr) {
    case .select(let i): select[i] = word
    case .counter(let i):
      // Sign-extended from bit 31 (SDM 20.2.8).
      value[i] = UInt64(bitPattern: Int64(Int32(truncatingIfNeeded: word))) & mask
    case .fullCounter(let i):
      if word & ~mask != 0 { faults.append(msr) } else { value[i] = word }
    case .fixed(let i):
      if word & ~mask != 0 { faults.append(msr) } else { fixedValue[i] = word }
    case .fixedControl: fixedControl = word
    case .globalControl: globalControl = word
    case .clear:
      let known: UInt64 =
        (1 << UInt64(general)) - 1 | ((1 << UInt64(fixed)) - 1) << 32
        | (pebsFormat != 0 ? 1 << 62 : 0)
      if word & ~known != 0 { faults.append(msr) }
      status &= ~word
    case .status, .capabilities, nil: faults.append(msr)
    }
  }

  var hasGlobal: Bool { kind == .intel || amdGlobal }

  /// `amount` occurrences of the event with this select code and unit mask
  /// at a privilege ring; `fixedIndex` names the Intel fixed counter that
  /// counts the same thing. True when the interrupt was raised.
  @discardableResult
  func happen(
    _ code: UInt64, _ amount: UInt64, ring: Int, fixedIndex: Int? = nil, pc: UInt64 = 0,
    address: UInt64 = 0, latency: UInt64 = 0
  ) -> Bool {
    operate(code, amount, pc: pc, address: address, latency: latency)
    for i in 0..<general {
      let word = select[i]
      guard word & (1 << 22) != 0, !hasGlobal || globalControl & (1 << UInt64(i)) != 0,
        word & (kind == .intel ? 0xffff : 0xf_0000_ffff) == code, word & (ring == 0 ? 1 << 17 : 1 << 16) != 0
      else { continue }
      let sum = value[i] + amount
      value[i] = sum & mask
      if sum > mask && pebsEnable & (1 << UInt64(i)) != 0 {
        record(i, adaptive: word & (1 << 34) != 0, pc: pc, address: address, latency: latency)
      } else if sum > mask {
        if hasGlobal { status |= 1 << UInt64(i) }
        if word & (1 << 20) != 0 { interrupt = true }
      }
    }
    if let fixedIndex, fixedIndex < fixed {
      let field = (fixedControl >> (4 * UInt64(fixedIndex))) & 0xf
      if globalControl & (1 << (32 + UInt64(fixedIndex))) != 0, field & (ring == 0 ? 1 : 2) != 0 {
        let sum = fixedValue[fixedIndex] + amount
        fixedValue[fixedIndex] = sum & mask
        if sum > mask {
          status |= 1 << (32 + UInt64(fixedIndex))
          if field & 8 != 0 { interrupt = true }
        }
      }
    }
    defer { interrupt = false }
    return interrupt
  }
}

extension X64Model {
  func word(_ offset: UInt64) -> UInt64 {
    UnsafeRawPointer(bitPattern: UInt(debugStore + offset))!.load(as: UInt64.self)
  }
  func put(_ address: UInt64, _ value: UInt64) {
    UnsafeMutableRawPointer(bitPattern: UInt(address))!.storeBytes(of: value, as: UInt64.self)
  }

  /// The PEBS assist: counter `i` overflowed, so the occurrence is
  /// recorded in the debug store buffer and the counter reloaded.
  func record(_ i: Int, adaptive: Bool, pc: UInt64, address: UInt64, latency: UInt64) {
    var words: [UInt64]
    if pebsFormat >= 4 {
      let memory = adaptive && pebsConfiguration & 1 != 0
      words = [UInt64(memory ? 64 : 32) << 48 | (memory ? 1 : 0), pc, 1 << UInt64(i), 0]
      if memory { words += [address, 0, latency, 0] }
    } else {
      words = [UInt64](repeating: 0, count: pebsFormat == 3 ? 25 : 24)
      words[0x90 / 8] = 1 << UInt64(i)
      words[0x98 / 8] = address
      words[0xa8 / 8] = latency
      words[0xb0 / 8] = pc
      // The architectural instruction pointer field: the instruction after.
      words[1] = pc + 3
    }
    let index = word(0x28)
    if index + UInt64(8 * words.count) <= word(0x30) {
      for (offset, value) in words.enumerated() { put(index + UInt64(8 * offset), value) }
      put(debugStore + 0x28, index + UInt64(8 * words.count))
    }
    value[i] = word(0x40 + 8 * UInt64(i)) & mask
    if word(0x28) >= word(0x38) {
      status |= 1 << 62
      interrupt = true
    }
  }

  /// IBS: `amount` clock cycles pass while the operation at `pc` runs.
  func operate(_ code: UInt64, _ amount: UInt64, pc: UInt64, address: UInt64, latency: UInt64) {
    // IbsOpEn (17), IbsOpVal (18), cycles mode (IbsOpCntCtl, 19, clear).
    guard kind == .amd, ibs, code == 0x76, ibsControl & (1 << 17) != 0,
      ibsControl & (1 << 18) == 0, ibsControl & (1 << 19) == 0
    else { return }
    let maximum = (ibsControl & 0xffff) << 4 | ibsControl & (0x7f << 20)
    let current = (ibsControl >> 32) & 0x7ff_ffff
    let next = current + amount
    if next < maximum {
      ibsControl = ibsControl & ~(0x7ff_ffff << 32) | next << 32
      return
    }
    ibsControl = ibsControl & ~(0x7ff_ffff << 32) | 1 << 18
    ibsAddress = pc
    ibsData = pc == 0 ? 1 << 38 : 0
    // A load, with its linear address valid and its miss latency.
    ibsData3 = address != 0 ? 1 | 1 << 17 | (latency & 0xffff) << 32 : 0
    ibsLinear = address
    interrupt = true
  }
}

/// Instructions and cycles as each vendor's manual names them.
struct X64Codes {
  let instructions: UInt64
  let cycles: UInt64
  static let intel = X64Codes(instructions: 0xc0, cycles: 0x3c)
  static let amd = X64Codes(instructions: 0xc0, cycles: 0x76)
}

@Test func x64CpuWithoutAKnownUnitHasNoCounters() {
  #expect(X64Pmu(access: X64Model(.other), overflowInterrupt: true) == nil)
  let old = X64Model(.intel, version: 1)
  #expect(X64Pmu(access: old, overflowInterrupt: true) == nil)
  #expect(old.faults.isEmpty)
}

struct X64Case: CustomTestStringConvertible, Sendable {
  let name: String
  let make: @Sendable () -> X64Model
  let codes: X64Codes
  var testDescription: String { name }
  static let all: [X64Case] = [
    X64Case(name: "Intel, fixed counters, full-width writes", make: { X64Model(.intel) }, codes: .intel),
    X64Case(
      name: "Intel, no fixed counters, sign-extended writes",
      make: { X64Model(.intel, fixed: 0, version: 2, fullWidth: false) }, codes: .intel),
    X64Case(name: "AMD PerfMonV2", make: { X64Model(.amd) }, codes: .amd),
    X64Case(
      name: "AMD extended counters, no status register",
      make: { X64Model(.amd, amdGlobal: false) }, codes: .amd),
    X64Case(
      name: "AMD legacy counters",
      make: { X64Model(.amd, amdExtended: false, amdGlobal: false) }, codes: .amd),
  ]
}

@Test(arguments: X64Case.all)
func x64SessionsCountTheirModesExactlyAcrossWrapsAndSample(_ machine: X64Case) throws {
  let table = try #require(Table(capacity: 64))
  let model = machine.make()
  model.select[0] = 1 << 22 | 0xc0 | 3 << 16  // left running by firmware
  if model.hasGlobal { model.globalControl = 0xf }
  let unit = try #require(X64Pmu(access: model, overflowInterrupt: true))
  #expect(model.select[0] == 0 && model.globalControl == 0)
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let own = cpu.start(.thread, target: 4, try selection(.instructions))
  let system = cpu.start(.system, target: 0, try selection(.instructions, kernel: true))
  let sampling = cpu.start(.thread, target: 4, try selection(.instructions, period: 1 << 20))
  let cycles = cpu.start(.thread, target: 4, try selection(.cycles))
  #expect(cpu.scheduledCount == 4)
  var samples = 0
  var user: UInt64 = 0
  var kernel: UInt64 = 0
  for _ in 0..<40 {
    let step: UInt64 = 1 << 29
    if model.happen(machine.codes.instructions, step, ring: 3, fixedIndex: 0) {
      cpu.overflow { _, _ in samples += 1 }
    }
    if model.happen(machine.codes.instructions, step / 2, ring: 0, fixedIndex: 0) {
      cpu.overflow { _, _ in samples += 1 }
    }
    model.happen(machine.codes.cycles, 9, ring: 3, fixedIndex: 1)
    user += step
    kernel += step / 2
  }
  #expect(cpu.read(own) == user)
  #expect(cpu.read(system) == user + kernel)
  #expect(cpu.read(sampling) == user)
  #expect(cpu.read(cycles) == 360)
  #expect(samples == 40)
  for token in [own, system, sampling, cycles] { _ = cpu.stop(token, elsewhere: {}) }
  // Nothing is left enabled, and no register the CPU lacks was touched.
  #expect(model.select.allSatisfy { $0 & (1 << 22) == 0 })
  #expect(model.fixedControl == 0)
  #expect(model.faults.isEmpty)
  model.happen(machine.codes.instructions, 1 << 40, ring: 3, fixedIndex: 0)
  #expect(model.status == 0)
}

@Test func x64IntelEventTheCpuReportsMissingIsNotCounted() throws {
  let table = try #require(Table(capacity: 64))
  let model = X64Model(.intel, fixed: 0)
  model.missingEvents = 1 << 6  // no branch-mispredict event
  let unit = try #require(X64Pmu(access: model, overflowInterrupt: true))
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let misses = cpu.start(.thread, target: 4, try selection(.branchMisses))
  #expect(cpu.scheduledCount == 0)
  #expect((table.sessions.unscheduled(misses) ?? 0) >= 1)
  // A raw selection may not carry the enable, privilege or interrupt bits.
  let forged = cpu.start(.thread, target: 4, try selection(.raw, raw: 0xc0 | 1 << 17))
  #expect(cpu.scheduledCount == 0)
  let honest = cpu.start(.thread, target: 4, try selection(.raw, raw: 0x01c2))
  model.happen(0x01c2, 31, ring: 3)
  model.happen(0x01c2, 31, ring: 0)
  #expect(cpu.read(honest) == 31)
  #expect(cpu.read(forged) == 0)
  #expect(model.faults.isEmpty)
}

@Test func x64IntelExternallyReservedFixedCounterSurvivesDiscoveryAndOverflowService() throws {
  let model = X64Model(.intel)
  let reserved = UInt64(1) << 34  // Intel fixed counter 2, the preferred watchdog counter.
  model.fixedControl = 0xf | 0xb << 8
  model.globalControl = 0xf | reserved
  model.fixedValue[2] = 0x1234_5678
  model.status = reserved | 1 << 32
  var unit = try #require(
    X64Pmu(access: model, overflowInterrupt: true, externallyReservedSlots: reserved))
  #expect(model.globalControl == reserved)
  #expect(model.fixedControl == 0xb << 8)
  #expect(model.fixedValue[2] == 0x1234_5678)
  #expect(model.status == reserved)
  #expect(model.select.allSatisfy { $0 == 0 })

  // A later overflow of the watchdog counter is not acknowledged or even
  // reported as a profiling overflow; an unreserved fixed overflow beside
  // it is still serviced exactly.
  model.status = reserved | 1 << 32
  #expect(unit.overflowed() == 1 << 32)
  #expect(model.status == reserved)
  #expect(model.faults.isEmpty)
}

@Test func x64ReservationsAreNeverOfferedAndImpossibleReservationsAreRefused() throws {
  let intel = X64Model(.intel, general: 1)
  var unit = try #require(
    X64Pmu(access: intel, overflowInterrupt: true, externallyReservedSlots: 1 << 32))
  let instructions = try selection(.instructions)
  #expect(unit.claim(instructions, busy: 0) == 0)
  #expect(unit.claim(instructions, busy: 1) == nil)
  #expect(intel.fixedControl == 0)

  // AMD's watchdog owns programmable counter zero. Discovery preserves its
  // global enable and pending overflow while claims start at counter one.
  let amd = X64Model(.amd)
  amd.globalControl = 0x3f
  amd.status = 3
  var amdUnit = try #require(
    X64Pmu(access: amd, overflowInterrupt: true, externallyReservedSlots: 1))
  #expect(amd.globalControl == 1)
  #expect(amd.status == 1)
  #expect(amdUnit.claim(instructions, busy: 0) == 1)
  #expect(amdUnit.overflowed() == 0)
  #expect(amd.status == 1)

  let impossible = X64Model(.intel, fixed: 0)
  #expect(
    X64Pmu(access: impossible, overflowInterrupt: true, externallyReservedSlots: 1 << 32) == nil)
}
