import Foundation
import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedKernel
import TarwinSchedHosted
import TarwinTime
import XCTest

/// Fixed two-vCPU guest machine used only to prove the scheduler platform's
/// paravirtual waiting edge. Directed yield is deliberately not honoured by
/// the test hypervisor: the observable behavioral fact is therefore the hint
/// itself, rather than a coincidental reschedule caused by the hint.
private final class HostedParavirtualSpinFixture: @unchecked Sendable {
  let machine: HostedMachine
  let tables: HostedKernelSchedulerTables
  let records: UnsafeMutableBufferPointer<KernelSchedulerThread>

  init?() {
    guard let machine = HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)),
      machine.installHypervisor(HostedHypervisor(
        signature: "KVMKVMKVM", features: [.stealTime, .yield],
        honoursDirectedYield: false))
    else { return nil }
    self.machine = machine

    guard let boost = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
      deadline: 0)
    else { return nil }
    let latency = IdleLatencyPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
      deadline: 0)
    guard let tables = HostedKernelSchedulerTables(
      machine: machine, frequencyBoost: boost,
      idlePower: [[0], [0]], idleLatencyPolicy: latency)
    else { return nil }
    self.tables = tables

    records = UnsafeMutableBufferPointer<KernelSchedulerThread>.allocate(capacity: 2)
    records.initialize(repeating: KernelSchedulerThread())
  }

  deinit {
    records.deinitialize()
    records.deallocate()
  }
}

private enum HostedParavirtualSpinOwner: HostedKernelSchedulerOwner {
  static let fixture: HostedParavirtualSpinFixture = {
    guard let fixture = HostedParavirtualSpinFixture() else {
      fatalError("valid hosted paravirtual spin fixture refused")
    }
    return fixture
  }()

  static var machine: HostedMachine { fixture.machine }
  static var schedulerTables: HostedKernelSchedulerTables { fixture.tables }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread < UInt64(fixture.records.count) else { return nil }
    return fixture.records.baseAddress?.advanced(by: Int(thread))
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }
  static func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {}
  static func workIntervalThreadExited(_ thread: UInt64) {}
  static func beginCPUAccountingRun(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? { nil }
  static func endCPUAccountingRun(_ run: CPUTimeRun, counter: UInt64) -> Bool { false }
  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }
  static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? { nil }
  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }
  static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>
  ) {}
  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("hosted paravirtual spin fixture fault: \(fault)")
  }
}

private typealias HostedParavirtualSpinPlatform =
  HostedKernelSchedulerPlatform<HostedParavirtualSpinOwner>

private final class HostedSpinFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  func set() {
    lock.lock()
    value = true
    lock.unlock()
  }

  var isSet: Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

/// Section 23.7 at the scheduler boundary: a runnable CPU waiting for a
/// thread to leave another vCPU must not keep spinning when the host proves
/// that other vCPU is preempted. The hosted composition turns exactly that
/// positive evidence into a directed yield; absent evidence remains the
/// architectural pause and emits no hint.
final class HostedParavirtualSpinTests: XCTestCase {
  func testSchedulerSpinWaitYieldsOnlyToPositivePreemptedHolderEvidence() throws {
    let machine = HostedParavirtualSpinOwner.machine
    let running = HostedSpinFlag()
    let done = HostedSpinFlag()
    let worker = try XCTUnwrap(machine.start(cpu: 1) {
      machine.enableStealTime()
      machine.restoreInterrupts(0)
      running.set()
      while !done.isSet { machine.pollInterrupts() }
    })
    let startLimit = hostMonotonicNanos() + 1_000_000_000
    while !running.isSet, hostMonotonicNanos() < startLimit { usleep(100) }
    XCTAssertTrue(running.isSet)

    XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: 1_000_000_000))
    XCTAssertEqual(machine.isPreempted(cpu: 1), true)
    let before = machine.yieldHintCount

    let entered = machine.run(cpu: 0) {
      HostedParavirtualSpinPlatform.spinWait(on: 1, spins: 0)
      // No evidence for the caller's own running CPU and no evidence for an
      // invalid index may become a hypervisor hint.
      HostedParavirtualSpinPlatform.spinWait(on: 0, spins: 0)
      HostedParavirtualSpinPlatform.spinWait(on: 99, spins: 0)
      return true
    } ?? false
    XCTAssertTrue(entered, "spin fixture CPU 0 refused entry")

    XCTAssertEqual(machine.yieldHintCount, before + 1)
    XCTAssertEqual(
      machine.isPreempted(cpu: 1), true,
      "the test hypervisor deliberately records but does not honor the directed yield")

    XCTAssertTrue(machine.hypervisorSchedule(cpu: 1))
    done.set()
    worker.join()
  }
}
