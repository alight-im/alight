import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `PanicPlatform` in tarwin-panic that need only hardware,
/// restated so the port proves the shape without importing the higher layer.
protocol PanicHardwareShape {
  mutating func maskInterrupts()
  mutating func monotonicNow() -> UInt64
  mutating func relax()
  func isOnline(_ cpu: UInt32) -> Bool
  mutating func extendWatchdog()
  mutating func requestStop(excluding cpu: UInt32)
  mutating func forceStop(_ cpu: UInt32)
  mutating func reset()
}

extension HostedPanicHardware: PanicHardwareShape {}

final class ResetTests: XCTestCase {
  private func fill(_ region: UnsafeMutableRawBufferPointer, seed: UInt8) {
    for index in region.indices { region[index] = seed &+ UInt8(truncatingIfNeeded: index) }
  }

  private func holds(_ region: UnsafeMutableRawBufferPointer, seed: UInt8) -> Bool {
    region.indices.allSatisfy { region[$0] == seed &+ UInt8(truncatingIfNeeded: $0) }
  }

  func testAWarmResetKeepsTheReservedRegionForTheNextBoot() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 100_000))
    XCTAssertGreaterThanOrEqual(domain.reservedBytes, 100_000)
    XCTAssertTrue(domain.reservedRegion.allSatisfy { $0 == 0 }, "reserved memory starts zeroed")
    XCTAssertNil(domain.takeResetIndication(), "a first power-on follows no reset")

    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 2, counter: .manual(start: 700), resetDomain: domain))
    XCTAssertNil(
      HostedMachine(cpuCount: 1, resetDomain: domain), "one machine at a time boots on a domain")
    machine.run(cpu: 1) {
      fill(machine.resetDomain.reservedRegion, seed: 3)
      machine.advanceCounter(by: 50)
      XCTAssertFalse(machine.isReset)
      XCTAssertTrue(machine.reset(.warm))
      XCTAssertFalse(machine.reset(.cold), "a machine resets once")
    }
    XCTAssertTrue(machine.isReset)
    XCTAssertFalse(machine.enter(cpu: 0), "no CPU comes online on a machine that has reset")
    XCTAssertNil(machine.start(cpu: 0) {})

    let next = try XCTUnwrap(HostedMachine(cpuCount: 2, resetDomain: domain))
    XCTAssertFalse(next.isReset)
    XCTAssertTrue(holds(next.resetDomain.reservedRegion, seed: 3))
    let record = try XCTUnwrap(domain.takeResetIndication())
    XCTAssertEqual(record.kind, .warm)
    XCTAssertEqual(record.cause, .software)
    XCTAssertEqual(record.counter, 750)
    XCTAssertEqual(record.cpu, 1)
    XCTAssertNil(domain.takeResetIndication(), "the indication is reported once")
    XCTAssertEqual(domain.lastReset, record)
    XCTAssertTrue(next.run(cpu: 0) { next.reset(.cold) } ?? false)
    XCTAssertTrue(domain.reservedRegion.allSatisfy { $0 == 0 }, "a power cycle loses the region")
    XCTAssertEqual(domain.takeResetIndication()?.kind, .cold)
    XCTAssertEqual(domain.resetCount, 2)
    XCTAssertEqual(domain.bootCount, 2)
  }

  func testAMachineThatGoesAwayWithoutResettingFreesItsDomain() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    XCTAssertEqual(domain.reservedRegion.count, 0)
    do {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
      XCTAssertTrue(domain.hasMachine)
      XCTAssertFalse(machine.isReset)
    }
    XCTAssertFalse(domain.hasMachine)
    XCTAssertNotNil(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertNil(domain.takeResetIndication())
    XCTAssertNil(HostedResetDomain(reservedBytes: -1))
    XCTAssertNil(HostedResetDomain(reservedBytes: HostedResetDomain.maximumReservedBytes + 1))
  }

  func testAResetHaltsEveryOtherCPUWhateverItsMask() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let stops = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { if $0.source == .stop { stops.append($0) } }
    let running = Flag()
    let turns = Flag()
    let done = Flag()
    let threads = try (1...3).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        // CPU 1 runs unmasked; the others never unmask.
        if cpu == 1 { machine.restoreInterrupts(0) }
        running.add()
        while !done.isSet {
          machine.pollInterrupts()
          turns.add()
        }
      })
    }
    while running.total < 3 { usleep(100) }
    XCTAssertFalse(machine.powerOff(), "only a machine that has reset is powered off")
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.reset())
      for cpu in 1...3 { while !machine.isStopped(cpu) { usleep(100) } }
      XCTAssertFalse(machine.isStopped(0), "the resetting CPU is the caller's to halt")
      XCTAssertFalse(machine.releaseStopped(), "nothing resumes a machine that has reset")
    }
    let halted = turns.total
    usleep(2_000)
    XCTAssertEqual(turns.total, halted, "halted CPUs execute nothing more")
    XCTAssertEqual(stops.values.map(\.nonMaskable), [true, true, true])
    done.set()
    XCTAssertTrue(machine.powerOff())
    threads.forEach { $0.join() }
    XCTAssertGreaterThan(turns.total, halted, "powering off gives the host threads back")
    XCTAssertEqual(machine.resetDomain.lastReset?.cpu, 0)
  }

  func testAnUnservicedWatchdogIsAWarmResetThatHaltsEveryCPU() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 4096))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 2, counter: .manual(start: 0), resetDomain: domain))
    var watchdog = HostedWatchdog(machine: machine)
    let running = Flag()
    let done = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      running.add()
      while !done.isSet { machine.pollInterrupts() }
    })
    while running.total < 1 { usleep(100) }
    fill(domain.reservedRegion, seed: 9)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 1_000))
    machine.advanceCounter(by: 1_500)
    XCTAssertEqual(machine.watchdogResetCount, 1)
    XCTAssertTrue(machine.isReset)
    while !machine.isStopped(1) { usleep(100) }
    XCTAssertFalse(machine.reset(.cold), "the watchdog already reset it")
    done.set()
    XCTAssertTrue(machine.powerOff())
    thread.join()

    let record = try XCTUnwrap(domain.takeResetIndication())
    XCTAssertEqual(record.cause, .watchdog)
    XCTAssertEqual(record.kind, .warm)
    XCTAssertNil(record.cpu)
    XCTAssertTrue(holds(domain.reservedRegion, seed: 9))
  }

  func testASoftwareResetStopsTheWatchdog() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var watchdog = HostedWatchdog(machine: machine)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 100))
    XCTAssertTrue(machine.reset())
    machine.advanceCounter(by: 1_000)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    XCTAssertFalse(machine.watchdogArmed)
    XCTAssertEqual(machine.resetDomain.lastReset?.cause, .software)
    XCTAssertNil(machine.resetDomain.lastReset?.cpu, "asked for by a thread that executed for no CPU")
  }

  /// The panic sequence's hardware steps, in the order section 30.1 gives
  /// them, against a second CPU that never unmasks.
  func testThePanicHardwareStopsRecordsAndResets() throws {
    func drive<P: PanicHardwareShape>(_ platform: inout P, machine: HostedMachine) {
      platform.maskInterrupts()
      XCTAssertTrue(machine.interruptsMasked)
      let began = platform.monotonicNow()
      platform.extendWatchdog()
      XCTAssertTrue(platform.isOnline(1))
      XCTAssertFalse(platform.isOnline(2), "no thread executes for CPU 2")
      platform.requestStop(excluding: 0)
      platform.relax()
      platform.forceStop(1)
      while !machine.isStopped(1) { platform.relax() }
      XCTAssertTrue(platform.isOnline(1), "a halted CPU was online when the panic began")
      machine.resetDomain.reservedRegion.storeBytes(of: began, as: UInt64.self)
      platform.reset()
    }
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 1 << 20))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 3, counter: .manual(start: 41), resetDomain: domain))
    var watchdog = HostedWatchdog(machine: machine)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 1_000))
    let running = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      running.add()
      while !machine.isReset { machine.pollInterrupts() }
    })
    while running.total < 1 { usleep(100) }
    machine.run(cpu: 0) {
      machine.advanceCounter(by: 900)
      var platform = HostedPanicHardware(machine: machine)
      drive(&platform, machine: machine)
    }
    XCTAssertTrue(machine.isReset)
    XCTAssertTrue(machine.powerOff())
    thread.join()
    let next = try XCTUnwrap(HostedMachine(cpuCount: 3, resetDomain: domain))
    XCTAssertEqual(next.resetDomain.reservedRegion.load(as: UInt64.self), 941)
    XCTAssertEqual(domain.takeResetIndication()?.cause, .software)
    XCTAssertEqual(machine.watchdogResetCount, 0, "the last service carried the panic to its reset")
  }
}

final class ResetBenchmarks: XCTestCase {
  /// A reset posts one stop per online CPU; reading the indication and
  /// booting the next machine do not depend on how many resets came before.
  func testBootAndResetDoNotGrowWithResetHistory() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 1 << 20))
    func cycle(_ count: Int) throws -> UInt64 {
      let begin = hostMonotonicNanos()
      for _ in 0..<count {
        let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, resetDomain: domain))
        XCTAssertTrue(machine.reset(.warm))
        XCTAssertNotNil(domain.takeResetIndication())
      }
      return (hostMonotonicNanos() - begin) / UInt64(count)
    }
    let early = try cycle(200)
    _ = try cycle(5_000)
    let late = try cycle(200)
    print("benchmark boot+warm reset+indication: \(early) ns after 0 resets, \(late) ns after 5200")
    XCTAssertLessThan(late, early * 8 + 200_000)
  }
}
