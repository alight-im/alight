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
    var fanout = BlockDriverRingSet(queueCount: 2, epoch: epoch, pairs: pairs)!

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
    var fanout = BlockDriverRingSet(queueCount: 2, epoch: epoch, pairs: pairs)!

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
    var fanout = BlockDriverRingSet(queueCount: 2, epoch: epoch, pairs: pairs)!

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
    var fanout = BlockDriverRingSet(queueCount: 2, epoch: epoch, pairs: pairs)!

    for id: UInt64 in 1...64 {
      XCTAssertEqual(requests0.push(flush(id, queue: 0).record()), .transferred(notifyPeer: false))
    }
    let fill = fanout.drain(laneBudget: 1, perLaneBudget: 64, operationBudget: 64) { _ in .ok }
    XCTAssertEqual(fill.completions, 64)
    // Visit lane one once so the next turn begins again at lane zero.
    _ = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { _ in .ok }

    XCTAssertEqual(requests0.push(flush(100, queue: 0).record()), .transferred(notifyPeer: false))
    XCTAssertEqual(requests1.push(flush(101, queue: 1).record()), .transferred(notifyPeer: false))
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
    var fanout = BlockDriverRingSet(queueCount: 2, epoch: epoch, pairs: pairs)!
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
        queueCount: UInt32(laneCount), epoch: epoch, pairs: pairs)!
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
}
