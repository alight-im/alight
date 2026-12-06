import Darwin
import Foundation
import TarwinArchHostedMachine
import TarwinPanic
import XCTest

@testable import TarwinArchHostedPanic

private final class LockedBool: @unchecked Sendable {
  private var value = false
  private let lock = NSLock()
  var isSet: Bool { lock.withLock { value } }
  func set() { lock.withLock { value = true } }
}

/// Records the kernel-owned half of the panic platform while writing real
/// capture bytes and frames into the production capture area.
private final class PanicHooks: HostedPanicPlatformHooks {
  var events: [String] = []
  var recordOutcome = PanicRecordOutcome.ramOnly
  var dumpResult = false

  func capturePanic(cpu: UInt32, into area: borrowing PanicCaptureArea) {
    events.append("capture\(cpu)")
    _ = area.putRegisterByte(cpu: cpu, offset: 0, UInt8(truncatingIfNeeded: cpu + 1))
    _ = area.appendFrame(cpu: cpu, 0xffff_8000_0000_1000 &+ UInt64(cpu))
  }

  func publishPanic(_ cause: PanicCause, time: UInt64) {
    events.append("publish@\(time)")
  }

  func writePanicRecord(
    _ cause: PanicCause, from area: borrowing PanicCaptureArea
  ) -> PanicRecordOutcome {
    events.append("record")
    return recordOutcome
  }

  func writePanicKernelDump() -> Bool {
    events.append("dump")
    return dumpResult
  }
}

final class HostedWatchdogPortTests: XCTestCase {
  func testTheProductionServicerArmsServicesAndSuspendsTheHostedWatchdog() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    guard var servicer = WatchdogServicer(
      hardware: HostedWatchdog(machine: machine), policy: .standard)
    else {
      XCTFail("the hosted watchdog cannot count the train policy")
      return
    }

    XCTAssertTrue(servicer.arm(now: 0, dispatches: 0))
    XCTAssertTrue(machine.watchdogArmed)
    XCTAssertEqual(machine.watchdogRemaining, 30_000_000_000)
    XCTAssertEqual(
      servicer.service(now: 5_000_000_000, dispatches: 1, panicActive: false), .serviced)
    XCTAssertEqual(machine.watchdogRemaining, 30_000_000_000)
    XCTAssertEqual(
      servicer.service(now: 10_000_000_000, dispatches: 1, panicActive: false),
      .noSchedulingProgress,
      "the port does not manufacture scheduler progress")
    XCTAssertTrue(servicer.suspend())
    XCTAssertFalse(machine.watchdogArmed)
    machine.advanceCounter(by: 60_000_000_000)
    XCTAssertEqual(machine.watchdogResetCount, 0)
    XCTAssertTrue(servicer.resume(now: 20_000_000_000, dispatches: 2))
    XCTAssertTrue(machine.watchdogArmed)
    machine.advanceCounter(by: 1_000_000_000)
    XCTAssertEqual(
      servicer.service(now: 25_000_000_000, dispatches: 3, panicActive: true), .inactive,
      "a panicked kernel never feeds the watchdog again")
    XCTAssertEqual(machine.watchdogRemaining, 29_000_000_000)
  }

  func testHardwareRefusalsPassThroughThePort() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    machine.installWatchdog(HostedWatchdogHardware(maximumTimeoutNanoseconds: 100, stoppable: false))
    var hardware = HostedWatchdog(machine: machine)
    XCTAssertTrue(WatchdogServicer(hardware: hardware, policy: .standard) == nil)
    XCTAssertTrue(hardware.start(timeoutNanoseconds: 100))
    XCTAssertFalse(hardware.stop(), "unstoppable hardware remains exact")
    machine.advanceCounter(by: 100)
    XCTAssertEqual(machine.watchdogResetCount, 1)

    let firmwareMachine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    firmwareMachine.installWatchdog(
      HostedWatchdogHardware(maximumTimeoutNanoseconds: 100, firmwareOwned: true))
    var firmwareWatchdog = HostedWatchdog(machine: firmwareMachine)
    XCTAssertFalse(firmwareWatchdog.start(timeoutNanoseconds: 100), "firmware ownership refuses arming")
    firmwareMachine.advanceCounter(by: 100)
    XCTAssertEqual(firmwareMachine.watchdogResetCount, 0)
  }
}

