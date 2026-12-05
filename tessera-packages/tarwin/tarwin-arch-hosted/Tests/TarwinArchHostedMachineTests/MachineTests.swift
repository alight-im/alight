import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A thread-safe recorder for interrupts and other test observations.
final class Recorder<Element: Sendable>: @unchecked Sendable {
  private let monitor = HostMonitor()
  private var items: [Element] = []
  func append(_ item: Element) { monitor.withLock { items.append(item) } }
  var values: [Element] { monitor.withLock { items } }
  var count: Int { monitor.withLock { items.count } }
}

final class Flag: @unchecked Sendable {
  private let value = KernelAtomicUInt64(0)
  func set() { value.storeSeqCst(1) }
  var isSet: Bool { value.loadSeqCst() != 0 }
  func add(_ n: UInt64 = 1) { _ = value.wrappingAddAcquire(n) }
  var total: UInt64 { value.loadSeqCst() }
}

final class MachineTests: XCTestCase {
  func testGeometryOutsideTheMachineIsRefused() {
    XCTAssertNil(HostedMachine(cpuCount: 0))
    XCTAssertNil(HostedMachine(cpuCount: HostedMachine.maximumCPUCount + 1))
    XCTAssertNil(HostedMachine(cpuCount: 1, lineCount: HostedMachine.maximumLineCount + 1))
    XCTAssertNotNil(HostedMachine(cpuCount: HostedMachine.maximumCPUCount, lineCount: HostedMachine.maximumLineCount))
  }

