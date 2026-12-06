import TarwinSched
import XCTest

/// Idle pull from the placement board (section 12.8, TS-110): the board
/// knows which CPUs have waiting work, the donor is the one an exhaustive
/// search picks, and the cost does not grow with the machine.
final class SMPIdlePullTests: XCTestCase {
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

  private func pull(
    _ coordinator: borrowing SchedulerSMPCoordinator<SMPMachine>, into idleCPU: Int,
    now: UInt64, environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerBalanceOutcome {
    coordinator.pullIntoIdleCPU(
      idleCPU, now: now, environments: environments, ledger: &ledger,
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

  func testBoardKnowsWhichQueuesHaveWaitingWork() {
    let cpus = 5
    let fixture = SMPFixture((0..<cpus).map { _ in SMPTopology(cluster: 0, energy: 1) })
    var random = Generator(state: 23)
    var home: [UInt64: Int] = [:]
    var now: UInt64 = 0
    fixture.withCoordinator { coordinator in
      for step in 0..<4_000 {
        now += 3
        let cpu = random.below(cpus)
        let heart = fixture.heart(cpu)
        let id = UInt64(random.below(40) + 1)
        switch random.below(6) {
        case 0:
          if home[id] == nil, heart.pointee.create(id: id, qos: UInt8(random.below(5) + 1)) {
            home[id] = cpu
          }
        case 1:
          if let at = home[id] { _ = fixture.heart(at).pointee.wake(id, now: now) }
        case 2:
          if let at = home[id] { _ = fixture.heart(at).pointee.block(id, now: now) }
        case 3:
          _ = heart.pointee.blockRunning(now: now)
        case 4:
          if let at = home[id], fixture.heart(at).pointee.remove(id, now: now) != nil {
            home[id] = nil
          }
        default:
          _ = heart.pointee.dispatch(now: now)
        }
        // Identical CPUs: a CPU's board slot is its index.
        for other in 0..<cpus {
          XCTAssertEqual(
            coordinator.board.firstWaitingOnline(from: other, below: other + 1) != nil,
            waiting(fixture, other),
            "step \(step): CPU \(other) waiting work is published wrongly")
        }
      }
    }
  }

  func testPullTakesFromTheDonorAnExhaustiveSearchPicks() {
    var random = Generator(state: 5)
    for trial in 0..<300 {
      // Up to three clusters of up to four CPUs of two kinds, in any CPU
      // order: every cluster, and the rest of the system, is small enough
      // to be compared in full.
      let clusters = 1 + random.below(3)
      var topology: [SMPTopology] = []
      for cluster in 0..<clusters {
        for _ in 0..<(1 + random.below(4)) {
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
      let idle = random.below(topology.count)
      while fixture.heart(idle).pointee.running != 0 {
        _ = fixture.heart(idle).pointee.blockRunning(now: 3)
      }
      var environments = fixture.environments()
      for cpu in topology.indices where cpu != idle && random.below(6) == 0 {
        environments[cpu] = SchedulerCPUEnvironment(
          online: false, thermalHeadroom: true, runningSiblingJob: 0)
      }

      var expected: Int?
      for sameCluster in [true, false] where expected == nil {
        for cpu in topology.indices
        where cpu != idle && environments[cpu].online && waiting(fixture, cpu)
          && (topology[cpu].cluster == topology[idle].cluster) == sameCluster
        {
          if let old = expected,
            fixture.heart(cpu).pointee.runnableLoad <= fixture.heart(old).pointee.runnableLoad
          {
            continue
          }
          expected = cpu
        }
      }

      let outcome = withLedger(clusters: clusters) { ledger in
        fixture.withCoordinator { coordinator in
          environments.withUnsafeBufferPointer {
            pull(coordinator, into: idle, now: 10, environments: $0, ledger: &ledger)
          }
        }
      }
      switch outcome {
      case .migrated(_, let from, let to, _):
        XCTAssertEqual(from, expected, "trial \(trial)")
        XCTAssertEqual(to, idle, "trial \(trial)")
      case .rejected(let reason):
        XCTAssertNil(expected, "trial \(trial): \(reason)")
      }
    }
  }

  /// A class whose first threads cannot move does not hide a lower class
  /// that can: the pull looks at a bounded number of each class.
  func testPullReachesAMovableClassBehindManyImmovableThreads() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, features: ~(1 << 40), energy: 1),
      SMPTopology(cluster: 0, energy: 1),
    ])
    let donor = fixture.heart(1)
    for id in UInt64(1)...30 {
      XCTAssertTrue(donor.pointee.create(id: id, qos: SchedClass.interactive))
      XCTAssertNotNil(donor.pointee.wake(id, now: 0))
    }
    XCTAssertTrue(donor.pointee.create(id: 99, qos: SchedClass.utility))
    XCTAssertNotNil(donor.pointee.wake(99, now: 0))
    _ = donor.pointee.dispatch(now: 1)
    let environments = fixture.environments()
    var asked = 0
    let outcome = withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer {
          coordinator.pullIntoIdleCPU(
            0, now: 10, environments: $0, ledger: &ledger,
            placement: { _, migration in
              asked += 1
              // UserInteractive threads here need a feature CPU 0 lacks.
              return SchedulerThreadPlacement(
                job: 7,
                requiredFeatures: migration.effectiveSchedulingClass == SchedClass.interactive
                  ? 1 << 40 : 0,
                demand: 100, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
            },
            migrateMachineFrame: { _, _, _ in true })
        }
      }
    }
    guard case .migrated(99, 1, 0, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertLessThan(asked, 30)
  }

  func testPullFindsTheOnlyWaitingThreadOfALargeMachine() {
    let cpus = 3_000
    let fixture = SMPFixture((0..<cpus).map { SMPTopology(cluster: UInt32($0 / 100), energy: 1) })
    for cpu in 1..<cpus {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      _ = fixture.heart(cpu).pointee.dispatch(now: 1)
    }
    XCTAssertTrue(fixture.heart(2_777).pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertNotNil(fixture.heart(2_777).pointee.wake(9, now: 2))
    let environments = fixture.environments()
    let outcome = withLedger(clusters: 30) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer {
          pull(coordinator, into: 0, now: 10, environments: $0, ledger: &ledger)
        }
      }
    }
    guard case .migrated(_, 2_777, 0, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertNotEqual(fixture.heart(0).pointee.runnableLoad, 0)
  }

  /// Mean cost of one idle pull on a machine where every other CPU runs one
  /// thread. With `donor`, one far CPU also has threads waiting and each pull
  /// moves one; without, no CPU has anything to give.
  private func pullCost(cpus cpuCount: Int, donor: Bool) -> Double {
    let topology: [SMPTopology] = (0..<cpuCount).map { cpu in
      let energy: UInt32 = cpu % 16 < 8 ? 10 : 4
      return SMPTopology(cluster: UInt32(cpu / 8), energy: energy, efficiency: cpu % 16 >= 8)
    }
    let fixture = SMPFixture(topology)
    for cpu in 1..<cpuCount {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      _ = fixture.heart(cpu).pointee.dispatch(now: 1)
    }
    // The fixture's queues hold a few dozen threads each.
    let rounds = 40
    let far = cpuCount - 1
    let environments = fixture.environments()
    var best = Double.infinity
    var nextThread: UInt64 = 100_000
    withLedger(clusters: (cpuCount + 7) / 8) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          var now: UInt64 = 100
          for _ in 0..<60 {
            var pulled: [UInt64] = []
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
              let outcome = pull(
                coordinator, into: 0, now: now, environments: environmentBuffer, ledger: &ledger)
              switch outcome {
              case .migrated(let thread, _, _, _):
                XCTAssertTrue(donor)
                XCTAssertNotNil(fixture.heart(0).pointee.block(thread, now: now))
                pulled.append(thread)
              case .rejected(let reason):
                if donor { XCTFail("\(reason)") }
              }
            }
            let elapsed = clock.now - start
            best = min(
              best,
              (Double(elapsed.components.seconds) * 1e9
                + Double(elapsed.components.attoseconds) / 1e9) / Double(rounds))
            for thread in pulled { XCTAssertNotNil(fixture.heart(0).pointee.remove(thread, now: now)) }
          }
        }
      }
    }
    return best
  }

  func testPullCostIsIndependentOfCPUCount() {
    for donor in [true, false] {
      let small = pullCost(cpus: 16, donor: donor)
      let large = pullCost(cpus: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs, donor: donor)
      print(
        "idle pull, \(donor ? "one CPU with waiting threads" : "nothing waiting"): "
          + "\(small) ns at 16 CPUs, \(large) ns at 4096")
      XCTAssertLessThan(large, small * 4 + 1_000)
    }
  }
}
