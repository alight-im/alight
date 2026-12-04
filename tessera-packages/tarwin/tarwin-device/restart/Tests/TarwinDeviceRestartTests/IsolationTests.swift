import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceRestart
import XCTest

final class IsolationTests: XCTestCase {
  func testOneLiveLeasePerGroupAndStrictlyNewerReplacementEpochs() throws {
    var table = IsolationLeaseTable()
    XCTAssertTrue(table.addDevice(node: 10, group: 70).isSuccess)
    let first = try table.grant(node: 10, process: 900, epoch: 4).get()
    XCTAssertEqual(table.status(of: first), .current)

    switch table.grant(node: 10, process: 901, epoch: 5) {
    case .failure(.leaseAlreadyLive(let live)): XCTAssertEqual(live, first)
    default: XCTFail("a second live lease entered an inseparable group")
    }
    XCTAssertTrue(table.revoke(first))
    XCTAssertEqual(table.status(of: first), .stale(current: nil))

    switch table.grant(node: 10, process: 901, epoch: 4) {
    case .failure(.staleEpoch(let group, let floor, let proposed)):
      XCTAssertEqual(group, 70)
      XCTAssertEqual(floor, 4)
      XCTAssertEqual(proposed, 4)
    default: XCTFail("an epoch repetition was accepted")
    }
    let replacement = try table.grant(node: 10, process: 901, epoch: 5).get()
    XCTAssertEqual(table.status(of: first), .stale(current: replacement))
    XCTAssertEqual(table.status(of: replacement), .current)
  }

  func testEveryMemberOfAnInseparableGroupIsIndexedAndRemovalInvalidatesTheLease() throws {
    var table = IsolationLeaseTable()
    XCTAssertTrue(table.addDevice(node: 10, group: 70).isSuccess)
    XCTAssertTrue(table.addDevice(node: 11, group: 70).isSuccess)
    XCTAssertTrue(table.addDevice(node: 12, group: 70).isSuccess)
    XCTAssertEqual(table.members(of: 70), [10, 11, 12])
    let lease = try table.grant(node: 11, process: 900, epoch: 1).get()

    let removal = table.removeDevice(node: 12)
    XCTAssertEqual(removal?.invalidatedLease, lease)
    XCTAssertEqual(removal?.remainingMembers, [10, 11])
    XCTAssertNil(table.lease(for: 70))
    XCTAssertEqual(table.status(of: lease), .stale(current: nil))

    // The floor survives removal: re-adding the topology cannot resurrect the
    // old lease or epoch as a replacement.
    XCTAssertTrue(table.addDevice(node: 12, group: 70).isSuccess)
    switch table.grant(node: 12, process: 901, epoch: 1) {
    case .failure(.staleEpoch): break
    default: XCTFail("removal reset the group's epoch floor")
    }
    let regrant = try table.grant(node: 12, process: 901, epoch: 2).get()
    XCTAssertEqual(regrant.epoch, 2)
  }

  func testFinalRemovalForgetsTheTopologyEpochFloor() throws {
    var table = IsolationLeaseTable()
    XCTAssertTrue(table.addDevice(node: 10, group: 70).isSuccess)
    let lease = try table.grant(node: 10, process: 900, epoch: 9).get()
    let removal = table.removeDevice(node: 10)
    XCTAssertEqual(removal?.invalidatedLease, lease)
    XCTAssertEqual(removal?.remainingMembers, [])
    XCTAssertEqual(table.epochFloor(for: 70), 0)
    XCTAssertEqual(table.status(of: lease), .foreign)

    // Kernel slot epochs are monotonic across hot-plug, so the replacement of
    // a later enumeration is still strictly newer even though no per-history
    // floor entry is retained forever.
    XCTAssertTrue(table.addDevice(node: 20, group: 70).isSuccess)
    let regrant = try table.grant(node: 20, process: 901, epoch: 10).get()
    XCTAssertEqual(table.status(of: regrant), .current)
  }

