import Testing

@testable import TarwinCounters

/// One x64 CPU whose unit was given its statistical profiling extension,
/// running thread 4.
final class ProfiledX64 {
  let table: Table
  let model: X64Model
  let area: UnsafeMutableRawBufferPointer
  var cpu: CpuCounters<X64Pmu<X64Model>>

  init(_ model: X64Model) throws {
    table = try #require(Table(capacity: 64))
    self.model = model
    area = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    var unit = try #require(X64Pmu(access: model, overflowInterrupt: true))
    let used = unit.useProfiling(area: area)
    #expect(used)
    cpu = CpuCounters(hardware: unit, sessions: table.sessions)
    cpu.switched(thread: 4, process: 2)
  }

  deinit { area.deallocate() }

  /// `count` occurrences of an event, one an instruction, each instruction
  /// at its own address; the samples taken, in order.
  func run(
    _ code: UInt64, _ count: UInt64, from pc: UInt64, ring: Int = 3, fixedIndex: Int? = nil,
    address: UInt64 = 0, latency: UInt64 = 0
  ) -> [PreciseSample] {
    var samples: [PreciseSample] = []
    for step in 0..<count {
      if model.happen(
        code, 1, ring: ring, fixedIndex: fixedIndex, pc: pc + step, address: address,
        latency: latency)
      {
        cpu.overflow { _, precise in if let precise { samples.append(precise) } }
      }
    }
    return samples
  }
}

func pebsModel(format: UInt64, baseline: Bool = false, fullWidth: Bool = true) -> X64Model {
  let model = X64Model(.intel, general: 8, fullWidth: fullWidth)
  model.pebsFormat = format
  model.pebsBaseline = baseline
  return model
}

@Test(arguments: [UInt64(2), 3, 4, 5])
func pebsSamplesTheInstructionThatCausedTheEvent(format: UInt64) throws {
  let x64 = try ProfiledX64(pebsModel(format: format, baseline: format >= 4))
  let period: UInt64 = 4096
  let session = x64.cpu.start(.thread, target: 4, try selection(.branchMisses, period: period))
  let samples = x64.run(0xc5, 10 * period, from: 0x40_0000, address: 0x7fff_0000, latency: 9)
  #expect(samples.count == 10)
  for (index, sample) in samples.enumerated() {
    #expect(sample.source == .intelPEBS && !sample.kernel)
    #expect(sample.pc == 0x40_0000 + UInt64(index + 1) * period - 1)
    // Not a memory event: what the record says about memory means nothing.
    #expect(sample.address == 0 && sample.latency == 0)
  }
  let total = x64.cpu.read(session)
  #expect(total == 10 * period)
  #expect(x64.table.sessions.samples(session) == UInt64(samples.count))
  #expect(x64.model.faults.isEmpty)
  #expect(x64.cpu.hardware.lostSamples == 0)
}

@Test(arguments: [UInt64(3), 5])
func pebsRecordsMemoryForAModelSpecificEvent(format: UInt64) throws {
  let x64 = try ProfiledX64(pebsModel(format: format, baseline: true))
  // A load-latency style event, by its model-specific code.
  let session = x64.cpu.start(
    .thread, target: 4, try selection(.raw, raw: 0x01cd, period: 4096))
  let samples = x64.run(0x01cd, 3 * 4096 + 3, from: 0x1000, address: 0x7fff_1238, latency: 211)
  if format >= 4 {
    #expect(samples.count == 3)
    #expect(samples.allSatisfy { $0.address == 0x7fff_1238 && $0.latency == 211 })
  } else {
    // Without the baseline only the retired branches are known precise:
    // the counter's interrupt samples.
    #expect(samples.isEmpty)
    #expect(x64.table.sessions.samples(session) == 3)
  }
  #expect(x64.model.faults.isEmpty)
}

