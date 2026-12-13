import TarwinSched
import XCTest

struct TestWorkIntervalResidency: SchedulerWorkIntervalResidency {
  let residency: [UInt64: Int]

  func residentCPU(of thread: UInt64) -> Int? { residency[thread] }
}

final class SMPCoordinatorTests: XCTestCase {

  func testRunningFrequencyBoostUsesOnlyRunningContextsInSelectedCluster() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 0, energy: 20),
      SMPTopology(cluster: 1, energy: 30),
    ])
    let policy = try XCTUnwrap(FrequencyBoostPolicy(
      background: 100_000_000, utility: 150_000_000, normal: 200_000_000,
      initiated: 250_000_000, interactive: 400_000_000, deadline: 900_000_000))

    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(fixture.heart(2).pointee.create(id: 3, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 4, qos: SchedClass.interactive))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(fixture.heart(2).pointee.wake(3, now: 0), .leftIdle(to: 3))

    fixture.withCoordinator { coordinator in
      XCTAssertEqual(
        coordinator.runningFrequencyBoost(cluster: 0, now: 0, policy: policy), 400_000_000)
      XCTAssertEqual(
        coordinator.runningFrequencyBoost(cluster: 1, now: 0, policy: policy), 200_000_000)
      XCTAssertNil(coordinator.runningFrequencyBoost(cluster: 9, now: 0, policy: policy))
      XCTAssertNil(coordinator.runningFrequencyBoost(cluster: .max, now: 0, policy: policy))
    }

    XCTAssertNotNil(fixture.heart(1).pointee.blockRunning(now: 10))
    fixture.withCoordinator { coordinator in
      // Thread 4 is only a sleeping interactive resident. It must not raise
      // the frequency floor before it actually runs; only CPU 0's running
      // background context remains in cluster 0.
      XCTAssertEqual(
        coordinator.runningFrequencyBoost(cluster: 0, now: 10, policy: policy), 100_000_000)
    }
  }

  func testCoordinatorRejectsNoncompactClusterIdentifiers() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 1, energy: 20),
    ])
    XCTAssertEqual(SchedulerSMPCoordinator<SMPMachine>.maximumCPUs, 4_096)

    fixture.references[0] = SchedulerCPUReference(
      heart: fixture.heart(0), cluster: 2,
      features: .max, capacity: 1_000, energy: 10, efficiency: false,
      isolatedSiblings: false)
    let immutable = UnsafeBufferPointer(rebasing: fixture.references[..<fixture.count])
    if let coordinator = SchedulerSMPCoordinator(cpus: immutable, board: fixture.placement.board) {
      XCTFail("noncompact cluster identifier was accepted for \(coordinator.count) CPUs")
    }
  }

  func testComposingInPlaceGivesTheSameCoordinatorAndRefusesTheSameTopologies() throws {
    typealias Coordinator = SchedulerSMPCoordinator<SMPMachine>
    let policy = try XCTUnwrap(FrequencyBoostPolicy(
      background: 100_000_000, utility: 150_000_000, normal: 200_000_000,
      initiated: 250_000_000, interactive: 400_000_000, deadline: 900_000_000))
    let storage = UnsafeMutablePointer<Coordinator>.allocate(capacity: 1)
    defer { storage.deallocate() }

    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10, efficiency: true),
      SMPTopology(cluster: 1, energy: 30),
      SMPTopology(cluster: 1, energy: 30),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.utility))
    XCTAssertTrue(fixture.heart(2).pointee.create(id: 2, qos: SchedClass.interactive))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(2).pointee.wake(2, now: 0), .leftIdle(to: 2))
    let cpus = UnsafeBufferPointer(rebasing: fixture.references[..<fixture.count])
    XCTAssertTrue(Coordinator.compose(at: storage, cpus: cpus, board: fixture.placement.board))
    fixture.withCoordinator { onStack in
      XCTAssertEqual(storage.pointee.count, onStack.count)
      XCTAssertEqual(storage.pointee.hasEfficiencyCores, onStack.hasEfficiencyCores)
      XCTAssertTrue(storage.pointee.hasEfficiencyCores)
      for cluster: UInt32 in 0..<3 {
        XCTAssertEqual(
          storage.pointee.runningFrequencyBoost(cluster: cluster, now: 0, policy: policy),
          onStack.runningFrequencyBoost(cluster: cluster, now: 0, policy: policy))
      }
      for cpu in 0..<fixture.count {
        XCTAssertEqual(storage.pointee.publishedLoad(cpu: cpu), onStack.publishedLoad(cpu: cpu))
      }
    }
    XCTAssertEqual(
      storage.pointee.runningFrequencyBoost(cluster: 1, now: 0, policy: policy), 400_000_000)
    storage.deinitialize(count: 1)

    // A topology the initializer refuses is refused in place, and the
    // storage is left for the caller to use again.
    fixture.references[0] = SchedulerCPUReference(
      heart: fixture.heart(0), cluster: 2, features: .max, capacity: 1_000, energy: 10,
      efficiency: true, isolatedSiblings: false)
    XCTAssertFalse(Coordinator.compose(at: storage, cpus: cpus, board: fixture.placement.board))
    if let onStack = Coordinator(cpus: cpus, board: fixture.placement.board) {
      XCTFail("the initializer accepted \(onStack.count) CPUs the in-place composition refused")
    }
    fixture.references[0] = SchedulerCPUReference(
      heart: fixture.heart(0), cluster: 0, features: .max, capacity: 1_000, energy: 10,
      efficiency: true, isolatedSiblings: false)
    XCTAssertTrue(Coordinator.compose(at: storage, cpus: cpus, board: fixture.placement.board))
    XCTAssertEqual(storage.pointee.count, 3)
    storage.deinitialize(count: 1)
  }

  func testClusterFrequencyGovernorCompositionAppliesRunningQoSBoost() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 0, energy: 20),
    ])
    let policy = try XCTUnwrap(FrequencyBoostPolicy(
      background: 100_000_000, utility: 150_000_000, normal: 200_000_000,
      initiated: 250_000_000, interactive: 400_000_000, deadline: 900_000_000))
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.interactive))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))

    let points = [
      FrequencyPoint(hz: 100, capacity: 100_000_000, energy: 1),
      FrequencyPoint(hz: 200, capacity: 250_000_000, energy: 2),
      FrequencyPoint(hz: 300, capacity: 500_000_000, energy: 3),
    ]
    var governor = ClusterFrequencyGovernor()
    points.withUnsafeBufferPointer { points in
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.updateClusterFrequencyGovernor(
            cluster: 0, now: 0, busyNS: 100, elapsedNS: 1_000,
            workIntervalPpb: 0, points: points, thermalCeilingHz: 300,
            boostPolicy: policy, governor: &governor), 2)
        XCTAssertEqual(
          coordinator.updateClusterFrequencyGovernor(
            cluster: 7, now: 0, busyNS: 100, elapsedNS: 1_000,
            workIntervalPpb: 0, points: points, thermalCeilingHz: 300,
            boostPolicy: policy, governor: &governor), nil)
      }
    }
  }

  func testMeasuredClusterUtilizationAggregatesCPUsAndComposesGovernor() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 0, energy: 20),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    let policy = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))

    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
    samples.withUnsafeMutableBufferPointer { storage in
      fixture.withCoordinator { coordinator in
        // One of two CPUs busy from boot through 100 is exactly half cluster
        // utilization; both elapsed windows count, including the idle CPU.
        XCTAssertEqual(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 100, samples: storage),
          500_000_000)
        XCTAssertNotNil(storage[0])
        XCTAssertNotNil(storage[1])

        XCTAssertEqual(fixture.heart(0).pointee.blockRunning(now: 100), .enteredIdle(from: 1))
        XCTAssertEqual(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 200, samples: storage), 0)

        XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 200), .leftIdle(to: 1))
        XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 200), .leftIdle(to: 2))
        XCTAssertEqual(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 300, samples: storage),
          1_000_000_000)
        XCTAssertNil(
          coordinator.measureClusterUtilizationPpb(cluster: 7, now: 300, samples: storage))
      }
    }

    let points = [
      FrequencyPoint(hz: 100, capacity: 400_000_000, energy: 1),
      FrequencyPoint(hz: 200, capacity: 500_000_000, energy: 2),
      FrequencyPoint(hz: 300, capacity: 900_000_000, energy: 3),
    ]
    var governor = ClusterFrequencyGovernor()
    samples.withUnsafeMutableBufferPointer { storage in
      points.withUnsafeBufferPointer { points in
        fixture.withCoordinator { coordinator in
          // Both CPUs remain running through the next frequency window. A
          // full-utilization sample selects the highest capacity point.
          XCTAssertEqual(
            coordinator.updateClusterFrequencyGovernor(
              cluster: 0, now: 400, utilizationSamples: storage,
              workIntervalPpb: 0, points: points, thermalCeilingHz: 300,
              boostPolicy: policy, governor: &governor), 2)
        }
      }
    }

    // A nonmonotonic caller snapshot is rejected before any snapshot is
    // consumed, leaving the complete accounting window available for retry.
    samples[0] = SchedulerCPUUtilizationSample(at: 1_000, executionNS: 0)
    let before0 = samples[0]
    let before1 = samples[1]
    samples.withUnsafeMutableBufferPointer { storage in
      fixture.withCoordinator { coordinator in
        XCTAssertNil(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 400, samples: storage))
      }
    }
    XCTAssertEqual(samples[0], before0)
    XCTAssertEqual(samples[1], before1)
  }

  func testMeasuredClusterUtilizationWeightsHeterogeneousCapacity() throws {
    // Section 12.7 rule 1 on a heterogeneous frequency domain: utilization
    // is the exact fraction of the cluster's machine-reference capacity
    // consumed, so a busy little CPU raises frequency less than a busy big
    // one. Cluster 0 is one big CPU of capacity 1000 and one little CPU of
    // capacity 250: the little one busy alone consumes 250 of 1250, the big
    // one busy alone 1000 of 1250.
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, capacity: 1_000, energy: 10),
      SMPTopology(cluster: 0, capacity: 250, energy: 4),
    ])
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(1).pointee.wake(1, now: 0), .leftIdle(to: 1))

    var samples = [SchedulerCPUUtilizationSample?](repeating: nil, count: 2)
    samples.withUnsafeMutableBufferPointer { storage in
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 100, samples: storage),
          200_000_000)

        XCTAssertEqual(fixture.heart(1).pointee.blockRunning(now: 100), .enteredIdle(from: 1))
        XCTAssertEqual(fixture.heart(0).pointee.wake(2, now: 100), .leftIdle(to: 2))
        XCTAssertEqual(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 200, samples: storage),
          800_000_000)

        // Both busy together consume the whole cluster whatever the weights;
        // both idle consume nothing.
        XCTAssertEqual(fixture.heart(1).pointee.wake(1, now: 200), .leftIdle(to: 1))
        XCTAssertEqual(
          coordinator.measureClusterUtilizationPpb(cluster: 0, now: 300, samples: storage),
          1_000_000_000)
      }
    }
  }

  func testFrequencyBoostPolicyRejectsOvercommittingEntries() throws {
    XCTAssertNil(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0,
      interactive: 1_000_000_001, deadline: 0))
    let policy = try XCTUnwrap(FrequencyBoostPolicy(
      background: 1, utility: 2, normal: 3, initiated: 4, interactive: 5, deadline: 6))
    XCTAssertEqual(policy.boost(for: SchedClass.background), 1)
    XCTAssertEqual(policy.boost(for: SchedClass.utility), 2)
    XCTAssertEqual(policy.boost(for: SchedClass.normal), 3)
    XCTAssertEqual(policy.boost(for: SchedClass.initiated), 4)
    XCTAssertEqual(policy.boost(for: SchedClass.interactive), 5)
    XCTAssertEqual(policy.boost(for: SchedClass.deadline), 6)
    XCTAssertNil(policy.boost(for: SchedClass.idle))
  }

  func testWorkIntervalBoostsApplyAcrossResidentCPUsAndClearAtCompletion() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 1, energy: 20),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))

    var members = [UInt64](repeating: 0, count: 3)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      XCTAssertTrue(interval.join(1, by: 9))
      XCTAssertTrue(interval.join(2, by: 9))
      guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 20, capacity: 100))
      XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
      guard let second = interval.begin(by: 9, start: 100, deadline: 200) else { return XCTFail() }
      XCTAssertEqual(second, 2)

      fixture.withCoordinator { coordinator in
        XCTAssertTrue(coordinator.applyWorkIntervalBoosts(interval, now: 181) { thread in fixture.residentIfAny(of: thread) })
      }
      var classes: [UInt8] = []
      fixture.heart(0).pointee.forEachResidentEffectiveClass { classes.append($0) }
      fixture.heart(1).pointee.forEachResidentEffectiveClass { classes.append($0) }
      XCTAssertEqual(classes, [SchedClass.interactive, SchedClass.interactive])

      XCTAssertTrue(interval.complete(by: 9, epoch: second, now: 190))
      fixture.withCoordinator { coordinator in
        XCTAssertTrue(coordinator.applyWorkIntervalBoosts(interval, now: 190) { thread in fixture.residentIfAny(of: thread) })
      }
      classes = []
      fixture.heart(0).pointee.forEachResidentEffectiveClass { classes.append($0) }
      fixture.heart(1).pointee.forEachResidentEffectiveClass { classes.append($0) }
      XCTAssertEqual(classes, [SchedClass.background, SchedClass.normal])
    }
  }

  /// Section 12.4: cross-processor interval boosting changes resident queue
  /// state, but only the processor that owns a heart may switch its machine.
  /// The coordinator therefore leaves dispatch to the notified processor
  /// instead of switching a remote processor from the caller's context.
  func testWorkIntervalBoostDoesNotSwitchARemoteProcessorsMachine() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 1, energy: 20),
    ])
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(fixture.heart(1).pointee.wake(1, now: 1), .unchanged(thread: 2))
    fixture.heart(1).pointee.machine.recorded.removeAll()

    var members = [UInt64](repeating: 0, count: 2)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      XCTAssertTrue(interval.join(1, by: 9))
      guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 10, capacity: 100))
      XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
      guard interval.begin(by: 9, start: 100, deadline: 200) != nil else { return XCTFail() }

      fixture.withCoordinator { coordinator in
        XCTAssertTrue(
          coordinator.applyWorkIntervalBoosts(interval, now: 190) { thread in
            fixture.residentIfAny(of: thread)
          })
      }
      // Exact equality still fits the deadline window, so it is not a boost.
      var classes: [UInt8] = []
      fixture.heart(1).pointee.forEachResidentEffectiveClass { classes.append($0) }
      XCTAssertEqual(classes, [SchedClass.background, SchedClass.normal])

      fixture.withCoordinator { coordinator in
        XCTAssertTrue(
          coordinator.applyWorkIntervalBoosts(interval, now: 191) { thread in
            fixture.residentIfAny(of: thread)
          })
      }
      XCTAssertTrue(fixture.heart(1).pointee.machine.recorded.isEmpty)
      XCTAssertEqual(fixture.heart(1).pointee.dispatch(now: 191), .switched(from: 2, to: 1))
      XCTAssertEqual(fixture.heart(1).pointee.machine.recorded.count, 1)
    }
  }

  func testWorkIntervalFrequencyDemandIsClusterScopedNormalizedAndComposed() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 1, energy: 20),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.background))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))
    let policy = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))

    var members = [UInt64](repeating: 0, count: 2)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      XCTAssertTrue(interval.join(1, by: 9))
      XCTAssertTrue(interval.join(2, by: 9))
      guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 80, capacity: 100))
      XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
      guard let second = interval.begin(by: 9, start: 100, deadline: 200) else { return XCTFail() }
      XCTAssertTrue(interval.charge(2, epoch: second, from: 100, to: 140, capacity: 100))

      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 0, interval: interval, now: 150),
          800_000_000)
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 1, interval: interval, now: 150),
          800_000_000)
        XCTAssertNil(coordinator.workIntervalFrequencyDemand(cluster: 7, interval: interval, now: 150))
        XCTAssertNil(coordinator.workIntervalFrequencyDemand(cluster: .max, interval: interval, now: 150))

        let points = [
          FrequencyPoint(hz: 100, capacity: 500_000_000, energy: 1),
          FrequencyPoint(hz: 200, capacity: 900_000_000, energy: 2),
        ]
        var governor = ClusterFrequencyGovernor()
        points.withUnsafeBufferPointer { points in
          XCTAssertEqual(
            coordinator.updateClusterFrequencyGovernor(
              cluster: 0, now: 150, busyNS: 0, elapsedNS: 1_000,
              workInterval: interval, points: points, thermalCeilingHz: 200,
              boostPolicy: policy, governor: &governor), 1)
        }
      }

      XCTAssertTrue(interval.complete(by: 9, epoch: second, now: 180))
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 0, interval: interval, now: 180), 0)
      }
    }
  }

  func testMaximumWorkIntervalFrequencyDemandScansOnlyActiveIntervals() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 1, energy: 20),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))

    var firstMembers = [UInt64](repeating: 0, count: 1)
    var secondMembers = [UInt64](repeating: 0, count: 1)
    firstMembers.withUnsafeMutableBufferPointer { firstStorage in
      secondMembers.withUnsafeMutableBufferPointer { secondStorage in
        guard var first = WorkInterval(owner: 9, referenceCapacity: 100, members: firstStorage),
          var second = WorkInterval(owner: 9, referenceCapacity: 100, members: secondStorage)
        else { return XCTFail() }
        XCTAssertTrue(first.join(1, by: 9))
        XCTAssertTrue(second.join(2, by: 9))

        guard let firstEpoch = first.begin(by: 9, start: 0, deadline: 100) else {
          return XCTFail()
        }
        XCTAssertTrue(first.charge(1, epoch: firstEpoch, from: 0, to: 80, capacity: 100))
        XCTAssertTrue(first.complete(by: 9, epoch: firstEpoch, now: 100))
        guard let firstCurrent = first.begin(by: 9, start: 100, deadline: 200) else {
          return XCTFail()
        }
        XCTAssertTrue(first.charge(1, epoch: firstCurrent, from: 100, to: 140, capacity: 100))

        guard let secondEpoch = second.begin(by: 9, start: 0, deadline: 100) else {
          return XCTFail()
        }
        XCTAssertTrue(second.charge(2, epoch: secondEpoch, from: 0, to: 40, capacity: 100))
        XCTAssertTrue(second.complete(by: 9, epoch: secondEpoch, now: 100))
        guard let secondCurrent = second.begin(by: 9, start: 100, deadline: 200) else {
          return XCTFail()
        }
        XCTAssertTrue(second.charge(2, epoch: secondCurrent, from: 100, to: 110, capacity: 100))

        fixture.withCoordinator { coordinator in
          var visits = 0
          XCTAssertNil(
            coordinator.maximumWorkIntervalFrequencyDemand(cluster: 7, at: 150) { visit in
              visits += 1
              visit(first)
            })
          XCTAssertEqual(visits, 0)
          XCTAssertEqual(
            coordinator.maximumWorkIntervalFrequencyDemand(cluster: 0, at: 150) { _ in }, 0)
          XCTAssertEqual(
            coordinator.maximumWorkIntervalFrequencyDemand(cluster: 0, at: 150) { visit in
              visit(first)
              visit(second)
            }, 800_000_000)
          XCTAssertEqual(
            coordinator.maximumWorkIntervalFrequencyDemand(cluster: 1, at: 150) { visit in
              visit(first)
              visit(second)
            }, 600_000_000)
          XCTAssertEqual(
            coordinator.maximumWorkIntervalFrequencyDemand(cluster: 0, at: 150) { visit in
              visit(second)
            }, 0)
        }
      }
    }
  }

  func testWorkIntervalFrequencyDemandIgnoresAMemberOutsideTheScheduler() {
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 10)])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))

    var members = [UInt64](repeating: 0, count: 2)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      XCTAssertTrue(interval.join(1, by: 9))
      XCTAssertTrue(interval.join(99, by: 9))
      guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 20, capacity: 100))
      XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
      guard interval.begin(by: 9, start: 100, deadline: 200) != nil else { return XCTFail() }
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 0, interval: interval, now: 150),
          400_000_000)
      }
    }
  }

  func testWorkIntervalFrequencyDemandFollowsMigrationAcrossClusters() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 20),
      SMPTopology(cluster: 1, energy: 10),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(0).pointee.blockRunning(now: 10), .enteredIdle(from: 1))

    var members = [UInt64](repeating: 0, count: 1)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      XCTAssertTrue(interval.join(1, by: 9))
      guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 20, capacity: 100))
      XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
      guard interval.begin(by: 9, start: 100, deadline: 200) != nil else { return XCTFail() }
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 0, interval: interval, now: 150),
          400_000_000)
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 1, interval: interval, now: 150), 0)
      }

      threeClusterLedger { ledger in
        let outcome = wakeOutcome(
          fixture: fixture, thread: 1, environments: fixture.environments(), ledger: &ledger)
        XCTAssertEqual(outcome, .migrated(from: 0, to: 1, transition: .leftIdle(to: 1)))
      }
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 0, interval: interval, now: 150), 0)
        XCTAssertEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 1, interval: interval, now: 150),
          400_000_000)
      }
    }
  }

  func testWorkIntervalFrequencyDemandOwnerResidencyDoesNotScanClusterCPUs() {
    let memberCount = 64
    for cpuCount in [8, 128] {
      let fixture = SMPFixture((0..<cpuCount).map {
        SMPTopology(
          cluster: $0 == 0 ? 0 : ($0 == 1 ? 2 : 1), energy: UInt32($0 + 1))
      })
      for id in UInt64(1)...UInt64(memberCount - 1) {
        XCTAssertTrue(fixture.heart(0).pointee.create(id: id, qos: SchedClass.normal))
        XCTAssertNotNil(fixture.heart(0).pointee.wake(id, now: 0))
      }
      XCTAssertTrue(
        fixture.heart(cpuCount - 1).pointee.create(
          id: UInt64(memberCount), qos: SchedClass.normal))
      XCTAssertNotNil(fixture.heart(cpuCount - 1).pointee.wake(UInt64(memberCount), now: 0))

      var ownerResidency: [UInt64: Int] = [:]
      for id in UInt64(1)...UInt64(memberCount - 1) { ownerResidency[id] = 0 }
      ownerResidency[UInt64(memberCount)] = cpuCount - 1

      var members = [UInt64](repeating: 0, count: memberCount)
      members.withUnsafeMutableBufferPointer { storage in
        guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
        else { return XCTFail() }
        for id in UInt64(1)...UInt64(memberCount) { XCTAssertTrue(interval.join(id, by: 9)) }
        guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
        XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 80, capacity: 100))
        XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
        guard interval.begin(by: 9, start: 100, deadline: 200) != nil else { return XCTFail() }

        fixture.withCoordinator { coordinator in
          let scanned = coordinator.workIntervalFrequencyDemand(
            cluster: 1, interval: interval, now: 150)
          var ownerLookups = 0
          let owned = coordinator.workIntervalFrequencyDemand(
            cluster: 1, interval: interval, now: 150,
            resident: { thread in
              ownerLookups += 1
              return ownerResidency[thread]
            })
          XCTAssertEqual(owned, scanned)
          XCTAssertEqual(owned, 1_000_000_000)
          // The contributing member is the last member. Whether the frequency
          // domain has eight or one hundred twenty-eight CPUs, exact owner
          // residency is read once per member and no cluster CPU is probed.
          XCTAssertEqual(ownerLookups, memberCount)

          // Cluster two has no owner-resident member, so the exact group
          // demand is not charged to it.
          ownerLookups = 0
          let absent = coordinator.workIntervalFrequencyDemand(
            cluster: 2, interval: interval, now: 150,
            resident: { thread in
              ownerLookups += 1
              return ownerResidency[thread]
            })
          XCTAssertEqual(absent, 0)
          XCTAssertEqual(ownerLookups, memberCount)

          let policy = FrequencyBoostPolicy(
            background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
            deadline: 0)!
          let points = [
            FrequencyPoint(hz: 100, capacity: 500_000_000, energy: 1),
            FrequencyPoint(hz: 200, capacity: 900_000_000, energy: 2),
          ]
          points.withUnsafeBufferPointer { points in
            var ownedGovernor = ClusterFrequencyGovernor()
            ownerLookups = 0
            XCTAssertEqual(
              coordinator.updateClusterFrequencyGovernor(
                cluster: 1, now: 150, busyNS: 0, elapsedNS: 1_000,
                workInterval: interval,
                resident: { thread in
                  ownerLookups += 1
                  return ownerResidency[thread]
                },
                points: points, thermalCeilingHz: 200,
                boostPolicy: policy, governor: &ownedGovernor), 1)
            XCTAssertEqual(ownerLookups, memberCount)

            var scannedGovernor = ClusterFrequencyGovernor()
            XCTAssertEqual(
              coordinator.updateClusterFrequencyGovernor(
                cluster: 1, now: 150, busyNS: 0, elapsedNS: 1_000,
                workInterval: interval, points: points, thermalCeilingHz: 200,
                boostPolicy: policy, governor: &scannedGovernor), 1)
            XCTAssertEqual(
              coordinator.updateClusterFrequencyGovernor(
                cluster: 7, now: 150, busyNS: 0, elapsedNS: 1_000,
                workInterval: interval,
                resident: { thread in ownerResidency[thread] },
                points: points, thermalCeilingHz: 200,
                boostPolicy: policy, governor: &ownedGovernor), nil)
          }
        }
      }
    }
  }

  func testMaximumWorkIntervalFrequencyDemandOwnerResidencyMatchesScan() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 1, energy: 20),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(1).pointee.wake(2, now: 0), .leftIdle(to: 2))

    var firstMembers = [UInt64](repeating: 0, count: 1)
    var secondMembers = [UInt64](repeating: 0, count: 1)
    firstMembers.withUnsafeMutableBufferPointer { firstStorage in
      secondMembers.withUnsafeMutableBufferPointer { secondStorage in
        guard var first = WorkInterval(owner: 9, referenceCapacity: 100, members: firstStorage),
          var second = WorkInterval(owner: 9, referenceCapacity: 100, members: secondStorage)
        else { return XCTFail() }
        XCTAssertTrue(first.join(1, by: 9))
        XCTAssertTrue(second.join(2, by: 9))
        guard let firstEpoch = first.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
        XCTAssertTrue(first.charge(1, epoch: firstEpoch, from: 0, to: 80, capacity: 100))
        XCTAssertTrue(first.complete(by: 9, epoch: firstEpoch, now: 100))
        guard let firstCurrent = first.begin(by: 9, start: 100, deadline: 200) else { return XCTFail() }
        XCTAssertTrue(first.charge(1, epoch: firstCurrent, from: 100, to: 140, capacity: 100))

        guard let secondEpoch = second.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
        XCTAssertTrue(second.charge(2, epoch: secondEpoch, from: 0, to: 40, capacity: 100))
        XCTAssertTrue(second.complete(by: 9, epoch: secondEpoch, now: 100))
        guard let secondCurrent = second.begin(by: 9, start: 100, deadline: 200) else { return XCTFail() }
        XCTAssertTrue(second.charge(2, epoch: secondCurrent, from: 100, to: 110, capacity: 100))

        fixture.withCoordinator { coordinator in
          for cluster in UInt32(0)...UInt32(1) {
            let scanned = coordinator.maximumWorkIntervalFrequencyDemand(
              cluster: cluster, at: 150
            ) { visit in
              visit(first)
              visit(second)
            }
            let owned = coordinator.maximumWorkIntervalFrequencyDemand(
              cluster: cluster, at: 150,
              resident: SMPFixtureResidency(fixture: fixture)
            ) { visit in
              visit(first)
              visit(second)
            }
            XCTAssertEqual(owned, scanned)
          }
          XCTAssertNil(
            coordinator.maximumWorkIntervalFrequencyDemand(
              cluster: 7, at: 150,
              resident: SMPFixtureResidency(fixture: fixture)
            ) { visit in
              visit(first)
              visit(second)
            })
        }
      }
    }
  }

  func testWorkIntervalBoostValidationFailureLeavesEveryCPUUnchanged() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 1, energy: 20),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))

    var members = [UInt64](repeating: 0, count: 2)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      XCTAssertTrue(interval.join(1, by: 9))
      XCTAssertTrue(interval.join(99, by: 9))
      guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 20, capacity: 100))
      XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
      guard let second = interval.begin(by: 9, start: 100, deadline: 200) else { return XCTFail() }
      XCTAssertEqual(second, 2)
      fixture.withCoordinator { coordinator in
        XCTAssertFalse(coordinator.applyWorkIntervalBoosts(interval, now: 181) { thread in fixture.residentIfAny(of: thread) })
      }
      var classes: [UInt8] = []
      fixture.heart(0).pointee.forEachResidentEffectiveClass { classes.append($0) }
      XCTAssertEqual(classes, [SchedClass.background])
    }
  }

  func testWorkIntervalWakeUsesCompletionHistoryForCoreChoice() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, capacity: 80, energy: 1),
      SMPTopology(cluster: 1, capacity: 100, energy: 2),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.heart(0).pointee.blockRunning(now: 10), .enteredIdle(from: 1))

    var members = [UInt64](repeating: 0, count: 1)
    members.withUnsafeMutableBufferPointer { storage in
      guard var interval = WorkInterval(owner: 9, referenceCapacity: 100, members: storage)
      else { return XCTFail() }
      XCTAssertTrue(interval.join(1, by: 9))
      guard let first = interval.begin(by: 9, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 80, capacity: 100))
      XCTAssertTrue(interval.complete(by: 9, epoch: first, now: 100))
      guard interval.begin(by: 9, start: 100, deadline: 200) != nil else { return XCTFail() }

      fixture.withCoordinator { coordinator in
        let historyDemand = interval.demand(1, now: 110)
        XCTAssertGreaterThan(historyDemand, 80)
        XCTAssertEqual(
          coordinator.workIntervalPlacementDemand(
            thread: 1, baseDemand: 10, interval: interval, now: 110), historyDemand)
        XCTAssertEqual(
          coordinator.workIntervalPlacementDemand(
            thread: 1, baseDemand: 95, interval: interval, now: 110), 95)
        XCTAssertNil(
          coordinator.workIntervalPlacementDemand(
            thread: 2, baseDemand: 10, interval: interval, now: 110))

        let base = SchedulerThreadPlacement(
          job: 7, requiredFeatures: 3, demand: 10,
          jobUsedPpb: 11, jobLimitPpb: 12, entitled: true)
        let floored = base.withWorkIntervalDemand(thread: 1, interval: interval, now: 110)
        XCTAssertEqual(floored?.job, 7)
        XCTAssertEqual(floored?.requiredFeatures, 3)
        XCTAssertEqual(floored?.demand, historyDemand)
        XCTAssertEqual(floored?.jobUsedPpb, 11)
        XCTAssertEqual(floored?.jobLimitPpb, 12)
        XCTAssertEqual(floored?.entitled, true)
        XCTAssertNil(base.withWorkIntervalDemand(thread: 2, interval: interval, now: 110))
      }

      let environments = fixture.environments()
      threeClusterLedger { ledger in
        let outcome = fixture.withCoordinator { coordinator in
          environments.withUnsafeBufferPointer { environmentBuffer in
            coordinator.wake(
              thread: 1, resident: fixture.resident(of: 1), now: 110, job: 7, requiredFeatures: 0,
              baseDemand: 10, workInterval: interval,
              jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
              environments: environmentBuffer,
              ledger: &ledger, migrateMachineFrame: { _, _, _ in true })
          }
        }
        XCTAssertEqual(outcome, .migrated(from: 0, to: 1, transition: .leftIdle(to: 1)))

        let nonmember = fixture.withCoordinator { coordinator in
          environments.withUnsafeBufferPointer { environmentBuffer in
            coordinator.wake(
              thread: 2, resident: fixture.resident(of: 2), now: 110, job: 7, requiredFeatures: 0,
              baseDemand: 10, workInterval: interval,
              jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
              environments: environmentBuffer,
              ledger: &ledger, migrateMachineFrame: { _, _, _ in true })
          }
        }
        XCTAssertEqual(nonmember, .rejected(.invalidRequest))
      }
      XCTAssertEqual(fixture.heart(1).pointee.residence(of: 1), .running)
    }
  }

  private func wakeOutcome(
    fixture: SMPFixture,
    thread: UInt64,
    environments: [SchedulerCPUEnvironment],
    ledger: inout DeadlineClusterLedger,
    jobUsedPpb: UInt64 = 0,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool = { _, _, _ in true }
  ) -> SchedulerWakeOutcome {
    let environments = environments
    return fixture.withCoordinator { coordinator in
      environments.withUnsafeBufferPointer { environmentBuffer in
        coordinator.wake(
          thread: thread, resident: fixture.resident(of: thread), now: 100, job: 7, requiredFeatures: 0,
          demand: 100, jobUsedPpb: jobUsedPpb, jobLimitPpb: .max, entitled: true,
          environments: environmentBuffer, ledger: &ledger,
          migrateMachineFrame: migrateMachineFrame)
      }
    }
  }

  private func balanceOutcome(
    fixture: SMPFixture,
    cluster: UInt32,
    environments: [SchedulerCPUEnvironment],
    ledger: inout DeadlineClusterLedger,
    placement: (UInt64, BootstrapCPU.Migration) -> SchedulerThreadPlacement = { _, _ in
      SchedulerThreadPlacement(
        job: 7, requiredFeatures: 0, demand: 100,
        jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
    },
    migrateMachineFrame: (UInt64, Int, Int) -> Bool = { _, _, _ in true }
  ) -> SchedulerBalanceOutcome {
    fixture.withCoordinator { coordinator in
      environments.withUnsafeBufferPointer { environmentBuffer in
        coordinator.balanceCluster(
          cluster, now: 100, environments: environmentBuffer, ledger: &ledger,
          placement: placement, migrateMachineFrame: migrateMachineFrame)
      }
    }
  }

  private func pullOutcome(
    fixture: SMPFixture,
    idleCPU: Int,
    environments: [SchedulerCPUEnvironment],
    ledger: inout DeadlineClusterLedger,
    placement: (UInt64, BootstrapCPU.Migration) -> SchedulerThreadPlacement = { _, _ in
      SchedulerThreadPlacement(
        job: 7, requiredFeatures: 0, demand: 100,
        jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
    },
    migrateMachineFrame: (UInt64, Int, Int) -> Bool = { _, _, _ in true }
  ) -> SchedulerBalanceOutcome {
    fixture.withCoordinator { coordinator in
      environments.withUnsafeBufferPointer { environmentBuffer in
        coordinator.pullIntoIdleCPU(
          idleCPU, now: 100, environments: environmentBuffer, ledger: &ledger,
          placement: placement, migrateMachineFrame: migrateMachineFrame)
      }
    }
  }

  private func threeClusterLedger(
    _ body: (inout DeadlineClusterLedger) throws -> Void
  ) rethrows {
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 3)
    try slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.addCluster(1, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.addCluster(2, capacityPpb: 1_000_000_000))
      try body(&ledger)
    }
  }

  func testDeadlineCreateRollsBackLedgerWhenQueueRejectsDuplicate() {
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 1)])
    threeClusterLedger { ledger in
      fixture.withCoordinator { coordinator in
        let outcome = coordinator.createDeadline(
          thread: 4, cpu: 0, budget: 1_000_000, period: 10_000_000, deadline: 5_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(outcome, .admitted(cpu: 0))
        let request = reservationPpb(1_000_000, 10_000_000, 5_000_000)
        XCTAssertEqual(ledger.usedPpb(of: 0), request)
        XCTAssertEqual(fixture.heart(0).pointee.realtimeReservationPpb(of: 4), request)

        let duplicate = coordinator.createDeadline(
          thread: 4, cpu: 0, budget: 1_000_000, period: 10_000_000, deadline: 5_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(duplicate, .rejected(.queueRejected))
        XCTAssertEqual(ledger.usedPpb(of: 0), request)
      }
    }
  }

  func testDeadlineClusterAdmissionFailureCreatesNoQueueOrLedgerCharge() {
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 1)])
    threeClusterLedger { ledger in
      fixture.withCoordinator { coordinator in
        let outcome = coordinator.createDeadline(
          thread: 5, cpu: 0, budget: 1_000_000, period: 10_000_000, deadline: 5_000_000,
          jobUsedPpb: 0, jobLimitPpb: 10_000_000, entitled: true, ledger: &ledger)
        XCTAssertEqual(outcome, .rejected(.admissionRejected))
        XCTAssertEqual(ledger.usedPpb(of: 0), 0)
        XCTAssertEqual(fixture.heart(0).pointee.residence(of: 5), .absent)
      }
    }
  }

  func testDeadlineAdmissionUsesWholeMultiCoreClusterCapacity() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 1),
      SMPTopology(cluster: 0, energy: 2),
    ])
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 1)
    slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 2_000_000_000))
      fixture.withCoordinator { coordinator in
        let outcome = coordinator.createDeadline(
          thread: 5, cpu: 0, budget: 10_000_000, period: 10_000_000, deadline: 10_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(outcome, .admitted(cpu: 0))
        XCTAssertEqual(ledger.usedPpb(of: 0), 1_000_000_000)
        XCTAssertEqual(fixture.heart(0).pointee.realtimeReservationPpb(of: 5), 1_000_000_000)
      }
    }
  }

  func testDeadlineMigrationUsesWholeMultiCoreClusterCapacity() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 2),
      SMPTopology(cluster: 0, energy: 1),
    ])
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 1)
    slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 2_000_000_000))
      fixture.withCoordinator { coordinator in
        XCTAssertEqual(
          coordinator.createDeadline(
            thread: 5, cpu: 0, budget: 10_000_000, period: 10_000_000, deadline: 10_000_000,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger),
          .admitted(cpu: 0))
      }
      XCTAssertEqual(fixture.heart(0).pointee.wake(5, now: 0), .leftIdle(to: 5))
      XCTAssertEqual(fixture.heart(0).pointee.blockRunning(now: 10), .enteredIdle(from: 5))
      let outcome = wakeOutcome(
        fixture: fixture, thread: 5, environments: fixture.environments(), ledger: &ledger)
      XCTAssertEqual(outcome, .migrated(from: 0, to: 1, transition: .leftIdle(to: 5)))
      XCTAssertEqual(ledger.usedPpb(of: 0), 1_000_000_000)
      XCTAssertEqual(fixture.heart(1).pointee.realtimeReservationPpb(of: 5), 1_000_000_000)
    }
  }

  func testDeadlineReclassifyAndRemovalKeepClusterLedgerExact() {
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 1)])
    threeClusterLedger { ledger in
      fixture.withCoordinator { coordinator in
        let created = coordinator.createDeadline(
          thread: 6, cpu: 0, budget: 1_000_000, period: 10_000_000, deadline: 5_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(created, .admitted(cpu: 0))
        let old = reservationPpb(1_000_000, 10_000_000, 5_000_000)
        let new = reservationPpb(2_000_000, 10_000_000, 6_000_000)
        XCTAssertEqual(ledger.usedPpb(of: 0), old)

        let reclassified = coordinator.reclassifyDeadline(
          thread: 6, resident: fixture.resident(of: 6), budget: 2_000_000, period: 10_000_000, deadline: 6_000_000,
          now: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(reclassified, .reclassified(cpu: 0))
        XCTAssertEqual(ledger.usedPpb(of: 0), new)
        XCTAssertEqual(fixture.heart(0).pointee.realtimeReservationPpb(of: 6), new)

        let removed = coordinator.removeThread(6, resident: fixture.resident(of: 6), now: 1, ledger: &ledger)
        XCTAssertEqual(removed, .removed(cpu: 0, transition: .remainedIdle))
        XCTAssertEqual(ledger.usedPpb(of: 0), 0)
        XCTAssertEqual(fixture.heart(0).pointee.residence(of: 6), .absent)
      }
    }
  }

  func testDeadlineReclassifyFailureLeavesLedgerAndQueueUnchanged() {
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 1)])
    threeClusterLedger { ledger in
      fixture.withCoordinator { coordinator in
        let created = coordinator.createDeadline(
          thread: 7, cpu: 0, budget: 1_000_000, period: 10_000_000, deadline: 5_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(created, .admitted(cpu: 0))
        let old = reservationPpb(1_000_000, 10_000_000, 5_000_000)
        let rejected = coordinator.reclassifyDeadline(
          thread: 7, resident: fixture.resident(of: 7), budget: 9_000_000, period: 10_000_000, deadline: 9_000_000,
          now: 0, jobUsedPpb: 0, jobLimitPpb: 100_000_000, entitled: true, ledger: &ledger)
        XCTAssertEqual(rejected, .rejected(.admissionRejected))
        XCTAssertEqual(ledger.usedPpb(of: 0), old)
        XCTAssertEqual(fixture.heart(0).pointee.realtimeReservationPpb(of: 7), old)
      }
    }
  }

  func testDeadlineReclassifyChangesOnlyQueueStateBeforeLocalDispatch() {
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 1)])
    threeClusterLedger { ledger in
      fixture.withCoordinator { coordinator in
        XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.interactive))
        let created = coordinator.createDeadline(
          thread: 8, cpu: 0, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(created, .admitted(cpu: 0))
        XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))
        XCTAssertEqual(fixture.heart(0).pointee.wake(8, now: 0), .switched(from: 1, to: 8))

        let reclassified = coordinator.reclassifyDeadline(
          thread: 8, resident: fixture.resident(of: 8), budget: 1_000_000, period: 10_000_000, deadline: 10_000_000,
          now: 1_000_000, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(reclassified, .reclassified(cpu: 0))
        XCTAssertEqual(fixture.heart(0).pointee.running, 8)
        XCTAssertEqual(fixture.heart(0).pointee.dispatch(now: 1_000_000), .switched(from: 8, to: 1))
        XCTAssertEqual(fixture.heart(0).pointee.running, 1)
      }
    }
  }

  /// Cross-processor reclassification changes the resident queue under the
  /// composition lock, but the machine switch belongs to the processor that
  /// owns the heart. The coordinator reports the CPU to notify and leaves its
  /// machine state untouched until that processor dispatches.
  func testReclassificationDoesNotSwitchARemoteProcessorsMachine() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 10),
      SMPTopology(cluster: 0, energy: 20),
    ])
    threeClusterLedger { ledger in
      fixture.withCoordinator { coordinator in
        XCTAssertTrue(fixture.heart(1).pointee.create(id: 1, qos: SchedClass.interactive))
        XCTAssertEqual(
          coordinator.createDeadline(
            thread: 8, cpu: 1, budget: 2_000_000, period: 10_000_000, deadline: 10_000_000,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger),
          .admitted(cpu: 1))
        XCTAssertEqual(fixture.heart(1).pointee.wake(1, now: 0), .leftIdle(to: 1))
        XCTAssertEqual(fixture.heart(1).pointee.wake(8, now: 0), .switched(from: 1, to: 8))
        fixture.heart(1).pointee.machine.recorded.removeAll()

        XCTAssertEqual(
          coordinator.reclassifyDeadline(
            thread: 8, resident: 1, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000,
            now: 1_000_000, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger),
          .reclassified(cpu: 1))
        XCTAssertTrue(fixture.heart(1).pointee.machine.recorded.isEmpty)
        XCTAssertEqual(fixture.heart(1).pointee.running, 8)
        XCTAssertEqual(fixture.heart(1).pointee.dispatch(now: 1_000_001), .switched(from: 8, to: 1))
        XCTAssertEqual(fixture.heart(1).pointee.machine.recorded.count, 1)
      }
    }
  }

  func testRealtimeRevocationReleasesClusterLedgerBeforeLocalDispatch() {
    let fixture = SMPFixture([SMPTopology(cluster: 0, energy: 1)])
    threeClusterLedger { ledger in
      fixture.withCoordinator { coordinator in
        let created = coordinator.createDeadline(
          thread: 8, cpu: 0, budget: 8_000_000, period: 10_000_000, deadline: 10_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(created, .admitted(cpu: 0))
        XCTAssertEqual(fixture.heart(0).pointee.wake(8, now: 0), .leftIdle(to: 8))
        let old = reservationPpb(8_000_000, 10_000_000, 10_000_000)
        XCTAssertEqual(ledger.usedPpb(of: 0), old)

        let revoked = coordinator.reclassify(
          thread: 8, resident: fixture.resident(of: 8), qos: SchedClass.normal, now: 2_000_000, ledger: &ledger)
        XCTAssertEqual(revoked, .reclassified(cpu: 0))
        XCTAssertEqual(ledger.usedPpb(of: 0), 0)
        XCTAssertEqual(fixture.heart(0).pointee.realtimeReservationPpb(of: 8), 0)

        let refill = coordinator.createDeadline(
          thread: 9, cpu: 0, budget: 9_000_000, period: 10_000_000, deadline: 10_000_000,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true, ledger: &ledger)
        XCTAssertEqual(refill, .admitted(cpu: 0))
        XCTAssertEqual(ledger.usedPpb(of: 0), 900_000_000)
      }
    }
  }

  func testSleepingWakeMigratesToLeastEnergyCPUAndMovesMachineFrameFirst() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 0, energy: 3),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertEqual(source.pointee.blockRunning(now: 10), .enteredIdle(from: 9))

    var frameMoves: [(UInt64, Int, Int)] = []
    threeClusterLedger { ledger in
      let outcome = wakeOutcome(
        fixture: fixture, thread: 9, environments: fixture.environments(), ledger: &ledger
      ) { thread, source, destination in
        frameMoves.append((thread, source, destination))
        XCTAssertEqual(fixture.heart(0).pointee.residence(of: 9), .sleeping)
        XCTAssertEqual(fixture.heart(1).pointee.residence(of: 9), .absent)
        return true
      }
      XCTAssertEqual(outcome, .migrated(from: 0, to: 1, transition: .leftIdle(to: 9)))
    }
    XCTAssertEqual(frameMoves.count, 1)
    XCTAssertEqual(frameMoves.first?.0, 9)
    XCTAssertEqual(frameMoves.first?.1, 0)
    XCTAssertEqual(frameMoves.first?.2, 1)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 9), .absent)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 9), .running)
    XCTAssertEqual(fixture.heart(1).pointee.running, 9)
  }

  func testSleepingWakeStaysWhenSourceIsAlreadyBest() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 2),
      SMPTopology(cluster: 0, energy: 8),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertEqual(source.pointee.blockRunning(now: 10), .enteredIdle(from: 9))

    var frameMoves = 0
    threeClusterLedger { ledger in
      let outcome = wakeOutcome(
        fixture: fixture, thread: 9, environments: fixture.environments(), ledger: &ledger
      ) { _, _, _ in
        frameMoves += 1
        return true
      }
      XCTAssertEqual(outcome, .woke(cpu: 0, transition: .leftIdle(to: 9)))
    }
    XCTAssertEqual(frameMoves, 0)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 9), .running)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 9), .absent)
  }

  func testRunnableLoadBreaksEnergyTiesTowardEmptierCPU() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 0, energy: 3),
      SMPTopology(cluster: 0, energy: 3),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertEqual(source.pointee.blockRunning(now: 10), .enteredIdle(from: 9))
    let loaded = fixture.heart(1)
    XCTAssertTrue(loaded.pointee.create(id: 20, qos: SchedClass.normal))
    XCTAssertEqual(loaded.pointee.wake(20, now: 0), .leftIdle(to: 20))

    threeClusterLedger { ledger in
      let outcome = wakeOutcome(
        fixture: fixture, thread: 9, environments: fixture.environments(), ledger: &ledger)
      XCTAssertEqual(outcome, .migrated(from: 0, to: 2, transition: .leftIdle(to: 9)))
    }
    XCTAssertEqual(fixture.heart(2).pointee.running, 9)
  }

  func testSuspendedWakeMigratesWithoutMachineFrame() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 0, energy: 2),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    threeClusterLedger { ledger in
      let outcome = wakeOutcome(
        fixture: fixture, thread: 9, environments: fixture.environments(), ledger: &ledger
      ) { _, _, _ in
        XCTFail("a never-entered suspended thread has no machine frame")
        return false
      }
      XCTAssertEqual(outcome, .migrated(from: 0, to: 1, transition: .leftIdle(to: 9)))
    }
    XCTAssertEqual(fixture.heart(1).pointee.running, 9)
  }

  func testMachineFrameFailureLeavesEveryQueueUntouched() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 0, energy: 2),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertEqual(source.pointee.blockRunning(now: 10), .enteredIdle(from: 9))

    threeClusterLedger { ledger in
      let outcome = wakeOutcome(
        fixture: fixture, thread: 9, environments: fixture.environments(), ledger: &ledger
      ) { _, _, _ in false }
      XCTAssertEqual(
        outcome, .rejected(.machineFrameMigrationFailed(from: 0, to: 1)))
    }
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 9), .sleeping)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 9), .absent)
  }

  func testDeadlineWakeSkipsClusterWithoutLedgerCapacity() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 1, energy: 2),
      SMPTopology(cluster: 2, energy: 4),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.createDeadline(
      id: 9, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000,
      jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertEqual(source.pointee.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertEqual(source.pointee.blockRunning(now: 10), .enteredIdle(from: 9))
    let reservation = reservationPpb(1_000_000, 10_000_000, 10_000_000)

    var clusterZeroUse: UInt64?
    var clusterOneUse: UInt64?
    var clusterTwoUse: UInt64?
    threeClusterLedger { ledger in
      XCTAssertTrue(ledger.admit(
        reservation, into: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertTrue(ledger.admit(
        900_000_000, into: 1, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      let outcome = wakeOutcome(
        fixture: fixture, thread: 9, environments: fixture.environments(), ledger: &ledger)
      XCTAssertEqual(outcome, .migrated(from: 0, to: 2, transition: .leftIdle(to: 9)))
      clusterZeroUse = ledger.usedPpb(of: 0)
      clusterOneUse = ledger.usedPpb(of: 1)
      clusterTwoUse = ledger.usedPpb(of: 2)
    }
    XCTAssertEqual(clusterZeroUse, 0)
    XCTAssertEqual(clusterOneUse, 900_000_000)
    XCTAssertEqual(clusterTwoUse, reservation)
    XCTAssertEqual(fixture.heart(2).pointee.running, 9)
  }

  func testFeatureConfinementOverridesEnergyOrdering() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, features: 1, energy: 8),
      SMPTopology(cluster: 0, features: 1, energy: 2),
      SMPTopology(cluster: 0, features: 3, energy: 5),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))

    let environments = fixture.environments()
    let outcome = fixture.withCoordinator { coordinator in
      environments.withUnsafeBufferPointer { environmentBuffer in
        var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 1)
        return slots.withUnsafeMutableBufferPointer { storage in
          var ledger = DeadlineClusterLedger(storage: storage)
          XCTAssertTrue(ledger.addCluster(0, capacityPpb: 3_000_000_000))
          return coordinator.wake(
            thread: 9, resident: fixture.resident(of: 9), now: 100, job: 7, requiredFeatures: 3,
            demand: 100, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
            environments: environmentBuffer, ledger: &ledger,
            migrateMachineFrame: { _, _, _ in true })
        }
      }
    }
    XCTAssertEqual(outcome, .migrated(from: 0, to: 2, transition: .leftIdle(to: 9)))
  }

  func testRunnableUnknownAndDuplicateThreadsFailClosed() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 3),
      SMPTopology(cluster: 0, energy: 3),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 9, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(9, now: 0), .leftIdle(to: 9))
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 10, qos: SchedClass.normal))

    threeClusterLedger { ledger in
      XCTAssertEqual(
        wakeOutcome(fixture: fixture, thread: 9, environments: fixture.environments(), ledger: &ledger),
        .rejected(.notRunnable(cpu: 0)))
      XCTAssertEqual(
        wakeOutcome(fixture: fixture, thread: 99, environments: fixture.environments(), ledger: &ledger),
        .rejected(.unknownThread))
    }

    // A wake names the queue the thread is resident on. Thread 10 sleeps on
    // CPU 1: named on CPU 0 it is unknown and CPU 1's queue is untouched.
    let environments = fixture.environments()
    let untouched = fixture.heart(1).pointee.residence(of: 10)
    threeClusterLedger { ledger in
      let misnamed = fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          coordinator.wake(
            thread: 10, resident: 0, now: 100, job: 7, requiredFeatures: 0,
            demand: 100, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
            environments: environmentBuffer, ledger: &ledger,
            migrateMachineFrame: { _, _, _ in true })
        }
      }
      XCTAssertEqual(misnamed, .rejected(.unknownThread))
      XCTAssertEqual(fixture.heart(1).pointee.residence(of: 10), untouched)
      let outOfRange = fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          coordinator.wake(
            thread: 10, resident: 2, now: 100, job: 7, requiredFeatures: 0,
            demand: 100, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
            environments: environmentBuffer, ledger: &ledger,
            migrateMachineFrame: { _, _, _ in true })
        }
      }
      XCTAssertEqual(outOfRange, .rejected(.unknownThread))
    }
  }
  func testPeriodicBalanceMovesOneReadyThreadWithinCluster() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 0, energy: 3),
      SMPTopology(cluster: 1, energy: 1),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.pointee.wake(2, now: 0), .unchanged(thread: 1))

    var frameMoves: [(UInt64, Int, Int)] = []
    threeClusterLedger { ledger in
      let outcome = balanceOutcome(
        fixture: fixture, cluster: 0, environments: fixture.environments(), ledger: &ledger,
        migrateMachineFrame: { thread, source, destination in
          frameMoves.append((thread, source, destination))
          XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .ready)
          XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .absent)
          return true
        })
      guard case .migrated(let thread, let from, let to, let transition) = outcome else {
        XCTFail("expected periodic migration, got \(outcome)")
        return
      }
      XCTAssertEqual(thread, 2)
      XCTAssertEqual(from, 0)
      XCTAssertEqual(to, 1)
      XCTAssertEqual(transition, .leftIdle(to: 2))
      XCTAssertEqual(source.pointee.residence(of: 1), .running)
      XCTAssertEqual(source.pointee.residence(of: 2), .absent)
      XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .running)
      XCTAssertEqual(fixture.heart(2).pointee.residence(of: 2), .absent)
    }
    XCTAssertEqual(frameMoves.count, 1)
    XCTAssertEqual(frameMoves.first?.0, 2)
    XCTAssertEqual(frameMoves.first?.1, 0)
    XCTAssertEqual(frameMoves.first?.2, 1)
  }

  func testPeriodicBalanceMachineFrameFailureLeavesQueueUntouched() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 0, energy: 3),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.pointee.wake(2, now: 0), .unchanged(thread: 1))

    threeClusterLedger { ledger in
      let outcome = balanceOutcome(
        fixture: fixture, cluster: 0, environments: fixture.environments(), ledger: &ledger,
        migrateMachineFrame: { _, _, _ in false })
      XCTAssertEqual(outcome, .rejected(.machineFrameMigrationFailed(from: 0, to: 1)))
    }
    XCTAssertEqual(source.pointee.residence(of: 2), .ready)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .absent)
  }

  func testPeriodicBalanceDoesNotCrossClusterOrMoveFrozenReadyWork() throws {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 8),
      SMPTopology(cluster: 1, energy: 1),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.pointee.wake(2, now: 0), .unchanged(thread: 1))
    XCTAssertEqual(source.pointee.stopAtUserReturn(2, now: 10), .unchanged(thread: 1))

    threeClusterLedger { ledger in
      let outcome = balanceOutcome(
        fixture: fixture, cluster: 0, environments: fixture.environments(), ledger: &ledger)
      XCTAssertEqual(outcome, .rejected(.noBalancingCandidate))
      XCTAssertEqual(source.pointee.residence(of: 2), .ready)
      XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .absent)
    }
  }

  func testIdlePullFallsPastEmptyClusterCPUAndMigratesOneReadyThread() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 5),
      SMPTopology(cluster: 0, energy: 4),
      SMPTopology(cluster: 1, energy: 1),
    ])
    let source = fixture.heart(2)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.pointee.wake(2, now: 0), .unchanged(thread: 1))

    var frameMoves: [(UInt64, Int, Int)] = []
    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger,
        migrateMachineFrame: { thread, source, destination in
          frameMoves.append((thread, source, destination))
          XCTAssertEqual(fixture.heart(2).pointee.residence(of: 2), .ready)
          XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .absent)
          return true
        })
      XCTAssertEqual(outcome, .migrated(thread: 2, from: 2, to: 0, transition: .leftIdle(to: 2)))
    }
    XCTAssertEqual(frameMoves.count, 1)
    XCTAssertEqual(frameMoves.first?.0, 2)
    XCTAssertEqual(frameMoves.first?.1, 2)
    XCTAssertEqual(frameMoves.first?.2, 0)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .running)
    XCTAssertEqual(fixture.heart(2).pointee.residence(of: 1), .running)
    XCTAssertEqual(fixture.heart(2).pointee.residence(of: 2), .absent)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .absent)
  }

  func testIdlePullPrefersClusterDonorOverBusierSystemDonor() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 5),
      SMPTopology(cluster: 0, energy: 4),
      SMPTopology(cluster: 1, energy: 1),
    ])
    let clusterDonor = fixture.heart(1)
    XCTAssertTrue(clusterDonor.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(clusterDonor.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(clusterDonor.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(clusterDonor.pointee.wake(2, now: 0), .unchanged(thread: 1))
    let systemDonor = fixture.heart(2)
    for thread: UInt64 in 3...5 {
      XCTAssertTrue(systemDonor.pointee.create(id: thread, qos: SchedClass.normal))
      XCTAssertNotNil(systemDonor.pointee.wake(thread, now: 0))
    }

    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger)
      XCTAssertEqual(outcome, .migrated(thread: 2, from: 1, to: 0, transition: .leftIdle(to: 2)))
    }
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .running)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .absent)
    XCTAssertEqual(fixture.heart(2).pointee.residence(of: 4), .ready)
  }

  func testIdlePullMachineFrameFailureLeavesEveryQueueUntouched() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 5),
      SMPTopology(cluster: 1, energy: 1),
    ])
    let source = fixture.heart(1)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.pointee.wake(2, now: 0), .unchanged(thread: 1))

    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger,
        migrateMachineFrame: { _, _, _ in false })
      XCTAssertEqual(outcome, .rejected(.machineFrameMigrationFailed(from: 1, to: 0)))
    }
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .absent)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 1), .running)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .ready)
  }

  func testIdlePullRejectsIneligibleDestinationBeforeMovingFrameOrQueue() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, features: 1, energy: 5),
      SMPTopology(cluster: 1, features: 3, energy: 1),
    ])
    let source = fixture.heart(1)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.pointee.wake(2, now: 0), .unchanged(thread: 1))

    var frameMoves = 0
    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger,
        placement: { _, _ in
          SchedulerThreadPlacement(
            job: 7, requiredFeatures: 2, demand: 100,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
        },
        migrateMachineFrame: { _, _, _ in
          frameMoves += 1
          return true
        })
      XCTAssertEqual(outcome, .rejected(.destinationRejected(cpu: 0)))
    }
    XCTAssertEqual(frameMoves, 0)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .absent)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .ready)
  }

  func testIdlePullRequiresIdleDestination() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 5),
      SMPTopology(cluster: 1, energy: 1),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(fixture.heart(0).pointee.wake(1, now: 0), .leftIdle(to: 1))

    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger)
      XCTAssertEqual(outcome, .rejected(.destinationNotIdle(cpu: 0)))
    }
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 1), .running)
  }

  func testIdlePullMovesDeadlineReservationAcrossClusterLedger() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 1, energy: 5),
      SMPTopology(cluster: 0, energy: 1),
    ])
    let source = fixture.heart(1)
    XCTAssertTrue(source.pointee.createDeadline(
      id: 1, budget: 1_000_000, period: 10_000_000, deadline: 5_000_000,
      jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertTrue(source.pointee.createDeadline(
      id: 2, budget: 1_000_000, period: 10_000_000, deadline: 9_000_000,
      jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(source.pointee.wake(2, now: 0), .unchanged(thread: 1))
    let reservation = reservationPpb(1_000_000, 10_000_000, 9_000_000)

    var sourceUse: UInt64?
    var destinationUse: UInt64?
    threeClusterLedger { ledger in
      XCTAssertTrue(ledger.admit(
        reservationPpb(1_000_000, 10_000_000, 5_000_000), into: 0,
        jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertTrue(ledger.admit(
        reservation, into: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger)
      XCTAssertEqual(outcome, .migrated(thread: 2, from: 1, to: 0, transition: .leftIdle(to: 2)))
      sourceUse = ledger.usedPpb(of: 0)
      destinationUse = ledger.usedPpb(of: 1)
    }
    XCTAssertEqual(sourceUse, reservationPpb(1_000_000, 10_000_000, 5_000_000))
    XCTAssertEqual(destinationUse, reservation)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 2), .running)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .absent)
  }

  func testIdlePullSkipsPlacementIneligibleCandidateAndMigratesNextReadyThread() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, features: 1, energy: 5),
      SMPTopology(cluster: 1, features: 3, energy: 1),
    ])
    let source = fixture.heart(1)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(source.pointee.create(id: 3, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertNotNil(source.pointee.wake(2, now: 0))
    XCTAssertNotNil(source.pointee.wake(3, now: 0))

    var frameMoves: [(UInt64, Int, Int)] = []
    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger,
        placement: { thread, _ in
          SchedulerThreadPlacement(
            job: 7, requiredFeatures: thread == 3 ? 0 : 2, demand: 100,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
        },
        migrateMachineFrame: { thread, source, destination in
          frameMoves.append((thread, source, destination))
          return true
        })
      XCTAssertEqual(outcome, .migrated(thread: 3, from: 1, to: 0, transition: .leftIdle(to: 3)))
    }
    XCTAssertEqual(frameMoves.count, 1)
    XCTAssertEqual(frameMoves.first?.0, 3)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .running)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 3), .absent)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 3), .running)
  }

  func testIdlePullTreatsDemandAsPreferenceRatherThanHardRejection() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, capacity: 1_000, energy: 5),
      SMPTopology(cluster: 1, capacity: 1_000, energy: 1),
    ])
    let source = fixture.heart(1)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertNotNil(source.pointee.wake(2, now: 0))

    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger,
        placement: { _, _ in
          SchedulerThreadPlacement(
            job: 7, requiredFeatures: 0, demand: 1_500,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
        })
      XCTAssertEqual(outcome, .migrated(thread: 2, from: 1, to: 0, transition: .leftIdle(to: 2)))
    }
  }

  func testIdlePullExhaustsIneligibleClusterDonorBeforeUsingSystemDonor() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, features: 1, energy: 5),
      SMPTopology(cluster: 0, features: 3, energy: 4),
      SMPTopology(cluster: 1, features: 3, energy: 1),
    ])
    let clusterDonor = fixture.heart(1)
    XCTAssertTrue(clusterDonor.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(clusterDonor.pointee.create(id: 2, qos: SchedClass.interactive))
    XCTAssertEqual(clusterDonor.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertNotNil(clusterDonor.pointee.wake(2, now: 0))
    let systemDonor = fixture.heart(2)
    XCTAssertTrue(systemDonor.pointee.create(id: 3, qos: SchedClass.normal))
    XCTAssertTrue(systemDonor.pointee.create(id: 4, qos: SchedClass.normal))
    XCTAssertEqual(systemDonor.pointee.wake(3, now: 0), .leftIdle(to: 3))
    XCTAssertNotNil(systemDonor.pointee.wake(4, now: 0))

    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger,
        placement: { thread, _ in
          SchedulerThreadPlacement(
            job: 7, requiredFeatures: thread <= 2 ? 2 : 0, demand: 100,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
        })
      XCTAssertEqual(outcome, .migrated(thread: 4, from: 2, to: 0, transition: .leftIdle(to: 4)))
    }
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 2), .running)
    XCTAssertEqual(fixture.heart(2).pointee.residence(of: 4), .absent)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 4), .running)
  }

  func testIdlePullRejectsDemandAboveDestinationCapacityAndMigratesNextFitThread() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, capacity: 50, energy: 5),
      SMPTopology(cluster: 1, capacity: 100, energy: 1),
    ])
    let source = fixture.heart(1)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(source.pointee.create(id: 3, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertNotNil(source.pointee.wake(2, now: 0))
    XCTAssertNotNil(source.pointee.wake(3, now: 0))

    threeClusterLedger { ledger in
      let outcome = pullOutcome(
        fixture: fixture, idleCPU: 0, environments: fixture.environments(), ledger: &ledger,
        placement: { thread, _ in
          SchedulerThreadPlacement(
            job: 7, requiredFeatures: 0, demand: thread == 3 ? 50 : 100,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
        })
      XCTAssertEqual(outcome, .migrated(thread: 3, from: 1, to: 0, transition: .leftIdle(to: 3)))
    }
    XCTAssertEqual(source.pointee.residence(of: 2), .running)
    XCTAssertEqual(source.pointee.residence(of: 3), .absent)
    XCTAssertEqual(fixture.heart(0).pointee.residence(of: 3), .running)
  }

  func testPeriodicBalanceSkipsIneligibleCandidateAndMigratesMovableReadyThread() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, features: 3, energy: 8),
      SMPTopology(cluster: 0, features: 1, energy: 3),
    ])
    let source = fixture.heart(0)
    XCTAssertTrue(source.pointee.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.pointee.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(source.pointee.create(id: 3, qos: SchedClass.normal))
    XCTAssertEqual(source.pointee.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertNotNil(source.pointee.wake(2, now: 0))
    XCTAssertNotNil(source.pointee.wake(3, now: 0))

    threeClusterLedger { ledger in
      let outcome = balanceOutcome(
        fixture: fixture, cluster: 0, environments: fixture.environments(), ledger: &ledger,
        placement: { thread, _ in
          SchedulerThreadPlacement(
            job: 7, requiredFeatures: thread == 3 ? 0 : 2, demand: 100,
            jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
        })
      XCTAssertEqual(outcome, .migrated(thread: 3, from: 0, to: 1, transition: .leftIdle(to: 3)))
    }
    XCTAssertEqual(source.pointee.residence(of: 2), .running)
    XCTAssertEqual(source.pointee.residence(of: 3), .absent)
    XCTAssertEqual(fixture.heart(1).pointee.residence(of: 3), .running)
  }

}
