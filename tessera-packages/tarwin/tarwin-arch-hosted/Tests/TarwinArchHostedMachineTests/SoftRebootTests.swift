import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `SoftRebootPlatform` in tarwin-update that need only
/// hardware, restated so the port proves the shape without importing it.
protocol SoftRebootHardwareShape {
  func now() -> UInt64
  mutating func maskInterrupts()
  mutating func parkSecondaryCPUs() -> Bool
  mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64)
}

extension HostedSoftRebootHardware: SoftRebootHardwareShape {}

/// Step 3 of section 29.3 as the soft-reboot sequence drives it.
private func jump<P: SoftRebootHardwareShape>(_ platform: inout P, block: UInt64) -> Bool {
  let started = platform.now()
  platform.maskInterrupts()
  guard platform.parkSecondaryCPUs() else { return false }
  platform.enterKernel(blockAddress: block, quiesceStarted: started)
  return true
}

final class SoftRebootTests: XCTestCase {
  private func startWorkers(
    _ machine: HostedMachine, cpus: [Int], work: Flag, done: Flag, masked: Bool = false
  ) throws -> [HostedCPUThread] {
    let running = Flag()
    let threads = try cpus.map { index in
      try XCTUnwrap(machine.start(cpu: index) {
        if !masked { machine.restoreInterrupts(0) }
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

  func testTheNextKernelIsEnteredWithMemoryKeptAndNoResetIndicated() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 64 * 1024))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 3, counter: .manual(start: 1_000), resetDomain: domain))
    XCTAssertNil(domain.takeKernelEntry(), "a first power-on comes through firmware")
    let work = Flag()
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1, 2], work: work, done: done)
    machine.run(cpu: 0) {
      let region = machine.resetDomain.reservedRegion
      for index in region.indices { region[index] = UInt8(truncatingIfNeeded: index &* 7) }
      machine.restoreInterrupts(0)
      var platform = HostedSoftRebootHardware(machine: machine)
      machine.advanceCounter(by: 40)
      XCTAssertTrue(jump(&platform, block: 0x4000_8000))
      XCTAssertNil(platform.refusal)
    }
    XCTAssertTrue(machine.hasEnteredNextKernel)
    XCTAssertFalse(machine.isReset, "nothing went through firmware")
    XCTAssertFalse(machine.enter(cpu: 0), "the old kernel's machine brings no CPU online")
    XCTAssertNil(machine.start(cpu: 1) {})
    for cpu in 1...2 { while !machine.isStopped(cpu) { usleep(100) } }
    let halted = work.total
    usleep(5_000)
    XCTAssertEqual(work.total, halted, "the held CPUs execute nothing of the old kernel")

    let next = try XCTUnwrap(
      HostedMachine(cpuCount: 3, counter: .manual(start: 1_040), resetDomain: domain))
    let entry = try XCTUnwrap(domain.takeKernelEntry())
    XCTAssertEqual(entry.blockAddress, 0x4000_8000)
    XCTAssertEqual(entry.cpu, 0)
    XCTAssertEqual(entry.counter, 1_040)
    XCTAssertEqual(entry.quiesceStarted, 1_040)
    XCTAssertEqual(entry.heldCPUs, 2)
    XCTAssertNil(entry.watchdogRemaining)
    XCTAssertNil(domain.takeKernelEntry(), "the entry is read once")
    XCTAssertNil(domain.takeResetIndication())
    XCTAssertEqual(domain.resetCount, 0)
    XCTAssertEqual(domain.kernelEntryCount, 1)
    let region = next.resetDomain.reservedRegion
    XCTAssertTrue(region.indices.allSatisfy { region[$0] == UInt8(truncatingIfNeeded: $0 &* 7) })
    // The next kernel starts the held CPUs itself.
    let started = Flag()
    let thread = try XCTUnwrap(next.start(cpu: 1) { started.add() })
    thread.join()
    XCTAssertEqual(started.total, 1)

    done.set()
    XCTAssertTrue(machine.powerOff())
    threads.forEach { $0.join() }
  }

  func testTheJumpIsRefusedUnlessTheMachineIsInTheEntryState() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3, resetDomain: domain))
    XCTAssertEqual(machine.enterKernel(blockAddress: 1, quiesceStarted: 0), .notOnCPU)
    let work = Flag()
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1], work: work, done: done)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertEqual(machine.enterKernel(blockAddress: 1, quiesceStarted: 0), .interruptsUnmasked)
      _ = machine.maskInterrupts()
      XCTAssertEqual(machine.enterKernel(blockAddress: 1, quiesceStarted: 0), .secondaryRunning)
      let before = work.total
      while work.total == before { usleep(100) }
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 5_000_000_000))
      XCTAssertTrue(machine.enterMemorySelfRefresh())
      XCTAssertEqual(machine.enterKernel(blockAddress: 1, quiesceStarted: 0), .memoryInSelfRefresh)
      XCTAssertTrue(machine.exitMemorySelfRefresh())
      XCTAssertTrue(machine.resumeSecondaryCPUs())
    }
    XCTAssertFalse(machine.hasEnteredNextKernel)
    XCTAssertTrue(domain.hasMachine)
    XCTAssertNil(domain.takeKernelEntry())
    XCTAssertEqual(domain.kernelEntryCount, 0)
    // A refusal changed nothing: a CPU still comes online and runs.
    let ran = Flag()
    try XCTUnwrap(machine.start(cpu: 2) { ran.add() }).join()
    XCTAssertEqual(ran.total, 1)
    done.set()
    threads.forEach { $0.join() }

    // A machine is left once, by a reset or by a jump.
    machine.run(cpu: 0) {
      XCTAssertNil(machine.enterKernel(blockAddress: 2, quiesceStarted: 0))
      XCTAssertEqual(machine.enterKernel(blockAddress: 3, quiesceStarted: 0), .machineEnded)
      XCTAssertFalse(machine.reset(), "there is nothing left to reset")
    }
    XCTAssertEqual(domain.takeKernelEntry()?.blockAddress, 2)
    let reset = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    reset.run(cpu: 0) {
      XCTAssertTrue(reset.reset())
      XCTAssertEqual(reset.enterKernel(blockAddress: 4, quiesceStarted: 0), .machineEnded)
    }
    XCTAssertEqual(domain.kernelEntryCount, 1)
  }

  func testAStoppedOrOfflineCPUDoesNotHoldTheJumpBack() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let work = Flag()
    let done = Flag()
    let threads = try startWorkers(machine, cpus: [1, 2], work: work, done: done)
    machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      XCTAssertEqual(machine.enterKernel(blockAddress: 9, quiesceStarted: 0), .secondaryRunning)
      _ = machine.requestStop(excluding: 0)
      for cpu in 1...2 { while !machine.isStopped(cpu) { usleep(100) } }
      XCTAssertNil(machine.enterKernel(blockAddress: 9, quiesceStarted: 0))
    }
    XCTAssertEqual(machine.resetDomain.takeKernelEntry()?.heldCPUs, 2, "CPU 3 was never online")
    done.set()
    XCTAssertTrue(machine.powerOff())
    threads.forEach { $0.join() }
  }

  func testAnArmedWatchdogCountsThroughTheJump() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 4096))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
    var watchdog = HostedWatchdog(machine: machine)
    machine.run(cpu: 0) {
      XCTAssertTrue(watchdog.start(timeoutNanoseconds: 1_000))
      machine.advanceCounter(by: 300)
      XCTAssertNil(machine.enterKernel(blockAddress: 5, quiesceStarted: 100))
      machine.advanceCounter(by: 5_000)
    }
    XCTAssertEqual(machine.watchdogResetCount, 0, "it no longer counts against the old machine")
    XCTAssertFalse(machine.isReset)

    // A next kernel that services it in time keeps running.
    let next = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 300), resetDomain: domain))
    let entry = try XCTUnwrap(domain.takeKernelEntry())
    XCTAssertEqual(entry.watchdogRemaining, 700)
    XCTAssertEqual(entry.quiesceStarted, 100)
    XCTAssertTrue(next.watchdogArmed)
    XCTAssertEqual(next.watchdogRemaining, 700)
    var nextWatchdog = HostedWatchdog(machine: next)
    next.run(cpu: 0) {
      next.advanceCounter(by: 600)
      XCTAssertTrue(nextWatchdog.service())
      next.advanceCounter(by: 900)
      XCTAssertFalse(next.isReset)
      // And one that does not is reset by it.
      XCTAssertNil(next.enterKernel(blockAddress: 6, quiesceStarted: 0))
    }
    let late = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 1_800), resetDomain: domain))
    XCTAssertEqual(late.watchdogRemaining, 100)
    _ = late.run(cpu: 0) { late.advanceCounter(by: 100) }
    XCTAssertEqual(late.watchdogResetCount, 1)
    XCTAssertTrue(late.isReset)
    XCTAssertEqual(domain.takeResetIndication()?.cause, .watchdog)
    XCTAssertNil(domain.takeKernelEntry(), "the boot after a reset came through firmware")
    // After firmware the watchdog is unarmed again.
    let cold = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertFalse(cold.watchdogArmed)
  }

  func testAResetBeforeTheNextKernelBootsLeavesNoEntry() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
    var watchdog = HostedWatchdog(machine: machine)
    machine.run(cpu: 0) {
      XCTAssertTrue(watchdog.start(timeoutNanoseconds: 50))
      XCTAssertNil(machine.enterKernel(blockAddress: 5, quiesceStarted: 0))
    }
    let next = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
    next.run(cpu: 0) { XCTAssertTrue(next.reset(.warm)) }
    XCTAssertNil(domain.takeKernelEntry())
    XCTAssertEqual(domain.takeResetIndication()?.cause, .software)
    let boot = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertFalse(boot.watchdogArmed)
  }

  func testACPUComingOnlineRacesTheJumpToOneOutcome() throws {
    for _ in 0..<200 {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
      let go = Flag()
      let done = Flag()
      let online = Flag()
      let racer = Thread {
        while !go.isSet {}
        if machine.enter(cpu: 1) {
          online.add()
          while !done.isSet { machine.pollInterrupts() }
          machine.leave()
        }
      }
      racer.start()
      var refusal: HostedKernelEntryRefusal?
      machine.run(cpu: 0) {
        go.set()
        refusal = machine.enterKernel(blockAddress: 1, quiesceStarted: 0)
      }
      // Either the CPU was seen running and the jump refused, or the jump
      // was made and the CPU never came online; or it came online first
      // and was seen. Never both a jump and a CPU running the old kernel.
      while !racer.isFinished && online.total == 0 { usleep(50) }
      if refusal == nil {
        XCTAssertEqual(online.total, 0, "a CPU came online on a machine that had jumped")
        XCTAssertEqual(machine.resetDomain.takeKernelEntry()?.heldCPUs, 0)
      } else {
        XCTAssertEqual(refusal, .secondaryRunning)
      }
      done.set()
      while !racer.isFinished { usleep(50) }
    }
  }
}