final class HostedPanicPlatformTests: XCTestCase {
  private func withArea(
    cpus: UInt32,
    _ body: (borrowing PanicCaptureArea) throws -> Void
  ) rethrows {
    let bytes = PanicCaptureArea.bytesRequired(
      cpuCount: cpus, registerCapacity: 16, frameCapacity: 4)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { storage.deallocate() }
    let area = PanicCaptureArea(
      storage: storage, cpuCount: cpus, registerCapacity: 16, frameCapacity: 4)!
    try body(area)
  }

  func testPanicStateDrivesHostedHardwareAndKernelHooksInOrder() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 1_000)))
    let state = PanicState()
    let hooks = PanicHooks()
    hooks.dumpResult = true
    withArea(cpus: 1) { area in
      machine.run(cpu: 0) {
        var platform = HostedPanicPlatform(machine: machine, hooks: hooks)
        let outcome = state.run(
          .assertion(cpu: 0, pc: 0x2000, site: 9), cpu: 0, image: .debug, area: area,
          platform: &platform)
        XCTAssertEqual(outcome.role, .owner)
        XCTAssertEqual(outcome.record, .ramOnly)
        XCTAssertTrue(outcome.dumpWritten)
        XCTAssertTrue(outcome.resetRequested)
      }
      XCTAssertEqual(area.status(cpu: 0), .captured(.panicking))
      XCTAssertEqual(area.registerByte(cpu: 0, offset: 0), 1)
      XCTAssertEqual(area.frameCount(cpu: 0), 1)
    }
    XCTAssertEqual(hooks.events, ["capture0", "publish@1000", "record", "dump"])
    XCTAssertTrue(machine.isReset)
    XCTAssertTrue(machine.powerOff())
  }

  func testAnUnavailableRecordStillReachesWarmResetWithoutADump() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 10)))
    let state = PanicState()
    let hooks = PanicHooks()
    hooks.recordOutcome = .unavailable
    withArea(cpus: 1) { area in
      machine.run(cpu: 0) {
        var platform = HostedPanicPlatform(machine: machine, hooks: hooks)
        let outcome = state.run(
          .assertion(cpu: 0, pc: 0x3000, site: 4), cpu: 0, image: .release, area: area,
          platform: &platform)
        XCTAssertEqual(outcome.record, .unavailable)
        XCTAssertFalse(outcome.dumpWritten, "release images never ask for a dump")
      }
    }
    XCTAssertEqual(hooks.events, ["capture0", "publish@10", "record"])
    XCTAssertTrue(machine.isReset)
    XCTAssertTrue(machine.powerOff())
  }

  func testStopForwardingUsesRealMaskableAndNonMaskableHostedInterrupts() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .host))
    let hooks = PanicHooks()
    var platform = HostedPanicPlatform(machine: machine, hooks: hooks)
    let done = LockedBool()
    let masked = LockedBool()
    let victim = try XCTUnwrap(machine.start(cpu: 1) {
      _ = machine.maskInterrupts()
      masked.set()
      while !done.isSet {
        machine.pollInterrupts()
        usleep(20)
      }
    })
    let maskedDeadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 2_000_000_000
    while !masked.isSet, clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < maskedDeadline { usleep(50) }
    XCTAssertTrue(masked.isSet, "the victim masked interrupts before the stop request")

    machine.run(cpu: 0) {
      platform.requestStop(excluding: 0)
    }
    usleep(10_000)
    XCTAssertFalse(machine.isStopped(1), "the maskable stop waits behind the victim's mask")
    machine.run(cpu: 0) {
      platform.forceStop(1)
    }
    let deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 2_000_000_000
    while !machine.isStopped(1), clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline {
      usleep(100)
    }
    XCTAssertTrue(machine.isStopped(1), "the forced stop is delivered non-maskably")
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.releaseStopped())
    }
    done.set()
    victim.join()
  }
}

final class HostedPanicPortBenchmarks: XCTestCase {
  func testWatchdogServiceCostDoesNotGrowWithServiceHistory() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var watchdog = HostedWatchdog(machine: machine)
    let timeout = watchdog.maximumTimeoutNanoseconds
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: timeout))

    func measure(_ count: Int) -> UInt64 {
      let begin = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
      for _ in 0..<count { _ = watchdog.service() }
      return (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - begin) / UInt64(count)
    }

    let small = measure(1_000)
    let large = measure(20_000)
    print("benchmark hosted watchdog port service: \(small) ns at 1k, \(large) ns at 20k")
    XCTAssertLessThan(large, small * 8 + 1_000)
    XCTAssertEqual(machine.watchdogResetCount, 0)
  }
}
