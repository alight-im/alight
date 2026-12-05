import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinPower
import TarwinPowerHosted
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// The hosted frequency composition over the real hosted machine: actuator
// requests write the machine's per-CPU request registers, reschedule
// interrupts make the other CPUs converge, and register loss is handled by
// the same invalidate/apply path a kernel uses.

private let counterStart: UInt64 = 1_000_000
private let transition: UInt64 = 100
private let remoteDelay: UInt64 = 700

/// One CPU run by a thread of its own, which executes what the test hands
/// it and polls its interrupts, so the order across CPUs remains explicit.
private final class RunningCPU: @unchecked Sendable {
  private let monitor = NSLock()
  private var work: [@Sendable () -> Void] = []
  private var handed = 0
  private var done = 0
  private var finished = false
  private var thread: HostedCPUThread?

  init?(_ machine: HostedMachine, cpu: Int) {
    thread = machine.start(cpu: cpu) { [self] in
      machine.restoreInterrupts(0)
      while true {
        monitor.lock()
        let job = work.isEmpty ? nil : work.removeFirst()
        let stop = finished
        monitor.unlock()
        if let job {
          job()
          monitor.lock()
          done += 1
          monitor.unlock()
        } else if stop {
          return
        }
        machine.pollInterrupts()
        usleep(50)
      }
    }
    if thread == nil { return nil }
    while !machine.isOnline(cpu) { usleep(50) }
  }

  @discardableResult
  func begin(_ body: @escaping @Sendable () -> Void) -> Int {
    monitor.lock()
    work.append(body)
    handed += 1
    let mine = handed
    monitor.unlock()
    return mine
  }

  func run(_ body: @escaping @Sendable () -> Void) {
    let mine = begin(body)
    while true {
      monitor.lock()
      let complete = done >= mine
      monitor.unlock()
      if complete { return }
      usleep(50)
    }
  }

  func stop() {
    monitor.lock()
    finished = true
    monitor.unlock()
    thread?.join()
    thread = nil
  }
}

private func waitUntil(_ condition: () -> Bool) -> Bool {
  for _ in 0..<20_000 {
    if condition() { return true }
    usleep(100)
  }
  return condition()
}

/// CPUs 0 and 1 share one request register; CPUs 2 and 3 have one each.
/// Both clusters boot at their fastest point. The second cluster's control
/// values are intentionally not ordered by frequency.
private func frequencyMachine(installControls: Bool = true) throws -> HostedMachine {
  let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, counter: .manual(start: counterStart)))
  let points = try [1_000, 2_000, 3_000].map {
    try XCTUnwrap(
      HostedOperatingPoint(
        hz: UInt64($0), capacity: UInt32($0 / 10), powerMicrowatts: UInt32($0)))
  }
  XCTAssertTrue(machine.installClusters([
    HostedClusterDescription(
      cpus: 0..<2, points: points, transitionLatency: transition, bootPoint: 2),
    HostedClusterDescription(
      cpus: 2..<4, points: points, transitionLatency: transition, bootPoint: 2),
  ]))
  if installControls {
    XCTAssertTrue(machine.installPerformanceControls([
      HostedPerformanceControlDescription(
        cluster: 0, controls: [10, 20, 30], coordination: .anyCPU),
      HostedPerformanceControlDescription(
        cluster: 1, controls: [70, 50, 90], coordination: .everyCPU),
    ]))
  }
  return machine
}