@Test func pebsKeepsThePeriodAcrossContextSwitchesAndTellsTheKernel() throws {
  let x64 = try ProfiledX64(pebsModel(format: 5, baseline: true, fullWidth: true))
  let period: UInt64 = 4096
  let session = x64.cpu.start(
    .system, target: 0, try selection(.branches, user: true, kernel: true, period: period))
  var samples: [PreciseSample] = []
  for round in 0..<UInt64(40) {
    samples += x64.run(0xc4, 700, from: 0x1000 + 700 * round)
    x64.cpu.switched(thread: 9, process: 3)
    samples += x64.run(0xc4, 300, from: 0xffff_8000_0000_0000 + 300 * round, ring: 0)
    x64.cpu.switched(thread: 4, process: 2)
  }
  let total = x64.cpu.read(session)
  #expect(total == 40_000)
  #expect(samples.count == 40_000 / Int(period))
  #expect(samples.contains { $0.kernel } && samples.contains { !$0.kernel })
  #expect(samples.allSatisfy { $0.kernel == ($0.pc >= 0xffff_8000_0000_0000) })
}

@Test func pebsCountsRecordsLeftWhenTheThreadIsSwitchedOut() throws {
  let x64 = try ProfiledX64(pebsModel(format: 5, baseline: true))
  let session = x64.cpu.start(.thread, target: 4, try selection(.instructions, period: 4096))
  // The interrupt is held off (as while interrupts are masked), so
  // records pile up; the switch finds them.
  for step in 0..<UInt64(3 * 4096 + 10) {
    x64.model.happen(0xc0, 1, ring: 3, fixedIndex: 0, pc: 0x1000 + step)
  }
  x64.cpu.switched(thread: 9, process: 2)
  #expect(x64.cpu.hardware.lostSamples == 3)
  #expect(x64.table.sessions.samples(session) == 0)
  #expect(x64.table.sessions.total(session) == 3 * 4096 + 10)
  // And sampling goes on afterwards.
  x64.cpu.switched(thread: 4, process: 2)
  let samples = x64.run(0xc0, 4096, from: 0x9000, fixedIndex: 0)
  #expect(samples.count == 1)
  #expect(x64.model.faults.isEmpty)
}

@Test func pebsIsNotUsedWhereTheCpuCannotNameTheInstruction() throws {
  let area = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { area.deallocate() }
  for model in [X64Model(.intel), pebsModel(format: 1), { let m = pebsModel(format: 3); m.pebsUnavailable = true; return m }()] {
    var unit = try #require(X64Pmu(access: model, overflowInterrupt: true))
    let used = unit.useProfiling(area: area)
    #expect(!used)
    #expect(!unit.hasProfiling)
    #expect(model.debugStore == 0)
    let table = try #require(Table(capacity: 8))
    var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
    cpu.switched(thread: 1, process: 1)
    _ = cpu.start(.thread, target: 1, try selection(.branches, period: 4096))
    var plain = 0
    for _ in 0..<4096 where model.happen(0xc4, 1, ring: 3) {
      cpu.overflow { _, sample in if sample == nil { plain += 1 } }
    }
    #expect(plain == 1)
    #expect(model.faults.isEmpty)
  }
}

func ibsModel(features: UInt32 = 0b1101_1101) -> X64Model {
  let model = X64Model(.amd)
  model.ibs = true
  model.ibsFeatures = features
  return model
}

@Test func ibsSamplesTheOperationInFlightEveryPeriodOfCycles() throws {
  let x64 = try ProfiledX64(ibsModel())
  let period: UInt64 = 8192
  let session = x64.cpu.start(.thread, target: 4, try selection(.cycles, period: period))
  let samples = x64.run(0x76, 10 * period, from: 0x40_0000, address: 0x7ffe_0040, latency: 55)
  #expect(samples.count == 10)
  for (index, sample) in samples.enumerated() {
    #expect(
      sample
        == PreciseSample(
          source: .amdIBS, pc: 0x40_0000 + UInt64(index + 1) * period - 1, kernel: false,
          address: 0x7ffe_0040, latency: 55))
  }
  let total = x64.cpu.read(session)
  #expect(total == 10 * period)
  #expect(x64.table.sessions.samples(session) == 10)
  #expect(x64.model.faults.isEmpty)
}

