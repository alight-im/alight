import TarwinSched
import XCTest

private final class ThermalMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

final class ThermalThrottleTests: XCTestCase {
  func testBackgroundCapExhaustsAndRenewsAtWindow() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    let policy = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 500_000_000)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .unchanged(thread: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 0), 500)

    XCTAssertEqual(heart.dispatch(now: 500), .enteredIdle(from: 1))
    XCTAssertEqual(heart.dispatch(now: 999), .remainedIdle)
    XCTAssertEqual(heart.dispatch(now: 1_000), .leftIdle(to: 1))
  }

  func testZeroCapRestrictsClassButInteractiveDonationIsProtected() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    let policy = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 0)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .remainedIdle)

    XCTAssertEqual(heart.wake(1, now: 10), .remainedIdle)
    XCTAssertTrue(heart.propagateQoS(1, to: SchedClass.interactive, now: 20))
    XCTAssertEqual(heart.running, 1)
  }

  func testUtilityAndInitiatedCapsAreIndependent() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.utility))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.initiated))
    let policy = ThermalThrottlePolicy(
      windowNS: 1_000, utilityCapPpb: 0, initiatedCapPpb: 500_000_000)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .remainedIdle)

    XCTAssertEqual(heart.wake(2, now: 10), .remainedIdle)
    XCTAssertEqual(heart.wake(3, now: 20), .leftIdle(to: 3))
  }

  func testRestrictedHigherClassCompetitorWaitsForWindowNotImmediateTimer() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.initiated))
    let policy = ThermalThrottlePolicy(windowNS: 1_000, initiatedCapPpb: 0)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .remainedIdle)

    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 10), .unchanged(thread: 1))
    // The restricted higher-class thread cannot preempt. The only useful
    // event is renewal of the thermal window that makes it eligible again.
    XCTAssertEqual(heart.nextSliceEnd(now: 10), 1_000)
  }

  func testExpiredThermalWindowsDoNotEraseCpuService() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let policy = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 500_000_000)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .unchanged(thread: 1))

    XCTAssertEqual(heart.serviceTime(1, now: 2_500), 2_500)
    XCTAssertEqual(heart.dispatch(now: 2_500), .enteredIdle(from: 1))
    XCTAssertEqual(heart.dispatch(now: 2_999), .remainedIdle)
    XCTAssertEqual(heart.dispatch(now: 3_000), .leftIdle(to: 1))
  }

  func testInvalidPolicyIsRejectedAndUncappedLoneThreadStaysTickless() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertNil(heart.applyThermalThrottlePolicy(ThermalThrottlePolicy(windowNS: 0), now: 0))

    XCTAssertTrue(heart.create(id: 4, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(4, now: 0), .leftIdle(to: 4))
    XCTAssertEqual(heart.nextSliceEnd(now: 0), nil)

    let policy = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 0)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .unchanged(thread: 4))
    XCTAssertEqual(heart.nextSliceEnd(now: 0), nil)
  }
}
