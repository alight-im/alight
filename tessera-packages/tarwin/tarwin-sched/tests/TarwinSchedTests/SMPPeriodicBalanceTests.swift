import TarwinSched
import XCTest

/// Periodic balancing inside a cluster from the placement board (section
/// 12.8, TS-112): the donor and the destination are the ones a search of
/// every CPU of the cluster picks, and the cost grows neither with the
/// cluster nor with the machine.
final class SMPPeriodicBalanceTests: XCTestCase {
  private struct Generator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 33
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
  }

  private func withLedger<Result>(
    clusters: Int, _ body: (inout DeadlineClusterLedger) -> Result
  ) -> Result {
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: clusters)
    return slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      for c in 0..<clusters {
        XCTAssertTrue(ledger.addCluster(UInt32(c), capacityPpb: 64_000_000_000))
      }
      return body(&ledger)
    }
  }

  private func balance(
    _ coordinator: borrowing SchedulerSMPCoordinator<SMPMachine>, cluster: UInt32,
    now: UInt64, environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerBalanceOutcome {
    coordinator.balanceCluster(
      cluster, now: now, environments: environments, ledger: &ledger,
      placement: { _, _ in
        SchedulerThreadPlacement(
          job: 7, requiredFeatures: 0, demand: 100,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
      },
      migrateMachineFrame: { _, _, _ in true })
  }

  private func waiting(_ fixture: SMPFixture, _ cpu: Int) -> Bool {
    let heart = fixture.heart(cpu)
    return heart.pointee.runnableLoad > (heart.pointee.running != 0 ? 1 : 0)
  }

  func testBalanceMovesWhatASearchOfTheWholeClusterMoves() {
    var random = Generator(state: 41)
    var migrations = 0
    for trial in 0..<400 {
      // Up to three clusters of up to eight CPUs of two kinds, in any CPU
      // order: every kind of CPU in a cluster is small enough to be compared
      // in full.
      let clusters = 1 + random.below(3)
      var topology: [SMPTopology] = []
      for cluster in 0..<clusters {
        for _ in 0..<(1 + random.below(8)) {
          topology.append(
            SMPTopology(cluster: UInt32(cluster), energy: UInt32(1 + random.below(2))))
        }
      }
      for i in topology.indices.reversed() where i > 0 {
        topology.swapAt(i, random.below(i + 1))
      }
      let fixture = SMPFixture(topology)
      var id: UInt64 = 100
      for cpu in topology.indices {
        for _ in 0..<random.below(4) {
          id += 1
          XCTAssertTrue(fixture.heart(cpu).pointee.create(id: id, qos: SchedClass.normal))
          XCTAssertNotNil(fixture.heart(cpu).pointee.wake(id, now: 1))
        }
        if random.below(3) != 0 { _ = fixture.heart(cpu).pointee.dispatch(now: 2) }
      }
      var environments = fixture.environments()
      for cpu in topology.indices where random.below(6) == 0 {
        environments[cpu] = SchedulerCPUEnvironment(
          online: false, thermalHeadroom: true, runningSiblingJob: 0)
      }
      let cluster = UInt32(random.below(clusters))
      let members = topology.indices.filter {
        topology[$0].cluster == cluster && environments[$0].online
      }
      let load = { (cpu: Int) in fixture.heart(cpu).pointee.runnableLoad }

      // Donors busiest first, the lower CPU on a tie; for each, the CPU
      // section 12.6 ranks first among the others (energy, load, CPU), which
      // is a useful destination only when the move narrows the difference:
      // it is unloaded, or at least two lighter than the donor.
      var expected: (from: Int, to: Int)?
      let donors = members.filter { waiting(fixture, $0) }.sorted {
        load($0) != load($1) ? load($0) > load($1) : $0 < $1
      }
      for donor in donors where expected == nil {
        let best = members.filter { $0 != donor }.min {
          if topology[$0].energy != topology[$1].energy {
            return topology[$0].energy < topology[$1].energy
          }
          return load($0) != load($1) ? load($0) < load($1) : $0 < $1
        }
        if let best, load(best) < load(donor), load(best) == 0 || load(donor) - load(best) >= 2 {
          expected = (donor, best)
        }
      }

      let outcome = withLedger(clusters: clusters) { ledger in
        fixture.withCoordinator { coordinator in
          environments.withUnsafeBufferPointer {
            balance(coordinator, cluster: cluster, now: 10, environments: $0, ledger: &ledger)
          }
        }
      }
      switch outcome {
      case .migrated(let thread, let from, let to, _):
        migrations += 1
        XCTAssertEqual(from, expected?.from, "trial \(trial)")
        XCTAssertEqual(to, expected?.to, "trial \(trial)")
        XCTAssertEqual(fixture.heart(from).pointee.residence(of: thread), .absent)
        XCTAssertNotEqual(fixture.heart(to).pointee.residence(of: thread), .absent)
      case .rejected(let reason):
        XCTAssertNil(expected.map { "\($0)" }, "trial \(trial): \(reason)")
      }
    }
    XCTAssertGreaterThan(migrations, 50)
  }

  func testBalanceFindsTheOnlyWaitingThreadAndTheOnlyIdleCPUOfALargeCluster() {
    let cpus = 3_000
    let idle = 1_234
    let fixture = SMPFixture((0..<cpus).map { _ in SMPTopology(cluster: 0, energy: 1) })
    for cpu in 0..<cpus where cpu != idle {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      _ = fixture.heart(cpu).pointee.dispatch(now: 1)
    }
    XCTAssertTrue(fixture.heart(2_777).pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertNotNil(fixture.heart(2_777).pointee.wake(9, now: 2))
    let environments = fixture.environments()
    let outcome = withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer {
          balance(coordinator, cluster: 0, now: 10, environments: $0, ledger: &ledger)
        }
      }
    }
    guard case .migrated(9, 2_777, idle, _) = outcome else { return XCTFail("\(outcome)") }
  }


  func testBalanceUsesExactEnergyCapacityBeforeCost() {
    let topology = (0..<3).map {
      var cpu = SMPTopology(cluster: 0, capacity: 1_000_000_000, energy: 8)
      cpu.energyPlacementClass = UInt16($0 + 1)
      return cpu
    }
    let fixture = SMPFixture(topology)
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 100, qos: SchedClass.normal))
    XCTAssertNotNil(fixture.heart(0).pointee.wake(100, now: 0))
    _ = fixture.heart(0).pointee.dispatch(now: 1)
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertNotNil(fixture.heart(0).pointee.wake(9, now: 2))
    let environments = fixture.environments()
    let outcome = withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          coordinator.balanceCluster(
            0, now: 10, environments: environmentBuffer, ledger: &ledger,
            placement: { _, _ in
              SchedulerThreadPlacement(
                job: 7, requiredFeatures: 0, demand: 750_000_000,
                jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
            },
            energyEvaluation: { cpu, demand in
              XCTAssertEqual(demand, 750_000_000)
              return cpu == 2
                ? SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 100)
                : SchedulerWakeEnergyEvaluation(
                  meetsDemand: false, machineCapacityPpb: 500_000_000, energyCost: 1)
            },
            migrateMachineFrame: { _, _, _ in true })
        }
      }
    }
    guard case .migrated(9, 0, 2, _) = outcome else { return XCTFail("\(outcome)") }
  }

  func testBalanceLeavesAnEvenClusterAlone() {
    let fixture = SMPFixture((0..<6).map { _ in SMPTopology(cluster: 0, energy: 1) })
    var id: UInt64 = 0
    for cpu in 0..<6 {
      for _ in 0..<2 {
        id += 1
        XCTAssertTrue(fixture.heart(cpu).pointee.create(id: id, qos: SchedClass.normal))
        XCTAssertNotNil(fixture.heart(cpu).pointee.wake(id, now: 0))
      }
      _ = fixture.heart(cpu).pointee.dispatch(now: 1)
    }
    let environments = fixture.environments()
    let outcome = withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer {
          balance(coordinator, cluster: 0, now: 10, environments: $0, ledger: &ledger)
        }
      }
    }
    guard case .rejected = outcome else { return XCTFail("\(outcome)") }
    for cpu in 0..<6 {
      XCTAssertEqual(fixture.heart(cpu).pointee.runnableLoad, fixture.heart(0).pointee.runnableLoad)
    }
  }

  /// A cluster whose every CPU is its own placement segment is the
  /// adversarial case for tier-aware destination selection. Exact energy
  /// evidence must be evaluated once per segment in one balance rather than
  /// once per segment for every losing tier.
  func testBalanceExactEnergyEvaluationRunsOncePerSegment() {
    for cpus in [128, 1_024] {
      let topology = (0..<cpus).map { index in
        var cpu = SMPTopology(cluster: 0, energy: 8)
        cpu.energyPlacementClass = UInt16(index + 1)
        return cpu
      }
      let fixture = SMPFixture(topology)
      for cpu in 0..<cpus {
        XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
        XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
        _ = fixture.heart(cpu).pointee.dispatch(now: 1)
      }
      XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(0).pointee.wake(9, now: 2))
      let environments = fixture.environments()
      var evaluations = 0
      let outcome = withLedger(clusters: 1) { ledger in
        fixture.withCoordinator { coordinator in
          environments.withUnsafeBufferPointer { environmentBuffer in
            coordinator.balanceCluster(
              0, now: 10, environments: environmentBuffer, ledger: &ledger,
              placement: { _, _ in
                SchedulerThreadPlacement(
                  job: 7, requiredFeatures: 0, demand: 100_000_000,
                  jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
              },
              energyEvaluation: { _, _ in
                evaluations += 1
                return SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 8)
              },
              migrateMachineFrame: { _, _, _ in true })
          }
        }
      }
      guard case .rejected(let reason) = outcome else { return XCTFail("\(outcome)") }
      XCTAssertEqual(reason, .noUsefulMigration)
      XCTAssertEqual(evaluations, cpus, "\(cpus) CPUs, each its own segment")
    }
  }

  /// Repeated destination selection at the largest all-distinct-segment
  /// cluster shape. Every CPU is loaded and the only donor is one unit
  /// heavier, so no migration is useful and each invocation exercises the
  /// complete scan without mutating the workload. Repetition makes a
  /// quadratic tier scan visible in wall time.
  func testBalanceBenchmarkWithEveryCPUItsOwnSegment() {
    let cpus = SchedulerSMPCoordinator<SMPMachine>.maximumCPUs
    let topology = (0..<cpus).map { index in
      var cpu = SMPTopology(cluster: 0, energy: 8)
      cpu.energyPlacementClass = UInt16(index + 1)
      return cpu
    }
    let fixture = SMPFixture(topology)
    for cpu in 0..<cpus {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      _ = fixture.heart(cpu).pointee.dispatch(now: 1)
    }
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertNotNil(fixture.heart(0).pointee.wake(9, now: 2))
    let environments = fixture.environments()
    withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          measureOperations {
            let outcome = coordinator.balanceCluster(
              0, now: 10, environments: environmentBuffer, ledger: &ledger,
              placement: { _, _ in
                SchedulerThreadPlacement(
                  job: 7, requiredFeatures: 0, demand: 100_000_000,
                  jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
              },
              energyEvaluation: { _, _ in
                SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 8)
              },
              migrateMachineFrame: { _, _, _ in true })
            guard case .rejected(let reason) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(reason, .noUsefulMigration)
          }
        }
      }
    }
  }

  /// Repeated periodic-balance donor discovery at the largest
  /// all-distinct-segment cluster shape when nothing has waiting work. The
  /// waiting bitmap must answer without walking every segment: this is the
  /// adversarial machine layout for a segment loop, while the correct result
  /// is empty.
  func testBalanceBenchmarkWithEveryCPUItsOwnSegmentAndNothingWaiting() {
    let cpus = SchedulerSMPCoordinator<SMPMachine>.maximumCPUs
    let topology = (0..<cpus).map { index in
      var cpu = SMPTopology(cluster: 0, energy: 8)
      cpu.energyPlacementClass = UInt16(index + 1)
      return cpu
    }
    let fixture = SMPFixture(topology)
    for cpu in 0..<cpus {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      _ = fixture.heart(cpu).pointee.dispatch(now: 1)
    }
    let environments = fixture.environments()
    withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          measureOperations {
            let outcome = coordinator.balanceCluster(
              0, now: 10, environments: environmentBuffer, ledger: &ledger,
              placement: { _, _ in
                SchedulerThreadPlacement(
                  job: 7, requiredFeatures: 0, demand: 100_000_000,
                  jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
              },
              migrateMachineFrame: { _, _, _ in true })
            guard case .rejected(let reason) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(reason, .noBalancingCandidate)
          }
        }
      }
    }
  }

  /// Mean cost of one balance of a single cluster in which every CPU runs
  /// one thread. With `donor`, one far CPU also has threads waiting and each
  /// balance moves one; without, no CPU has anything to give.
  private func balanceCost(cpus cpuCount: Int, donor: Bool) -> Double {
    let fixture = SMPFixture((0..<cpuCount).map { _ in SMPTopology(cluster: 0, energy: 1) })
    for cpu in 0..<cpuCount {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      _ = fixture.heart(cpu).pointee.dispatch(now: 1)
    }
    let rounds = 20
    let far = cpuCount - 1
    if donor {
      // One thread always waits behind the far CPU's own, so that taking
      // another from it still evens the cluster.
      XCTAssertTrue(fixture.heart(far).pointee.create(id: 99_999, qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(far).pointee.wake(99_999, now: 1))
    }
    let environments = fixture.environments()
    var best = Double.infinity
    var nextThread: UInt64 = 100_000
    withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          var now: UInt64 = 100
          for _ in 0..<60 {
            if donor {
              for _ in 0..<rounds {
                nextThread += 1
                XCTAssertTrue(fixture.heart(far).pointee.create(id: nextThread, qos: SchedClass.normal))
                XCTAssertNotNil(fixture.heart(far).pointee.wake(nextThread, now: now))
              }
            }
            let clock = ContinuousClock()
            let start = clock.now
            for _ in 0..<rounds {
              now += 10
              let outcome = balance(
                coordinator, cluster: 0, now: now, environments: environmentBuffer, ledger: &ledger)
              switch outcome {
              case .migrated(let thread, let from, let to, _):
                XCTAssertTrue(donor)
                XCTAssertEqual(from, far)
                // Taken off the destination at once, so the far CPU stays
                // the only one with waiting work.
                XCTAssertNotNil(fixture.heart(to).pointee.remove(thread, now: now))
              case .rejected(let reason):
                if donor { XCTFail("\(reason)") }
              }
            }
            let elapsed = clock.now - start
            best = min(
              best,
              (Double(elapsed.components.seconds) * 1e9
                + Double(elapsed.components.attoseconds) / 1e9) / Double(rounds))
          }
        }
      }
    }
    return best
  }

  func testBalanceCostIsIndependentOfClusterSize() {
    for donor in [true, false] {
      let small = balanceCost(cpus: 16, donor: donor)
      let large = balanceCost(cpus: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs, donor: donor)
      print(
        "periodic balance, \(donor ? "one CPU with waiting threads" : "nothing waiting"): "
          + "\(small) ns in a 16-CPU cluster, \(large) ns in a 4096-CPU cluster")
      XCTAssertLessThan(large, small * 4 + 1_000)
    }
  }
}
