import TarwinNetWire
import VirtioNetService
@testable import VirtioGuest
import XCTest

final class NetRestartTests: XCTestCase {
  private func frame(
    id: UInt64, direction: NetDirection, epoch: UInt64 = 9, bytes: UInt32 = 60,
    maximum: UInt32 = 1_514,
    segmentation: NetReceiveSegmentationCapabilities = NetReceiveSegmentationCapabilities()
  ) -> PendingNetFrame? {
    let wireBytes = direction == .receive ? maximum : bytes
    let wire = NetFrame(
      direction: direction, queue: 0, id: id, epoch: epoch, iova: 0x20_000 + id * 0x1_000,
      bytes: wireBytes)!
    return prepareNetFrame(
      wire.record(), epoch: epoch, queue: 0, direction: direction, maximum: maximum,
      header: 0x10_000 + id * 0x100, receiveChecksum: direction == .receive,
      receiveSegmentation: segmentation,
      grant: { address, count, write in
        address == wire.iova && count == wireBytes && write == (direction == .receive)
      })
  }

  private func submit(
    _ frame: PendingNetFrame, _ owner: inout VirtioNetRestartQueue,
    published: inout [UInt64], maximumFrame: UInt32 = 1_514
  ) -> Bool {
    owner.submit(
      frame, maximumFrame: maximumFrame,
      writeHeader: { _, _ in }, descriptor: { _, _, _, _, _ in },
      putAvailable: { _, _ in }, releaseAvailable: { _ in published.append(frame.request.id) })
  }

  func testTransmitRestartInventoryDoesNotReplayAndReplacementRequiresNewEpoch() {
    var owner = VirtioNetRestartQueue(count: 16, direction: .transmit, epoch: 9)!
    var published: [UInt64] = []
    let first = frame(id: 1, direction: .transmit)!
    let second = frame(id: 2, direction: .transmit)!
    let third = frame(id: 3, direction: .transmit)!
    XCTAssertTrue(submit(first, &owner, published: &published))
    XCTAssertTrue(submit(second, &owner, published: &published))
    XCTAssertTrue(submit(third, &owner, published: &published))
    XCTAssertFalse(submit(first, &owner, published: &published))
    XCTAssertEqual(published, [1, 2, 3])

    // The second frame completed before the failure. Its two-descriptor chain
    // had head 2 after the first frame's chain used heads 0 and 1.
    XCTAssertEqual(
      owner.poll(
        acquire: { 1 }, head: { _ in 2 }, written: { _ in 0 }, readHeader: { _ in nil })?.id,
      2)

    owner.stopForRestart()
    XCTAssertTrue(owner.isStoppedForRestart)
    let fourthOldEpoch = frame(id: 4, direction: .transmit)!
    XCTAssertFalse(submit(fourthOldEpoch, &owner, published: &published))
    XCTAssertFalse(owner.completeRestart(newEpoch: 10))

    // Reconciliation sees exactly the surviving published frames in original
    // order. The snapshot is nondestructive and repeatable while the platform
    // drain is uncertain.
    XCTAssertEqual(owner.restartInventory()?.map { $0.request.id }, [1, 3])
    XCTAssertEqual(owner.restartInventory()?.map { $0.request.id }, [1, 3])
    XCTAssertTrue(owner.reconciledRestartInventory())
    XCTAssertFalse(owner.completeRestart(newEpoch: 9))
    XCTAssertFalse(owner.completeRestart(newEpoch: 8))

    // If another old-device completion is accepted after reconciliation, the
    // reconciled inventory is stale and cannot authorize replacement. The
    // caller reconciles the exact new inventory instead of guessing whether
    // its drain covered the late completion.
    XCTAssertEqual(
      owner.poll(
        acquire: { 2 }, head: { _ in 0 }, written: { _ in 0 }, readHeader: { _ in nil })?.id,
      1)
    XCTAssertFalse(owner.completeRestart(newEpoch: 10))
    XCTAssertEqual(owner.restartInventory()?.map { $0.request.id }, [3])
    XCTAssertTrue(owner.reconciledRestartInventory())
    XCTAssertTrue(owner.completeRestart(newEpoch: 10))
    XCTAssertEqual(owner.liveCount, 0)
    XCTAssertEqual(owner.queue.outstanding, 0)

    // Nothing old is republished. A stale epoch-9 record and its completion
    // remain outside the replacement; epoch-10 work enters normally.
    XCTAssertFalse(submit(fourthOldEpoch, &owner, published: &published))
    XCTAssertNil(owner.complete(cookie: 1, written: 0))
    let fourth = frame(id: 4, direction: .transmit, epoch: 10)!
    XCTAssertTrue(submit(fourth, &owner, published: &published))
    XCTAssertEqual(published, [1, 2, 3, 4])
    XCTAssertEqual(owner.epoch, 10)
  }

  func testReceiveCompletionUsesExactHeaderFlagsAndRetirements() {
    var owner = VirtioNetRestartQueue(count: 4, direction: .receive, epoch: 9)!
    var published: [UInt64] = []
    XCTAssertTrue(submit(frame(id: 11, direction: .receive)!, &owner, published: &published))
    XCTAssertEqual(published, [11])

    let completion = owner.poll(
      acquire: { 1 }, head: { _ in 0 }, written: { _ in 1_526 },
      readHeader: { address in
        XCTAssertEqual(address, 0x10_000 + 11 * 0x100)
        return NetReceiveHeader(flags: 2, gsoType: 0)
      })
    XCTAssertEqual(completion?.id, 11)
    XCTAssertEqual(completion?.bytes, 1_514)
    XCTAssertEqual(completion?.offloads, 1)
    XCTAssertEqual(owner.liveCount, 0)
  }


