import TarwinSched
import XCTest

@testable import TarwinSchedEnergy

// Behavioral tests for SchedulerEnergyCoordinator: the composition of
// frequency control, coordinated performance-state tables and thermal
// runtime caps (Tarwin sections 12.7 and 26.4).

private final class CoordinatorMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  func schedulerEvent(_ event: SchedulerEvent) {}
}

private struct RecordingHardware: SchedulerFrequencyHardware {
  var requests: [(cluster: UInt32, hz: UInt64)] = []
  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    requests.append((cluster, hz))
    return now
  }
}

private struct RefusingHardware: SchedulerFrequencyHardware {
  var requests: [(cluster: UInt32, hz: UInt64)] = []
  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    requests.append((cluster, hz))
    return nil
  }
}

private struct DelayedHardware: SchedulerFrequencyHardware {
  var requests: [(cluster: UInt32, hz: UInt64)] = []
  let latency: UInt64
  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    requests.append((cluster, hz))
    return now + latency
  }
}

private final class CoordinatorFixture {
  let cpuCount = 2
  let hearts: UnsafeMutablePointer<SchedulerHeart<CoordinatorMachine>>
  let references: UnsafeMutableBufferPointer<SchedulerCPUReference<CoordinatorMachine>>
  let cells: UnsafeMutableBufferPointer<SchedulerPlacementCell>
  let board: SchedulerPlacementBoard

  // One cluster, two CPUs, three coordinated points.
  let points: [FrequencyPoint] = [
    FrequencyPoint(hz: 500_000_000, capacity: 300_000_000, energy: 20),
    FrequencyPoint(hz: 1_000_000_000, capacity: 600_000_000, energy: 45),
    FrequencyPoint(hz: 2_000_000_000, capacity: 1_000_000_000, energy: 100),
  ]
  var domains: [ClusterFrequencyDomain] {
    var domain = ClusterFrequencyDomain()
    domain.cluster = 0
    domain.cpuCount = 2
    domain.pointOffset = 0
    domain.pointCount = 3
    domain.maximumFrequencyHz = 2_000_000_000
    domain.maximumMachineCapacityPpb = 2_000_000_000
    return [domain]
  }

  init(firstCapacity: UInt32 = 1_000, secondCapacity: UInt32 = 1_000) {
    cells = .allocate(capacity: SchedulerPlacementBoard.cellCount(cpus: cpuCount)!)
    board = SchedulerPlacementBoard(storage: cells, cpus: cpuCount)!
    hearts = UnsafeMutablePointer<SchedulerHeart<CoordinatorMachine>>.allocate(capacity: cpuCount)
    let referenceMemory = UnsafeMutablePointer<SchedulerCPUReference<CoordinatorMachine>>.allocate(
      capacity: cpuCount)
    references = UnsafeMutableBufferPointer(start: referenceMemory, count: cpuCount)
    let capacities = [firstCapacity, secondCapacity]
    for i in 0..<cpuCount {
      hearts.advanced(by: i).initialize(
        to: SchedulerHeart(now: 0, identity: UInt64(i + 1), machine: CoordinatorMachine()))
      referenceMemory.advanced(by: i).initialize(
        to: SchedulerCPUReference(
          heart: hearts.advanced(by: i), cluster: 0, features: .max, capacity: capacities[i],
          energy: 10, efficiency: false, isolatedSiblings: false))
    }
  }

  deinit {
    for i in 0..<cpuCount {
      hearts.advanced(by: i).deinitialize(count: 1)
      references.baseAddress?.advanced(by: i).deinitialize(count: 1)
    }
    hearts.deallocate()
    references.baseAddress?.deallocate()
    cells.deallocate()
  }
}

private func testLadder() -> ThermalResponseLadder? {
  ThermalResponseLadder(
    nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    fair: ThermalResponseStep(
      frequencyCeilingPpb: 800_000_000, backgroundCapPpb: 500_000_000),
    serious: ThermalResponseStep(
      frequencyCeilingPpb: 500_000_000, backgroundCapPpb: 250_000_000,
      utilityCapPpb: 500_000_000),
    critical: ThermalResponseStep(
      frequencyCeilingPpb: 250_000_000, backgroundCapPpb: 100_000_000,
      utilityCapPpb: 250_000_000, initiatedCapPpb: 500_000_000))
}

