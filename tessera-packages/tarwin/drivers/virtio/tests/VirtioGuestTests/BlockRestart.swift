import TarwinBlockWire
import VirtioBlockService
@testable import VirtioGuest
import XCTest

final class BlockRestartTests: XCTestCase {
  private func request(id: UInt64, lba: UInt64) -> PendingBlockIo? {
    let wire = BlockRequest(
      id: id, epoch: 7, lba: lba, blocks: 1, queue: 0, op: .write, qos: .interactive,
      payload: BlockPayload(list: 4096, vectors: 1))!
    guard
      case .ready(let pending) = prepareBlockIo(
        wire.record(), epoch: 7, queue: 0, capacitySectors: 128, features: 512,
        header: 8192 + id * 16, status: 12288 + id * 16,
        allows: { _, _, _ in true },
        readVector: { _ in BlockDmaVector(address: 16384 + id * 512, bytes: 512) })
    else { return nil }
    return pending
  }

  private func submit(
    _ pending: PendingBlockIo, _ queue: inout VirtioBlockReplayQueue,
    published: inout [UInt64]
  ) -> Bool {
    queue.submit(
      pending,
      storeHeader: { _, _, _ in }, storeRange: { _, _, _, _ in }, setStatus: { _, _ in },
      descriptor: { _, _, _, _, _ in }, putAvailable: { _, _ in },
      releaseAvailable: { _ in published.append(pending.id) })
  }

  func testRestartRetiresAndReplaysOnlyLiveRequestsInOriginalOrder() {
    var owner = VirtioBlockReplayQueue(count: 16)!
    var published: [UInt64] = []
    let first = request(id: 1, lba: 1)!
    let second = request(id: 2, lba: 2)!
    let third = request(id: 3, lba: 3)!
    XCTAssertTrue(submit(first, &owner, published: &published))
    XCTAssertTrue(submit(second, &owner, published: &published))
    XCTAssertTrue(submit(third, &owner, published: &published))
    XCTAssertFalse(submit(first, &owner, published: &published))
    XCTAssertEqual(published, [1, 2, 3])

    // The second request completed before the failure. It leaves the replay
    // set; first and third keep their relative order even though completion
    // was out of submission order.
    XCTAssertEqual(
      owner.poll(
        acquire: { 1 }, head: { _ in 3 }, written: { _ in 1 }, readStatus: { _ in 0 })?.id,
      2)
    XCTAssertTrue(owner.retireForRestart())
    XCTAssertEqual(owner.pendingReplayCount, 2)
    // New requests cannot jump ahead of preserved older writes on the
    // replacement ring.
    XCTAssertFalse(submit(request(id: 4, lba: 4)!, &owner, published: &published))
    XCTAssertEqual(owner.queue.outstanding, 0)

    published.removeAll()
    var replayHeaders: [UInt64] = []
    XCTAssertTrue(owner.replay(
      storeHeader: { _, _, _ in }, storeRange: { _, _, _, _ in }, setStatus: { _, _ in },
      descriptor: { _, address, _, _, _ in
        if address >= 8192 && address < 12288 { replayHeaders.append(address) }
      }, putAvailable: { _, _ in },
      releaseAvailable: { _ in }))
    XCTAssertEqual(replayHeaders, [8192 + 16, 8192 + 3 * 16])
    XCTAssertEqual(owner.queue.outstanding, 2)
    XCTAssertEqual(owner.pendingReplayCount, 0)
    XCTAssertEqual(owner.liveCount, 2)
    XCTAssertTrue(submit(request(id: 4, lba: 4)!, &owner, published: &published))
    XCTAssertEqual(owner.liveCount, 3)
  }

  func testCorruptOrderEvidenceFailsClosedWithoutGuessing() {
    var owner = VirtioBlockReplayQueue(count: 4)!
    var published: [UInt64] = []
    XCTAssertTrue(submit(request(id: 1, lba: 1)!, &owner, published: &published))
    var queue = owner.queue
    // Directly corrupt the copied metadata as a fault-injection boundary.
    // Public consumers can only use the owner's fail-closed answer, never a
    // guessed order.
    queue.outstanding = 0
    XCTAssertNil(queue.retireForRestart())
  }

