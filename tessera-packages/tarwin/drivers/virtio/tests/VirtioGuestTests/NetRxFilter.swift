import XCTest

@testable import VirtioGuest

final class NetRxFilterTests: XCTestCase {
  // MARK: negotiation evidence

  private func snapshot(features: UInt64) -> NetConfiguration? {
    var b = [UInt8](repeating: 0, count: 64)
    b[0] = 2  // a unicast MAC
    return NetConfiguration.snapshot(
      features: features, configBytes: 64, generation: { 0 }, read: { b[$0] })
  }

  func testReceiveFilteringNegotiationRequiresTheControlQueue() {
    XCTAssertNotEqual(NetConfiguration.deviceBits & virtioNetCtrlRxFeature, 0)
    XCTAssertNotEqual(
      NetConfiguration.deviceBits(offered: virtioNetCtrlRxFeature | virtioNetCtrlVqFeature)
        & virtioNetCtrlRxFeature, 0)
    XCTAssertEqual(
      NetConfiguration.deviceBits(offered: virtioNetCtrlRxFeature) & virtioNetCtrlRxFeature, 0)
    XCTAssertEqual(NetConfiguration.deviceBits(offered: 0) & virtioNetCtrlRxFeature, 0)
  }

  func testReceiveFilteringEvidenceComesFromTheNegotiatedFeature() {
    XCTAssertEqual(
      snapshot(features: virtioNetCtrlRxFeature | 32)?.receiveFiltering, true)
    XCTAssertEqual(snapshot(features: 32)?.receiveFiltering, false)
  }

  // MARK: command wire shape

  private func controlQueue() -> SplitQueue {
    var q = SplitQueue()
    _ = q.initialize(4)
    return q
  }

  func testModeCommandPublishesTheExactThreePartCommand() {
    var q = controlQueue()
    var headerBytes: [UInt8] = []
    var dataBytes: [UInt8] = []
    var chain: [(UInt64, UInt32, UInt16)] = []
    let ok = submitNetRxFilterCommand(
      &q, 77, command: .promiscuous(true), header: 0x1000, data: 0x2000, ack: 0x3000,
      { _, bytes in headerBytes = bytes },
      { _, bytes in dataBytes = bytes },
      { _, address, length, flags, _ in chain.append((address, length, flags)) },
      { _, _ in }, { _ in })
    XCTAssertTrue(ok)
    XCTAssertEqual(headerBytes, [0, 0])  // VIRTIO_NET_CTRL_RX, PROMISC
    XCTAssertEqual(dataBytes, [1])
    XCTAssertEqual(chain.count, 3)
    XCTAssertEqual(chain[0].0, 0x1000); XCTAssertEqual(chain[0].1, 2); XCTAssertEqual(chain[0].2, 1)
    XCTAssertEqual(chain[1].0, 0x2000); XCTAssertEqual(chain[1].1, 1); XCTAssertEqual(chain[1].2, 1)
    XCTAssertEqual(chain[2].0, 0x3000); XCTAssertEqual(chain[2].1, 1); XCTAssertEqual(chain[2].2, 2)
  }

  func testAllMulticastCommandBytes() {
    XCTAssertEqual(netRxFilterCommandHeader(.allMulticast(false)), [0, 1])
    XCTAssertEqual(netRxFilterCommandData(.allMulticast(false)), [0])
    XCTAssertEqual(netRxFilterCommandData(.allMulticast(true)), [1])
  }

  func testTableSetBytesAreTheExactWireStructure() {
    let unicast = [[UInt8]([0x02, 0, 0, 0, 0, 1])]
    let multicast = [[UInt8]([0x03, 0, 0, 0, 0, 2]), [UInt8]([0x01, 0, 0x5e, 0, 0, 3])]
    let command = NetRxFilterCommand.validatedMacTableSet(unicast: unicast, multicast: multicast)
    XCTAssertNotNil(command)
    XCTAssertEqual(netRxFilterCommandHeader(command!), [1, 0])
    XCTAssertEqual(
      netRxFilterCommandData(command!),
      [
        1, 0, 0, 0,  // one unicast entry
        0x02, 0, 0, 0, 0, 1,
        2, 0, 0, 0,  // two multicast entries
        0x03, 0, 0, 0, 0, 2,
        0x01, 0, 0x5e, 0, 0, 3,
      ])
  }

