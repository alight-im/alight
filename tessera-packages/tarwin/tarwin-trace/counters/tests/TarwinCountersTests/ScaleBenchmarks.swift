import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinCounters

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Best-of-several thread-CPU time per call, so a preempted batch on a
/// shared machine does not decide the result.
private func bestNanosecondsEach(batch: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<8 {
    let start = cpuNanoseconds()
    for _ in 0..<batch { body() }
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(batch)
}

/// Open `count` thread sessions on targets from `base` up; the ones a full
/// group refuses are not counted.
private func fill(_ sessions: CounterSessions, count: Int, base: UInt64) throws -> Int {
  let chosen = try selection(.cycles)
  var opened = 0
  for index in 0..<count where sessions.open(.thread, target: base + UInt64(index), chosen) != 0 {
    opened += 1
  }
  return opened
}

// §28.3 at scale: what the context switch pays for counters does not grow
// with the number of sessions on the machine. A switch between threads
// nobody measures reads two groups of keys whether 16 or 40,000 sessions
// are started; a switch to a measured thread costs the same in both.
@Test func contextSwitchCostIsFlatInTheNumberOfSessions() throws {
  func cost(sessions count: Int) throws -> (unmeasured: Double, measured: Double) {
    let table = try #require(Table(capacity: 65_536))
    let opened = try fill(table.sessions, count: count, base: 1_000_000)
    #expect(opened * 10 >= count * 9)
    let unit = ModelUnit(count: 4, bits: 48)
    var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
    let token = cpu.start(.thread, target: 7, try selection(.cycles))
    #expect(token != 0)
    var flip: UInt64 = 0
    let unmeasured = bestNanosecondsEach(batch: 20_000) {
      flip ^= 1
      cpu.switched(thread: 100 + flip, process: 50)
    }
    let measured = bestNanosecondsEach(batch: 20_000) {
      flip ^= 1
      cpu.switched(thread: flip == 0 ? 7 : 100, process: 50)
    }
    return (unmeasured, measured)
  }
  let few = try cost(sessions: 16)
  let many = try cost(sessions: 40_000)
  print(
    "counters switch: unmeasured \(few.unmeasured) ns at 16 sessions, \(many.unmeasured) ns at 40,000;"
      + " measured \(few.measured) ns and \(many.measured) ns")
  #expect(many.unmeasured < few.unmeasured * 3 + 200)
  #expect(many.measured < few.measured * 3 + 200)
}

// With no session started anywhere the switch does not touch the table's
// keys at all, and costs no more than with sessions that are not its own.
@Test func contextSwitchWithNoSessionIsCheaperThanAnyLookup() throws {
  let table = try #require(Table(capacity: 65_536))
  let unit = ModelUnit(count: 4, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  var flip: UInt64 = 0
  let idle = bestNanosecondsEach(batch: 50_000) {
    flip ^= 1
    cpu.switched(thread: 100 + flip, process: 50)
  }
  _ = try fill(table.sessions, count: 1_000, base: 1_000_000)
  let busy = bestNanosecondsEach(batch: 50_000) {
    flip ^= 1
    cpu.switched(thread: 100 + flip, process: 50)
  }
  print("counters switch: \(idle) ns with no session, \(busy) ns with 1,000 foreign sessions")
  #expect(idle <= busy + 50)
}

// Starting and stopping a session costs the same in an empty table as in
// one holding 40,000 others.
@Test func startAndStopCostIsFlatInTheNumberOfSessions() throws {
  func cost(sessions count: Int) throws -> Double {
    let table = try #require(Table(capacity: 65_536))
    _ = try fill(table.sessions, count: count, base: 1_000_000)
    let unit = ModelUnit(count: 4, bits: 48)
    var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
    cpu.switched(thread: 7, process: 3)
    let chosen = try selection(.instructions)
    return bestNanosecondsEach(batch: 10_000) {
      let token = cpu.start(.thread, target: 7, chosen)
      _ = cpu.stop(token, elsewhere: {})
    }
  }
  let few = try cost(sessions: 16)
  let many = try cost(sessions: 40_000)
  print("counters start+stop: \(few) ns at 16 sessions, \(many) ns at 40,000")
  #expect(many < few * 3 + 300)
}

// §28.3 at scale, statistical profiling: taking a sample from the
// extension costs the same whether 16 or 40,000 sessions are started on
// the machine, and the same after a hundred thousand samples as at the first: the
// interrupt reads the one record the extension wrote, never the table.
@Test func preciseSampleCostIsFlatInSessionsAndInSamplesTaken() throws {
  func cost(sessions count: Int) throws -> (first: Double, later: Double) {
    let table = try #require(Table(capacity: 65_536))
    let opened = try fill(table.sessions, count: count, base: 1_000_000)
    #expect(opened * 10 >= count * 9)
    let model = ArmModel(version: 6, count: 4)
    model.profiling.present = true
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var unit = try #require(ArmPmu(registers: model, kernelAtEL2: false, overflowInterrupt: true))
    let used = unit.useProfiling(page: page)
    #expect(used)
    var cpu = CpuCounters(hardware: unit, sessions: table.sessions)
    cpu.switched(thread: 7, process: 3)
    let token = cpu.start(.thread, target: 7, try selection(.instructions, period: 4096))
    #expect(token != 0)
    var taken: UInt64 = 0
    var pc: UInt64 = 0x40_0000
    func sample() {
      // The operation that ends the interval, then the interrupt.
      model.profiling.count = 1
      pc += 4
      model.profiling.operate(pc: pc, level: 0, address: 0x7000_0000, latency: 3)
      cpu.overflow { _, precise in if precise?.pc == pc { taken += 1 } }
    }
    let first = bestNanosecondsEach(batch: 5_000, sample)
    for _ in 0..<100_000 { sample() }
    let later = bestNanosecondsEach(batch: 5_000, sample)
    #expect(taken == 2 * 8 * 5_000 + 100_000)
    #expect(cpu.hardware.lostSamples == 0)
    return (first, later)
  }
  let few = try cost(sessions: 16)
  let many = try cost(sessions: 40_000)
  print(
    "precise sample: \(few.first) ns at 16 sessions, \(many.first) ns at 40,000;"
      + " after 100,000 more samples \(few.later) ns and \(many.later) ns")
  #expect(many.first < few.first * 3 + 200)
  #expect(few.later < few.first * 3 + 200)
  #expect(many.later < many.first * 3 + 200)
}
