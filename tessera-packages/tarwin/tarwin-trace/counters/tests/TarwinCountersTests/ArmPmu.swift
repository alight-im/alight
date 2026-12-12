import Testing

@testable import TarwinCounters

/// A PMUv3 as the Arm ARM describes it (D13): what the registers do when
/// they are written and what the counters do when events happen.
final class ArmModel: ArmPmuRegisters {
  let version: UInt64
  let count: Int
  var control: UInt64 = 0
  var enabled: UInt64 = 0
  var interrupts: UInt64 = 0
  var overflow: UInt64 = 0
  var selected: UInt64 = 0
  var types = [UInt64](repeating: 0, count: 31)
  var values = [UInt64](repeating: 0, count: 31)
  var cycles: UInt64 = 0
  var cycleFilter: UInt64 = 0
  var userEnable: UInt64 = 0xf
  var events: Set<UInt64>
  let profiling = ArmProfilingModel()

  init(version: UInt64 = 1, count: Int = 4, events: Set<UInt64> = [0x08, 0x11, 0x03, 0x04, 0x10, 0x0c]) {
    self.version = version
    self.count = count
    self.events = events
  }

  var long: Bool { version >= 6 && control & (1 << 7) != 0 }
  var interruptLine: Bool { overflow & interrupts != 0 }

  func identification(_ range: Range<UInt64>, high: Range<UInt64>) -> UInt64 {
    var word: UInt64 = 0
    for event in events {
      if range.contains(event) { word |= 1 << (event - range.lowerBound) }
      if high.contains(event) { word |= 1 << (event - high.lowerBound + 32) }
    }
    return word
  }

  func read(_ register: ArmPmuRegister) -> UInt64 {
    switch register {
    case .debugFeatures: return version << 8 | (profiling.present ? 1 << 32 : 0)
    case .control: return control & 0xc1 | UInt64(count) << 11
    case .enableSet, .enableClear: return enabled
    case .overflowClear: return overflow
    case .interruptSet, .interruptClear: return interrupts
    case .select: return selected
    case .selectedType: return types[Int(selected)]
    case .selectedCount: return values[Int(selected)]
    case .cycleCount: return cycles
    case .cycleFilter: return cycleFilter
    case .commonEvents0: return identification(0..<32, high: 0x4000..<0x4020)
    case .commonEvents1: return identification(32..<64, high: 0x4020..<0x4040)
    case .userEnable: return userEnable
    default: return profiling.read(register)
    }
  }

  func synchronizeProfiling() { profiling.synchronized = true }

  func write(_ register: ArmPmuRegister, _ value: UInt64) {
    let implemented: UInt64 = (1 << UInt64(count)) - 1 | 1 << 31
    switch register {
    case .debugFeatures, .commonEvents0, .commonEvents1: Issue.record("write to a read-only register")
    case .control:
      control = value & 0xc1
      if value & 2 != 0 { for index in values.indices { values[index] = 0 } }
      if value & 4 != 0 { cycles = 0 }
    case .enableSet: enabled |= value & implemented
    case .enableClear: enabled &= ~value
    case .overflowClear: overflow &= ~value
    case .interruptSet: interrupts |= value & implemented
    case .interruptClear: interrupts &= ~value
    case .select: selected = value & 0x1f
    case .selectedType:
      #expect(selected < UInt64(count))
      types[Int(selected)] = value
    case .selectedCount:
      #expect(selected < UInt64(count))
      values[Int(selected)] = long ? value : value & 0xffff_ffff
    case .cycleCount: cycles = value
    case .cycleFilter: cycleFilter = value
    case .userEnable: userEnable = value
    default: profiling.write(register, value)
    }
  }

  static func admits(_ filter: UInt64, level: Int) -> Bool {
    switch level {
    case 0: return filter & (1 << 30) == 0
    case 1: return filter & (1 << 31) == 0
    default: return filter & (1 << 27) != 0
    }
  }