  func testTableValidationEnforcesTheDriverRequirements() {
    let individual = [UInt8]([0x02, 0, 0, 0, 0, 1])
    let group = [UInt8]([0x03, 0, 0, 0, 0, 2])
    // Empty tables are explicit wire evidence, not a refusal.
    XCTAssertNotNil(NetRxFilterCommand.validatedMacTableSet(unicast: [], multicast: []))
    XCTAssertNotNil(NetRxFilterCommand.validatedMacTableSet(unicast: [individual], multicast: [group]))
    // The first table carries non-multicast addresses, the second multicast.
    XCTAssertNil(NetRxFilterCommand.validatedMacTableSet(unicast: [group], multicast: []))
    XCTAssertNil(NetRxFilterCommand.validatedMacTableSet(unicast: [], multicast: [individual]))
    // Broadcast has the group bit: it can only ever live in the second table.
    XCTAssertNil(NetRxFilterCommand.validatedMacTableSet(
      unicast: [[0xff, 0xff, 0xff, 0xff, 0xff, 0xff]], multicast: []))
    // Entries are exactly six octets.
    XCTAssertNil(NetRxFilterCommand.validatedMacTableSet(unicast: [[0x02, 0, 0, 0, 0]], multicast: []))
    XCTAssertNil(NetRxFilterCommand.validatedMacTableSet(unicast: [], multicast: [[0x03, 0, 0, 0, 0, 1, 0]]))
  }

  func testSubmissionRefusesOverlappingAreasWithoutWriting() {
    var q = controlQueue()
    var wrote = false
    let published = submitNetRxFilterCommand(
      &q, 1, command: .promiscuous(true), header: 0x1000, data: 0x1001, ack: 0x3000,
      { _, _ in wrote = true }, { _, _ in wrote = true },
      { _, _, _, _, _ in }, { _, _ in }, { _ in })
    XCTAssertFalse(published)
    XCTAssertFalse(wrote)
  }

  // MARK: target diffing

  func testProgramDiffsOnlyWhatChanges() {
    let reset = NetRxFilterState()
    // Already converged: no commands at all.
    XCTAssertEqual(reset.program(towards: reset), [])
    let target = NetRxFilterState(
      promiscuous: true, allMulticast: true,
      multicastTable: [[0x03, 0, 0, 0, 0, 2]])
    let program = reset.program(towards: target)
    XCTAssertEqual(
      program,
      [
        .macTableSet(unicast: [], multicast: [[0x03, 0, 0, 0, 0, 2]]),
        .promiscuous(true),
        .allMulticast(true),
      ])
  }

  func testProgramOrdersTablesBeforeModesSoAdmissionNeverNarrowsFirst() {
    let inForce = NetRxFilterState(
      promiscuous: false, allMulticast: true, multicastTable: [])
    let target = NetRxFilterState(
      promiscuous: false, allMulticast: false,
      multicastTable: [[0x03, 0, 0, 0, 0, 2]])
    // The table with the replacement evidence is written before the mode
    // that narrows admission turns off.
    XCTAssertEqual(
      inForce.program(towards: target),
      [
        .macTableSet(unicast: [], multicast: [[0x03, 0, 0, 0, 0, 2]]),
        .allMulticast(false),
      ])
  }

  func testProgramRefusesAWireInvalidTarget() {
    let target = NetRxFilterState(multicastTable: [[0x02, 0, 0, 0, 0, 1]])  // individual, not group
    XCTAssertNil(NetRxFilterState().program(towards: target))
  }

  // MARK: steering behavior

