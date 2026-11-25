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

  func testDefaultSharesTheInitiatedCap() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    let policy = ThermalThrottlePolicy(windowNS: 1_000, initiatedCapPpb: 500_000_000)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .remainedIdle)

    // Default cannot escape the UserInitiated cap by remaining unclassified:
    // it receives half the window, then waits for the window to renew.
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.nextSliceEnd(now: 0), 500)
    XCTAssertEqual(heart.dispatch(now: 500), .enteredIdle(from: 1))
    XCTAssertEqual(heart.dispatch(now: 999), .remainedIdle)
    XCTAssertEqual(heart.dispatch(now: 1_000), .leftIdle(to: 1))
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

  /// A composer that states the caps on every pass, more often than the
  /// window, must not renew a capped class's allowance with each pass.
  func testStatingTheSameCapsAgainKeepsTheWindowAndItsService() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    let policy = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 500_000_000)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 0), .unchanged(thread: 1))

    // Passes every 100 ns: the thread runs its half window and no more.
    var now: UInt64 = 100
    while now < 500 {
      XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: now), .unchanged(thread: 1))
      now += 100
    }
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 500), .enteredIdle(from: 1))
    while now < 1_000 {
      XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: now), .remainedIdle)
      now += 100
    }
    XCTAssertEqual(heart.serviceTime(1, now: 999), 500)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 1_000), .leftIdle(to: 1))
    XCTAssertEqual(heart.thermalThrottlePolicy, policy)

    // Tighter caps over the same window are held against what the class
    // has already had of it: 400 ns of a 100 ns allowance stops it at once,
    // until the window that began at 1,000 ends.
    let tighter = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 100_000_000)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(tighter, now: 1_400), .enteredIdle(from: 1))
    XCTAssertEqual(heart.dispatch(now: 1_999), .remainedIdle)
    XCTAssertEqual(heart.dispatch(now: 2_000), .leftIdle(to: 1))
    XCTAssertEqual(heart.dispatch(now: 2_100), .enteredIdle(from: 1))

    // Caps over another window start that window when they are stated.
    let longer = ThermalThrottlePolicy(windowNS: 4_000, backgroundCapPpb: 100_000_000)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(longer, now: 2_200), .leftIdle(to: 1))
    XCTAssertEqual(heart.dispatch(now: 2_599), .unchanged(thread: 1))
    XCTAssertEqual(heart.dispatch(now: 2_600), .enteredIdle(from: 1))
    XCTAssertEqual(heart.applyThermalThrottlePolicy(nil, now: 2_700), .leftIdle(to: 1))
    XCTAssertNil(heart.thermalThrottlePolicy)
  }

  /// Caps stated while the CPU is inside a kernel floating-point bracket
  /// are enforced from the bracket's end, not lost.
  func testCapsStatedInsideAKernelFloatingPointBracketApplyWhenItEnds() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: ThermalMachine())
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    let policy = ThermalThrottlePolicy(windowNS: 1_000, backgroundCapPpb: 0)
    XCTAssertEqual(heart.applyThermalThrottlePolicy(policy, now: 10), .unchanged(thread: 1))
    XCTAssertEqual(heart.running, 1)
    XCTAssertEqual(heart.thermalThrottlePolicy, policy)
    XCTAssertEqual(
      heart.leaveKernelFloatingPoint(now: 20), .completed(.enteredIdle(from: 1)))
    XCTAssertEqual(heart.dispatch(now: 5_000), .remainedIdle)
  }
}
