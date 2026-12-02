import XCTest

@testable import TarwinSched

func key(_ qos: UInt8, _ id: UInt64) -> DispatchKey {
  return DispatchKey(
    qos: qos, readySince: 10, virtualStart: 5,
    virtualDeadline: 10, classVirtualTime: 5, absoluteDeadline: 80,
    remainingBudget: 2, threadId: id)
}

final class TarwinSchedTests: XCTestCase {
  func testDomainContracts() {
    XCTAssertEqual(reservationPpb(9, 10, 9), 900_000_000)
    XCTAssertEqual(reservationPpb(1, 3, 1), 333_333_334)
    XCTAssertEqual(
      reservationPpb(
        18_446_744_073_709_551_614, 18_446_744_073_709_551_615, 18_446_744_073_709_551_614),
      1_000_000_000)
    XCTAssertEqual(reservationPpb(0, 0, 0), 0)
    // The 90% admission boundary is the floor of the exact rational value,
    // not nine independently floored tenths: 90% of 19 ppb is 17.1 ppb.
    XCTAssertEqual(deadlineAdmissionLimitPpb(0), 0)
    XCTAssertEqual(deadlineAdmissionLimitPpb(9), 8)
    XCTAssertEqual(deadlineAdmissionLimitPpb(10), 9)
    XCTAssertEqual(deadlineAdmissionLimitPpb(19), 17)
    XCTAssertEqual(deadlineAdmissionLimitPpb(29), 26)
    XCTAssertEqual(deadlineAdmissionLimitPpb(4_000_000_000), 3_600_000_000)
    XCTAssertEqual(deadlineAdmissionLimitPpb(.max), 16_602_069_666_338_596_453)
    XCTAssertTrue(canAdmit(17, 0, 19, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertFalse(canAdmit(18, 0, 19, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertTrue(canAdmit(100_000_000, 800_000_000, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 100_000_000, entitled: true))
    XCTAssertFalse(canAdmit(100_000_001, 800_000_000, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 100_000_001, entitled: true))
    XCTAssertFalse(canAdmit(1, 0, 1_000_000_000, jobUsedPpb: 1, jobLimitPpb: 1, entitled: true))
    XCTAssertFalse(canAdmit(1, 0, 1_000_000_000, jobUsedPpb: 0, jobLimitPpb: 1, entitled: false))
    var budget = PeriodBudget(release: 0, remaining: 2, period: 10, capacity: 2)
    budget.charge(4)
    budget.replenish(9)
    XCTAssertEqual(budget.remaining, 0)
    budget.replenish(25)
    XCTAssertEqual(budget.release, 20)
    XCTAssertEqual(budget.remaining, 2)
    let normal = key(SchedClass.normal, 1)
    let interactive = key(SchedClass.interactive, 2)
    let deadline = key(SchedClass.deadline, 3)
    XCTAssertTrue(dispatchBefore(interactive, normal, 100_000_009))
    XCTAssertFalse(dispatchBefore(normal, interactive, 100_000_010))
    XCTAssertTrue(dispatchBefore(normal, interactive, 100_000_011))
    XCTAssertFalse(dispatchBefore(normal, deadline, 100_000_011))
    XCTAssertEqual(virtualSlice(3_000_000, 0), 3_000_000)
    XCTAssertGreaterThan(virtualSlice(3_000_000, -16), virtualSlice(3_000_000, 15))
    let cpu = CpuOffer(
      online: true, features: 5, capacity: 10, energy: 3,
      load: 2, efficiency: false, idle: false, thermalHeadroom: true,
      runningSiblingJob: 7, isolatedSiblings: true)
    XCTAssertTrue(cpuEligible(cpu, 1, 7, SchedClass.interactive, 10, true))
    XCTAssertFalse(cpuEligible(cpu, 2, 7, SchedClass.interactive, 10, true))
    XCTAssertFalse(cpuEligible(cpu, 1, 8, SchedClass.interactive, 10, true))
    XCTAssertFalse(cpuEligible(cpu, 1, 7, SchedClass.background, 10, true))
    XCTAssertFalse(cpuEligible(cpu, 1, 7, SchedClass.utility, 10, true))
    XCTAssertFalse(cpuEligible(cpu, 1, 7, SchedClass.normal, 11, false))

    let frequencies = [
      FrequencyPoint(hz: 100, capacity: 200_000_000, energy: 2),
      FrequencyPoint(hz: 200, capacity: 500_000_000, energy: 3),
      FrequencyPoint(hz: 300, capacity: 800_000_000, energy: 4),
      FrequencyPoint(hz: 400, capacity: 1_000_000_000, energy: 3),
    ]
    let chosen = frequencies.withUnsafeBufferPointer {
      selectFrequency($0, demandPpb: frequencyDemandPpb(
        decayedUtilizationPpb: 300_000_000, qosBoostPpb: 150_000_000,
        workIntervalPpb: 600_000_000), thermalCeilingHz: 300)
    }
    XCTAssertEqual(chosen, 2)
    let capped = frequencies.withUnsafeBufferPointer {
      selectFrequency($0, demandPpb: 1_000_000_000, thermalCeilingHz: 200)
    }
    XCTAssertEqual(capped, 1)
    XCTAssertEqual(frequencyDemandPpb(
      decayedUtilizationPpb: 900_000_000, qosBoostPpb: 200_000_000,
      workIntervalPpb: 100_000_000), 1_000_000_000)

    let idleStates = [
      IdleState(power: 3, entryLatency: 10, exitLatency: 20, targetResidency: 100),
      IdleState(power: 1, entryLatency: 40, exitLatency: 80, targetResidency: 500),
      IdleState(power: 0, entryLatency: 100, exitLatency: 200, targetResidency: 1_000),
    ]
    XCTAssertEqual(idleStates.withUnsafeBufferPointer {
      selectIdleState($0, predictedIdleNS: 800, wakeLatencyToleranceNS: 150)
    }, 1)
    XCTAssertEqual(idleStates.withUnsafeBufferPointer {
      selectIdleState($0, predictedIdleNS: 800, wakeLatencyToleranceNS: 100)
    }, 0)
    XCTAssertEqual(idleStates.withUnsafeBufferPointer {
      selectIdleState($0, predictedIdleNS: 800, wakeLatencyToleranceNS: 30)
    }, 0)
    XCTAssertNil(idleStates.withUnsafeBufferPointer {
      selectIdleState($0, predictedIdleNS: 800, wakeLatencyToleranceNS: 20)
    })
    XCTAssertNil(idleStates.withUnsafeBufferPointer {
      selectIdleState($0, predictedIdleNS: 800, wakeLatencyToleranceNS: 19)
    })

    let queues = [
      CpuRunQueue(cluster: 1, load: 10, online: true),
      CpuRunQueue(cluster: 1, load: 80, online: true),
      CpuRunQueue(cluster: 2, load: 90, online: true),
      CpuRunQueue(cluster: 2, load: 100, online: false),
    ]
    XCTAssertEqual(queues.withUnsafeBufferPointer {
      busiestPullCandidate($0, cluster: 1, excluding: 0)
    }, 1)
    XCTAssertEqual(queues.withUnsafeBufferPointer {
      busiestPullCandidate($0, cluster: nil, excluding: 0)
    }, 2)
    XCTAssertEqual(queues.withUnsafeBufferPointer {
      pullCandidateForIdleCPU($0, idleCPU: 0)
    }, 1)
    let emptyCluster = [
      CpuRunQueue(cluster: 1, load: 0, online: true),
      CpuRunQueue(cluster: 2, load: 90, online: true),
    ]
    XCTAssertEqual(emptyCluster.withUnsafeBufferPointer {
      pullCandidateForIdleCPU($0, idleCPU: 0)
    }, 1)
    XCTAssertNil(emptyCluster.withUnsafeBufferPointer {
      pullCandidateForIdleCPU($0, idleCPU: 2)
    })
    let zeroLoadClusterNeighbor = [
      CpuRunQueue(cluster: 1, load: 0, online: true),
      CpuRunQueue(cluster: 1, load: 0, online: true),
      CpuRunQueue(cluster: 2, load: 90, online: true),
    ]
    XCTAssertEqual(zeroLoadClusterNeighbor.withUnsafeBufferPointer {
      pullCandidateForIdleCPU($0, idleCPU: 0)
    }, 2)

    let migrationQueues = [
      CpuRunQueue(cluster: 1, load: 0, online: true),
      CpuRunQueue(cluster: 1, load: 80, online: true),
      CpuRunQueue(cluster: 2, load: 90, online: true),
    ]
    func migrationCPU(_ features: UInt64, sibling: UInt64 = 0) -> CpuOffer {
      CpuOffer(
        online: true, features: features, capacity: 500, energy: 1,
        load: 0, efficiency: false, idle: true, thermalHeadroom: true,
        runningSiblingJob: sibling, isolatedSiblings: true)
    }
    let migrationCpus = [migrationCPU(1), migrationCPU(1), migrationCPU(1)]
    XCTAssertEqual(migrationQueues.withUnsafeBufferPointer { queues in
      migrationCpus.withUnsafeBufferPointer { cpus in
        pullMigrationPlanForIdleCPU(
          queues, cpus: cpus, idleCPU: 0, required: 1, job: 7,
          qos: SchedClass.normal, haveEfficiency: false)
      }
    }?.source, 1)
    XCTAssertEqual(migrationQueues.withUnsafeBufferPointer { queues in
      migrationCpus.withUnsafeBufferPointer { cpus in
        pullMigrationPlanForIdleCPU(
          queues, cpus: cpus, idleCPU: 0, required: 1, job: 7,
          qos: SchedClass.normal, haveEfficiency: false)
      }
    }?.destination, 0)
    let wrongFeatures = [migrationCPU(0), migrationCPU(1), migrationCPU(1)]
    XCTAssertNil(migrationQueues.withUnsafeBufferPointer { queues in
      wrongFeatures.withUnsafeBufferPointer { cpus in
        pullMigrationPlanForIdleCPU(
          queues, cpus: cpus, idleCPU: 0, required: 1, job: 7,
          qos: SchedClass.normal, haveEfficiency: false)
      }
    })
    XCTAssertEqual(migrationQueues.withUnsafeBufferPointer { queues in
      migrationCpus.withUnsafeBufferPointer { cpus in
        periodicClusterMigrationPlan(
          queues, cpus: cpus, cluster: 1, required: 1, job: 7,
          qos: SchedClass.normal, demand: 100, haveEfficiency: false)
      }
    }?.source, 1)
    XCTAssertEqual(migrationQueues.withUnsafeBufferPointer { queues in
      migrationCpus.withUnsafeBufferPointer { cpus in
        periodicClusterMigrationPlan(
          queues, cpus: cpus, cluster: 1, required: 1, job: 7,
          qos: SchedClass.normal, demand: 100, haveEfficiency: false)
      }
    }?.destination, 0)
    let balancedQueues = [
      CpuRunQueue(cluster: 1, load: 80, online: true),
      CpuRunQueue(cluster: 1, load: 80, online: true),
      CpuRunQueue(cluster: 1, load: 90, online: false),
    ]
    XCTAssertNil(balancedQueues.withUnsafeBufferPointer { queues in
      migrationCpus.withUnsafeBufferPointer { cpus in
        periodicClusterMigrationPlan(
          queues, cpus: cpus, cluster: 1, required: 1, job: 7,
          qos: SchedClass.normal, demand: 100, haveEfficiency: false)
      }
    })
    let wrongSibling = [migrationCPU(1, sibling: 8), migrationCPU(1), migrationCPU(1)]
    XCTAssertNil(migrationQueues.withUnsafeBufferPointer { queues in
      wrongSibling.withUnsafeBufferPointer { cpus in
        pullMigrationPlanForIdleCPU(
          queues, cpus: cpus, idleCPU: 0, required: 1, job: 7,
          qos: SchedClass.normal, haveEfficiency: false)
      }
    })

    let wakeCpus = [
      CpuOffer(
        online: true, features: 1, capacity: 500, energy: 4,
        load: 1, efficiency: true, idle: false, thermalHeadroom: true,
        runningSiblingJob: 0, isolatedSiblings: true),
      CpuOffer(
        online: true, features: 1, capacity: 900, energy: 3,
        load: 2, efficiency: false, idle: false, thermalHeadroom: true,
        runningSiblingJob: 0, isolatedSiblings: true),
      CpuOffer(
        online: true, features: 3, capacity: 1_000, energy: 5,
        load: 3, efficiency: false, idle: true, thermalHeadroom: true,
        runningSiblingJob: 0, isolatedSiblings: true),
    ]
    XCTAssertEqual(wakeCpus.withUnsafeBufferPointer {
      selectWakeCPU(
        $0, required: 1, job: 8, qos: SchedClass.interactive,
        demand: 800, haveEfficiency: true)
    }, 1)
    XCTAssertEqual(wakeCpus.withUnsafeBufferPointer {
      selectWakeCPU(
        $0, required: 1, job: 8, qos: SchedClass.utility,
        demand: 800, haveEfficiency: true)
    }, 2)
    XCTAssertEqual(wakeCpus.withUnsafeBufferPointer {
      selectWakeCPU(
        $0, required: 1, job: 8, qos: SchedClass.background,
        demand: 400, haveEfficiency: true)
    }, 0)
    XCTAssertEqual(wakeCpus.withUnsafeBufferPointer {
      selectWakeCPU(
        $0, required: 3, job: 8, qos: SchedClass.interactive,
        demand: 1_200, haveEfficiency: true)
    }, 2)

    let zeroCapacity = [
      CpuOffer(
        online: true, features: 1, capacity: 0, energy: 0,
        load: 0, efficiency: true, idle: true, thermalHeadroom: true,
        runningSiblingJob: 0, isolatedSiblings: false)
    ]
    XCTAssertNil(zeroCapacity.withUnsafeBufferPointer {
      selectWakeCPU(
        $0, required: 1, job: 8, qos: SchedClass.interactive,
        demand: 0, haveEfficiency: true)
    })

    var governor = ClusterFrequencyGovernor()
    let governorPoints = [
      FrequencyPoint(hz: 100, capacity: 250_000_000, energy: 4),
      FrequencyPoint(hz: 200, capacity: 600_000_000, energy: 6),
      FrequencyPoint(hz: 300, capacity: 1_000_000_000, energy: 9),
    ]
    governorPoints.withUnsafeBufferPointer { points in
      XCTAssertEqual(governor.update(
        busyNS: 200, elapsedNS: 1_000, qosBoostPpb: 0, workIntervalPpb: 0,
        points: points, thermalCeilingHz: 300), 0)
      XCTAssertEqual(governor.update(
        busyNS: 900, elapsedNS: 1_000, qosBoostPpb: 0, workIntervalPpb: 0,
        points: points, thermalCeilingHz: 300), 1)
      XCTAssertEqual(governor.update(
        busyNS: 900, elapsedNS: 1_000, qosBoostPpb: 0, workIntervalPpb: 900_000_000,
        points: points, thermalCeilingHz: 300), 2)
      XCTAssertEqual(governor.update(
        busyNS: 900, elapsedNS: 1_000, qosBoostPpb: 0, workIntervalPpb: 900_000_000,
        points: points, thermalCeilingHz: 200), 1)
      XCTAssertNil(governor.update(
        busyNS: 2, elapsedNS: 1, qosBoostPpb: 0, workIntervalPpb: 0,
        points: points, thermalCeilingHz: 300))
      XCTAssertEqual(governor.selectedPoint, 1)
      let utilizationBeforeFailedSelection = governor.utilization
      XCTAssertNil(governor.update(
        busyNS: 1_000, elapsedNS: 1_000, qosBoostPpb: 0, workIntervalPpb: 0,
        points: points, thermalCeilingHz: 0))
      XCTAssertEqual(governor.selectedPoint, 1)
      XCTAssertEqual(governor.utilization, utilizationBeforeFailedSelection)
    }

    var utilization = ClusterUtilization()
    XCTAssertEqual(utilization.charge(busyNS: 400, elapsedNS: 1_000), 400_000_000)
    XCTAssertEqual(utilization.charge(busyNS: 400, elapsedNS: 1_000), 400_000_000)
    XCTAssertEqual(utilization.charge(busyNS: 0, elapsedNS: 1_000), 300_000_000)
    XCTAssertEqual(utilization.charge(busyNS: 1_000, elapsedNS: 1_000), 475_000_000)
    var longWindow = ClusterUtilization()
    XCTAssertEqual(longWindow.charge(busyNS: .max / 2, elapsedNS: .max / 2 + 1), 999_999_999)
    XCTAssertNil(utilization.charge(busyNS: 2, elapsedNS: 1))
    XCTAssertNil(utilization.charge(busyNS: 0, elapsedNS: 0))
    XCTAssertEqual(utilization.ppb, 475_000_000)

    let critical = PreemptionCriticalSection(kind: .spinlock, enteredAt: 100)
    XCTAssertEqual(critical.status(exitedAt: 20_100), .withinBudget)
    XCTAssertEqual(critical.status(exitedAt: 20_101), .exceeded)
    XCTAssertEqual(critical.status(exitedAt: 99), .nonMonotonicClock)
    var monitor = PreemptionBudgetMonitor()
    XCTAssertTrue(monitor.enter(.perCPU, at: 100))
    XCTAssertTrue(monitor.enter(.spinlock, at: 110))
    XCTAssertEqual(monitor.exit(.spinlock, at: 20_000), .stillDisabled)
    XCTAssertEqual(monitor.exit(.perCPU, at: 20_100), .closed(.withinBudget))
    XCTAssertTrue(monitor.enter(.spinlock, at: 0))
    XCTAssertEqual(monitor.exit(.spinlock, at: 20_001), .closed(.exceeded))
    XCTAssertEqual(monitor.exit(.perCPU, at: 0), .invalid)
    XCTAssertTrue(monitor.enter(.perCPU, at: 100))
    XCTAssertEqual(monitor.exit(.perCPU, at: 99), .closed(.nonMonotonicClock))
    XCTAssertFalse(monitor.enter(.perCPU, at: 100))
  }

  func testWideDivisionAndFractionalPpbMatchFullWidthOracle() {
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    func next() -> UInt64 {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return state
    }
    for divisor in [UInt64(1), 10, 17, 1_000_000_000, 0xffff_ffff] {
      for _ in 0..<128 {
        let low = next()
        let high = divisor == 1 ? 0 : next() % divisor
        let actual = divideFullWidthBySmall(high: high, low: low, divisor: divisor)
        let expected = divisor.dividingFullWidth((high: high, low: low))
        XCTAssertEqual(actual.quotient, expected.quotient)
        XCTAssertEqual(actual.remainder, expected.remainder)
      }
    }

    XCTAssertEqual(fractionPpb(numerator: 1, denominator: 3, roundingUp: false), 333_333_333)
    XCTAssertEqual(fractionPpb(numerator: 1, denominator: 3, roundingUp: true), 333_333_334)
    XCTAssertEqual(fractionPpb(
      numerator: .max, denominator: .max, roundingUp: false), 1_000_000_000)
    XCTAssertEqual(fractionPpb(
      numerator: .max - 1, denominator: .max, roundingUp: false), 999_999_999)
    XCTAssertEqual(fractionPpb(numerator: 1, denominator: .max, roundingUp: true), 1)
    for _ in 0..<128 {
      let denominator = next() % 1_000_000_000 + 1
      let numerator = next() % (denominator + 1)
      let product = numerator.multipliedFullWidth(by: 1_000_000_000)
      let expected = denominator.dividingFullWidth(product).quotient
      XCTAssertEqual(
        fractionPpb(numerator: numerator, denominator: denominator, roundingUp: false),
        expected)
    }
    // Exercise the full width of monotonic-time and reservation inputs. The
    // ppb quotient still fits in thirty bits because the fraction is at most
    // one, even when both source operands occupy all 64 bits.
    let directProductLimit = UInt64.max / 1_000_000_000
    for numerator in [
      directProductLimit - 1, directProductLimit, directProductLimit + 1,
      directProductLimit + 1_000_000_000,
    ] {
      let denominator = numerator + 1
      let product = numerator.multipliedFullWidth(by: 1_000_000_000)
      let division = denominator.dividingFullWidth(product)
      XCTAssertEqual(
        fractionPpb(numerator: numerator, denominator: denominator, roundingUp: false),
        division.quotient)
      XCTAssertEqual(
        fractionPpb(numerator: numerator, denominator: denominator, roundingUp: true),
        division.quotient + (division.remainder == 0 ? 0 : 1))
    }
    for _ in 0..<256 {
      let denominator = next() % UInt64.max + 1
      let numerator = next() % denominator
      let product = numerator.multipliedFullWidth(by: 1_000_000_000)
      let division = denominator.dividingFullWidth(product)
      XCTAssertEqual(
        fractionPpb(numerator: numerator, denominator: denominator, roundingUp: false),
        division.quotient)
      XCTAssertEqual(
        fractionPpb(numerator: numerator, denominator: denominator, roundingUp: true),
        division.quotient + (division.remainder == 0 ? 0 : 1))
    }

    // The cluster aggregate helper keeps sums wider than UInt64 exact. These
    // oracle cases cross the 64-bit limb boundary and cover empty, full,
    // half and nearly-full utilization.
    XCTAssertNil(utilizationPpbFullWidth(
      numeratorHigh: 0, numeratorLow: 1, denominatorHigh: 0, denominatorLow: 0))
    XCTAssertNil(utilizationPpbFullWidth(
      numeratorHigh: 0, numeratorLow: 2, denominatorHigh: 0, denominatorLow: 1))
    XCTAssertEqual(utilizationPpbFullWidth(
      numeratorHigh: 0, numeratorLow: 1, denominatorHigh: 0, denominatorLow: 3),
      333_333_333)
    XCTAssertEqual(utilizationPpbFullWidth(
      numeratorHigh: 1, numeratorLow: 0, denominatorHigh: 3, denominatorLow: 0),
      333_333_333)
    XCTAssertEqual(utilizationPpbFullWidth(
      numeratorHigh: 1, numeratorLow: 0, denominatorHigh: 2, denominatorLow: 0),
      500_000_000)
    XCTAssertEqual(utilizationPpbFullWidth(
      numeratorHigh: 0, numeratorLow: 400, denominatorHigh: 0, denominatorLow: 400),
      1_000_000_000)
    XCTAssertEqual(utilizationPpbFullWidth(
      numeratorHigh: 4, numeratorLow: .max - 1,
      denominatorHigh: 4, denominatorLow: .max),
      999_999_999)
    XCTAssertEqual(utilizationPpbFullWidth(
      numeratorHigh: 0, numeratorLow: 1,
      denominatorHigh: .max, denominatorLow: .max),
      0)
  }

  func testDeadlineClusterLedgerAdmitsCapsReleasesAndMoves() throws {
    var storage = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 3)
    storage.withUnsafeMutableBufferPointer { buffer in
      var ledger = DeadlineClusterLedger(storage: buffer)
      XCTAssertFalse(ledger.addCluster(.max, capacityPpb: 1_000_000_000))
      XCTAssertFalse(ledger.addCluster(0, capacityPpb: 0))
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 4_000_000_000))
      XCTAssertFalse(ledger.addCluster(0, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.addCluster(1, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.addCluster(2, capacityPpb: 1_000_000_000))
      XCTAssertFalse(ledger.addCluster(3, capacityPpb: 1_000_000_000))
      XCTAssertEqual(ledger.usedPpb(of: 0), 0)
      XCTAssertNil(ledger.usedPpb(of: 9))

      // Four-core cluster caps at 90%: 3.6e9 of 4e9.
      XCTAssertTrue(ledger.admit(
        1_000_000_000, into: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertTrue(ledger.admit(
        1_000_000_000, into: 0, jobUsedPpb: 1_000_000_000, jobLimitPpb: .max, entitled: true))
      XCTAssertTrue(ledger.admit(
        1_000_000_000, into: 0, jobUsedPpb: 2_000_000_000, jobLimitPpb: .max, entitled: true))
      XCTAssertTrue(ledger.admit(
        600_000_000, into: 0, jobUsedPpb: 0, jobLimitPpb: 600_000_000, entitled: true))
      XCTAssertEqual(ledger.usedPpb(of: 0), 3_600_000_000)
      XCTAssertFalse(ledger.admit(
        1, into: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertFalse(ledger.admit(
        100_000_000, into: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: false))
      XCTAssertFalse(ledger.admit(
        100_000_000, into: 1, jobUsedPpb: 50_000_000, jobLimitPpb: 100_000_000, entitled: true))
      XCTAssertEqual(ledger.usedPpb(of: 0), 3_600_000_000)
      XCTAssertEqual(ledger.usedPpb(of: 1), 0)

      // Exact release only; over-release fails closed.
      XCTAssertFalse(ledger.release(3_600_000_001, from: 0))
      XCTAssertFalse(ledger.release(0, from: 0))
      XCTAssertTrue(ledger.release(600_000_000, from: 0))
      XCTAssertEqual(ledger.usedPpb(of: 0), 3_000_000_000)

      // Destination check precedes source debit; failure changes nothing.
      XCTAssertTrue(ledger.admit(
        900_000_000, into: 1, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertFalse(ledger.move(1_000_000_000, from: 0, to: 1))
      XCTAssertEqual(ledger.usedPpb(of: 0), 3_000_000_000)
      XCTAssertEqual(ledger.usedPpb(of: 1), 900_000_000)
      XCTAssertFalse(ledger.move(1_000_000_000, from: 0, to: 9))
      XCTAssertTrue(ledger.move(100_000_000, from: 0, to: 2))
      XCTAssertEqual(ledger.usedPpb(of: 0), 2_900_000_000)
      XCTAssertEqual(ledger.usedPpb(of: 1), 900_000_000)
      XCTAssertEqual(ledger.usedPpb(of: 2), 100_000_000)
      // Same-cluster move validates the reservation without changing totals.
      XCTAssertTrue(ledger.move(2_900_000_000, from: 0, to: 0))
      XCTAssertFalse(ledger.move(2_900_000_001, from: 0, to: 0))
      XCTAssertEqual(ledger.usedPpb(of: 0), 2_900_000_000)
    }
  }

  func testDeadlineClusterMoveUsesExactFractionalNinetyPercentCap() throws {
    var storage = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 2)
    storage.withUnsafeMutableBufferPointer { buffer in
      var ledger = DeadlineClusterLedger(storage: buffer)
      XCTAssertTrue(ledger.addCluster(10, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.addCluster(20, capacityPpb: 19))
      XCTAssertTrue(ledger.admit(
        17, into: 10, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertTrue(ledger.admit(
        1, into: 10, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
      XCTAssertTrue(ledger.move(17, from: 10, to: 20))
      XCTAssertEqual(ledger.usedPpb(of: 10), 1)
      XCTAssertEqual(ledger.usedPpb(of: 20), 17)
      // The exact boundary is 17.1 ppb, so the integer ledger is full at 17;
      // a failed destination check must not debit the source.
      XCTAssertFalse(ledger.move(1, from: 10, to: 20))
      XCTAssertEqual(ledger.usedPpb(of: 10), 1)
      XCTAssertEqual(ledger.usedPpb(of: 20), 17)
    }
  }

  func testDeadlineClusterLedgerKeepsUnsortedInsertionIndexed() throws {
    var storage = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 5)
    storage.withUnsafeMutableBufferPointer { buffer in
      var ledger = DeadlineClusterLedger(storage: buffer)
      for cluster in [UInt32(41), 7, 23, 3, 19] {
        XCTAssertTrue(ledger.addCluster(cluster, capacityPpb: 2_000_000_000))
      }
      for cluster in [UInt32(3), 7, 19, 23, 41] {
        XCTAssertEqual(ledger.capacityPpb(of: cluster), 2_000_000_000)
        XCTAssertTrue(ledger.admit(
          100_000_000, into: cluster,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
        XCTAssertEqual(ledger.usedPpb(of: cluster), 100_000_000)
      }
      XCTAssertNil(ledger.capacityPpb(of: 4))
      XCTAssertFalse(ledger.addCluster(19, capacityPpb: 1_000_000_000))
      XCTAssertFalse(ledger.move(100_000_000, from: 3, to: 4))
      XCTAssertTrue(ledger.move(100_000_000, from: 3, to: 41))
      XCTAssertEqual(ledger.usedPpb(of: 3), 0)
      XCTAssertEqual(ledger.usedPpb(of: 41), 200_000_000)
    }
  }
}