private final class CoordinatorHarness {
  let fixture: CoordinatorFixture
  let statesMemory: UnsafeMutableBufferPointer<EnergyClusterState>
  let domainsMemory: UnsafeMutableBufferPointer<ClusterFrequencyDomain>
  let pointsMemory: UnsafeMutableBufferPointer<FrequencyPoint>

  init?(fixture: CoordinatorFixture = CoordinatorFixture()) {
    self.fixture = fixture
    statesMemory = .allocate(capacity: 1)
    domainsMemory = .allocate(capacity: 1)
    pointsMemory = .allocate(capacity: 3)
    let domain = fixture.domains[0]
    domainsMemory[0] = domain
    for i in fixture.points.indices { pointsMemory[i] = fixture.points[i] }
  }

  deinit {
    statesMemory.deallocate()
    domainsMemory.deallocate()
    pointsMemory.deallocate()
  }

  func withCoordinator<Result>(
    _ body: (borrowing SchedulerEnergyCoordinator, borrowing SchedulerSMPCoordinator<CoordinatorMachine>) throws -> Result
  ) rethrows -> Result {
    guard let ladder = testLadder(),
      let energy = SchedulerEnergyCoordinator(
        states: statesMemory,
        domains: UnsafeBufferPointer(domainsMemory),
        points: UnsafeBufferPointer(pointsMemory),
        ladder: ladder, throttleWindowNS: 100_000_000),
      let smp = SchedulerSMPCoordinator(
        cpus: UnsafeBufferPointer(rebasing: fixture.references[..<fixture.cpuCount]),
        board: fixture.board)
    else { preconditionFailure("valid harness storage failed validation") }
    return try body(energy, smp)
  }
}

final class EnergyCoordinatorTests: XCTestCase {
  private func noBoost() throws -> FrequencyBoostPolicy {
    try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
  }

