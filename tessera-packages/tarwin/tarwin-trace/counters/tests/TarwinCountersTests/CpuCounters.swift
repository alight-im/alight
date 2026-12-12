import Testing

@testable import TarwinCounters

// §28.3 on one CPU and on several: who a counter counts for, and that the
// total is every event and no other.

@Test func aThreadSessionCountsOnlyWhileItsThreadRuns() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 4, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  cpu.switched(thread: 10, process: 1)
  let token = cpu.start(.thread, target: 10, try selection(.cycles))
  #expect(token != 0)
  unit.run(1_000, .user)
  unit.run(700, .kernel)  // a system call: not the thread's own code
  #expect(cpu.read(token) == 1_000)
  cpu.switched(thread: 11, process: 1)
  #expect(cpu.scheduledCount == 0)
  unit.run(5_000, .user)
  cpu.switched(thread: 10, process: 1)
  unit.run(40, .user)
  #expect(cpu.read(token) == 1_040)
  #expect(cpu.stop(token, elsewhere: { Issue.record("counted nowhere else") }) == 1_040)
  #expect(cpu.scheduledCount == 0)
  #expect(cpu.read(token) == nil)
}

@Test func aProcessSessionFollowsItsThreadsAcrossCpus() throws {
  let table = try #require(Table(capacity: 64))
  let units = [ModelUnit(count: 2, bits: 48), ModelUnit(count: 2, bits: 48)]
  var first = CpuCounters(hardware: ModelHardware(unit: units[0]), sessions: table.sessions)
  var second = CpuCounters(hardware: ModelHardware(unit: units[1]), sessions: table.sessions)
  first.switched(thread: 20, process: 2)
  second.switched(thread: 99, process: 9)
  let token = first.start(.process, target: 2, try selection(.instructions))
  units[0].run(100, .user)
  units[1].run(1_000, .user)  // another process
  second.switched(thread: 21, process: 2)  // a second thread of the process
  units[0].run(10, .user)
  units[1].run(7, .user)
  // A switch between threads of the process keeps the counter.
  let starts = units[0].starts
  first.switched(thread: 22, process: 2)
  #expect(units[0].starts == starts)
  units[0].run(1, .user)
  // The other CPU still counts when the session is stopped here.
  var asked = false
  let total = first.stop(token) {
    asked = true
    second.reap()
  }
  #expect(asked)
  #expect(total == 118)
  #expect(second.scheduledCount == 0)
}

@Test func aStopThatCannotReachACpuFinishesLater() throws {
  let table = try #require(Table(capacity: 64))
  let units = [ModelUnit(count: 2, bits: 48), ModelUnit(count: 2, bits: 48)]
  var first = CpuCounters(hardware: ModelHardware(unit: units[0]), sessions: table.sessions)
  var second = CpuCounters(hardware: ModelHardware(unit: units[1]), sessions: table.sessions)
  second.switched(thread: 30, process: 3)
  let token = first.start(.thread, target: 30, try selection(.cycles))
  second.reap()
  units[1].run(64, .user)
  #expect(first.stop(token, elsewhere: {}) == nil)
  units[1].run(1_000, .user)  // still on the counter until the CPU looks
  second.switched(thread: 31, process: 3)
  #expect(first.stop(token, elsewhere: {}) == 1_064)
}

@Test func aSystemSessionCountsEveryCpuInBothModes() throws {
  let table = try #require(Table(capacity: 64))
  let units = [ModelUnit(count: 2, bits: 64), ModelUnit(count: 2, bits: 64)]
  var first = CpuCounters(hardware: ModelHardware(unit: units[0]), sessions: table.sessions)
  var second = CpuCounters(hardware: ModelHardware(unit: units[1]), sessions: table.sessions)
  let token = first.start(.system, target: 0, try selection(.cycles, kernel: true))
  second.reap()  // the tick
  for round in 0..<5 {
    units[0].run(100, .user)
    units[0].run(10, .kernel)
    units[1].run(1_000, .kernel)
    first.switched(thread: UInt64(round + 1), process: 1)
    second.switched(thread: 0, process: 0)
  }
  second.reap()
  #expect(first.read(token) == 5 * 1_110)
  #expect(first.stop(token, elsewhere: { second.reap() }) == 5 * 1_110)
}