  func testACPUIsExecutedByOneThreadAtATime() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertNil(machine.currentCPU)
    XCTAssertTrue(machine.enter(cpu: 1))
    XCTAssertEqual(machine.currentCPU, 1)
    XCTAssertTrue(machine.isOnline(1))
    XCTAssertFalse(machine.enter(cpu: 0), "a thread executes for one CPU")
    XCTAssertNil(machine.start(cpu: 1) {}, "an online CPU cannot be entered twice")
    XCTAssertFalse(machine.enter(cpu: 2))
    machine.leave()
    XCTAssertNil(machine.currentCPU)
    XCTAssertFalse(machine.isOnline(1))
    let seen = Recorder<Int?>()
    let thread = try XCTUnwrap(machine.start(cpu: 1) { seen.append(machine.currentCPU) })
    thread.join()
    XCTAssertEqual(seen.values, [1])
  }

  func testConcurrentJoinsBothWaitForTheCPUBody() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let release = Flag()
    let firstStarted = Flag()
    let secondStarted = Flag()
    let firstReturned = Flag()
    let secondReturned = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      while !release.isSet { usleep(100) }
    })
    Thread.detachNewThread {
      firstStarted.set()
      thread.join()
      firstReturned.set()
    }
    while !firstStarted.isSet { usleep(100) }
    usleep(10_000)
    Thread.detachNewThread {
      secondStarted.set()
      thread.join()
      secondReturned.set()
    }
    while !secondStarted.isSet { usleep(100) }
    usleep(10_000)
    XCTAssertFalse(firstReturned.isSet)
    XCTAssertFalse(secondReturned.isSet)
    release.set()
    let deadline = hostMonotonicNanos() + 2_000_000_000
    while (!firstReturned.isSet || !secondReturned.isSet) && hostMonotonicNanos() < deadline {
      usleep(100)
    }
    XCTAssertTrue(firstReturned.isSet && secondReturned.isSet)
  }

  func testPerCPUBaseIsPerCPUAndValidated() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertFalse(machine.installPerCPUBase(0x1000), "no CPU")
    let bases = Recorder<UInt>()
    let other = try XCTUnwrap(machine.start(cpu: 1) {
      XCTAssertTrue(machine.installPerCPUBase(0x2000))
      bases.append(machine.perCPUBase())
    })
    other.join()
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.perCPUBase(), 0)
      XCTAssertFalse(machine.installPerCPUBase(0))
      XCTAssertFalse(machine.installPerCPUBase(0x1008))
      XCTAssertTrue(machine.installPerCPUBase(0x1000))
      XCTAssertEqual(machine.perCPUBase(), 0x1000)
    }
    XCTAssertEqual(bases.values, [0x2000])
    machine.run(cpu: 0) { XCTAssertEqual(machine.perCPUBase(), 0, "a fresh CPU has no base") }
  }

  func testMaskNestsAndUnmaskingDelivers() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.interruptsMasked, "a CPU starts masked")
      machine.restoreInterrupts(0)
      let outer = machine.maskInterrupts()
      let inner = machine.maskInterrupts()
      machine.sendReschedule(to: 0)
      machine.pollInterrupts()
      machine.restoreInterrupts(inner)
      XCTAssertEqual(seen.count, 0, "inner restore keeps the outer mask")
      machine.restoreInterrupts(outer)
      XCTAssertEqual(seen.values.map(\.source), [.reschedule])
      XCTAssertFalse(machine.interruptsMasked)
    }
  }

  func testHandlerRunsMaskedAndInterruptsDoNotNest() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 2))
    let order = Recorder<String>()
    machine.setInterruptHandler { interrupt in
      XCTAssertTrue(machine.interruptsMasked)
      order.append("begin \(interrupt.source)")
      if interrupt.source == .line(0) {
        machine.raiseLine(1)
        machine.pollInterrupts()
      }
      order.append("end \(interrupt.source)")
    }
    machine.enableLine(0, target: 0)
    machine.enableLine(1, target: 0)
    machine.run(cpu: 0) {
      machine.raiseLine(0)
      machine.restoreInterrupts(0)
    }
    XCTAssertEqual(order.values, ["begin line(0)", "end line(0)", "begin line(1)", "end line(1)"])
  }

  func testMaskTokenWorksOnAThreadWithoutACPU() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertFalse(machine.interruptsMasked)
    let outer = machine.maskInterrupts()
    let inner = machine.maskInterrupts()
    machine.restoreInterrupts(inner)
    XCTAssertTrue(machine.interruptsMasked)
    machine.restoreInterrupts(outer)
    XCTAssertFalse(machine.interruptsMasked)
  }

  func testInterruptLockFromKCoreMasksDelivery() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let seen = Flag()
    machine.setInterruptHandler { _ in seen.add() }
    let mask = HostedInterruptMask(machine: machine)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      let token = mask.maskInterrupts()
      machine.sendReschedule(to: 0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.total, 0)
      mask.restoreInterrupts(token)
      XCTAssertEqual(seen.total, 1)
    }
  }

  // MARK: Lines

  func testLineIsMaskedUntilCompletedAndLatchesOnce() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 4))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    XCTAssertTrue(machine.enableLine(3, target: 0))
    XCTAssertFalse(machine.enableLine(4, target: 0))
    XCTAssertFalse(machine.enableLine(3, target: 1))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.raiseLine(3)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1)
      XCTAssertTrue(machine.lineInService(3))
      machine.raiseLine(3)
      machine.raiseLine(3)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1, "masked until completion")
      let first = seen.values[0]
      XCTAssertFalse(machine.completeLine(3, sequence: first.sequence &+ 1), "another delivery's completion")
      XCTAssertTrue(machine.completeLine(3, sequence: first.sequence))
      XCTAssertFalse(machine.completeLine(3, sequence: first.sequence), "completed once")
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2, "edges while masked collapse into one")
      let second = seen.values[1]
      XCTAssertNotEqual(first.sequence, second.sequence)
      XCTAssertFalse(machine.completeLine(3, sequence: first.sequence), "a stale completion does not unmask")
      XCTAssertTrue(machine.lineInService(3))
      XCTAssertTrue(machine.completeLine(3, sequence: second.sequence))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2)
    }
  }

  func testLevelLineRedeliversWhileAsserted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 1))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.enableLine(0, target: 0, trigger: .level)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.setLineLevel(0, asserted: true)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1)
      XCTAssertTrue(machine.completeLine(0, sequence: seen.values[0].sequence))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2, "still asserted")
      machine.setLineLevel(0, asserted: false)
      XCTAssertTrue(machine.completeLine(0, sequence: seen.values[1].sequence))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2)
    }
  }

  func testDisabledLineLatchesAndDisablingAPendingLineIsSpurious() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 2))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.raiseLine(0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0)
      machine.enableLine(0, target: 0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.map(\.source), [.line(0)])

      machine.enableLine(1, target: 0)
      let token = machine.maskInterrupts()
      machine.raiseLine(1)
      machine.disableLine(1)
      let before = machine.spuriousInterruptCount
      machine.restoreInterrupts(token)
      XCTAssertEqual(seen.count, 1)
      XCTAssertEqual(machine.spuriousInterruptCount, before + 1)
    }
  }

  func testLinesAreRoutedToTheirTargetCPU() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3, lineCount: 3))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    let done = Flag()
    var threads: [HostedCPUThread] = []
    for cpu in 0..<3 {
      machine.enableLine(cpu, target: cpu)
      threads.append(try XCTUnwrap(machine.start(cpu: cpu) {
        machine.restoreInterrupts(0)
        while !done.isSet { machine.waitForInterrupt() }
      }))
    }
    for line in 0..<3 { machine.raiseLine(line) }
    while seen.count < 3 { usleep(200) }
    done.set()
    for cpu in 0..<3 { machine.sendReschedule(to: cpu) }
    threads.forEach { $0.join() }
    for interrupt in seen.values {
      if case .line(let line) = interrupt.source { XCTAssertEqual(line, interrupt.cpu) }
    }
  }

  func testNonMaskableLineIsDeliveredWhileMaskedButNotNested() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 2))
    let order = Recorder<String>()
    machine.setInterruptHandler { interrupt in
      order.append("begin \(interrupt.source) \(interrupt.nonMaskable)")
      if interrupt.source == .line(0), let _ = Optional(()) {
        if order.count == 1 {
          XCTAssertTrue(machine.completeLine(0, sequence: interrupt.sequence))
          machine.raiseLine(0)
          machine.pollInterrupts()
        }
      }
      order.append("end \(interrupt.source)")
    }
    machine.enableLine(0, target: 0, lineClass: .nonMaskable)
    machine.enableLine(1, target: 0)
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.interruptsMasked)
      machine.raiseLine(1)
      machine.raiseLine(0)
      machine.pollInterrupts()
      XCTAssertTrue(machine.interruptsMasked)
    }
    XCTAssertEqual(
      order.values,
      ["begin line(0) true", "end line(0)", "begin line(0) true", "end line(0)"],
      "the ordinary line stays pending and the watchdog class does not nest")
  }

  // MARK: Counter and comparator

  func testCounterNeverGoesBackwards() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var last = machine.counter()
    for _ in 0..<10_000 {
      let now = machine.counter()
      XCTAssertGreaterThanOrEqual(now, last)
      last = now
    }
    XCTAssertFalse(machine.advanceCounter(by: 1), "the host counter is not settable")
    var source = HostedCounterSource(machine: machine)
    XCTAssertGreaterThanOrEqual(source.sample(), last)
  }

  func testDeadlineFiresWhenTheCounterReachesIt() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 100)))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    XCTAssertFalse(machine.armDeadline(5), "no CPU")
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(machine.armDeadline(150))
      machine.advanceCounter(by: 49)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0)
      machine.advanceCounter(by: 1)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.map(\.source), [.timer])
      machine.advanceCounter(by: 1000)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1, "one shot")

      machine.armDeadline(0)
      let token = machine.maskInterrupts()
      machine.pollInterrupts()
      machine.disarmDeadline()
      machine.restoreInterrupts(token)
      XCTAssertEqual(seen.count, 1, "disarming withdraws a pending timer")
    }
    XCTAssertFalse(machine.advanceCounter(by: .max), "overflow")
  }

  func testWaitForInterruptWakesAtTheDeadline() throws {
    let manual = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let fired = Flag()
    manual.setInterruptHandler { if $0.source == .timer { fired.set() } }
    let waiting = Flag()
    let thread = try XCTUnwrap(manual.start(cpu: 0) {
      manual.restoreInterrupts(0)
      manual.armDeadline(10)
      waiting.set()
      while !fired.isSet { manual.waitForInterrupt() }
    })
    while !waiting.isSet { usleep(100) }
    usleep(2_000)
    XCTAssertFalse(fired.isSet)
    manual.advanceCounter(by: 10)
    thread.join()
    XCTAssertTrue(fired.isSet)

    let host = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let hostFired = Flag()
    host.setInterruptHandler { if $0.source == .timer { hostFired.set() } }
    host.run(cpu: 0) {
      host.restoreInterrupts(0)
      let deadline = host.counter() + host.counterFrequency / 500
      host.armDeadline(deadline)
      while !hostFired.isSet { host.waitForInterrupt() }
      XCTAssertGreaterThanOrEqual(host.counter(), deadline)
    }
  }

  func testMaskedPendingInterruptEndsTheWaitUndelivered() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let seen = Flag()
    machine.setInterruptHandler { _ in seen.add() }
    machine.run(cpu: 0) {
      machine.sendReschedule(to: 0)
      machine.waitForInterrupt()
      XCTAssertEqual(seen.total, 0)
      machine.restoreInterrupts(0)
      XCTAssertEqual(seen.total, 1)
    }
  }

  // MARK: Inter-processor interrupts

  /// Starts CPUs 1..<count idling with interrupts open until `done`.
  private func idlers(_ machine: HostedMachine, done: Flag) throws -> [HostedCPUThread] {
    try (1..<machine.cpuCount).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        machine.restoreInterrupts(0)
        while !done.isSet { machine.waitForInterrupt() }
      })
    }
  }

  private func finish(_ machine: HostedMachine, _ threads: [HostedCPUThread], done: Flag) {
    done.set()
    for cpu in 0..<machine.cpuCount { machine.sendReschedule(to: cpu) }
    threads.forEach { $0.join() }
  }

  func testRescheduleReachesTheTargetAndCoalesces() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    XCTAssertFalse(machine.sendReschedule(to: 2))
    machine.sendReschedule(to: 1)
    machine.sendReschedule(to: 1)
    let thread = try XCTUnwrap(machine.start(cpu: 1) { machine.restoreInterrupts(0) })
    thread.join()
    XCTAssertEqual(seen.values.map(\.cpu), [1], "pending while offline, delivered once")
  }

  func testRemoteCallRunsOnEachOnlineTargetAndWaits() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let done = Flag()
    let threads = try idlers(machine, done: done)
    let ran = Recorder<Int>()
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      let accepted = machine.remoteCallAll(wait: true) { cpu in
        XCTAssertEqual(machine.currentCPU, cpu)
        XCTAssertTrue(machine.interruptsMasked)
        ran.append(cpu)
      }
      XCTAssertEqual(accepted, 4)
      XCTAssertEqual(ran.values.sorted(), [0, 1, 2, 3], "all finished before a waiting call returns")
      XCTAssertFalse(machine.interruptsMasked)
      XCTAssertEqual(machine.remoteCall(on: [2, 2, 9, -1], wait: true) { ran.append($0) }, 1)
      XCTAssertEqual(ran.count, 5)
    }
    finish(machine, threads, done: done)
  }

  func testRemoteCallSkipsOfflineCPUsAndWorksFromOutsideTheMachine() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let ran = Recorder<Int>()
    XCTAssertEqual(machine.remoteCallAll(wait: true) { ran.append($0) }, 0)
    let done = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 2) {
      machine.restoreInterrupts(0)
      while !done.isSet { machine.waitForInterrupt() }
    })
    XCTAssertEqual(machine.remoteCallAll(wait: true) { ran.append($0) }, 1)
    XCTAssertEqual(ran.values, [2])
    finish(machine, [thread], done: done)
  }

  func testCPUsCallingEachOtherDoNotDeadlock() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let total = Flag()
    let rounds = 200
    let threads = try (0..<4).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        // Masked throughout: only the waiting path can service peers.
        for _ in 0..<rounds { machine.remoteCallAll(wait: true) { _ in total.add() } }
        machine.restoreInterrupts(0)
      })
    }
    threads.forEach { $0.join() }
    XCTAssertGreaterThanOrEqual(total.total, UInt64(4 * rounds), "each call ran at least on its sender")
  }

  func testLeavingRunsQueuedRemoteCalls() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let release = Flag()
    let entered = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      entered.set()
      while !release.isSet { usleep(100) }
    })
    while !entered.isSet { usleep(100) }
    let ran = Flag()
    XCTAssertEqual(machine.remoteCall(on: [1], wait: false) { _ in ran.set() }, 1)
    release.set()
    thread.join()
    XCTAssertTrue(ran.isSet)
  }

  func testStopParksOtherCPUsEvenWhenMaskedUntilReleased() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let stops = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { if $0.source == .stop { stops.append($0) } }
    let done = Flag()
    let progress = Flag()
    let threads = try (1..<3).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        // Stays masked: the stop is non-maskable.
        while !done.isSet {
          progress.add()
          machine.pollInterrupts()
        }
      })
    }
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.stopOthers())
      XCTAssertTrue(machine.isStopped(1) && machine.isStopped(2))
      XCTAssertFalse(machine.isOnline(1))
      let frozen = progress.total
      usleep(5_000)
      XCTAssertEqual(progress.total, frozen, "stopped CPUs execute nothing")
      XCTAssertEqual(machine.remoteCallAll(wait: true) { _ in }, 1, "stopped CPUs are skipped")
      XCTAssertFalse(machine.stopOthers(), "one stop at a time")
      XCTAssertTrue(machine.releaseStopped())
      XCTAssertFalse(machine.isStopped(1) || machine.isStopped(2))
      XCTAssertFalse(machine.releaseStopped())
    }
    XCTAssertEqual(stops.values.map(\.cpu).sorted(), [1, 2])
    XCTAssertTrue(stops.values.allSatisfy(\.nonMaskable))
    done.set()
    threads.forEach { $0.join() }
  }

  func testOnlyTheStopperReleases() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let done = Flag()
    let threads = try idlers(machine, done: done)
    XCTAssertTrue(machine.stopOthers())
    XCTAssertTrue(machine.isStopped(1))
    machine.run(cpu: 0) { XCTAssertFalse(machine.releaseStopped()) }
    XCTAssertTrue(machine.releaseStopped())
    finish(machine, threads, done: done)
  }
}
