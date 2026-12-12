import TarwinSched
import XCTest

/// Wake placement from the placement board (section 12.8, TS-109): the board
/// follows the queues, the choice is the one an exhaustive ranking makes, and
/// the cost does not grow with the machine.
final class SMPWakePlacementTests: XCTestCase {
  private struct Generator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 33
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
  }

  private func wake(
    _ fixture: SMPFixture, thread: UInt64, now: UInt64, qosDemand demand: UInt32 = 100,
    environments: [SchedulerCPUEnvironment], ledger: inout DeadlineClusterLedger
  ) -> SchedulerWakeOutcome {
    fixture.withCoordinator { coordinator in
      environments.withUnsafeBufferPointer { environmentBuffer in
        coordinator.wake(
          thread: thread, resident: fixture.resident(of: thread), now: now, job: 7,
          requiredFeatures: 0, demand: demand, jobUsedPpb: 0, jobLimitPpb: .max,
          entitled: true, environments: environmentBuffer, ledger: &ledger,
          migrateMachineFrame: { _, _, _ in true })
      }
    }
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

  func testBoardFollowsEveryQueueLoadChange() {
    let cpus = 5
    let fixture = SMPFixture((0..<cpus).map { _ in SMPTopology(cluster: 0, energy: 1) })
    var random = Generator(state: 11)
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
        for other in 0..<cpus {
          _ = fixture.heart(other).pointee.dispatch(now: now)
          XCTAssertEqual(
            coordinator.publishedLoad(cpu: other), fixture.heart(other).pointee.runnableLoad,
            "step \(step): CPU \(other) published a load its queue does not have")
          let slot = (0..<cpus).first {
            coordinator.board.load(slot: $0) == fixture.heart(other).pointee.runnableLoad
              && coordinator.board.isRunning(slot: $0) == (fixture.heart(other).pointee.running != 0)
          }
          XCTAssertNotNil(slot, "step \(step): CPU \(other)'s running state is not published")
        }
      }
    }
  }

  func testFirstUnloadedOnlineAgreesWithExhaustiveSearch() {
    for cpus in [1, 63, 64, 65, 700, SchedulerPlacementBoard.maximumCPUs] {
      let storage = PlacementBoardStorage(cpus: cpus)
      let board = storage.board
      var random = Generator(state: UInt64(cpus))
      var loads = [UInt32](repeating: 0, count: cpus)
      var online = [Bool](repeating: true, count: cpus)
      var published = [UInt64](repeating: 0, count: cpus)
      // Mostly loaded, so whole bitmap words empty and the summary is used.
      for round in 0..<6_000 {
        let slot = random.below(cpus)
        if random.below(8) == 0 {
          online[slot].toggle()
          board.setOnline(slot: slot, online[slot])
        } else {
          loads[slot] = random.below(round < 3_000 ? 2 : 12) == 0 ? 0 : UInt32(random.below(5) + 1)
          published[slot] = publishForTest(board, slot: slot, load: loads[slot], previous: published[slot])
        }
        let start = random.below(cpus)
        let end = start + 1 + random.below(cpus - start)
        let expected = (start..<end).first { loads[$0] == 0 && online[$0] }
        XCTAssertEqual(
          board.firstUnloadedOnline(from: start, below: end), expected,
          "\(cpus) CPUs, round \(round), range \(start)..<\(end)")
        XCTAssertEqual(board.load(slot: slot), loads[slot])
        XCTAssertEqual(board.isOnline(slot: slot), online[slot])
      }
      XCTAssertNil(board.firstUnloadedOnline(from: cpus, below: cpus + 5))
      XCTAssertNil(board.firstUnloadedOnline(from: 3, below: 3))
    }
    XCTAssertNil(SchedulerPlacementBoard.cellCount(cpus: 0))
    XCTAssertNil(SchedulerPlacementBoard.cellCount(cpus: SchedulerPlacementBoard.maximumCPUs + 1))
  }

  /// Publish through a queue, the only writer a slot has: a queue attached to
  /// the slot is brought to the wanted load.
  private func publishForTest(
    _ board: SchedulerPlacementBoard, slot: Int, load: UInt32, previous: UInt64
  ) -> UInt64 {
    var queue = BootstrapCPU(now: 0, identity: 1)
    for id in 0..<UInt64(load) {
      XCTAssertTrue(queue.create(id: id + 1, qos: SchedClass.normal))
      XCTAssertTrue(queue.wake(id + 1, now: 0))
    }
    queue.attachPlacementBoard(board, slot: slot)
    return 0
  }

  /// The choice a ranking of every CPU makes, from the queues themselves.
  private func exhaustiveChoice(
    _ fixture: SMPFixture, topology: [SMPTopology], thread: UInt64, source: Int,
    environments: [SchedulerCPUEnvironment], now: UInt64,
    ledger: borrowing DeadlineClusterLedger
  ) -> Int? {
    XCTAssertTrue(fixture.heart(source).pointee.assignJob(thread, job: 7))
    guard let migration = fixture.heart(source).pointee.migrationSnapshot(thread, now: now) else {
      XCTFail("no snapshot")
      return nil
    }
    var offers: [CpuOffer] = []
    for cpu in topology.indices {
      var available = environments[cpu].online
      if available, cpu != source {
        available = fixture.heart(cpu).pointee.canImportMigration(
          migration, now: now, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
          clusterCapacityPpb: ledger.capacityPpb(of: topology[cpu].cluster) ?? 0)
      }
      offers.append(
        CpuOffer(
          online: available, features: topology[cpu].features, capacity: topology[cpu].capacity,
          energy: topology[cpu].energy, load: fixture.heart(cpu).pointee.runnableLoad,
          efficiency: topology[cpu].efficiency, idle: fixture.heart(cpu).pointee.running == 0,
          thermalHeadroom: environments[cpu].thermalHeadroom,
          runningSiblingJob: environments[cpu].runningSiblingJob,
          isolatedSiblings: topology[cpu].isolatedSiblings))
    }
    return offers.withUnsafeBufferPointer {
      selectWakeCPU(
        $0, required: 0, job: 7, qos: migration.effectiveSchedulingClass, demand: 100,
        haveEfficiency: topology.contains { $0.efficiency })
    }
  }

  func testWakeChoiceMatchesExhaustiveRankingOfEveryCPU() {
    var random = Generator(state: 2_027)
    for trial in 0..<300 {
      // Up to four distinct kinds of CPU, interleaved, at most eight of each:
      // some too small for the demand, some equal in energy and so ranked
      // against each other by load alone.
      var kinds: [SMPTopology] = []
      for _ in 0..<(1 + random.below(4)) {
        let kind = SMPTopology(
          cluster: 0, capacity: [50, 1_000, 2_000][random.below(3)],
          energy: UInt32(1 + random.below(2)), efficiency: random.below(2) == 0)
        if !kinds.contains(where: {
          $0.capacity == kind.capacity && $0.energy == kind.energy
            && $0.efficiency == kind.efficiency
        }) {
          kinds.append(kind)
        }
      }
      var topology: [SMPTopology] = []
      var counts = [Int](repeating: 0, count: kinds.count)
      for _ in 0..<(1 + random.below(20)) {
        let kind = random.below(kinds.count)
        guard counts[kind] < 8 else { continue }
        counts[kind] += 1
        topology.append(kinds[kind])
      }
      if topology.isEmpty { topology.append(kinds[0]) }
      let fixture = SMPFixture(topology)
      var id: UInt64 = 100
      for cpu in topology.indices {
        for _ in 0..<random.below(4) {
          id += 1
          XCTAssertTrue(fixture.heart(cpu).pointee.create(id: id, qos: SchedClass.normal))
          XCTAssertNotNil(fixture.heart(cpu).pointee.wake(id, now: 0))
        }
      }
      let source = random.below(topology.count)
      let qos = [SchedClass.background, SchedClass.utility, SchedClass.normal,
        SchedClass.interactive][random.below(4)]
      XCTAssertTrue(fixture.heart(source).pointee.create(id: 9, qos: qos))
      let environments = topology.indices.map { _ in
        SchedulerCPUEnvironment(
          online: random.below(5) != 0, thermalHeadroom: random.below(4) != 0,
          runningSiblingJob: 0)
      }
      withLedger(clusters: 1) { ledger in
        let expected = exhaustiveChoice(
          fixture, topology: topology, thread: 9, source: source,
          environments: environments, now: 100, ledger: ledger)
        let outcome = wake(
          fixture, thread: 9, now: 100, environments: environments, ledger: &ledger)
        let chosen: Int?
        switch outcome {
        case .woke(let cpu, _): chosen = cpu
        case .migrated(_, let cpu, _): chosen = cpu
        case .rejected(let reason):
          XCTAssertEqual(reason, .noEligibleCPU, "trial \(trial)")
          chosen = nil
        }
        XCTAssertEqual(chosen, expected, "trial \(trial): \(topology.count) CPUs, class \(qos)")
      }
    }
  }

  func testLargeClassWakeFindsItsOnlyUnloadedCPU() {
    let cpus = 1_500
    let free = 1_337
    let fixture = SMPFixture((0..<cpus).map { _ in SMPTopology(cluster: 0, energy: 4) })
    for cpu in 0..<cpus where cpu != free {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
    }
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    var environments = fixture.environments()
    withLedger(clusters: 1) { ledger in
      XCTAssertEqual(
        wake(fixture, thread: 9, now: 100, environments: environments, ledger: &ledger),
        .migrated(from: 0, to: free, transition: .leftIdle(to: 9)))
      XCTAssertNotNil(fixture.heart(free).pointee.block(9, now: 110))

      // With that CPU offline every CPU is loaded: the thread still wakes, on
      // an online CPU no more loaded than the one it slept on.
      environments[free] = SchedulerCPUEnvironment(
        online: false, thermalHeadroom: true, runningSiblingJob: 0)
      let outcome = wake(fixture, thread: 9, now: 120, environments: environments, ledger: &ledger)
      guard case .migrated(from: free, to: let cpu, _) = outcome else {
        return XCTFail("\(outcome)")
      }
      XCTAssertNotEqual(cpu, free)
      XCTAssertEqual(fixture.heart(cpu).pointee.residence(of: 9), .ready)
      XCTAssertEqual(fixture.heart(cpu).pointee.runnableLoad, 2)
    }
  }

  func testWakeSpreadsOverALargeLoadedClass() {
    // No CPU is unloaded, so each wake compares a sample. Successive wakes
    // must not pile onto the same few CPUs while the rest stay lighter.
    let cpus = 512
    let fixture = SMPFixture((0..<cpus).map { _ in SMPTopology(cluster: 0, energy: 4) })
    for cpu in 0..<cpus {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
    }
    // The sleepers all wake from four CPUs, as after a burst of work there.
    let sleepers = 200
    for k in 0..<sleepers {
      XCTAssertTrue(
        fixture.heart(k % 4).pointee.create(id: UInt64(20_000 + k), qos: SchedClass.normal))
    }
    let environments = fixture.environments()
    withLedger(clusters: 1) { ledger in
      for k in 0..<sleepers {
        let outcome = wake(
          fixture, thread: UInt64(20_000 + k), now: UInt64(100 + k), environments: environments,
          ledger: &ledger)
        if case .rejected(let reason) = outcome { XCTFail("\(reason)") }
      }
    }
    let heaviest = (0..<cpus).map { fixture.heart($0).pointee.runnableLoad }.max() ?? 0
    // 200 more runnable threads over 512 CPUs that had one each: an even
    // spread leaves no CPU above 2.
    XCTAssertLessThanOrEqual(heaviest, 3)
  }

  func testExactEnergyEvaluationRanksCapacityBeforeCost() {
    // Static boot summaries deliberately hide the machine-wide capacity
    // difference. The exact model says CPU 0 alone meets the demand, so it
    // must win even though CPU 1 is cheaper and CPU 2 is the sleeper's home.
    let topology = (0..<3).map {
      var cpu = SMPTopology(cluster: 0, capacity: 1_000_000_000, energy: 8)
      cpu.energyPlacementClass = UInt16($0 + 1)
      return cpu
    }
    let fixture = SMPFixture(topology)
    XCTAssertTrue(fixture.heart(2).pointee.create(id: 9, qos: SchedClass.interactive))
    let environments = fixture.environments()
    var evaluated: [Int] = []
    withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          let outcome = coordinator.wake(
            thread: 9, resident: 2, now: 100, job: 7, requiredFeatures: 0,
            demand: 750_000_000, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
            environments: environmentBuffer, ledger: &ledger,
            energyEvaluation: { cpu, demand in
              evaluated.append(cpu)
              XCTAssertEqual(demand, 750_000_000)
              switch cpu {
              case 0:
                return SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 100)
              case 1:
                return SchedulerWakeEnergyEvaluation(
                  meetsDemand: false, machineCapacityPpb: 500_000_000, energyCost: 1)
              default:
                return SchedulerWakeEnergyEvaluation(
                  meetsDemand: false, machineCapacityPpb: 500_000_000, energyCost: 1)
              }
            },
            migrateMachineFrame: { _, _, _ in true })
          XCTAssertEqual(outcome, .migrated(from: 2, to: 0, transition: .leftIdle(to: 9)))
        }
      }
    }
    XCTAssertTrue(evaluated.contains(0))
    XCTAssertTrue(evaluated.contains(1))
  }

  func testMalformedExactEnergyEvaluationFailsItsClassClosed() {
    let topology = (0..<2).map {
      var cpu = SMPTopology(cluster: 0, energy: 8)
      cpu.energyPlacementClass = UInt16($0 + 1)
      return cpu
    }
    let fixture = SMPFixture(topology)
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    let environments = fixture.environments()
    withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          let outcome = coordinator.wake(
            thread: 9, resident: 0, now: 100, job: 7, requiredFeatures: 0,
            demand: 100_000_000, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
            environments: environmentBuffer, ledger: &ledger,
            energyEvaluation: { cpu, _ in
              cpu == 0
                ? SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 50_000_000, energyCost: 1)
                : SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 10)
            },
            migrateMachineFrame: { _, _, _ in true })
          XCTAssertEqual(outcome, .migrated(from: 0, to: 1, transition: .leftIdle(to: 9)))
        }
      }
    }
  }


  func testOfflineEvacuationUsesExactEnergyCapacityBeforeCost() {
    let topology = (0..<3).map {
      var cpu = SMPTopology(cluster: 0, capacity: 1_000_000_000, energy: 8)
      cpu.energyPlacementClass = UInt16($0 + 1)
      return cpu
    }
    let fixture = SMPFixture(topology)
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    var environments = fixture.environments()
    environments[0] = SchedulerCPUEnvironment(online: false, thermalHeadroom: true, runningSiblingJob: 0)
    var threads = [UInt64](repeating: 0, count: 4)
    var moved: (thread: UInt64, from: Int, to: Int)?
    let outcome = withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          threads.withUnsafeMutableBufferPointer { storage in
            coordinator.evacuateOfflineCPU(
              0, now: 100, environments: environmentBuffer, ledger: &ledger,
              threads: storage,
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
              migrateMachineFrame: { _, _, _ in true },
              didMigrate: { thread, from, to in moved = (thread, from, to) })
          }
        }
      }
    }
    guard case .report(let report) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(report.migrated, 1)
    XCTAssertEqual(report.remaining, 0)
    XCTAssertNil(report.firstFailure)
    XCTAssertEqual(moved?.thread, 9)
    XCTAssertEqual(moved?.from, 0)
    XCTAssertEqual(moved?.to, 2)
  }

  func testExactEnergyEvaluationCostIsBoundedByClassesNotCPUs() {
    for cpus in [128, 1_024] {
      let classes = 8
      let topology = (0..<cpus).map {
        var cpu = SMPTopology(cluster: 0, energy: 8)
        cpu.energyPlacementClass = UInt16($0 % classes + 1)
        return cpu
      }
      let fixture = SMPFixture(topology)
      for cpu in 0..<cpus {
        XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
        XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      }
      XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
      let environments = fixture.environments()
      var evaluations = 0
      withLedger(clusters: 1) { ledger in
        fixture.withCoordinator { coordinator in
          environments.withUnsafeBufferPointer { environmentBuffer in
            let outcome = coordinator.wake(
              thread: 9, resident: 0, now: 100, job: 7, requiredFeatures: 0,
              demand: 100_000_000, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
              environments: environmentBuffer, ledger: &ledger,
              energyEvaluation: { _, _ in
                evaluations += 1
                return SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 8)
              },
              migrateMachineFrame: { _, _, _ in true })
            if case .rejected(let reason) = outcome { XCTFail("\(reason)") }
          }
        }
      }
      XCTAssertEqual(evaluations, classes, "\(cpus) CPUs")
    }
  }

  /// All-distinct placement classes are the adversarial case for tier-aware
  /// wake selection. Exact energy evidence must be evaluated once for each
  /// class in one wake: repeating that scan for every losing tier makes the
  /// operation quadratic on this machine shape.
  func testExactEnergyEvaluationRunsOncePerClassOnAllDistinctMachine() {
    for cpus in [128, 1_024] {
      let topology = (0..<cpus).map { index in
        var cpu = SMPTopology(cluster: UInt32(index / 4), energy: 8)
        cpu.energyPlacementClass = UInt16(index + 1)
        return cpu
      }
      let fixture = SMPFixture(topology)
      for cpu in 0..<cpus {
        XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
        XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
      }
      XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
      let environments = fixture.environments()
      var evaluations = 0
      withLedger(clusters: (cpus + 3) / 4) { ledger in
        fixture.withCoordinator { coordinator in
          environments.withUnsafeBufferPointer { environmentBuffer in
            let outcome = coordinator.wake(
              thread: 9, resident: 0, now: 100, job: 7, requiredFeatures: 0,
              demand: 100_000_000, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
              environments: environmentBuffer, ledger: &ledger,
              energyEvaluation: { _, _ in
                evaluations += 1
                return SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 8)
              },
              migrateMachineFrame: { _, _, _ in true })
            if case .rejected(let reason) = outcome { XCTFail("\(reason)") }
          }
        }
      }
      XCTAssertEqual(evaluations, cpus, "\(cpus) CPUs, each its own class")
    }
  }

  /// Repeated wake selection on the largest machine whose every logical CPU
  /// is its own placement class. The workload deliberately leaves every CPU
  /// loaded, forcing both the class scan and the bounded loaded-member sample;
  /// repeated invocation makes a quadratic tier scan visible in wall time.
  func testWakeBenchmarkWithEveryCPUItsOwnClass() {
    let cpus = SchedulerSMPCoordinator<SMPMachine>.maximumCPUs
    let topology = (0..<cpus).map { index in
      var cpu = SMPTopology(cluster: UInt32(index / 4), energy: 8)
      cpu.energyPlacementClass = UInt16(index + 1)
      return cpu
    }
    let fixture = SMPFixture(topology)
    for cpu in 0..<cpus {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
    }
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    let environments = fixture.environments()
    withLedger(clusters: (cpus + 3) / 4) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          var now = UInt64(100)
          var resident = 0
          measureOperations {
            let outcome = coordinator.wake(
              thread: 9, resident: resident, now: now, job: 7, requiredFeatures: 0,
              demand: 100_000_000, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
              environments: environmentBuffer, ledger: &ledger,
              energyEvaluation: { _, _ in
                SchedulerWakeEnergyEvaluation(
                  meetsDemand: true, machineCapacityPpb: 1_000_000_000, energyCost: 8)
              },
              migrateMachineFrame: { _, _, _ in true })
            let chosen: Int
            switch outcome {
            case .woke(let cpu, _), .migrated(_, let cpu, _): chosen = cpu
            case .rejected(let reason): return XCTFail("\(reason)")
            }
            resident = chosen
            now += 10
            XCTAssertNotNil(fixture.heart(chosen).pointee.block(9, now: now))
            now += 10
          }
        }
      }
    }
  }

  /// Nanoseconds for one wake and the block that undoes it, on a machine of
  /// `cpuCount` CPUs in clusters of eight.
  private func wakeCost(cpus cpuCount: Int, unloadedCPU: Bool) -> Double {
    let topology: [SMPTopology] = (0..<cpuCount).map { cpu in
      let energy: UInt32 = cpu % 16 < 8 ? 10 : 4
      return SMPTopology(cluster: UInt32(cpu / 8), energy: energy, efficiency: cpu % 16 >= 8)
    }
    let fixture = SMPFixture(topology)
    for cpu in 0..<cpuCount where !(unloadedCPU && cpu == cpuCount - 1) {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(id: UInt64(10_000 + cpu), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpu).pointee.wake(UInt64(10_000 + cpu), now: 0))
    }
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.interactive))
    let environments = fixture.environments()
    let rounds = 4_000
    var best = Double.infinity
    withLedger(clusters: (cpuCount + 7) / 8) { ledger in
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          var now: UInt64 = 100
          for _ in 0..<5 {
            var resident = fixture.resident(of: 9)
            let clock = ContinuousClock()
            let start = clock.now
            for _ in 0..<rounds {
              let outcome = coordinator.wake(
                thread: 9, resident: resident, now: now, job: 7, requiredFeatures: 0,
                demand: 100, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
                environments: environmentBuffer, ledger: &ledger,
                migrateMachineFrame: { _, _, _ in true })
              switch outcome {
              case .woke(let cpu, _), .migrated(_, let cpu, _): resident = cpu
              case .rejected(let reason): XCTFail("\(reason)")
              }
              now += 10
              XCTAssertNotNil(fixture.heart(resident).pointee.block(9, now: now))
              now += 10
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

  func testWakeCostIsIndependentOfCPUCount() {
    for unloaded in [true, false] {
      let small = wakeCost(cpus: 16, unloadedCPU: unloaded)
      let large = wakeCost(cpus: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs, unloadedCPU: unloaded)
      print(
        "wake and block, \(unloaded ? "one unloaded CPU" : "every CPU loaded"): "
          + "\(small) ns at 16 CPUs, \(large) ns at 4096")
      XCTAssertLessThan(large, small * 4 + 1_000)
    }
  }
}