  func testNominalStartWaitsForFrequencyEvidenceBeforeHeadroom() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = RecordingHardware()
    try harness.withCoordinator { energy, smp in
      let reaction = try XCTUnwrap(energy.reaction(cluster: 0))
      XCTAssertNil(reaction.throttlePolicy)
      XCTAssertFalse(reaction.frequencyEnforced)
      XCTAssertFalse(reaction.placementHeadroom)
      XCTAssertEqual(reaction.frequencyCeilingHz, 2_000_000_000)
      XCTAssertFalse(energy.thermalHeadroom(cluster: 0))
      // Unknown clusters fail closed.
      XCTAssertNil(energy.reaction(cluster: 7))
      XCTAssertFalse(energy.thermalHeadroom(cluster: 7))

      // Once the first frequency pass is accepted and in effect, the
      // unconstrained nominal reaction has the positive enforcement evidence
      // placement requires.
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      let step = samples.withUnsafeMutableBufferPointer { samples in
        energy.runFrequencyPass(
          scheduler: smp, cluster: 0, now: 1_000, utilizationSamples: samples,
          workIntervalPpb: 0, boostPolicy: policy, hardware: &hardware)
      }
      XCTAssertNotNil(step)
      let after = try XCTUnwrap(energy.reaction(cluster: 0))
      XCTAssertTrue(after.frequencyEnforced)
      XCTAssertTrue(after.placementHeadroom)
      XCTAssertTrue(energy.thermalHeadroom(cluster: 0))
    }
  }

  func testPressureCapsTheFrequencyPassAtTheReactionCeiling() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = RecordingHardware()
    // Both CPUs busy so the governor wants the fastest point.
    XCTAssertTrue(harness.fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(harness.fixture.hearts.advanced(by: 1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(harness.fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(harness.fixture.hearts.advanced(by: 1).pointee.wake(2, now: 0), .leftIdle(to: 2))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      let outcome = samples.withUnsafeMutableBufferPointer { samples in
        energy.applyThermalPressure(
          scheduler: smp, cluster: 0, pressure: .serious, now: 1_000,
          utilizationSamples: samples, workIntervalPpb: 0, boostPolicy: policy,
          hardware: &hardware, reschedule: { _ in })
      }
      let result = try XCTUnwrap(outcome)
      // Serious caps the cluster at 50% of 2 GHz: 1 GHz, the middle point.
      let reaction = try XCTUnwrap(energy.reaction(cluster: 0))
      XCTAssertEqual(reaction.frequencyCeilingHz, 1_000_000_000)
      XCTAssertFalse(hardware.requests.isEmpty)
      for request in hardware.requests {
        XCTAssertLessThanOrEqual(request.hz, 1_000_000_000)
      }
      // The throttle step installed the class caps of the serious rung.
      XCTAssertNotNil(result.throttleStep)
      XCTAssertFalse(reaction.placementHeadroom)
    }
  }

  func testRefusedFrequencyEvidenceEscalatesEnforcementWithoutChangingMeasurement() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = RefusingHardware()
    // Make the governor want a fast point so the thermal passes make real
    // frequency requests rather than holding an already-efficient idle point.
    XCTAssertTrue(harness.fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(harness.fixture.hearts.advanced(by: 1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(harness.fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(harness.fixture.hearts.advanced(by: 1).pointee.wake(2, now: 0), .leftIdle(to: 2))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      let outcome = samples.withUnsafeMutableBufferPointer { samples in
        energy.applyThermalPressure(
          scheduler: smp, cluster: 0, pressure: .fair, now: 1_000,
          utilizationSamples: samples, workIntervalPpb: 0, boostPolicy: policy,
          hardware: &hardware, reschedule: { _ in })
      }
      let result = try XCTUnwrap(outcome)
      XCTAssertEqual(result.reaction.measuredLevel, .fair)
      XCTAssertEqual(result.reaction.level, .critical)
      XCTAssertTrue(result.reaction.escalated)
      XCTAssertFalse(result.reaction.frequencyEnforced)
      // Critical is the first rung whose policy caps UserInitiated; observing
      // that cap proves enforcement reached the final compensating step while
      // the measured band remained Fair.
      XCTAssertNotNil(result.reaction.throttlePolicy?.initiatedCapPpb)
      // Fair, Serious and Critical each receive one bounded frequency pass.
      XCTAssertEqual(hardware.requests.count, 3)
      XCTAssertTrue(hardware.requests.allSatisfy { $0.cluster == 0 })
    }
  }

  func testLateFrequencyEvidenceLiftsEscalationToMeasuredPressure() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = DelayedHardware(latency: 500)
    XCTAssertTrue(harness.fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(harness.fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      let outcome = samples.withUnsafeMutableBufferPointer { samples in
        energy.applyThermalPressure(
          scheduler: smp, cluster: 0, pressure: .fair, now: 1_000,
          utilizationSamples: samples, workIntervalPpb: 0, boostPolicy: policy,
          hardware: &hardware, reschedule: { _ in })
      }
      let initial = try XCTUnwrap(outcome)
      XCTAssertEqual(initial.reaction.measuredLevel, .fair)
      XCTAssertEqual(initial.reaction.level, .critical)
      XCTAssertTrue(initial.reaction.escalated)
      XCTAssertNotNil(initial.reaction.throttlePolicy?.initiatedCapPpb)

      let early = energy.refreshThermalPressureEnforcement(
        scheduler: smp, cluster: 0, now: 1_499, reschedule: { _ in })
      guard case .awaitingFrequencyEvidence(let awaiting)? = early else {
        XCTFail("future frequency evidence lifted the escalation early")
        return
      }
      XCTAssertEqual(awaiting.level, .critical)
      XCTAssertEqual(energy.reaction(cluster: 0)?.level, .critical)
      XCTAssertNotNil(smp.thermalThrottle(cluster: 0)?.initiatedCapPpb)

      let refresh = energy.refreshThermalPressureEnforcement(
        scheduler: smp, cluster: 0, now: 1_500, reschedule: { _ in })
      guard case .lifted(let reaction, let throttle)? = refresh else {
        XCTFail("certified in-force frequency evidence did not lift the escalation")
        return
      }
      XCTAssertEqual(throttle.refused, 0)
      XCTAssertEqual(reaction.measuredLevel, .fair)
      XCTAssertEqual(reaction.level, .fair)
      XCTAssertFalse(reaction.escalated)
      XCTAssertTrue(reaction.frequencyEnforced)
      XCTAssertEqual(reaction.throttlePolicy?.backgroundCapPpb, 500_000_000)
      XCTAssertNil(reaction.throttlePolicy?.initiatedCapPpb)
      XCTAssertEqual(energy.reaction(cluster: 0), reaction)
      XCTAssertNil(smp.thermalThrottle(cluster: 0)?.initiatedCapPpb)
    }
  }

  func testPeriodicFrequencyPassLiftsEscalationBeforeRaisingInsideMeasuredCeiling() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = DelayedHardware(latency: 500)
    XCTAssertTrue(harness.fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(harness.fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      let outcome = samples.withUnsafeMutableBufferPointer { samples in
        energy.applyThermalPressure(
          scheduler: smp, cluster: 0, pressure: .fair, now: 1_000,
          utilizationSamples: samples, workIntervalPpb: 0, boostPolicy: policy,
          hardware: &hardware, reschedule: { _ in })
      }
      XCTAssertEqual(try XCTUnwrap(outcome).reaction.level, .critical)

      let step = samples.withUnsafeMutableBufferPointer { samples in
        energy.runFrequencyPassAfterThermalRefresh(
          scheduler: smp, cluster: 0, now: 1_500, utilizationSamples: samples,
          workIntervalPpb: 1_000_000_000, boostPolicy: policy,
          hardware: &hardware, reschedule: { _ in })
      }
      XCTAssertNotNil(step)
      XCTAssertEqual(energy.reaction(cluster: 0)?.level, .fair)
      XCTAssertEqual(energy.reaction(cluster: 0)?.measuredLevel, .fair)
      XCTAssertNil(smp.thermalThrottle(cluster: 0)?.initiatedCapPpb)
      XCTAssertEqual(hardware.requests.last?.hz, 1_000_000_000)
    }
  }

  func testCapacityWeightedPressureEscalationLiftsOnLateFrequencyEvidence() throws {
    let fixture = CoordinatorFixture(firstCapacity: 250_000_000, secondCapacity: 1_000_000_000)
    let harness = try XCTUnwrap(CoordinatorHarness(fixture: fixture))
    var hardware = DelayedHardware(latency: 300)
    XCTAssertTrue(fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: fixture.cpuCount)
      let heads: [UInt16] = [0]
      let next: [UInt16] = [1, UInt16.max]
      let policy = try noBoost()
      let outcome = samples.withUnsafeMutableBufferPointer { samples in
        heads.withUnsafeBufferPointer { heads in
          next.withUnsafeBufferPointer { next in
            energy.applyCapacityWeightedThermalPressure(
              scheduler: smp,
              cpus: UnsafeBufferPointer(rebasing: fixture.references[..<fixture.cpuCount]),
              cluster: 0, pressure: .fair, now: 1_000,
              utilizationSamples: samples, clusterHeads: heads, nextCPU: next,
              workIntervalPpb: 0, boostPolicy: policy,
              hardware: &hardware, reschedule: { _ in })
          }
        }
      }
      let initial = try XCTUnwrap(outcome)
      XCTAssertEqual(initial.reaction.measuredLevel, .fair)
      XCTAssertEqual(initial.reaction.level, .critical)

      let refresh = energy.refreshThermalPressureEnforcement(
        scheduler: smp, cluster: 0, now: 1_300, reschedule: { _ in })
      guard case .lifted(let reaction, _)? = refresh else {
        XCTFail("capacity-weighted escalation did not recover on late frequency evidence")
        return
      }
      XCTAssertEqual(reaction.level, .fair)
      XCTAssertEqual(reaction.measuredLevel, .fair)
      XCTAssertTrue(reaction.frequencyEnforced)
    }
  }

  func testThermalEnforcementRefreshLeavesAnUnescalatedReactionUntouched() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = RecordingHardware()
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      _ = samples.withUnsafeMutableBufferPointer { samples in
        energy.runFrequencyPass(
          scheduler: smp, cluster: 0, now: 100, utilizationSamples: samples,
          workIntervalPpb: 0, boostPolicy: policy, hardware: &hardware)
      }
      let before = try XCTUnwrap(energy.reaction(cluster: 0))
      let refresh = energy.refreshThermalPressureEnforcement(
        scheduler: smp, cluster: 0, now: 200, reschedule: { _ in })
      guard case .unescalated(let reaction)? = refresh else {
        XCTFail("an unescalated reaction was not reported unchanged")
        return
      }
      XCTAssertEqual(reaction, before)
      XCTAssertEqual(energy.reaction(cluster: 0), before)
    }
  }

  func testEscalationThenRecoveryRestoresUnrestrictedNominal() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = RecordingHardware()
    XCTAssertTrue(harness.fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(harness.fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      for level in [ThermalPressureLevel.serious, .critical] {
        _ = samples.withUnsafeMutableBufferPointer { samples in
          energy.applyThermalPressure(
            scheduler: smp, cluster: 0, pressure: level, now: 1_000,
            utilizationSamples: samples, workIntervalPpb: 0, boostPolicy: policy,
            hardware: &hardware, reschedule: { _ in })
        }
      }
      var critical = try XCTUnwrap(energy.reaction(cluster: 0))
      XCTAssertEqual(critical.level, .critical)
      XCTAssertNotNil(critical.throttlePolicy)
      // Recovery to nominal: no throttle, headroom restored.
      _ = samples.withUnsafeMutableBufferPointer { samples in
        energy.applyThermalPressure(
          scheduler: smp, cluster: 0, pressure: .nominal, now: 2_000,
          utilizationSamples: samples, workIntervalPpb: 0, boostPolicy: policy,
          hardware: &hardware, reschedule: { _ in })
      }
      critical = try XCTUnwrap(energy.reaction(cluster: 0))
      XCTAssertEqual(critical.level, .nominal)
      XCTAssertNil(critical.throttlePolicy)
      XCTAssertTrue(critical.placementHeadroom)
    }
  }

  func testPlacementEnvironmentCarriesTheClustersOwnPressure() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = RecordingHardware()
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let policy = try noBoost()
      // Establish positive nominal frequency evidence first; before that
      // even a cool cluster has no placement headroom.
      _ = samples.withUnsafeMutableBufferPointer { samples in
        energy.runFrequencyPass(
          scheduler: smp, cluster: 0, now: 100, utilizationSamples: samples,
          workIntervalPpb: 0, boostPolicy: policy, hardware: &hardware)
      }
      let before = energy.placementEnvironment(cluster: 0, online: true, runningSiblingJob: 0)
      XCTAssertTrue(before.thermalHeadroom)
      _ = samples.withUnsafeMutableBufferPointer { samples in
        energy.applyThermalPressure(
          scheduler: smp, cluster: 0, pressure: .fair, now: 1_000,
          utilizationSamples: samples, workIntervalPpb: 0, boostPolicy: policy,
          hardware: &hardware, reschedule: { _ in })
      }
      // Fair imposes a frequency ceiling: thermal pressure exists, so no
      // discretionary Utility migration onto this cluster's cores.
      let after = energy.placementEnvironment(cluster: 0, online: true, runningSiblingJob: 0)
      XCTAssertFalse(after.thermalHeadroom)
      XCTAssertTrue(after.online)
    }
  }

  func testCapacityWeightedUtilizationFollowsMachineCapacityShare() throws {
    for (cpu, expected) in [(0, UInt32(200_000_000)), (1, UInt32(800_000_000))] {
      let fixture = CoordinatorFixture(firstCapacity: 250_000_000, secondCapacity: 1_000_000_000)
      XCTAssertTrue(fixture.hearts.advanced(by: cpu).pointee.create(id: 1, qos: SchedClass.normal))
      XCTAssertEqual(fixture.hearts.advanced(by: cpu).pointee.wake(1, now: 0), .leftIdle(to: 1))
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: fixture.cpuCount)
      let heads: [UInt16] = [0]
      let next: [UInt16] = [1, UInt16.max]
      let measured = samples.withUnsafeMutableBufferPointer { samples in
        heads.withUnsafeBufferPointer { heads in
          next.withUnsafeBufferPointer { next in
            measureCapacityWeightedClusterUtilizationPpb(
              cpus: UnsafeBufferPointer(rebasing: fixture.references[..<fixture.cpuCount]),
              cluster: 0, now: 1_000, samples: samples,
              clusterHeads: heads, nextCPU: next)
          }
        }
      }
      XCTAssertEqual(measured, expected)
    }
  }

  func testMalformedWeightedMembershipConsumesNoPublishedSamples() throws {
    let fixture = CoordinatorFixture(firstCapacity: 250_000_000, secondCapacity: 1_000_000_000)
    XCTAssertTrue(fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: fixture.cpuCount)
    let heads: [UInt16] = [0]
    // CPU zero points back to itself: the chain never terminates.
    let next: [UInt16] = [0, UInt16.max]
    let measured = samples.withUnsafeMutableBufferPointer { samples in
      heads.withUnsafeBufferPointer { heads in
        next.withUnsafeBufferPointer { next in
          measureCapacityWeightedClusterUtilizationPpb(
            cpus: UnsafeBufferPointer(rebasing: fixture.references[..<fixture.cpuCount]),
            cluster: 0, now: 1_000, samples: samples,
            clusterHeads: heads, nextCPU: next)
        }
      }
    }
    XCTAssertNil(measured)
    XCTAssertTrue(samples.allSatisfy { $0 == nil })
  }

  func testCapacityWeightedFrequencyPassDoesNotRaiseFrequencyForOnlyASmallCPU() throws {
    let fixture = CoordinatorFixture(firstCapacity: 250_000_000, secondCapacity: 1_000_000_000)
    let harness = try XCTUnwrap(CoordinatorHarness(fixture: fixture))
    var hardware = RecordingHardware()
    XCTAssertTrue(fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: fixture.cpuCount)
      let heads: [UInt16] = [0]
      let next: [UInt16] = [1, UInt16.max]
      let policy = try noBoost()
      let step = samples.withUnsafeMutableBufferPointer { samples in
        heads.withUnsafeBufferPointer { heads in
          next.withUnsafeBufferPointer { next in
            energy.runCapacityWeightedFrequencyPass(
              scheduler: smp,
              cpus: UnsafeBufferPointer(rebasing: fixture.references[..<fixture.cpuCount]),
              cluster: 0, now: 1_000, utilizationSamples: samples,
              clusterHeads: heads, nextCPU: next,
              workIntervalPpb: 0, boostPolicy: policy, hardware: &hardware)
          }
        }
      }
      XCTAssertNotNil(step)
      // One busy small CPU is one fifth of this heterogeneous cluster's
      // invariant work capacity. It therefore fits the energy-cheapest
      // coordinated point, where an unweighted one-of-two measurement would
      // demand half the machine and require a faster point.
      XCTAssertEqual(hardware.requests.first?.hz, 500_000_000)
      let reaction = try XCTUnwrap(energy.reaction(cluster: 0))
      XCTAssertTrue(reaction.frequencyEnforced)
      XCTAssertTrue(reaction.placementHeadroom)
    }
  }

  func testCapacityWeightedThermalPressureUsesTheSameUtilizationDefinition() throws {
    let fixture = CoordinatorFixture(firstCapacity: 250_000_000, secondCapacity: 1_000_000_000)
    let harness = try XCTUnwrap(CoordinatorHarness(fixture: fixture))
    var hardware = RecordingHardware()
    XCTAssertTrue(fixture.hearts.advanced(by: 0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(fixture.hearts.advanced(by: 0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: fixture.cpuCount)
      let heads: [UInt16] = [0]
      let next: [UInt16] = [1, UInt16.max]
      let policy = try noBoost()
      let outcome = samples.withUnsafeMutableBufferPointer { samples in
        heads.withUnsafeBufferPointer { heads in
          next.withUnsafeBufferPointer { next in
            energy.applyCapacityWeightedThermalPressure(
              scheduler: smp,
              cpus: UnsafeBufferPointer(rebasing: fixture.references[..<fixture.cpuCount]),
              cluster: 0, pressure: .serious, now: 1_000,
              utilizationSamples: samples, clusterHeads: heads, nextCPU: next,
              workIntervalPpb: 0, boostPolicy: policy,
              hardware: &hardware, reschedule: { _ in })
          }
        }
      }
      let result = try XCTUnwrap(outcome)
      XCTAssertNotNil(result.throttleStep)
      // Serious leaves the cheapest point below its frequency ceiling. The
      // small CPU's capacity-weighted demand fits there; unweighted demand
      // would have selected the faster middle point.
      XCTAssertEqual(hardware.requests.first?.hz, 500_000_000)
      XCTAssertEqual(result.reaction.level, .serious)
      XCTAssertTrue(result.reaction.frequencyEnforced)
    }
  }

  func testCapacityWeightedThermalPressureKeepsCeilingWhenMeasurementIsInvalid() throws {
    let harness = try XCTUnwrap(CoordinatorHarness())
    var hardware = RecordingHardware()
    try harness.withCoordinator { energy, smp in
      var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
      let heads: [UInt16] = [0]
      // A cyclic membership chain is invalid utilization evidence. It must
      // not prevent the thermal frequency ceiling from being enforced.
      let next: [UInt16] = [0, UInt16.max]
      let policy = try noBoost()
      let outcome = samples.withUnsafeMutableBufferPointer { samples in
        heads.withUnsafeBufferPointer { heads in
          next.withUnsafeBufferPointer { next in
            energy.applyCapacityWeightedThermalPressure(
              scheduler: smp,
              cpus: UnsafeBufferPointer(rebasing: harness.fixture.references[..<2]),
              cluster: 0, pressure: .serious, now: 1_000,
              utilizationSamples: samples, clusterHeads: heads, nextCPU: next,
              workIntervalPpb: 0, boostPolicy: policy,
              hardware: &hardware, reschedule: { _ in })
          }
        }
      }
      let result = try XCTUnwrap(outcome)
      // Serious caps the 2 GHz domain at 1 GHz. With no usable selection the
      // control still chooses the fastest coordinated point under that cap.
      XCTAssertEqual(hardware.requests.first?.hz, 1_000_000_000)
      XCTAssertTrue(result.reaction.frequencyEnforced)
      XCTAssertNotNil(result.throttleStep)
    }
  }

  func testMalformedCoordinationIsRefused() {
    // A domain whose maximum frequency disagrees with its strongest point
    // cannot coordinate truthfully.
    let states: UnsafeMutableBufferPointer<EnergyClusterState> = .allocate(capacity: 1)
    let domains: UnsafeMutableBufferPointer<ClusterFrequencyDomain> = .allocate(capacity: 1)
    let points: UnsafeMutableBufferPointer<FrequencyPoint> = .allocate(capacity: 2)
    defer { states.deallocate(); domains.deallocate(); points.deallocate() }
    var domain = ClusterFrequencyDomain()
    domain.cluster = 0
    domain.cpuCount = 1
    domain.pointOffset = 0
    domain.pointCount = 2
    domain.maximumFrequencyHz = 999
    domains[0] = domain
    points[0] = FrequencyPoint(hz: 100, capacity: 500_000_000, energy: 1)
    points[1] = FrequencyPoint(hz: 200, capacity: 1_000_000_000, energy: 2)
    guard let ladder = testLadder() else { XCTFail("ladder"); return }
    let refused: Bool = {
      guard let _ = SchedulerEnergyCoordinator(
        states: states, domains: UnsafeBufferPointer(domains),
        points: UnsafeBufferPointer(points), ladder: ladder, throttleWindowNS: 100_000_000)
      else { return true }
      return false
    }()
    XCTAssertTrue(refused)
  }
}