  /// `amount` occurrences of an event at an exception level. True when the
  /// unit's interrupt is asserted afterwards.
  @discardableResult
  func happen(_ event: UInt64, _ amount: UInt64, level: Int) -> Bool {
    guard control & 1 != 0 else { return interruptLine }
    for index in 0..<count
    where enabled & (1 << UInt64(index)) != 0 && types[index] & 0xffff == event
      && ArmModel.admits(types[index], level: level)
    {
      let (sum, wrapped) = values[index].addingReportingOverflow(amount)
      if long {
        values[index] = sum
        if wrapped { overflow |= 1 << UInt64(index) }
      } else {
        if sum > 0xffff_ffff { overflow |= 1 << UInt64(index) }
        values[index] = sum & 0xffff_ffff
      }
    }
    if event == 0x11, enabled & (1 << 31) != 0, ArmModel.admits(cycleFilter, level: level) {
      let (sum, wrapped) = cycles.addingReportingOverflow(amount)
      cycles = sum
      if wrapped { overflow |= 1 << 31 }
    }
    return interruptLine
  }
}

/// The Statistical Profiling Extension as the Arm ARM describes it (D14,
/// D15): an interval counter of operations, and records written as packets
/// through the buffer pointer until the buffer is full.
final class ArmProfilingModel {
  var present = false
  var owned = true
  /// Whether every record is padded to the largest size.
  var padded = true
  /// Whether the buffer reports full only when a record did not fit
  /// (otherwise as soon as a largest record would not).
  var greedy = false
  var timestamps = false
  let maximum: UInt64 = 64
  var control: UInt64 = 0
  var count: UInt64 = 0
  var interval: UInt64 = 0
  var filter: UInt64 = 0
  var limit: UInt64 = 0
  var pointer: UInt64 = 0
  var status: UInt64 = 0
  var synchronized = true
  var written = 0

  var interruptLine: Bool { status & (1 << 17) != 0 }

  func read(_ register: ArmPmuRegister) -> UInt64 {
    switch register {
    case .profilingControl: return control
    case .profilingCount: return count
    case .profilingInterval: return interval
    case .profilingFilter: return filter
    // MaxSize 64 bytes, minimum interval 1024.
    case .profilingFeatures: return 6 << 12 | 4 << 8
    case .bufferLimit: return limit
    case .bufferPointer:
      if !synchronized { Issue.record("the buffer pointer read while records may still be written") }
      return pointer
    case .bufferStatus: return status
    case .bufferFeatures: return owned ? 0 : 1 << 4
    default:
      Issue.record("not a profiling register")
      return 0
    }
  }

  func write(_ register: ArmPmuRegister, _ value: UInt64) {
    if !present { Issue.record("a profiling register written on a CPU without the extension") }
    switch register {
    case .profilingControl: control = value
    case .profilingCount: count = value
    case .profilingInterval:
      if value & 0xff != 0 { Issue.record("reserved interval bits written") }
      interval = value
    case .profilingFilter: filter = value
    case .bufferLimit: limit = value
    case .bufferPointer: pointer = value
    case .bufferStatus: status = value
    default: Issue.record("write to a read-only profiling register")
    }
  }

  /// One operation at an exception level. True when the buffer's
  /// interrupt is asserted afterwards.
  @discardableResult
  func operate(pc: UInt64, level: Int, address: UInt64 = 0, latency: UInt16 = 0) -> Bool {
    guard present, limit & 1 != 0, control & (level == 0 ? 1 : 2) != 0, !interruptLine else {
      return interruptLine
    }
    synchronized = false
    if count > 1 {
      count -= 1
      return false
    }
    count = interval
    var record: [UInt8] = [0xb0]
    let low = pc & ((1 << 56) - 1) | UInt64(level) << 61
    record += (0..<8).map { UInt8(truncatingIfNeeded: low >> (8 * $0)) }
    if address != 0 {
      record.append(0xb2)
      record += (0..<8).map { UInt8(truncatingIfNeeded: address >> (8 * $0)) }
    }
    if latency != 0 { record += [0x98, UInt8(latency & 0xff), UInt8(latency >> 8)] }
    // An operation type and an events packet, which say nothing a sample
    // record carries.
    record += [0x49, 0x00, 0x52, 0x02, 0x00]
    if timestamps { record += [0x71, 1, 2, 3, 4, 5, 6, 7, 8] } else { record.append(0x01) }
    if padded { record += [UInt8](repeating: 0, count: Int(maximum) - record.count) }
    let end = limit & ~0xfff
    let room = Int(end - pointer)
    let fits = min(room, record.count)
    let target = UnsafeMutableRawPointer(bitPattern: UInt(pointer))!
    for index in 0..<fits { target.storeBytes(of: record[index], toByteOffset: index, as: UInt8.self) }
    pointer += UInt64(fits)
    if fits == record.count { written += 1 }
    if fits < record.count || (!greedy && end - pointer < maximum) || end == pointer {
      status |= 1 << 17
    }
    return interruptLine
  }
}

