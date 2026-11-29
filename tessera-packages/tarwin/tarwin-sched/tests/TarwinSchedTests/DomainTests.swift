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
    XCTAssertTrue(dispatchBefore(normal, interactive, 100_000_010))
    XCTAssertFalse(dispatchBefore(normal, deadline, 100_000_010))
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
    }, 1)
    XCTAssertEqual(idleStates.withUnsafeBufferPointer {
      selectIdleState($0, predictedIdleNS: 800, wakeLatencyToleranceNS: 20)
    }, 0)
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

    let critical = PreemptionCriticalSection(kind: .spinlock, enteredAt: 100)
    XCTAssertEqual(critical.status(exitedAt: 20_100), .withinBudget)
    XCTAssertEqual(critical.status(exitedAt: 20_101), .exceeded)
    XCTAssertEqual(critical.status(exitedAt: 99), .nonMonotonicClock)
  }
}
