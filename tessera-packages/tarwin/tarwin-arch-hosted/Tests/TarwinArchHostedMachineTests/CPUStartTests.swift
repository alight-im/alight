import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// What a started CPU found and did at its entry point.
private struct Arrival: Equatable {
  var cpu: Int?
  var context: UInt64
  var masked: Bool
  var base: UInt
  var controls: HostedExecutionControls
}

private final class ArrivalLog: @unchecked Sendable {
  private let lock = NSLock()
  private var arrivals: [Arrival] = []
  private var released = false

  func record(_ arrival: Arrival) { lock.withLock { arrivals.append(arrival) } }
  var all: [Arrival] { lock.withLock { arrivals } }
  /// Lets the CPUs holding at their entry return from it.
  func release() { lock.withLock { released = true } }
  var isReleased: Bool { lock.withLock { released } }
}

/// Sections 6.6 and 6.7: the kernel starts the CPUs firmware holds.
final class CPUStartTests: XCTestCase {
  private static let entry: UInt64 = 0xFFFF_8000_0010_0000
  private static let controls: HostedExecutionControls = [.neverExecuteUser, .neverAccessUser]

  private func makeMachine(
    cpus: Int, latency: UInt64 = 0, counter: HostedCounterKind = .host
  ) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: counter))
    XCTAssertTrue(machine.installStartFirmware(HostedCPUStartFirmware(startLatency: latency)))
    return machine
  }

  /// The entry a kernel gives its secondaries: note the state, enable the
  /// security features before anything else (section 6.7), install the
  /// per-CPU base, and idle until told to go off.
  private func declareEntry(
    _ machine: HostedMachine, log: ArrivalLog, at address: UInt64 = CPUStartTests.entry,
    hold: Bool = true
  ) {
    XCTAssertTrue(
      machine.declareSecondaryEntry(at: address) { context in
        let found = Arrival(
          cpu: machine.currentCPU, context: context, masked: machine.interruptsMasked,
          base: machine.perCPUBase(),
          controls: machine.executionControls(ofCPU: machine.currentCPU ?? -1) ?? [])
        _ = machine.setExecutionControls(Self.controls)
        _ = machine.installPerCPUBase(UInt(context))
        log.record(found)
        while hold, !log.isReleased, !machine.isReset { hostedSpinPause() }
      })
  }

  /// Waits, in host time, for what another thread is about to make true.
  private func eventually(withinHostMillis bound: UInt64 = 20_000, _ condition: () -> Bool) -> Bool {
    let deadline = hostMonotonicNanos() + bound * 1_000_000
    while !condition() {
      if hostMonotonicNanos() > deadline { return false }
      usleep(200)
    }
    return true
  }

  func testStartedCPUArrivesAtItsEntryWithItsContextInEntryState() throws {
    let machine = try makeMachine(cpus: 4)
    let log = ArrivalLog()
    declareEntry(machine, log: log)
    XCTAssertEqual(machine.cpuPowerState(2), .off)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.startCPU(2, entry: Self.entry, context: 0x4000), .success)
      XCTAssertTrue(eventually { log.all.count == 1 })
      XCTAssertEqual(machine.cpuPowerState(2), .on)
      XCTAssertTrue(machine.isOnline(2))
      // What the CPU enabled at its entry is in force on it, and only there.
      XCTAssertEqual(machine.executionControls(ofCPU: 2), Self.controls)
      XCTAssertEqual(machine.executionControls(ofCPU: 0), [])
      XCTAssertEqual(machine.startCPU(2, entry: Self.entry, context: 0), .alreadyOn)
    }
    XCTAssertEqual(
      log.all,
      [Arrival(cpu: 2, context: 0x4000, masked: true, base: 0, controls: [])])
    XCTAssertEqual(machine.cpuStartCount(cpu: 2), 1)
    XCTAssertEqual(machine.cpuPowerState(1), .off)
    log.release()
    machine.joinStartedCPUs()
    XCTAssertEqual(machine.cpuPowerState(2), .off)
  }

  func testEveryCPUOfAMachineArrivesOnceWithItsOwnContext() throws {
    let count = 16
    let machine = try makeMachine(cpus: count)
    let log = ArrivalLog()
    declareEntry(machine, log: log)
    machine.run(cpu: 0) {
      for cpu in 1..<count {
        XCTAssertEqual(
          machine.startCPU(cpu, entry: Self.entry, context: UInt64(cpu) << 12), .success)
      }
      XCTAssertTrue(eventually { log.all.count == count - 1 })
      for cpu in 1..<count { XCTAssertEqual(machine.cpuPowerState(cpu), .on) }
    }
    let arrivals = log.all.sorted { ($0.cpu ?? 0) < ($1.cpu ?? 0) }
    XCTAssertEqual(arrivals.map(\.cpu), (1..<count).map { Optional($0) })
    for arrival in arrivals {
      XCTAssertEqual(arrival.context, UInt64(arrival.cpu ?? 0) << 12)
      XCTAssertTrue(arrival.masked)
    }
    log.release()
    machine.joinStartedCPUs()
    for cpu in 1..<count { XCTAssertEqual(machine.cpuStartCount(cpu: cpu), 1) }
  }

  func testStartTakesTheFirmwareLatencyOnTheMachineCounter() throws {
    let machine = try makeMachine(cpus: 2, latency: 1_000, counter: .manual(start: 50))
    let log = ArrivalLog()
    declareEntry(machine, log: log)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.startCPU(1, entry: Self.entry, context: 7), .success)
      XCTAssertEqual(machine.cpuPowerState(1), .onPending)
      XCTAssertEqual(machine.startCPU(1, entry: Self.entry, context: 8), .onPending)
      machine.advanceCounter(by: 999)
      usleep(20_000)
      XCTAssertEqual(machine.cpuPowerState(1), .onPending)
      XCTAssertFalse(machine.isOnline(1))
      XCTAssertEqual(log.all.count, 0)
      machine.advanceCounter(by: 1)
      XCTAssertTrue(eventually { log.all.count == 1 })
      XCTAssertEqual(machine.cpuPowerState(1), .on)
    }
    // The second request started nothing: the first one's context arrived.
    XCTAssertEqual(log.all.map(\.context), [7])
    log.release()
    machine.joinStartedCPUs()
    XCTAssertEqual(machine.cpuStartCount(cpu: 1), 1)
  }

  func testFirmwareRefusesWhatItCannotStart() throws {
    let bare = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let log = ArrivalLog()
    declareEntry(bare, log: log)
    XCTAssertNil(bare.startFirmware)
    XCTAssertFalse(bare.setCPUStartFault(.denied, cpu: 1))
    bare.run(cpu: 0) {
      XCTAssertEqual(bare.startCPU(1, entry: Self.entry, context: 0), .notSupported)
    }
    XCTAssertEqual(bare.cpuPowerState(1), .off)
    XCTAssertEqual(bare.cpuPowerState(0), .off)
    XCTAssertNil(bare.cpuPowerState(2))

    let machine = try makeMachine(cpus: 4)
    declareEntry(machine, log: log)
    XCTAssertFalse(machine.declareSecondaryEntry(at: Self.entry) { _ in })
    XCTAssertFalse(machine.declareSecondaryEntry(at: Self.entry + 2) { _ in })
    // A firmware call is made by a CPU.
    XCTAssertEqual(machine.startCPU(1, entry: Self.entry, context: 0), .denied)
    XCTAssertTrue(machine.setCPUStartFault(.denied, cpu: 2))
    XCTAssertTrue(machine.setCPUStartFault(.internalFailure, cpu: 3))
    XCTAssertFalse(machine.setCPUStartFault(.denied, cpu: 4))
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.cpuPowerState(0), .on)
      XCTAssertEqual(machine.startCPU(0, entry: Self.entry, context: 0), .alreadyOn)
      XCTAssertEqual(machine.startCPU(4, entry: Self.entry, context: 0), .invalidParameters)
      XCTAssertEqual(machine.startCPU(-1, entry: Self.entry, context: 0), .invalidParameters)
      XCTAssertEqual(machine.startCPU(1, entry: Self.entry + 4, context: 0), .invalidAddress)
      XCTAssertEqual(machine.startCPU(2, entry: Self.entry, context: 0), .denied)
      XCTAssertEqual(machine.startCPU(3, entry: Self.entry, context: 0), .internalFailure)
      for cpu in 1..<4 { XCTAssertEqual(machine.cpuPowerState(cpu), .off) }
      // The platform's fault gone, the same request starts the CPU.
      XCTAssertTrue(machine.setCPUStartFault(nil, cpu: 2))
      XCTAssertEqual(machine.startCPU(2, entry: Self.entry, context: 9), .success)
      XCTAssertTrue(eventually { log.all.count == 1 })
    }
    // Nothing was accepted on the bare machine; here the firmware is in use.
    XCTAssertTrue(bare.installStartFirmware(HostedCPUStartFirmware()))
    XCTAssertFalse(machine.installStartFirmware(nil))
    XCTAssertEqual(log.all.map(\.cpu), [2])
    log.release()
    machine.joinStartedCPUs()
  }

  /// A kernel's bring-up: start each CPU and wait a bounded time for it.
  /// The CPU that never arrives costs the wait and nothing else.
  func testACPUThatNeverArrivesIsGivenUpOnAndTheOthersComeUp() throws {
    let machine = try makeMachine(cpus: 4, latency: 100, counter: .manual(start: 0))
    let log = ArrivalLog()
    declareEntry(machine, log: log)
    XCTAssertTrue(machine.setCPUStartFault(.neverArrives, cpu: 2))
    var up: [Int] = []
    var abandoned: [Int] = []
    machine.run(cpu: 0) {
      for cpu in 1..<4 {
        XCTAssertEqual(machine.startCPU(cpu, entry: Self.entry, context: 0), .success)
        let giveUp = machine.counter() + 2_000
        var arrived = false
        while !arrived, machine.counter() < giveUp {
          machine.advanceCounter(by: 100)
          // On hardware the counter runs by itself; here the arrival is
          // another host thread, which gets a moment at each step.
          arrived = eventually(withinHostMillis: 150) { machine.cpuPowerState(cpu) == .on }
        }
        if arrived { up.append(cpu) } else { abandoned.append(cpu) }
      }
      XCTAssertEqual(machine.cpuPowerState(2), .onPending)
      XCTAssertEqual(machine.startCPU(2, entry: Self.entry, context: 0), .onPending)
      // The next kernel cannot be entered with a CPU in an unknown place.
      XCTAssertEqual(machine.enterKernel(blockAddress: 0x1000, quiesceStarted: 0), .secondaryRunning)
    }
    XCTAssertEqual(up, [1, 3])
    XCTAssertEqual(abandoned, [2])
    XCTAssertEqual(machine.cpuStartCount(cpu: 2), 0)
    XCTAssertFalse(machine.hasEnteredNextKernel)
    log.release()
    machine.joinStartedCPUs()
  }

  func testACPUThatReturnsFromItsEntryGoesOffAndStartsAgainFresh() throws {
    let machine = try makeMachine(cpus: 2)
    let log = ArrivalLog()
    declareEntry(machine, log: log, hold: false)
    let second = Self.entry + 0x100
    declareEntry(machine, log: log, at: second, hold: false)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.startCPU(1, entry: Self.entry, context: 0x100), .success)
      XCTAssertTrue(eventually { machine.cpuStartCount(cpu: 1) == 1 && machine.cpuPowerState(1) == .off })
      XCTAssertEqual(machine.startCPU(1, entry: second, context: 0x200), .success)
      XCTAssertTrue(eventually { machine.cpuStartCount(cpu: 1) == 2 && machine.cpuPowerState(1) == .off })
    }
    // Nothing the first run enabled or installed was there the second time.
    XCTAssertEqual(
      log.all,
      [
        Arrival(cpu: 1, context: 0x100, masked: true, base: 0, controls: []),
        Arrival(cpu: 1, context: 0x200, masked: true, base: 0, controls: []),
      ])
    machine.joinStartedCPUs()
    XCTAssertEqual(machine.cpuStartFailureCount(cpu: 1), 0)
  }

  func testAResetBeforeTheCPUArrivesStartsNothing() throws {
    let machine = try makeMachine(cpus: 3, latency: 1_000_000, counter: .manual(start: 0))
    let log = ArrivalLog()
    declareEntry(machine, log: log)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.startCPU(1, entry: Self.entry, context: 0), .success)
      XCTAssertEqual(machine.cpuPowerState(1), .onPending)
      XCTAssertTrue(machine.reset(.warm))
      // The machine is over: firmware takes no more requests on it.
      XCTAssertEqual(machine.startCPU(2, entry: Self.entry, context: 0), .denied)
    }
    machine.joinStartedCPUs()
    XCTAssertEqual(log.all.count, 0)
    XCTAssertEqual(machine.cpuPowerState(1), .off)
    XCTAssertEqual(machine.cpuStartCount(cpu: 1), 0)
    XCTAssertEqual(machine.cpuStartFailureCount(cpu: 1), 1)
    XCTAssertTrue(machine.powerOff())
  }

  func testNoCPUIsStartedOnceTheNextKernelIsEntered() throws {
    let machine = try makeMachine(cpus: 2, latency: 500, counter: .manual(start: 0))
    let log = ArrivalLog()
    declareEntry(machine, log: log, hold: false)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.startCPU(1, entry: Self.entry, context: 0), .success)
      XCTAssertEqual(machine.enterKernel(blockAddress: 0x1000, quiesceStarted: 0), .secondaryRunning)
      // Refused, so the machine goes on: the CPU arrives and goes off.
      machine.advanceCounter(by: 500)
      XCTAssertTrue(eventually { machine.cpuStartCount(cpu: 1) == 1 && machine.cpuPowerState(1) == .off })
      XCTAssertNil(machine.enterKernel(blockAddress: 0x1000, quiesceStarted: 0))
      XCTAssertEqual(machine.startCPU(1, entry: Self.entry, context: 0), .denied)
    }
    XCTAssertEqual(machine.cpuPowerState(1), .off)
    XCTAssertEqual(log.all.count, 1)
    machine.joinStartedCPUs()
    XCTAssertTrue(machine.powerOff())
  }
}
