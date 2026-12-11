import Foundation
import TarwinArchHostedMachine
import TarwinPower
import TarwinSchedHosted
import XCTest

private let frequencyCounterStart = UInt64(1_000)
private let frequencyTransition = UInt64(40)
private let frequencyRemoteDelay = UInt64(7)

/// CPUs 0 and 1 share one request register; CPUs 2 and 3 have one each.
/// Both clusters boot at their fastest point. The second cluster's control
/// values intentionally do not ascend with frequency.
private func kernelFrequencyMachine(installControls: Bool = true) throws -> HostedMachine {
  let machine = try XCTUnwrap(
    HostedMachine(cpuCount: 4, counter: .manual(start: frequencyCounterStart)))
  let points = try [1_000, 2_000, 3_000].map {
    try XCTUnwrap(
      HostedOperatingPoint(
        hz: UInt64($0), capacity: UInt32($0 / 10), powerMicrowatts: UInt32($0)))
  }
  XCTAssertTrue(machine.installClusters([
    HostedClusterDescription(
      cpus: 0..<2, points: points, transitionLatency: frequencyTransition, bootPoint: 2),
    HostedClusterDescription(
      cpus: 2..<4, points: points, transitionLatency: frequencyTransition, bootPoint: 2),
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

final class HostedKernelFrequencyActuatorTests: XCTestCase {
  func testSharedRegisterBoundaryIsStagedThenObservedOncePerCPU() throws {
    let machine = try kernelFrequencyMachine()
    let actuator = try XCTUnwrap(
      HostedKernelFrequencyActuator(
        machine: machine, remoteDelayNanoseconds: frequencyRemoteDelay))
    XCTAssertEqual(actuator.certifiedFrequencyHz(on: 0), 3_000)
    XCTAssertEqual(actuator.certifiedFrequencyHz(on: 1), 3_000)

    let effectiveAt = try XCTUnwrap(machine.run(cpu: 0) {
      actuator.requestFrequency(cluster: 0, hz: 1_000, now: machine.counter())
    })
    XCTAssertEqual(effectiveAt, frequencyCounterStart + frequencyTransition)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 1), 10, "one shared register")
    XCTAssertEqual(
      actuator.certifiedFrequencyHz(on: 0), 1_000,
      "the writing CPU's accepted control point is its current certified evidence")
    XCTAssertEqual(
      actuator.certifiedFrequencyHz(on: 1), 3_000,
      "the shared-register member keeps its old evidence until its own drain")

    var first: [UInt64] = []
    var second: [UInt64] = []
    var sharedObservation: [UInt64] = []
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      actuator.applyPendingFrequency(on: 0) { first.append($0) }
    })
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      actuator.applyPendingFrequency(on: 0) { second.append($0) }
    })
    _ = try XCTUnwrap(machine.run(cpu: 1) {
      actuator.applyPendingFrequency(on: 1) { sharedObservation.append($0) }
    })

    XCTAssertEqual(first, [1_000])
    XCTAssertEqual(second, [], "the local write is reported exactly once")
    XCTAssertEqual(
      sharedObservation, [1_000],
      "the other CPU observes the accepted shared frequency on its own pass")
    XCTAssertEqual(actuator.certifiedFrequencyHz(on: 1), 1_000)
    XCTAssertEqual(actuator.certifiedFrequencyHz(on: 4), 0)
    XCTAssertEqual(actuator.status(cluster: 0)?.requestedHz, 1_000)
    XCTAssertEqual(actuator.status(cluster: 0)?.pendingCPUs, 0)
  }

  func testEveryCPUCatchUpDoesNotFabricateSupersededWrites() throws {
    let machine = try kernelFrequencyMachine()
    let actuator = try XCTUnwrap(
      HostedKernelFrequencyActuator(
        machine: machine, remoteDelayNanoseconds: frequencyRemoteDelay))

    _ = try XCTUnwrap(machine.run(cpu: 2) {
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 1, hz: 1_000, now: machine.counter()))
      var local: [UInt64] = []
      XCTAssertEqual(
        actuator.applyPendingFrequency(on: 2, report: { local.append($0) }), .current)
      XCTAssertEqual(local, [1_000])
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 1, hz: 2_000, now: machine.counter()))
      local.removeAll()
      XCTAssertEqual(
        actuator.applyPendingFrequency(on: 2, report: { local.append($0) }), .current)
      XCTAssertEqual(local, [2_000])
    })
    XCTAssertEqual(machine.performanceRequest(ofCPU: 2), 50)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 90, "CPU 3 still holds its boot request")

    var caughtUp: [UInt64] = []
    let outcome = try XCTUnwrap(machine.run(cpu: 3) {
      actuator.applyPendingFrequency(on: 3) { caughtUp.append($0) }
    })
    XCTAssertEqual(outcome, .applied)
    XCTAssertEqual(
      caughtUp, [2_000],
      "CPU 3 never wrote the superseded 1,000 request, so it never crossed that boundary")
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 50)

    var again: [UInt64] = []
    _ = try XCTUnwrap(machine.run(cpu: 3) {
      actuator.applyPendingFrequency(on: 3) { again.append($0) }
    })
    XCTAssertEqual(again, [], "catch-up boundaries are consumed exactly once")
    XCTAssertEqual(actuator.status(cluster: 1)?.pendingCPUs, 0)
  }

  func testSeveralLocalWritesBeforeOneDrainKeepTheirOrder() throws {
    let machine = try kernelFrequencyMachine()
    let actuator = try XCTUnwrap(
      HostedKernelFrequencyActuator(
        machine: machine, remoteDelayNanoseconds: frequencyRemoteDelay))

    _ = try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 0, hz: 1_000, now: machine.counter()))
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 0, hz: 2_000, now: machine.counter()))
    })

    var drained: [UInt64] = []
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      actuator.applyPendingFrequency(on: 0) { drained.append($0) }
    })
    XCTAssertEqual(drained, [1_000, 2_000])
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)
  }

  func testBoundaryRingOverflowReportsMalformedCompositionFailClosed() throws {
    let machine = try kernelFrequencyMachine()
    let actuator = try XCTUnwrap(
      HostedKernelFrequencyActuator(
        machine: machine, remoteDelayNanoseconds: frequencyRemoteDelay,
        boundaryCapacityPerCPU: 1))

    _ = try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 0, hz: 1_000, now: machine.counter()))
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 0, hz: 2_000, now: machine.counter()))
    })

    var drained: [UInt64] = []
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      actuator.applyPendingFrequency(on: 0) { drained.append($0) }
    })
    XCTAssertEqual(
      drained, [1_000, 0],
      "the valid boundary is preserved and zero marks the lost evidence rather than hiding it")
  }

  func testInvalidationRewritesOnlyPerCPURequestRegisters() throws {
    let machine = try kernelFrequencyMachine()
    let actuator = try XCTUnwrap(
      HostedKernelFrequencyActuator(
        machine: machine, remoteDelayNanoseconds: frequencyRemoteDelay))

    _ = try XCTUnwrap(machine.run(cpu: 2) {
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 1, hz: 1_000, now: machine.counter()))
      var local: [UInt64] = []
      actuator.applyPendingFrequency(on: 2) { local.append($0) }
      XCTAssertEqual(local, [1_000])
    })
    var remote: [UInt64] = []
    _ = try XCTUnwrap(machine.run(cpu: 3) {
      actuator.applyPendingFrequency(on: 3) { remote.append($0) }
    })
    XCTAssertEqual(remote, [1_000])

    // Put CPU 3 through a power-down idle state. Firmware restores its own
    // boot request while the CPU is away; the register still contains the
    // accepted 1,000 MHz control before the stay and the boot control after
    // it. The actuator invalidation below is therefore rewriting exact lost
    // hardware state, not merely exercising an actuator flag.
    let deep = try XCTUnwrap(HostedIdleState(
      entryLatency: 20, wakeLatency: 80, minResidency: 200,
      localTimerStops: false, losesContext: true))
    XCTAssertTrue(machine.installIdleStates([.architectural, deep], cpus: 3..<4))
    nonisolated(unsafe) var idleResult: HostedIdleResult?
    let idleThread = try XCTUnwrap(machine.start(cpu: 3) {
      // Entering this CPU again reset its register to firmware's boot
      // value, so make the accepted 1,000 MHz request from the same CPU
      // context that then enters the power-down state. Draining it before
      // the stay leaves only the post-invalidation rewrite to report.
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 1, hz: 1_000, now: machine.counter()))
      var beforeIdle: [UInt64] = []
      _ = actuator.applyPendingFrequency(on: 3) { beforeIdle.append($0) }
      XCTAssertEqual(beforeIdle, [1_000])
      XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 70)
      XCTAssertTrue(machine.armDeadline(machine.counter() + 100))
      idleResult = machine.enterIdleState(1)
    })
    while machine.currentIdleState(cpu: 3) == nil { usleep(100) }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 70)
    machine.advanceCounter(by: 1_000)
    idleThread.join()
    guard case .stayed(let stay) = try XCTUnwrap(idleResult) else {
      return XCTFail("the power-down idle state was refused")
    }
    XCTAssertTrue(stay.entered)
    XCTAssertTrue(stay.contextLost)
    XCTAssertEqual(machine.idleContextLossCount(cpu: 3), 1)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 90, "firmware's boot point")

    actuator.invalidate(cpu: 3)
    var rewritten: [UInt64] = []
    var writesAtApply = UInt64(0)
    let outcome = try XCTUnwrap(machine.run(cpu: 3) {
      writesAtApply = machine.performanceRequestWriteCount(cpu: 3)
      return actuator.applyPendingFrequency(on: 3) { rewritten.append($0) }
    })
    XCTAssertEqual(outcome, .applied)
    XCTAssertEqual(rewritten, [1_000])
    XCTAssertEqual(machine.performanceRequest(ofCPU: 3), 70)
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 3), writesAtApply + 1)

    _ = try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 0, hz: 1_000, now: machine.counter()))
      var local: [UInt64] = []
      actuator.applyPendingFrequency(on: 0) { local.append($0) }
      XCTAssertEqual(local, [1_000])
    })
    let sharedWritesBefore = machine.performanceRequestWriteCount(cpu: 0)
    actuator.invalidate(cpu: 0)
    var sharedBoundaries: [UInt64] = []
    let sharedOutcome = try XCTUnwrap(machine.run(cpu: 0) {
      actuator.applyPendingFrequency(on: 0) { sharedBoundaries.append($0) }
    })
    XCTAssertEqual(sharedOutcome, .current)
    XCTAssertEqual(sharedBoundaries, [], "a shared register is not lost with one CPU")
    XCTAssertEqual(machine.performanceRequestWriteCount(cpu: 0), sharedWritesBefore)
  }

  func testClustersWithoutRegistersStayUnrenumberedAndUndriven() throws {
    let machine = try kernelFrequencyMachine(installControls: false)
    XCTAssertNil(
      HostedKernelFrequencyActuator(
        machine: machine, remoteDelayNanoseconds: frequencyRemoteDelay))
    XCTAssertEqual(
      HostedKernelFrequencyActuator.failure(machine: machine), .noPerformanceControls)

    XCTAssertTrue(machine.installPerformanceControls([
      HostedPerformanceControlDescription(
        cluster: 0, controls: [10, 20, 30], coordination: .anyCPU)
    ]))
    let actuator = try XCTUnwrap(
      HostedKernelFrequencyActuator(
        machine: machine, remoteDelayNanoseconds: frequencyRemoteDelay))
    XCTAssertEqual(actuator.controlPointFrequency(cluster: 0, notAbove: 1_500), 1_000)

    _ = try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertNotNil(
        actuator.requestFrequency(cluster: 0, hz: 2_000, now: machine.counter()))
    })
    _ = try XCTUnwrap(machine.run(cpu: 2) {
      XCTAssertNil(
        actuator.requestFrequency(cluster: 1, hz: 2_000, now: machine.counter()))
    })
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)
    XCTAssertNil(machine.performanceRequest(ofCPU: 2))
    XCTAssertNil(actuator.status(cluster: 1)?.requestedHz)
  }
}
