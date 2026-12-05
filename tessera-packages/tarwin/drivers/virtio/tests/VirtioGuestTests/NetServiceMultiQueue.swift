import TarwinNetWire
import VirtioNetService
@testable import VirtioGuest
import XCTest

final class NetServiceMultiQueueTests: XCTestCase {
  private func frame(
    id: UInt64, pair: UInt32, direction: NetDirection, epoch: UInt64 = 9, bytes: UInt32 = 60,
    maximum: UInt32 = 1_514
  ) -> PendingNetFrame? {
    let wireBytes = direction == .receive ? maximum : bytes
    let wire = NetFrame(
      direction: direction, queue: pair, id: id, epoch: epoch, iova: 0x20_000 + id * 0x1_000,
      bytes: wireBytes)!
    return prepareNetFrame(
      wire.record(), epoch: epoch, queue: pair, direction: direction, maximum: maximum,
      header: 0x10_000 + id * 0x100,
      grant: { address, count, write in
        address == wire.iova && count == wireBytes && write == (direction == .receive)
      })
  }

  private func submit(
    _ frame: PendingNetFrame, _ service: inout VirtioNetMultiQueue,
    published: inout [UInt64]
  ) -> Bool {
    service.submit(
      frame, maximumFrame: 1_514,
      writeHeader: { _, _ in }, descriptor: { _, _, _, _, _ in },
      putAvailable: { _, _ in }, releaseAvailable: { _ in published.append(frame.request.id) })
  }

  private func established(
    _ service: inout VirtioNetMultiQueue, pairs: UInt32 = 2, control: Bool = true
  ) {
    for pair: UInt32 in 0..<pairs {
      XCTAssertTrue(service.establishedReceive(pair: pair))
      XCTAssertTrue(service.establishedTransmit(pair: pair))
    }
    if control { XCTAssertTrue(service.establishedControl()) }
  }

  private func rssConfiguration(
    table: [UInt16] = [0, 1, 0, 1], transmit: UInt32 = 1, unclassified: UInt16 = 0
  ) -> NetRssConfiguration {
    NetRssConfiguration(
      hashTypes: 1, unclassifiedQueue: unclassified, indirectionTable: table,
      maxTransmitQueues: transmit, hashKey: [UInt8](repeating: 0x5A, count: 40))
  }

  private let rssCapabilities = NetRssCapabilities(keyBytes: 40, indirectionEntries: 128, hashTypes: 1)

  private func constructs(
    maximum: UInt32 = 4, chosen: UInt32 = 2, controlQueue: Bool = true,
    queueSize: Int = 16, epoch: UInt64 = 9, queueSizes: [(receive: Int, transmit: Int)]? = nil
  ) -> Bool {
    if let queueSizes {
      guard let service = VirtioNetMultiQueue(
        maximum: maximum, chosen: chosen, controlQueue: controlQueue,
        queueSizes: queueSizes, epoch: epoch)
      else { return false }
      _ = service
      return true
    }
    guard let service = VirtioNetMultiQueue(
      maximum: maximum, chosen: chosen, controlQueue: controlQueue,
      queueSize: queueSize, epoch: epoch)
    else { return false }
    _ = service
    return true
  }

  func testCompositionValidationRefusesMalformedEvidence() {
    XCTAssertFalse(constructs(epoch: 0))
    XCTAssertFalse(constructs(chosen: 0))
    XCTAssertFalse(constructs(controlQueue: false))
    XCTAssertFalse(constructs(queueSizes: [(receive: 16, transmit: 16)]))
    XCTAssertTrue(constructs(chosen: 1, controlQueue: false))
  }

