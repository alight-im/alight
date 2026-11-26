import Synchronization
import TarwinArchHostedMachine
import TarwinCounters
import TarwinCountersHosted
import Testing

// §28.3 with the counters over the hosted machine's performance
// monitoring unit: the unit's registers wrap, interrupt and sample by
// themselves, and a session's total and samples are what executed.

@Test func aThreadSessionCountsItsThreadsUserExecutionOnly() throws {
  let rig = try Rig(counters: [try counter(48), try counter(48)])
  let chosen = try selection(.instructions)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 10, process: 1)
    let token = rig.counters.start(.thread, target: 10, chosen)
    #expect(token != 0)
    rig.machine.execute(HostedExecution(instructions: 1_000, cycles: 9_000), origin: .user)
    rig.machine.execute(HostedExecution(instructions: 700), origin: .kernel)
    #expect(rig.counters.read(token) == 1_000)
    rig.counters.switched(thread: 11, process: 1)
    #expect(rig.counters.scheduledCount == 0)
    #expect(rig.machine.performanceCountersInUse == 0)
    rig.machine.execute(HostedExecution(instructions: 5_000), origin: .user)
    rig.counters.switched(thread: 10, process: 1)
    rig.machine.execute(HostedExecution(instructions: 40), origin: .user)
    #expect(rig.counters.stop(token) == 1_040)
    #expect(rig.counters.read(token) == nil)
    #expect(rig.machine.performanceCountersInUse == 0)
  }
  #expect(rig.samples.values.isEmpty)
}

@Test func theHostedInstructionMeterCountsKernelExecutionAndKeepsItsCounterFromSessions() throws {
  let rig = try Rig(counters: [try counter(48), try counter(48)])
  let instructions = try selection(.instructions)
  let cycles = try selection(.cycles)
  rig.machine.run(cpu: 0) {
    #expect(rig.counters.hasInstructionMeter == false)
    #expect(rig.counters.readInstructionMeter() == 0)
    rig.machine.execute(HostedExecution(instructions: 900), origin: .kernel)
    #expect(rig.counters.readInstructionMeter() == 0)
    #expect(rig.counters.armInstructionMeter())
    #expect(rig.counters.hasInstructionMeter)
    #expect(rig.counters.armInstructionMeter() == false)
    let before = rig.counters.readInstructionMeter()
    rig.machine.execute(HostedExecution(instructions: 700), origin: .user)
    #expect(rig.counters.readInstructionMeter() == before)
    rig.machine.execute(HostedExecution(instructions: 400), origin: .kernel)
    #expect(rig.counters.readInstructionMeter() - before == 400)

    // Two hardware counters exist; the meter holds one boot claim, so exactly
    // one session can be scheduled at a time.
    rig.counters.switched(thread: 3, process: 1)
    let first = rig.counters.start(.thread, target: 3, instructions)
    let second = rig.counters.start(.thread, target: 3, cycles)
    #expect(first != 0)
    #expect(second != 0)
    #expect(rig.counters.scheduledCount == 1)
    #expect(rig.counters.stop(first) != nil)
    #expect(rig.counters.stop(second) != nil)
  }
}

@Test func aCountingSessionOnANarrowCounterIsExactAcrossItsWraps() throws {
  let rig = try Rig(counters: [try counter(32)])
  let chosen = try selection(.cycles)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 3, process: 1)
    let token = rig.counters.start(.thread, target: 3, chosen)
    // Several times the counter's whole range, in stretches it can hold.
    let stretch: UInt64 = (1 << 30) + 12_345
    var executed: UInt64 = 0
    for _ in 0..<20 {
      rig.machine.execute(HostedExecution(cycles: stretch), origin: .user)
      executed += stretch
    }
    #expect(executed > 4 << 32)
    #expect(rig.counters.read(token) == executed)
    #expect(rig.counters.stop(token) == executed)
  }
  #expect(rig.samples.values.isEmpty, "a session without a period takes no sample")
}

