import TarwinBlockWire
import VirtioBlockService
@testable import VirtioGuest
import XCTest

final class BlockMultiQueueTests: XCTestCase {
  private func request(id: UInt64, lba: UInt64, queue: UInt32) -> PendingBlockIo? {
    let wire = BlockRequest(
      id: id, epoch: 7, lba: lba, blocks: 1, queue: queue, op: .write, qos: .interactive,
      payload: BlockPayload(list: 4096, vectors: 1))!
    guard
      case .ready(let pending) = prepareBlockIo(
        wire.record(), epoch: 7, queue: queue, capacitySectors: 128, features: 512,
        header: 8192 + id * 16, status: 12288 + id * 16,
        allows: { _, _, _ in true },
        readVector: { _ in BlockDmaVector(address: 16384 + id * 512, bytes: 512) })
    else { return nil }
    return pending
  }

  private func submit(
    _ owner: inout VirtioBlockMultiQueue, queue: UInt32, _ pending: PendingBlockIo,
    published: inout [UInt64]
  ) -> Bool {
    owner.submit(
      queue: queue, pending,
      storeHeader: { _, _, _ in }, storeRange: { _, _, _, _ in }, setStatus: { _, _ in },
      descriptor: { _, _, _, _, _ in }, putAvailable: { _, _ in },
      releaseAvailable: { _ in published.append(pending.id) })
  }

  func testPlanValidationRefusesMalformedEvidence() {
    XCTAssertNil(BlockMultiQueue(exposed: 0, chosen: 1))
    XCTAssertNil(BlockMultiQueue(exposed: 0x1_0000, chosen: 1))
    XCTAssertNil(BlockMultiQueue(exposed: 4, chosen: 0))
    XCTAssertNil(BlockMultiQueue(exposed: 4, chosen: 5))
    XCTAssertNil(BlockMultiQueue(exposed: 0xffff, chosen: 33))
    XCTAssertNotNil(BlockMultiQueue(exposed: 1, chosen: 1))
    // A device may expose more than the composition ceiling; the composition
    // simply never chooses above it.
    XCTAssertNotNil(BlockMultiQueue(exposed: 0xffff, chosen: 32))
  }

