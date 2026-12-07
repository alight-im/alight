import NetworkInterface
import VirtioNetService
import XCTest

@testable import VirtioGuest

final class NetServiceRxFilterTests: XCTestCase {
  private func service(
    receiveFiltering: Bool = true, controlQueue: Bool = true
  ) -> VirtioNetMultiQueue? {
    VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: controlQueue, queueSize: 16, epoch: 9,
      receiveFiltering: receiveFiltering)
  }

  private func group(_ last: UInt8) -> NetworkHardwareAddress {
    NetworkHardwareAddress(0x03, 0, 0, 0, 0, last)
  }

  // MARK: family translation

  func testPromiscuousFilterTargetsPromiscuousModeOnly() {
    // Nil multicast evidence is every group address whatever the
    // promiscuous bit: the translation is total, not optimized away behind
    // the mode that already passes everything.
    let target = virtioNetRxFilterTarget(NetworkReceiveFilter(promiscuous: true))
    XCTAssertEqual(
      target,
      NetRxFilterState(promiscuous: true, allMulticast: true, multicastTable: []))
  }

  func testNilMulticastEvidenceTargetsAllMulticastReceive() {
    let target = virtioNetRxFilterTarget(NetworkReceiveFilter(promiscuous: false, multicast: nil))
    XCTAssertEqual(target, NetRxFilterState(promiscuous: false, allMulticast: true))
  }

  func testEmptyMulticastListSuppressesAllGroupReception() {
    let target = virtioNetRxFilterTarget(NetworkReceiveFilter(promiscuous: false, multicast: []))
    XCTAssertEqual(
      target,
      NetRxFilterState(promiscuous: false, allMulticast: false, multicastTable: []))
  }

  func testGroupListTargetsTheExactTableInProgramOrder() {
    let filter = NetworkReceiveFilter(promiscuous: false, multicast: [group(1), group(2)])
    let target = virtioNetRxFilterTarget(filter)
    XCTAssertEqual(target.allMulticast, false)
    XCTAssertEqual(
      target.multicastTable,
      [[0x03, 0, 0, 0, 0, 1], [0x03, 0, 0, 0, 0, 2]])
    XCTAssertTrue(virtioNetRxFilterTargetValid(target))
  }

  func testIndividualGroupEntriesAreNotWireValidTargets() {
    // Family validation refuses individual addresses upstream; the target
    // validity check is the wire-shape backstop at the driver boundary.
    let invalid = NetRxFilterState(multicastTable: [[0x02, 0, 0, 0, 0, 1]])
    XCTAssertFalse(virtioNetRxFilterTargetValid(invalid))
  }

  // MARK: composition control-plane serialization

  func testFilteringRequiresTheControlQueueInComposition() {
    func constructs(receiveFiltering: Bool, controlQueue: Bool) -> Bool {
      guard let composition = VirtioNetMultiQueue(
        maximum: 4, chosen: 1, controlQueue: controlQueue, queueSize: 16, epoch: 9,
        receiveFiltering: receiveFiltering)
      else { return false }
      _ = composition
      return true
    }
    // Filtering commands travel the control queue: without one the
    // negotiation evidence cannot be honored. A single queue pair is the
    // only composition legal without a control queue at all.
    XCTAssertFalse(constructs(receiveFiltering: true, controlQueue: false))
    XCTAssertTrue(constructs(receiveFiltering: false, controlQueue: false))
  }

  func testCompositionPublishesOneFilterProgramInOrder() {
    var composition = service()!
    XCTAssertTrue(composition.establishedControl())
    let filter = NetworkReceiveFilter(
      promiscuous: true, multicast: [group(7)])
    XCTAssertTrue(composition.programReceiveFilter(virtioNetRxFilterTarget(filter)))
    // Table first, then the mode: exact ordering of the target program.
    XCTAssertEqual(
      composition.pendingRxFilterCommand(),
      .macTableSet(unicast: [], multicast: [[0x03, 0, 0, 0, 0, 7]]))
    XCTAssertTrue(composition.placedRxFilter())
    XCTAssertNil(composition.pendingRxFilterCommand())
    XCTAssertTrue(composition.completeRxFilter(.ok))
    XCTAssertEqual(composition.pendingRxFilterCommand(), .promiscuous(true))
    XCTAssertTrue(composition.placedRxFilter())
    XCTAssertTrue(composition.completeRxFilter(.ok))
    XCTAssertNil(composition.pendingRxFilterCommand())
    XCTAssertTrue(composition.rxFilter.converged)
    XCTAssertTrue(composition.rxFilter.inForce.promiscuous)
    XCTAssertEqual(composition.rxFilter.inForce.multicastTable, [[0x03, 0, 0, 0, 0, 7]])
  }

  func testOneControlCommandAtATimeAcrossEveryKind() {
    var composition = service()!
    for pair: UInt32 in 0..<2 {
      XCTAssertTrue(composition.establishedReceive(pair: pair))
      XCTAssertTrue(composition.establishedTransmit(pair: pair))
    }
    XCTAssertTrue(composition.establishedControl())
    // A promiscuous target with nil multicast evidence is a two-command
    // program: PROMISC on and ALLMULTI on.
    XCTAssertTrue(composition.programReceiveFilter(
      virtioNetRxFilterTarget(NetworkReceiveFilter(promiscuous: true))))
    XCTAssertEqual(composition.pendingRxFilterCommand(), .promiscuous(true))
    XCTAssertTrue(composition.placedRxFilter())
    // While the filtering command is outstanding neither activation nor RSS
    // may be vended.
    XCTAssertNil(composition.activation())
    XCTAssertFalse(composition.placedActivation())
    XCTAssertNil(composition.rssCommandBytes(
      NetRssConfiguration(
        hashTypes: 1, unclassifiedQueue: 0, indirectionTable: [0, 1],
        maxTransmitQueues: 1, hashKey: [UInt8](repeating: 0, count: 40)),
      capabilities: NetRssCapabilities(keyBytes: 40, indirectionEntries: 128, hashTypes: 1)))
    // And once an activation is outstanding the filtering lane is closed.
    XCTAssertTrue(composition.completeRxFilter(.ok))
    XCTAssertTrue(composition.placedRxFilter())
    XCTAssertTrue(composition.completeRxFilter(.ok))
    XCTAssertNil(composition.pendingRxFilterCommand())
    XCTAssertEqual(composition.activation(), 2)
    XCTAssertTrue(composition.placedActivation())
    XCTAssertNil(composition.pendingRxFilterCommand())
    XCTAssertFalse(composition.placedRxFilter())
    XCTAssertTrue(composition.completeActivation(.ok))
  }

  func testMalformedFilterCompletionBreaksTheWholeComposition() {
    var composition = service()!
    XCTAssertTrue(composition.establishedControl())
    XCTAssertTrue(composition.programReceiveFilter(
      virtioNetRxFilterTarget(NetworkReceiveFilter(promiscuous: true))))
    XCTAssertTrue(composition.placedRxFilter())
    XCTAssertFalse(composition.completeRxFilter(.invalid))
    XCTAssertTrue(composition.broken)
    XCTAssertFalse(composition.programReceiveFilter(NetRxFilterState()))
    XCTAssertNil(composition.pendingRxFilterCommand())
  }

  func testUnnegotiatedFilteringAcceptsTargetsAsANoOp() {
    var composition = service(receiveFiltering: false)!
    XCTAssertTrue(composition.establishedControl())
    // Exact family filtering is software-only on this device: programming
    // is a no-op success and no command is ever vended.
    XCTAssertTrue(composition.programReceiveFilter(
      virtioNetRxFilterTarget(NetworkReceiveFilter(promiscuous: true))))
    XCTAssertNil(composition.pendingRxFilterCommand())
    XCTAssertFalse(composition.broken)
  }

  func testRestartReturnsTheFilteringLaneToTheResetState() {
    var composition = service()!
    XCTAssertTrue(composition.establishedControl())
    XCTAssertTrue(composition.programReceiveFilter(
      virtioNetRxFilterTarget(NetworkReceiveFilter(promiscuous: true))))
    XCTAssertTrue(composition.placedRxFilter())
    XCTAssertTrue(composition.completeRxFilter(.ok))
    XCTAssertTrue(composition.rxFilter.inForce.promiscuous)
    composition.stopForRestart()
    for pair: UInt32 in 0..<2 {
      XCTAssertTrue(composition.reconciledRestartInventory(pair: pair, direction: .receive))
      XCTAssertTrue(composition.reconciledRestartInventory(pair: pair, direction: .transmit))
    }
    XCTAssertTrue(composition.completeRestart(newEpoch: 10))
    // The device was reset: every mode off, both tables empty, nothing in
    // flight — renegotiation evidence must be programmed again.
    XCTAssertEqual(composition.rxFilter.inForce, NetRxFilterState())
    XCTAssertNil(composition.rxFilter.outstanding)
  }
}
