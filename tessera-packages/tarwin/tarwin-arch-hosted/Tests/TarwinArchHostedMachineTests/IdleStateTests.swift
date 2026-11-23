import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `IdleCapabilities` in tarwin-power, restated so the port
/// proves the shape without importing it.
protocol IdleCapabilitiesShape {
  var wakesWithoutLocalTimer: Bool { get }
  var restoresContext: Bool { get }
}

extension HostedIdleCapabilities: IdleCapabilitiesShape {}

private let start: UInt64 = 1_000_000

final class IdleStateTests: XCTestCase {

  /// Shallow wait, a clock-stopping retention state, a power-down state.
  private func states() throws -> [HostedIdleState] {
    [
      .architectural,
      try XCTUnwrap(HostedIdleState(
        entryLatency: 100, wakeLatency: 300, minResidency: 1_000, localTimerStops: true,
        losesContext: false)),
      try XCTUnwrap(HostedIdleState(
        entryLatency: 1_000, wakeLatency: 5_000, minResidency: 50_000, localTimerStops: true,
        losesContext: true)),
    ]
  }

  private func machine(cpus: Int = 2, lines: Int = 1) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: lines, counter: .manual(start: start)))
    XCTAssertTrue(machine.installIdleStates(try states(), cpus: 0..<cpus))
    return machine
  }

  private func waitUntil(_ condition: () -> Bool) {
    while !condition() { usleep(100) }
  }

  private func stay(_ result: HostedIdleResult, file: StaticString = #filePath, line: UInt = #line) -> HostedIdleStay? {
    guard case .stayed(let stay) = result else {
      XCTFail("refused: \(result)", file: file, line: line)
      return nil
    }
    return stay
  }

  func testATableMustBeginWithAStateThatTakesNothingAway() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    XCTAssertEqual(machine.idleStateCount(cpu: 3), 1, "the architectural wait is always there")
    XCTAssertEqual(machine.idleState(cpu: 3, index: 0), .architectural)
    XCTAssertNil(HostedIdleState(
      entryLatency: 2, wakeLatency: 1, minResidency: 0, localTimerStops: false, losesContext: false))
    let table = try states()
    XCTAssertFalse(machine.installIdleStates([], cpus: 0..<4))
    XCTAssertFalse(machine.installIdleStates([table[1]], cpus: 0..<4), "first state stops the timer")
    XCTAssertFalse(machine.installIdleStates([table[2]], cpus: 0..<4), "first state loses context")
    XCTAssertFalse(machine.installIdleStates(table, cpus: 2..<5), "CPU outside the machine")
    let tooMany = [HostedIdleState](repeating: .architectural, count: HostedMachine.maximumIdleStateCount + 1)
    XCTAssertFalse(machine.installIdleStates(tooMany, cpus: 0..<4))
    XCTAssertEqual(machine.idleStateCount(cpu: 0), 1, "a refused table changes nothing")

    // Clusters differ: only the first two CPUs get the deeper states.
    XCTAssertTrue(machine.installIdleStates(table, cpus: 0..<2))
    XCTAssertEqual(machine.idleStateCount(cpu: 1), table.count)
    XCTAssertEqual(machine.idleState(cpu: 1, index: 2), table[2])
    XCTAssertEqual(machine.idleStateCount(cpu: 2), 1)
    XCTAssertNil(machine.idleState(cpu: 2, index: 1))
    XCTAssertEqual(machine.idleStateCount(cpu: 4), 0)
    XCTAssertEqual(machine.enterIdleState(0), .refused(.noCPU))
    machine.run(cpu: 2) {
      XCTAssertEqual(machine.enterIdleState(1), .refused(.noSuchState))
      XCTAssertEqual(machine.enterIdleState(-1), .refused(.noSuchState))
    }
  }

  func testAPendingWakeKeepsTheCPUOutOfTheState() throws {
    let machine = try machine()
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { seen.append($0.source) }
    machine.run(cpu: 0) {
      machine.runUserBranches(target: 0x4000)
      machine.sendReschedule(to: 0)
      // Masked: the interrupt is pending, not delivered, and still a wake.
      let result = stay(machine.enterIdleState(2))
      XCTAssertEqual(result?.entered, false)
      XCTAssertEqual(result?.cause, .interrupt)
      XCTAssertEqual(result?.residency, 0)
      XCTAssertEqual(result?.contextLost, false)
      XCTAssertEqual(machine.inheritedUserBranchTarget, 0x4000, "nothing was powered down")
      XCTAssertEqual(seen.count, 0)
      machine.restoreInterrupts(0)
      XCTAssertEqual(seen.values, [.reschedule])

      // A deadline already reached is a wake too, and is then delivered.
      machine.armDeadline(start)
      let timed = stay(machine.enterIdleState(1))
      XCTAssertEqual(timed?.entered, false)
      XCTAssertEqual(timed?.cause, .localTimer)
      XCTAssertEqual(seen.values, [.reschedule, .timer])
    }
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 2)?.entries, 0, "not a stay")
    XCTAssertEqual(machine.idleContextLossCount(cpu: 0), 0)
  }

  func testTheComparatorWakesAStateThatKeepsTheTimer() throws {
    let machine = try machine()
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { seen.append($0.source) }
    let result = Recorder<HostedIdleResult>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.armDeadline(start + 500)
      result.append(machine.enterIdleState(0))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 0 }
    machine.advanceCounter(by: 499)
    usleep(5_000)
    XCTAssertEqual(machine.currentIdleState(cpu: 0), 0, "the deadline is not reached")
    machine.advanceCounter(by: 1)
    thread.join()
    let woke = stay(result.values[0])
    XCTAssertEqual(woke?.entered, true)
    XCTAssertEqual(woke?.cause, .localTimer)
    XCTAssertEqual(woke?.wokeAt, start + 500)
    XCTAssertEqual(woke?.residency, 500)
    XCTAssertEqual(woke?.latency, 0, "the architectural wait has no latency")
    XCTAssertEqual(seen.values, [.timer])
    XCTAssertNil(machine.currentIdleState(cpu: 0))
    let counted = try XCTUnwrap(machine.idleResidency(cpu: 0, state: 0))
    XCTAssertEqual(counted.ticks, 500)
    XCTAssertEqual(counted.entries, 1)
  }

  func testAStoppedTimerDoesNotWakeAndFiresOnceTheCPURunsAgain() throws {
    let machine = try machine()
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { seen.append($0.source) }
    let result = Recorder<HostedIdleResult>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.armDeadline(start + 500)
      result.append(machine.enterIdleState(1))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 1 }
    machine.advanceCounter(by: 10_000)
    usleep(5_000)
    XCTAssertEqual(machine.currentIdleState(cpu: 0), 1, "its comparator is stopped")
    XCTAssertEqual(seen.count, 0)

    // Another CPU's interrupt is the timer outside the CPU.
    machine.sendReschedule(to: 0)
    machine.advanceCounter(by: 200)
    thread.join()
    let woke = stay(result.values[0])
    XCTAssertEqual(woke?.cause, .interrupt)
    XCTAssertEqual(woke?.contextLost, false)
    XCTAssertEqual(seen.values, [.reschedule, .timer], "the passed deadline fires on the way out")
  }

  func testTheWakeAlarmWakesAStateWhoseTimerStopped() throws {
    let machine = try machine()
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { seen.append($0.source) }
    let result = Recorder<HostedIdleResult>()
    XCTAssertTrue(machine.armWakeAlarm(start + 2_000, target: 0))
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      machine.restoreInterrupts(0)
      result.append(machine.enterIdleState(1))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 1 }
    machine.advanceCounter(by: 2_000)
    // Out of the state one exit latency after the alarm.
    machine.advanceCounter(by: 199)
    usleep(5_000)
    XCTAssertEqual(machine.currentIdleState(cpu: 0), 1)
    machine.advanceCounter(by: 1)
    thread.join()
    let woke = stay(result.values[0])
    XCTAssertEqual(woke?.cause, .wakeAlarm)
    XCTAssertEqual(woke?.wokeAt, start + 2_000)
    XCTAssertEqual(woke?.resumedAt, start + 2_200)
    XCTAssertEqual(seen.values, [.wakeAlarm])
  }

  func testAWakeIsServedWithinTheWakeLatencyAndNotBeforeTheStateIsLeft() throws {
    let machine = try machine()
    XCTAssertTrue(machine.enableLine(0, target: 0))
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { interrupt in
      seen.append(interrupt.source)
      if case .line(let line) = interrupt.source { _ = machine.completeLine(line, sequence: interrupt.sequence) }
    }
    let results = Recorder<HostedIdleResult>()
    let round = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      machine.restoreInterrupts(0)
      results.append(machine.enterIdleState(1))
      round.add()
      while round.total < 2 { usleep(100) }
      results.append(machine.enterIdleState(1))
    })
    let state = try states()[1]

    // A wake that arrives while the CPU is still going in waits for the
    // entry to finish, then for the way out.
    waitUntil { machine.currentIdleState(cpu: 0) == 1 }
    machine.advanceCounter(by: 50)
    machine.raiseLine(0)
    machine.advanceCounter(by: 249)
    usleep(5_000)
    XCTAssertEqual(machine.currentIdleState(cpu: 0), 1, "still coming out")
    XCTAssertEqual(seen.count, 0, "nothing is delivered to a CPU that is not out yet")
    machine.advanceCounter(by: 1)
    waitUntil { round.total == 1 }
    let early = try XCTUnwrap(stay(results.values[0]))
    XCTAssertEqual(early.resumedAt, start + 300)
    XCTAssertLessThanOrEqual(early.latency, state.wakeLatency)
    XCTAssertEqual(seen.values, [.line(0)])

    // A wake long after entry costs only the way out.
    let second = machine.counter()
    round.add()
    waitUntil { machine.currentIdleState(cpu: 0) == 1 }
    machine.advanceCounter(by: 10_000)
    machine.raiseLine(0)
    machine.advanceCounter(by: 199)
    usleep(5_000)
    XCTAssertEqual(machine.currentIdleState(cpu: 0), 1)
    machine.advanceCounter(by: 1)
    thread.join()
    let late = try XCTUnwrap(stay(results.values[1]))
    XCTAssertEqual(late.wokeAt, second + 10_000)
    XCTAssertEqual(late.latency, state.wakeLatency - state.entryLatency)
    XCTAssertEqual(late.residency, 10_200)

    let counted = try XCTUnwrap(machine.idleResidency(cpu: 0, state: 1))
    XCTAssertEqual(counted.entries, 2)
    XCTAssertEqual(counted.ticks, early.residency + late.residency)
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 0)?.entries, 0)
    XCTAssertEqual(machine.idleResidency(cpu: 1, state: 1)?.entries, 0, "counted per CPU")
  }

  func testAPowerDownStateKeepsRegistersAndLosesWhatTheCPUCached() throws {
    let machine = try machine()
    let space = HostedAddressSpace(machine: machine)
    let bytes = space.pageBytes
    let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: bytes)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    defer { memory.deallocate() }
    XCTAssertTrue(space.map(0x40000, host: memory, pageCount: 1, access: [.read, .write]))
    let copy = HostedUserCopy(machine: machine)
    let block = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)
    defer { block.deallocate() }
    let base = UInt(bitPattern: block)
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { seen.append($0.source) }
    let result = Recorder<HostedIdleResult>()
    let checks = Recorder<Bool>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      checks.append(machine.installPerCPUBase(base))
      checks.append(machine.activate(space))
      checks.append(copy.storeUserByte(7, to: 0x40000))
      checks.append(copy.loadUserByte(from: 0x40000) == 7)
      machine.runUserBranches(target: 0x5000)
      machine.armDeadline(start + 1_000_000)
      let before = machine.translationCacheCounts
      // Entered masked, as the firmware call is.
      result.append(machine.enterIdleState(2))
      checks.append(machine.interruptsMasked)
      checks.append(machine.perCPUBase() == base)
      checks.append(machine.activeAddressSpace === space)
      checks.append(machine.inheritedUserBranchTarget == nil)
      checks.append(copy.loadUserByte(from: 0x40000) == 7)
      let after = machine.translationCacheCounts
      // The translation is walked again: the cache came back empty.
      checks.append(after.misses == before.misses + 1)
      // The comparator still holds the deadline it was armed with.
      machine.advanceCounter(by: 1_000_000)
      machine.restoreInterrupts(0)
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 2 }
    machine.advanceCounter(by: 20_000)
    machine.sendReschedule(to: 0)
    machine.advanceCounter(by: 4_000)
    thread.join()
    XCTAssertEqual(checks.values, [Bool](repeating: true, count: checks.count))
    XCTAssertEqual(checks.count, 10)
    let woke = stay(result.values[0])
    XCTAssertEqual(woke?.contextLost, true)
    XCTAssertEqual(woke?.resumedAt, start + 24_000)
    XCTAssertEqual(machine.idleContextLossCount(cpu: 0), 1)
    XCTAssertEqual(seen.values, [.reschedule, .timer])
  }

  func testAPowerDownStateIsRefusedWhileSomethingItWouldLoseIsLive() throws {
    let machine = try machine(cpus: 1)
    let protected = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertEqual(machine.enterIdleState(2), .refused(.interruptsUnmasked))
      _ = machine.maskInterrupts()

      XCTAssertTrue(machine.createThreadFrame(1))
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.enterIdleState(2), .refused(.registersLive), "a thread's registers are loaded")
      scheduler.saveUserFPForKernel(thread: 1, depth: 0)
      scheduler.save(thread: 1)
      scheduler.enterIdle(state: 2)
      XCTAssertEqual(machine.enterIdleState(2), .refused(.registersLive), "a kernel bracket is open")
      scheduler.restore(thread: 1)
      scheduler.restoreUserFPForKernel(thread: 1, depth: 0)
      scheduler.save(thread: 1)
      scheduler.enterIdle(state: 2)

      XCTAssertNotNil(protected.openAlias(containing: 0))
      XCTAssertEqual(machine.enterIdleState(2), .refused(.aliasOpen))
      XCTAssertTrue(protected.closeAlias())
      XCTAssertEqual(machine.frameFaultCount, 0)

      // Nothing is live now; with a wake pending the state is allowed and
      // returns at once. The shallower states never needed any of this.
      machine.sendReschedule(to: 0)
      XCTAssertEqual(stay(machine.enterSelectedIdleState())?.state, 2)
    }
    XCTAssertEqual(machine.idleContextLossCount(cpu: 0), 0)
  }

  func testTheGovernorsChoiceIsTheStateEntered() throws {
    let machine = try machine(cpus: 1)
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      machine.sendReschedule(to: 0)
      scheduler.enterIdle(state: 1)
      XCTAssertEqual(stay(machine.enterSelectedIdleState())?.state, 1)
      scheduler.enterIdle(state: nil)
      XCTAssertEqual(stay(machine.enterSelectedIdleState())?.state, 0, "no choice: the shallowest")
      scheduler.enterIdle(state: 9)
      XCTAssertEqual(stay(machine.enterSelectedIdleState())?.state, 0, "a state the CPU does not have")
    }
  }

  func testATableInstalledDuringAStayDoesNotCountThatStay() throws {
    let machine = try machine()
    let result = Recorder<HostedIdleResult>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      result.append(machine.enterIdleState(2))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 2 }
    XCTAssertTrue(machine.installIdleStates([.architectural], cpus: 0..<1))
    machine.run(cpu: 1) { XCTAssertTrue(machine.sendReschedule(to: 0)) }
    machine.advanceCounter(by: 10_000)
    thread.join()
    XCTAssertEqual(stay(result.values[0])?.state, 2)
    XCTAssertEqual(machine.idleStateCount(cpu: 0), 1)
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 0)?.entries, 0)
    XCTAssertNil(machine.idleResidency(cpu: 0, state: 2))
  }

  func testAResetEndsAnIdleStayAtOnce() throws {
    let machine = try machine()
    let result = Recorder<HostedIdleResult>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      result.append(machine.enterIdleState(2))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 2 }
    machine.run(cpu: 1) { XCTAssertTrue(machine.reset(.warm)) }
    // The stay ends without the counter moving: a reset does not wait for
    // the way out. The CPU then halts on the reset's stop until power-off.
    waitUntil { machine.idleResidency(cpu: 0, state: 2)?.entries == 1 }
    XCTAssertNil(machine.currentIdleState(cpu: 0))
    XCTAssertEqual(machine.counter(), start)
    XCTAssertTrue(machine.powerOff())
    thread.join()
    XCTAssertEqual(result.count, 1)
  }

  func testIdleOnTheHostClockTakesAtLeastTheExitLatency() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let deep = try XCTUnwrap(HostedIdleState(
      entryLatency: 0, wakeLatency: 2_000_000, minResidency: 0, localTimerStops: true,
      losesContext: false))
    XCTAssertTrue(machine.installIdleStates([.architectural, deep], cpus: 0..<2))
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { seen.append($0.source) }
    let result = Recorder<HostedIdleResult>()
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      machine.restoreInterrupts(0)
      result.append(machine.enterIdleState(1))
      // Timer wake on the host clock, in the state that keeps the timer.
      machine.armDeadline(machine.counter() + 1_000_000)
      result.append(machine.enterIdleState(0))
    })
    waitUntil { machine.currentIdleState(cpu: 0) == 1 }
    machine.sendReschedule(to: 0)
    thread.join()
    let woke = try XCTUnwrap(stay(result.values[0]))
    XCTAssertGreaterThanOrEqual(woke.latency, deep.wakeLatency)
    let timed = try XCTUnwrap(stay(result.values[1]))
    XCTAssertEqual(timed.cause, .localTimer)
    XCTAssertEqual(seen.values, [.reschedule, .timer])
  }
}