final class HostedFrequencyActuatorTests: XCTestCase {
  func testASharedRegisterIsWrittenByTheRequestingCPU() throws {
    let machine = try frequencyMachine()
    let actuator = try XCTUnwrap(
      HostedFrequencyActuator(machine: machine, remoteDelayNanoseconds: remoteDelay))
    XCTAssertNil(HostedFrequencyActuator.failure(machine: machine))

    machine.run(cpu: 0) {
      XCTAssertEqual(
        actuator.requestFrequency(cluster: 0, hz: 1_000, now: machine.counter()),
        counterStart + transition)
    }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 1), 10, "one shared register")
    XCTAssertEqual(machine.clusterFrequency(0)?.deliveredHz, 3_000)
    machine.advanceCounter(by: transition)
    XCTAssertEqual(machine.clusterFrequency(0)?.deliveredHz, 1_000)
    XCTAssertEqual(actuator.status(cluster: 0)?.requestedHz, 1_000)
    XCTAssertEqual(actuator.status(cluster: 0)?.pendingCPUs, 0)
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 0), 1)
    XCTAssertEqual(machine.clusterFrequency(1)?.deliveredHz, 3_000)
  }

  func testPerCPURegistersConvergeThroughRescheduleAndAreRewrittenAfterContextLoss() throws {
    let machine = try frequencyMachine()
    let actuator = try XCTUnwrap(
      HostedFrequencyActuator(machine: machine, remoteDelayNanoseconds: remoteDelay))
    machine.setInterruptHandler { interrupt in
      if interrupt.source == .reschedule { _ = actuator.applyPending(cpu: interrupt.cpu) }
    }
    let two = try XCTUnwrap(RunningCPU(machine, cpu: 2))
    let three = try XCTUnwrap(RunningCPU(machine, cpu: 3))
    defer {
      two.stop()
      three.stop()
    }

    let effective = Atomic<UInt64>(0)
    two.run {
      if let answer = actuator.requestFrequency(cluster: 1, hz: 1_000, now: machine.counter()) {
        effective.store(answer, ordering: .releasing)
      }
    }
    XCTAssertEqual(effective.load(ordering: .acquiring), counterStart + transition + remoteDelay)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 2), 70)
    XCTAssertTrue(waitUntil {
      machine.performanceRequest(ofCPU: 3) == 70
        && actuator.status(cluster: 1)?.pendingCPUs == 0
    })

    machine.advanceCounter(by: transition)
    XCTAssertEqual(machine.clusterFrequency(1)?.deliveredHz, 1_000)

    // CPU 3's own register is firmware state and is lost when the CPU goes
    // offline. Merely applying again changes nothing until the composition
    // invalidates the actuator's record of that register.
    three.stop()
    let again = try XCTUnwrap(RunningCPU(machine, cpu: 3))
    defer { again.stop() }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 90)
    again.run {
      XCTAssertEqual(actuator.applyPending(cpu: 3), .current)
    }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 90)
    actuator.invalidate(cpu: 3)
    again.run {
      XCTAssertEqual(actuator.applyPending(cpu: 3), .applied)
    }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 70)
  }

  func testARefusedRegisterWritePublishesNoRequestAndTheNextPassRetries() throws {
    let machine = try frequencyMachine()
    let actuator = try XCTUnwrap(
      HostedFrequencyActuator(machine: machine, remoteDelayNanoseconds: remoteDelay))
    let two = try XCTUnwrap(RunningCPU(machine, cpu: 2))
    defer { two.stop() }
    XCTAssertTrue(machine.setPerformanceRequestsRefused(true, cpu: 2))

    let answer = Atomic<UInt64>(1)
    two.run {
      answer.store(
        actuator.requestFrequency(cluster: 1, hz: 2_000, now: machine.counter()) ?? 0,
        ordering: .releasing)
    }
    XCTAssertEqual(answer.load(ordering: .acquiring), 0)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 2), 90, "nothing was written")
    XCTAssertNil(actuator.status(cluster: 1)?.requestedHz, "nothing was published")
    XCTAssertEqual(actuator.status(cluster: 1)?.refusedWrites, 1)

    XCTAssertTrue(machine.setPerformanceRequestsRefused(false, cpu: 2))
    two.run {
      answer.store(
        actuator.requestFrequency(cluster: 1, hz: 2_000, now: machine.counter()) ?? 0,
        ordering: .releasing)
    }
    XCTAssertEqual(
      answer.load(ordering: .acquiring), counterStart + transition + remoteDelay)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 2), 50)
    XCTAssertEqual(actuator.status(cluster: 1)?.requestedHz, 2_000)
    XCTAssertEqual(actuator.status(cluster: 1)?.pendingCPUs, 1, "CPU 3 still owes its register")
  }

  func testClustersWithoutRegistersAreUndrivenWithoutRenumbering() throws {
    let bare = try frequencyMachine(installControls: false)
    XCTAssertEqual(HostedFrequencyActuator.failure(machine: bare), .noPerformanceControls)
    XCTAssertNil(HostedFrequencyActuator(machine: bare, remoteDelayNanoseconds: remoteDelay))

    let machine = try frequencyMachine(installControls: false)
    XCTAssertTrue(machine.installPerformanceControls([
      HostedPerformanceControlDescription(
        cluster: 0, controls: [10, 20, 30], coordination: .anyCPU)
    ]))
    let actuator = try XCTUnwrap(
      HostedFrequencyActuator(machine: machine, remoteDelayNanoseconds: remoteDelay))
    machine.run(cpu: 0) {
      XCTAssertNotNil(actuator.requestFrequency(cluster: 0, hz: 2_000, now: machine.counter()))
    }
    machine.run(cpu: 2) {
      XCTAssertNil(actuator.requestFrequency(cluster: 1, hz: 2_000, now: machine.counter()))
    }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)
    XCTAssertNil(machine.performanceRequest(ofCPU: 2))
    XCTAssertNil(actuator.status(cluster: 1)?.requestedHz)
  }
}
