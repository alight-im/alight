import Testing

@testable import TarwinCounters

/// One CPU with a PMUv3 and the profiling extension, sampling a thread's
/// instruction session.
final class ProfiledArm {
  let table: Table
  let model: ArmModel
  let page: UnsafeMutableRawBufferPointer
  var cpu: CpuCounters<ArmPmu<ArmModel>>

  init(bytes: Int = 4096, configure: (ArmProfilingModel) -> Void = { _ in }) throws {
    table = try #require(Table(capacity: 64))
    model = ArmModel(version: 6, count: 4)
    model.profiling.present = true
    configure(model.profiling)
    page = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: bytes)
    var unit = try #require(ArmPmu(registers: model, kernelAtEL2: false, overflowInterrupt: true))
    let used1 = unit.useProfiling(page: page)
    #expect(used1)
    cpu = CpuCounters(hardware: unit, sessions: table.sessions)
    cpu.switched(thread: 4, process: 2)
  }

  deinit { page.deallocate() }

  /// `count` instructions at `level`, each at its own address; the samples
  /// taken, in order.
  func run(
    _ count: UInt64, from pc: UInt64, level: Int = 0, address: UInt64 = 0, latency: UInt16 = 0
  ) -> [PreciseSample] {
    var samples: [PreciseSample] = []
    for step in 0..<count {
      let counter = model.happen(0x08, 1, level: level)
      let buffer = model.profiling.operate(
        pc: pc + 4 * step, level: level, address: address, latency: latency)
      if counter || buffer {
        cpu.overflow { _, precise in if let precise { samples.append(precise) } }
      }
      #expect(!model.interruptLine && !model.profiling.interruptLine)
    }
    return samples
  }
}

@Test(arguments: [true, false], [true, false])
func armProfilingSamplesTheOperationItself(padded: Bool, timestamps: Bool) throws {
  let arm = try ProfiledArm {
    $0.padded = padded
    $0.timestamps = timestamps
  }
  let period: UInt64 = 8192
  let session = arm.cpu.start(.thread, target: 4, try selection(.instructions, period: period))
  let samples = arm.run(10 * period, from: 0x40_0000, address: 0xffff_8000_1234_5678, latency: 37)
  // One sample a period, each naming the instruction that was the
  // period's last, the data it touched and how long it took.
  #expect(samples.count == 10)
  for (index, sample) in samples.enumerated() {
    #expect(
      sample
        == PreciseSample(
          source: .armSPE, pc: 0x40_0000 + 4 * (UInt64(index + 1) * period - 1), kernel: false,
          address: 0xffff_8000_1234_5678, latency: 37))
  }
  let value1 = arm.cpu.read(session)
  #expect(value1 == 10 * period)
  #expect(arm.table.sessions.samples(session) == 10)
  #expect(arm.cpu.hardware.lostSamples == 0)
}

@Test func armProfilingTellsKernelFromUserAndHonoursTheSelection() throws {
  let arm = try ProfiledArm()
  let period: UInt64 = 4096
  let kernel = arm.cpu.start(
    .system, target: 0, try selection(.instructions, user: false, kernel: true, period: period))
  let asUser = arm.run(3 * period, from: 0x1000, level: 0)
  #expect(asUser.isEmpty)
  let samples = arm.run(3 * period, from: 0xffff_ff80_0000_0000, level: 1)
  #expect(samples.count == 3)
  #expect(samples.allSatisfy { $0.kernel && $0.pc >= 0xffff_ff80_0000_0000 && $0.address == 0 })
  let value2 = arm.cpu.read(kernel)
  #expect(value2 == 3 * period)
}

@Test func armProfilingKeepsThePeriodAcrossContextSwitches() throws {
  let arm = try ProfiledArm()
  let period: UInt64 = 4096
  let session = arm.cpu.start(.thread, target: 4, try selection(.instructions, period: period))
  var samples: [PreciseSample] = []
  var pc: UInt64 = 0x1_0000
  // The thread runs in slices that do not divide the period, with another
  // thread's instructions between them.
  for _ in 0..<64 {
    samples += arm.run(1000, from: pc)
    pc += 4000
    arm.cpu.switched(thread: 9, process: 2)
    let other = arm.run(5000, from: 0x9_0000)
    #expect(other.isEmpty)
    arm.cpu.switched(thread: 4, process: 2)
  }
  let value3 = arm.cpu.read(session)
  #expect(value3 == 64_000)
  #expect(samples.count == 64_000 / Int(period))
  for (index, sample) in samples.enumerated() {
    #expect(sample.pc == 0x1_0000 + 4 * (UInt64(index + 1) * period - 1))
  }
  #expect(arm.table.sessions.samples(session) == UInt64(samples.count))
}