  func testSubmissionRoutesToThePairAndDirectionTheRecordNames() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    var published: [UInt64] = []
    XCTAssertTrue(submit(frame(id: 1, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertTrue(submit(frame(id: 2, pair: 0, direction: .receive)!, &service, published: &published))
    XCTAssertTrue(submit(frame(id: 3, pair: 1, direction: .receive)!, &service, published: &published))
    // A pair outside the chosen set never carries work.
    XCTAssertFalse(submit(frame(id: 4, pair: 2, direction: .receive)!, &service, published: &published))
    XCTAssertFalse(submit(frame(id: 5, pair: 2, direction: .transmit)!, &service, published: &published))
    XCTAssertEqual(service.liveCount(pair: 0, direction: .transmit), 1)
    XCTAssertEqual(service.liveCount(pair: 0, direction: .receive), 1)
    XCTAssertEqual(service.liveCount(pair: 1, direction: .receive), 1)
    XCTAssertEqual(service.liveCount(pair: 1, direction: .transmit), 0)
    XCTAssertNil(service.liveCount(pair: 2, direction: .receive))
    XCTAssertEqual(published, [1, 2, 3])
  }

  func testTransmitFollowsSteeringAcrossPlacementAndAcknowledgement() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    var published: [UInt64] = []
    // One pair in force at negotiation: pair 1's transmit queue is closed
    // even though it is established.
    XCTAssertTrue(service.transmitOpen(0))
    XCTAssertFalse(service.transmitOpen(1))
    XCTAssertFalse(submit(frame(id: 1, pair: 1, direction: .transmit)!, &service, published: &published))
    // Activation opens the commanded count from placement, not from the
    // acknowledgement.
    XCTAssertEqual(service.activation(), 2)
    XCTAssertTrue(service.placedActivation())
    XCTAssertTrue(service.transmitOpen(1))
    XCTAssertTrue(submit(frame(id: 2, pair: 1, direction: .transmit)!, &service, published: &published))
    XCTAssertTrue(service.completeActivation(.ok))
    XCTAssertTrue(service.transmitOpen(1))
    XCTAssertEqual(published, [2])
  }

  func testRefusedActivationClosesTheExpansionAgain() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    XCTAssertEqual(service.activation(), 2)
    XCTAssertTrue(service.placedActivation())
    XCTAssertTrue(service.transmitOpen(1))
    XCTAssertTrue(service.completeActivation(.refused))
    XCTAssertFalse(service.transmitOpen(1))
    XCTAssertTrue(service.transmitOpen(0))
  }

