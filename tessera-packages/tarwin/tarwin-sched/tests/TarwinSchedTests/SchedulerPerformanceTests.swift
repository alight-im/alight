import TarwinSched
import XCTest

private final class BenchmarkMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64) {}
  func restoreUserFPForKernel(thread: UInt64) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

final class SchedulerPerformanceTests: XCTestCase {
  /// Full resident-set EEVDF rotation. BootstrapCPU deliberately caps one
  /// logical CPU at 64 threads, so this is the scheduler's largest per-CPU
  /// selection problem rather than a reduced test shape.
  func testEEVDFDispatchBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var now = UInt64(1_000)
    measure {
      for _ in 0..<1_024 {
        now += 1_000
        _ = heart.dispatch(now: now, yield: true)
      }
    }
  }

  /// Lazy-vector trap handling is a rare enable operation, but it runs in the
  /// scheduler's accounting critical path and must stay constant at the full
  /// 64-thread resident-set limit. The repeated calls below exercise the exact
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
    measure {
      for _ in 0..<2_048 {
        _ = heart.noteExtendedVectorFirstUse(.sme, thread: 1, now: now)
        observedMask = heart.extendedVectorSaveMask(of: 1) ?? 0
        now += 1
      }
    }
    XCTAssertEqual(observedMask, ExtendedVectorUnit.sme.bit)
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
    measure {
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
        measure {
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

  /// Work-interval frequency aggregation searches only the selected frequency
  /// cluster. Use the scheduler's full 64-thread resident set against an
  /// eight-CPU cluster: 63 members reside outside it and the one contributing
  /// member is the final member on its final CPU beneath unrelated resident
  /// work, so the nonzero result takes the longest intended scan without
  /// depending on unrelated clusters.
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
    // one interval member to the final slot of its final CPU. The occupancy
    // mask therefore cannot skip empty target queues, and every membership
    // probe takes the binary-search miss path before the final hit.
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
        measure {
          for _ in 0..<128 {
            observed = coordinator.workIntervalFrequencyDemand(
              cluster: 1, interval: interval, now: 150) ?? 0
          }
        }
      }
      XCTAssertEqual(observed, 1_000_000_000)
    }
  }

  /// A deep donation chain is the scheduler's worst propagation shape. The
  /// reverse owner index must scale with the chain being examined, not with a
  /// full-table scan for every step of that chain.
  func testWaitPropagationDeepChainBenchmark() {
    let depth = 768
    var slots = [WaitPropagationSlot](repeating: WaitPropagationSlot(), count: depth)
    slots.withUnsafeMutableBufferPointer { storage in
      let propagation = WaitPropagation(storage: storage)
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
      measure {
        for _ in 0..<128 {
          observed = propagation.propagatedClass(
            for: UInt64(depth + 1), baseClass: SchedClass.background)
        }
      }
      XCTAssertEqual(observed, SchedClass.interactive)
    }
  }
}
