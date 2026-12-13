import TarwinTime
import XCTest

@testable import TarwinSched

private final class BenchmarkMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

final class SchedulerPerformanceTests: XCTestCase {
  /// EEVDF rotation with the inline resident set full. The same rotation at
  /// the section 32 thread limit is in RunQueueScaleBenchmarks.
  func testEEVDFDispatchBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var now = UInt64(1_000)
    measureOperations {
      for _ in 0..<1_024 {
        now += 1_000
        _ = heart.dispatch(now: now, yield: true)
      }
    }
  }

  /// Mixed-class probes must not enumerate every lower-class resident on
  /// every dispatch merely to prove that no starvation bound is close. The
  /// synthetic time span stays far below the 100 ms Default bound while the
  /// resident set contains all three starvation-sensitive classes.
  func testMixedClassStarvationProbeBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertNotNil(heart.wake(1, now: 0))
    for id in UInt64(2)...UInt64(64) {
      let qos = switch id % 3 {
      case 0: SchedClass.normal
      case 1: SchedClass.utility
      default: SchedClass.background
      }
      XCTAssertTrue(heart.create(id: id, qos: qos))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var now = UInt64(1_000)
    measureOperations {
      for _ in 0..<1_024 {
        now += 100
        _ = heart.dispatch(now: now)
      }
    }
    XCTAssertEqual(heart.running, 1)
  }

  /// A live EEVDF parameter change requeues one thread through the ordered
  /// class index. Even at a full resident set it must not enumerate other
  /// threads or rewrite their virtual-service state.
  func testPriorityAndSliceMutationBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal, priority: 0, slice: 3_000_000))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var now = UInt64(1)
    measureOperations {
      for step in 0..<2_048 {
        let priority = step % 2 == 0 ? 15 : -16
        let slice: UInt64 = step % 2 == 0 ? 1_000_000 : 20_000_000
        XCTAssertTrue(
          heart.setPriorityAndSlice(1, priority: priority, slice: slice, now: now))
        now += 1
      }
    }
  }

  /// Frequency utilization sampling is on the same timer path as frequency
  /// selection. It must stay constant at the full per-CPU resident-set limit:
  /// the cumulative counter makes thread history, migration and teardown
  /// irrelevant to the sample cost.
  func testUtilizationSampleBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var now = UInt64(1)
    var observed = UInt64(0)
    measureOperations {
      for _ in 0..<2_048 {
        observed = heart.utilizationSample(now: now)?.executionNS ?? 0
        now += 1
      }
    }
    XCTAssertNotEqual(observed, 0)
  }

  /// Idle-residency learning is on every transition out of idle. It must stay
  /// constant-time after a long history: the predictor keeps one fixed EWMA
  /// and no interval log whose length could enter the dispatch critical path.
  func testIdlePredictionBenchmarkAfterLongHistory() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    var now = UInt64(0)
    measureOperations {
      for step in 0..<2_048 {
        now += 10
        XCTAssertEqual(heart.blockRunning(now: now), .enteredIdle(from: 1))
        now += UInt64(10 + step % 17)
        XCTAssertEqual(heart.wake(1, now: now), .leftIdle(to: 1))
      }
    }
    XCTAssertGreaterThanOrEqual(heart.idlePredictor.completedIntervals, 2_048)
  }

  /// Tickless timer composition runs immediately after selection on a real
  /// CPU. At a full resident set it must use the same indexed ready ordering
  /// rather than scanning every slot merely to find the strongest competitor.
  func testTicklessSliceEndBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var observed: UInt64?
    measureOperations {
      for _ in 0..<2_048 {
        observed = heart.nextSliceEnd(now: 1_000)
      }
    }
    XCTAssertNotNil(observed)
  }

  /// Lazy-vector trap handling is a rare enable operation, but it runs in the
  /// scheduler's accounting critical path and must stay constant with the inline
  /// resident set full. The repeated calls below exercise the exact
  /// already-enabled fast path that follows the one architectural trap.
  func testExtendedVectorFirstUseBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(heart.noteExtendedVectorFirstUse(.sme, thread: 1, now: 0), true)

    var now = UInt64(1)
    var observedMask = UInt8(0)
    measureOperations {
      for _ in 0..<2_048 {
        _ = heart.noteExtendedVectorFirstUse(.sme, thread: 1, now: now)
        observedMask = heart.extendedVectorSaveMask(of: 1) ?? 0
        now += 1
      }
    }
    XCTAssertEqual(observedMask, ExtendedVectorUnit.sme.bit)
  }

  /// Kernel floating-point brackets sit on interrupted kernel hot paths.
  /// Enter/leave must remain a fixed-depth LIFO operation even at the portable
  /// nesting ceiling; there must be no allocation, scan or deferred queue work
  /// when no preemption arrived. This exercises the maximum-depth worst case.
  /// A switch between threads that own lazy units reads each thread's mask
  /// by its identity and never walks the resident set: the same rotation
  /// as the dispatch benchmark, with every thread's units saved and
  /// restored through the machine.
  func testExtendedVectorSwitchBenchmarkAtFullResidentSet() {
    final class UnitMachine: SchedulerMachine {
      var saved = 0
      var restored = 0
      func save(thread: UInt64) {}
      func restore(thread: UInt64) {}
      func saveUserFPForKernel(thread: UInt64, depth: Int) {}
      func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
      func enterIdle() {}
      func endCPUAccounting(executing: UInt64, charging: UInt64) {}
      func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
      func saveExtendedVectors(thread: UInt64, mask: UInt8) { saved += 1 }
      func restoreExtendedVectors(thread: UInt64, mask: UInt8) { restored += 1 }
      func enableExtendedVector(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool {
        true
      }
    }
    let machine = UnitMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    var now = UInt64(0)
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    // Each thread takes its first use when it first runs.
    for _ in 0..<64 {
      XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: heart.running, now: now), .enabled)
      now += 1_000
      _ = heart.dispatch(now: now, yield: true)
    }
    let before = machine.saved
    measureOperations {
      for _ in 0..<1_024 {
        now += 1_000
        _ = heart.dispatch(now: now, yield: true)
      }
    }
    XCTAssertGreaterThan(machine.saved, before)
    XCTAssertEqual(machine.saved + 1, machine.restored)
  }

  func testKernelFloatingPointMaximumDepthBenchmark() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let depth = SchedulerHeart<BenchmarkMachine>.maximumKernelFloatingPointDepth
    var observed = 0
    measureOperations {
      for iteration in 0..<256 {
        for _ in 0..<depth {
          if !heart.enterKernelFloatingPoint() { observed = -1 }
        }
        while heart.kernelFloatingPointDepth != 0 {
          guard let exit = heart.leaveKernelFloatingPoint(now: UInt64(iteration + 1)) else {
            observed = -1
            break
          }
          switch exit {
          case .nested(let remaining): observed = remaining
          case .completed(.unchanged): observed = 0
          case .completed: observed = -1
          }
        }
      }
    }
    XCTAssertEqual(observed, 0)
  }

  /// Late deadline accounting must remain constant however many tiny periods
  /// fit in one unobserved execution span. Each iteration crosses about one
  /// hundred billion budget releases; iterative catch-up would be visible here.
  func testCompressedDeadlineAccountingBenchmarkAtLongUptimes() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    XCTAssertTrue(heart.createDeadline(
      id: 2, budget: 4, period: 10, deadline: 10,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .unchanged(thread: 2))
    var now: UInt64 = 0
    measureOperations {
      for _ in 0..<256 {
        now += 1_000_000_000_007
        XCTAssertEqual(heart.serviceTime(2, now: now), now)
      }
    }
  }

  /// Parts-per-billion conversion sits inside deadline admission,
  /// utilization sampling and work-interval scaling. Measure it over realtime
  /// periods in the scheduler's normal millisecond domain, with budgets filling
  /// the whole legal utilization range. The conversion must not fall back to
  /// digit-by-digit long division merely because it also supports wider inputs.
  func testFractionPpbBenchmarkAtDeadlinePeriodOperands() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next() -> UInt64 {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return state
    }
    var operands: [(UInt64, UInt64)] = []
    for _ in 0..<256 {
      let denominator = 1_000_000 + next() % 20_000_000
      operands.append((next() % denominator, denominator))
    }
    var observed: UInt64 = 0
    measureOperations {
      for _ in 0..<512 {
        for (numerator, denominator) in operands {
          observed &+= fractionPpb(
            numerator: numerator, denominator: denominator, roundingUp: true)
        }
      }
    }
    XCTAssertNotEqual(observed, 0)
  }

  /// Migration snapshotting includes the queue's accounting barrier and must
  /// remain bounded at the full resident-set limit. Repeating the snapshot at
  /// one timestamp measures the scheduler work without migration setup noise.
  func testMigrationSnapshotBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var observed: BootstrapCPU.Migration?
    measureOperations {
      for _ in 0..<2_048 {
        observed = heart.migrationSnapshot(7, now: 1_000)
      }
    }
    XCTAssertEqual(observed?.thread, 7)
  }

  /// Wake and operating-point placement scan the platform's complete CPU
  /// table. Measure them together at a 4,096-CPU ceiling shape so a hidden
  /// quadratic feature-mask, demand or energy comparison cannot survive.
  func testPlacementSelectionBenchmarkAtPhysicalLimit() {
    var cpus: [CpuOffer] = []
    var points: [OperatingPoint] = []
    for i in 0..<4_096 {
      let offer = CpuOffer(
        online: true, features: 3, capacity: UInt32(64 + i % 37),
        energy: UInt32(1 + (i * 17) % 101), load: UInt32((i * 29) % 67),
        efficiency: i % 2 == 0, idle: true, thermalHeadroom: true,
        runningSiblingJob: 0, isolatedSiblings: true)
      cpus.append(offer)
      points.append(OperatingPoint(
        offer: offer, hz: UInt64(1_000_000 + i), ceilingHz: 5_000_000))
    }

    var observedWake: Int?
    var observedPoint: Int?
    cpus.withUnsafeBufferPointer { cpuBuffer in
      points.withUnsafeBufferPointer { pointBuffer in
        _ = selectWakeCPU(
          cpuBuffer, required: 3, job: 7, qos: SchedClass.interactive,
          demand: 80, haveEfficiency: true)
        _ = selectOperatingPoint(
          pointBuffer, required: 3, job: 7, qos: SchedClass.interactive,
          demand: 80, haveEfficiency: true)
        measureOperations {
          for _ in 0..<64 {
            observedWake = selectWakeCPU(
              cpuBuffer, required: 3, job: 7, qos: SchedClass.interactive,
              demand: 80, haveEfficiency: true)
            observedPoint = selectOperatingPoint(
              pointBuffer, required: 3, job: 7, qos: SchedClass.interactive,
              demand: 80, haveEfficiency: true)
          }
        }
      }
    }
    XCTAssertNotNil(observedWake)
    XCTAssertNotNil(observedPoint)
  }

  /// Work-interval placement demand is a membership lookup plus fixed-width
  /// arithmetic before the existing wake-placement scan. Measure the lookup at
  /// a 64-member interval with the contributing
  /// member last in sorted order; unrelated resident CPUs cannot affect it.
  func testWorkIntervalPlacementDemandBenchmarkAtMembershipCapacity() {
    let memberCount = 64
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 1)])
    var members = [UInt64](repeating: 0, count: memberCount)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 999, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      for id in UInt64(1)...UInt64(memberCount) {
        XCTAssertTrue(interval.join(id, by: 999))
      }
      guard let first = interval.begin(by: 999, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 80, capacity: 100))
      XCTAssertTrue(interval.complete(by: 999, epoch: first, now: 100))
      guard interval.begin(by: 999, start: 100, deadline: 200) != nil else { return XCTFail() }

      let expected = interval.demand(UInt64(memberCount), now: 150)
      var observed = UInt32(0)
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.workIntervalPlacementDemand(
            thread: UInt64(memberCount), baseDemand: 0, interval: interval, now: 150),
          expected)
        measureOperations {
          for _ in 0..<4_096 {
            observed = coordinator.workIntervalPlacementDemand(
              thread: UInt64(memberCount), baseDemand: 0, interval: interval, now: 150) ?? 0
          }
        }
      }
      XCTAssertEqual(observed, expected)
    }
  }

  /// Work-interval frequency aggregation searches only the selected frequency
  /// cluster, asking each of its CPUs' identity indexes about each demanding
  /// member. Use a 64-member interval against an eight-CPU cluster: 63 members
  /// reside outside it and the one contributing member is the last member on
  /// the last CPU beneath unrelated resident work, so the nonzero result takes
  /// every lookup miss before the one hit, without depending on unrelated
  /// clusters or on how many threads the cluster's CPUs hold.
  func testWorkIntervalFrequencyDemandBenchmarkAtFullResidentSet() {
    let memberCount = 64
    let fixture = SMPFixture((0..<9).map {
      SMPTopology(cluster: $0 == 0 ? 0 : 1, energy: UInt32($0 + 1))
    })
    for id in UInt64(1)...UInt64(memberCount - 1) {
      XCTAssertTrue(fixture.heart(0).pointee.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(0).pointee.wake(id, now: 0))
    }
    // Fill the target cluster with unrelated resident work before adding the
    // one interval member to its final CPU, so every identity lookup
    // walks a populated index and misses before the final hit.
    var unrelated = UInt64(1_000)
    for cpu in 1...8 {
      let count = cpu == 8 ? 63 : 64
      for _ in 0..<count {
        XCTAssertTrue(fixture.heart(cpu).pointee.create(id: unrelated, qos: SchedClass.utility))
        XCTAssertNotNil(fixture.heart(cpu).pointee.wake(unrelated, now: 0))
        unrelated += 1
      }
    }
    XCTAssertTrue(fixture.heart(8).pointee.create(id: UInt64(memberCount), qos: SchedClass.normal))
    XCTAssertNotNil(fixture.heart(8).pointee.wake(UInt64(memberCount), now: 0))

    var members = [UInt64](repeating: 0, count: memberCount)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 999, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      for id in UInt64(1)...UInt64(memberCount) {
        XCTAssertTrue(interval.join(id, by: 999))
      }
      guard let first = interval.begin(by: 999, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 80, capacity: 100))
      XCTAssertTrue(interval.complete(by: 999, epoch: first, now: 100))
      guard interval.begin(by: 999, start: 100, deadline: 200) != nil else { return XCTFail() }

      var observed = UInt32(0)
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 1, interval: interval, now: 150),
          1_000_000_000)
        measureOperations {
          for _ in 0..<128 {
            observed = coordinator.workIntervalFrequencyDemand(
              cluster: 1, interval: interval, now: 150) ?? 0
          }
        }
        var ownerResidency: [UInt64: Int] = [:]
        for id in UInt64(1)...UInt64(memberCount - 1) { ownerResidency[id] = 0 }
        ownerResidency[UInt64(memberCount)] = 8
        // The kernel-composition form reads the resident CPU the thread owner
        // already maintains. Its hot frequency pass pays membership once and
        // does not multiply that membership by the eight CPUs of the domain.
        measureOperations {
          for _ in 0..<128 {
            observed = coordinator.workIntervalFrequencyDemand(
              cluster: 1, interval: interval, now: 150,
              resident: { ownerResidency[$0] }) ?? 0
          }
        }
        let frequencyPoints = [
          FrequencyPoint(hz: 100, capacity: 500_000_000, energy: 1),
          FrequencyPoint(hz: 200, capacity: 1_000_000_000, energy: 2),
        ]
        let boostPolicy = FrequencyBoostPolicy(
          background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
          deadline: 0)!
        frequencyPoints.withUnsafeBufferPointer { points in
          var governor = ClusterFrequencyGovernor()
          // The single-interval governor fast path pays the same owner-resident
          // membership cost and then the fixed cluster governor composition;
          // it never reintroduces the scan form's membership-times-width term.
          measureOperations {
            for _ in 0..<128 {
              _ = coordinator.updateClusterFrequencyGovernor(
                cluster: 1, now: 150, busyNS: 0, elapsedNS: 1_000,
                workInterval: interval,
                resident: { ownerResidency[$0] },
                points: points, thermalCeilingHz: 200,
                boostPolicy: boostPolicy, governor: &governor)
            }
          }
        }
        // Eight in-progress intervals of this shape cost eight exact
        // evaluations, never one scan of inactive objects or unrelated
        // clusters. Repeating one interval is the fixed-memory benchmark
        // representation of that active-list width: noncopyable interval
        // objects cannot be heap-arrayed merely to make measurement look
        // different while performing the same resident-member work.
        measureOperations {
          for _ in 0..<16 {
            observed = coordinator.maximumWorkIntervalFrequencyDemand(
              cluster: 1, at: 150
            ) { visit in
              for _ in 0..<8 { visit(interval) }
            } ?? 0
          }
        }
        measureOperations {
          for _ in 0..<16 {
            observed = coordinator.maximumWorkIntervalFrequencyDemand(
              cluster: 1, at: 150,
              resident: TestWorkIntervalResidency(residency: ownerResidency)
            ) { visit in
              for _ in 0..<8 { visit(interval) }
            } ?? 0
          }
        }
      }
      XCTAssertEqual(observed, 1_000_000_000)
    }
  }

  /// Machine-thread operations inside synchronous IPC donation are hot when
  /// a server blocks in the kernel. With the resident table full, the reverse
  /// receiver-to-caller link must make each operation exact rather than scan
  /// unrelated slots to discover the donated scheduling context.
  func testDirectServiceExecutorBenchmarkAtFullResidentSet() {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    }
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    guard let waiting = cpu.waitForService(77, now: 0) else {
      return XCTFail("server could not receive")
    }
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    guard let loan = cpu.call(77, waiting: waiting, now: 0, deliver: { true }) else {
      return XCTFail("service delivery failed")
    }

    var now = UInt64(100)
    var allMutated = true
    measureOperations {
      for _ in 0..<1_024 {
        now += 1
        if !cpu.sleep(2, now: now) { allMutated = false }
        now += 1
        if !cpu.wake(2, now: now) { allMutated = false }
      }
    }
    XCTAssertTrue(allMutated)
    XCTAssertTrue(cpu.revoke(loan, now: now + 1))
  }

  /// Idle-pull candidate discovery is scheduler-hot even when most resident
  /// threads are asleep or suspended. Keep the fixed queue fully occupied but
  /// only one thread runnable; the runnable-heap enumeration must not scan the
  /// other 63 occupied but non-runnable slots.
  func testReadyMigrationCandidateBenchmarkWithSparseRunnableSet() {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    }
    XCTAssertTrue(cpu.wake(64, now: 0))

    var observed = UInt64(0)
    measureOperations {
      for _ in 0..<2_048 {
        observed = cpu.readyMigrationCandidate(now: 1_000) ?? 0
      }
    }
    XCTAssertEqual(observed, 64)
  }

  /// A deep donation chain is the scheduler's worst propagation shape. The
  /// reverse owner index must scale with the chain being examined, not with a
  /// full-table scan for every step of that chain.
  func testWaitPropagationDeepChainBenchmark() {
    let depth = 768
    withWaitPropagation(capacity: depth) { propagation in
      for waiter in UInt64(1)...UInt64(depth) {
        // Put the highest class at the far end of the chain. An early exit
        // at the maximum class remains correct, but cannot shorten this
        // worst-case measurement before every edge has been examined.
        let edgeClass = waiter == 1 ? SchedClass.interactive
          : waiter == UInt64(depth) ? SchedClass.background : SchedClass.normal
        XCTAssertNotNil(propagation.begin(
          .mutex, waiter: waiter, owner: waiter + 1,
          waiterClass: edgeClass, ownerClass: SchedClass.background))
      }
      var observed = SchedClass.background
      measureOperations {
        for _ in 0..<128 {
          observed = propagation.propagatedClass(
            for: UInt64(depth + 1), baseClass: SchedClass.background)
        }
      }
      XCTAssertEqual(observed, SchedClass.interactive)
    }
  }

  /// Applying one upstream wait mutation must recompute a deep downstream
  /// chain and every side fan-in edge once. Recomputing each owner with an
  /// independent reverse flood would square the depth; this fan-in shape makes
  /// that regression visible while the cascade remains linear in the affected
  /// subgraph. 768 forward owners plus 768 side waiters is well beyond one
  /// CPU's resident-set scale and exercises the composition-level worst case.
  func testWaitPropagationCascadeBenchmarkAtDeepFanInScale() {
    let depth = 768
    withWaitPropagation(capacity: depth * 2) { propagation in
      for waiter in UInt64(1)...UInt64(depth) {
        XCTAssertNotNil(propagation.begin(
          .mutex, waiter: waiter, owner: waiter + 1,
          waiterClass: waiter == 1 ? SchedClass.initiated : SchedClass.normal,
          ownerClass: SchedClass.background))
        XCTAssertNotNil(propagation.begin(
          .waitOnAddress, waiter: 10_000 + waiter, owner: waiter + 1,
          waiterClass: waiter % 2 == 0 ? SchedClass.utility : SchedClass.initiated,
          ownerClass: SchedClass.background))
      }

      var visited = 0
      var observed = SchedClass.background
      measureOperations {
        for _ in 0..<32 {
          visited = 0
          XCTAssertTrue(propagation.forEachPropagationUpdate(
            from: 2,
            baseClass: { _ in SchedClass.background },
            body: { _, propagated in
              visited += 1
              observed = propagated
              return true
            }))
        }
      }
      XCTAssertEqual(visited, depth)
      XCTAssertEqual(observed, SchedClass.initiated)
    }
  }

  /// SMP thread-location probes ask every CPU whether it owns one identity.
  /// Keep the resident set full and query both present and absent identities;
  /// exact-match lookup must stay a short hash-chain walk rather than a scan
  /// of the resident set on every CPU.
  func testThreadIdentityLookupBenchmarkAtFullResidentSet() {
    var cpu = BootstrapCPU(now: 0, identity: 1)
    for id in UInt64(1)...64 {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    }
    var observed = 0
    measureOperations {
      for round in UInt64(0)..<128 {
        for id in UInt64(1)...64 {
          if cpu.residence(of: id) != .absent { observed += 1 }
        }
        if cpu.residence(of: round &+ 10_000) == .absent { observed += 1 }
      }
    }
    XCTAssertGreaterThan(observed, 0)
  }

  /// IPC and mutex wait edge mutation is scheduler-hot. At the default
  /// threads-per-process scale, replacing, ending and reclassifying one edge
  /// must use the exact-match indexes rather than compacting or scanning the
  /// unrelated live-edge population.
  func testWaitPropagationMutationBenchmarkAtThreadScale() {
    let edgeCount = 8_192
    withWaitPropagation(capacity: edgeCount) { propagation in
      for waiter in UInt64(1)...UInt64(edgeCount) {
        XCTAssertNotNil(propagation.begin(
          .mutex, waiter: waiter, owner: waiter + UInt64(edgeCount),
          waiterClass: SchedClass.normal, ownerClass: SchedClass.background))
      }
      let target = UInt64(4_096)
      let targetOwner = target + UInt64(edgeCount)
      var allMutated = true
      measureOperations {
        for _ in 0..<256 {
          if !propagation.end(.mutex, waiter: target, owner: targetOwner)
            || propagation.begin(
              .mutex, waiter: target, owner: targetOwner,
              waiterClass: SchedClass.normal, ownerClass: SchedClass.background) == nil
            || !propagation.reclassify(waiter: target, to: SchedClass.initiated)
            || !propagation.reclassify(waiter: target, to: SchedClass.normal)
          {
            allMutated = false
          }
        }
      }
      XCTAssertTrue(allMutated)
      XCTAssertEqual(
        propagation.propagatedClass(for: targetOwner, baseClass: SchedClass.background),
        SchedClass.normal)
    }
  }

  /// Dynamic-power conversion is boot-time firmware work but remains linear
  /// in the machine's CPU/state topology. The awkward non-round values keep
  /// the residual-denominator path present in the measurement.
  func testDeviceTreeDynamicPowerBenchmarkAtPhysicalCPULimit() {
    var total = UInt64(0)
    var allConverted = true
    measureOperations {
      total = 0
      allConverted = true
      for cpu in 0..<4_096 {
        for state in 0..<4 {
          guard let power = deviceTreeDynamicPowerMicrowatts(
            dynamicPowerCoefficient: UInt32(90 + (cpu + state) % 37),
            voltageMicrovolts: UInt32(900_001 + state * 25_003),
            frequencyHz: UInt64(600_000_001 + state * 100_000_003))
          else {
            allConverted = false
            continue
          }
          total &+= UInt64(power)
        }
      }
    }
    XCTAssertTrue(allConverted)
    XCTAssertNotEqual(total, 0)
  }

  func testFirmwareModelBuildBenchmarkAtPhysicalCPULimit() {
    var capacities: [CPUFirmwareCapacity] = []
    for index in 0..<4_096 {
      guard let capacity = CPUFirmwareCapacity.deviceTreeCapacity(
        capacityDmipsMHz: UInt32(1_024 + index % 512), maximumFrequencyHz: 1_000_000_000)
      else { return XCTFail("valid capacity evidence rejected") }
      capacities.append(capacity)
    }
    var states: [CPUFirmwarePowerState] = []
    for index in 0..<64 {
      guard let state = CPUFirmwarePowerState(
        performance: UInt32(index + 1), frequencyHz: UInt64(100_000_000 + index),
        powerMicrowatts: UInt32(600 + index * 8))
      else { return XCTFail("valid power state rejected") }
      states.append(state)
    }
    var models = [CPUCapacityModel](repeating: CPUCapacityModel(), count: capacities.count)
    var points = [FrequencyPoint](repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0), count: states.count)
    var built = false
    measureOperations {
      for _ in 0..<4 {
        built = capacities.withUnsafeBufferPointer { input in
          models.withUnsafeMutableBufferPointer { modelOutput in
            buildCPUCapacityModels(input, into: modelOutput)
          }
        } && states.withUnsafeBufferPointer { stateInput in
          points.withUnsafeMutableBufferPointer { pointOutput in
            buildCPUFrequencyModel(
              cpuCapacityPpb: 1_000_000_000, states: stateInput, into: pointOutput)
          }
        }
      }
    }
    XCTAssertTrue(built)
    XCTAssertEqual(points[63].capacity, 1_000_000_000)
  }

  /// Cluster frequency measurement scales only with CPUs in the measured
  /// cluster, never with resident thread count or execution history. This
  /// benchmark uses a 1,024-CPU cluster while every CPU carries resident
  /// threads; each measured window is one nanosecond, forcing the cumulative
  /// counters and exact wide aggregate to do their full work every time.
  func testMeasuredClusterUtilizationBenchmarkAtLargeClusterScale() {
    let cpuCount = 1_024
    let fixture = SMPFixture((0..<cpuCount).map {
      SMPTopology(cluster: 0, energy: UInt32($0 + 1))
    })
    for cpu in 0..<cpuCount {
      let base = UInt64(cpu * 4 + 1)
      for offset in UInt64(0)..<UInt64(4) {
        XCTAssertTrue(fixture.heart(cpu).pointee.create(
          id: base + offset, qos: SchedClass.normal))
      }
    }
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))

    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: cpuCount)
    samples.withUnsafeMutableBufferPointer { storage in
      fixture.withCoordinator { coordinator in
        XCTAssertNotNil(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 1, samples: storage))
        var now = UInt64(2)
        var observed = UInt32(0)
        measureOperations {
          for _ in 0..<64 {
            observed = coordinator.measureClusterUtilizationPpb(
              cluster: 0, now: now, samples: storage) ?? 0
            now += 1
          }
        }
        XCTAssertEqual(observed, 976_562)
      }
    }
  }

  /// Periodic balancing is cluster-scoped by section 12.8. With one small
  /// frequency cluster in a large machine, donor and destination selection
  /// read only that cluster's part of the placement board. A machine-frame
  /// failure is intentional: every measured iteration performs the full
  /// discovery path while leaving queue state unchanged.
  func testPeriodicClusterBalanceBenchmarkWithSmallClusterInLargeMachine() {
    let cpuCount = 1_024
    let topology: [SMPTopology] = (0..<cpuCount).map { cpu in
      let cluster: UInt32 = cpu < 2 ? 0 : UInt32(cpu - 1)
      return SMPTopology(cluster: cluster, energy: UInt32(cpu + 1))
    }
    let fixture = SMPFixture(topology)
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(0).pointee.wake(2, now: 0), .unchanged(thread: 1))

    let environments = fixture.environments()
    var ledgerSlots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 1)
    ledgerSlots.withUnsafeMutableBufferPointer { ledgerStorage in
      var ledger = DeadlineClusterLedger(storage: ledgerStorage)
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 2_000_000_000))
      fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          var outcome = SchedulerBalanceOutcome.rejected(.noBalancingCandidate)
          measureOperations {
            for _ in 0..<64 {
              outcome = coordinator.balanceCluster(
                0, now: 100, environments: environmentBuffer, ledger: &ledger,
                placement: { _, _ in
                  SchedulerThreadPlacement(
                    job: 7, requiredFeatures: 0, demand: 100,
                    jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
                },
                migrateMachineFrame: { _, _, _ in false })
            }
          }
          XCTAssertEqual(
            outcome, .rejected(.machineFrameMigrationFailed(from: 0, to: 1)))
          XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .ready)
        }
      }
    }
  }

  /// A small frequency domain in a large machine must not pay for CPUs in
  /// unrelated domains. The coordinator indexes normalized cluster membership
  /// once; this benchmark repeatedly measures a two-CPU cluster among 1,022
  /// other CPUs, all carrying resident threads. Samples outside the measured
  /// cluster remaining nil is the behavioral half of that boundary.
  func testMeasuredClusterUtilizationBenchmarkWithSmallClusterInLargeMachine() {
    let cpuCount = 1_024
    let topology: [SMPTopology] = (0..<cpuCount).map { cpu in
      let cluster: UInt32 = cpu < 2 ? 0 : UInt32(cpu - 1)
      return SMPTopology(cluster: cluster, energy: UInt32(cpu + 1))
    }
    let fixture = SMPFixture(topology)
    for cpu in 0..<cpuCount {
      XCTAssertTrue(fixture.heart(cpu).pointee.create(
        id: UInt64(cpu + 1), qos: SchedClass.normal))
    }
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))

    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: cpuCount)
    samples.withUnsafeMutableBufferPointer { storage in
      fixture.withCoordinator { coordinator in
        XCTAssertNotNil(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 1, samples: storage))
        var now = UInt64(2)
        var observed = UInt32(0)
        measureOperations {
          for _ in 0..<256 {
            observed = coordinator.measureClusterUtilizationPpb(
              cluster: 0, now: now, samples: storage) ?? 0
            now += 1
          }
        }
        XCTAssertEqual(observed, 500_000_000)
        XCTAssertNotNil(storage[0])
        XCTAssertNotNil(storage[1])
        for cpu in 2..<cpuCount { XCTAssertNil(storage[cpu]) }
      }
    }
  }

  /// Deadline admission, release and migration are hot scheduler operations.
  /// At the physical CPU ceiling shape their cluster lookup must stay
  /// logarithmic rather than scanning every cluster record.
  func testDeadlineClusterLedgerBenchmarkAtPhysicalCPULimit() {
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      for index in 0..<UInt32(4_096) {
        // Descending enumeration exercises the sorted insertion index rather
        // than relying on topology discovery order.
        XCTAssertTrue(ledger.addCluster(4_095 - index, capacityPpb: 1_000_000_000))
      }
      XCTAssertTrue(ledger.admit(
        1_000_000, into: 17, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))

      var allMoved = true
      measureOperations {
        for _ in 0..<1_024 {
          if !ledger.move(1_000_000, from: 17, to: 4_094)
            || !ledger.move(1_000_000, from: 4_094, to: 17)
          {
            allMoved = false
          }
        }
      }
      XCTAssertTrue(allMoved)
      XCTAssertEqual(ledger.usedPpb(of: 17), 1_000_000)
      XCTAssertEqual(ledger.usedPpb(of: 4_094), 0)
    }
  }

  /// CPU-clock binding mutation is on thread creation and teardown. At the
  /// default-thread scale of a large process table it must use the exact-match
  /// hash chain rather than scanning unrelated accounting subjects.
  func testCPUAccountingBindingMutationBenchmarkAtThreadScale() {
    let count = 1_024
    let lanes = UnsafeMutableBufferPointer<CPUTimeLane>.allocate(capacity: 2)
    lanes.initialize(repeating: CPUTimeLane())
    let process = UnsafeMutablePointer<ProcessCPUTime>.allocate(capacity: 1)
    process.initialize(to: ProcessCPUTime(id: 77, frequency: 1_000_000_000, lanes: lanes)!)
    let threads = UnsafeMutablePointer<ThreadCPUTime>.allocate(capacity: count)
    for index in 0..<count {
      let id = UInt64(index) * 65_537 + 1
      threads.advanced(by: index).initialize(to: ThreadCPUTime(id: id, process: 77)!)
    }
    defer {
      process.deinitialize(count: 1)
      for index in 0..<count { threads.advanced(by: index).deinitialize(count: 1) }
      threads.deallocate()
      process.deallocate()
      lanes.deallocate()
    }

    var slots = [CPUAccountingBindingSlot](repeating: CPUAccountingBindingSlot(), count: count)
    var indexStorage = [Int](repeating: -1, count: count)
    slots.withUnsafeMutableBufferPointer { storage in
      indexStorage.withUnsafeMutableBufferPointer { buckets in
        var binding = FixedCPUAccountingBinding(storage: storage, index: buckets)
        for index in 0..<count {
          let id = UInt64(index) * 65_537 + 1
          XCTAssertTrue(binding.bind(
            thread: id, process: 77, threadClock: threads.advanced(by: index),
            processClock: process))
        }
        let targetIndex = count / 2
        let target = UInt64(targetIndex) * 65_537 + 1
        var allMutated = true
        measureOperations {
          for _ in 0..<256 {
            if !binding.unbind(thread: target)
              || !binding.bind(
                thread: target, process: 77, threadClock: threads.advanced(by: targetIndex),
                processClock: process)
            {
              allMutated = false
            }
          }
        }
        XCTAssertTrue(allMutated)
        XCTAssertEqual(binding.liveCount, count)
      }
    }
  }
}