  func testGroupExpansionInvalidatesTheLeaseGrantedForTheSmallerTopology() throws {
    var table = IsolationLeaseTable()
    XCTAssertTrue(table.addDevice(node: 10, group: 70).isSuccess)
    let lease = try table.grant(node: 10, process: 900, epoch: 1).get()
    let addition = try table.addDevice(node: 11, group: 70).get()
    XCTAssertEqual(addition.invalidatedLease, lease)
    XCTAssertNil(table.lease(for: 70))
    XCTAssertEqual(table.status(of: lease), .stale(current: nil))
    XCTAssertEqual(table.members(of: 70), [10, 11])
  }

  func testMembershipConflictsAndForeignIdentityAreRefused() {
    var table = IsolationLeaseTable()
    XCTAssertTrue(table.addDevice(node: 10, group: 70).isSuccess)
    XCTAssertFalse(table.addDevice(node: 10, group: 70).isSuccess)
    switch table.addDevice(node: 10, group: 71) {
    case .failure(.nodeInAnotherGroup): break
    default: XCTFail("a node moved groups without removal")
    }
    switch table.grant(node: 99, process: 1, epoch: 1) {
    case .failure(.unknownNode(99)): break
    default: XCTFail("an unknown node received a lease")
    }
    let foreign = GroupLease(node: 99, group: 70, process: 900, epoch: 1)
    XCTAssertEqual(table.status(of: foreign), .foreign)
    XCTAssertFalse(table.revoke(foreign))
  }

  func testResetEscalatesOnlyAfterDefiniteFailureAndRetriesUncertainty() {
    var plan = DeviceResetPlan(capabilities: DeviceResetCapabilities(
      functionLevel: true, bus: true, platform: true))
    XCTAssertEqual(plan.begin(), .attempt(.functionLevel))
    XCTAssertEqual(plan.finish(.functionLevel, outcome: .uncertain), .retry(.functionLevel))
    XCTAssertEqual(plan.finish(.functionLevel, outcome: .failed), .attempt(.bus))
    XCTAssertEqual(plan.finish(.bus, outcome: .failed), .attempt(.platform))
    XCTAssertEqual(plan.finish(.platform, outcome: .succeeded), .complete(.platform))

    var none = DeviceResetPlan(capabilities: DeviceResetCapabilities(
      functionLevel: false, bus: false, platform: false))
    XCTAssertEqual(none.begin(), .unavailable)

    var busOnly = DeviceResetPlan(capabilities: DeviceResetCapabilities(
      functionLevel: false, bus: true, platform: true))
    XCTAssertEqual(busOnly.begin(), .attempt(.bus))
  }

  func testStateHandoffPreservesSameVersionAndZeroesAcrossVersionChange() {
    var handoff = testHandoff()
    let memory = handoff.memory
    handoff.initialStartSucceeded(version: testVersion("1.0"))

    let same = handoff.prepareReplacement(version: testVersion("1.0"))
    XCTAssertEqual(same.memory, memory)
    XCTAssertFalse(same.zeroRequired)
    XCTAssertTrue(same.preserved)

    let changed = handoff.prepareReplacement(version: testVersion("1.1"))
    XCTAssertTrue(changed.zeroRequired)
    XCTAssertFalse(changed.preserved)
    // Preparation is not commitment: a failed replacement does not make the
    // new version the source of truth.
    XCTAssertTrue(handoff.prepareReplacement(version: testVersion("1.1")).zeroRequired)
    handoff.replacementStartSucceeded(version: testVersion("1.1"))
    XCTAssertFalse(handoff.prepareReplacement(version: testVersion("1.1")).zeroRequired)

    handoff.invalidate()
    XCTAssertTrue(handoff.prepareReplacement(version: testVersion("1.1")).zeroRequired)
  }
}

private extension Result {
  var isSuccess: Bool {
    if case .success = self { return true }
    return false
  }
}