  func testSteeringAppliesEffectsOnlyOnAcknowledgement() {
    var steering = NetRxFilterSteering()
    let target = NetRxFilterState(promiscuous: true)
    XCTAssertTrue(steering.program(target: target))
    XCTAssertEqual(steering.nextCommand(), .promiscuous(true))
    XCTAssertFalse(steering.inForce.promiscuous)
    XCTAssertTrue(steering.placed())
    // One command at a time: nothing further is vended while it is out.
    XCTAssertNil(steering.nextCommand())
    XCTAssertFalse(steering.inForce.promiscuous)
    XCTAssertTrue(steering.complete(.ok))
    XCTAssertTrue(steering.inForce.promiscuous)
    XCTAssertTrue(steering.converged)
  }

  func testSteeringRefusalAbandonsTheProgramWithVisibleDivergence() {
    var steering = NetRxFilterSteering()
    let target = NetRxFilterState(
      allMulticast: true, multicastTable: [[0x03, 0, 0, 0, 0, 2]])
    XCTAssertTrue(steering.program(target: target))
    // The table goes first; a refusal of it abandons the mode command too.
    XCTAssertEqual(
      steering.nextCommand(), .macTableSet(unicast: [], multicast: [[0x03, 0, 0, 0, 0, 2]]))
    XCTAssertTrue(steering.placed())
    XCTAssertTrue(steering.complete(.refused))
    XCTAssertFalse(steering.inForce.allMulticast)
    XCTAssertTrue(steering.inForce.multicastTable.isEmpty)
    XCTAssertFalse(steering.converged)
    XCTAssertNil(steering.nextCommand())
    // Reprogramming diffs against the true in-force state, not the refused
    // target: the whole program is re-derived.
    XCTAssertTrue(steering.program(target: target))
    XCTAssertEqual(
      steering.nextCommand(), .macTableSet(unicast: [], multicast: [[0x03, 0, 0, 0, 0, 2]]))
  }

  func testSteeringReprogrammingKeepsTheOutstandingCommandsEffect() {
    var steering = NetRxFilterSteering()
    XCTAssertTrue(steering.program(target: NetRxFilterState(promiscuous: true)))
    XCTAssertTrue(steering.placed())
    // Retargeting while promiscuous-on is still unanswered diffs against
    // its effect: if the device acknowledges, nothing is sent twice.
    XCTAssertTrue(steering.program(target: NetRxFilterState(promiscuous: true, allMulticast: true)))
    XCTAssertTrue(steering.complete(.ok))
    XCTAssertEqual(steering.nextCommand(), .allMulticast(true))
    XCTAssertTrue(steering.placed())
    XCTAssertTrue(steering.complete(.ok))
    XCTAssertTrue(steering.converged)
    XCTAssertTrue(steering.inForce.promiscuous)
    XCTAssertTrue(steering.inForce.allMulticast)
  }

  func testSteeringMalformedCompletionBreaksTheLaneClosed() {
    var steering = NetRxFilterSteering()
    XCTAssertTrue(steering.program(target: NetRxFilterState(promiscuous: true)))
    XCTAssertTrue(steering.placed())
    XCTAssertFalse(steering.complete(.invalid))
    XCTAssertTrue(steering.broken)
    XCTAssertNil(steering.nextCommand())
    XCTAssertFalse(steering.program(target: NetRxFilterState()))
  }

  func testSteeringResetReturnsToTheDeviceResetState() {
    var steering = NetRxFilterSteering()
    XCTAssertTrue(steering.program(
      target: NetRxFilterState(promiscuous: true, multicastTable: [[0x03, 0, 0, 0, 0, 2]])))
    XCTAssertTrue(steering.placed())
    XCTAssertTrue(steering.complete(.ok))
    steering.reset()
    XCTAssertEqual(steering.inForce, NetRxFilterState())
    XCTAssertNil(steering.nextCommand())
    XCTAssertFalse(steering.broken)
  }

  func testModeCompletionEvidenceValidation() {
    XCTAssertEqual(netControlCompletion(written: 1, ack: 0), .ok)
    XCTAssertEqual(netControlCompletion(written: 1, ack: 1), .refused)
    XCTAssertEqual(netControlCompletion(written: 0, ack: 0), .invalid)
    XCTAssertEqual(netControlCompletion(written: 2, ack: 0), .invalid)
    XCTAssertEqual(netControlCompletion(written: 1, ack: 2), .invalid)
  }
}
