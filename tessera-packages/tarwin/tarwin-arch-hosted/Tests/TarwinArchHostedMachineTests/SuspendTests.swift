import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `SuspendPlatform` in tarwin-power that take none of its
/// types, restated so the port proves the shape without importing it.
protocol SuspendHardwareShape {
  mutating func bootNow() -> UInt64
  mutating func prepareMemorySelfRefresh() -> Bool
  mutating func finishMemorySelfRefresh()
  mutating func resumeSecondaryCPUs()
}

extension HostedSuspendHardware: SuspendHardwareShape {}

final class SuspendTests: XCTestCase {
  /// Starts `cpus` as busy CPUs that count their iterations until `done`.
  private func startWorkers(
    _ machine: HostedMachine, cpus: [Int], work: Flag, done: Flag, masked: Set<Int> = []
  ) throws -> [HostedCPUThread] {
    let running = Flag()
    let threads = try cpus.map { index in
      try XCTUnwrap(machine.start(cpu: index) {
        if !masked.contains(index) { machine.restoreInterrupts(0) }
        running.add()
        while !done.isSet {
          work.add()
          machine.pollInterrupts()
        }
      })
    }
    while running.total < UInt64(cpus.count) { usleep(100) }
    return threads
  }

  func testParkedCPUsExecuteNothingUntilTheyAreResumed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    let work = Flag()
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1, 2], work: work, done: done)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.suspendPhase, .running)
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 5_000_000_000))
      XCTAssertEqual(machine.suspendPhase, .secondariesParked)
      XCTAssertEqual(machine.parkedCPUCount, 2)
      XCTAssertTrue(machine.isParked(1) && machine.isParked(2))
      XCTAssertFalse(machine.isParked(0))
      XCTAssertFalse(machine.parkSecondaryCPUs(withinHostNanos: 1), "one suspend at a time")

      let before = work.total
      machine.sendReschedule(to: 1)
      let ran = Flag()
      XCTAssertEqual(machine.remoteCallAll(wait: true) { _ in ran.add() }, 1, "parked CPUs are skipped")
      usleep(20_000)
      XCTAssertEqual(work.total, before, "a parked CPU executes nothing")
      XCTAssertEqual(ran.total, 1)
      XCTAssertFalse(seen.values.contains { $0.source == .reschedule }, "and takes no interrupt")

      XCTAssertTrue(machine.resumeSecondaryCPUs())
      XCTAssertEqual(machine.parkedCPUCount, 0)
      XCTAssertEqual(machine.suspendPhase, .running)
      XCTAssertFalse(machine.resumeSecondaryCPUs(), "nothing left to resume")
      while work.total == before { usleep(100) }
      while !seen.values.contains(where: { $0.source == .reschedule }) { usleep(100) }
    }
    done.set()
    threads.forEach { $0.join() }
    let parks = seen.values.filter { $0.source == .park }.map(\.cpu).sorted()
    XCTAssertEqual(parks, [1, 2], "each CPU is told once before it parks")
    XCTAssertEqual(seen.values.filter { $0.source == .reschedule }.map(\.cpu), [1])
  }

  func testACPUThatNeverUnmasksFailsTheParkAndLeavesEveryCPURunning() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let parks = Flag()
    machine.setInterruptHandler { if $0.source == .park { parks.add() } }
    let work = Flag()
    let done = Flag()
    let unmask = Flag()
    let open = try startWorkers(machine, cpus: [1], work: work, done: done)
    let masked = try XCTUnwrap(machine.start(cpu: 2) {
      while !unmask.isSet { machine.pollInterrupts() }
      machine.restoreInterrupts(0)
      while !done.isSet { machine.pollInterrupts() }
    })
    machine.run(cpu: 0) {
      XCTAssertFalse(machine.parkSecondaryCPUs(withinHostNanos: 30_000_000))
      XCTAssertEqual(machine.suspendPhase, .running)
      XCTAssertEqual(machine.parkedCPUCount, 0)
      let before = work.total
      while work.total == before { usleep(100) }
      XCTAssertFalse(machine.enterMemorySelfRefresh(), "no suspend is in progress")
    }
    let taken = parks.total
    unmask.set()
    usleep(10_000)
    XCTAssertEqual(parks.total, taken, "the request that was given up is not taken later")
    XCTAssertFalse(machine.isParked(2))
    done.set()
    open.forEach { $0.join() }
    masked.join()
  }

  func testMemorySelfRefreshIsEnteredOnlyWithEveryOtherCPUParkedAndHoldsThemThere() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let work = Flag()
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1], work: work, done: done)
    machine.run(cpu: 0) {
      XCTAssertFalse(machine.enterMemorySelfRefresh(), "the other CPUs still run")
      XCTAssertFalse(machine.exitMemorySelfRefresh())
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 5_000_000_000))

      // A CPU brought online after the park still runs: memory is not quiet.
      let leave = Flag()
      let late = machine.start(cpu: 2) { while !leave.isSet { usleep(100) } }
      XCTAssertNotNil(late)
      while !machine.isOnline(2) { usleep(100) }
      XCTAssertFalse(machine.enterMemorySelfRefresh())
      XCTAssertEqual(machine.suspendPhase, .secondariesParked)
      leave.set()
      late?.join()

      XCTAssertTrue(machine.enterMemorySelfRefresh())
      XCTAssertEqual(machine.suspendPhase, .selfRefresh)
      XCTAssertFalse(machine.enterMemorySelfRefresh())
      XCTAssertNil(machine.start(cpu: 2) {}, "no CPU comes online on memory in self-refresh")
      XCTAssertFalse(machine.resumeSecondaryCPUs(), "nor does a parked one resume")
      XCTAssertTrue(machine.isParked(1))
      XCTAssertTrue(machine.exitMemorySelfRefresh())
      XCTAssertTrue(machine.resumeSecondaryCPUs())
    }
    XCTAssertNotNil(machine.start(cpu: 2) {}.map { $0.join() }, "out of self-refresh a CPU comes online")
    done.set()
    threads.forEach { $0.join() }
  }

  func testOnlyTheSuspendingCPUResumesOrEndsSelfRefresh() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1], work: Flag(), done: done)
    XCTAssertFalse(machine.parkSecondaryCPUs(withinHostNanos: 1_000_000), "a host thread is no CPU")
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 5_000_000_000))
      XCTAssertTrue(machine.enterMemorySelfRefresh())
      XCTAssertTrue(machine.exitMemorySelfRefresh())
    }
    // CPU 0 went offline in the middle of its suspend: that ends it.
    XCTAssertEqual(machine.suspendPhase, .running)
    XCTAssertFalse(machine.isParked(1))
    machine.run(cpu: 2) {
      XCTAssertFalse(machine.resumeSecondaryCPUs())
      XCTAssertFalse(machine.exitMemorySelfRefresh())
    }
    done.set()
    threads.forEach { $0.join() }
  }

  func testOnlyWakeSourcesEndASuspendedIdle() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 2, messageVectorCount: 2, counter: .manual(start: 0)))
    let seen = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { interrupt in
      seen.append(interrupt.source)
      if case .line(let line) = interrupt.source { _ = machine.completeLine(line, sequence: interrupt.sequence) }
    }
    let vectors = try XCTUnwrap(machine.allocateMessageVectors(slot: 7, count: 2, target: 0))
    XCTAssertTrue(machine.enableLine(0, target: 0))
    XCTAssertTrue(machine.enableLine(1, target: 0))
    XCTAssertTrue(machine.setWakeCapable(1, true))
    XCTAssertTrue(machine.setWakeCapable(vectors[1], true))
    XCTAssertFalse(machine.setWakeCapable(99, true))
    XCTAssertTrue(machine.isWakeCapable(1) && !machine.isWakeCapable(0))

    let returned = Flag()
    let ready = Flag()
    let idle = try XCTUnwrap(machine.start(cpu: 0) {
      // Masked, as the suspending CPU is between its last check and the
      // idle: what arrives early stays pending instead of being taken.
      machine.armDeadline(100)
      ready.add()
      machine.waitForWake()
      returned.add()
      machine.restoreInterrupts(0)
      _ = machine.maskInterrupts()
      ready.add()
      machine.waitForWake()
      returned.add()
      machine.restoreInterrupts(0)
    })
    while ready.total < 1 { usleep(100) }
    // None of these is a wake source: a plain line, a plain message vector
    // and the CPU's own comparator.
    machine.raiseLine(0)
    machine.signalMessage(from: 7, vector: vectors[0])
    machine.advanceCounter(by: 200)
    usleep(30_000)
    XCTAssertEqual(returned.total, 0)
    XCTAssertEqual(seen.count, 0, "nothing is delivered to a CPU in its suspended idle")
    machine.raiseLine(1)
    while returned.total < 1 { usleep(100) }
    // What stayed pending is delivered with the wake.
    XCTAssertEqual(Set(seen.values.map { "\($0)" }), ["timer", "line(0)", "line(1)", "line(\(vectors[0]))"])
    while ready.total < 2 { usleep(100) }
    machine.signalMessage(from: 7, vector: vectors[1])
    while returned.total < 2 { usleep(100) }
    idle.join()
    XCTAssertEqual(seen.values.last, .line(vectors[1]))

    // A released vector's mark does not pass to its next holder.
    XCTAssertTrue(machine.releaseMessageVectors(slot: 7, vectors))
    let again = try XCTUnwrap(machine.allocateMessageVectors(slot: 8, count: 2, target: 0))
    XCTAssertFalse(again.contains { machine.isWakeCapable($0) })
  }

  func testALineMarkedWakeCapableWhilePendingEndsTheIdle() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 1))
    XCTAssertTrue(machine.enableLine(0, target: 0))
    let returned = Flag()
    let idle = try XCTUnwrap(machine.start(cpu: 0) {
      machine.waitForWake()
      returned.add()
    })
    machine.raiseLine(0)
    usleep(20_000)
    XCTAssertEqual(returned.total, 0)
    XCTAssertTrue(machine.setWakeCapable(0, true))
    idle.join()
    XCTAssertEqual(returned.total, 1)
  }

  func testTheWakeAlarmFiresAtItsDeadlineOnItsTargetAndNotOnceCancelled() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    XCTAssertFalse(machine.armWakeAlarm(0, target: 2))
    XCTAssertTrue(machine.armWakeAlarm(5_000, target: 1))
    // Rearming moves the one alarm to another CPU and deadline.
    XCTAssertTrue(machine.armWakeAlarm(2_000, target: 0))
    let returned = Flag()
    let idle = try XCTUnwrap(machine.start(cpu: 0) {
      machine.waitForWake()
      returned.add()
      machine.restoreInterrupts(0)
    })
    machine.advanceCounter(by: 999)
    usleep(20_000)
    XCTAssertEqual(returned.total, 0, "one tick short of the deadline")
    machine.advanceCounter(by: 1)
    idle.join()
    XCTAssertEqual(seen.values.map(\.source), [.wakeAlarm])
    XCTAssertEqual(seen.values.map(\.cpu), [0])

    machine.advanceCounter(by: 10_000)
    machine.run(cpu: 1) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.count, 1, "the alarm left CPU 1 when it was rearmed")

    // Cancelled after it became pending on a masked CPU: withdrawn.
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.armWakeAlarm(machine.counter(), target: 0))
      machine.waitForWake()
      machine.cancelWakeAlarm()
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.count, 1)
  }

  func testAKickLeftBeforeTheIdleEndsItAndIsConsumed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertFalse(machine.kickWake(1))
    XCTAssertTrue(machine.kickWake(0))
    let returned = Flag()
    let idle = try XCTUnwrap(machine.start(cpu: 0) {
      machine.waitForWake()
      returned.add()
      machine.waitForWake()
      returned.add()
    })
    while returned.total < 1 { usleep(100) }
    usleep(20_000)
    XCTAssertEqual(returned.total, 1, "one idle consumes the kick")
    XCTAssertTrue(machine.kickWake(0))
    idle.join()
  }

  func testAParkedCPUTakesAStopAndAResetHaltsIt() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1, 2], work: Flag(), done: done)
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 5_000_000_000))
      // A panic's halt reaches a parked CPU.
      XCTAssertTrue(machine.requestStop(excluding: 0))
      while !machine.isStopped(1) || !machine.isStopped(2) { usleep(100) }
      XCTAssertEqual(machine.parkedCPUCount, 0, "a halted CPU is no longer parked")
      XCTAssertTrue(machine.reset())
    }
    done.set()
    XCTAssertTrue(machine.powerOff())
    threads.forEach { $0.join() }
  }

  func testAResetEndsTheSuspendingCPUsIdle() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1], work: Flag(), done: done)
    let idle = try XCTUnwrap(machine.start(cpu: 0) {
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 5_000_000_000))
      machine.waitForWake()
    })
    while machine.parkedCPUCount < 1 { usleep(100) }
    usleep(5_000)
    // The watchdog expiring is a reset no CPU asked for.
    XCTAssertTrue(machine.startWatchdog(timeout: 100))
    machine.advanceCounter(by: 200)
    XCTAssertEqual(machine.watchdogResetCount, 1)
    XCTAssertTrue(machine.isReset)
    done.set()
    XCTAssertTrue(machine.powerOff())
    idle.join()
    threads.forEach { $0.join() }
  }

  func testACompleteSuspendCycleThroughTheHardwareHalf() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, lineCount: 1))
    let armed = Flag()
    let causes = Recorder<HostedInterruptSource>()
    machine.setInterruptHandler { interrupt in
      // The wake source's handler is what signals the gate.
      if interrupt.source == .wakeAlarm { armed.add() }
      if interrupt.source != .park { causes.append(interrupt.source) }
    }
    let work = Flag()
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1, 2, 3], work: work, done: done)
    try machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      var hardware = HostedSuspendHardware(machine: machine, parkBound: 5_000_000_000)
      let began = hardware.bootNow()
      let wake = began + 20_000_000
      XCTAssertTrue(hardware.parkSecondaryCPUs())
      XCTAssertTrue(hardware.prepareMemorySelfRefresh())
      let before = work.total
      hardware.parkBootCPU(wakeAt: wake) { armed.total == 0 }
      XCTAssertGreaterThanOrEqual(hardware.bootNow(), wake, "the Boot clock counted through the idle")
      XCTAssertEqual(work.total, before, "nothing ran while the machine was suspended")
      XCTAssertEqual(causes.values, [.wakeAlarm])
      hardware.finishMemorySelfRefresh()
      hardware.resumeSecondaryCPUs()
      XCTAssertEqual(machine.suspendPhase, .running)
      while work.total == before { usleep(100) }

      // A gate that is no longer armed: no idle at all, and a second
      // cycle works like the first.
      XCTAssertTrue(hardware.parkSecondaryCPUs())
      XCTAssertTrue(hardware.prepareMemorySelfRefresh())
      hardware.parkBootCPU(wakeAt: nil) { false }
      hardware.finishMemorySelfRefresh()
      hardware.resumeSecondaryCPUs()
      XCTAssertEqual(try XCTUnwrap(machine.parkedCPUCount), 0)
    }
    done.set()
    threads.forEach { $0.join() }
  }

  func testInvalidationsMissedWhileParkedAreMadeUpOnResume() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let space = HostedAddressSpace(machine: machine)
    let page = space.pageBytes
    let memory = try XCTUnwrap(hostAllocatePages(bytes: 2 * page))
    defer { hostReleasePages(memory, bytes: 2 * page) }
    memory.storeBytes(of: 11, as: UInt64.self)
    (memory + page).storeBytes(of: 22, as: UInt64.self)
    let address = UInt(16 * page)
    XCTAssertTrue(space.map(address, host: memory, pageCount: 1, access: [.read]))
    let copy = HostedUserCopy(machine: machine)
    let done = Flag()
    let step = Flag()
    let values = Recorder<UInt64?>()
    let reader = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      machine.activate(space)
      values.append(copy.loadUserWord(from: UInt64(address)))
      step.add()
      while !done.isSet { machine.pollInterrupts() }
      values.append(copy.loadUserWord(from: UInt64(address)))
    })
    while step.total < 1 { usleep(100) }
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 5_000_000_000))
      XCTAssertEqual(space.unmap(address, pageCount: 1), 1)
      XCTAssertTrue(space.map(address, host: memory + page, pageCount: 1, access: [.read]))
      done.set()
      XCTAssertTrue(machine.resumeSecondaryCPUs())
    }
    reader.join()
    XCTAssertEqual(values.values, [11, 22], "the parked CPU's cached translation did not survive")
  }
}