  func testReceiveGuestTsoCompletionReadsTheWholeVirtioHeader() {
    var owner = VirtioNetRestartQueue(count: 4, direction: .receive, epoch: 9)!
    var published: [UInt64] = []
    let capabilities = NetReceiveSegmentationCapabilities(tcp4: true, tcp6: true, ecn: true)
    XCTAssertTrue(
      submit(
        frame(
          id: 12, direction: .receive, maximum: 65_550, segmentation: capabilities)!,
        &owner, published: &published, maximumFrame: 65_550))

    let completion = owner.poll(
      acquire: { 1 }, head: { _ in 0 }, written: { _ in 3_012 },
      readHeader: { address in
        XCTAssertEqual(address, 0x10_000 + 12 * 0x100)
        return NetReceiveHeader(
          flags: 1, gsoType: 1, headerBytes: 54, segmentBytes: 1_400, bufferCount: 1)
      })
    XCTAssertEqual(completion?.id, 12)
    XCTAssertEqual(completion?.bytes, 3_000)
    XCTAssertEqual(completion?.offloads, 1 | 2 | 8)
    XCTAssertEqual(completion?.segmentSize, 1_400)
    XCTAssertEqual(owner.liveCount, 0)
  }

  func testReceiveGuestUsoCompletionProvesFamilyFromFrameBytes() {
    var owner = VirtioNetRestartQueue(count: 4, direction: .receive, epoch: 9)!
    var published: [UInt64] = []
    let capabilities = NetReceiveSegmentationCapabilities(udp4: true)
    let posted = frame(
      id: 13, direction: .receive, maximum: 65_550, segmentation: capabilities)!
    XCTAssertTrue(submit(posted, &owner, published: &published, maximumFrame: 65_550))

    var frameBytes = [UInt8](repeating: 0, count: 1_200)
    frameBytes[12] = 8
    frameBytes[14] = 0x45
    frameBytes[23] = 17
    let base = posted.packet.frame
    let completion = owner.poll(
      acquire: { 1 }, head: { _ in 0 }, written: { _ in 1_212 },
      readHeader: { _ in
        NetReceiveHeader(flags: 1, gsoType: 5, segmentBytes: 1_000, bufferCount: 1)
      },
      readFrameByte: { address in
        guard address >= base, address < base + UInt64(frameBytes.count) else { return nil }
        return frameBytes[Int(address - base)]
      })
    XCTAssertEqual(completion?.id, 13)
    XCTAssertEqual(completion?.bytes, 1_200)
    XCTAssertEqual(completion?.offloads, 1 | 4)
    XCTAssertEqual(completion?.segmentSize, 1_000)
    XCTAssertEqual(owner.liveCount, 0)
  }

  func testDirectionEpochAndMalformedCompletionFailClosed() {
    var owner = VirtioNetRestartQueue(count: 4, direction: .transmit, epoch: 9)!
    var published: [UInt64] = []
    XCTAssertFalse(submit(frame(id: 20, direction: .receive)!, &owner, published: &published))
    XCTAssertFalse(
      submit(frame(id: 20, direction: .transmit, epoch: 10)!, &owner, published: &published))
    XCTAssertTrue(submit(frame(id: 21, direction: .transmit)!, &owner, published: &published))

    // A transmit used length other than zero violates virtio-net. The queue
    // breaks closed and the request remains owned rather than being retired
    // or forgotten as a successful transmission.
    XCTAssertNil(owner.poll(
      acquire: { 1 }, head: { _ in 0 }, written: { _ in 1 }, readHeader: { _ in nil }))
    XCTAssertTrue(owner.broken)
    XCTAssertEqual(owner.liveCount, 1)
    owner.stopForRestart()
    XCTAssertNil(owner.restartInventory())
    XCTAssertFalse(owner.completeRestart(newEpoch: 10))
  }

  func testReceiveRestartInventoryReconcilesPostingsWithoutReplaying() {
    var owner = VirtioNetRestartQueue(count: 8, direction: .receive, epoch: 9)!
    var published: [UInt64] = []
    XCTAssertTrue(submit(frame(id: 31, direction: .receive)!, &owner, published: &published))
    XCTAssertTrue(submit(frame(id: 32, direction: .receive)!, &owner, published: &published))
    XCTAssertEqual(
      owner.poll(
        acquire: { 1 }, head: { _ in 0 }, written: { _ in 1_526 },
        readHeader: { _ in NetReceiveHeader(flags: 0, gsoType: 0) })?.id,
      31)

    owner.stopForRestart()
    XCTAssertEqual(owner.restartInventory()?.map { $0.request.id }, [32])
    XCTAssertTrue(owner.reconciledRestartInventory())
    XCTAssertTrue(owner.completeRestart(newEpoch: 10))
    XCTAssertEqual(owner.liveCount, 0)
    XCTAssertEqual(owner.queue.outstanding, 0)

    // The old receive posting is not republished: the network interface has
    // reclaimed that pin and will post a new-epoch buffer instead.
    XCTAssertFalse(submit(frame(id: 32, direction: .receive)!, &owner, published: &published))
    XCTAssertTrue(
      submit(frame(id: 33, direction: .receive, epoch: 10)!, &owner, published: &published))
    XCTAssertEqual(owner.liveCount, 1)
  }

  func testCorruptOrderEvidenceFailsClosedWithoutGuessing() {
    var owner = VirtioNetRestartQueue(count: 4, direction: .transmit, epoch: 9)!
    var published: [UInt64] = []
    XCTAssertTrue(submit(frame(id: 41, direction: .transmit)!, &owner, published: &published))
    owner.stopForRestart()
    var queue = owner.queue
    queue.outstanding = 0
    XCTAssertNil(queue.liveCookiesInPublicationOrder())
  }
}
