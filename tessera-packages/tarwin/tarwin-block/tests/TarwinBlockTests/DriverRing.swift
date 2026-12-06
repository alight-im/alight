import Synchronization
import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlock

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func driverRingMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Behavioral evidence for the driver half of a block data ring: exact
/// completion identity, hostile-record containment, exactly-once retention
/// under completion backpressure and bounded cost independent of history.
final class BlockDriverRingPairTests: XCTestCase {
  private let queue: UInt32 = 3
  private let epoch: UInt64 = 7

  private func withDataRing<R>(
    _ body: (IoRingMapping, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { memory.deallocate() }
    guard let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64) else {
      XCTFail("fresh data ring did not initialize")
      fatalError("unreachable")
    }
    return body(mapping, memory)
  }

  private func flush(_ id: UInt64, epoch: UInt64? = nil, queue: UInt32? = nil) -> BlockRequest {
    BlockRequest(
      id: id, epoch: epoch ?? self.epoch, lba: 0, blocks: 0, queue: queue ?? self.queue,
      op: .flush, qos: .standard, payload: BlockPayload())!
  }

  private func popCompletion(_ endpoint: inout RingEndpoint) -> BlockCompletion? {
    var raw = RingRecord()
    guard case .transferred = endpoint.pop(into: &raw) else { return nil }
    return BlockCompletion(record: raw)
  }