  func testEstablishmentGatesDriverLiveAndOpenQueuesExactly() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 2)!
    XCTAssertFalse(plan.readyToEnable)
    XCTAssertFalse(plan.enable())
    XCTAssertFalse(plan.queueOpen(0))
    XCTAssertFalse(plan.established(queue: 2))
    XCTAssertTrue(plan.established(queue: 0))
    XCTAssertFalse(plan.readyToEnable)
    XCTAssertTrue(plan.established(queue: 1))
    XCTAssertTrue(plan.readyToEnable)
    XCTAssertTrue(plan.enable())
    XCTAssertFalse(plan.enable())
    XCTAssertFalse(plan.established(queue: 0))
    XCTAssertTrue(plan.queueOpen(0))
    XCTAssertTrue(plan.queueOpen(1))
    XCTAssertFalse(plan.queueOpen(2))
  }

  func testRestartRequiresEstablishmentAgainAndAdvancesTheGeneration() {
    var plan = BlockMultiQueue(exposed: 2, chosen: 2)!
    XCTAssertTrue(plan.established(queue: 0))
    XCTAssertTrue(plan.established(queue: 1))
    XCTAssertTrue(plan.enable())
    let generation = plan.generation
    plan.retireForRestart()
    XCTAssertFalse(plan.enabled)
    XCTAssertFalse(plan.readyToEnable)
    XCTAssertFalse(plan.queueOpen(0))
    XCTAssertNotEqual(plan.generation, generation)
    XCTAssertFalse(plan.enable())
    XCTAssertTrue(plan.established(queue: 0))
    XCTAssertTrue(plan.established(queue: 1))
    XCTAssertTrue(plan.enable())
    XCTAssertTrue(plan.queueOpen(1))
  }

  func testServiceKeepsRequestsOnTheirOwnHardwareQueues() {
    var owner = VirtioBlockMultiQueue(exposed: 4, chosen: 2, queueSize: 8)!
    var published: [UInt64] = []
    let first = request(id: 1, lba: 1, queue: 0)!
    let second = request(id: 2, lba: 2, queue: 1)!
    XCTAssertFalse(submit(&owner, queue: 0, first, published: &published))
    XCTAssertFalse(owner.established(queue: 2))
    XCTAssertTrue(owner.established(queue: 0))
    XCTAssertFalse(owner.enable())
    XCTAssertTrue(owner.established(queue: 1))
    XCTAssertTrue(owner.enable())
    XCTAssertTrue(owner.queueOpen(0))
    XCTAssertTrue(owner.queueOpen(1))
    XCTAssertFalse(owner.queueOpen(2))

    // A record's kernel queue is exact identity: it cannot be published into
    // another virtqueue even when that queue is open.
    XCTAssertFalse(submit(&owner, queue: 0, second, published: &published))
    XCTAssertTrue(submit(&owner, queue: 0, first, published: &published))
    XCTAssertTrue(submit(&owner, queue: 1, second, published: &published))
    XCTAssertEqual(published, [1, 2])
    XCTAssertEqual(owner.liveCount(queue: 0), 1)
    XCTAssertEqual(owner.liveCount(queue: 1), 1)
    XCTAssertNil(owner.liveCount(queue: 2))
  }

  func testRestartReplaysQueuesInOrderAndBlocksNewWorkBehindReplay() {
    var owner = VirtioBlockMultiQueue(exposed: 2, chosen: 2, queueSize: 8)!
    var published: [UInt64] = []
    XCTAssertTrue(owner.established(queue: 0))
    XCTAssertTrue(owner.established(queue: 1))
    XCTAssertTrue(owner.enable())
    let requests = [
      request(id: 1, lba: 1, queue: 0)!,
      request(id: 2, lba: 2, queue: 0)!,
      request(id: 3, lba: 3, queue: 1)!,
    ]
    XCTAssertTrue(submit(&owner, queue: 0, requests[0], published: &published))
    XCTAssertTrue(submit(&owner, queue: 0, requests[1], published: &published))
    XCTAssertTrue(submit(&owner, queue: 1, requests[2], published: &published))

    XCTAssertTrue(owner.retireForRestart())
    XCTAssertEqual(owner.pendingReplayCount(queue: 0), 2)
    XCTAssertEqual(owner.pendingReplayCount(queue: 1), 1)
    XCTAssertFalse(owner.queueOpen(0))
    XCTAssertFalse(submit(&owner, queue: 0, request(id: 4, lba: 4, queue: 0)!, published: &published))

    // The replacement driver must establish the queues again before replay.
    XCTAssertTrue(owner.established(queue: 0))
    XCTAssertTrue(owner.established(queue: 1))
    XCTAssertTrue(owner.enable())
    XCTAssertFalse(owner.replay(
      queue: 1,
      storeHeader: { _, _, _ in }, storeRange: { _, _, _, _ in }, setStatus: { _, _ in },
      descriptor: { _, _, _, _, _ in }, putAvailable: { _, _ in }, releaseAvailable: { _ in }))
    XCTAssertFalse(submit(&owner, queue: 1, request(id: 4, lba: 4, queue: 1)!, published: &published))

    var replayed: [(UInt32, UInt64)] = []
    XCTAssertTrue(owner.replayAll(
      storeHeader: { queue, address, _, _ in replayed.append((queue, (address - 8192) / 16)) },
      storeRange: { _, _, _, _, _ in },
      setStatus: { _, _, _ in },
      descriptor: { _, _, _, _, _, _ in },
      putAvailable: { _, _, _ in },
      releaseAvailable: { _, _ in }))
    XCTAssertEqual(replayed.map { $0.0 }, [0, 0, 1])
    XCTAssertEqual(replayed.map { $0.1 }, [1, 2, 3])
    XCTAssertEqual(owner.pendingReplayCount(queue: 0), 0)
    XCTAssertEqual(owner.pendingReplayCount(queue: 1), 0)
    XCTAssertEqual(owner.liveCount(queue: 0), 2)
    XCTAssertEqual(owner.liveCount(queue: 1), 1)
    XCTAssertTrue(submit(&owner, queue: 1, request(id: 4, lba: 4, queue: 1)!, published: &published))
  }

  func testMalformedCompletionEvidenceBreaksTheWholeDeviceComposition() {
    var owner = VirtioBlockMultiQueue(exposed: 2, chosen: 2, queueSize: 4)!
    var published: [UInt64] = []
    XCTAssertTrue(owner.established(queue: 0))
    XCTAssertTrue(owner.established(queue: 1))
    XCTAssertTrue(owner.enable())
    XCTAssertTrue(submit(&owner, queue: 0, request(id: 1, lba: 1, queue: 0)!, published: &published))

    // Two used entries for one outstanding request is hostile device evidence.
    XCTAssertNil(owner.poll(
      queue: 0, acquire: { 2 }, head: { _ in 0 }, written: { _ in 1 }, readStatus: { _ in 0 }))
    XCTAssertTrue(owner.broken)
    XCTAssertFalse(owner.queueOpen(0))
    XCTAssertFalse(owner.queueOpen(1))
    XCTAssertFalse(submit(&owner, queue: 1, request(id: 2, lba: 2, queue: 1)!, published: &published))
    XCTAssertNil(owner.poll(
      queue: 1, acquire: { 0 }, head: { _ in 0 }, written: { _ in 0 }, readStatus: { _ in 0 }))
    XCTAssertFalse(owner.retireForRestart())
  }

  func testEstablishmentAndRestartCostDoesNotGrowWithHistory() {
    func measure(_ owner: inout VirtioBlockMultiQueue, iterations: Int) -> UInt64 {
      var completed = 0
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<iterations {
        guard owner.retireForRestart() else {
          XCTFail("benchmark restart retirement was rejected")
          return 0
        }
        for queue in 0..<UInt32(32) {
          guard owner.established(queue: queue) else {
            XCTFail("benchmark queue establishment was rejected")
            return 0
          }
        }
        guard owner.enable() else {
          XCTFail("benchmark enablement was rejected")
          return 0
        }
        completed += 1
      }
      let elapsed = DispatchTime.now().uptimeNanoseconds - start
      XCTAssertEqual(completed, iterations)
      return elapsed
    }

    var owner = VirtioBlockMultiQueue(exposed: 0xffff, chosen: 32, queueSize: 2)!
    for queue in 0..<UInt32(32) { XCTAssertTrue(owner.established(queue: queue)) }
    XCTAssertTrue(owner.enable())
    let iterations = 1_024
    let young = measure(&owner, iterations: iterations)
    let old = measure(&owner, iterations: iterations)
    print(
      "virtio-blk multi-queue establishment/restart benchmark: \(young) ns young, \(old) ns old for \(iterations) cycles")
    XCTAssertLessThanOrEqual(
      old, young * 3 + 10_000_000,
      "multi-queue restart cost grew with composition history")
  }
}