@Test func aNarrowCounterIsFoldedAtEveryWrap() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 1, bits: 32)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  cpu.switched(thread: 1, process: 1)
  let token = cpu.start(.thread, target: 1, try selection(.cycles))
  var expected: UInt64 = 0
  var samples = 0
  // Eight times the counter's range, in steps that never skip a wrap.
  for _ in 0..<64 {
    let step: UInt64 = 1 << 29
    if unit.run(step, .user) { cpu.overflow { _, _ in samples += 1 } }
    expected += step
  }
  #expect(cpu.read(token) == expected)
  #expect(samples == 0)
  #expect(table.sessions.samples(token) == 0)
}

@Test func aPeriodTakesOneSampleEachPeriodAndLosesNoEvent() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 2, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  cpu.switched(thread: 1, process: 1)
  let token = cpu.start(.thread, target: 1, try selection(.instructions, period: 10_000))
  var sampled: [UInt64] = []
  for _ in 0..<50 {
    // The interrupt arrives 37 events late, as a real one does.
    if unit.run(5_037, .user) { cpu.overflow { token, _ in sampled.append(token) } }
  }
  let events: UInt64 = 50 * 5_037
  #expect(cpu.read(token) == events)
  // Two runs pass one period; the next period starts when the sample is taken.
  #expect(sampled.count == 50 / 2)
  #expect(sampled.allSatisfy { $0 == token })
  #expect(table.sessions.samples(token) == UInt64(sampled.count))
}

@Test func aSessionWithoutAFreeCounterSaysItsTotalIsPartial() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 1, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  cpu.switched(thread: 1, process: 1)
  let first = cpu.start(.thread, target: 1, try selection(.cycles))
  let second = cpu.start(.thread, target: 1, try selection(.instructions))
  #expect(first != 0 && second != 0)
  unit.run(100, .user)
  #expect(cpu.read(first) == 100)
  #expect(cpu.read(second) == 0)
  #expect(table.sessions.unscheduled(first) == 0)
  #expect((table.sessions.unscheduled(second) ?? 0) >= 1)
  // The counter the first session frees goes to the second at once.
  #expect(cpu.stop(first, elsewhere: {}) == 100)
  unit.run(9, .user)
  #expect(cpu.read(second) == 9)
}

@Test func aUnitThatCannotInterruptCountsOnlyOnFullWidthCountersAndNeverSamples() throws {
  let table = try #require(Table(capacity: 64))
  let narrow = ModelUnit(count: 1, bits: 48, canInterrupt: false)
  var cpu = CpuCounters(hardware: ModelHardware(unit: narrow), sessions: table.sessions)
  cpu.switched(thread: 1, process: 1)
  let refused = cpu.start(.thread, target: 1, try selection(.cycles))
  #expect(cpu.scheduledCount == 0)
  #expect((table.sessions.unscheduled(refused) ?? 0) >= 1)
  _ = cpu.stop(refused, elsewhere: {})

  let wide = ModelUnit(count: 2, bits: 64, canInterrupt: false)
  var other = CpuCounters(hardware: ModelHardware(unit: wide), sessions: table.sessions)
  other.switched(thread: 1, process: 1)
  let counting = other.start(.thread, target: 1, try selection(.cycles))
  let sampling = other.start(.thread, target: 1, try selection(.cycles, period: 8_192))
  wide.run(77, .user)
  #expect(other.read(counting) == 77)
  #expect(other.read(sampling) == 0)
  #expect(other.scheduledCount == 1)
}

@Test func aPeriodRunsOnAcrossContextSwitches() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 2, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  let token = cpu.start(.thread, target: 1, try selection(.instructions, period: 10_000))
  var samples = 0
  // Time slices far shorter than the period: the thread is still sampled
  // once a period of its own events.
  for _ in 0..<1_000 {
    cpu.switched(thread: 1, process: 1)
    if unit.run(100, .user) { cpu.overflow { _, _ in samples += 1 } }
    cpu.switched(thread: 2, process: 1)
    unit.run(100, .user)
  }
  #expect(cpu.read(token) == 100_000)
  #expect(samples == 10)
}

@Test func externallyReservedCountersAreNeverClaimedBySessionsOrMeter() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 1, bits: 48)
  var cpu = CpuCounters(
    hardware: ModelHardware(unit: unit, externallyReservedSlots: 1), sessions: table.sessions)
  #expect(cpu.externallyReservedSlots == 1)
  cpu.switched(thread: 1, process: 1)
  let token = cpu.start(.thread, target: 1, try selection(.cycles))
  #expect(cpu.scheduledCount == 0)
  #expect((table.sessions.unscheduled(token) ?? 0) >= 1)
  let meterArmed = cpu.armInstructionMeter()
  #expect(!meterArmed)
  #expect(unit.counters[0].selection == nil)
  #expect(unit.counters[0].running == false)
}