@Test func aSessionWithAPeriodIsSampledByItsCountersInterrupt() throws {
  let rig = try Rig(counters: [try counter(40)])
  let period: UInt64 = 5_000
  let chosen = try selection(.instructions, period: period)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 3, process: 1)
    let token = rig.counters.start(.thread, target: 3, chosen)
    var executed: UInt64 = 0
    for round in 0..<70 {
      // The period runs on across a switch away and back.
      if round % 9 == 4 {
        rig.counters.switched(thread: 4, process: 1)
        rig.machine.execute(HostedExecution(instructions: 123_456), origin: .user)
        rig.counters.switched(thread: 3, process: 1)
      }
      rig.machine.execute(HostedExecution(instructions: 777), origin: .user)
      executed += 777
      #expect(UInt64(rig.samples.values.count) == executed / period)
    }
    #expect(rig.counters.sessions.samples(token) == executed / period)
    #expect(rig.counters.stop(token) == executed)
    #expect(rig.samples.values.allSatisfy { $0 == Taken(cpu: 0, token: token, precise: nil) })
  }
}

@Test func theProfilingExtensionSamplesWhereThereIsOne() throws {
  let source = PreciseSource.armSPE
  let extensionUnit = try #require(
    HostedProfilingDescription(source: source.rawValue, bufferRecords: 8))
  let rig = try Rig(counters: [try counter(48)], profiling: extensionUnit)
  let period: UInt64 = 4_096
  let chosen = try selection(.instructions, period: period)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 3, process: 1)
    let token = rig.counters.start(.thread, target: 3, chosen)
    let base: UInt64 = 0x40_0000
    rig.machine.execute(
      HostedExecution(instructions: 3 * period + 10, pc: base, dataAddress: 0x7000, latency: 6),
      origin: .user)
    let taken = rig.samples.values
    #expect(taken.count == 3)
    // The sampled instructions are a period apart, and the record says
    // where each was, not where the interrupt found the CPU.
    let spacing = period * HostedMachine.instructionBytes
    for (index, sample) in taken.enumerated() {
      let precise = sample.precise
      #expect(precise != nil)
      #expect(sample.token == token)
      #expect(precise?.source == source)
      #expect(precise?.kernel == false)
      #expect(precise?.address == 0x7000)
      #expect(precise?.latency == 6)
      if index > 0, let precise, let before = taken[index - 1].precise {
        #expect(precise.pc == before.pc + spacing)
      }
    }
    #expect((taken.first?.precise?.pc ?? 0) >= base)
    // Kernel execution is outside the session's filter for the extension too.
    rig.machine.execute(HostedExecution(instructions: 10 * period, pc: 0xFFFF_0000), origin: .kernel)
    #expect(rig.samples.values.count == 3)
    #expect(rig.counters.sessions.samples(token) == 3)
    #expect(rig.counters.lostSamples == 0)
    #expect(rig.counters.stop(token) == 3 * period + 10)
  }
}

@Test func samplesTheExtensionCouldNotHoldAreLostAndNotTheSessions() throws {
  let extensionUnit = try #require(
    HostedProfilingDescription(source: PreciseSource.intelPEBS.rawValue, bufferRecords: 2))
  let rig = try Rig(counters: [try counter(48)], profiling: extensionUnit)
  let period: UInt64 = 4_096
  let chosen = try selection(.instructions, period: period)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 3, process: 1)
    let token = rig.counters.start(.thread, target: 3, chosen)
    // Seven periods in one stretch: the buffer holds two.
    rig.machine.execute(HostedExecution(instructions: 7 * period, pc: 0x1000), origin: .user)
    #expect(rig.samples.values.count == 2)
    #expect(rig.counters.lostSamples == 5)
    #expect(rig.counters.sessions.samples(token) == 2)
    #expect(rig.counters.stop(token) == 7 * period, "the count is the counter's and loses nothing")
  }
}

