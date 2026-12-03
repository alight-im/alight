import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `PerformanceRequestPort` in tarwin-power, restated so
/// the port proves the shape without importing them.
protocol PerformanceRequestPortShape {
  func request(_ control: UInt64, cpu: Int) -> Bool
}

extension HostedPerformanceRequestHardware: PerformanceRequestPortShape {}

private let start: UInt64 = 1_000_000
private let latency: UInt64 = 100

/// One CPU run by a thread of its own, which executes what the test hands
/// it and nothing else, so the test decides the order across CPUs.
private final class RunningCPU: @unchecked Sendable {
  private let monitor = HostMonitor()
  private var work: [@Sendable () -> Void] = []
  private var handed = 0
  private var done = 0
  private var finished = false
  private var thread: HostedCPUThread?

  init?(_ machine: HostedMachine, cpu: Int) {
    thread = machine.start(cpu: cpu) { [self] in
      while true {
        monitor.lock()
        let job = work.isEmpty ? nil : work.removeFirst()
        let stop = finished
        monitor.unlock()
        if let job {
          job()
          monitor.withLock { done += 1 }
        } else if stop {
          return
        } else {
          usleep(50)
        }
      }
    }
    if thread == nil { return nil }
    while !machine.isOnline(cpu) { usleep(50) }
  }

  /// Hands the CPU `body`, to run after what it was handed before, without
  /// waiting for it.
  @discardableResult
  func begin(_ body: @escaping @Sendable () -> Void) -> Int {
    monitor.withLock {
      work.append(body)
      handed += 1
      return handed
    }
  }

  /// Runs `body` on the CPU and returns once it has.
  func run(_ body: @escaping @Sendable () -> Void) {
    let mine = begin(body)
    while monitor.withLock({ done < mine }) { usleep(50) }
  }

  /// Takes the CPU offline once it has run what it was handed.
  func stop() {
    monitor.withLock { finished = true }
    thread?.join()
    thread = nil
  }
}

final class PerformanceRequestTests: XCTestCase {
  private func waitUntil(_ condition: () -> Bool) {
    while !condition() { usleep(100) }
  }

