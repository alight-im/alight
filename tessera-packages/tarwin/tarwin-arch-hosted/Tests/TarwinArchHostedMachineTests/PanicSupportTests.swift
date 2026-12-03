import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `PlatformWatchdog` in tarwin-panic, restated so the port
/// proves the shape without importing the higher layer.
protocol PlatformWatchdogShape {
  var maximumTimeoutNanoseconds: UInt64 { get }
  mutating func start(timeoutNanoseconds: UInt64) -> Bool
  mutating func service() -> Bool
  mutating func stop() -> Bool
}

extension HostedWatchdog: PlatformWatchdogShape {}

final class PanicStopTests: XCTestCase {
  func testARequestedStopWaitsForUnmaskingAndAForcedStopDoesNot() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let stops = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { if $0.source == .stop { stops.append($0) } }
    let done = Flag()
    let running = Flag()
    // CPU 1 runs unmasked, CPU 2 never unmasks.
    let open = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      running.add()
      while !done.isSet { machine.pollInterrupts() }
    })
    let masked = try XCTUnwrap(machine.start(cpu: 2) {
      _ = machine.maskInterrupts()
      running.add()
      while !done.isSet { machine.pollInterrupts() }
    })
    while running.total < 2 { usleep(100) }
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.requestStop(excluding: 0))
      while !machine.isStopped(1) { usleep(100) }
      usleep(5_000)
      XCTAssertFalse(machine.isStopped(2), "a masked CPU does not take the maskable stop")
      XCTAssertFalse(machine.isStopped(0), "the excluded CPU is not stopped")
      XCTAssertTrue(machine.forceStop(2))
      while !machine.isStopped(2) { usleep(100) }
      XCTAssertTrue(machine.forceStop(2), "already stopped")
      XCTAssertFalse(machine.forceStop(0), "never the caller's own CPU")
      XCTAssertFalse(machine.forceStop(7))
      XCTAssertTrue(machine.releaseStopped())
    }
    let seen = stops.values.sorted { $0.cpu < $1.cpu }
    XCTAssertEqual(seen.map(\.cpu), [1, 2], "each CPU stops once")
    XCTAssertEqual(seen.map(\.nonMaskable), [false, true])
    done.set()
    open.join()
    masked.join()
  }

  func testAForcedStopAfterARequestIsOneStop() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let stops = Flag()
    machine.setInterruptHandler { if $0.source == .stop { stops.add() } }
    let done = Flag()
    let rounds = Flag()
    let go = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      while !go.isSet { usleep(100) }
      while !done.isSet {
        machine.pollInterrupts()
        rounds.add()
      }
    })
    machine.run(cpu: 0) {
      // Both are pending before the CPU reaches a delivery point.
      XCTAssertTrue(machine.requestStop(excluding: 0))
      XCTAssertTrue(machine.forceStop(1))
      go.set()
      while !machine.isStopped(1) { usleep(100) }
      XCTAssertTrue(machine.releaseStopped())
      let before = rounds.total
      while rounds.total < before + 100 { usleep(100) }
      XCTAssertFalse(machine.isStopped(1), "the released CPU keeps running")
    }
    XCTAssertEqual(stops.total, 1)
    done.set()
    thread.join()
  }

  func testOnlyTheStopperForcesAndASecondStopperIsRefused() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let done = Flag()
    let attempt = Flag()
    let outcome = Recorder<Bool>()
    let other = try XCTUnwrap(machine.start(cpu: 1) {
      _ = machine.maskInterrupts()
      while !attempt.isSet { usleep(100) }
      outcome.append(machine.requestStop(excluding: 1))
      outcome.append(machine.forceStop(0))
      outcome.append(machine.stopOthers())
      while !done.isSet { machine.pollInterrupts() }
    })
    machine.run(cpu: 0) {
      XCTAssertFalse(machine.forceStop(1), "no stop is in progress")
      XCTAssertTrue(machine.requestStop(excluding: 0))
      XCTAssertTrue(machine.requestStop(excluding: 0), "the stopper may ask again")
      attempt.set()
      while outcome.count < 3 { usleep(100) }
      XCTAssertEqual(outcome.values, [false, false, false])
      machine.pollInterrupts()
      XCTAssertFalse(machine.isStopped(0))
      XCTAssertTrue(machine.releaseStopped())
      XCTAssertTrue(machine.stopOthers(), "the stop is free again")
      XCTAssertTrue(machine.releaseStopped())
    }
    done.set()
    other.join()
  }

  func testAReleaseWithdrawsAStopThatWasNeverTaken() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let stops = Flag()
    machine.setInterruptHandler { if $0.source == .stop { stops.add() } }
    let masked = Flag()
    let released = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      let token = machine.maskInterrupts()
      masked.set()
      while !released.isSet { usleep(100) }
      machine.restoreInterrupts(token)
      machine.pollInterrupts()
    })
    while !masked.isSet { usleep(100) }
    XCTAssertTrue(machine.requestStop(excluding: -1))
    XCTAssertTrue(machine.releaseStopped())
    released.set()
    thread.join()
    XCTAssertEqual(stops.total, 0)
  }
}

final class WatchdogTests: XCTestCase {
  private func arm<W: PlatformWatchdogShape>(_ watchdog: inout W, _ timeout: UInt64) -> Bool {
    watchdog.start(timeoutNanoseconds: timeout)
  }

