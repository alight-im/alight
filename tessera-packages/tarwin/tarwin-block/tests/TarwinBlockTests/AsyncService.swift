import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

/// Behavioral evidence for driver-side restart ownership: recovery stops
/// media admission without dropping accepted work, drain completion is exact
/// occupancy evidence, and replacement is admitted only at the next epoch
/// with unchanged registered queue geometry.
final class BlockDriverAsyncServiceTests: XCTestCase {
  private let epoch: UInt64 = 19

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
    let pairs: UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>
    let slabs: [UnsafeMutableBufferPointer<BlockDriverAsyncSlot>]
    let producers: UnsafeMutableBufferPointer<RingEndpoint>
    let consumers: UnsafeMutableBufferPointer<RingEndpoint>

    init(lanes: Int, depth: Int, epoch: UInt64) {
      var memories: [UnsafeMutableRawBufferPointer] = []
      var mappings: [IoRingMapping] = []
      var slabs: [UnsafeMutableBufferPointer<BlockDriverAsyncSlot>] = []
      let pairs = UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>.allocate(capacity: lanes)
      for index in 0..<lanes {
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
        memories.append(memory)
        let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
        mappings.append(mapping)
        let slab = UnsafeMutableBufferPointer<BlockDriverAsyncSlot>.allocate(capacity: depth)
        for slot in slab.indices { slab.initializeElement(at: slot, to: BlockDriverAsyncSlot()) }
        slabs.append(slab)
        precondition(
          BlockDriverAsyncRingSet.initializePair(
            at: index, into: pairs, queue: UInt32(index), epoch: epoch,
            mapping: mapping, slots: slab))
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
      self.slabs = slabs
      self.producers = producers
      self.consumers = consumers
    }

    func teardown() {
      for memory in memories { memory.deallocate() }
      for slab in slabs {
        slab.deinitialize()
        slab.deallocate()
      }
      producers.deinitialize()
      producers.deallocate()
      consumers.deinitialize()
      consumers.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
  }

  func testDrainStopsAdmissionWhileAcceptedWorkCompletesExactlyOnce() {
    let rig = LaneRig(lanes: 2, depth: 2, epoch: epoch)
    defer { rig.teardown() }
    var service = BlockDriverAsyncService(
      fanout: BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch, pairs: rig.pairs)!)

    XCTAssertEqual(
      rig.producers[0].push(flush(41, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    let admitted = service.drain(
      laneBudget: 1, perLaneRequestBudget: 1, perLaneCompletionBudget: 1,
      operationBudget: 1
    ) { _, _ in .accepted }
    XCTAssertEqual(admitted.served, 1)
    XCTAssertEqual(service.inFlightTotal, 1)

    service.beginDrain()
    XCTAssertEqual(
      rig.producers[0].push(flush(42, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    var starts = 0
    let stopped = service.drain(
      laneBudget: 2, perLaneRequestBudget: 4, perLaneCompletionBudget: 0,
      operationBudget: 4
    ) { _, _ in
      starts += 1
      return .accepted
    }
    XCTAssertEqual(stopped.served, 0)
    XCTAssertEqual(starts, 0)
    XCTAssertEqual(service.inFlightTotal, 1)

    XCTAssertTrue(service.finish(lane: 0, token: 0, status: .ok))
    let recovery = service.drainRecovery(laneBudget: 2, perLaneCompletionBudget: 1)
    XCTAssertEqual(recovery, .drained)
    let completion = popCompletion(&rig.consumers[0])
    XCTAssertEqual(completion?.id, 41)
    XCTAssertEqual(completion?.epoch, epoch)
    XCTAssertNil(popCompletion(&rig.consumers[0]))
    XCTAssertEqual(service.drainRecovery(laneBudget: 2, perLaneCompletionBudget: 1), .drained)
  }

  func testReplacementRequiresExactDrainNextEpochAndUnchangedQueueGeometry() {
    let oldRig = LaneRig(lanes: 2, depth: 2, epoch: epoch)
    let sameEpochRig = LaneRig(lanes: 2, depth: 2, epoch: epoch)
    let wrongShapeRig = LaneRig(lanes: 2, depth: 1, epoch: epoch + 1)
    let replacementRig = LaneRig(lanes: 2, depth: 2, epoch: epoch + 1)
    defer {
      oldRig.teardown()
      sameEpochRig.teardown()
      wrongShapeRig.teardown()
      replacementRig.teardown()
    }

    var service = BlockDriverAsyncService(
      fanout: BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch, pairs: oldRig.pairs)!)
    XCTAssertEqual(
      service.installReplacement(
        BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch + 1, pairs: replacementRig.pairs)!),
      .notDrained)

    service.beginDrain()
    XCTAssertEqual(service.drainRecovery(laneBudget: 2, perLaneCompletionBudget: 1), .drained)
    XCTAssertEqual(
      service.installReplacement(
        BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch, pairs: sameEpochRig.pairs)!),
      .invalidEpoch)
    XCTAssertEqual(service.epoch, epoch)
    XCTAssertEqual(
      service.installReplacement(
        BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch + 1, pairs: wrongShapeRig.pairs)!),
      .registrationChanged)

    XCTAssertNil(
      service.installReplacement(
        BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch + 1, pairs: replacementRig.pairs)!))
    XCTAssertEqual(service.phase, .serving)
    XCTAssertEqual(service.epoch, epoch + 1)
    XCTAssertEqual(
      replacementRig.producers[1].push(flush(50, queue: 1, epoch: epoch + 1).record()),
      .transferred(notifyPeer: false))
    let replacementDrain = service.drain(
      laneBudget: 2, perLaneRequestBudget: 1, perLaneCompletionBudget: 1,
      operationBudget: 1
    ) { _, _ in .accepted }
    XCTAssertEqual(replacementDrain.served, 1)
    XCTAssertEqual(service.inFlightTotal, 1)
  }

  func testUnpublishedRetainedCompletionBecomesStaleRatherThanBlockingReplacement() {
    let oldRig = LaneRig(lanes: 1, depth: 1, epoch: epoch)
    let replacementRig = LaneRig(lanes: 1, depth: 1, epoch: epoch + 1)
    defer {
      oldRig.teardown()
      replacementRig.teardown()
    }
    var service = BlockDriverAsyncService(
      fanout: BlockDriverAsyncRingSet(queueCount: 1, epoch: epoch, pairs: oldRig.pairs)!)
    XCTAssertEqual(
      oldRig.producers[0].push(flush(61, queue: 0, epoch: epoch).record()),
      .transferred(notifyPeer: false))
    _ = service.drain(
      laneBudget: 1, perLaneRequestBudget: 1, perLaneCompletionBudget: 0,
      operationBudget: 1
    ) { _, _ in .accepted }

    service.beginDrain()
    XCTAssertTrue(service.finish(lane: 0, token: 0, status: .ok))
    XCTAssertEqual(service.retainedCompletionTotal, 1)
    XCTAssertEqual(
      service.drainRecovery(laneBudget: 1, perLaneCompletionBudget: 0), .drained)
    XCTAssertEqual(service.retainedCompletionTotal, 1)
    XCTAssertNil(
      service.installReplacement(
        BlockDriverAsyncRingSet(queueCount: 1, epoch: epoch + 1, pairs: replacementRig.pairs)!))
    XCTAssertNil(popCompletion(&oldRig.consumers[0]))
  }

  func testRegistrationConstructorRefusesSlotDepthThatDoesNotMatchRegisteredHardwareDepth() {
    let rig = LaneRig(lanes: 1, depth: 2, epoch: epoch)
    defer { rig.teardown() }
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false,
      physicalBlockBytes: 4096, optimalTransferBlocks: 16, writeCache: .writeBack)!
    let registration = BlockDeviceRegistration(limits: limits, queueCount: 1, queueDepth: 4)!
    if let invalid = BlockDriverAsyncRingSet(
      registration: registration, epoch: epoch, pairs: rig.pairs)
    {
      XCTFail("accepted \(invalid.queueCount) lane with slot depth outside the registration")
    }
  }
}