@Test func anExtensionTheSampleRecordCannotNameLeavesSamplingToTheCounter() throws {
  // No backend of the sample record has this number.
  let unnamed = try #require(HostedProfilingDescription(source: 200))
  #expect(PreciseSource(rawValue: unnamed.source) == nil)
  let rig = try Rig(counters: [try counter(48)], profiling: unnamed)
  let period: UInt64 = 4_096
  let chosen = try selection(.instructions, period: period)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 3, process: 1)
    let token = rig.counters.start(.thread, target: 3, chosen)
    for _ in 0..<5 {
      rig.machine.execute(HostedExecution(instructions: period, pc: 0x1000), origin: .user)
    }
    #expect(rig.samples.values == Array(repeating: Taken(cpu: 0, token: token, precise: nil), count: 5))
    #expect(rig.counters.stop(token) == 5 * period)
  }
}

@Test func aSessionWithNoCounterAbleToCountItsEventSaysSo() throws {
  // One counter that counts cycles only, one of any event.
  let rig = try Rig(counters: [try counter(64, .init(.cycles)), try counter(48)])
  let misses = try selection(.cacheMisses)
  let branches = try selection(.branches)
  let cycles = try selection(.cycles)
  // The unit's own number for an event, and a number it has no event for.
  let rawBranches = try selection(.raw, raw: UInt64(HostedPerformanceEvent.branches.rawValue))
  let unknown = try selection(.raw, raw: 77)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 3, process: 1)
    let first = rig.counters.start(.thread, target: 3, misses)
    let second = rig.counters.start(.thread, target: 3, branches)
    let third = rig.counters.start(.thread, target: 3, cycles)
    let work = HostedExecution(cycles: 900, branches: 40, cacheMisses: 7)
    rig.machine.execute(work, origin: .user)
    #expect(rig.counters.read(first) == 7)
    #expect(rig.counters.read(third) == 900, "the fixed counter was left for the event only it was needed for")
    // The general counter was taken: the branch session ran uncounted and says so.
    #expect(rig.counters.read(second) == 0)
    #expect((rig.counters.sessions.unscheduled(second) ?? 0) > 0)
    #expect(rig.counters.sessions.unscheduled(first) == 0)
    #expect(rig.counters.stop(first) == 7)
    // The counter it gave back went to the session that was waiting for one.
    rig.machine.execute(work, origin: .user)
    #expect(rig.counters.read(second) == 40)
    #expect(rig.counters.stop(second) == 40)
    // A raw selection names the unit's own event number.
    let fourth = rig.counters.start(.thread, target: 3, rawBranches)
    let fifth = rig.counters.start(.thread, target: 3, unknown)
    rig.machine.execute(work, origin: .user)
    #expect(rig.counters.read(fourth) == 40)
    #expect(rig.counters.read(fifth) == 0)
    #expect((rig.counters.sessions.unscheduled(fifth) ?? 0) > 0)
    for token in [third, fourth, fifth] { #expect(rig.counters.stop(token) != nil) }
    #expect(rig.machine.performanceCountersInUse == 0)
  }
}

@Test func aUnitThatCannotInterruptCountsOnFullWidthCountersAndSamplesNothing() throws {
  let rig = try Rig(counters: [try counter(32), try counter(64)], overflowInterrupt: false)
  let counting = try selection(.cycles)
  let sampling = try selection(.cycles, period: 8_192)
  rig.machine.run(cpu: 0) {
    rig.counters.switched(thread: 3, process: 1)
    let sampled = rig.counters.start(.thread, target: 3, sampling)
    let counted = rig.counters.start(.thread, target: 3, counting)
    rig.machine.execute(HostedExecution(cycles: 100_000), origin: .user)
    #expect(rig.counters.read(counted) == 100_000)
    #expect(rig.counters.read(sampled) == 0)
    #expect((rig.counters.sessions.unscheduled(sampled) ?? 0) > 0)
    #expect(rig.counters.stop(counted) == 100_000)
    #expect(rig.counters.stop(sampled) == 0)
  }
  #expect(rig.samples.values.isEmpty)
}

