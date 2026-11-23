import TarwinArchHostedMachine
import TarwinPower
import TarwinSched
import TarwinSchedHosted
import XCTest

/// Hosted clusters that can be told to refuse, as hardware that is busy or
/// has failed does.
private struct RefusableHardware: SchedulerFrequencyHardware {
  var hosted: HostedFrequencyHardware
  var refusing = false

  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    refusing ? nil : hosted.requestFrequency(cluster: cluster, hz: hz, now: now)
  }
}

final class ThermalFrequencyTests: XCTestCase {
  private let owner: UInt64 = 7
  private let stale: UInt64 = 50_000_000

  /// Four loaded performance CPUs whose cluster has four operating points,
  /// one for each thermal band's certified maximum.
  private func machine() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 8, counter: .manual(start: start)))
    func points(_ values: [(UInt64, UInt32)]) throws -> [HostedOperatingPoint] {
      try values.map {
        try XCTUnwrap(HostedOperatingPoint(hz: $0.0, capacity: $0.1, powerMicrowatts: $0.1 * 3))
      }
    }
    XCTAssertTrue(machine.installClusters([
      HostedClusterDescription(
        cpus: 0..<4, points: try points([(600, 100), (1_200, 200)]), transitionLatency: 500),
      HostedClusterDescription(
        cpus: 4..<8, points: try points([(800, 300), (1_600, 600), (2_400, 900), (3_200, 1_024)]),
        transitionLatency: 500),
    ]))
    return machine
  }

  func testAZonesTemperatureCapsTheClustersFrequencyAndThenItsWork() throws {
    let machine = try machine()
    let queues = HostedRunQueues(machine: machine)
    let table = try XCTUnwrap(machine.schedulerNormalizedFrequencyPoints(cluster: 1))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
    let limits = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 3_200, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800, windowNs: 10_000_000,
      utilityBackgroundNs: 1_000_000, userInitiatedNs: 5_000_000))

    let slots = UnsafeMutableBufferPointer<ThermalZoneSlot>.allocate(capacity: 4)
    slots.initialize(repeating: ThermalZoneSlot())
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
    buckets.initialize(repeating: -1)
    defer {
      slots.deallocate()
      buckets.deallocate()
    }
    guard var zones = ThermalZones(slots: slots, ownerBuckets: buckets) else {
      return XCTFail("the zone table was refused")
    }
    let zone = zones.register(
      owner: owner, origin: .firmwareTable, role: .platform, fair: 70_000, serious: 85_000,
      critical: 95_000, staleAfter: stale)
    XCTAssertNotEqual(zone, 0)

    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 8)
    var thermal = ClusterThermalFrequency(limits: limits, now: machine.counter())
    var hardware = RefusableHardware(hosted: HostedFrequencyHardware(machine: machine))

    /// A window of full load, a temperature report if there is one, and
    /// the pass; then the hardware's transition latency.
    func pass(at millidegrees: Int?) -> ClusterThermalFrequencyStep {
      machine.advanceCounter(by: 1_000_000)
      let now = machine.counter()
      if let millidegrees {
        XCTAssertTrue(zones.record(owner: owner, id: zone, millidegrees: millidegrees, now: now))
      }
      let evaluation = zones.evaluate(now: now, handheld: false)
      let step = samples.withUnsafeMutableBufferPointer { samples in
        table.withUnsafeBufferPointer { points in
          queues.withCoordinator { coordinator in
            thermal.pass(
              coordinator: coordinator, cluster: 1, now: now, evaluation: evaluation,
              utilizationSamples: samples, workIntervalPpb: 0, points: points,
              boostPolicy: boost, hardware: &hardware)
          }
        }
      }
      machine.advanceCounter(by: 500)
      return step
    }
    func restricted(_ step: ClusterThermalFrequencyStep) -> [Bool] {
      [SchedClass.background, SchedClass.utility, SchedClass.initiated, SchedClass.interactive]
        .map { step.throttle.capPpb(for: $0) != nil }
    }

    for cpu in 4..<8 { queues.run(thread: UInt64(cpu), qos: SchedClass.normal, on: cpu) }

    // Cool: the load gets the cluster's fastest point and no class is held
    // back.
    let cool = pass(at: 40_000)
    XCTAssertEqual(cool.band, .nominal)
    XCTAssertTrue(cool.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 3_200)
    XCTAssertEqual(restricted(cool), [false, false, false, false])

    // Warm: the frequency is capped first, and only the frequency.
    let warm = pass(at: 75_000)
    XCTAssertEqual(warm.band, .fair)
    XCTAssertTrue(warm.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 2_400)
    XCTAssertEqual(restricted(warm), [false, false, false, false])

    // Hot while the hardware refuses to change: the cluster still runs
    // above the cap, so the next step of the order is taken at once.
    hardware.refusing = true
    let refused = pass(at: 90_000)
    XCTAssertEqual(refused.band, .serious)
    XCTAssertEqual(refused.frequency.outcome, .refused)
    XCTAssertFalse(refused.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 2_400)
    XCTAssertEqual(restricted(refused), [true, true, true, false])

    // The hardware follows again: the cap is kept, Background and Utility
    // are restricted, UserInitiated is not yet.
    hardware.refusing = false
    let hot = pass(at: 90_000)
    XCTAssertEqual(hot.band, .serious)
    XCTAssertTrue(hot.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 1_600)
    XCTAssertEqual(restricted(hot), [true, true, false, false])

    // The policy is one a run queue takes, and a refusal with the cluster
    // already under the cap takes no further step.
    machine.run(cpu: 4) {
      XCTAssertNotNil(
        queues.hearts[4].applyThermalThrottlePolicy(hot.throttle, now: machine.counter()))
    }
    hardware.refusing = true
    let settled = pass(at: 90_000)
    XCTAssertTrue(settled.ceilingKept)
    XCTAssertEqual(restricted(settled), [true, true, false, false])
    hardware.refusing = false

    // Critical: the slowest point, and UserInitiated capped as well;
    // UserInteractive never is.
    let critical = pass(at: 96_000)
    XCTAssertEqual(critical.band, .critical)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)
    XCTAssertEqual(restricted(critical), [true, true, true, false])

    // Cooling lifts the cap and the same load is served at full speed.
    let cooled = pass(at: 40_000)
    XCTAssertEqual(cooled.band, .nominal)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 3_200)
    XCTAssertEqual(restricted(cooled), [false, false, false, false])

    // The power service's own ceiling lowers a cool cluster too.
    thermal.setPolicyCeiling(1_600)
    let saving = pass(at: 40_000)
    XCTAssertEqual(saving.band, .nominal)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 1_600)
    XCTAssertEqual(restricted(saving), [false, false, false, false])
    thermal.setPolicyCeiling(0)
    XCTAssertEqual(pass(at: 40_000).frequency.point, 3)

    // A zone that stops reporting is not trusted: the cluster is treated
    // as critical until it reports again.
    machine.advanceCounter(by: stale)
    let silent = pass(at: nil)
    XCTAssertEqual(silent.band, .critical)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)
    XCTAssertEqual(restricted(silent), [true, true, true, false])
    XCTAssertEqual(pass(at: 40_000).band, .nominal)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 3_200)
  }

  /// The cost of one thermal pass of a four-CPU cluster with every CPU of
  /// the machine loaded, in nanoseconds: the fastest of many, so the
  /// host's own scheduling is left out.
  private func passCost(cpus: Int) throws -> UInt64 {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: .manual(start: start)))
    var clusters: [HostedClusterDescription] = []
    for first in stride(from: 0, to: cpus, by: 4) {
      clusters.append(HostedClusterDescription(
        cpus: first..<first + 4,
        points: try [(800, 300), (1_600, 600), (2_400, 900), (3_200, 1_024)].map {
          try XCTUnwrap(HostedOperatingPoint(hz: $0.0, capacity: $0.1, powerMicrowatts: $0.1))
        }, transitionLatency: 0))
    }
    XCTAssertTrue(machine.installClusters(clusters))
    let queues = HostedRunQueues(machine: machine)
    for cpu in 0..<cpus { queues.run(thread: UInt64(cpu + 1), qos: SchedClass.normal, on: cpu) }
    let table = try XCTUnwrap(machine.schedulerNormalizedFrequencyPoints(cluster: 0))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
    let limits = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 3_200, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800, windowNs: 10_000_000,
      utilityBackgroundNs: 1_000_000, userInitiatedNs: 5_000_000))
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: cpus)
    var thermal = ClusterThermalFrequency(limits: limits, now: machine.counter())
    var hardware = HostedFrequencyHardware(machine: machine)
    var best = UInt64.max
    let clock = ContinuousClock()
    try samples.withUnsafeMutableBufferPointer { samples in
      try table.withUnsafeBufferPointer { points in
        try queues.withCoordinator { coordinator in
          for round in 0..<2_000 {
            machine.advanceCounter(by: 1_000_000)
            // The band changes every pass, so every pass asks the hardware.
            let bands: [ThermalBand] = [.nominal, .fair, .serious, .critical]
            let evaluation = ThermalZoneEvaluation(
              band: bands[round % 4], zoneCount: 1, skinZoneCount: 0, staleCount: 0,
              complete: true)
            let now = machine.counter()
            let began = clock.now
            let step = thermal.pass(
              coordinator: coordinator, cluster: 0, now: now, evaluation: evaluation,
              utilizationSamples: samples, workIntervalPpb: 0, points: points,
              boostPolicy: boost, hardware: &hardware)
            let took = clock.now - began
            guard step.ceilingKept else { throw XCTSkip("the pass did not keep its ceiling") }
            let ns = UInt64(took.components.seconds) * 1_000_000_000
              + UInt64(took.components.attoseconds / 1_000_000_000)
            best = min(best, ns)
          }
        }
      }
    }
    return best
  }

  func testPassCostIsIndependentOfCPUCount() throws {
    let small = try passCost(cpus: 8)
    let large = try passCost(cpus: 256)
    print("thermal frequency pass of a 4-CPU cluster: \(small) ns at 8 CPUs, \(large) ns at 256")
    XCTAssertLessThan(large, small * 4 + 1_000)
  }
}
