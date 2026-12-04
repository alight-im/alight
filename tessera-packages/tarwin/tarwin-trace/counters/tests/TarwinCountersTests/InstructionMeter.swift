import Testing

@testable import TarwinCounters

// §27.2 rule 2: the run-time retired-instruction meter a probe hook reads
// before and after a hit. The meter is one counter of the CPU's unit,
// claimed for the boot, counting kernel instructions and never given to a
// performance session.

@Test func anUnarmedCpuReadsZeroAndArmsOnce() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 4, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  #expect(cpu.hasInstructionMeter == false)
  do { let reading = cpu.readInstructionMeter(); #expect(reading == 0) }
  unit.run(500, .kernel)
  do { let reading = cpu.readInstructionMeter(); #expect(reading == 0) }
  do { let armed = cpu.armInstructionMeter(); #expect(armed) }
  #expect(cpu.hasInstructionMeter == true)
  do { let armed = cpu.armInstructionMeter(); #expect(!armed) }
}

@Test func theMeterCountsKernelInstructionsAndNotUserOnes() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 4, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  do { let armed = cpu.armInstructionMeter(); #expect(armed) }
  let before = cpu.readInstructionMeter()
  unit.run(1_000, .user)  // no user code runs inside a hook hit
  do { let reading = cpu.readInstructionMeter(); #expect(reading == before) }
  unit.run(700, .kernel)
  let after = cpu.readInstructionMeter()
  #expect(after > before)
  #expect(after - before == 700)
  // The reading is monotonic, as the hit's `after < before` check needs.
  unit.run(0, .kernel)
  do { let reading = cpu.readInstructionMeter(); #expect(reading == after) }
}

@Test func theMeterIsExactAcrossAHardwareWrap() throws {
  let table = try #require(Table(capacity: 64))
  // Eight bits: the counter wraps every 256 events, inside what one hit
  // can measure, so the widening is what makes the difference exact.
  let unit = ModelUnit(count: 4, bits: 8)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  do { let armed = cpu.armInstructionMeter(); #expect(armed) }
  let before = cpu.readInstructionMeter()
  unit.run(200, .kernel)
  let middle = cpu.readInstructionMeter()
  unit.run(200, .kernel)
  let after = cpu.readInstructionMeter()
  #expect(middle - before == 200)
  #expect(after - middle == 200)
  #expect(after - before == 400)
  #expect(after >= middle && middle >= before)
}

@Test func sessionsNeverTakeTheMetersCounter() throws {
  let table = try #require(Table(capacity: 64))
  // Two counters: the meter holds one, so exactly one session can count.
  let unit = ModelUnit(count: 2, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  do { let armed = cpu.armInstructionMeter(); #expect(armed) }
  let first = cpu.start(.system, target: 0, try selection(.instructions, kernel: true))
  #expect(first != 0)
  #expect(cpu.scheduledCount == 1)
  // A second session exists but gets no counter: the meter holds one of
  // the two and the first session the other.
  let second = cpu.start(.system, target: 0, try selection(.cycles, kernel: true))
  #expect(second != 0)
  #expect(cpu.scheduledCount == 1)
  do {
    let total = cpu.stop(second, elsewhere: {})
    #expect(total != nil)
  }
  // Churn the first session away and back; the meter's counter is
  // untouched, and with the second session gone the counter is its again.
  _ = cpu.stop(first, elsewhere: {})
  let again = cpu.start(.system, target: 0, try selection(.instructions, kernel: true))
  #expect(again != 0)
  #expect(cpu.scheduledCount == 1)
  // The meter still counts, and from its own counter only.
  let before = cpu.readInstructionMeter()
  unit.run(90, .kernel)
  do { let reading = cpu.readInstructionMeter(); #expect(reading - before == 90) }
  // The session's counter counts the same events for its own total: both
  // count without disturbing each other.
  do { let total = cpu.read(again); #expect(total == 90) }
}

@Test func aUnitWithoutASpareCounterCannotArmTheMeter() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 1, bits: 48)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  // The one counter is a session's first.
  let token = cpu.start(.system, target: 0, try selection(.instructions, kernel: true))
  #expect(token != 0)
  #expect(cpu.scheduledCount == 1)
  do { let armed = cpu.armInstructionMeter(); #expect(!armed) }
  #expect(cpu.hasInstructionMeter == false)
  do { let reading = cpu.readInstructionMeter(); #expect(reading == 0) }
}

@Test func theMeterSurvivesSessionOverflowChurn() throws {
  let table = try #require(Table(capacity: 64))
  let unit = ModelUnit(count: 3, bits: 8)
  var cpu = CpuCounters(hardware: ModelHardware(unit: unit), sessions: table.sessions)
  do { let armed = cpu.armInstructionMeter(); #expect(armed) }
  cpu.switched(thread: 4, process: 1)
  let token = cpu.start(.thread, target: 4, try selection(.cycles, period: 4_096))
  #expect(token != 0)
  // Overflow the session's counter over and over; the meter's widening is
  // independent of the unit's overflow handling. The meter is read once per
  // iteration, as a hit reads it: the two readings of one hit are close,
  // and each pair measures exactly what ran between them.
  var counted: UInt64 = 0
  for _ in 0..<20 {
    let before = cpu.readInstructionMeter()
    _ = unit.run(100, .user)
    unit.run(50, .kernel)
    var samples: UInt64 = 0
    cpu.overflow { _, _ in samples += 1 }
    let after = cpu.readInstructionMeter()
    #expect(after - before == 50)
    counted += after - before
  }
  #expect(counted == 1_000)
}
