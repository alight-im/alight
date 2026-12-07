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

private func asyncRingMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Behavioral evidence for the asynchronous driver half of a block data ring:
/// hardware-style deferred completion, lane-local token uniqueness, exactly-once
/// retention under completion backpressure, slot-capacity admission backpressure,
/// hostile-record containment and bounded cost independent of operation history.
final class BlockDriverAsyncRingPairTests: XCTestCase {
  private let queue: UInt32 = 1
  private let epoch: UInt64 = 5

  private func withDataRing<R>(
    count: UInt32 = 64,
    _ body: (IoRingMapping, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { memory.deallocate() }
    guard let mapping = IoRingMapping(initializing: memory, count: count, stride: 64) else {
      XCTFail("fresh data ring did not initialize")
      fatalError("unreachable")
    }
    return body(mapping, memory)
  }

  private func withSlots<R>(
    _ depth: Int, _ body: (UnsafeMutableBufferPointer<BlockDriverAsyncSlot>) -> R
  ) -> R {
    let slots = UnsafeMutableBufferPointer<BlockDriverAsyncSlot>.allocate(capacity: depth)
    for index in slots.indices { slots.initializeElement(at: index, to: BlockDriverAsyncSlot()) }
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    return body(slots)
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

  func testAcceptedOperationsProduceNoCompletionUntilFinishAndPublication() {
    let outcome = withDataRing { mapping, _ in
      withSlots(4) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertTrue(driver.queue == queue && driver.epoch == epoch && driver.depth == 4)

        for id: UInt64 in [7, 8] {
          XCTAssertEqual(kernelRequests.push(flush(id).record()), .transferred(notifyPeer: false))
        }
        var tokens: [(UInt64, UInt32)] = []
        let drain = driver.drain(requestBudget: 4, completionBudget: 4) { request, token in
          tokens.append((request.id, token))
          return .accepted
        }
        let beforeFinish = popCompletion(&kernelCompletions)
        let finishedFirst = driver.finish(token: tokens[0].1, status: .ok)
        let finishedSecond = driver.finish(token: tokens[1].1, status: .media)
        let afterFinish = popCompletion(&kernelCompletions)
        let published = driver.publishCompletions(budget: 4)
        let first = popCompletion(&kernelCompletions)
        let second = popCompletion(&kernelCompletions)
        return (
          drain, tokens, beforeFinish, finishedFirst, finishedSecond, afterFinish, published,
          first, second, driver.inFlightCount, driver.retainedCompletionCount)
      }
    }
    XCTAssertEqual(outcome.0.requests, 2)
    XCTAssertEqual(outcome.0.served, 2)
    XCTAssertEqual(outcome.0.completions, 0)
    XCTAssertEqual(outcome.0.stop, .idle)
    XCTAssertEqual(outcome.1.count, 2)
    XCTAssertNotEqual(outcome.1[0].1, outcome.1[1].1)
    XCTAssertNil(outcome.2)
    XCTAssertTrue(outcome.3)
    XCTAssertTrue(outcome.4)
    XCTAssertNil(outcome.5)
    XCTAssertEqual(outcome.6.completions, 2)
    XCTAssertEqual(outcome.6.remaining, 0)
    XCTAssertEqual(
      outcome.7, BlockCompletion(id: 7, epoch: epoch, queue: queue, status: .ok))
    XCTAssertEqual(
      outcome.8, BlockCompletion(id: 8, epoch: epoch, queue: queue, status: .media))
    XCTAssertEqual(outcome.9, 0)
    XCTAssertEqual(outcome.10, 0)
  }

  func testCompletionsPublishInFinishOrderNotConsumptionOrder() {
    let outcome = withDataRing { mapping, _ in
      withSlots(4) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        for id: UInt64 in [1, 2, 3] {
          XCTAssertEqual(kernelRequests.push(flush(id).record()), .transferred(notifyPeer: false))
        }
        var tokens: [UInt32] = []
        _ = driver.drain(requestBudget: 3, completionBudget: 0) { _, token in
          tokens.append(token)
          return .accepted
        }
        // Hardware finishes out of order: the middle request first.
        XCTAssertTrue(driver.finish(token: tokens[1], status: .ok))
        XCTAssertTrue(driver.finish(token: tokens[0], status: .ok))
        XCTAssertTrue(driver.finish(token: tokens[2], status: .ok))
        _ = driver.publishCompletions(budget: 3)
        var order: [UInt64] = []
        while let completion = popCompletion(&kernelCompletions) { order.append(completion.id) }
        return order
      }
    }
    XCTAssertEqual(outcome, [2, 1, 3])
  }

