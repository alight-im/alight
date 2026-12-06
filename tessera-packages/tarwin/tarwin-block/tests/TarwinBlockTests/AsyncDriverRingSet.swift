import Synchronization
import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func asyncFanoutMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Behavioral evidence for the asynchronous multi-queue driver fanout: lane
/// fairness under deferred completion, exact finish routing, retained-evidence
/// accounting without lane scans, slot-pressure isolation and cost bounded by
/// lanes visited rather than queues attached.
final class BlockDriverAsyncRingSetTests: XCTestCase {
  private let epoch: UInt64 = 3

  private func makeLaneMemory() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
  }

  private func makeSlots(
    _ depth: Int
  ) -> UnsafeMutableBufferPointer<BlockDriverAsyncSlot> {
    let slots = UnsafeMutableBufferPointer<BlockDriverAsyncSlot>.allocate(capacity: depth)
    for index in slots.indices { slots.initializeElement(at: index, to: BlockDriverAsyncSlot()) }
    return slots
  }

  private func flush(_ id: UInt64, queue: UInt32) -> BlockRequest {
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

  func testFinishRoutingReachesExactlyTheLaneTheHardwareCompletionBelongsTo() {
    let rig = LaneRig(lanes: 2, depth: 4, epoch: epoch)
    defer { rig.teardown() }
    var fanout = BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch, pairs: rig.pairs)!

    XCTAssertEqual(
      rig.producers[0].push(flush(11, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(
      rig.producers[1].push(flush(12, queue: 1).record()), .transferred(notifyPeer: false))
    var tokens: [(UInt32, UInt32)] = []
    let drain = fanout.drain(
      laneBudget: 2, perLaneRequestBudget: 2, perLaneCompletionBudget: 2, operationBudget: 4
    ) { request, token in
      tokens.append((request.queue, token))
      return .accepted
    }
    XCTAssertEqual(drain.served, 2)
    XCTAssertFalse(fanout.hasPendingCompletion)

    XCTAssertFalse(fanout.finish(lane: 2, token: 0, status: .ok))
    // Finishing lane one's token against lane zero is backend confusion: the
    // token may numerically exist there but belongs to a different operation.
    let laneOneToken = tokens.first(where: { $0.0 == 1 })!.1
    let laneZeroToken = tokens.first(where: { $0.0 == 0 })!.1
    XCTAssertTrue(fanout.finish(lane: 1, token: laneOneToken, status: .media))
    XCTAssertTrue(fanout.hasPendingCompletion)
    XCTAssertEqual(fanout.retainedCompletionTotal, 1)
    XCTAssertTrue(fanout.finish(lane: 0, token: laneZeroToken, status: .ok))
    XCTAssertEqual(fanout.retainedCompletionTotal, 2)

    let published = fanout.drain(
      laneBudget: 2, perLaneRequestBudget: 0, perLaneCompletionBudget: 4, operationBudget: 4
    ) { _, _ in .accepted }
    XCTAssertEqual(published.completions, 2)
    XCTAssertEqual(fanout.retainedCompletionTotal, 0)
    XCTAssertFalse(fanout.hasPendingCompletion)
    XCTAssertEqual(
      popCompletion(&rig.consumers[0]), BlockCompletion(id: 11, epoch: epoch, queue: 0, status: .ok))
    XCTAssertEqual(
      popCompletion(&rig.consumers[1]),
      BlockCompletion(id: 12, epoch: epoch, queue: 1, status: .media))
  }

  func testPersistentRoundRobinVisitsEveryLaneAcrossTurns() {
    let rig = LaneRig(lanes: 3, depth: 4, epoch: epoch)
    defer { rig.teardown() }
    var fanout = BlockDriverAsyncRingSet(queueCount: 3, epoch: epoch, pairs: rig.pairs)!

    for lane: UInt32 in 0..<3 {
      XCTAssertEqual(
        rig.producers[Int(lane)].push(flush(UInt64(20 + lane), queue: lane).record()),
        .transferred(notifyPeer: false))
    }
    var order: [UInt32] = []
    var tokens: [(UInt32, UInt32)] = []
    for _ in 0..<3 {
      _ = fanout.drain(
        laneBudget: 1, perLaneRequestBudget: 1, perLaneCompletionBudget: 1, operationBudget: 1
      ) { request, token in
        order.append(request.queue)
        tokens.append((request.queue, token))
        return .accepted
      }
    }
    XCTAssertEqual(order, [0, 1, 2])
    for (lane, token) in tokens { XCTAssertTrue(fanout.finish(lane: lane, token: token, status: .ok)) }
    _ = fanout.drain(
      laneBudget: 3, perLaneRequestBudget: 0, perLaneCompletionBudget: 1, operationBudget: 1
    ) { _, _ in .accepted }
    for lane: UInt32 in 0..<3 {
      XCTAssertEqual(
        popCompletion(&rig.consumers[Int(lane)]),
        BlockCompletion(id: UInt64(20 + lane), epoch: epoch, queue: lane, status: .ok))
    }
  }

  func testSlotPressureOnOneLaneNeverStarvesAnotherLane() {
    let rig = LaneRig(lanes: 2, depth: 1, epoch: epoch)
    defer { rig.teardown() }
    var fanout = BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch, pairs: rig.pairs)!

    // Lane zero's one slot fills; its second request stays unpublished. Lane
    // one has no pressure at all and must be served in the same turn.
    XCTAssertEqual(
      rig.producers[0].push(flush(30, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(
      rig.producers[0].push(flush(31, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(
      rig.producers[1].push(flush(32, queue: 1).record()), .transferred(notifyPeer: false))
    var tokens: [(UInt32, UInt32)] = []
    let crowded = fanout.drain(
      laneBudget: 2, perLaneRequestBudget: 4, perLaneCompletionBudget: 0, operationBudget: 8
    ) { request, token in
      tokens.append((request.queue, token))
      return .accepted
    }
    XCTAssertEqual(crowded.requests, 2)
    XCTAssertEqual(crowded.served, 2)
    XCTAssertEqual(crowded.slotCapacityLanes, 1)
    XCTAssertEqual(tokens.map(\.0), [0, 1])

    // Finishing lane zero's operation and publishing it frees the slot; the
    // held-back request is then admitted in ring order.
    let laneZero = tokens.first(where: { $0.0 == 0 })!
    XCTAssertTrue(fanout.finish(lane: 0, token: laneZero.1, status: .ok))
    _ = fanout.drain(
      laneBudget: 1, perLaneRequestBudget: 0, perLaneCompletionBudget: 1, operationBudget: 1
    ) { _, _ in .accepted }
    XCTAssertEqual(
      popCompletion(&rig.consumers[0]), BlockCompletion(id: 30, epoch: epoch, queue: 0, status: .ok))
    let admitted = fanout.drain(
      laneBudget: 2, perLaneRequestBudget: 4, perLaneCompletionBudget: 2, operationBudget: 8
    ) { request, token in
      tokens.append((request.queue, token))
      return .accepted
    }
    XCTAssertEqual(admitted.requests, 1)
    XCTAssertTrue(tokens.contains(where: { $0.0 == 0 }))
    let laneOne = tokens.first(where: { $0.0 == 1 })!
    XCTAssertTrue(fanout.finish(lane: 1, token: laneOne.1, status: .ok))
    _ = fanout.drain(
      laneBudget: 2, perLaneRequestBudget: 0, perLaneCompletionBudget: 2, operationBudget: 1
    ) { _, _ in .accepted }
    XCTAssertEqual(
      popCompletion(&rig.consumers[1]), BlockCompletion(id: 32, epoch: epoch, queue: 1, status: .ok))
  }

  func testEndpointFaultStopsTheTurnWithExactLaneEvidence() {
    let rig = LaneRig(lanes: 2, depth: 2, epoch: epoch)
    defer { rig.teardown() }
    var fanout = BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch, pairs: rig.pairs)!
    XCTAssertEqual(
      rig.producers[0].push(flush(40, queue: 0).record()), .transferred(notifyPeer: false))

    let words = rig.memories[0].baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
    words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
    var starts = 0
    let drain = fanout.drain(
      laneBudget: 2, perLaneRequestBudget: 1, perLaneCompletionBudget: 1, operationBudget: 2
    ) { _, _ in
      starts += 1
      return .accepted
    }
    XCTAssertEqual(starts, 0)
    XCTAssertEqual(drain.lanesVisited, 1)
    XCTAssertEqual(drain.stop, .endpointFault(lane: 0, half: .request, fault: .invalidPeer))
    XCTAssertTrue(fanout.isFailed)
  }

  func testRetainedTotalSurvivesFinishAndDrainInterleavingsWithoutRescanning() {
    let rig = LaneRig(lanes: 2, depth: 4, epoch: epoch)
    defer { rig.teardown() }
    var fanout = BlockDriverAsyncRingSet(queueCount: 2, epoch: epoch, pairs: rig.pairs)!

    for lane: UInt32 in 0..<2 {
      for offset: UInt64 in 0..<2 {
        XCTAssertEqual(
          rig.producers[Int(lane)].push(
            flush(50 + UInt64(lane) * 10 + offset, queue: lane).record()),
          .transferred(notifyPeer: false))
      }
    }
    var tokens: [(UInt32, UInt32)] = []
    _ = fanout.drain(
      laneBudget: 2, perLaneRequestBudget: 4, perLaneCompletionBudget: 0, operationBudget: 8
    ) { request, token in
      tokens.append((request.queue, token))
      return .accepted
    }
    XCTAssertEqual(tokens.count, 4)
    XCTAssertEqual(fanout.retainedCompletionTotal, 0)

    // Finishing everything moves four operations into retained evidence.
    for (lane, token) in tokens { XCTAssertTrue(fanout.finish(lane: lane, token: token, status: .ok)) }
    XCTAssertEqual(fanout.retainedCompletionTotal, 4)
    // Publishing one lane's completions drops the total by exactly that lane's
    // count even though the turn's lane budget never reaches the other lane.
    _ = fanout.drain(
      laneBudget: 1, perLaneRequestBudget: 0, perLaneCompletionBudget: 8, operationBudget: 1
    ) { _, _ in .accepted }
    XCTAssertEqual(fanout.retainedCompletionTotal, 2)
    _ = fanout.drain(
      laneBudget: 1, perLaneRequestBudget: 0, perLaneCompletionBudget: 8, operationBudget: 1
    ) { _, _ in .accepted }
    XCTAssertEqual(fanout.retainedCompletionTotal, 0)
    XCTAssertFalse(fanout.hasPendingCompletion)
    var count = 0
    for lane in 0..<2 {
      while popCompletion(&rig.consumers[lane]) != nil { count += 1 }
    }
    XCTAssertEqual(count, 4)
  }

  func testDrainCostFollowsVisitedLanesRatherThanAttachedQueueCount() {
    func measure(_ laneCount: Int) -> UInt64 {
      let rig = LaneRig(lanes: laneCount, depth: 4, epoch: epoch)
      defer { rig.teardown() }
      var fanout = BlockDriverAsyncRingSet(
        queueCount: UInt32(laneCount), epoch: epoch, pairs: rig.pairs)!
      var nextID: UInt64 = 1

      func batch(startLane: Int) -> UInt64 {
        for laneOffset in 0..<2 {
          let lane = (startLane + laneOffset) % laneCount
          for _ in 0..<4 {
            XCTAssertEqual(
              rig.producers[lane].push(flush(nextID, queue: UInt32(lane)).record()),
              .transferred(notifyPeer: false))
            nextID += 1
          }
        }
        var tokens: [(UInt32, UInt32)] = []
        let start = asyncFanoutMonotonicNanoseconds()
        let drain = fanout.drain(
          laneBudget: 2, perLaneRequestBudget: 4, perLaneCompletionBudget: 4, operationBudget: 8
        ) { request, token in
          tokens.append((request.queue, token))
          return .accepted
        }
        for (lane, token) in tokens {
          XCTAssertTrue(fanout.finish(lane: lane, token: token, status: .ok))
        }
        _ = fanout.drain(
          laneBudget: 2, perLaneRequestBudget: 0, perLaneCompletionBudget: 4, operationBudget: 1
        ) { _, _ in .accepted }
        let elapsed = asyncFanoutMonotonicNanoseconds() - start
        XCTAssertEqual(drain.requests, 8)
        XCTAssertEqual(drain.lanesVisited, 2)
        for laneOffset in 0..<2 {
          let lane = (startLane + laneOffset) % laneCount
          for _ in 0..<4 {
            var raw = RingRecord()
            XCTAssertEqual(rig.consumers[lane].pop(into: &raw), .transferred(notifyPeer: false))
          }
        }
        return elapsed
      }

      _ = batch(startLane: 0)
      var best = UInt64.max
      for iteration in 0..<5 {
        best = min(best, batch(startLane: ((iteration + 1) * 2) % laneCount))
      }
      return best
    }

    let narrow = measure(2)
    let wide = measure(32)
    print("async fanout 8-request drains with 2/32 attached lanes: \(narrow)/\(wide) ns")
    XCTAssertLessThan(Double(wide) / Double(max(1, narrow)), 8)
  }
}