  func testSinglePairCompositionNeverActivates() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 1, controlQueue: false, queueSize: 16, epoch: 9)!
    established(&service, pairs: 1, control: false)
    var published: [UInt64] = []
    XCTAssertNil(service.activation())
    XCTAssertTrue(service.transmitOpen(0))
    XCTAssertFalse(service.transmitOpen(1))
    XCTAssertTrue(submit(frame(id: 1, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertEqual(published, [1])
  }

  func testAdmissionRequiresLaneEstablishment() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    var published: [UInt64] = []
    XCTAssertFalse(submit(frame(id: 1, pair: 0, direction: .receive)!, &service, published: &published))
    XCTAssertFalse(submit(frame(id: 2, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertTrue(service.establishedReceive(pair: 0))
    // Receive postings need no steering: before activation the device steers
    // every flow to pair zero, and buffers posted on later pairs wait there.
    XCTAssertTrue(submit(frame(id: 3, pair: 0, direction: .receive)!, &service, published: &published))
    XCTAssertFalse(submit(frame(id: 4, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertTrue(service.establishedTransmit(pair: 0))
    XCTAssertTrue(submit(frame(id: 5, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertEqual(published, [3, 5])
  }

  func testMalformedLaneEvidenceBreaksTheWholeDevice() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    var published: [UInt64] = []
    XCTAssertTrue(submit(frame(id: 1, pair: 0, direction: .transmit)!, &service, published: &published))
    // A transmit completion reporting written bytes is invalid virtio
    // evidence: the lane breaks, and with it the whole device composition.
    XCTAssertNil(
      service.poll(
        pair: 0, direction: .transmit,
        acquire: { 1 }, head: { _ in 0 }, written: { _ in 5 }, readHeader: { _ in nil }))
    XCTAssertTrue(service.broken)
    XCTAssertFalse(service.transmitOpen(0))
    XCTAssertFalse(submit(frame(id: 2, pair: 1, direction: .receive)!, &service, published: &published))
    XCTAssertNil(
      service.poll(
        pair: 1, direction: .receive,
        acquire: { 0 }, head: { _ in 0 }, written: { _ in 0 }, readHeader: { _ in nil }))
  }

  func testRssCommandRequiresEstablishedReceiveLanes() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    XCTAssertNil(service.rssCommandBytes(rssConfiguration(), capabilities: rssCapabilities))
    XCTAssertTrue(service.establishedReceive(pair: 0))
    XCTAssertNil(service.rssCommandBytes(rssConfiguration(), capabilities: rssCapabilities))
    XCTAssertTrue(service.establishedReceive(pair: 1))
    XCTAssertNotNil(service.rssCommandBytes(rssConfiguration(), capabilities: rssCapabilities))
  }

  func testRssSteeringAppliesOnlyAfterAcknowledgement() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    XCTAssertEqual(service.activation(), 2)
    XCTAssertTrue(service.placedActivation())
    XCTAssertTrue(service.completeActivation(.ok))
    XCTAssertTrue(service.transmitOpen(1))
    var published: [UInt64] = []
    XCTAssertTrue(submit(frame(id: 1, pair: 1, direction: .transmit)!, &service, published: &published))

    // Placement alone changes nothing; the ceiling is keyed on the
    // acknowledgement.
    let configuration = rssConfiguration(transmit: 1)
    XCTAssertNotNil(service.rssCommandBytes(configuration, capabilities: rssCapabilities))
    XCTAssertTrue(service.placedRss(configuration, capabilities: rssCapabilities))
    XCTAssertTrue(service.transmitOpen(1))
    // One control command at a time across both kinds.
    XCTAssertNil(service.activation())
    XCTAssertFalse(service.placedRss(configuration, capabilities: rssCapabilities))
    XCTAssertTrue(service.completeRss(configuration, .ok))
    XCTAssertFalse(service.transmitOpen(1))
    XCTAssertTrue(service.transmitOpen(0))
    XCTAssertFalse(submit(frame(id: 2, pair: 1, direction: .transmit)!, &service, published: &published))
    XCTAssertTrue(submit(frame(id: 3, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertEqual(published, [1, 3])
  }

  func testRefusedRssChangesNothingAndInvalidCompletionBreaksTheDevice() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    let configuration = rssConfiguration(transmit: 1)
    XCTAssertTrue(service.placedRss(configuration, capabilities: rssCapabilities))
    XCTAssertTrue(service.completeRss(configuration, .refused))
    XCTAssertTrue(service.transmitOpen(0))
    // No ceiling was applied: after an expansion the pairs open fully.
    XCTAssertEqual(service.activation(), 2)
    XCTAssertTrue(service.placedActivation())
    XCTAssertTrue(service.completeActivation(.ok))
    XCTAssertTrue(service.transmitOpen(1))

    XCTAssertTrue(service.placedRss(configuration, capabilities: rssCapabilities))
    XCTAssertFalse(service.completeRss(configuration, .invalid))
    XCTAssertTrue(service.broken)
    XCTAssertNil(service.rssCommandBytes(configuration, capabilities: rssCapabilities))
  }

  func testRssEntriesMustBeEstablishedCompositionQueues() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    // Queue 2 is a real device queue the composition never chose: steering
    // flows there would drop them onto a queue with no ring pair behind it.
    XCTAssertNil(
      service.rssCommandBytes(
        rssConfiguration(table: [0, 1, 2, 1]), capabilities: rssCapabilities))
    XCTAssertNil(
      service.rssCommandBytes(
        rssConfiguration(unclassified: 2), capabilities: rssCapabilities))
    XCTAssertNotNil(
      service.rssCommandBytes(
        rssConfiguration(table: [1, 1, 1, 1], unclassified: 1), capabilities: rssCapabilities))
  }

  func testRestartReplacesEveryLaneAndResetsEstablishmentAndSteering() {
    var service = VirtioNetMultiQueue(
      maximum: 4, chosen: 2, controlQueue: true, queueSize: 16, epoch: 9)!
    established(&service)
    XCTAssertEqual(service.activation(), 2)
    XCTAssertTrue(service.placedActivation())
    XCTAssertTrue(service.completeActivation(.ok))
    var published: [UInt64] = []
    XCTAssertTrue(submit(frame(id: 1, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertTrue(submit(frame(id: 2, pair: 1, direction: .receive)!, &service, published: &published))

    service.stopForRestart()
    XCTAssertFalse(submit(frame(id: 3, pair: 0, direction: .transmit)!, &service, published: &published))
    XCTAssertEqual(service.restartInventory(pair: 0, direction: .transmit)?.map { $0.request.id }, [1])
    XCTAssertEqual(service.restartInventory(pair: 1, direction: .receive)?.map { $0.request.id }, [2])
    XCTAssertEqual(service.restartInventory(pair: 0, direction: .receive)?.map { $0.request.id }, [])
    XCTAssertNil(service.restartInventory(pair: 7, direction: .receive))
    // Every lane of every pair must reconcile before replacement.
    XCTAssertTrue(service.reconciledRestartInventory(pair: 0, direction: .transmit))
    XCTAssertTrue(service.reconciledRestartInventory(pair: 1, direction: .receive))
    XCTAssertTrue(service.reconciledRestartInventory(pair: 0, direction: .receive))
    XCTAssertTrue(service.reconciledRestartInventory(pair: 1, direction: .transmit))
    XCTAssertFalse(service.completeRestart(newEpoch: 9))
    XCTAssertTrue(service.completeRestart(newEpoch: 10))

    // The device was reset: nothing is established, the steering is back to
    // the negotiated single pair and old-epoch work stays outside.
    XCTAssertFalse(service.transmitOpen(1))
    XCTAssertFalse(
      submit(frame(id: 4, pair: 0, direction: .transmit, epoch: 10)!, &service, published: &published))
    established(&service)
    XCTAssertTrue(service.transmitOpen(0))
    XCTAssertFalse(service.transmitOpen(1))
    XCTAssertFalse(
      submit(frame(id: 1, pair: 0, direction: .transmit, epoch: 9)!, &service, published: &published))
    XCTAssertTrue(
      submit(frame(id: 4, pair: 0, direction: .transmit, epoch: 10)!, &service, published: &published))
    XCTAssertEqual(service.liveCount(pair: 0, direction: .transmit), 1)
  }
}
