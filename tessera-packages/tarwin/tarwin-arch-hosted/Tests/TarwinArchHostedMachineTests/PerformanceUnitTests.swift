import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class PerformanceUnitTests: XCTestCase {
  private func machine(
    counters: [HostedCounterDescription], overflowInterrupt: Bool = true,
    profiling: HostedProfilingDescription? = nil, cpus: Int = 1
  ) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
    let unit = try XCTUnwrap(HostedPerformanceUnitDescription(
      counters: counters, overflowInterrupt: overflowInterrupt, profiling: profiling))
    XCTAssertTrue(machine.installPerformanceUnit(unit, cpus: 0..<cpus))
    return machine
  }

  private func narrow(_ width: UInt8, _ events: HostedPerformanceEventSet = .all) -> HostedCounterDescription {
    HostedCounterDescription(width: width, events: events)!
  }

  func testAClaimedCounterCountsWithinItsWidthAndReportsTheWrap() throws {
    let machine = try machine(counters: [narrow(16)])
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      XCTAssertEqual(unit.slots, 1)
      let width = unit.width(0)
      let slot = unit.claim(.instructions, user: true, kernel: false, busy: 0)!
      let top = (UInt64(1) << UInt64(width)) - 1
      // Claimed is not running.
      machine.execute(HostedExecution(instructions: 5), origin: .user)
      XCTAssertEqual(unit.read(slot), 0)
      // A value wider than the counter is loaded within it.
      unit.start(slot, value: (top - 9) | (1 << 40), interrupt: false)
      XCTAssertEqual(unit.read(slot), top - 9)
      machine.execute(HostedExecution(instructions: 4), origin: .kernel)
      machine.execute(HostedExecution(instructions: 9), origin: .user)
      XCTAssertEqual(unit.read(slot), top, "kernel execution is not in the filter")
      XCTAssertEqual(unit.overflowed(), 0)
      machine.execute(HostedExecution(instructions: 3), origin: .user)
      XCTAssertEqual(unit.read(slot), 2)
      XCTAssertEqual(unit.overflowed(), 1 << UInt64(slot))
      XCTAssertEqual(unit.overflowed(), 0, "acknowledged")
      // Stopped, the value stays.
      unit.stop(slot)
      machine.execute(HostedExecution(instructions: 50), origin: .user)
      XCTAssertEqual(unit.read(slot), 2)
      unit.release(slot)
      XCTAssertEqual(unit.read(slot), 0)
    }
  }

  func testClaimChoosesACounterAbleToCountTheEventOutsideBusy() throws {
    let machine = try machine(counters: [
      narrow(64, .init(.cycles)), narrow(32), narrow(32, [.init(.instructions), .init(.cacheMisses)]),
    ])
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      XCTAssertEqual(unit.slots, 3)
      XCTAssertEqual([unit.width(0), unit.width(1), unit.width(2), unit.width(3)].map { $0 == 0 }, [false, false, false, true])
      XCTAssertNotEqual(unit.width(0), unit.width(1))
      XCTAssertNil(unit.claim(.cycles, user: false, kernel: false, busy: 0))
      // The fixed counter cannot take another event.
      let misses = unit.claim(.cacheMisses, user: true, kernel: true, busy: 1 << 1)!
      XCTAssertEqual(misses, 2)
      XCTAssertNil(unit.claim(.branches, user: true, kernel: true, busy: 1 << 1))
      let branches = unit.claim(.branches, user: true, kernel: true, busy: 0)!
      let cycles = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
      XCTAssertEqual(Set([misses, branches, cycles]).count, 3)
      XCTAssertNil(unit.claim(.cycles, user: true, kernel: true, busy: 0), "every counter is claimed")
      for slot in [misses, branches, cycles] { unit.start(slot, value: 0, interrupt: false) }
      machine.execute(
        HostedExecution(cycles: 30, branches: 4, branchMisses: 1, cacheReferences: 9, cacheMisses: 2),
        origin: .kernel)
      XCTAssertEqual([unit.read(misses), unit.read(branches), unit.read(cycles)], [2, 4, 30])
      unit.release(branches)
      XCTAssertEqual(unit.claim(.branchMisses, user: true, kernel: true, busy: 0), branches)
    }
  }

  func testACounterLoadedShortOfItsTopInterruptsEachTimeItWraps() throws {
    let machine = try machine(counters: [narrow(32)])
    let interrupts = Recorder<HostedInterrupt>()
    let wraps = Recorder<UInt64>()
    let period: UInt64 = 250
    machine.setInterruptHandler { interrupt in
      interrupts.append(interrupt)
      var unit = HostedPerformanceUnit(machine: machine)
      let status = unit.overflowed()
      wraps.append(status)
      guard status != 0 else { return }
      // What a sampling kernel does: stop, reload a period short of the
      // top keeping what ran past it, go on.
      unit.stop(0)
      let over = unit.read(0)
      unit.start(0, value: (1 << 32) - period + over, interrupt: true)
    }
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      let slot = unit.claim(.instructions, user: true, kernel: true, busy: 0)!
      let token = machine.maskInterrupts()
      unit.start(slot, value: (1 << 32) - period, interrupt: true)
      machine.execute(HostedExecution(instructions: 249), origin: .user)
      XCTAssertEqual(interrupts.count, 0)
      machine.execute(HostedExecution(instructions: 11), origin: .user)
      XCTAssertEqual(interrupts.values.map(\.source), [.performance])
      XCTAssertEqual(interrupts.values.first?.nonMaskable, true)
      XCTAssertEqual(wraps.values, [1 << UInt64(slot)])
      // Ten past the period were kept: 240 more wrap it again.
      machine.execute(HostedExecution(instructions: 239), origin: .kernel)
      XCTAssertEqual(interrupts.count, 1)
      machine.execute(HostedExecution(instructions: 1), origin: .kernel)
      XCTAssertEqual(interrupts.count, 2)
      machine.restoreInterrupts(token)
    }
  }

  func testAWrapNotAskedToInterruptAndAUnitThatCannotOnlySetStatus() throws {
    let silent = try machine(counters: [narrow(8), narrow(8)], overflowInterrupt: false)
    let entries = Recorder<HostedInterrupt>()
    silent.setInterruptHandler { entries.append($0) }
    silent.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: silent)
      XCTAssertFalse(unit.overflowInterrupt)
      let first = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
      let second = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
      unit.start(first, value: 0, interrupt: true)
      unit.start(second, value: 0, interrupt: false)
      let span = UInt64(1) << UInt64(unit.width(first))
      silent.execute(HostedExecution(cycles: span), origin: .user)
      silent.pollInterrupts()
      XCTAssertEqual(entries.count, 0)
      XCTAssertEqual(unit.overflowed(), (1 << UInt64(first)) | (1 << UInt64(second)))
      XCTAssertEqual(unit.read(first), 0)
    }
    let able = try machine(counters: [narrow(8)])
    able.setInterruptHandler { entries.append($0) }
    able.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: able)
      XCTAssertTrue(unit.overflowInterrupt)
      let slot = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
      unit.start(slot, value: 0, interrupt: false)
      able.execute(HostedExecution(cycles: UInt64(1) << UInt64(unit.width(slot))), origin: .user)
      able.pollInterrupts()
      XCTAssertEqual(entries.count, 0)
      XCTAssertEqual(unit.overflowed(), 1 << UInt64(slot))
    }
  }

  func testAnAcknowledgedOrReleasedOverflowIsNotDeliveredLater() throws {
    let machine = try machine(counters: [narrow(8), narrow(8)])
    let entries = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { interrupt in
      entries.append(interrupt)
      var unit = HostedPerformanceUnit(machine: machine)
      guard entries.count == 1 else { return }
      _ = unit.overflowed()
      // Both wrap again inside the handler, where the interrupt must wait;
      // one is acknowledged and the other released before it returns.
      machine.execute(HostedExecution(cycles: 256), origin: .kernel)
      XCTAssertEqual(unit.overflowed(), 0b11)
      machine.execute(HostedExecution(cycles: 256), origin: .kernel)
      unit.release(0)
      unit.release(1)
    }
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      for _ in 0..<2 {
        let slot = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
        unit.start(slot, value: 0, interrupt: true)
      }
      machine.execute(HostedExecution(cycles: 256), origin: .user)
      machine.pollInterrupts()
      XCTAssertEqual(entries.count, 1)
      XCTAssertEqual(unit.overflowed(), 0)
    }
  }

  func testTheExtensionSamplesWhereTheInstructionWas() throws {
    let extensionUnit = try XCTUnwrap(HostedProfilingDescription(source: 9, bufferRecords: 4))
    let machine = try machine(counters: [narrow(32), narrow(32)], profiling: extensionUnit)
    let interrupts = Recorder<HostedInterrupt>()
    let samples = Recorder<HostedPreciseSample>()
    let overflows = Recorder<UInt64>()
    machine.setInterruptHandler { interrupt in
      interrupts.append(interrupt)
      var unit = HostedPerformanceUnit(machine: machine)
      var recorded = unit.sampled()
      while recorded != 0 {
        let slot = UInt8(recorded.trailingZeroBitCount)
        recorded &= recorded - 1
        while let sample = unit.takeSample(slot) { samples.append(sample) }
      }
      overflows.append(unit.overflowed())
    }
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      let slot = unit.claim(.instructions, user: true, kernel: false, busy: 0)!
      // 40 of a period of 100 are already behind the session.
      XCTAssertTrue(unit.detachSampling(slot, period: 100, remaining: 60))
      unit.start(slot, value: 0, interrupt: true)
      let stride = HostedMachine.instructionBytes
      machine.execute(
        HostedExecution(instructions: 59, pc: 0x1000, dataAddress: 0x7000, latency: 3), origin: .user)
      XCTAssertEqual(samples.count, 0)
      // Kernel execution is outside the session's filter.
      machine.execute(HostedExecution(instructions: 500, pc: 0xFFFF_0000), origin: .kernel)
      XCTAssertEqual(samples.count, 0)
      // The first of this stretch is the sixtieth; the 101st and 201st
      // after it follow in the same stretch.
      machine.execute(
        HostedExecution(instructions: 250, pc: 0x2000, dataAddress: 0x8000, latency: 7), origin: .user)
      XCTAssertEqual(samples.values, [0, 100, 200].map {
        HostedPreciseSample(source: 9, pc: 0x2000 + UInt64($0) * stride, kernel: false, address: 0x8000, latency: 7)
      })
      XCTAssertEqual(interrupts.values.map(\.source), [.performance])
      XCTAssertEqual(interrupts.values.first?.nonMaskable, true)
      // The counter only counted: it did not wrap and took no sample.
      XCTAssertEqual(overflows.values, [0])
      XCTAssertEqual(unit.read(slot), 309)
      // Code that does not say where it is still gets sampled.
      machine.execute(HostedExecution(instructions: 51), origin: .user)
      XCTAssertEqual(samples.values.last, HostedPreciseSample(source: 9, pc: 0, kernel: false, address: 0, latency: 0))
      XCTAssertEqual(unit.droppedSampleCount, 0)
    }
  }

  func testTheExtensionIsRefusedWhenItCannotSampleTheSession() throws {
    let bare = try machine(counters: [narrow(32)])
    bare.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: bare)
      let slot = unit.claim(.instructions, user: true, kernel: true, busy: 0)!
      XCTAssertFalse(unit.detachSampling(slot, period: 100, remaining: 100), "no extension")
    }
    let extensionUnit = try XCTUnwrap(HostedProfilingDescription(source: 1, minimumInterval: 64))
    let machine = try machine(counters: [narrow(32), narrow(32), narrow(32)], profiling: extensionUnit)
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      let cycles = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
      let first = unit.claim(.instructions, user: true, kernel: true, busy: 0)!
      let second = unit.claim(.instructions, user: true, kernel: true, busy: 0)!
      XCTAssertFalse(unit.detachSampling(cycles, period: 100, remaining: 100), "it samples instructions")
      XCTAssertFalse(unit.detachSampling(first, period: extensionUnit.minimumInterval - 1, remaining: 1))
      XCTAssertFalse(unit.detachSampling(first, period: 100, remaining: 0))
      XCTAssertFalse(unit.detachSampling(first, period: 100, remaining: 101))
      XCTAssertFalse(unit.detachSampling(first &+ 5, period: 100, remaining: 100), "not a claimed slot")
      unit.start(first, value: 0, interrupt: false)
      XCTAssertFalse(unit.detachSampling(first, period: 100, remaining: 100), "already running")
      unit.stop(first)
      XCTAssertTrue(unit.detachSampling(first, period: 100, remaining: 100))
      XCTAssertFalse(unit.detachSampling(second, period: 100, remaining: 100), "taken")
      unit.endSampling(second)
      XCTAssertFalse(unit.detachSampling(second, period: 100, remaining: 100), "ending another's changes nothing")
      unit.endSampling(first)
      XCTAssertTrue(unit.detachSampling(second, period: 100, remaining: 100))
    }
  }

  func testAFullBufferDropsSamplesUntilItIsEmptied() throws {
    let extensionUnit = try XCTUnwrap(HostedProfilingDescription(
      source: 2, bufferRecords: 2, recordsAddress: false, recordsLatency: false))
    let machine = try machine(counters: [narrow(32)], profiling: extensionUnit)
    let entries = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { entries.append($0) }
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      let slot = unit.claim(.instructions, user: true, kernel: true, busy: 0)!
      XCTAssertTrue(unit.detachSampling(slot, period: 10, remaining: 10))
      unit.start(slot, value: 0, interrupt: true)
      let stride = HostedMachine.instructionBytes
      // Five samples in one stretch; the handler takes nothing.
      machine.execute(HostedExecution(instructions: 50, pc: 0x4000, dataAddress: 0x99, latency: 5), origin: .kernel)
      XCTAssertEqual(entries.count, 1)
      XCTAssertEqual(unit.droppedSampleCount, 3)
      machine.execute(HostedExecution(instructions: 10, pc: 0x5000), origin: .kernel)
      XCTAssertEqual(entries.count, 1, "still asserted, not raised again")
      XCTAssertEqual(unit.droppedSampleCount, 4)
      XCTAssertEqual(unit.sampled(), 1 << UInt64(slot))
      // The oldest two, without what this extension does not record.
      XCTAssertEqual(unit.takeSample(slot), HostedPreciseSample(source: 2, pc: 0x4000 + 9 * stride, kernel: true, address: 0, latency: 0))
      XCTAssertEqual(unit.takeSample(slot)?.pc, 0x4000 + 19 * stride)
      XCTAssertNil(unit.takeSample(slot))
      XCTAssertEqual(unit.sampled(), 0)
      // Emptied, it samples and interrupts again.
      machine.execute(HostedExecution(instructions: 10, pc: 0x6000), origin: .kernel)
      XCTAssertEqual(entries.count, 2)
      XCTAssertEqual(unit.takeSample(slot)?.pc, 0x6000 + 9 * stride)
      XCTAssertEqual(unit.droppedSampleCount, 4)
    }
  }

  func testEndingSamplingLosesWhatWasNotTakenAndWithdrawsTheInterrupt() throws {
    let extensionUnit = try XCTUnwrap(HostedProfilingDescription(source: 2))
    let machine = try machine(counters: [narrow(32)], profiling: extensionUnit)
    let entries = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { interrupt in
      entries.append(interrupt)
      var unit = HostedPerformanceUnit(machine: machine)
      guard entries.count == 1 else { return }
      XCTAssertNotEqual(unit.sampled(), 0)
      while unit.takeSample(0) != nil {}
      // Sampled again inside the handler, then the session is switched
      // out before the handler returns.
      machine.execute(HostedExecution(instructions: 10), origin: .kernel)
      unit.endSampling(0)
      unit.stop(0)
    }
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      let slot = unit.claim(.instructions, user: true, kernel: true, busy: 0)!
      XCTAssertTrue(unit.detachSampling(slot, period: 10, remaining: 10))
      unit.start(slot, value: 0, interrupt: true)
      machine.execute(HostedExecution(instructions: 10), origin: .user)
      machine.pollInterrupts()
      XCTAssertEqual(entries.count, 1)
      XCTAssertEqual(unit.sampled(), 0)
      XCTAssertNil(unit.takeSample(slot))
      machine.execute(HostedExecution(instructions: 100), origin: .user)
      XCTAssertEqual(entries.count, 1, "ended, it samples nothing")
      // Releasing a slot ends its sampling too.
      XCTAssertTrue(unit.detachSampling(slot, period: 10, remaining: 10))
      unit.release(slot)
      let next = unit.claim(.instructions, user: true, kernel: true, busy: 0)!
      XCTAssertTrue(unit.detachSampling(next, period: 10, remaining: 10))
    }
  }

  func testBothViewsShareTheCountersOfTheCPUAndNeitherOutlivesIt() throws {
    let machine = try machine(counters: [narrow(16, .init(.cycles)), narrow(16)], cpus: 2)
    XCTAssertEqual(machine.performanceUnit(cpu: 1)?.counters.count, 2)
    XCTAssertNil(machine.performanceUnit(cpu: 2))
    XCTAssertFalse(machine.installPerformanceUnit(.standard, cpus: 1..<3))
    var outside = HostedPerformanceUnit(machine: machine)
    XCTAssertEqual(outside.slots, 0)
    XCTAssertNil(outside.claim(.cycles, user: true, kernel: true, busy: 0))
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      // The whole-programming view sees the same unit: two counters, one
      // of them for cycles only.
      let programmed = machine.programPerformanceCounter(.instructions)!
      XCTAssertNil(machine.programPerformanceCounter(.instructions))
      XCTAssertNil(unit.claim(.branches, user: true, kernel: true, busy: 0))
      let slot = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
      XCTAssertNil(machine.programPerformanceCounter(.cycles))
      unit.start(slot, value: 0, interrupt: false)
      machine.execute(HostedExecution(instructions: 7, cycles: 11), origin: .user)
      XCTAssertEqual(machine.readPerformanceCounter(programmed), 7)
      XCTAssertEqual(unit.read(slot), 11)
      XCTAssertEqual(machine.performanceCountersInUse, 2)
    }
    // CPU 0 went offline: everything is free and nothing is left over.
    machine.run(cpu: 0) {
      var unit = HostedPerformanceUnit(machine: machine)
      XCTAssertEqual(machine.performanceCountersInUse, 0)
      let slot = unit.claim(.cycles, user: true, kernel: true, busy: 0)!
      XCTAssertEqual(unit.read(slot), 0)
      XCTAssertEqual(unit.overflowed(), 0)
    }
    // A CPU given another unit sees it from then on.
    XCTAssertTrue(machine.installPerformanceUnit(.standard, cpus: 1..<2))
    machine.run(cpu: 1) {
      XCTAssertEqual(Int(HostedPerformanceUnit(machine: machine).slots), HostedPerformanceUnitDescription.standard.counters.count)
    }
  }

  func testDescriptionsRefuseWhatNoUnitIs() {
    XCTAssertNil(HostedCounterDescription(width: 7))
    XCTAssertNil(HostedCounterDescription(width: 65))
    XCTAssertNil(HostedCounterDescription(events: []))
    XCTAssertNil(HostedProfilingDescription(source: 1, bufferRecords: 0))
    XCTAssertNil(HostedProfilingDescription(source: 1, bufferRecords: HostedMachine.maximumProfilingRecords + 1))
    XCTAssertNil(HostedProfilingDescription(source: 1, minimumInterval: 0))
    let one = HostedCounterDescription()!
    XCTAssertNil(HostedPerformanceUnitDescription(
      counters: [HostedCounterDescription](repeating: one, count: HostedMachine.performanceCountersPerCPU + 1)))
    XCTAssertNotNil(HostedPerformanceUnitDescription(counters: []))
  }
}
