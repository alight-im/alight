import TarwinArchHostedMachine
import TarwinSched
import XCTest

@testable import TarwinArchHostedSched

/// The scheduler's frequency control over the hosted clusters (Tarwin.md
/// section 12.7 rule 1): the passes are tarwin-sched's own, the hardware is
/// the machine's cluster model, and what is read back is the frequency the
/// machine's CPUs run at.
final class FrequencyPortTests: XCTestCase {
  private let points = [
    FrequencyPoint(hz: 100, capacity: 300_000_000, energy: 1),
    FrequencyPoint(hz: 200, capacity: 600_000_000, energy: 2),
    FrequencyPoint(hz: 300, capacity: 1_000_000_000, energy: 3),
  ]

  private func makeMachine() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)))
    let hostedPoints = try points.map {
      try XCTUnwrap(HostedOperatingPoint(hz: $0.hz, capacity: $0.capacity, powerMicrowatts: 100))
    }
    XCTAssertTrue(
      machine.installClusters([
        HostedClusterDescription(cpus: 0..<2, points: hostedPoints, transitionLatency: 7, bootPoint: 0)
      ]))
    return machine
  }

  /// Applies a pass at `now`, with the machine counter first brought to it:
  /// the scheduler's Monotonic time and the machine's counter are one clock
  /// in a composition, so they do not diverge here either. Every `now` is
  /// ahead of the one before.
  private func apply(
    _ control: inout ClusterFrequencyControl, selection: Int?, now: UInt64,
    ceiling: UInt64 = .max, machine: HostedMachine,
    hardware: inout HostedSchedulerFrequencyHardware
  ) -> ClusterFrequencyStep {
    let counter = machine.counter()
    if now > counter { machine.advanceCounter(by: now - counter) }
    return points.withUnsafeBufferPointer { buffer in
      control.apply(
        selection: selection, cluster: 0, now: now, points: buffer,
        thermalCeilingHz: ceiling, hardware: &hardware)
    }
  }

  func testAAcceptedPointMovesTheClusterAfterItsTransitionLatency() throws {
    let machine = try makeMachine()
    var hardware = HostedSchedulerFrequencyHardware(machine: machine)
    var control = ClusterFrequencyControl()

    let step = apply(&control, selection: 2, now: 1_000, machine: machine, hardware: &hardware)
    XCTAssertEqual(step.outcome, .requested(effectiveAt: 1_007))
    XCTAssertEqual(control.requestedPoint, 2)
    let underWay = try XCTUnwrap(machine.clusterFrequency(0))
    XCTAssertEqual(underWay.requestedHz, 300)
    XCTAssertEqual(underWay.deliveredHz, 100, "the boot point holds for the transition latency")
    XCTAssertEqual(underWay.changeCompletesAt, 1_007)

    machine.advanceCounter(by: 6)
    XCTAssertEqual(machine.clusterFrequency(0)?.deliveredHz, 100)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(machine.clusterFrequency(0)?.deliveredHz, 300, "the point is delivered when it completes")
    XCTAssertEqual(machine.frequency(ofCPU: 0), 300)
    XCTAssertEqual(machine.frequency(ofCPU: 1), 300)
  }

  func testAHeldPointLeavesTheHardwareAloneAndTheCeilingIsKeptInForce() throws {
    let machine = try makeMachine()
    var hardware = HostedSchedulerFrequencyHardware(machine: machine)
    var control = ClusterFrequencyControl()

    _ = apply(&control, selection: 2, now: 1_000, machine: machine, hardware: &hardware)
    machine.advanceCounter(by: 7)
    let changes = machine.frequencyChangeCount(cluster: 0)

    // The same selection again: the hardware is not asked.
    let held = apply(&control, selection: 2, now: 2_000, machine: machine, hardware: &hardware)
    XCTAssertEqual(held.outcome, .held)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 0), changes)

    // No new selection and a ceiling under the held point: the pass asks
    // for the fastest point under the ceiling instead.
    let capped = apply(&control, selection: nil, now: 3_000, ceiling: 150, machine: machine, hardware: &hardware)
    XCTAssertEqual(capped.outcome, .requested(effectiveAt: 3_007))
    XCTAssertEqual(capped.point, 0)
    machine.advanceCounter(by: 7)
    XCTAssertEqual(machine.clusterFrequency(0)?.deliveredHz, 100)

    // A ceiling under every point takes the cluster to its slowest and
    // says so, rather than leaving the ceiling exceeded.
    let unmet = apply(&control, selection: nil, now: 4_000, ceiling: 50, machine: machine, hardware: &hardware)
    XCTAssertTrue(unmet.ceilingUnmet)
    XCTAssertEqual(unmet.point, 0)
    XCTAssertEqual(machine.clusterFrequency(0)?.requestedHz, 100)
  }

  func testHardwareTheMachineRefusesIsANilAnswerAndNoRecord() throws {
    let machine = try makeMachine()
    var hardware = HostedSchedulerFrequencyHardware(machine: machine)
    var control = ClusterFrequencyControl()

    // No such cluster: the machine refuses and nothing is recorded.
    XCTAssertNil(hardware.requestFrequency(cluster: 9, hz: 100, now: 1_000))
    // A frequency that is no operating point of the cluster is refused too.
    XCTAssertNil(hardware.requestFrequency(cluster: 0, hz: 150, now: 1_000))
    XCTAssertEqual(machine.clusterFrequency(0)?.requestedHz, 100, "a refusal changes nothing")

    // An exact point is accepted and delivered after the latency.
    _ = apply(&control, selection: 1, now: 1_000, machine: machine, hardware: &hardware)
    XCTAssertEqual(control.requestedPoint, 1)
    machine.advanceCounter(by: 7)
    XCTAssertEqual(machine.clusterFrequency(0)?.deliveredHz, 200)
  }
}