  /// CPUs 0 and 1 share one request register; CPUs 2 and 3 have one each.
  /// Both clusters boot at their fastest point. The second cluster's
  /// control values are in no order.
  private func machine(install: Bool = true) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 5, counter: .manual(start: start)))
    let points = try [1_000, 2_000, 3_000].map {
      try XCTUnwrap(HostedOperatingPoint(hz: $0, capacity: UInt32($0 / 10), powerMicrowatts: UInt32($0)))
    }
    XCTAssertTrue(machine.installClusters([
      HostedClusterDescription(cpus: 0..<2, points: points, transitionLatency: latency, bootPoint: 2),
      HostedClusterDescription(cpus: 2..<4, points: points, transitionLatency: latency, bootPoint: 2),
    ]))
    if install {
      XCTAssertTrue(machine.installPerformanceControls([
        HostedPerformanceControlDescription(cluster: 0, controls: [10, 20, 30], coordination: .anyCPU),
        HostedPerformanceControlDescription(cluster: 1, controls: [7, 5, 9], coordination: .everyCPU),
      ]))
    }
    return machine
  }

  private func delivered(_ machine: HostedMachine, _ cluster: Int) -> UInt64? {
    machine.clusterFrequency(cluster)?.deliveredHz
  }

  func testRegistersAreDescribedOnceAfterTheClustersAndOnlyWhenWellFormed() throws {
    let bare = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let one = HostedPerformanceControlDescription(cluster: 0, controls: [1], coordination: .anyCPU)
    XCTAssertFalse(bare.installPerformanceControls([one]), "no clusters yet")

    let machine = try machine(install: false)
    func refused(_ descriptions: [HostedPerformanceControlDescription], _ why: String) {
      XCTAssertFalse(machine.installPerformanceControls(descriptions), why)
    }
    let good = HostedPerformanceControlDescription(cluster: 0, controls: [1, 2, 3], coordination: .anyCPU)
    refused([], "none")
    refused([HostedPerformanceControlDescription(cluster: 2, controls: [1, 2, 3], coordination: .anyCPU)], "no such cluster")
    refused([good, good], "named twice")
    refused([HostedPerformanceControlDescription(cluster: 0, controls: [1, 2], coordination: .anyCPU)], "a point has no value")
    refused([HostedPerformanceControlDescription(cluster: 0, controls: [1, 2, 2], coordination: .anyCPU)], "two points share a value")
    XCTAssertNil(machine.performanceControls(cluster: 0))
    XCTAssertNil(machine.performanceRequest(ofCPU: 0))
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.writePerformanceRequest(1), .refused(.noRegister))
    }

    XCTAssertTrue(machine.installPerformanceControls([good]))
    XCTAssertFalse(machine.installPerformanceControls([good]), "already described")
    XCTAssertEqual(machine.performanceControls(cluster: 0), [1, 2, 3])
    XCTAssertEqual(machine.performanceCoordination(cluster: 0), .anyCPU)
    // The cluster left out has no register, and neither has the CPU in no
    // cluster.
    XCTAssertNil(machine.performanceControls(cluster: 1))
    XCTAssertNil(machine.performanceCoordination(cluster: 1))
    XCTAssertNil(machine.performanceRequest(ofCPU: 2))
    XCTAssertNil(machine.performanceRequest(ofCPU: 4))
    XCTAssertFalse(machine.setPerformanceRequestsRefused(true, cpu: 2))
    machine.run(cpu: 2) {
      XCTAssertEqual(machine.writePerformanceRequest(1), .refused(.noRegister))
      XCTAssertNil(machine.readPerformanceRequest())
    }
    machine.run(cpu: 4) {
      XCTAssertEqual(machine.writePerformanceRequest(1), .refused(.noRegister))
    }
    // Every register starts out asking for the boot point.
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 3)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 1), 3)
    XCTAssertEqual(delivered(machine, 0), 3_000)
  }

  func testASharedRegisterChangesTheClusterFromAnyOfItsCPUs() throws {
    let machine = try machine()
    machine.run(cpu: 1) {
      XCTAssertEqual(machine.readPerformanceRequest(), 30)
      XCTAssertEqual(machine.writePerformanceRequest(10), .taken(effectiveAt: start + latency))
      XCTAssertEqual(machine.readPerformanceRequest(), 10)
    }
    // The other CPU reads the same register, and the CPU that wrote it
    // going offline does not take the request back.
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)
    XCTAssertEqual(delivered(machine, 0), 3_000, "the change takes the transition latency")
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 0), 1_000)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.readPerformanceRequest(), 10, "coming online leaves the cluster's register alone")
      XCTAssertEqual(machine.writePerformanceRequest(20), .taken(effectiveAt: start + 2 * latency))
    }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 0), 2_000)
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 0), 2)
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 1), 2, "one register")
    // The other cluster was not touched.
    XCTAssertEqual(delivered(machine, 1), 3_000)
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 2), 0)

    // A cluster-level request is a write of the same register.
    XCTAssertEqual(machine.requestFrequency(cluster: 0, hz: 1_000), .accepted(effectiveAt: start + 3 * latency))
    XCTAssertEqual(machine.performanceRequest(ofCPU: 1), 10)
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 0), 1_000)
  }

  func testAClusterOfOwnRegistersRunsAtTheHighestRequestOfTheCPUsThatExecute() throws {
    let machine = try machine()
    let two = try XCTUnwrap(RunningCPU(machine, cpu: 2))
    let three = try XCTUnwrap(RunningCPU(machine, cpu: 3))
    defer {
      two.stop()
      three.stop()
    }
    // One CPU lowering its request is not enough: the other still asks
    // for the boot point.
    two.run { XCTAssertEqual(machine.writePerformanceRequest(7), .taken(effectiveAt: start)) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 2), 7)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 9)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 1), 0)

    // Once every CPU has written it, the cluster follows.
    three.run {
      XCTAssertEqual(machine.writePerformanceRequest(5), .taken(effectiveAt: start + 2 * latency))
    }
    XCTAssertEqual(delivered(machine, 1), 3_000)
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 2_000, "the highest of 1000 and 2000")
    XCTAssertEqual(machine.frequency(ofCPU: 2), 2_000)

    three.run { _ = machine.writePerformanceRequest(7) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)

    // Raising one CPU's request raises the cluster.
    two.run { _ = machine.writePerformanceRequest(9) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000)
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 2), 2)
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 3), 2)

    // The cluster as a whole has no request to make.
    XCTAssertEqual(machine.requestFrequency(cluster: 1, hz: 1_000), .refused(.perCPURequests))
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000)
  }

  func testARequestCountsOnlyWhileItsCPUExecutes() throws {
    let machine = try machine()
    XCTAssertTrue(machine.installIdleStates([.architectural], cpus: 2..<4))
    let two = try XCTUnwrap(RunningCPU(machine, cpu: 2))
    let three = try XCTUnwrap(RunningCPU(machine, cpu: 3))
    defer { two.stop() }
    two.run { _ = machine.writePerformanceRequest(7) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000, "CPU 3 asks for the boot point")

    // CPU 3 idles: its request stops holding the cluster up, and holds it
    // up again when it wakes.
    three.begin { _ = machine.enterIdleState(0) }
    waitUntil { machine.currentIdleState(cpu: 3) == 0 }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 9, "the register kept its value")
    machine.sendReschedule(to: 3)
    three.run {}
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000)

    // So does a CPU that goes offline.
    three.stop()
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)
  }

  func testACPUComesOnlineWithFirmwaresRequest() throws {
    let machine = try machine()
    let two = try XCTUnwrap(RunningCPU(machine, cpu: 2))
    defer { two.stop() }
    two.run { _ = machine.writePerformanceRequest(7) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000, "the only CPU that executes")

    // CPU 3 comes online: until the kernel writes its register the
    // cluster runs at the boot point, above what CPU 2 was capped to.
    let three = try XCTUnwrap(RunningCPU(machine, cpu: 3))
    three.run { XCTAssertEqual(machine.readPerformanceRequest(), 9) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000)
    three.run { _ = machine.writePerformanceRequest(7) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)

    // Offline and online again: what it wrote is gone.
    three.stop()
    let again = try XCTUnwrap(RunningCPU(machine, cpu: 3))
    defer { again.stop() }
    again.run { XCTAssertEqual(machine.readPerformanceRequest(), 9) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000)
  }

  func testAnIdleStateThatLosesContextLosesTheCPUsOwnRequest() throws {
    let machine = try machine()
    let states = [
      HostedIdleState.architectural,
      try XCTUnwrap(HostedIdleState(
        entryLatency: 0, wakeLatency: 0, minResidency: 0, localTimerStops: true, losesContext: false)),
      try XCTUnwrap(HostedIdleState(
        entryLatency: 0, wakeLatency: 0, minResidency: 0, localTimerStops: true, losesContext: true)),
    ]
    XCTAssertTrue(machine.installIdleStates(states, cpus: 0..<4))
    let three = try XCTUnwrap(RunningCPU(machine, cpu: 3))
    let one = try XCTUnwrap(RunningCPU(machine, cpu: 1))
    defer {
      three.stop()
      one.stop()
    }
    three.run { _ = machine.writePerformanceRequest(7) }
    one.run { _ = machine.writePerformanceRequest(10) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)

    // A state that keeps context keeps the register.
    three.begin { _ = machine.enterIdleState(1) }
    waitUntil { machine.currentIdleState(cpu: 3) == 1 }
    machine.sendReschedule(to: 3)
    three.run {
      XCTAssertEqual(machine.readPerformanceRequest(), 7)
      // Take the interrupt, so it is not a wake pending for the next stay.
      machine.restoreInterrupts(0)
      _ = machine.maskInterrupts()
    }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)

    // A state that loses it brings the CPU back with firmware's request.
    three.begin { _ = machine.enterIdleState(2) }
    waitUntil { machine.currentIdleState(cpu: 3) == 2 }
    machine.sendReschedule(to: 3)
    three.run { XCTAssertEqual(machine.readPerformanceRequest(), 9) }
    XCTAssertEqual(machine.idleContextLossCount(cpu: 3), 1)
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 3_000, "the kernel has not written it again")
    three.run { _ = machine.writePerformanceRequest(7) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)

    // A shared register is the cluster's, not the CPU's to lose.
    one.begin { _ = machine.enterIdleState(2) }
    waitUntil { machine.currentIdleState(cpu: 1) == 2 }
    machine.sendReschedule(to: 1)
    one.run { XCTAssertEqual(machine.readPerformanceRequest(), 10) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 0), 1_000)
  }

  func testARefusedWriteChangesNothing() throws {
    let machine = try machine()
    let hardware = HostedPerformanceRequestHardware(machine: machine)
    XCTAssertEqual(machine.writePerformanceRequest(10), .refused(.notOnCPU))
    XCTAssertNil(machine.readPerformanceRequest())
    XCTAssertFalse(hardware.request(10, cpu: 0), "off a CPU")
    XCTAssertEqual(machine.foreignPerformanceRequestCount, 1)

    machine.run(cpu: 0) {
      // A value that asks for no point, here the other cluster's.
      XCTAssertEqual(machine.writePerformanceRequest(7), .refused(.noSuchControl))
      XCTAssertFalse(hardware.request(11, cpu: 0))
      // No CPU writes another's register.
      XCTAssertFalse(hardware.request(10, cpu: 1))
      XCTAssertFalse(hardware.request(7, cpu: 2))
    }
    XCTAssertEqual(machine.refusedPerformanceRequestCount, 2)
    XCTAssertEqual(machine.foreignPerformanceRequestCount, 3)

    // Firmware that answers with an error, on one CPU.
    XCTAssertTrue(machine.setPerformanceRequestsRefused(true, cpu: 2))
    machine.run(cpu: 2) {
      XCTAssertEqual(machine.writePerformanceRequest(7), .refused(.notTaken))
      XCTAssertFalse(hardware.request(7, cpu: 2))
      XCTAssertEqual(machine.readPerformanceRequest(), 9)
    }
    XCTAssertEqual(machine.refusedPerformanceRequestCount, 4)
    machine.run(cpu: 3) { XCTAssertTrue(hardware.request(7, cpu: 3), "the other CPU's firmware answers") }

    machine.advanceCounter(by: latency)
    for cpu in 0..<4 { XCTAssertEqual(machine.performanceRequestWriteCount(cpu: cpu), cpu == 3 ? 1 : 0) }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 30)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 2), 9)
    XCTAssertEqual(delivered(machine, 0), 3_000)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 0), 0)

    // It answers again.
    XCTAssertTrue(machine.setPerformanceRequestsRefused(false, cpu: 2))
    machine.run(cpu: 2) {
      XCTAssertTrue(hardware.request(5, cpu: 2))
      XCTAssertEqual(machine.readPerformanceRequest(), 5)
    }
  }

  func testAWriteAfterAResetIsRefused() throws {
    let machine = try machine()
    let results = Recorder<HostedPerformanceRequestResult>()
    machine.run(cpu: 0) {
      machine.reset(.warm)
      results.append(machine.writePerformanceRequest(10))
    }
    XCTAssertEqual(results.values, [.refused(.machineReset)])
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 30)
  }

  func testTheHardwareLimitHoldsACoordinatedClusterToo() throws {
    let machine = try machine()
    let two = try XCTUnwrap(RunningCPU(machine, cpu: 2))
    defer { two.stop() }
    XCTAssertTrue(machine.imposeFrequencyLimit(cluster: 1, hz: 1_500))
    XCTAssertEqual(delivered(machine, 1), 1_000)
    two.run { _ = machine.writePerformanceRequest(5) }
    machine.advanceCounter(by: latency)
    XCTAssertEqual(delivered(machine, 1), 1_000)
    XCTAssertEqual(machine.clusterFrequency(1)?.requestedHz, 2_000)
    XCTAssertTrue(machine.imposeFrequencyLimit(cluster: 1, hz: nil))
    XCTAssertEqual(delivered(machine, 1), 2_000)
  }

  /// What a missed write costs: a cluster whose second CPU was never
  /// written draws the boot point's power for both CPUs.
  func testAMissedWriteShowsOnTheEnergyMeter() throws {
    func energy(writeBoth: Bool) throws -> UInt64 {
      let machine = try machine()
      let two = try XCTUnwrap(RunningCPU(machine, cpu: 2))
      let three = try XCTUnwrap(RunningCPU(machine, cpu: 3))
      defer {
        two.stop()
        three.stop()
      }
      two.run { _ = machine.writePerformanceRequest(7) }
      if writeBoth { three.run { _ = machine.writePerformanceRequest(7) } }
      machine.advanceCounter(by: latency)
      let before = try XCTUnwrap(machine.clusterEnergyMicrojoules(1))
      machine.advanceCounter(by: 10_000_000_000)
      return try XCTUnwrap(machine.clusterEnergyMicrojoules(1)) - before
    }
    let capped = try energy(writeBoth: true)
    let missed = try energy(writeBoth: false)
    XCTAssertGreaterThan(capped, 0)
    XCTAssertEqual(missed, capped * 3, "3000 Hz against 1000 Hz, power in proportion")
  }
}
