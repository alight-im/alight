import Synchronization
import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

/// Behavioral evidence for synchronous driver restart ownership: recovery
/// stops admission without dropping scheduler-owned ring work, retained
/// exactly-once completions still publish, and replacement is admitted only
/// at the next epoch with unchanged registered queue geometry.
final class BlockDriverSyncServiceTests: XCTestCase {
  private let epoch: UInt64 = 23

  private func flush(_ id: UInt64, queue: UInt32, epoch: UInt64) -> BlockRequest {
    BlockRequest(
      id: id, epoch: epoch, lba: 0, blocks: 0, queue: queue,
      op: .flush, qos: .standard, payload: BlockPayload())!
  }

  private func popCompletion(_ endpoint: inout RingEndpoint) -> BlockCompletion? {
    var raw = RingRecord()
    guard case .transferred = endpoint.pop(into: &raw) else { return nil }
    return BlockCompletion(record: raw)
  }

  private struct LaneRig {
    let memories: [UnsafeMutableRawBufferPointer]
    let mappings: [IoRingMapping]
    let pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
    let producers: UnsafeMutableBufferPointer<RingEndpoint>
    let consumers: UnsafeMutableBufferPointer<RingEndpoint>

    init(lanes: Int, depth: UInt32, epoch: UInt64) {
      var memories: [UnsafeMutableRawBufferPointer] = []
      var mappings: [IoRingMapping] = []
      let pairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: lanes)
      for index in 0..<lanes {
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
        memories.append(memory)
        let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
        mappings.append(mapping)
        precondition(
          BlockDriverRingSet.initializePair(
            at: index, into: pairs, queue: UInt32(index), epoch: epoch,
            mapping: mapping))
      }
      let producers = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: lanes)
      let consumers = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: lanes)
      for index in 0..<lanes {
        producers.initializeElement(
          at: index, to: mappings[index].endpoint(completion: false, producer: true)!)
        consumers.initializeElement(
          at: index, to: mappings[index].endpoint(completion: true, producer: false)!)
      }
      self.memories = memories
      self.mappings = mappings
      self.pairs = pairs
      self.producers = producers
      self.consumers = consumers
    }

    func teardown() {
      for memory in memories { memory.deallocate() }
      producers.deinitialize()
      producers.deallocate()
      consumers.deinitialize()
      consumers.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
  }

  private func fanout(
    _ rig: LaneRig, lanes: UInt32, depth: UInt32, epoch: UInt64
  ) -> BlockDriverRingSet {
    BlockDriverRingSet(queueCount: lanes, queueDepth: depth, epoch: epoch, pairs: rig.pairs)!
  }

  func testDrainStopsAdmissionAndCompletionOnlyRecoveryPublishesRetainedReply() {
    let rig = LaneRig(lanes: 1, depth: 2, epoch: epoch)
    defer { rig.teardown() }
    var service = BlockDriverSyncService(fanout: fanout(rig, lanes: 1, depth: 2, epoch: epoch))

    for id: UInt64 in 1...64 {
      XCTAssertEqual(
        rig.producers[0].push(flush(id, queue: 0, epoch: epoch).record()),
        .transferred(notifyPeer: false))
    }
    let fill = service.drain(laneBudget: 1, perLaneBudget: 64, operationBudget: 64) { _ in .ok }
    XCTAssertEqual(fill.completions, 64)

    XCTAssertEqual(
      rig.producers[0].push(flush(100, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    let crowded = service.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in .media }
    XCTAssertEqual(crowded.served, 1)
    XCTAssertEqual(crowded.completions, 0)
    XCTAssertTrue(service.hasPendingCompletion)

    service.beginDrain()
    XCTAssertEqual(
      rig.producers[0].push(flush(101, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    XCTAssertNotNil(popCompletion(&rig.consumers[0]))
    var mediaRuns = 0
    let stopped = service.drain(laneBudget: 1, perLaneBudget: 4, operationBudget: 4) { _ in
      mediaRuns += 1
      return .ok
    }
    XCTAssertEqual(stopped.requests, 0)
    XCTAssertEqual(stopped.served, 0)
    XCTAssertEqual(stopped.completions, 1)
    XCTAssertEqual(mediaRuns, 0)
    XCTAssertFalse(service.hasPendingCompletion)

    var completions: [BlockCompletion] = []
    while let completion = popCompletion(&rig.consumers[0]) { completions.append(completion) }
    XCTAssertEqual(
      completions.last, BlockCompletion(id: 100, epoch: epoch, queue: 0, status: .media))
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .drained)
  }

  func testCompletionOnlyDrainPublishesRetainedReplyWithoutMediaOrLifecycleChange() {
    let rig = LaneRig(lanes: 1, depth: 2, epoch: epoch)
    defer { rig.teardown() }
    var service = BlockDriverSyncService(fanout: fanout(rig, lanes: 1, depth: 2, epoch: epoch))

    for id: UInt64 in 1...64 {
      XCTAssertEqual(
        rig.producers[0].push(flush(id, queue: 0, epoch: epoch).record()),
        .transferred(notifyPeer: false))
    }
    _ = service.drain(laneBudget: 1, perLaneBudget: 64, operationBudget: 64) { _ in .ok }
    XCTAssertEqual(
      rig.producers[0].push(flush(100, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    let crowded = service.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in
      return .media
    }
    XCTAssertEqual(crowded.completions, 0)
    XCTAssertTrue(service.hasPendingCompletion)

    XCTAssertEqual(
      rig.producers[0].push(flush(101, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    XCTAssertNotNil(popCompletion(&rig.consumers[0]))
    let wakeDrain = service.drainCompletions(laneBudget: 1)
    // Exactly the retained reply reaches the completion wire; the valid
    // request beside it is not decoded as media work.
    XCTAssertEqual(wakeDrain.requests, 0)
    XCTAssertEqual(wakeDrain.served, 0)
    XCTAssertEqual(wakeDrain.completions, 1)
    XCTAssertEqual(service.phase, .serving)
    XCTAssertFalse(service.hasPendingCompletion)
    var servedIDs: [UInt64] = []
    let later = service.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { request in
      servedIDs.append(request.id)
      return .ok
    }
    XCTAssertEqual(later.served, 1)
    XCTAssertEqual(servedIDs, [101])

    var completions: [BlockCompletion] = []
    while let completion = popCompletion(&rig.consumers[0]) { completions.append(completion) }
    XCTAssertEqual(
      completions.last, BlockCompletion(id: 100, epoch: epoch, queue: 0, status: .media))
  }

  func testReplacementRequiresExactDrainNextEpochAndUnchangedQueueGeometry() {
    let oldRig = LaneRig(lanes: 2, depth: 2, epoch: epoch)
    let sameEpochRig = LaneRig(lanes: 2, depth: 2, epoch: epoch)
    let wrongDepthRig = LaneRig(lanes: 2, depth: 1, epoch: epoch + 1)
    let wrongCountRig = LaneRig(lanes: 1, depth: 2, epoch: epoch + 1)
    let replacementRig = LaneRig(lanes: 2, depth: 2, epoch: epoch + 1)
    defer {
      oldRig.teardown()
      sameEpochRig.teardown()
      wrongDepthRig.teardown()
      wrongCountRig.teardown()
      replacementRig.teardown()
    }

    var service = BlockDriverSyncService(
      fanout: fanout(oldRig, lanes: 2, depth: 2, epoch: epoch))
    XCTAssertEqual(
      service.installReplacement(fanout(replacementRig, lanes: 2, depth: 2, epoch: epoch + 1)),
      .notDrained)

    service.beginDrain()
    XCTAssertEqual(service.drainRecovery(laneBudget: 2), .drained)
    XCTAssertEqual(
      service.installReplacement(fanout(sameEpochRig, lanes: 2, depth: 2, epoch: epoch)),
      .invalidEpoch)
    XCTAssertEqual(
      service.installReplacement(fanout(wrongDepthRig, lanes: 2, depth: 1, epoch: epoch + 1)),
      .registrationChanged)
    XCTAssertEqual(
      service.installReplacement(fanout(wrongCountRig, lanes: 1, depth: 2, epoch: epoch + 1)),
      .registrationChanged)
    XCTAssertEqual(service.epoch, epoch)

    XCTAssertNil(
      service.installReplacement(fanout(replacementRig, lanes: 2, depth: 2, epoch: epoch + 1)))
    XCTAssertEqual(service.phase, .serving)
    XCTAssertEqual(service.epoch, epoch + 1)
    XCTAssertEqual(service.queueDepth, 2)
    XCTAssertEqual(
      replacementRig.producers[1].push(flush(50, queue: 1, epoch: epoch + 1).record()),
      .transferred(notifyPeer: false))
    let replacementDrain = service.drain(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1) { _ in .ok }
    XCTAssertEqual(replacementDrain.served, 1)
    XCTAssertEqual(
      popCompletion(&replacementRig.consumers[1]),
      BlockCompletion(id: 50, epoch: epoch + 1, queue: 1, status: .ok))
  }

  func testUnpublishedRetainedCompletionBecomesStaleRatherThanBlockingReplacement() {
    let oldRig = LaneRig(lanes: 1, depth: 2, epoch: epoch)
    let replacementRig = LaneRig(lanes: 1, depth: 2, epoch: epoch + 1)
    defer {
      oldRig.teardown()
      replacementRig.teardown()
    }
    var service = BlockDriverSyncService(
      fanout: fanout(oldRig, lanes: 1, depth: 2, epoch: epoch))
    XCTAssertEqual(
      oldRig.producers[0].push(flush(61, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    _ = service.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in
      .ok
    }
    XCTAssertEqual(popCompletion(&oldRig.consumers[0])?.id, 61)

    // Refill the completion ring and serve one further operation so recovery
    // begins with exactly one retained reply and no space to publish it.
    for id: UInt64 in 62...125 {
      XCTAssertEqual(
        oldRig.producers[0].push(flush(id, queue: 0, epoch: epoch).record()),
        .transferred(notifyPeer: false))
    }
    _ = service.drain(laneBudget: 1, perLaneBudget: 64, operationBudget: 64) { _ in .ok }
    XCTAssertEqual(
      oldRig.producers[0].push(flush(126, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    _ = service.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in .media }
    XCTAssertTrue(service.hasPendingCompletion)

    service.beginDrain()
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .drained)
    XCTAssertTrue(service.hasPendingCompletion)
    XCTAssertNil(
      service.installReplacement(fanout(replacementRig, lanes: 1, depth: 2, epoch: epoch + 1)))
    var oldCompletions: [BlockCompletion] = []
    while let completion = popCompletion(&oldRig.consumers[0]) { oldCompletions.append(completion) }
    XCTAssertEqual(oldCompletions.count, 64)
    XCTAssertFalse(oldCompletions.contains(BlockCompletion(id: 126, epoch: epoch, queue: 0, status: .media)))
  }

  /// Removal is a terminal end of the same drain as replacement, not merely
  /// a caller promising never to call `installReplacement`. After it the
  /// synchronous service consumes no request, retries no completion and
  /// cannot be revived with a new epoch.
  func testRemovalAfterDrainIsTerminalAndTouchesNoFurtherRingWork() {
    let oldRig = LaneRig(lanes: 1, depth: 2, epoch: epoch)
    let replacementRig = LaneRig(lanes: 1, depth: 2, epoch: epoch + 1)
    defer {
      oldRig.teardown()
      replacementRig.teardown()
    }
    var service = BlockDriverSyncService(
      fanout: fanout(oldRig, lanes: 1, depth: 2, epoch: epoch))

    XCTAssertFalse(service.isRemovalDrained)
    XCTAssertFalse(service.finishRemoval())
    service.beginDrain()
    XCTAssertTrue(service.isRemovalDrained)
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .drained)
    XCTAssertTrue(service.finishRemoval())
    XCTAssertEqual(service.phase, .removed)
    XCTAssertTrue(service.finishRemoval())
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .removed)
    XCTAssertEqual(
      service.installReplacement(fanout(replacementRig, lanes: 1, depth: 2, epoch: epoch + 1)),
      .removed)

    XCTAssertEqual(
      oldRig.producers[0].push(flush(130, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    var mediaRuns = 0
    let inert = service.drain(laneBudget: 1, perLaneBudget: 4, operationBudget: 4) { _ in
      mediaRuns += 1
      return .ok
    }
    XCTAssertEqual(inert, BlockDriverFanoutDrain(stop: .removed))
    XCTAssertEqual(service.drainCompletions(laneBudget: 1), BlockDriverFanoutDrain(stop: .removed))
    XCTAssertEqual(mediaRuns, 0)
    XCTAssertNil(popCompletion(&oldRig.consumers[0]))
  }

  /// Endpoint failure is terminal service evidence. Because the fanout is
  /// private behind the service, the service preserves that evidence after
  /// the first bounded drain instead of requiring later callers to reinterpret
  /// lane memory before they can learn that the instance failed.
  func testEndpointFailureIsLatchedAsServiceEvidence() {
    let rig = LaneRig(lanes: 1, depth: 2, epoch: epoch)
    defer { rig.teardown() }
    var service = BlockDriverSyncService(
      fanout: fanout(rig, lanes: 1, depth: 2, epoch: epoch))
    XCTAssertFalse(service.isFailed)

    let words = rig.memories[0].baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
    words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
    let drain = service.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in
      XCTFail("corrupt endpoint evidence started media")
      return .media
    }
    XCTAssertEqual(
      drain.stop, .endpointFault(lane: 0, half: .request, fault: .invalidPeer))
    XCTAssertTrue(service.isFailed)

    let repeated = service.drainCompletions(laneBudget: 1)
    XCTAssertEqual(
      repeated.stop, .endpointFault(lane: 0, half: .request, fault: .invalidPeer))
    XCTAssertTrue(service.isFailed)

    // Removal cannot be held hostage by corrupt old-ring memory: once
    // admission has stopped, synchronous media has no asynchronous occupancy
    // and the dying instance becomes permanently inert despite terminal wire
    // evidence.
    service.beginDrain()
    XCTAssertTrue(service.isRemovalDrained)
    XCTAssertTrue(service.finishRemoval())
    XCTAssertEqual(service.phase, .removed)
    XCTAssertTrue(service.isRemovalDrained)
    XCTAssertTrue(service.isFailed)
    XCTAssertEqual(service.drainCompletions(laneBudget: 1).stop, .removed)
  }
}
