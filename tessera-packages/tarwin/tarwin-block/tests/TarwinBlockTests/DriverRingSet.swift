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

private func driverFanoutMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Behavioral evidence for fixed multi-queue driver fanout: persistent lane
/// fairness, exact per-lane completion identity, completion-backpressure
/// isolation, hostile endpoint containment and cost bounded by lanes visited
/// rather than queues attached.
final class BlockDriverRingSetTests: XCTestCase {
  private let epoch: UInt64 = 7

  private func makeLaneMemory() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
  }

  private func flush(_ id: UInt64, queue: UInt32) -> BlockRequest {
    BlockRequest(
      id: id, epoch: epoch, lba: 0, blocks: 0, queue: queue,
      op: .flush, qos: .standard, payload: BlockPayload())!
  }

  private func makePairs(
    _ first: IoRingMapping, _ second: IoRingMapping
  ) -> UnsafeMutableBufferPointer<BlockDriverRingPair> {
    let pairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: 2)
    precondition(
      BlockDriverRingSet.initializePair(
        at: 0, into: pairs, queue: 0, epoch: epoch, mapping: first))
    precondition(
      BlockDriverRingSet.initializePair(
        at: 1, into: pairs, queue: 1, epoch: epoch, mapping: second))
    return pairs
  }

  private func popCompletion(_ endpoint: inout RingEndpoint) -> BlockCompletion? {
    var raw = RingRecord()
    guard case .transferred = endpoint.pop(into: &raw) else { return nil }
    return BlockCompletion(record: raw)
  }

  func testFanoutRejectsZeroRegisteredQueueDepth() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    // Optional move-only values cannot be passed through XCTest's generic
    // autoclosure; pattern matching keeps the rejection check in move-only form.
    var rejected = false
    if case nil = BlockDriverRingSet(queueCount: 2, queueDepth: 0, epoch: epoch, pairs: pairs) {
      rejected = true
    }
    XCTAssertTrue(rejected)
  }

  func testFanoutVisitsLanesInPersistentRoundRobinOrder() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var requests0 = mapping0.endpoint(completion: false, producer: true)!
    var requests1 = mapping1.endpoint(completion: false, producer: true)!
    var replies0 = mapping0.endpoint(completion: true, producer: false)!
    var replies1 = mapping1.endpoint(completion: true, producer: false)!
    var fanout = BlockDriverRingSet(queueCount: 2, queueDepth: 2, epoch: epoch, pairs: pairs)!

    XCTAssertEqual(requests0.push(flush(11, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(requests1.push(flush(12, queue: 1).record()), .transferred(notifyPeer: false))
    var served: [(UInt32, UInt64)] = []
    let first = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 8) { request in
      served.append((request.queue, request.id))
      return .ok
    }
    let second = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 8) { request in
      served.append((request.queue, request.id))
      return .media
    }

    XCTAssertEqual(
      first,
      BlockDriverFanoutDrain(
        requests: 1, served: 1, malformed: 0, completions: 1, lanesVisited: 1,
        completionCapacityLanes: 0, pendingCompletionLanes: 0,
        notifyRequestPeer: false, notifyCompletionPeer: false, stop: .laneBudget))
    XCTAssertEqual(second.requests, 1)
    XCTAssertEqual(second.served, 1)
    XCTAssertEqual(second.stop, .laneBudget)
    XCTAssertEqual(served.map(\.0), [0, 1])
    XCTAssertEqual(served.map(\.1), [11, 12])
    XCTAssertEqual(
      popCompletion(&replies0), BlockCompletion(id: 11, epoch: epoch, queue: 0, status: .ok))
    XCTAssertEqual(
      popCompletion(&replies1), BlockCompletion(id: 12, epoch: epoch, queue: 1, status: .media))

    let empty = fanout.drain(laneBudget: 2, perLaneBudget: 1, operationBudget: 8) { _ in .ok }
    XCTAssertEqual(empty.requests, 0)
    XCTAssertEqual(empty.lanesVisited, 2)
    XCTAssertEqual(empty.stop, .turnComplete)
  }

  func testPerLaneBudgetStopsOneBusyLaneFromTakingTheWholeTurn() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var requests0 = mapping0.endpoint(completion: false, producer: true)!
    var requests1 = mapping1.endpoint(completion: false, producer: true)!
    var replies0 = mapping0.endpoint(completion: true, producer: false)!
    var replies1 = mapping1.endpoint(completion: true, producer: false)!
    var fanout = BlockDriverRingSet(queueCount: 2, queueDepth: 2, epoch: epoch, pairs: pairs)!

    XCTAssertEqual(requests0.push(flush(21, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(requests0.push(flush(22, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(requests1.push(flush(23, queue: 1).record()), .transferred(notifyPeer: false))
    let drain = fanout.drain(laneBudget: 2, perLaneBudget: 1, operationBudget: 3) { _ in .ok }

    XCTAssertEqual(drain.requests, 2)
    XCTAssertEqual(drain.served, 2)
    XCTAssertEqual(drain.lanesVisited, 2)
    XCTAssertEqual(drain.stop, .turnComplete)
    XCTAssertEqual(
      popCompletion(&replies0), BlockCompletion(id: 21, epoch: epoch, queue: 0, status: .ok))
    XCTAssertNil(popCompletion(&replies0))
    XCTAssertEqual(
      popCompletion(&replies1), BlockCompletion(id: 23, epoch: epoch, queue: 1, status: .ok))

    let second = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in .ok }
    XCTAssertEqual(second.requests, 1)
    XCTAssertEqual(
      popCompletion(&replies0), BlockCompletion(id: 22, epoch: epoch, queue: 0, status: .ok))
  }

  func testMalformedLaneTrafficCountsOnceAndDoesNotStarveAnotherLane() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var requests0 = mapping0.endpoint(completion: false, producer: true)!
    var requests1 = mapping1.endpoint(completion: false, producer: true)!
    var replies0 = mapping0.endpoint(completion: true, producer: false)!
    var replies1 = mapping1.endpoint(completion: true, producer: false)!
    var fanout = BlockDriverRingSet(queueCount: 2, queueDepth: 2, epoch: epoch, pairs: pairs)!

    var malformed = flush(30, queue: 0).record()
    malformed.words[15] = 1
    XCTAssertEqual(requests0.push(malformed), .transferred(notifyPeer: false))
    XCTAssertEqual(requests0.push(flush(31, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(requests1.push(flush(32, queue: 1).record()), .transferred(notifyPeer: false))

    var served: [UInt64] = []
    let drain = fanout.drain(laneBudget: 2, perLaneBudget: 2, operationBudget: 3) { request in
      served.append(request.id)
      return .ok
    }
    XCTAssertEqual(drain.requests, 3)
    XCTAssertEqual(drain.malformed, 1)
    XCTAssertEqual(drain.served, 2)
    XCTAssertEqual(drain.completions, 2)
    XCTAssertEqual(served, [31, 32])
    XCTAssertEqual(
      popCompletion(&replies0), BlockCompletion(id: 31, epoch: epoch, queue: 0, status: .ok))
    XCTAssertEqual(
      popCompletion(&replies1), BlockCompletion(id: 32, epoch: epoch, queue: 1, status: .ok))
  }

  func testCompletionCapacityOnOneLaneDoesNotStarveAnotherLane() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var requests0 = mapping0.endpoint(completion: false, producer: true)!
    var requests1 = mapping1.endpoint(completion: false, producer: true)!
    var replies0 = mapping0.endpoint(completion: true, producer: false)!
    var replies1 = mapping1.endpoint(completion: true, producer: false)!
    var fanout = BlockDriverRingSet(queueCount: 2, queueDepth: 2, epoch: epoch, pairs: pairs)!

    for id: UInt64 in 1...64 {
      XCTAssertEqual(requests0.push(flush(id, queue: 0).record()), .transferred(notifyPeer: false))
    }
    let fill = fanout.drain(laneBudget: 1, perLaneBudget: 64, operationBudget: 64) { _ in .ok }
    XCTAssertEqual(fill.completions, 64)
    // Visit lane one once so the next turn begins again at lane zero.
    _ = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in .ok }

    XCTAssertEqual(requests0.push(flush(100, queue: 0).record()), .transferred(notifyPeer: false))
    // The empty lane was visited and armed its idle flag; this push carries a
    // real peer-notification edge rather than an accidental duplicate.
    XCTAssertEqual(requests1.push(flush(101, queue: 1).record()), .transferred(notifyPeer: true))
    var mediaRuns: [UInt64] = []
    let crowded = fanout.drain(laneBudget: 2, perLaneBudget: 1, operationBudget: 2) { request in
      mediaRuns.append(request.id)
      return request.id == 100 ? .media : .ok
    }

    XCTAssertEqual(mediaRuns, [100, 101])
    XCTAssertEqual(crowded.requests, 2)
    XCTAssertEqual(crowded.served, 2)
    XCTAssertEqual(crowded.completions, 1)
    XCTAssertEqual(crowded.completionCapacityLanes, 1)
    XCTAssertEqual(crowded.pendingCompletionLanes, 1)
    XCTAssertEqual(
      popCompletion(&replies1), BlockCompletion(id: 101, epoch: epoch, queue: 1, status: .ok))

    XCTAssertNotNil(popCompletion(&replies0))
    let retry = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in .ok }
    XCTAssertEqual(retry.requests, 0)
    XCTAssertEqual(retry.served, 0)
    XCTAssertEqual(retry.completions, 1)
    XCTAssertEqual(retry.pendingCompletionLanes, 0)

    var completions: [BlockCompletion] = []
    while let completion = popCompletion(&replies0) { completions.append(completion) }
    XCTAssertEqual(completions.count, 64)
    XCTAssertEqual(
      completions.last, BlockCompletion(id: 100, epoch: epoch, queue: 0, status: .media))
  }

  func testCompletionOnlyDrainPublishesRetainedWorkWithoutConsumingRequests() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var requests0 = mapping0.endpoint(completion: false, producer: true)!
    var requests1 = mapping1.endpoint(completion: false, producer: true)!
    var replies0 = mapping0.endpoint(completion: true, producer: false)!
    var replies1 = mapping1.endpoint(completion: true, producer: false)!
    var fanout = BlockDriverRingSet(queueCount: 2, queueDepth: 2, epoch: epoch, pairs: pairs)!

    for id: UInt64 in 1...64 {
      XCTAssertEqual(requests0.push(flush(id, queue: 0).record()), .transferred(notifyPeer: false))
    }
    let fill = fanout.drain(laneBudget: 1, perLaneBudget: 64, operationBudget: 64) { _ in .ok }
    XCTAssertEqual(fill.completions, 64)
    // Visit lane one once so the next service round starts again at lane zero.
    _ = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in .ok }

    XCTAssertEqual(requests0.push(flush(100, queue: 0).record()), .transferred(notifyPeer: false))
    // The empty lane was visited and armed its idle flag; this push carries a
    // real peer-notification edge rather than an accidental duplicate.
    XCTAssertEqual(requests1.push(flush(101, queue: 1).record()), .transferred(notifyPeer: true))
    let crowded = fanout.drain(laneBudget: 2, perLaneBudget: 1, operationBudget: 2) { _ in .ok }
    XCTAssertEqual(crowded.completions, 1)
    XCTAssertEqual(crowded.pendingCompletionLanes, 1)
    XCTAssertTrue(fanout.hasPendingCompletion)

    // New media work is waiting behind the retained completion. Making one
    // completion-ring slot free must not let a completion-only recovery turn
    // consume it.
    XCTAssertEqual(requests0.push(flush(102, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertNotNil(popCompletion(&replies0))
    let completionOnly = fanout.drainCompletions(laneBudget: 2)
    XCTAssertEqual(completionOnly.requests, 0)
    XCTAssertEqual(completionOnly.served, 0)
    XCTAssertEqual(completionOnly.completions, 1)
    XCTAssertEqual(completionOnly.lanesVisited, 2)
    XCTAssertEqual(completionOnly.pendingCompletionLanes, 0)
    XCTAssertEqual(completionOnly.stop, .turnComplete)
    XCTAssertFalse(fanout.hasPendingCompletion)

    // The retained completion is the exact operation whose media finished
    // behind backpressure, ordered after the completion records already on
    // the lane's ring.
    var completions: [BlockCompletion] = []
    while let completion = popCompletion(&replies0) { completions.append(completion) }
    XCTAssertEqual(completions.count, 64)
    XCTAssertEqual(
      completions.last, BlockCompletion(id: 100, epoch: epoch, queue: 0, status: .ok))

    // The completion-only turn did not consume the waiting request: ordinary
    // service admits it afterwards as exactly one new media operation.
    var served: [UInt64] = []
    let resumed = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { request in
      served.append(request.id)
      return .media
    }
    XCTAssertEqual(resumed.requests, 1)
    XCTAssertEqual(served, [102])
    XCTAssertEqual(
      popCompletion(&replies0), BlockCompletion(id: 102, epoch: epoch, queue: 0, status: .media))
    XCTAssertEqual(
      popCompletion(&replies1), BlockCompletion(id: 101, epoch: epoch, queue: 1, status: .ok))
  }

  func testEndpointFaultStopsTheTurnWithExactLaneEvidence() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var requests0 = mapping0.endpoint(completion: false, producer: true)!
    var requests1 = mapping1.endpoint(completion: false, producer: true)!
    var fanout = BlockDriverRingSet(queueCount: 2, queueDepth: 2, epoch: epoch, pairs: pairs)!
    XCTAssertEqual(requests0.push(flush(40, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(requests1.push(flush(41, queue: 1).record()), .transferred(notifyPeer: false))

    let words = memory0.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
    words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
    var mediaRuns: [UInt64] = []
    let drain = fanout.drain(laneBudget: 2, perLaneBudget: 1, operationBudget: 2) { request in
      mediaRuns.append(request.id)
      return .ok
    }
    XCTAssertEqual(mediaRuns, [])
    XCTAssertEqual(drain.requests, 0)
    XCTAssertEqual(drain.lanesVisited, 1)
    XCTAssertEqual(
      drain.stop, .endpointFault(lane: 0, half: .request, fault: .invalidPeer))
    XCTAssertTrue(fanout.isFailed)
  }

  func testDrainCostFollowsVisitedLanesRatherThanAttachedQueueCount() {
    func measure(_ laneCount: Int) -> UInt64 {
      var memories: [UnsafeMutableRawBufferPointer] = []
      var mappings: [IoRingMapping] = []
      for _ in 0..<laneCount {
        let memory = makeLaneMemory()
        memories.append(memory)
        mappings.append(IoRingMapping(initializing: memory, count: 64, stride: 64)!)
      }
      let pairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: laneCount)
      for index in 0..<laneCount {
        precondition(
          BlockDriverRingSet.initializePair(
            at: index, into: pairs, queue: UInt32(index), epoch: epoch,
            mapping: mappings[index]))
      }
      let producers = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: laneCount)
      let consumers = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: laneCount)
      for index in 0..<laneCount {
        producers.initializeElement(
          at: index, to: mappings[index].endpoint(completion: false, producer: true)!)
        consumers.initializeElement(
          at: index, to: mappings[index].endpoint(completion: true, producer: false)!)
      }
      defer {
        for memory in memories { memory.deallocate() }
        producers.deinitialize()
        producers.deallocate()
        consumers.deinitialize()
        consumers.deallocate()
        pairs.deinitialize()
        pairs.deallocate()
      }
      var fanout = BlockDriverRingSet(
        queueCount: UInt32(laneCount), queueDepth: 2, epoch: epoch, pairs: pairs)!
      var nextID: UInt64 = 1

      func batch(startLane: Int) -> UInt64 {
        for laneOffset in 0..<2 {
          let lane = (startLane + laneOffset) % laneCount
          for _ in 0..<4 {
            XCTAssertEqual(
              producers[lane].push(flush(nextID, queue: UInt32(lane)).record()),
              .transferred(notifyPeer: false))
            nextID += 1
          }
        }
        let start = driverFanoutMonotonicNanoseconds()
        let drain = fanout.drain(laneBudget: 2, perLaneBudget: 4, operationBudget: 8) { _ in .ok }
        let elapsed = driverFanoutMonotonicNanoseconds() - start
        XCTAssertEqual(drain.requests, 8)
        XCTAssertEqual(drain.completions, 8)
        XCTAssertEqual(drain.lanesVisited, 2)
        for laneOffset in 0..<2 {
          let lane = (startLane + laneOffset) % laneCount
          for _ in 0..<4 {
            var raw = RingRecord()
            XCTAssertEqual(consumers[lane].pop(into: &raw), .transferred(notifyPeer: false))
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
    print("driver fanout 8-request drains with 2/32 attached lanes: \(narrow)/\(wide) ns")
    XCTAssertLessThan(Double(wide) / Double(max(1, narrow)), 8)
  }

  func testCompletionOnlyDrainCostFollowsVisitedLanesRatherThanAttachedQueueCount() {
    func measure(_ laneCount: Int) -> UInt64 {
      var memories: [UnsafeMutableRawBufferPointer] = []
      var mappings: [IoRingMapping] = []
      for _ in 0..<laneCount {
        let memory = makeLaneMemory()
        memories.append(memory)
        mappings.append(IoRingMapping(initializing: memory, count: 64, stride: 64)!)
      }
      let pairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: laneCount)
      for index in 0..<laneCount {
        precondition(
          BlockDriverRingSet.initializePair(
            at: index, into: pairs, queue: UInt32(index), epoch: epoch,
            mapping: mappings[index]))
      }
      let producers = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: laneCount)
      let consumers = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: laneCount)
      for index in 0..<laneCount {
        producers.initializeElement(
          at: index, to: mappings[index].endpoint(completion: false, producer: true)!)
        consumers.initializeElement(
          at: index, to: mappings[index].endpoint(completion: true, producer: false)!)
      }
      defer {
        for memory in memories { memory.deallocate() }
        producers.deinitialize()
        producers.deallocate()
        consumers.deinitialize()
        consumers.deallocate()
        pairs.deinitialize()
        pairs.deallocate()
      }
      var fanout = BlockDriverRingSet(
        queueCount: UInt32(laneCount), queueDepth: 2, epoch: epoch, pairs: pairs)!
      var nextID: UInt64 = 1

      // Fill every lane's completion ring, then serve one further request on
      // it. Every lane now retains exactly one completion behind permanent
      // backpressure, so measuring the drain exercises the real retry path
      // wherever the round-robin cursor starts.
      for _ in 0..<laneCount {
        for _ in 0..<64 {
          let lane = Int((nextID - 1) % UInt64(laneCount))
          XCTAssertEqual(
            producers[lane].push(flush(nextID, queue: UInt32(lane)).record()),
            .transferred(notifyPeer: false))
          nextID += 1
        }
      }
      for lane in 0..<laneCount {
        let fill = fanout.drain(laneBudget: 1, perLaneBudget: 64, operationBudget: 64) { _ in .ok }
        XCTAssertEqual(fill.completions, 64)
        XCTAssertEqual(fill.lanesVisited, 1)
        XCTAssertEqual(
          producers[lane].push(flush(nextID, queue: UInt32(lane)).record()),
          .transferred(notifyPeer: false))
        nextID += 1
      }
      let retained = fanout.drain(
        laneBudget: UInt32(laneCount), perLaneBudget: 1,
        operationBudget: UInt32(laneCount)
      ) { _ in .media }
      XCTAssertEqual(retained.served, UInt32(laneCount))
      XCTAssertEqual(retained.pendingCompletionLanes, UInt32(laneCount))

      // One bounded retry is far below the host clock's useful resolution.
      // Measure batches of identical retries and compare total batch cost;
      // the lane count must not make the batch cost grow.
      var sampled: BlockDriverFanoutDrain?
      var best = UInt64.max
      for _ in 0..<8 {
        let start = driverFanoutMonotonicNanoseconds()
        for _ in 0..<128 {
          sampled = fanout.drainCompletions(laneBudget: 2)
        }
        best = min(best, driverFanoutMonotonicNanoseconds() - start)
      }
      guard let drain = sampled else {
        XCTFail("completion-only measurement ran no drain")
        return best
      }
      XCTAssertEqual(drain.lanesVisited, 2)
      XCTAssertEqual(drain.completions, 0)
      XCTAssertEqual(drain.completionCapacityLanes, 2)
      return best
    }

    let narrow = measure(2)
    let wide = measure(32)
    print("driver completion-only drains with 2/32 attached lanes: \(narrow)/\(wide) ns")
    XCTAssertLessThan(Double(wide) / Double(max(1, narrow)), 8)
  }
}