@Test func ibsDropsWhatTheSessionDoesNotSampleAndKeepsThePeriodAcrossSwitches() throws {
  let x64 = try ProfiledX64(ibsModel())
  let period: UInt64 = 4096
  let session = x64.cpu.start(.thread, target: 4, try selection(.cycles, period: period))
  var samples: [PreciseSample] = []
  for round in 0..<UInt64(64) {
    samples += x64.run(0x76, 1000, from: 0x1000 + 1000 * round)
    x64.cpu.switched(thread: 9, process: 2)
    let other = x64.run(0x76, 5000, from: 0x9_0000)
    #expect(other.isEmpty)
    x64.cpu.switched(thread: 4, process: 2)
  }
  let total = x64.cpu.read(session)
  #expect(total == 64_000)
  #expect(samples.count == 64_000 / Int(period))
  for (index, sample) in samples.enumerated() {
    #expect(sample.pc == 0x1000 + UInt64(index + 1) * period - 1)
  }
  // The thread's time in the kernel moves the interval on, and an
  // operation tagged there is not the user-mode session's.
  let before = x64.cpu.hardware.lostSamples
  let inKernel = x64.run(0x76, 3 * period, from: 0xffff_8000_0000_1000, ring: 0)
  #expect(inKernel.isEmpty)
  #expect(x64.cpu.hardware.lostSamples - before == 3)
  // An address the CPU calls invalid is not reported either.
  x64.cpu.hardware.profiling.lost = 0
  for _ in 0..<period where x64.model.happen(0x76, 1, ring: 3, pc: 0) {
    x64.cpu.overflow { _, _ in Issue.record("a sample without an address") }
  }
  #expect(x64.cpu.hardware.lostSamples == 1)
  #expect(x64.table.sessions.samples(session) == UInt64(samples.count))
}

@Test func ibsServesCyclesOnlyAndOneSession() throws {
  let x64 = try ProfiledX64(ibsModel())
  let instructions = x64.cpu.start(
    .thread, target: 4, try selection(.instructions, period: 4096))
  let first = x64.cpu.start(.thread, target: 4, try selection(.cycles, period: 4096))
  let second = x64.cpu.start(.thread, target: 4, try selection(.cycles, period: 4096))
  var precise: [UInt64] = []
  var plain: [UInt64] = []
  for step in 0..<UInt64(4096) {
    let a = x64.model.happen(0xc0, 1, ring: 3, pc: 0x1000 + step)
    let b = x64.model.happen(0x76, 1, ring: 3, pc: 0x1000 + step)
    if a || b {
      x64.cpu.overflow { token, sample in
        if sample != nil { precise.append(token) } else { plain.append(token) }
      }
    }
  }
  #expect(precise == [first])
  #expect(Set(plain) == [instructions, second] && plain.count == 2)
  #expect(x64.model.faults.isEmpty)
}

@Test func ibsIsNotUsedWithoutAWritableCountOrOnACpuWithoutIt() throws {
  for model in [X64Model(.amd), ibsModel(features: 0b0101)] {
    var unit = try #require(X64Pmu(access: model, overflowInterrupt: true))
    let used = unit.useProfiling(area: nil)
    #expect(!used)
    #expect(!unit.hasProfiling)
    #expect(model.faults.isEmpty)
  }
  // A period longer than the interval the CPU has is the counter's.
  let short = ibsModel(features: 0b1001_1101)
  let x64 = try ProfiledX64(short)
  let session = x64.cpu.start(.thread, target: 4, try selection(.cycles, period: 1 << 21))
  var plain = 0
  if x64.model.happen(0x76, 1 << 21, ring: 3) {
    x64.cpu.overflow { _, sample in if sample == nil { plain += 1 } }
  }
  #expect(plain == 1)
  #expect(x64.table.sessions.samples(session) == 1)
}