@Test func armWithoutAUnitHasNoCounters() {
  #expect(ArmPmu(registers: ArmModel(version: 0), kernelAtEL2: false, overflowInterrupt: true) == nil)
  #expect(ArmPmu(registers: ArmModel(version: 0xf), kernelAtEL2: false, overflowInterrupt: true) == nil)
}

@Test func armBringUpLeavesNothingCountingAndNothingReadableFromUserMode() throws {
  let model = ArmModel()
  model.enabled = 0x8000_000f
  model.interrupts = 0x8000_000f
  model.overflow = 3
  model.cycles = 99
  _ = try #require(ArmPmu(registers: model, kernelAtEL2: false, overflowInterrupt: true))
  #expect(model.enabled == 0 && model.interrupts == 0 && model.overflow == 0)
  #expect(model.userEnable == 0)
  #expect(model.cycles == 0)
}

@Test func armThreadSessionCountsUserModeAndSystemSessionCountsTheKernelToo() throws {
  let table = try #require(Table(capacity: 64))
  let model = ArmModel()
  let unit = try #require(ArmPmu(registers: model, kernelAtEL2: false, overflowInterrupt: true))
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let own = cpu.start(.thread, target: 4, try selection(.cycles))
  let system = cpu.start(.system, target: 0, try selection(.cycles, kernel: true))
  let instructions = cpu.start(.thread, target: 4, try selection(.instructions))
  model.happen(0x11, 1_000, level: 0)
  model.happen(0x11, 300, level: 1)
  model.happen(0x11, 50, level: 2)  // a hypervisor above us is not us
  model.happen(0x08, 77, level: 0)
  model.happen(0x08, 10, level: 1)
  #expect(cpu.read(own) == 1_000)
  #expect(cpu.read(system) == 1_300)
  #expect(cpu.read(instructions) == 77)
  // Stopped sessions leave their counters disabled.
  #expect(cpu.stop(own, elsewhere: {}) == 1_000)
  #expect(cpu.stop(system, elsewhere: {}) == 1_300)
  #expect(cpu.stop(instructions, elsewhere: {}) == 77)
  #expect(model.enabled == 0 && model.interrupts == 0)
}

@Test func armKernelAtEL2CountsTheKernelThereAndNeverAGuest() throws {
  let table = try #require(Table(capacity: 64))
  let model = ArmModel()
  let unit = try #require(ArmPmu(registers: model, kernelAtEL2: true, overflowInterrupt: true))
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let own = cpu.start(.thread, target: 4, try selection(.cycles))
  let system = cpu.start(.system, target: 0, try selection(.cycles, kernel: true))
  model.happen(0x11, 1_000, level: 0)
  model.happen(0x11, 300, level: 2)  // the kernel
  model.happen(0x11, 50, level: 1)  // a guest kernel
  #expect(cpu.read(own) == 1_000)
  #expect(cpu.read(system) == 1_300)
}

