import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Tarwin as a guest (section 23.7): the hypervisor under the machine, and
/// the paravirtual clock, steal time and hints it offers.
final class GuestPlatformTests: XCTestCase {
  private let limit: UInt64 = 10_000_000_000

  private func guestMachine(
    cpus: Int, lines: Int = 0, start: UInt64 = 1_000, _ hypervisor: HostedHypervisor = HostedHypervisor(signature: "TarwinTarwin")
  ) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: lines, counter: .manual(start: start)))
    XCTAssertTrue(machine.installHypervisor(hypervisor))
    return machine
  }

  /// A CPU that works and polls until `done`, with its steal record on.
  private func startWorker(
    _ machine: HostedMachine, cpu: Int, work: Flag, done: Flag, stolen: Flag? = nil
  ) throws -> HostedCPUThread {
    let running = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: cpu) {
      machine.enableStealTime()
      machine.restoreInterrupts(0)
      running.set()
      while !done.isSet {
        work.add()
        machine.pollInterrupts()
      }
      if let stolen { stolen.add(machine.stolenTicks() ?? 0) }
    })
    while !running.isSet { usleep(100) }
    return thread
  }

  private func waitUntil(_ condition: () -> Bool) {
    let end = hostMonotonicNanos() + limit
    while !condition(), hostMonotonicNanos() < end { usleep(100) }
    XCTAssertTrue(condition())
  }

  private func resting(_ machine: HostedMachine, _ cpu: Int) -> Bool {
    machine.cpus[cpu].monitor.withLock { machine.cpus[cpu].resting }
  }

  func testBareMetalHasNoHypervisorAndNoParavirtualInterface() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    XCTAssertNil(machine.hypervisor)
    XCTAssertNil(machine.isPreempted(cpu: 1))
    machine.run(cpu: 0) {
      XCTAssertFalse(machine.enableStealTime())
      XCTAssertNil(machine.stolenTicks())
      XCTAssertNil(machine.readParavirtualClock())
      XCTAssertFalse(machine.yieldToHypervisor(toward: 1))
      XCTAssertFalse(machine.kick(cpu: 1))
      XCTAssertFalse(machine.hypervisorPreempt(cpu: 0), "nothing preempts a CPU on bare metal")
      XCTAssertFalse(machine.pauseGuest())
    }
  }

  func testAHypervisorIsDetectedWithTheFacilitiesItOffers() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    XCTAssertFalse(machine.installHypervisor(HostedHypervisor(signature: "")))
    XCTAssertFalse(machine.installHypervisor(HostedHypervisor(signature: "ThirteenBytes")))
    XCTAssertFalse(machine.installHypervisor(HostedHypervisor(signature: "héllo")))
    XCTAssertNil(machine.hypervisor)

    let described = HostedHypervisor(signature: "KVMKVMKVM", features: [.stealTime])
    XCTAssertTrue(machine.installHypervisor(described))
    XCTAssertEqual(machine.hypervisor, described)
    machine.run(cpu: 0) {
      XCTAssertFalse(
        machine.installHypervisor(nil), "the platform does not change under a running CPU")
      XCTAssertNil(machine.stolenTicks(), "a CPU's record is absent until it enables it")
      XCTAssertTrue(machine.enableStealTime())
      XCTAssertEqual(machine.stolenTicks(), 0)
      XCTAssertEqual(machine.isPreempted(cpu: 0), false)
      XCTAssertNil(machine.readParavirtualClock(), "a facility not offered is absent")
      XCTAssertFalse(machine.yieldToHypervisor())
      XCTAssertFalse(machine.kick(cpu: 1))
    }
    machine.run(cpu: 0) {
      XCTAssertNil(machine.stolenTicks(), "each time a CPU comes online it enables its own record")
    }
    XCTAssertTrue(machine.installHypervisor(nil))
    XCTAssertNil(machine.hypervisor)
  }

  func testAPreemptedCPUExecutesNothingAndTheTimeIsStolen() throws {
    let machine = try guestMachine(cpus: 2, lines: 1)
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { interrupt in
      seen.append(interrupt)
      if case .line(let line) = interrupt.source { _ = machine.completeLine(line, sequence: interrupt.sequence) }
    }
    XCTAssertTrue(machine.enableLine(0, target: 1, lineClass: .nonMaskable))
    let work = Flag()
    let done = Flag()
    let read = Flag()
    let thread = try startWorker(machine, cpu: 1, work: work, done: done, stolen: read)

    XCTAssertFalse(machine.hypervisorPreempt(cpu: 0), "an offline CPU is not scheduled at all")
    XCTAssertFalse(machine.hypervisorSchedule(cpu: 1))
    XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
    XCTAssertFalse(machine.hypervisorPreempt(cpu: 1))
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: limit))
    XCTAssertEqual(machine.isPreempted(cpu: 1), true)

    let before = work.total
    XCTAssertEqual(machine.stolenTicks(cpu: 1), 0, "the unpublished preemption is not guest time yet")
    machine.advanceCounter(by: 500)
    XCTAssertTrue(machine.sendReschedule(to: 1))
    XCTAssertTrue(machine.raiseLine(0))
    usleep(20_000)
    XCTAssertEqual(work.total, before, "a preempted CPU executes nothing")
    XCTAssertEqual(seen.count, 0, "and takes no interrupt, non-maskable ones included")
    XCTAssertEqual(machine.hypervisorStolenTicks(cpu: 1), 500)

    XCTAssertTrue(machine.hypervisorSchedule(cpu: 1))
    XCTAssertEqual(machine.isPreempted(cpu: 1), false)
    waitUntil { seen.count == 2 }
    XCTAssertFalse(machine.isHeldByHypervisor(cpu: 1))
    XCTAssertEqual(machine.stolenTicks(cpu: 1), 500, "and another CPU can read that published record")
    done.set()
    thread.join()
    XCTAssertEqual(read.total, 500, "the CPU's record holds what was stolen once it runs again")
    let sources = seen.values.map(\.source)
    XCTAssertEqual(sources.count, 2)
    XCTAssertTrue(sources.contains(.reschedule))
    XCTAssertTrue(sources.contains(.line(0)))
  }

  func testIdleTimeIsNotStolenUntilTheCPUHasWork() throws {
    let machine = try guestMachine(cpus: 2)
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    let read = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      machine.enableStealTime()
      machine.restoreInterrupts(0)
      while seen.count == 0 { machine.waitForInterrupt() }
      read.add(machine.stolenTicks() ?? 0)
    })
    waitUntil { resting(machine, 1) }

    XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
    machine.advanceCounter(by: 300)
    XCTAssertEqual(machine.hypervisorStolenTicks(cpu: 1), 0, "an idle CPU loses nothing")
    XCTAssertEqual(machine.isPreempted(cpu: 1), false, "and is not a preempted lock holder")

    XCTAssertTrue(machine.sendReschedule(to: 1))
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: limit))
    machine.advanceCounter(by: 200)
    XCTAssertEqual(machine.isPreempted(cpu: 1), true)
    XCTAssertEqual(machine.hypervisorStolenTicks(cpu: 1), 200)
    XCTAssertEqual(seen.count, 0)

    XCTAssertTrue(machine.hypervisorSchedule(cpu: 1))
    thread.join()
    XCTAssertEqual(seen.values.map(\.source), [.reschedule])
    XCTAssertEqual(read.total, 200)
  }

  func testAnIdleCPUsTimerMakesItRunnableWhenItIsDue() throws {
    let machine = try guestMachine(cpus: 2)
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    let read = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      machine.enableStealTime()
      machine.restoreInterrupts(0)
      machine.armDeadline(1_100)
      while seen.count == 0 { machine.waitForInterrupt() }
      read.add(machine.stolenTicks() ?? 0)
    })
    waitUntil { resting(machine, 1) }
    XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
    machine.advanceCounter(by: 400)
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: limit))
    XCTAssertEqual(machine.hypervisorStolenTicks(cpu: 1), 300, "stolen from the deadline on")
    XCTAssertEqual(seen.count, 0)
    XCTAssertTrue(machine.hypervisorSchedule(cpu: 1))
    thread.join()
    XCTAssertEqual(seen.values.map(\.source), [.timer])
    XCTAssertEqual(read.total, 300)
  }

  func testAPauseStopsEveryCPUAndTheClockAndStealsNothing() throws {
    let machine = try guestMachine(cpus: 3)
    let work = Flag()
    let done = Flag()
    let threads = try [1, 2].map { try startWorker(machine, cpu: $0, work: work, done: done) }

    machine.advanceCounter(by: 100)
    XCTAssertTrue(machine.hypervisorPreempt(cpu: 2))
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 2, withinHostNanos: limit))
    machine.advanceCounter(by: 100)
    XCTAssertTrue(machine.pauseGuest())
    XCTAssertFalse(machine.pauseGuest())
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: limit))
    let before = work.total
    machine.advanceCounter(by: 5_000)
    usleep(20_000)
    XCTAssertEqual(work.total, before, "a paused machine executes nothing")
    XCTAssertEqual(machine.guestPauseCount, 0)
    XCTAssertTrue(machine.resumeGuest())
    XCTAssertFalse(machine.resumeGuest())
    XCTAssertEqual(machine.guestPauseCount, 1)
    waitUntil { work.total > before }
    XCTAssertTrue(machine.isHeldByHypervisor(cpu: 2), "a preempted CPU stays preempted")
    machine.advanceCounter(by: 50)
    XCTAssertTrue(machine.hypervisorSchedule(cpu: 2))
    XCTAssertEqual(machine.hypervisorStolenTicks(cpu: 2), 150, "the pause is not stolen time")
    XCTAssertEqual(machine.hypervisorStolenTicks(cpu: 1), 0)

    machine.run(cpu: 0) {
      XCTAssertEqual(machine.counter(), 6_250, "the counter counted through the pause")
      let clock = machine.readParavirtualClock()
      XCTAssertEqual(clock?.nanoseconds(atCounter: machine.counter()), 1_250)
      XCTAssertEqual(clock?.guestWasPaused, true)
      XCTAssertTrue(machine.acknowledgeGuestPause())
      XCTAssertFalse(machine.acknowledgeGuestPause())
      XCTAssertEqual(machine.readParavirtualClock()?.guestWasPaused, false)
      machine.advanceCounter(by: 10)
      XCTAssertEqual(
        machine.readParavirtualClock()?.nanoseconds(atCounter: machine.counter()), 1_260)
    }
    done.set()
    threads.forEach { $0.join() }
  }

  func testGuestTimeStartsWithTheCounterAndNeverGoesBack() throws {
    let machine = try guestMachine(cpus: 1, start: 40)
    machine.run(cpu: 0) {
      let first = machine.readParavirtualClock()
      XCTAssertEqual(first?.guestWasPaused, false)
      XCTAssertEqual(first?.nanoseconds(atCounter: machine.counter()), 40)
    }
    var last: UInt64 = 40
    for round in 0..<20 {
      XCTAssertTrue(machine.pauseGuest())
      machine.advanceCounter(by: UInt64(round) * 7)
      XCTAssertTrue(machine.resumeGuest())
      machine.advanceCounter(by: 3)
      // The CPU comes online with the machine running again.
      machine.run(cpu: 0) {
        let now = machine.readParavirtualClock()!.nanoseconds(atCounter: machine.counter())
        XCTAssertEqual(now, last + 3)
        last = now
      }
    }
  }

  func testTheWatchdogStandsStillWhileTheMachineIsPaused() throws {
    let machine = try guestMachine(cpus: 1)
    XCTAssertTrue(machine.startWatchdog(timeout: 1_000))
    machine.advanceCounter(by: 400)
    XCTAssertTrue(machine.pauseGuest())
    machine.advanceCounter(by: 50_000)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    XCTAssertEqual(machine.watchdogRemaining, 600)
    XCTAssertTrue(machine.serviceWatchdog(), "serviced by a CPU that had not stopped yet")
    XCTAssertEqual(machine.watchdogRemaining, 1_000)
    XCTAssertTrue(machine.resumeGuest())
    XCTAssertEqual(machine.watchdogRemaining, 1_000)
    machine.advanceCounter(by: 999)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(machine.watchdogResetCount, 1, "it counts guest time, and that ran out")
  }

  func testAKickEndsAWaitAndIsNotLostBeforeIt() throws {
    let machine = try guestMachine(cpus: 2)
    let woke = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      // Masked: no interrupt is delivered, only the kick ends the wait.
      machine.waitForKick()
      woke.add()
      machine.waitForKick()
      woke.add()
    })
    waitUntil { resting(machine, 1) }
    XCTAssertEqual(woke.total, 0)
    machine.run(cpu: 0) {
      XCTAssertFalse(machine.kick(cpu: 2))
      XCTAssertTrue(machine.kick(cpu: 1))
    }
    waitUntil { woke.total == 1 }
    waitUntil { resting(machine, 1) }
    machine.run(cpu: 0) { XCTAssertTrue(machine.kick(cpu: 1)) }
    thread.join()
    XCTAssertEqual(woke.total, 2)
    XCTAssertEqual(machine.kickCount, 2)

    machine.run(cpu: 0) {
      XCTAssertTrue(machine.kick(cpu: 0))
      machine.waitForKick()  // Returns: the kick came first.
      machine.sendReschedule(to: 0)
      machine.waitForKick()  // Returns: an interrupt is pending, though masked.
    }
  }

  func testADirectedYieldRunsThePreemptedHolderWhenTheHypervisorHonoursIt() throws {
    for honours in [true, false] {
      let machine = try guestMachine(
        cpus: 2, HostedHypervisor(signature: "Tarwin", honoursDirectedYield: honours))
      let work = Flag()
      let done = Flag()
      let thread = try startWorker(machine, cpu: 1, work: work, done: done)
      XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
      XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: limit))
      let before = work.total
      machine.run(cpu: 0) {
        XCTAssertEqual(machine.isPreempted(cpu: 1), true)
        XCTAssertFalse(machine.yieldToHypervisor(toward: 0), "a CPU does not yield to itself")
        XCTAssertFalse(machine.yieldToHypervisor(toward: 2))
        XCTAssertTrue(machine.yieldToHypervisor())
        XCTAssertEqual(machine.isPreempted(cpu: 1), true, "an undirected yield names nobody")
        XCTAssertTrue(machine.yieldToHypervisor(toward: 1))
        XCTAssertEqual(machine.isPreempted(cpu: 1), !honours)
      }
      XCTAssertEqual(machine.yieldHintCount, 2)
      if honours {
        waitUntil { work.total > before }
      } else {
        usleep(20_000)
        XCTAssertEqual(work.total, before)
        XCTAssertTrue(machine.hypervisorSchedule(cpu: 1))
      }
      done.set()
      thread.join()
    }
  }

  func testAResetReachesACPUTheHypervisorHolds() throws {
    let machine = try guestMachine(cpus: 2)
    let work = Flag()
    let done = Flag()
    let thread = try startWorker(machine, cpu: 1, work: work, done: done)
    XCTAssertTrue(machine.pauseGuest())
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: limit))
    done.set()
    XCTAssertTrue(machine.reset(.warm))
    waitUntil { machine.isStopped(1) }
    XCTAssertFalse(machine.isHeldByHypervisor(cpu: 1), "the reset halted it, paused or not")
    XCTAssertTrue(machine.powerOff())
    thread.join()
    XCTAssertTrue(machine.isReset)
    XCTAssertFalse(machine.hypervisorPreempt(cpu: 1))
  }
}
