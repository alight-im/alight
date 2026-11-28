import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceRestart
import XCTest

final class CenterTests: XCTestCase {
  private func center(
    node: UInt64 = 10, group: UInt64 = 70, process: UInt64 = 900
  ) -> (DriverRestartCenter, GroupLease) {
    var center = DriverRestartCenter()
    XCTAssertTrue(center.addDevice(node: node, group: group).isSuccess)
    let lease: GroupLease
    switch center.bindDriver(
      node: node, process: process, epoch: 1, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage)
    {
    case .success(let granted): lease = granted
    case .failure(let rejection): fatalError("binding failed: \(rejection)")
    }
    return (center, lease)
  }

  func testBindingComposesGroupInventoryAndTheRestartMachineAtomically() {
    var center = DriverRestartCenter()
    XCTAssertTrue(center.addDevice(node: 10, group: 70).isSuccess)
    XCTAssertTrue(center.addDevice(node: 11, group: 70).isSuccess)
    guard case .success(let lease) = center.bindDriver(
      node: 10, process: 900, epoch: 1, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage)
    else { return XCTFail("initial binding failed") }
    XCTAssertEqual(center.leaseStatus(of: lease), .current)
    XCTAssertEqual(center.liveLeaseCount, 1)
    XCTAssertNotNil(center.orchestrator(for: 10))

    switch center.bindDriver(
      node: 10, process: 901, epoch: 2, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage)
    {
    case .failure(.duplicateBinding): break
    default: XCTFail("a duplicate node binding was admitted")
    }

    switch center.bindDriver(
      node: 11, process: 901, epoch: 2, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage)
    {
    case .failure(.isolation(.leaseAlreadyLive(let live))): XCTAssertEqual(live, lease)
    default: XCTFail("a second driver entered an inseparable group")
    }
    XCTAssertEqual(center.bindingCount, 1)
  }

  func testFailureRetiresLeaseAuthorityAndTheReplacementMustSatisfyBothSides() throws {
    var (center, lease) = center()
    let failure = center.processTerminated(process: 900, at: 0)
    XCTAssertTrue(failure.contains(.containDevice(lease, cause: .terminated)))
    XCTAssertEqual(center.liveLeaseCount, 0)
    XCTAssertEqual(center.leaseStatus(of: lease), .stale(current: nil))

    let ready = center.containmentFinished(group: 70, epoch: 1, at: 10)
    XCTAssertNotNil(startRequest(ready))
    XCTAssertFalse(center.replacementLeaseWouldBeAdmitted(node: 10, process: 901, epoch: 1))
    switch center.replacementLeaseCreated(node: 10, process: 901, epoch: 1) {
    case .failure(.replacementNotAdmitted): break
    default: XCTFail("a stale replacement epoch reached the center")
    }
    XCTAssertEqual(center.liveLeaseCount, 0)

    XCTAssertTrue(center.replacementLeaseWouldBeAdmitted(node: 10, process: 901, epoch: 2))
    let replacement = try center.replacementLeaseCreated(node: 10, process: 901, epoch: 2).get()
    XCTAssertEqual(center.leaseStatus(of: replacement), .current)
    XCTAssertEqual(center.liveLeaseCount, 1)

    let restored = center.replacementStartSucceeded(lease: replacement, at: 300)
    XCTAssertEqual(restored.count, 1)
    XCTAssertEqual(center.orchestrator(for: 10)?.state, .running)
  }

  func testAFailedReplacementLosesItsOwnLeaseAndCannotReuseItsEpoch() throws {
    var (center, _) = center()
    _ = center.processTerminated(process: 900, at: 0)
    _ = center.containmentFinished(group: 70, epoch: 1, at: 10)
    let replacement = try center.replacementLeaseCreated(node: 10, process: 901, epoch: 2).get()

    let failed = center.replacementStartFailed(lease: replacement, processTerminated: true, at: 20)
    XCTAssertTrue(failed.contains(.containDevice(replacement, cause: .startFailure)))
    XCTAssertEqual(center.liveLeaseCount, 0)
    XCTAssertEqual(center.leaseStatus(of: replacement), .stale(current: nil))
    _ = center.containmentFinished(group: 70, epoch: 2, at: 30)

    switch center.replacementLeaseCreated(node: 10, process: 902, epoch: 2) {
    case .failure(.replacementNotAdmitted): break
    default: XCTFail("the failed replacement epoch was reused")
    }
  }

  func testAnExhaustedCandidateCanBeRetiredAndTheNextDriverBound() throws {
    var (center, _) = center()
    _ = center.processTerminated(process: 900, at: 0)
    var now: UInt64 = 0
    var effects = center.containmentFinished(group: 70, epoch: 1, at: now)

    for _ in 2...5 {
      XCTAssertNotNil(startRequest(effects))
      effects = center.replacementLaunchFailed(node: 10, at: now)
      if let delay = scheduledDelay(effects) {
        now += delay
        effects = center.restartTimerFired(node: 10, at: now)
      }
    }
    XCTAssertTrue(effects.contains(.markFailed(node: 10, group: 70)))
    XCTAssertEqual(center.orchestrator(for: 10)?.state, .failed)

    XCTAssertTrue(center.retireFailedBinding(node: 10))
    XCTAssertEqual(center.bindingCount, 0)
    let next = try center.bindDriver(
      node: 10, process: 950, epoch: 2, driverVersion: testVersion("2.0"),
      restartState: testHandoff(), budgetKind: .storage).get()
    XCTAssertEqual(center.leaseStatus(of: next), .current)
  }

  func testRemovalOfAnyGroupMemberEndsTheBindingAndForgetsItsTerminalMachine() {
    var center = DriverRestartCenter()
    XCTAssertTrue(center.addDevice(node: 10, group: 70).isSuccess)
    XCTAssertTrue(center.addDevice(node: 11, group: 70).isSuccess)
    guard case .success(let lease) = center.bindDriver(
      node: 10, process: 900, epoch: 1, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage)
    else { return XCTFail("initial binding failed") }
    let removed = center.deviceMemberRemoved(node: 11, at: 100)
    XCTAssertTrue(removed.contains(.terminateProcess(lease)))
    XCTAssertTrue(removed.contains(.completeOperationsDeviceRemoved(group: 70)))
    XCTAssertEqual(center.bindingCount, 0)
    XCTAssertEqual(center.liveLeaseCount, 0)
    XCTAssertEqual(center.leaseStatus(of: lease), .stale(current: nil))
    XCTAssertEqual(center.members(ofGroup: 70), [10])
  }

  func testRemovalDuringAHungRestartTerminatesTheStillLiveProcessOnce() {
    var (center, lease) = center()
    _ = center.watchdogHung(process: 900, at: 10)
    let removed = center.deviceRemoved(node: 10, at: 20)
    XCTAssertEqual(
      removed.filter { $0 == .terminateProcess(lease) }.count, 1)
    XCTAssertTrue(removed.contains(.completeOperationsDeviceRemoved(group: 70)))
    XCTAssertEqual(center.bindingCount, 0)
  }
}

private extension Result {
  var isSuccess: Bool {
    if case .success = self { return true }
    return false
  }
}
