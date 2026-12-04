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

  init() {
    cells = .allocate(capacity: SchedulerPlacementBoard.cellCount(cpus: cpuCount)!)
    board = SchedulerPlacementBoard(storage: cells, cpus: cpuCount)!
    hearts = UnsafeMutablePointer<SchedulerHeart<CoordinatorMachine>>.allocate(capacity: cpuCount)
    let referenceMemory = UnsafeMutablePointer<SchedulerCPUReference<CoordinatorMachine>>.allocate(
      capacity: cpuCount)
    references = UnsafeMutableBufferPointer(start: referenceMemory, count: cpuCount)
    for i in 0..<cpuCount {
      hearts.advanced(by: i).initialize(
        to: SchedulerHeart(now: 0, identity: UInt64(i + 1), machine: CoordinatorMachine()))
      referenceMemory.advanced(by: i).initialize(
        to: SchedulerCPUReference(
          heart: hearts.advanced(by: i), cluster: 0, features: .max, capacity: 1_000,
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
  let fixture = CoordinatorFixture()
  let statesMemory: UnsafeMutableBufferPointer<EnergyClusterState>
  let domainsMemory: UnsafeMutableBufferPointer<ClusterFrequencyDomain>
  let pointsMemory: UnsafeMutableBufferPointer<FrequencyPoint>

  init?() {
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