  /// Deterministic section-34 fault-injection under load: submissions,
  /// out-of-order device completions and repeated driver restarts are
  /// interleaved without resetting the logical request owner. Every replay
  /// must preserve the exact still-live publication order; no live request
  /// may be dropped, duplicated or completed merely because a driver epoch
  /// was replaced.
  func testRestartReplayUnderLoadWithOutOfOrderCompletionFaultInjection() {
    var owner = VirtioBlockReplayQueue(count: 64)!
    var published: [UInt64] = []
    var liveOrder: [UInt64] = []
    var nextId: UInt64 = 1
    var restarts = 0
    var completions = 0
    var randomState: UInt64 = 0x9e37_79b9_7f4a_7c15

    func random(_ bound: UInt64) -> Int {
      randomState = randomState &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((randomState >> 33) % bound)
    }

    func descriptorHead(for cookie: UInt64) -> Int? {
      owner.queue.requests.firstIndex { $0.live && $0.cookie == cookie }
    }

    func completeOne(_ cookie: UInt64) {
      guard let head = descriptorHead(for: cookie) else {
        XCTFail("live request \(cookie) has no descriptor head")
        return
      }
      let consumed = owner.queue.consumed
      guard
        let completion = owner.poll(
          acquire: { consumed &+ 1 }, head: { _ in UInt32(head) }, written: { _ in 1 },
          readStatus: { _ in 0 })
      else {
        XCTFail("honest completion for \(cookie) did not complete")
        return
      }
      XCTAssertEqual(completion.id, cookie)
      XCTAssertEqual(completion.status, .ok)
      XCTAssertEqual(completion.epoch, 7)
      completions += 1
    }

    for _ in 0..<512 {
      let roll = random(100)
      if liveOrder.count >= 3 && roll < 18 {
        let expectedOrder = liveOrder
        XCTAssertTrue(owner.retireForRestart())
        XCTAssertEqual(owner.pendingReplayCount, expectedOrder.count)
        XCTAssertEqual(owner.queue.outstanding, 0)
        // Fault-injection evidence: even after teardown, a younger request is
        // refused rather than jumping ahead of preserved older writes.
        XCTAssertFalse(
          submit(request(id: nextId, lba: nextId % 61 + 1)!, &owner, published: &published))

        var replayed: [UInt64] = []
        XCTAssertTrue(
          owner.replay(
            storeHeader: { address, _, _ in replayed.append((address - 8192) / 16) },
            storeRange: { _, _, _, _ in }, setStatus: { _, _ in },
            descriptor: { _, _, _, _, _ in }, putAvailable: { _, _ in },
            releaseAvailable: { _ in }))
        XCTAssertEqual(replayed, expectedOrder)
        XCTAssertEqual(owner.pendingReplayCount, 0)
        XCTAssertEqual(owner.liveCount, expectedOrder.count)
        restarts += 1
      } else if liveOrder.isEmpty || roll < 58 {
        let id = nextId
        nextId += 1
        if submit(request(id: id, lba: id % 61 + 1)!, &owner, published: &published) {
          liveOrder.append(id)
        }
      } else {
        let index = random(UInt64(liveOrder.count))
        let cookie = liveOrder.remove(at: index)
        completeOne(cookie)
      }
      XCTAssertFalse(owner.broken)
    }

    while !liveOrder.isEmpty {
      let index = random(UInt64(liveOrder.count))
      completeOne(liveOrder.remove(at: index))
    }
    XCTAssertEqual(owner.liveCount, 0)
    XCTAssertEqual(owner.queue.outstanding, 0)
    XCTAssertGreaterThanOrEqual(restarts, 10)
    XCTAssertGreaterThan(completions, 100)
  }
}