@Test func aSystemSessionStoppedOnOneCpuIsCollectedFromTheOthers() throws {
  let rig = try Rig(cpus: 3, counters: [try counter(48), try counter(48)])
  let chosen = try selection(.cycles, kernel: true)
  let phase = Atomic<Int>(0)
  let token = Atomic<UInt64>(0)
  let machine = rig.machine
  let counters = rig.counters
  // A stop sends a remote call; while it waits the others are in their
  // idle loops, which is where they take it.
  func other(_ cpu: Int, cycles: UInt64) -> HostedCPUThread? {
    machine.start(cpu: cpu) {
      // A CPU enters with ordinary interrupts masked, as a kernel is entered.
      machine.restoreInterrupts(0)
      while phase.load(ordering: .sequentiallyConsistent) == 0 { machine.waitForInterrupt() }
      counters.tick()
      machine.execute(HostedExecution(cycles: cycles), origin: .kernel)
      machine.execute(HostedExecution(cycles: cycles), origin: .user)
      _ = phase.add(1, ordering: .sequentiallyConsistent)
      while phase.load(ordering: .sequentiallyConsistent) < 100 { machine.waitForInterrupt() }
    }
  }
  let threads = [try #require(other(1, cycles: 500)), try #require(other(2, cycles: 7_000))]
  machine.run(cpu: 0) {
    let started = counters.start(.system, target: 0, chosen)
    token.store(started, ordering: .sequentiallyConsistent)
    phase.store(1, ordering: .sequentiallyConsistent)
    for cpu in 1...2 { machine.sendReschedule(to: cpu) }
    machine.execute(HostedExecution(cycles: 31), origin: .user)
    while phase.load(ordering: .sequentiallyConsistent) < 3 { machine.pollInterrupts() }
    #expect(counters.stop(started) == 31 + 2 * 500 + 2 * 7_000)
    #expect(counters.read(started) == nil)
    phase.store(100, ordering: .sequentiallyConsistent)
    for cpu in 1...2 { machine.sendReschedule(to: cpu) }
  }
  for thread in threads { thread.join() }
}

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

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

// §28.3 at scale on the hosted machine: a context switch pays the same for
// counters whether 16 or 40,000 sessions are started on other threads,
// both between threads nobody measures and onto a measured one.
@Test func aHostedContextSwitchCostsTheSameHoweverManySessionsAreStarted() throws {
  func cost(sessions count: UInt64) throws -> (unmeasured: Double, measured: Double) {
    let rig = try Rig(counters: [try counter(48), try counter(48)], capacity: 65_536)
    let chosen = try selection(.cycles)
    var result = (unmeasured: 0.0, measured: 0.0)
    rig.machine.run(cpu: 0) {
      var opened: UInt64 = 0
      for index in 0..<count where rig.counters.start(.thread, target: 1_000_000 + index, chosen) != 0 {
        opened += 1
      }
      // A full group refuses a start; nearly all are taken.
      #expect(opened * 10 >= count * 9)
      #expect(rig.counters.start(.thread, target: 7, chosen) != 0)
      var flip: UInt64 = 0
      result.unmeasured = bestNanosecondsEach(batch: 20_000) {
        flip ^= 1
        rig.counters.switched(thread: 100 + flip, process: 50)
      }
      result.measured = bestNanosecondsEach(batch: 20_000) {
        flip ^= 1
        rig.counters.switched(thread: flip == 0 ? 7 : 100, process: 50)
      }
    }
    return result
  }
  let few = try cost(sessions: 16)
  let many = try cost(sessions: 40_000)
  print(
    "hosted counters switch: unmeasured \(few.unmeasured) ns at 16 sessions, \(many.unmeasured) ns at 40,000;"
      + " measured \(few.measured) ns and \(many.measured) ns")
  #expect(many.unmeasured < few.unmeasured * 3 + 200)
  #expect(many.measured < few.measured * 3 + 200)
}
