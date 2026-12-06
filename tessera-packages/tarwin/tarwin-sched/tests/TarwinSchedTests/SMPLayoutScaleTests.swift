@testable import TarwinSched
import XCTest

/// Machine-composition validation and layout at the section 32 CPU ceiling.
/// Composition runs once per boot, but on a machine of thousands of logical
/// CPUs a quadratic validation or class-numbering pass is minutes of boot
/// time, so the scans are indexed and these tests pin both their exact
/// outcomes and their scale (TS-109).
final class SMPLayoutScaleTests: XCTestCase {
  /// Uniform machine of `count` logical CPUs, `perCluster` to a cluster.
  private func uniformTopology(_ count: Int, perCluster: Int, efficiency: Bool = false)
    -> [SMPTopology]
  {
    (0..<count).map { i in
      SMPTopology(cluster: UInt32(i / perCluster), energy: 20, efficiency: efficiency)
    }
  }

  private func composeOutcome(
    _ fixture: SMPFixture
  ) -> Bool {
    let cpus = UnsafeBufferPointer(rebasing: fixture.references[..<fixture.count])
    guard let coordinator = SchedulerSMPCoordinator(cpus: cpus, board: fixture.placement.board)
    else { return false }
    return coordinator.count == fixture.count
  }

  /// A heart supplied for two logical CPUs is refused wherever in the input
  /// the pair sits: the duplicate check must not depend on the pair being
  /// close enough for a pairwise scan to matter.
  func testCompositionRefusesDuplicateHeartsHoweverFarApart() {
    let count = 1_024
    for pair in [(0, 1), (3, 1_020), (1_023, 0)] {
      let fixture = SMPFixture(uniformTopology(count, perCluster: 4))
      let original = fixture.references[pair.1]
      fixture.references[pair.1] = SchedulerCPUReference(
        heart: fixture.heart(pair.0), cluster: original.cluster,
        features: original.features, capacity: original.capacity, energy: original.energy,
        efficiency: original.efficiency, isolatedSiblings: original.isolatedSiblings)
      XCTAssertFalse(composeOutcome(fixture), "duplicate heart pair \(pair) was accepted")
    }
  }

  /// Distinct hearts at distinct addresses are accepted however many the
  /// machine carries: the index must never confuse two live hearts.
  func testCompositionAcceptsDistinctHeartsAtScale() {
    let fixture = SMPFixture(uniformTopology(2_048, perCluster: 4))
    XCTAssertTrue(composeOutcome(fixture))
  }

  /// A machine whose every CPU is its own placement class composes exactly:
  /// class numbering is in order of first appearance, so wake placement on
  /// such a machine still offers its CPUs. This is the adversarial input of
  /// representative-scanning class numbering.
  func testCompositionWithEveryCPUItsOwnClassStillPlacesWakes() {
    let count = 512
    let topology = (0..<count).map { i in
      SMPTopology(cluster: UInt32(i / 4), capacity: UInt32(1_000 + i), energy: 20)
    }
    let fixture = SMPFixture(topology)
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(0).pointee.assignJob(1, job: 7))
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: count / 4)
    slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      for c in 0..<count / 4 {
        XCTAssertTrue(ledger.addCluster(UInt32(c), capacityPpb: 64_000_000_000))
      }
      fixture.withCoordinator { coordinator in
        fixture.environments().withUnsafeBufferPointer { environments in
          let outcome = coordinator.wake(
            thread: 1, resident: 0, now: 10, job: 7, requiredFeatures: 0, demand: 100,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, environments: environments,
            ledger: &ledger, migrateMachineFrame: { _, _, _ in true })
          if case .rejected = outcome {
            return XCTFail("an all-distinct-class machine refused a wake: \(outcome)")
          }
        }
      }
    }
  }

  /// Composition of a realistic large machine: clusters of four, two
  /// placement classes (efficiency and performance) alternating by cluster.
  func testMachineCompositionBenchmarkAtMaximumScale() {
    let count = SchedulerSMPCoordinator<SMPMachine>.maximumCPUs
    var topology: [SMPTopology] = []
    topology.reserveCapacity(count)
    for i in 0..<count {
      topology.append(SMPTopology(
        cluster: UInt32(i / 4), energy: 20, efficiency: (i / 4) % 2 == 0))
    }
    let fixture = SMPFixture(topology)
    let cpus = UnsafeBufferPointer(rebasing: fixture.references[..<count])
    measureOperations {
      guard let coordinator = SchedulerSMPCoordinator(cpus: cpus, board: fixture.placement.board)
      else { return XCTFail("the maximum-scale realistic machine was refused") }
      XCTAssertEqual(coordinator.count, count)
      XCTAssertTrue(coordinator.hasEfficiencyCores)
    }
  }

  /// Composition of the adversarial machine: every logical CPU its own
  /// placement class at the section 32 ceiling.
  func testMachineCompositionBenchmarkWithEveryCPUItsOwnClass() {
    let count = SchedulerSMPCoordinator<SMPMachine>.maximumCPUs
    let topology = (0..<count).map { i in
      SMPTopology(cluster: UInt32(i / 4), capacity: UInt32(1_000 + i), energy: 20)
    }
    let fixture = SMPFixture(topology)
    let cpus = UnsafeBufferPointer(rebasing: fixture.references[..<count])
    measureOperations {
      guard let coordinator = SchedulerSMPCoordinator(cpus: cpus, board: fixture.placement.board)
      else { return XCTFail("the maximum-scale all-distinct-class machine was refused") }
      XCTAssertEqual(coordinator.count, count)
    }
  }
}