  func testUnknownDuplicateAndReusedTokensAreRefused() {
    let outcome = withDataRing { mapping, _ in
      withSlots(2) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertEqual(kernelRequests.push(flush(10).record()), .transferred(notifyPeer: false))
        var token: UInt32 = .max
        _ = driver.drain(requestBudget: 1, completionBudget: 0) { _, t in
          token = t
          return .accepted
        }
        let beyondDepth = driver.finish(token: 2, status: .ok)
        let neverAccepted = driver.finish(token: (token + 1) % 2, status: .ok)
        let valid = driver.finish(token: token, status: .ok)
        let duplicate = driver.finish(token: token, status: .media)
        // Publish the completion; the slot returns to the free list. A stale
        // finish of the same token after reuse refusal must still fail while
        // the slot is empty, and must fail again once a new operation owns it.
        _ = driver.publishCompletions(budget: 1)
        let afterRelease = driver.finish(token: token, status: .ok)
        XCTAssertEqual(kernelRequests.push(flush(11).record()), .transferred(notifyPeer: false))
        var secondToken: UInt32 = .max
        _ = driver.drain(requestBudget: 1, completionBudget: 0) { _, t in
          secondToken = t
          return .accepted
        }
        let staleAgainstNewOwner = driver.finish(token: token, status: .media)
        return (
          beyondDepth, neverAccepted, valid, duplicate, afterRelease, staleAgainstNewOwner,
          token, secondToken)
      }
    }
    XCTAssertFalse(outcome.0)
    XCTAssertFalse(outcome.1)
    XCTAssertTrue(outcome.2)
    XCTAssertFalse(outcome.3)
    XCTAssertFalse(outcome.4)
    // The freed slot is the first reused; the old token now belongs to the new
    // operation, so finishing it is valid hardware evidence exactly once.
    XCTAssertEqual(outcome.7, outcome.6)
    XCTAssertTrue(outcome.5)
  }

  func testImmediateCompletionNeedsNoFinishAndCarriesExactStatus() {
    let outcome = withDataRing { mapping, _ in
      withSlots(2) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertEqual(kernelRequests.push(flush(21).record()), .transferred(notifyPeer: false))
        var tokenSeen: UInt32? = nil
        let drain = driver.drain(requestBudget: 1, completionBudget: 1) { _, token in
          tokenSeen = token
          return .completed(.unsupported)
        }
        // An immediate completion is terminal media evidence: finishing its
        // token afterwards is backend confusion.
        let lateFinish = tokenSeen.map { driver.finish(token: $0, status: .ok) } ?? true
        let completion = popCompletion(&kernelCompletions)
        return (drain, lateFinish, completion, driver.occupiedCount)
      }
    }
    XCTAssertEqual(outcome.0.served, 1)
    XCTAssertEqual(outcome.0.completions, 1)
    XCTAssertFalse(outcome.1)
    XCTAssertEqual(
      outcome.2, BlockCompletion(id: 21, epoch: epoch, queue: queue, status: .unsupported))
    XCTAssertEqual(outcome.3, 0)
  }

  func testSlotCapacityHoldsOneValidRingHeadWithoutStartingMedia() {
    let outcome = withDataRing { mapping, _ in
      withSlots(2) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        for id: UInt64 in [1, 2, 3] {
          XCTAssertEqual(kernelRequests.push(flush(id).record()), .transferred(notifyPeer: false))
        }
        var tokens: [UInt32] = []
        let first = driver.drain(requestBudget: 8, completionBudget: 0) { _, token in
          tokens.append(token)
          return .accepted
        }
        // Complete one operation and publish it, freeing one slot. Exactly one
        // further request may then be consumed, in ring order.
        XCTAssertTrue(driver.finish(token: tokens[0], status: .ok))
        _ = driver.publishCompletions(budget: 1)
        _ = popCompletion(&kernelCompletions)
        var thirdToken: UInt32? = nil
        let second = driver.drain(requestBudget: 8, completionBudget: 0) { _, token in
          thirdToken = token
          return .accepted
        }
        return (first, second, thirdToken != nil, driver.inFlightCount)
      }
    }
    XCTAssertEqual(outcome.0.requests, 3)
    XCTAssertEqual(outcome.0.served, 2)
    XCTAssertEqual(outcome.0.stop, .slotCapacity)
    XCTAssertEqual(outcome.1.requests, 0)
    XCTAssertEqual(outcome.1.served, 1)
    XCTAssertTrue(outcome.2)
    XCTAssertEqual(outcome.3, 2)
  }

  func testUnpublishedCompletionsKeepTheirSlotsAndHoldBackAdmission() {
    // Depth four with room on both rings: the fifth request is admission
    // backpressure behind full slots, and each slot stays occupied until its
    // completion evidence is on the wire rather than merely finished.
    let outcome = withDataRing { mapping, _ in
      withSlots(4) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        for id: UInt64 in 1...5 {
          XCTAssertEqual(kernelRequests.push(flush(id).record()), .transferred(notifyPeer: false))
        }
        var tokens: [UInt32] = []
        let drain = driver.drain(requestBudget: 5, completionBudget: 0) { _, token in
          tokens.append(token)
          return .accepted
        }
        for token in tokens { XCTAssertTrue(driver.finish(token: token, status: .ok)) }
        let occupiedBeforePublish = driver.occupiedCount
        let publish = driver.publishCompletions(budget: 8)
        let completionsOnWire = publish.completions
        let retained = publish.remaining
        // The fifth valid request is fixed ring-head handoff state, not media
        // work. Publishing the four retained completions frees their slots,
        // after which the held ring head is admitted before any later record.
        let occupiedWhileRetained = driver.occupiedCount
        var popped = 0
        while popCompletion(&kernelCompletions) != nil { popped += 1 }
        let drainAfterSpace = driver.publishCompletions(budget: 8)
        var fifthToken: UInt32? = nil
        let admitted = driver.drain(requestBudget: 5, completionBudget: 8) { _, token in
          fifthToken = token
          return .accepted
        }
        if let fifthToken { XCTAssertTrue(driver.finish(token: fifthToken, status: .ok)) }
        _ = driver.publishCompletions(budget: 1)
        var rest: [UInt64] = []
        while let completion = popCompletion(&kernelCompletions) { rest.append(completion.id) }
        return (
          drain, occupiedBeforePublish, completionsOnWire, retained, occupiedWhileRetained,
          popped, drainAfterSpace, admitted, rest)
      }
    }
    XCTAssertEqual(outcome.0.requests, 5)
    XCTAssertEqual(outcome.0.served, 4)
    XCTAssertEqual(outcome.0.stop, .slotCapacity)
    XCTAssertEqual(outcome.1, 4)
    XCTAssertEqual(outcome.2, 4)
    XCTAssertEqual(outcome.3, 0)
    XCTAssertEqual(outcome.4, 0)
    XCTAssertEqual(outcome.5, 4)
    XCTAssertEqual(outcome.6.remaining, 0)
    XCTAssertEqual(outcome.7.requests, 0)
    XCTAssertEqual(outcome.7.served, 1)
    XCTAssertEqual(outcome.8, [5])
  }

  func testCompletionRingBackpressureRetainsOldestFirstOrder() {
    // The valid minimum ring has 64 entries. Depth 65 therefore creates real
    // completion backpressure after the driver consumes the request ring in
    // two turns; the 65th finish must be retained rather than dropped.
    let outcome = withDataRing { mapping, _ in
      withSlots(65) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        for id: UInt64 in 1...64 {
          XCTAssertEqual(kernelRequests.push(flush(id).record()), .transferred(notifyPeer: false))
        }
        var tokens: [UInt32] = []
        _ = driver.drain(requestBudget: 64, completionBudget: 0) { _, token in
          tokens.append(token)
          return .accepted
        }
        XCTAssertEqual(kernelRequests.push(flush(65).record()), .transferred(notifyPeer: false))
        _ = driver.drain(requestBudget: 1, completionBudget: 0) { _, token in
          tokens.append(token)
          return .accepted
        }
        XCTAssertEqual(tokens.count, 65)
        XCTAssertTrue(driver.finish(token: tokens[1], status: .ok))
        XCTAssertTrue(driver.finish(token: tokens[0], status: .ok))
        for index in 2..<65 { XCTAssertTrue(driver.finish(token: tokens[index], status: .ok)) }
        let first = driver.publishCompletions(budget: 100)
        var wireIDs: [UInt64] = []
        while let completion = popCompletion(&kernelCompletions) { wireIDs.append(completion.id) }
        let retained = driver.retainedCompletionCount
        let second = driver.publishCompletions(budget: 8)
        let last = popCompletion(&kernelCompletions)
        return (first.completions, first.stop, retained, wireIDs, second.completions, last?.id)
      }
    }
    XCTAssertEqual(outcome.0, 64)
    XCTAssertEqual(outcome.1, .completionCapacity)
    XCTAssertEqual(outcome.2, 1)
    XCTAssertEqual(outcome.3.count, 64)
    XCTAssertEqual(Array(outcome.3.prefix(2)), [2, 1])
    XCTAssertFalse(outcome.3.contains(65))
    XCTAssertEqual(outcome.4, 1)
    XCTAssertEqual(outcome.5, 65)
  }

  func testMalformedStaleAndWrongQueueRequestsNeverOccupySlots() {
    let outcome = withDataRing { mapping, _ in
      withSlots(2) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertEqual(
          kernelRequests.push(flush(40, epoch: epoch + 1).record()), .transferred(notifyPeer: false))
        XCTAssertEqual(
          kernelRequests.push(flush(41, queue: queue + 1).record()), .transferred(notifyPeer: false))
        var reserved = flush(42).record()
        reserved.words[15] = 1
        XCTAssertEqual(kernelRequests.push(reserved), .transferred(notifyPeer: false))
        var started = 0
        let drain = driver.drain(requestBudget: 8, completionBudget: 8) { _, _ in
          started += 1
          return .accepted
        }
        var raw = RingRecord()
        let completionPop = kernelCompletions.pop(into: &raw)
        return (drain, started, driver.occupiedCount, completionPop)
      }
    }
    XCTAssertEqual(outcome.0.requests, 3)
    XCTAssertEqual(outcome.0.malformed, 3)
    XCTAssertEqual(outcome.0.served, 0)
    XCTAssertEqual(outcome.1, 0)
    XCTAssertEqual(outcome.2, 0)
    XCTAssertEqual(outcome.3, .wait)
  }

  func testMalformedRequestIsConsumedWhileSlotsAreFullAndValidHeadIsHeld() {
    let outcome = withDataRing { mapping, _ in
      withSlots(1) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertEqual(kernelRequests.push(flush(60).record()), .transferred(notifyPeer: false))
        var malformedRecord = flush(61).record()
        malformedRecord.words[15] = 1
        XCTAssertEqual(kernelRequests.push(malformedRecord), .transferred(notifyPeer: false))
        XCTAssertEqual(kernelRequests.push(flush(62).record()), .transferred(notifyPeer: false))

        var started: [UInt64] = []
        let first = driver.drain(requestBudget: 8, completionBudget: 0) { request, _ in
          started.append(request.id)
          return .accepted
        }
        let heldAfterFullSlots = driver.hasUnadmittedRequest
        XCTAssertTrue(driver.finish(token: 0, status: .ok))
        _ = driver.publishCompletions(budget: 1)
        _ = popCompletion(&kernelCompletions)
        let second = driver.drain(requestBudget: 1, completionBudget: 1) { request, _ in
          started.append(request.id)
          return .accepted
        }
        return (first, heldAfterFullSlots, second, driver.hasUnadmittedRequest, started)
      }
    }
    XCTAssertEqual(outcome.0.requests, 3)
    XCTAssertEqual(outcome.0.malformed, 1)
    XCTAssertEqual(outcome.0.served, 1)
    XCTAssertEqual(outcome.0.stop, .slotCapacity)
    XCTAssertTrue(outcome.1)
    XCTAssertEqual(outcome.2.requests, 0)
    XCTAssertEqual(outcome.2.served, 1)
    XCTAssertFalse(outcome.3)
    XCTAssertEqual(outcome.4, [60, 62])
  }

  func testHeldRingHeadDoesNotStartMediaWithoutARequestBudget() {
    let outcome = withDataRing { mapping, _ in
      withSlots(1) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertEqual(kernelRequests.push(flush(70).record()), .transferred(notifyPeer: false))
        XCTAssertEqual(kernelRequests.push(flush(71).record()), .transferred(notifyPeer: false))
        var started: [UInt64] = []
        _ = driver.drain(requestBudget: 2, completionBudget: 0) { request, _ in
          started.append(request.id)
          return .accepted
        }
        XCTAssertTrue(driver.finish(token: 0, status: .ok))
        _ = driver.publishCompletions(budget: 1)
        _ = popCompletion(&kernelCompletions)
        let zero = driver.drain(requestBudget: 0, completionBudget: 1) { request, _ in
          started.append(request.id)
          return .accepted
        }
        let stillHeld = driver.hasUnadmittedRequest
        let admitted = driver.drain(requestBudget: 1, completionBudget: 0) { request, _ in
          started.append(request.id)
          return .accepted
        }
        return (zero, stillHeld, admitted, started)
      }
    }
    XCTAssertEqual(outcome.0.served, 0)
    XCTAssertTrue(outcome.1)
    XCTAssertEqual(outcome.2.served, 1)
    XCTAssertEqual(outcome.3, [70, 71])
  }

  func testHeldRingHeadIsAdmittedBeforeLaterRingRecords() {
    let outcome = withDataRing { mapping, _ in
      withSlots(1) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertEqual(kernelRequests.push(flush(80).record()), .transferred(notifyPeer: false))
        XCTAssertEqual(kernelRequests.push(flush(81).record()), .transferred(notifyPeer: false))
        var started: [UInt64] = []
        _ = driver.drain(requestBudget: 2, completionBudget: 0) { request, _ in
          started.append(request.id)
          return .accepted
        }
        XCTAssertEqual(kernelRequests.push(flush(82).record()), .transferred(notifyPeer: false))

        XCTAssertTrue(driver.finish(token: 0, status: .ok))
        _ = driver.publishCompletions(budget: 1)
        _ = popCompletion(&kernelCompletions)
        let firstFree = driver.drain(requestBudget: 8, completionBudget: 0) { request, _ in
          started.append(request.id)
          return .accepted
        }
        let heldAfterFirstFree = driver.hasUnadmittedRequest
        XCTAssertTrue(driver.finish(token: 0, status: .ok))
        _ = driver.publishCompletions(budget: 1)
        _ = popCompletion(&kernelCompletions)
        _ = driver.drain(requestBudget: 1, completionBudget: 0) { request, _ in
          started.append(request.id)
          return .accepted
        }
        return (firstFree, heldAfterFirstFree, started)
      }
    }
    XCTAssertEqual(outcome.0.served, 1)
    XCTAssertTrue(outcome.1)
    XCTAssertEqual(outcome.2, [80, 81, 82])
  }

  func testZeroBudgetTouchesNothingAndCorruptedPeerCursorIsTerminal() {
    let outcome = withDataRing { mapping, memory in
      withSlots(2) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        XCTAssertEqual(kernelRequests.push(flush(50).record()), .transferred(notifyPeer: false))
        var starts = 0
        let zero = driver.drain(requestBudget: 0, completionBudget: 0) { _, _ in
          starts += 1
          return .accepted
        }
        let words = memory.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
        words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
        let first = driver.drain(requestBudget: 1, completionBudget: 1) { _, _ in
          starts += 1
          return .accepted
        }
        let second = driver.drain(requestBudget: 1, completionBudget: 1) { _, _ in
          starts += 1
          return .accepted
        }
        let publishAfterFault = driver.publishCompletions(budget: 1)
        return (zero, first, second, publishAfterFault.stop, starts, driver.isFailed)
      }
    }
    XCTAssertEqual(outcome.0.stop, .budget)
    XCTAssertEqual(outcome.1.stop, .endpointFault(.request, .invalidPeer))
    XCTAssertEqual(outcome.2, outcome.1)
    XCTAssertEqual(outcome.3, .endpointFault(.request, .invalidPeer))
    XCTAssertEqual(outcome.4, 0)
    XCTAssertTrue(outcome.5)
  }

  func testSchedulerRingParityCompletesDeferredFlushExactlyOnce() {
    let outcome = withDataRing { mapping, _ in
      withSlots(4) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: 1, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        let slab = BlockTestSlotSlab(count: 4)
        let limits = BlockLimits(
          capacity: 64, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
          discard: false, zero: false, readOnly: false)!
        var scheduler = BlockQueue(
          limits: limits, queueCount: 4, pendingLimit: 4, depth: 4, slots: slab.slots)!
        let id = scheduler.enqueue(
          BlockCommand(op: .flush, lba: 0, blocks: 0, qos: .interactive, queue: queue))
        XCTAssertNotEqual(id, 0)
        _ = scheduler.publish(
          queue: queue,
          payload: { _, _ in BlockPayload() },
          ring: &kernelRequests)
        var token: UInt32 = .max
        let drain = driver.drain(requestBudget: 1, completionBudget: 1) { _, t in
          token = t
          return .accepted
        }
        // No completion yet: the scheduler must not finish the operation.
        var raw = RingRecord()
        let prematurePop = kernelCompletions.pop(into: &raw)
        XCTAssertTrue(driver.finish(token: token, status: .ok))
        _ = driver.publishCompletions(budget: 1)
        guard case .transferred = kernelCompletions.pop(into: &raw)
        else { fatalError("driver did not publish its deferred completion") }
        var replies: [(UInt64, BlockStatus)] = []
        let finished = scheduler.finish(queue: queue, record: raw) { replyID, status in
          replies.append((replyID, status))
        }
        return (id, drain, prematurePop, finished, replies)
      }
    }
    XCTAssertEqual(outcome.1.served, 1)
    XCTAssertEqual(outcome.1.completions, 0)
    XCTAssertEqual(outcome.2, .wait)
    XCTAssertTrue(outcome.3)
    XCTAssertEqual(outcome.4.count, 1)
    XCTAssertEqual(outcome.4.first?.0, outcome.0)
    XCTAssertEqual(outcome.4.first?.1, .ok)
  }

  func testBoundedAsyncDrainCostDoesNotScanPriorOperationHistory() {
    let outcome = withDataRing { mapping, _ in
      withSlots(8) { slots in
        guard var kernelRequests = mapping.endpoint(completion: false, producer: true),
          var kernelCompletions = mapping.endpoint(completion: true, producer: false),
          var driver = BlockDriverAsyncRingPair(
            queue: queue, epoch: epoch, mapping: mapping, slots: slots)
        else { fatalError("fresh async ring did not attach") }
        var nextId: UInt64 = 1
        var failures = 0

        func serviceBatch() -> UInt64 {
          for _ in 0..<8 {
            if kernelRequests.push(flush(nextId).record()) != .transferred(notifyPeer: false) {
              failures += 1
            }
            nextId += 1
          }
          var tokens: [UInt32] = []
          let start = asyncRingMonotonicNanoseconds()
          let drain = driver.drain(requestBudget: 8, completionBudget: 8) { _, token in
            tokens.append(token)
            return .accepted
          }
          for token in tokens {
            if !driver.finish(token: token, status: .ok) { failures += 1 }
          }
          let published = driver.publishCompletions(budget: 8)
          let elapsed = asyncRingMonotonicNanoseconds() - start
          if drain.requests != 8 || published.completions != 8 { failures += 1 }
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
        // endpoints and slot slab. A history-scanning implementation grows here
        // although every batch remains bounded at eight operations.
        for _ in 0..<128 { _ = serviceBatch() }
        let late = bestBatch()
        return (early, late, failures)
      }
    }
    print("async driver drain times for 8 operations early/late: \(outcome.0)/\(outcome.1) ns")
    XCTAssertEqual(outcome.2, 0)
    XCTAssertLessThan(Double(outcome.1) / Double(max(1, outcome.0)), 8)
  }
}
