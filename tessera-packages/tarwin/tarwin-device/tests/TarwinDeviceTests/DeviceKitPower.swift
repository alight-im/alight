import TarwinDeviceKit
import XCTest

final class DeviceKitPowerTests: XCTestCase {
  private func insert(
    _ registry: inout DeviceKitRegistry, _ id: UInt64, power: Set<UInt64> = []
  ) {
    XCTAssertNil(
      registry.insert(
        id: id, stableID: StableNodeID(high: 0, low: id), name: "n\(id)", provider: 0,
        properties: [:], powerDependencies: power))
  }

  func testRegistryPublishesBusIndependentPowerStates() {
    var registry = DeviceKitRegistry()!
    insert(&registry, 1)
    XCTAssertEqual(registry.node(1)?.powerState, .on)
    XCTAssertNil(registry.setPowerState(1, state: .standby))
    XCTAssertEqual(registry.node(1)?.powerState, .standby)
    XCTAssertNil(registry.setPowerState(1, state: .off))
    XCTAssertEqual(registry.node(1)?.powerState, .off)
  }

  func testPowerPlaneSuspendAndResumeOrdersAreExactReverses() {
    var registry = DeviceKitRegistry()!
    insert(&registry, 1)  // power supplier
    insert(&registry, 2, power: [1])
    insert(&registry, 3, power: [1])
    insert(&registry, 4, power: [2, 3])
    insert(&registry, 9)  // independent node, deterministic identifier order
    let suspend = registry.powerPlaneSuspendOrder()
    XCTAssertEqual(suspend, [4, 2, 3, 1, 9])
    XCTAssertEqual(registry.powerPlaneResumeOrder(), suspend?.reversed())
  }

  func testRuntimePowerWaitsForContinuousIdleDelay() {
    let policy = RuntimePowerPolicy(idleDelayMilliseconds: 50)
    XCTAssertEqual(policy.evaluate(idleSince: nil, now: 1_000, assertions: []), .keepOn)
    XCTAssertEqual(policy.evaluate(idleSince: 1_000, now: 1_049, assertions: []), .keepOn)
    XCTAssertEqual(policy.evaluate(idleSince: 1_000, now: 1_050, assertions: []), .suspend(.off))
  }

  func testStrictestAssertionChoosesDeepestToleratedState() {
    let policy = RuntimePowerPolicy(idleDelayMilliseconds: 0)
    func assertion(_ ms: UInt64) -> PowerAssertion {
      PowerAssertion(maximumResumeLatencyMilliseconds: ms)
    }
    XCTAssertEqual(policy.deepestToleratedState(assertions: []), .off)
    XCTAssertEqual(policy.deepestToleratedState(assertions: [assertion(0)]), .on)
    XCTAssertEqual(policy.deepestToleratedState(assertions: [assertion(1), assertion(10)]), .idle)
    XCTAssertEqual(policy.deepestToleratedState(assertions: [assertion(10), assertion(500)]), .standby)
    XCTAssertEqual(policy.deepestToleratedState(assertions: [assertion(11), assertion(500)]), .off)
    XCTAssertEqual(
      policy.evaluate(idleSince: 10, now: 10, assertions: [assertion(0)]), .keepOn)
    XCTAssertEqual(
      policy.evaluate(idleSince: 10, now: 10, assertions: [assertion(1)]), .suspend(.idle))
  }
}
