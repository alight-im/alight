import XCTest
@testable import TarwinDeviceKit

/// Tests for DV-165 removal commitment: hot-unplug owns in-flight lifecycle
/// work before the first asynchronous removal driver call can race it.
final class DeviceKitRemovalCommitmentTests: XCTestCase {
  private func candidate() -> MatchCandidate {
    MatchCandidate(
      package: "pkg", driver: "drv",
      dictionary: MatchDictionary(forms: [("pci.class", .scalar(.u64(3)))], score: 100)!,
      driverAPI: DriverAPICatalog.firstVersion)
  }

  private func stable(_ low: UInt64) -> StableNodeID {
    StableNodeID(high: 0, low: low)
  }

  private func identity() -> DriverIdentity {
    DriverIdentity(package: "pkg", driver: "drv")
  }

  private func startNode(
    _ runtime: inout DeviceKitManagerRuntime, _ node: UInt64, instance: UInt64
  ) {
    _ = runtime.nodeDiscovered(
      node: node, stableID: stable(node), candidates: [candidate()], overrides: [], at: 1)
    _ = runtime.probeAccepted(node, at: 1)
    _ = runtime.driverStarted(
      node: node, identity: identity(), model: .perDevice, instance: instance,
      families: ["Block"], at: 1)
    _ = runtime.drainLogs()
  }

  private func process(for node: UInt64) -> DriverProcessKey {
    .perDevice(identity(), node: node)
  }

  func testCommitmentRetiresRestartTimerAndReplacementStartAnswer() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    let process = process(for: 1)
    let crash = runtime.processExited(process, instance: 7, cause: .crash, at: 2_000)
    XCTAssertEqual(crash.restartTimers.count, 1)
    let generation = try! XCTUnwrap(crash.restartTimers.first?.generation)

    runtime.nodeRemovalBegan(1)
    XCTAssertNil(runtime.pendingRestartTimer(for: 1))
    XCTAssertEqual(runtime.state(of: 1), .restarting)
    XCTAssertTrue(runtime.restartTimerFired(1, generation: generation, at: 2_100).isEmpty)

