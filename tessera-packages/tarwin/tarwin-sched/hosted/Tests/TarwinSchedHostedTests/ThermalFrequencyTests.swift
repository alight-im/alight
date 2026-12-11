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
  /// When set, requests above this frequency are refused even though lower
  /// ones are accepted, as hardware that cannot complete a large transition
  /// but can still reach a conservative point does.
  var acceptingAtMost: UInt64?
  var requests: [(cluster: UInt32, hz: UInt64)] = []

  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    requests.append((cluster, hz))
    if refusing { return nil }
    if let acceptingAtMost, hz > acceptingAtMost { return nil }
    return hosted.requestFrequency(cluster: cluster, hz: hz, now: now)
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
    /// the pass; every CPU the pass names then takes its reschedule
    /// interrupt, and the hardware's transition latency passes.
    func pass(at millidegrees: Int?) -> ClusterThermalFrequencyStep {
      var named: [Int] = []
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
              boostPolicy: boost, hardware: &hardware, reschedule: { named.append($0) })
          }
        }
      }
      for cpu in named {
        machine.run(cpu: cpu) { _ = queues.hearts[cpu].dispatch(now: machine.counter()) }
      }
      machine.advanceCounter(by: 500)
      return step
    }
    /// The thread CPU 7 runs, nil when it idles.
    func utilityCPU() -> UInt64? {
      let running = queues.hearts[7].running
      return running == 0 ? nil : running
    }
    func restricted(_ step: ClusterThermalFrequencyStep) -> [Bool] {
      [SchedClass.background, SchedClass.utility, SchedClass.initiated, SchedClass.interactive]
        .map { step.throttle.capPpb(for: $0) != nil }
    }

    // Three CPUs of the cluster run Default work and the fourth Utility.
    for cpu in 4..<7 { queues.run(thread: UInt64(cpu), qos: SchedClass.normal, on: cpu) }
    queues.run(thread: 7, qos: SchedClass.utility, on: 7)

    // Cool: the load gets the cluster's fastest point and no class is held
    // back.
    let cool = pass(at: 40_000)
    XCTAssertEqual(cool.band, .nominal)
    XCTAssertTrue(cool.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 3_200)
    XCTAssertEqual(restricted(cool), [false, false, false, false])
    XCTAssertEqual(utilityCPU(), 7)

    // Warm: the frequency is capped first, and only the frequency.
    let warm = pass(at: 75_000)
    XCTAssertEqual(warm.band, .fair)
    XCTAssertTrue(warm.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 2_400)
    XCTAssertEqual(restricted(warm), [false, false, false, false])
    XCTAssertEqual(utilityCPU(), 7)

    // Hot while the hardware refuses to change: the cluster still runs
    // above the cap, so the next step of the order is taken at once.
    hardware.refusing = true
    let refused = pass(at: 90_000)
    XCTAssertEqual(refused.band, .serious)
    XCTAssertEqual(refused.frequency.outcome, .refused)
    XCTAssertFalse(refused.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 2_400)
    XCTAssertEqual(restricted(refused), [true, true, true, false])
    XCTAssertEqual(refused.throttled?.complete, true)

    // The hardware follows again: the cap is kept, Background and Utility
    // are restricted, UserInitiated is not yet.
    hardware.refusing = false
    let hot = pass(at: 90_000)
    XCTAssertEqual(hot.band, .serious)
    XCTAssertTrue(hot.ceilingKept)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 1_600)
    XCTAssertEqual(restricted(hot), [true, true, false, false])

    // The cluster's run queues enforce it: the Utility thread, which has
    // had more than its share of the window, is off its CPU and the
    // Default threads run on.
    XCTAssertNil(utilityCPU())
    XCTAssertEqual(queues.hearts[4].running, 4)

    // A refusal with the cluster already under the cap takes no further
    // step, and caps that did not change ask no run queue again.
    hardware.refusing = true
    let settled = pass(at: 90_000)
    XCTAssertTrue(settled.ceilingKept)
    XCTAssertEqual(restricted(settled), [true, true, false, false])
    XCTAssertNil(settled.throttled)
    hardware.refusing = false

    // Critical: the slowest point, and UserInitiated capped as well;
    // UserInteractive never is.
    let critical = pass(at: 96_000)
    XCTAssertEqual(critical.band, .critical)
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)
    XCTAssertEqual(restricted(critical), [true, true, true, false])

    // Cooling lifts the caps: the Utility thread runs again, and with the
    // whole load back the cluster is served at full speed.
    let cooled = pass(at: 40_000)
    XCTAssertEqual(cooled.band, .nominal)
    XCTAssertEqual(restricted(cooled), [false, false, false, false])
    XCTAssertEqual(cooled.throttled?.complete, true)
    XCTAssertEqual(utilityCPU(), 7)
    // The governor follows the measured load, which was three CPUs of four
    // while the thread was held; it is back at the fastest point within a
    // few windows of full load.
    var windows = 0
    while machine.frequency(ofCPU: 4) != 3_200, windows < 32 {
      XCTAssertEqual(pass(at: 40_000).band, .nominal)
      windows += 1
    }
    XCTAssertEqual(machine.frequency(ofCPU: 4), 3_200)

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

  /// Frequency escalation is not only a class-cap escalation: when the
  /// hardware refuses the measured band's higher ceiling but accepts the
  /// next rung's lower one, the same serialized pass asks again at the lower
  /// frequency before installing that rung's work restrictions.
  func testEscalationRetriesFrequencyAtTheLowerCeiling() throws {
    let machine = try machine()
    let queues = HostedRunQueues(machine: machine)
    let table = try XCTUnwrap(machine.schedulerNormalizedFrequencyPoints(cluster: 1))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
    let limits = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 3_200, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800, windowNs: 10_000_000,
      utilityBackgroundNs: 1_000_000, userInitiatedNs: 5_000_000))
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 8)
    var thermal = ClusterThermalFrequency(limits: limits, now: machine.counter())
    var hardware = RefusableHardware(hosted: HostedFrequencyHardware(machine: machine))
    hardware.acceptingAtMost = 800
    machine.advanceCounter(by: 1_000_000)
    let now = machine.counter()
    let evaluation = ThermalZoneEvaluation(
      band: .serious, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)

    let step = samples.withUnsafeMutableBufferPointer { samples in
      table.withUnsafeBufferPointer { points in
        queues.withCoordinator { coordinator in
          thermal.pass(
            coordinator: coordinator, cluster: 1, now: now, evaluation: evaluation,
            utilizationSamples: samples, workIntervalPpb: 1_000_000_000, points: points,
            boostPolicy: boost, hardware: &hardware, reschedule: { _ in })
        }
      }
    }
    machine.advanceCounter(by: 500)

    XCTAssertEqual(step.band, .serious)
    XCTAssertEqual(step.enforcementBand, .critical)
    XCTAssertEqual(step.ceilingHz, 800)
    XCTAssertTrue(step.ceilingKept)
    XCTAssertEqual(hardware.requests.map { $0.hz }, [1_600, 800])
    XCTAssertEqual(machine.frequency(ofCPU: 4), 800)
    XCTAssertNotNil(step.throttle.initiatedCapPpb)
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
    var named: [Int] = []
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
            named.removeAll(keepingCapacity: true)
            let began = clock.now
            let step = thermal.pass(
              coordinator: coordinator, cluster: 0, now: now, evaluation: evaluation,
              utilizationSamples: samples, workIntervalPpb: 0, points: points,
              boostPolicy: boost, hardware: &hardware, reschedule: { named.append($0) })
            let took = clock.now - began
            guard step.ceilingKept else { throw XCTSkip("the pass did not keep its ceiling") }
            let ns = UInt64(took.components.seconds) * 1_000_000_000
              + UInt64(took.components.attoseconds / 1_000_000_000)
            best = min(best, ns)
            // The band changes every pass and three of four changes change
            // the caps; the CPUs named then choose again, as they would on
            // their reschedule interrupt.
            for cpu in named {
              machine.run(cpu: cpu) { _ = queues.hearts[cpu].dispatch(now: machine.counter()) }
            }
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