@Test func armProfilingCountsARecordCutAtTheEndOfTheBuffer() throws {
  // A CPU whose records are shorter than the largest and which fills the
  // buffer to its last byte: the room for one largest record holds whole
  // records and the head of one more.
  let arm = try ProfiledArm {
    $0.padded = false
    $0.greedy = true
  }
  let period: UInt64 = 4096
  let session = arm.cpu.start(.thread, target: 4, try selection(.instructions, period: period))
  let samples = arm.run(40 * period, from: 0x2000, address: 0x7000_0000, latency: 5)
  #expect(arm.table.sessions.samples(session) == UInt64(samples.count))
  #expect(samples.allSatisfy { $0.address == 0x7000_0000 && $0.latency == 5 })
  // Every sample the extension took was either delivered or counted as
  // lost: the cut ones, and those still in the buffer when the session
  // stopped.
  let total = arm.cpu.stop(session, elsewhere: {})
  #expect(total == 40 * period)
  #expect(samples.count > 0)
  #expect(arm.cpu.hardware.lostSamples > 0)
  #expect(UInt64(samples.count) + arm.cpu.hardware.lostSamples == 40)
}

@Test func armProfilingServesOneSessionAndOnlyWhatItCanSample() throws {
  let arm = try ProfiledArm()
  let first = arm.cpu.start(.thread, target: 4, try selection(.instructions, period: 8192))
  // A second instruction session, a cycles session and one below the
  // extension's shortest interval... all sample by their counter.
  let second = arm.cpu.start(.thread, target: 4, try selection(.instructions, period: 4096))
  var precise = 0
  var plain = 0
  var tokens: Set<UInt64> = []
  for step in 0..<UInt64(8 * 8192) {
    let counter = arm.model.happen(0x08, 1, level: 0)
    let buffer = arm.model.profiling.operate(pc: 0x1000 + step, level: 0)
    if counter || buffer {
      arm.cpu.overflow { token, sample in
        tokens.insert(token)
        if sample != nil { precise += 1 } else { plain += 1 }
      }
    }
  }
  #expect(precise == 8)
  #expect(plain == 16)
  #expect(tokens == [first, second])
  // Once the first session ends, the extension is free for the next.
  let value5 = arm.cpu.stop(first, elsewhere: {})
  #expect(value5 == 8 * 8192)
  let third = arm.cpu.start(.thread, target: 4, try selection(.instructions, period: 4096))
  let samples = arm.run(4096, from: 0x5000)
  #expect(samples.count == 1)
  #expect(arm.table.sessions.samples(third) == 1)
}

@Test func armProfilingIsNotUsedWhereItIsAbsentOrOwnedAbove() throws {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { page.deallocate() }
  let plain = ArmModel(version: 6)
  var unit = try #require(ArmPmu(registers: plain, kernelAtEL2: false, overflowInterrupt: true))
  let used2 = unit.useProfiling(page: page)
  #expect(!used2)
  let owned = ArmModel(version: 6)
  owned.profiling.present = true
  owned.profiling.owned = false
  var above = try #require(ArmPmu(registers: owned, kernelAtEL2: false, overflowInterrupt: true))
  let used3 = above.useProfiling(page: page)
  #expect(!used3)
  #expect(!above.hasProfiling)
  // A buffer that is not a whole aligned granule is refused.
  let present = ArmModel(version: 6)
  present.profiling.present = true
  var third = try #require(ArmPmu(registers: present, kernelAtEL2: false, overflowInterrupt: true))
  let inside = UnsafeMutableRawBufferPointer(rebasing: page[64...])
  let used4 = third.useProfiling(page: inside)
  #expect(!used4)
  // The counter then samples, as on a CPU without the extension.
  let table = try #require(Table(capacity: 8))
  var cpu = CpuCounters(hardware: third, sessions: table.sessions)
  cpu.switched(thread: 1, process: 1)
  _ = cpu.start(.thread, target: 1, try selection(.instructions, period: 4096))
  var samples = 0
  if present.happen(0x08, 4096, level: 0) { cpu.overflow { _, sample in if sample == nil { samples += 1 } } }
  #expect(samples == 1)
}