    let started = runtime.restartStarted(
      node: 1, identity: identity(), model: .perDevice, instance: 8,
      families: ["Block"], at: 2_200)
    XCTAssertTrue(started.isEmpty)
    XCTAssertNil(runtime.process(for: 1))
    XCTAssertEqual(runtime.state(of: 1), .restarting)
  }

  func testCrashAfterCommitmentKillsWithoutRestartOrBudgetConsumption() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    runtime.nodeRemovalBegan(1)

    let exit = runtime.processExited(process(for: 1), instance: 7, cause: .crash, at: 2_000)
    XCTAssertEqual(exit.nodeActions.map(\.action), [.killDriver])
    XCTAssertTrue(exit.restartTimers.isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .running)
    XCTAssertNil(runtime.pendingRestartTimer(for: 1))
    XCTAssertEqual(runtime.supervisors[1]?.budget.count, 0)
  }

  func testHangAfterCommitmentKillsWithoutRestart() {
    var runtime = DeviceKitManagerRuntime()
    startNode(&runtime, 1, instance: 7)
    runtime.nodeRemovalBegan(1)

    let process = process(for: 1)
    _ = runtime.evaluateHealth(process, at: 3_000)
    _ = runtime.evaluateHealth(process, at: 5_000)
    let hung = runtime.evaluateHealth(process, at: 7_000)
    XCTAssertEqual(hung.nodeActions.map(\.action), [.killDriver])
    XCTAssertFalse(hung.nodeActions.contains {
      if case .scheduleRestart = $0.action { return true }
      return false
    })
    XCTAssertTrue(hung.restartTimers.isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .running)
    XCTAssertEqual(runtime.supervisors[1]?.budget.count, 0)
  }

  func testInFlightProbeAndStartAnswersAreInertAfterCommitment() {
    var runtime = DeviceKitManagerRuntime()
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [candidate()], overrides: [], at: 1)
    runtime.nodeRemovalBegan(1)
    XCTAssertTrue(runtime.probeAccepted(1, at: 2).isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .matching)

    var second = DeviceKitManagerRuntime()
    _ = second.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [candidate()], overrides: [], at: 1)
    _ = second.probeAccepted(1, at: 2)
    second.nodeRemovalBegan(1)
    let started = second.driverStarted(
      node: 1, identity: identity(), model: .perDevice, instance: 7,
      families: ["Block"], at: 3)
    XCTAssertTrue(started.isEmpty)
    XCTAssertEqual(second.state(of: 1), .starting)
    XCTAssertNil(second.process(for: 1))
  }

  func testSharedProcessExitRestartsOnlyMembersOutsideRemoval() {
    var runtime = DeviceKitManagerRuntime()
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stable(1), candidates: [candidate()], overrides: [], at: 1)
    _ = runtime.probeAccepted(1, at: 1)
    _ = runtime.driverStarted(
      node: 1, identity: identity(), model: .shared, instance: 7,
      families: ["Block"], at: 1)
    _ = runtime.nodeDiscovered(
      node: 2, stableID: stable(2), candidates: [candidate()], overrides: [], at: 1)
    _ = runtime.probeAccepted(2, at: 1)
    _ = runtime.driverStarted(
      node: 2, identity: identity(), model: .shared, instance: 7,
      families: ["Block"], at: 1)
    runtime.nodeRemovalBegan(1)

    let shared = DriverProcessKey.shared(identity())
    let exit = runtime.processExited(shared, instance: 7, cause: .crash, at: 2_000)
    XCTAssertEqual(exit.nodeActions.map(\.node), [1, 2, 2])
    XCTAssertEqual(
      exit.nodeActions.map(\.action),
      [.killDriver, .killDriver, .scheduleRestart(afterMilliseconds: 0)])
    XCTAssertEqual(runtime.state(of: 1), .running)
    XCTAssertEqual(runtime.state(of: 2), .restarting)
    XCTAssertNil(runtime.pendingRestartTimer(for: 1))
    XCTAssertNotNil(runtime.pendingRestartTimer(for: 2))
  }

  func testCoordinatorCommitsBeforeFirstCallAndFinalizesOnceInRemovalOrder() throws {
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    startNode(&runtime, 1, instance: 7)
    startNode(&runtime, 2, instance: 8)
    let removal = HardwareRemovalPlan(
      root: 1, ordering: .orderly,
      script: [
        .prepareForRemoval(node: 2), .prepareForRemoval(node: 1),
        .stopRemoved(node: 2), .stopRemoved(node: 1),
      ])
    var coordinator = try XCTUnwrap(
      DeviceKitHardwareRemovalCoordinator(
        plan: HardwareReconciliationPlan(removals: [removal])))
    let offer = DriverUpdateOffer(
      package: "pkg", driver: "drv", version: "2", packageDigest: 99,
      driverAPI: DriverAPICatalog.firstVersion)
    updates.nodeDiscovered(1)
    updates.nodeDiscovered(2)
    let installed = updates.install(
      node: 2, offer: offer, currentVersion: "1", outstandingRequests: 0, at: 2_900)
    let updateTimer = try XCTUnwrap(installed.timers.first)
    XCTAssertEqual(updateTimer.dueAt, 3_000)

    let initial = coordinator.start(runtime: &runtime, updates: &updates)
    XCTAssertEqual(initial.count, 1)
    XCTAssertEqual(initial.first?.step, .prepareForRemoval(node: 2))
    XCTAssertEqual(runtime.supervisors[1]?.removalCommitted, true)
    XCTAssertEqual(runtime.supervisors[2]?.removalCommitted, true)
    XCTAssertEqual(updates.supervisedNodeCount, 0)
    XCTAssertTrue(
      updates.idleTimerFired(
        node: 2, generation: updateTimer.generation, at: updateTimer.dueAt).isEmpty,
      "an update timer already queued before removal must never start work for leaving hardware")

    // A crash while the orderly script is still preparing cannot restart
    // either leaving node.
    _ = runtime.processExited(process(for: 2), instance: 8, cause: .crash, at: 2_000)
    XCTAssertEqual(runtime.state(of: 2), .running)
    XCTAssertNil(runtime.pendingRestartTimer(for: 2))

    var call = try XCTUnwrap(initial.first)
    var lifecycle = ManagerDecision()
    var sawFinished = false
    for index in 0..<4 {
      let completion = coordinator.complete(
        call, result: .success(()), runtime: &runtime, updates: &updates, at: 3_000 + UInt64(index))
      if index < 3 {
        guard case .issued(let next) = completion.batch else {
          XCTFail("removal script stopped before its barrier")
          return
        }
        XCTAssertTrue(completion.lifecycle.isEmpty)
        call = next
      } else {
        XCTAssertEqual(completion.batch, .finished)
        lifecycle = completion.lifecycle
        sawFinished = true
      }
    }
    XCTAssertTrue(sawFinished)
    XCTAssertEqual(
      lifecycle.nodeActions.map(\.node), [2, 1])
    XCTAssertEqual(
      lifecycle.nodeActions.map(\.action), [.stopDriver, .stopDriver])
    XCTAssertNil(runtime.state(of: 1))
    XCTAssertNil(runtime.state(of: 2))
    XCTAssertTrue(coordinator.finishLifecycle(runtime: &runtime, updates: &updates, at: 4_000).isEmpty)
  }
}