  func testAServicedWatchdogNeverResetsAndAnUnservicedOneDoes() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 50), resetDomain: domain))
    var watchdog = HostedWatchdog(machine: machine)
    XCTAssertFalse(machine.watchdogArmed)
    XCTAssertFalse(watchdog.service(), "nothing to service before it is armed")
    XCTAssertTrue(arm(&watchdog, 1_000))
    for _ in 0..<10 {
      machine.advanceCounter(by: 999)
      XCTAssertTrue(watchdog.service())
    }
    XCTAssertEqual(machine.watchdogResetCount, 0)
    XCTAssertEqual(machine.watchdogRemaining, 1_000)
    machine.advanceCounter(by: 999)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(machine.watchdogResetCount, 1, "no CPU has to run for it to expire")
    XCTAssertFalse(watchdog.service(), "the machine has reset")
    XCTAssertFalse(machine.watchdogArmed)
    machine.advanceCounter(by: 10_000)
    XCTAssertEqual(machine.watchdogResetCount, 1, "one reset per armed interval")
    XCTAssertFalse(arm(&watchdog, 1_000), "a machine that has reset arms nothing")
    let next = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
    var rearmed = HostedWatchdog(machine: next)
    XCTAssertTrue(arm(&rearmed, 1_000), "the next boot arms it again")
    XCTAssertTrue(rearmed.service())
    XCTAssertEqual(next.watchdogResetCount, 0)
  }

  func testStoppingEndsTheCountdownAndRearmingReplacesIt() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var watchdog = HostedWatchdog(machine: machine)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 100))
    XCTAssertTrue(watchdog.stop())
    machine.advanceCounter(by: 1_000)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    XCTAssertNil(machine.watchdogRemaining)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 100))
    machine.advanceCounter(by: 60)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 500), "arming again replaces the interval")
    machine.advanceCounter(by: 499)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    XCTAssertTrue(watchdog.service())
    machine.advanceCounter(by: 499)
    XCTAssertEqual(machine.watchdogResetCount, 0, "a service restarts the whole interval")
  }

  func testHardwareLimitsAreRefused() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var watchdog = HostedWatchdog(machine: machine)
    machine.installWatchdog(HostedWatchdogHardware(maximumTimeoutNanoseconds: 300, stoppable: false))
    XCTAssertEqual(watchdog.maximumTimeoutNanoseconds, 300)
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 0))
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 301))
    XCTAssertFalse(machine.watchdogArmed)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 300))
    XCTAssertFalse(watchdog.stop(), "this hardware cannot be stopped")
    machine.advanceCounter(by: 300)
    XCTAssertEqual(machine.watchdogResetCount, 1)

    machine.installWatchdog(HostedWatchdogHardware(firmwareOwned: true))
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 100), "firmware keeps it")
    XCTAssertFalse(watchdog.service())
  }

  func testAnIntervalThatWouldOverflowTheCounterNeverExpires() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: .max - 10)))
    machine.installWatchdog(HostedWatchdogHardware(maximumTimeoutNanoseconds: .max))
    var watchdog = HostedWatchdog(machine: machine)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 1_000))
    machine.advanceCounter(by: 5)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    XCTAssertTrue(watchdog.service())
  }
}

final class PanicSupportBenchmarks: XCTestCase {
  func testServicingTheWatchdogIsConstant() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var watchdog = HostedWatchdog(machine: machine)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 60_000_000_000))
    let count = 1_000_000
    let begin = hostMonotonicNanos()
    var accepted = 0
    for _ in 0..<count where watchdog.service() { accepted += 1 }
    let each = (hostMonotonicNanos() - begin) / UInt64(count)
    XCTAssertEqual(accepted, count)
    print("benchmark watchdog service: \(each) ns/op")
    XCTAssertLessThan(each, 20_000)
  }

  /// Halting the running CPUs takes no longer in a machine that could hold
  /// many more. The time is mostly the host waking the halted threads.
  func testHaltingDoesNotSlowDownWithMachineSize() throws {
    func measure(cpuCount: Int, online: Int) throws -> UInt64 {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpuCount))
      let done = Flag()
      let up = Flag()
      let threads = try (1...online).map { cpu in
        try XCTUnwrap(machine.start(cpu: cpu) {
          _ = machine.maskInterrupts()
          up.add()
          while !done.isSet { machine.waitForInterrupt() }
        })
      }
      while up.total < UInt64(online) { usleep(100) }
      let rounds = 200
      var total: UInt64 = 0
      machine.run(cpu: 0) {
        for _ in 0..<rounds {
          let begin = hostMonotonicNanos()
          XCTAssertTrue(machine.requestStop(excluding: 0))
          for cpu in 1...online { XCTAssertTrue(machine.forceStop(cpu)) }
          for cpu in 1...online { while !machine.isStopped(cpu) { sched_yield() } }
          total += hostMonotonicNanos() - begin
          XCTAssertTrue(machine.releaseStopped())
        }
      }
      done.set()
      for cpu in 1...online { machine.sendReschedule(to: cpu) }
      // Masked CPUs end their wait on the pending interrupt without taking it.
      threads.forEach { $0.join() }
      return total / UInt64(rounds)
    }
    let small = try measure(cpuCount: 4, online: 3)
    let large = try measure(cpuCount: HostedMachine.maximumCPUCount, online: 3)
    print("benchmark panic halt of 3 CPUs: \(small) ns in a 4-CPU machine, \(large) ns in a \(HostedMachine.maximumCPUCount)-CPU machine")
    XCTAssertLessThan(large, small * 20 + 5_000_000)
  }
}