@Test func armEventTheCpuDoesNotHaveIsNotCounted() throws {
  let table = try #require(Table(capacity: 64))
  let model = ArmModel(events: [0x08, 0x11])
  let unit = try #require(ArmPmu(registers: model, kernelAtEL2: false, overflowInterrupt: true))
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let misses = cpu.start(.thread, target: 4, try selection(.cacheMisses))
  let raw = cpu.start(.thread, target: 4, try selection(.raw, raw: 0x10))
  #expect(cpu.scheduledCount == 0)
  #expect((table.sessions.unscheduled(misses) ?? 0) >= 1)
  #expect((table.sessions.unscheduled(raw) ?? 0) >= 1)
  // An implementation-defined event number has no identification bit to
  // refuse it by, and counts.
  let vendor = cpu.start(.thread, target: 4, try selection(.raw, raw: 0xc1))
  model.happen(0xc1, 12, level: 0)
  #expect(cpu.read(vendor) == 12)
}

@Test(arguments: [UInt64(1), 6])
func armEventCountersKeepExactTotalsAcrossWrapsAndSample(version: UInt64) throws {
  let table = try #require(Table(capacity: 64))
  let model = ArmModel(version: version, count: 2)
  let unit = try #require(ArmPmu(registers: model, kernelAtEL2: false, overflowInterrupt: true))
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let counting = cpu.start(.thread, target: 4, try selection(.instructions))
  let sampling = cpu.start(.thread, target: 4, try selection(.instructions, period: 1 << 20))
  // A second and third cycles session: the cycle counter, then an event
  // counter if one were left (none is).
  let cycles = cpu.start(.thread, target: 4, try selection(.cycles))
  let more = cpu.start(.thread, target: 4, try selection(.cycles))
  var samples = 0
  var total: UInt64 = 0
  for _ in 0..<40 {
    let step: UInt64 = 1 << 29
    if model.happen(0x08, step, level: 0) { cpu.overflow { _, _ in samples += 1 } }
    #expect(!model.interruptLine)
    model.happen(0x11, 5, level: 0)
    total += step
  }
  #expect(cpu.read(counting) == total)
  #expect(cpu.read(sampling) == total)
  #expect(samples == 40)
  #expect(cpu.read(cycles) == 200)
  #expect(cpu.read(more) == 0)
  #expect((table.sessions.unscheduled(more) ?? 0) >= 1)
}

@Test func armSecondCyclesSessionUsesAnEventCounter() throws {
  let table = try #require(Table(capacity: 64))
  let model = ArmModel()
  let unit = try #require(ArmPmu(registers: model, kernelAtEL2: false, overflowInterrupt: true))
  var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
  cpu.switched(thread: 4, process: 2)
  let first = cpu.start(.thread, target: 4, try selection(.cycles))
  let second = cpu.start(.process, target: 2, try selection(.cycles))
  model.happen(0x11, 640, level: 0)
  cpu.switched(thread: 5, process: 2)
  model.happen(0x11, 60, level: 0)
  #expect(cpu.read(first) == 640)
  #expect(cpu.read(second) == 700)
}

@Test func armExternallyReservedCounterSurvivesDiscoveryAndIsNeverServiced() throws {
  let model = ArmModel(count: 4)
  let reserved = UInt64(1) << 3
  model.enabled = reserved | 1
  model.interrupts = reserved | 1
  model.overflow = reserved | 1
  model.types[3] = 0x11 | 1 << 27
  model.values[0] = 0xdead_beef
  model.values[3] = 0x1234_5678
  var unit = try #require(
    ArmPmu(
      registers: model, kernelAtEL2: true, overflowInterrupt: true,
      externallyReservedSlots: reserved))
  #expect(model.enabled == reserved)
  #expect(model.interrupts == reserved)
  #expect(model.overflow == reserved)
  #expect(model.types[3] == 0x11 | 1 << 27)
  #expect(model.values[3] == 0x1234_5678)
  #expect(model.values[0] == 0)

  let instructions = try selection(.instructions)
  #expect(unit.claim(instructions, busy: 0b111) == nil)
  model.overflow = reserved | 1
  #expect(unit.overflowed() == 1)
  #expect(model.overflow == reserved)

  let impossible = ArmModel(count: 4)
  #expect(
    ArmPmu(
      registers: impossible, kernelAtEL2: true, overflowInterrupt: true,
      externallyReservedSlots: 1 << 4) == nil)
}