  func testValidRequestsAreServedInOrderAndCompletionIdentityIsConstructedFromRequest() {
    let outcome = withDataRing { mapping, _ in
      guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
        var kernelCompletions = mapping.endpoint(completion: true, producer: false),
        var driver = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping)
      else { fatalError("fresh ring endpoints did not attach") }
      XCTAssertTrue(driver.queue == queue && driver.epoch == epoch)
      for id: UInt64 in [11, 12] {
        XCTAssertEqual(kernelRequests.push(flush(id).record()), .transferred(notifyPeer: false))
      }
      var seen: [UInt64] = []
      let drain = driver.drain(budget: 3) { request in
        seen.append(request.id)
        return request.id == 12 ? .media : .ok
      }
      let first = popCompletion(&kernelCompletions)
      let second = popCompletion(&kernelCompletions)
      var empty = RingRecord()
      let thirdStep = kernelCompletions.pop(into: &empty)
      return (drain, seen, first, second, thirdStep, driver.hasPendingCompletion, driver.isFailed)
    }
    XCTAssertEqual(outcome.0.requests, 2)
    XCTAssertEqual(outcome.0.served, 2)
    XCTAssertEqual(outcome.0.malformed, 0)
    XCTAssertEqual(outcome.0.completions, 2)
    XCTAssertEqual(outcome.0.stop, .idle)
    XCTAssertEqual(outcome.1, [11, 12])
    XCTAssertEqual(outcome.2, BlockCompletion(id: 11, epoch: epoch, queue: queue, status: .ok))
    XCTAssertEqual(outcome.3, BlockCompletion(id: 12, epoch: epoch, queue: queue, status: .media))
    XCTAssertEqual(outcome.4, .wait)
    XCTAssertFalse(outcome.5)
    XCTAssertFalse(outcome.6)
  }

  func testSchedulerRingParityCompletesExactlyOnePublishedFlush() {
    let outcome = withDataRing { mapping, _ in
      guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
        var kernelCompletions = mapping.endpoint(completion: true, producer: false),
        var driver = BlockDriverRingPair(queue: queue, epoch: 1, mapping: mapping)
      else { fatalError("fresh ring endpoints did not attach") }
      let slab = BlockTestSlotSlab(count: 4)
      let limits = BlockLimits(
        capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
        discard: false, zero: false, readOnly: false)!
      var scheduler = BlockQueue(
        limits: limits, queueCount: 4, pendingLimit: 4, depth: 4, slots: slab.slots)!
      let id = scheduler.enqueue(
        BlockCommand(op: .flush, lba: 0, blocks: 0, qos: .interactive, queue: queue))
      XCTAssertNotEqual(id, 0)
      var resolvedFor: (UInt64, UInt64)?
      let published = scheduler.publish(
        queue: queue,
        payload: { requestID, epoch in
          resolvedFor = (requestID, epoch)
          return BlockPayload()
        },
        ring: &kernelRequests)
      var served: [UInt64] = []
      let drained = driver.drain(budget: 1) { request in
        served.append(request.id)
        return .ok
      }
      var raw = RingRecord()
      guard case .transferred = kernelCompletions.pop(into: &raw)
      else { fatalError("driver did not publish its completion") }
      var replies: [(UInt64, BlockStatus)] = []
      let finished = scheduler.finish(queue: queue, record: raw) { replyID, status in
        replies.append((replyID, status))
      }
      return (id, resolvedFor, published, drained, served, finished, replies)
    }
    XCTAssertNotEqual(outcome.0, 0)
    XCTAssertEqual(outcome.1?.0, outcome.0)
    XCTAssertEqual(outcome.1?.1, 1)
    XCTAssertEqual(outcome.2, .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(outcome.3.served, 1)
    XCTAssertEqual(outcome.4, [outcome.0])
    XCTAssertTrue(outcome.5)
    XCTAssertEqual(outcome.6.count, 1)
    XCTAssertEqual(outcome.6.first?.0, outcome.0)
    XCTAssertEqual(outcome.6.first?.1, .ok)
  }

  func testMalformedStaleAndWrongQueueRequestsAreConsumedWithoutCompletions() {
    let outcome = withDataRing { mapping, _ in
      guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
        var kernelCompletions = mapping.endpoint(completion: true, producer: false),
        var driver = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping)
      else { fatalError("fresh ring endpoints did not attach") }

      XCTAssertEqual(
        kernelRequests.push(flush(20, epoch: epoch + 1).record()), .transferred(notifyPeer: false))
      XCTAssertEqual(
        kernelRequests.push(flush(21, queue: queue + 1).record()), .transferred(notifyPeer: false))
      var reserved = flush(22).record()
      reserved.words[15] = 1
      XCTAssertEqual(kernelRequests.push(reserved), .transferred(notifyPeer: false))
      XCTAssertEqual(kernelRequests.push(flush(23).record()), .transferred(notifyPeer: false))

      var served: [UInt64] = []
      let drain = driver.drain(budget: 8) { request in
        served.append(request.id)
        return .ok
      }
      let completion = popCompletion(&kernelCompletions)
      var raw = RingRecord()
      let afterOnlyCompletion = kernelCompletions.pop(into: &raw)
      return (drain, served, completion, afterOnlyCompletion)
    }
    XCTAssertEqual(outcome.0.requests, 4)
    XCTAssertEqual(outcome.0.malformed, 3)
    XCTAssertEqual(outcome.0.served, 1)
    XCTAssertEqual(outcome.0.completions, 1)
    XCTAssertEqual(outcome.1, [23])
    XCTAssertEqual(outcome.2, BlockCompletion(id: 23, epoch: epoch, queue: queue, status: .ok))
    XCTAssertEqual(outcome.3, .wait)
  }


  func testNotificationEvidenceCrossesOnlyArmedIdlePeers() {
    let outcome = withDataRing { mapping, _ in
      guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
        var kernelCompletions = mapping.endpoint(completion: true, producer: false),
        var driver = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping)
      else { fatalError("fresh ring endpoints did not attach") }

      let firstPush = kernelRequests.push(flush(40).record())
      let firstDrain = driver.drain(budget: 2) { _ in .ok }
      // The first drain spent one record and then found the request ring empty,
      // arming the driver consumer. The kernel completion consumer has not yet
      // waited, so its completion publication must not request a wake.
      let secondPush = kernelRequests.push(flush(41).record())
      XCTAssertNotNil(popCompletion(&kernelCompletions))
      var empty = RingRecord()
      let emptyCompletionPop = kernelCompletions.pop(into: &empty)
      let secondDrain = driver.drain(budget: 2) { _ in .ok }
      return (firstPush, firstDrain, secondPush, emptyCompletionPop, secondDrain)
    }
    XCTAssertEqual(outcome.0, .transferred(notifyPeer: false))
    XCTAssertEqual(outcome.1.requests, 1)
    XCTAssertFalse(outcome.1.notifyCompletionPeer)
    XCTAssertEqual(outcome.2, .transferred(notifyPeer: true))
    XCTAssertEqual(outcome.3, .wait)
    XCTAssertEqual(outcome.4.requests, 1)
    XCTAssertTrue(outcome.4.notifyCompletionPeer)
  }

  func testCompletionBackpressureRetainsExactlyOneCompletionWithoutRepeatingMediaWork() {
    let outcome = withDataRing { mapping, _ in
      guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
        var kernelCompletions = mapping.endpoint(completion: true, producer: false),
        var driver = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping)
      else { fatalError("fresh ring endpoints did not attach") }

      for id: UInt64 in 1...64 {
        XCTAssertEqual(kernelRequests.push(flush(id).record()), .transferred(notifyPeer: false))
      }
      var mediaRuns: [UInt64] = []
      let first = driver.drain(budget: 64) { request in
        mediaRuns.append(request.id)
        return .ok
      }
      XCTAssertEqual(first.completions, 64)
      XCTAssertEqual(kernelRequests.push(flush(65).record()), .transferred(notifyPeer: false))
      let full = driver.drain(budget: 1) { request in
        mediaRuns.append(request.id)
        return .media
      }
      let retryWhileFull = driver.drain(budget: 1) { request in
        mediaRuns.append(request.id)
        return .ok
      }
      let runsAfterRetry = mediaRuns

      // Consume only the first completion. The retained completion must remain
      // byte-exact and become the final completion after the queued 2...64.
      let firstCompletion = popCompletion(&kernelCompletions)
      let republished = driver.publishPendingCompletion()
      var rest: [BlockCompletion] = []
      while let completion = popCompletion(&kernelCompletions) { rest.append(completion) }
      return (
        first, full, retryWhileFull, runsAfterRetry, firstCompletion, republished, rest,
        driver.hasPendingCompletion)
    }

    XCTAssertEqual(outcome.0.requests, 64)
    XCTAssertEqual(outcome.0.served, 64)
    XCTAssertEqual(outcome.1.requests, 1)
    XCTAssertEqual(outcome.1.served, 1)
    XCTAssertEqual(outcome.1.completions, 0)
    XCTAssertEqual(outcome.1.stop, .completionCapacity)
    XCTAssertTrue(outcome.1.hasPendingCompletion)
    XCTAssertEqual(outcome.2.requests, 0)
    XCTAssertEqual(outcome.2.served, 0)
    XCTAssertEqual(outcome.2.completions, 0)
    XCTAssertEqual(outcome.2.stop, .completionCapacity)
    XCTAssertEqual(outcome.3.count, 65)
    XCTAssertEqual(outcome.3.last, 65)
    XCTAssertEqual(outcome.4, BlockCompletion(id: 1, epoch: epoch, queue: queue, status: .ok))
    XCTAssertEqual(outcome.5.completions, 1)
    XCTAssertEqual(outcome.5.stop, .idle)
    XCTAssertEqual(outcome.6.count, 64)
    XCTAssertEqual(outcome.6.last, BlockCompletion(id: 65, epoch: epoch, queue: queue, status: .media))
    XCTAssertFalse(outcome.7)
  }

  func testZeroBudgetTouchesNothingAndCorruptedPeerCursorIsTerminal() {
    let outcome = withDataRing { mapping, memory in
      guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
        var driver = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping)
      else { fatalError("fresh ring endpoints did not attach") }
      XCTAssertEqual(kernelRequests.push(flush(30).record()), .transferred(notifyPeer: false))
      var mediaRuns = 0
      let zero = driver.drain(budget: 0) { _ in
        mediaRuns += 1
        return .ok
      }
      let words = memory.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
      // The request producer cursor may never pass the consumer by more than
      // the ring capacity. This evidence is terminal rather than a transient
      // empty/full condition.
      words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
      let first = driver.drain(budget: 1) { _ in
        mediaRuns += 1
        return .ok
      }
      let second = driver.drain(budget: 1) { _ in
        mediaRuns += 1
        return .ok
      }
      return (zero, first, second, mediaRuns, driver.isFailed)
    }
    XCTAssertEqual(outcome.0.stop, .budget)
    XCTAssertEqual(outcome.0.requests, 0)
    XCTAssertEqual(outcome.1.stop, .endpointFault(.request, .invalidPeer))
    XCTAssertEqual(outcome.1.requests, 0)
    XCTAssertEqual(outcome.2, outcome.1)
    XCTAssertEqual(outcome.3, 0)
    XCTAssertTrue(outcome.4)
  }

  func testBoundedDrainCostDoesNotScanPriorOperationHistory() {
    let outcome = withDataRing { mapping, _ in
      guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
        var kernelCompletions = mapping.endpoint(completion: true, producer: false),
        var driver = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping)
      else { fatalError("fresh ring endpoints did not attach") }

      var nextId: UInt64 = 1
      var failures = 0
      func serviceBatch() -> UInt64 {
        for _ in 0..<8 {
          if kernelRequests.push(flush(nextId).record()) != .transferred(notifyPeer: false) {
          failures += 1
        }
          nextId += 1
        }
        let start = driverRingMonotonicNanoseconds()
        let drain = driver.drain(budget: 8) { _ in .ok }
        let elapsed = driverRingMonotonicNanoseconds() - start
        if drain.requests != 8 || drain.completions != 8 { failures += 1 }
        for _ in 0..<8 where popCompletion(&kernelCompletions) == nil { failures += 1 }
        return elapsed
      }

      func bestBatch() -> UInt64 {
        var best = UInt64.max
        for _ in 0..<5 { best = min(best, serviceBatch()) }
        return best
      }

      _ = serviceBatch()
      let early = bestBatch()
      // 128 unmeasured batches put 1,024 completed operations behind the same
      // endpoints. A history-scanning implementation would grow here even
      // though every individual drain remains bounded at eight requests.
      for _ in 0..<128 { _ = serviceBatch() }
      let late = bestBatch()
      return (early, late, failures)
    }
    print("driver data-ring drain times for 8 requests early/late: \(outcome.0)/\(outcome.1) ns")
    XCTAssertEqual(outcome.2, 0)
    XCTAssertLessThan(Double(outcome.1) / Double(max(1, outcome.0)), 8)
  }
}
