import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSyncAdvanced

/// Host pinning owner for the two edge queues adopted by one bounded queue.
/// The reference object only keeps fixed storage alive; all synchronization
/// state transitions belong to the noncopyable primitive.
private final class BoundedWordQueueFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelBoundedWordQueueState>
  let values: UnsafeMutableBufferPointer<UInt64>
  let producerValues: UnsafeMutableBufferPointer<UInt64>
  let producerPublications: UnsafeMutableBufferPointer<UInt8>
  let consumerPublications: UnsafeMutableBufferPointer<UInt8>
  let producerSleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let producerHead: UnsafeMutablePointer<Int>
  let producerTail: UnsafeMutablePointer<Int>
  let consumerSleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let consumerHead: UnsafeMutablePointer<Int>
  let consumerTail: UnsafeMutablePointer<Int>
  let queue: KernelBoundedWordQueue

  init?(
    capacity: Int,
    producerWaiters: Int = 8,
    consumerWaiters: Int = 8,
    producerValueSlots: Int? = nil,
    producerPublicationSlots: Int? = nil,
    consumerPublicationSlots: Int? = nil
  ) {
    let state = UnsafeMutablePointer<KernelBoundedWordQueueState>.allocate(capacity: 1)
    let values = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
    let producerSlots = producerValueSlots ?? producerWaiters
    let producerValues = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: producerSlots)
    let producerPublications = UnsafeMutableBufferPointer<UInt8>.allocate(
      capacity: producerPublicationSlots ?? producerWaiters)
    let consumerPublications = UnsafeMutableBufferPointer<UInt8>.allocate(
      capacity: consumerPublicationSlots ?? consumerWaiters)
    let producerSleepers = UnsafeMutableBufferPointer<EdgeWaitSleeper>.allocate(
      capacity: producerWaiters)
    let producerHead = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let producerTail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let consumerSleepers = UnsafeMutableBufferPointer<EdgeWaitSleeper>.allocate(
      capacity: consumerWaiters)
    let consumerHead = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let consumerTail = UnsafeMutablePointer<Int>.allocate(capacity: 1)

    state.initialize(to: KernelBoundedWordQueueState())
    values.initialize(repeating: 0)
    producerValues.initialize(repeating: 0)
    producerPublications.initialize(repeating: 0)
    consumerPublications.initialize(repeating: 0)
    if let base = producerSleepers.baseAddress {
      for index in 0..<producerWaiters {
        base.advanced(by: index).initialize(to: EdgeWaitSleeper())
      }
    }
    if let base = consumerSleepers.baseAddress {
      for index in 0..<consumerWaiters {
        base.advanced(by: index).initialize(to: EdgeWaitSleeper())
      }
    }
    producerHead.initialize(to: -1)
    producerTail.initialize(to: -1)
    consumerHead.initialize(to: -1)
    consumerTail.initialize(to: -1)

    func releaseStorage() {
      state.deinitialize(count: 1)
      state.deallocate()
      values.deinitialize()
      values.deallocate()
      producerValues.deinitialize()
      producerValues.deallocate()
      producerPublications.deinitialize()
      producerPublications.deallocate()
      consumerPublications.deinitialize()
      consumerPublications.deallocate()
      if let base = producerSleepers.baseAddress {
        for index in 0..<producerWaiters { base.advanced(by: index).deinitialize(count: 1) }
      }
      producerSleepers.deallocate()
      if let base = consumerSleepers.baseAddress {
        for index in 0..<consumerWaiters { base.advanced(by: index).deinitialize(count: 1) }
      }
      consumerSleepers.deallocate()
      producerHead.deinitialize(count: 1)
      producerHead.deallocate()
      producerTail.deinitialize(count: 1)
      producerTail.deallocate()
      consumerHead.deinitialize(count: 1)
      consumerHead.deallocate()
      consumerTail.deinitialize(count: 1)
      consumerTail.deallocate()
    }

    guard let producerQueue = KernelEdgeWaitQueue(
      sleepers: producerSleepers, head: producerHead, tail: producerTail),
      let consumerQueue = KernelEdgeWaitQueue(
        sleepers: consumerSleepers, head: consumerHead, tail: consumerTail),
      let queue = KernelBoundedWordQueue(
        state: state,
        values: values,
        producerValues: producerValues,
        producerPublications: producerPublications,
        consumerPublications: consumerPublications,
        producerQueue: consume producerQueue,
        consumerQueue: consume consumerQueue)
    else {
      releaseStorage()
      return nil
    }

    self.state = state
    self.values = values
    self.producerValues = producerValues
    self.producerPublications = producerPublications
    self.consumerPublications = consumerPublications
    self.producerSleepers = producerSleepers
    self.producerHead = producerHead
    self.producerTail = producerTail
    self.consumerSleepers = consumerSleepers
    self.consumerHead = consumerHead
    self.consumerTail = consumerTail
    self.queue = queue
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    values.deinitialize()
    values.deallocate()
    producerValues.deinitialize()
    producerValues.deallocate()
    producerPublications.deinitialize()
    producerPublications.deallocate()
    consumerPublications.deinitialize()
    consumerPublications.deallocate()
    if let base = producerSleepers.baseAddress {
      for index in producerSleepers.indices { base.advanced(by: index).deinitialize(count: 1) }
    }
    producerSleepers.deallocate()
    if let base = consumerSleepers.baseAddress {
      for index in consumerSleepers.indices { base.advanced(by: index).deinitialize(count: 1) }
    }
    consumerSleepers.deallocate()
    producerHead.deinitialize(count: 1)
    producerHead.deallocate()
    producerTail.deinitialize(count: 1)
    producerTail.deallocate()
    consumerHead.deinitialize(count: 1)
    consumerHead.deallocate()
    consumerTail.deinitialize(count: 1)
    consumerTail.deallocate()
  }
}

private final class BoundedQueueMachine: EdgeWaitBlockingMachine, @unchecked Sendable {
  var wakes: [EdgeWake] = []
  var parks: [EdgeWaitTicket] = []
  var parkEnds: [BlockingParkEnd] = []
  var onPark: ((BoundedQueueMachine, EdgeWaitTicket) -> BlockingParkEnd)?

  func parkEdgeWait(_ ticket: EdgeWaitTicket, deadline: UInt64) -> BlockingParkEnd {
    parks.append(ticket)
    if let onPark { return onPark(self, ticket) }
    return parkEnds.isEmpty ? .woken : parkEnds.removeFirst()
  }

  func wakeEdgeWait(_ wake: EdgeWake) {
    wakes.append(wake)
  }
}

private final class BoundedWordResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Value?

  func store(_ value: Value) {
    lock.lock()
    result = value
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return result
  }
}

/// Exactly-once evidence recorder for concurrent bounded-queue turnover.
private final class BoundedWordRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var counts: [Int]
  private(set) var invalid = 0

  init(expectedValues: Int) {
    counts = Array(repeating: 0, count: expectedValues)
  }

  func record(_ value: UInt64) {
    lock.lock()
    if value < UInt64(counts.count) {
      counts[Int(value)] += 1
    } else {
      invalid += 1
    }
    lock.unlock()
  }

  var observedCount: Int {
    lock.lock()
    let value = counts.reduce(0, +) + invalid
    lock.unlock()
    return value
  }

  func validateExactlyOnce(expectedValues: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return invalid == 0 && counts.count == expectedValues && counts.allSatisfy { $0 == 1 }
  }
}

private struct ScopedWordFailure: Error {}

final class BoundedWordQueueTests: XCTestCase {
  private func enqueuedTicket(
    _ result: BoundedWordEnqueueResult
  ) -> BoundedWordQueueTicket? {
    if case .queued(let ticket) = result { return ticket }
    return nil
  }

  private func dequeuedTicket(
    _ result: BoundedWordDequeueResult
  ) -> BoundedWordQueueTicket? {
    if case .queued(let ticket) = result { return ticket }
    return nil
  }

  func testStorageShapeValidationAndInvalidIdentity() throws {
    XCTAssertNil(BoundedWordQueueFixture(capacity: 0))
    XCTAssertNil(
      BoundedWordQueueFixture(
        capacity: 2, producerWaiters: 2, producerValueSlots: 1))
    XCTAssertNil(
      BoundedWordQueueFixture(
        capacity: 2, producerWaiters: 2, producerPublicationSlots: 1))
    XCTAssertNil(
      BoundedWordQueueFixture(
        capacity: 2, consumerWaiters: 2, consumerPublicationSlots: 1))
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 0, context: 1), .invalid)
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 0), .invalid)
    XCTAssertEqual(fixture.queue.dequeue(thread: 0, context: 1), .invalid)
    XCTAssertEqual(fixture.queue.dequeue(thread: 1, context: 0), .invalid)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  func testCircularFifoWrapAndFullEmptyAreNonDestructive() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
    XCTAssertEqual(fixture.queue.enqueue(10, thread: 1, context: 10), .stored)
    XCTAssertEqual(fixture.queue.enqueue(11, thread: 1, context: 10), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(12), .full)
    XCTAssertEqual(
      fixture.queue.snapshot(),
      KernelBoundedWordQueueSnapshot(
        capacity: 2, occupancy: 2, queuedProducers: 0, queuedConsumers: 0))

    XCTAssertEqual(fixture.queue.tryDequeue(), .value(10))
    XCTAssertEqual(fixture.queue.enqueue(12, thread: 1, context: 10), .stored)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(11))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(12))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  func testQueuedConsumerReceivesDirectFrozenWordAndMustConsumeWake() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    guard case .queued(let ticket) = fixture.queue.dequeue(thread: 7, context: 70) else {
      return XCTFail("consumer did not queue behind empty queue")
    }
    XCTAssertEqual(fixture.queue.snapshot().queuedConsumers, 1)

    var wakes: [EdgeWake] = []
    XCTAssertEqual(
      fixture.queue.enqueue(0xCAFE, thread: 1, context: 10) { wakes.append($0) },
      .transferred)
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(wakes[0].thread, 7)
    XCTAssertEqual(wakes[0].context, 70)
    XCTAssertEqual(wakes[0].snapshot, 0xCAFE)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
    XCTAssertEqual(fixture.queue.snapshot().queuedConsumers, 0)
    XCTAssertEqual(fixture.queue.wakeEvidence(ticket), .transferred(0xCAFE))

    XCTAssertEqual(fixture.queue.finish(ticket, as: .timeout), .alreadyWoken(.transferred(0xCAFE)))
    XCTAssertEqual(fixture.queue.consumeWake(ticket), .consumed(.transferred(0xCAFE)))
    XCTAssertEqual(fixture.queue.consumeWake(ticket), .alreadyConsumed)
    XCTAssertNil(fixture.queue.wakeEvidence(ticket))
  }

  func testZeroAndMaximumWordsSurviveDirectHandoffAsTypedEvidence() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    guard case .queued(let zeroTicket) = fixture.queue.dequeue(thread: 8, context: 80) else {
      return XCTFail("consumer did not queue")
    }
    XCTAssertEqual(fixture.queue.enqueue(0, thread: 1, context: 10), .transferred)
    XCTAssertEqual(fixture.queue.consumeWake(zeroTicket), .consumed(.transferred(0)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)

    guard case .queued(let maximumTicket) = fixture.queue.dequeue(thread: 8, context: 80) else {
      return XCTFail("consumer did not requeue after consuming the zero wake")
    }
    XCTAssertEqual(fixture.queue.enqueue(.max, thread: 1, context: 10), .transferred)
    XCTAssertEqual(
      fixture.queue.wakeEvidence(maximumTicket), .transferred(.max))
    XCTAssertEqual(
      fixture.queue.consumeWake(maximumTicket), .consumed(.transferred(.max)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  func testQueuedProducerValueTransfersIntoFreedPositionBeforeWake() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
    XCTAssertEqual(fixture.queue.enqueue(2, thread: 1, context: 10), .stored)
    guard case .queued(let producer) = fixture.queue.enqueue(
      99, thread: 9, context: 90)
    else { return XCTFail("producer did not queue behind full storage") }
    XCTAssertEqual(fixture.queue.snapshot().queuedProducers, 1)

    var wakes: [EdgeWake] = []
    XCTAssertEqual(fixture.queue.tryDequeue { wakes.append($0) }, .value(1))
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(wakes[0].thread, 9)
    XCTAssertEqual(wakes[0].context, 90)

    // The grant is not merely permission to retry: the retained producer word
    // already occupies circular storage, so occupancy remains two after one
    // removal from a full capacity-two queue.
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 2)
    XCTAssertEqual(fixture.queue.snapshot().queuedProducers, 0)
    XCTAssertEqual(fixture.queue.consumeWake(producer), .consumed(.transferred(2)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(2))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(99))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  func testProducerTransfersPreserveFifoOrder() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
    var tickets: [BoundedWordQueueTicket] = []
    for index in 0..<2 {
      let value = UInt64(10 + index)
      guard case .queued(let ticket) = fixture.queue.enqueue(
        value, thread: UInt64(20 + index), context: UInt64(200 + index))
      else { return XCTFail("producer \(index) did not queue") }
      tickets.append(ticket)
    }

    var wakeOrder: [UInt64] = []
    XCTAssertEqual(fixture.queue.tryDequeue { wakeOrder.append($0.thread) }, .value(1))
    XCTAssertEqual(fixture.queue.consumeWake(tickets[0]), .consumed(.transferred(1)))
    XCTAssertEqual(fixture.queue.tryDequeue { wakeOrder.append($0.thread) }, .value(10))
    XCTAssertEqual(fixture.queue.consumeWake(tickets[1]), .consumed(.transferred(1)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(11))
    XCTAssertEqual(wakeOrder, [20, 21])
  }

  func testProducerCancellationBeforeGrantDiscardsOnlyThatRetainedWord() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
    guard case .queued(let cancelled) = fixture.queue.enqueue(
      99, thread: 2, context: 20)
    else { return XCTFail("first producer did not queue") }
    guard case .queued(let surviving) = fixture.queue.enqueue(
      77, thread: 3, context: 30)
    else { return XCTFail("second producer did not queue") }

    XCTAssertEqual(fixture.queue.finish(cancelled, as: .cancelled), .ended)
    var wakes: [EdgeWake] = []
    XCTAssertEqual(fixture.queue.tryDequeue { wakes.append($0) }, .value(1))
    XCTAssertEqual(wakes.map(\.thread), [3])
    XCTAssertEqual(fixture.queue.consumeWake(surviving), .consumed(.transferred(1)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(77))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  func testProducerGrantWinsBeforeLateTimeout() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
    guard case .queued(let producer) = fixture.queue.enqueue(
      55, thread: 5, context: 50)
    else { return XCTFail("producer did not queue") }

    XCTAssertEqual(fixture.queue.tryDequeue(), .value(1))
    XCTAssertEqual(fixture.queue.finish(producer, as: .timeout), .alreadyWoken(.transferred(1)))
    XCTAssertEqual(fixture.queue.consumeWake(producer), .consumed(.transferred(1)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(55))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  func testConsumerCancellationBeforePublicationDoesNotStealLaterWord() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    guard case .queued(let ticket) = fixture.queue.dequeue(thread: 4, context: 40) else {
      return XCTFail("consumer did not queue")
    }
    XCTAssertEqual(fixture.queue.finish(ticket, as: .cancelled), .ended)

    var wakes: [EdgeWake] = []
    XCTAssertEqual(
      fixture.queue.enqueue(33, thread: 1, context: 10) { wakes.append($0) },
      .stored)
    XCTAssertTrue(wakes.isEmpty)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(33))
  }

  func testUnconsumedConsumerWakeRetainsFixedWaitingStorage() throws {
    let fixture = try XCTUnwrap(
      BoundedWordQueueFixture(capacity: 1, consumerWaiters: 1))
    guard case .queued(let first) = fixture.queue.dequeue(thread: 1, context: 10) else {
      return XCTFail("consumer did not queue")
    }
    XCTAssertEqual(fixture.queue.enqueue(42, thread: 2, context: 20), .transferred)

    XCTAssertEqual(
      fixture.queue.dequeue(thread: 3, context: 30), .waitStorageFull)
    XCTAssertEqual(fixture.queue.consumeWake(first), .consumed(.transferred(42)))
    guard case .queued(let second) = fixture.queue.dequeue(thread: 3, context: 30) else {
      return XCTFail("consumed fixed slot did not become reusable")
    }
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(fixture.queue.finish(second, as: .timeout), .ended)
  }

  func testCloseEmptyIsTerminalIdempotentAndNonDestructive() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(
      fixture.queue.close(),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 0, closedProducers: 0, closedConsumers: 0)))
    XCTAssertEqual(fixture.queue.close(), .alreadyClosed)
    XCTAssertTrue(fixture.queue.snapshot().closed)
    XCTAssertEqual(fixture.queue.tryEnqueue(1), .closed)
    XCTAssertEqual(
      fixture.queue.enqueue(1, thread: 1, context: 10), .closed)
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
    XCTAssertEqual(fixture.queue.dequeue(thread: 2, context: 20), .closed)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  func testClosePreservesBufferedWordsForExactDrain() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.enqueue(10, thread: 1, context: 10), .stored)
    XCTAssertEqual(fixture.queue.enqueue(11, thread: 1, context: 10), .stored)

    XCTAssertEqual(
      fixture.queue.close(),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 2, closedProducers: 0, closedConsumers: 0)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(10))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(11))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  func testCloseTerminatesQueuedProducersWithoutPublishingTheirWords() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
    var tickets: [BoundedWordQueueTicket] = []
    for index in 0..<2 {
      guard case .queued(let ticket) = fixture.queue.enqueue(
        UInt64(10 + index), thread: UInt64(2 + index), context: UInt64(20 + index))
      else { return XCTFail("producer \(index) did not queue") }
      tickets.append(ticket)
    }

    var wakes: [EdgeWake] = []
    XCTAssertEqual(
      fixture.queue.close { wakes.append($0) },
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 1, closedProducers: 2, closedConsumers: 0)))
    XCTAssertEqual(wakes.map(\.thread), [2, 3])
    XCTAssertEqual(fixture.queue.snapshot().queuedProducers, 0)
    XCTAssertEqual(
      fixture.queue.finish(tickets[0], as: .timeout),
      .alreadyWoken(.closed))
    XCTAssertEqual(fixture.queue.consumeWake(tickets[0]), .consumed(.closed))
    XCTAssertEqual(fixture.queue.consumeWake(tickets[1]), .consumed(.closed))

    XCTAssertEqual(fixture.queue.tryDequeue(), .value(1))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  func testCloseTerminatesQueuedConsumersInFifoOrderWithTypedEvidence() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var tickets: [BoundedWordQueueTicket] = []
    for index in 0..<2 {
      guard case .queued(let ticket) = fixture.queue.dequeue(
        thread: UInt64(4 + index), context: UInt64(40 + index))
      else { return XCTFail("consumer \(index) did not queue") }
      tickets.append(ticket)
    }

    var wakes: [EdgeWake] = []
    XCTAssertEqual(
      fixture.queue.close { wakes.append($0) },
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 0, closedProducers: 0, closedConsumers: 2)))
    XCTAssertEqual(wakes.map(\.thread), [4, 5])
    XCTAssertEqual(fixture.queue.wakeEvidence(tickets[0]), .closed)
    XCTAssertEqual(
      fixture.queue.finish(tickets[0], as: .timeout),
      .alreadyWoken(.closed))
    XCTAssertEqual(fixture.queue.consumeWake(tickets[0]), .consumed(.closed))
    XCTAssertEqual(fixture.queue.consumeWake(tickets[1]), .consumed(.closed))
    XCTAssertEqual(fixture.queue.dequeue(thread: 6, context: 60), .closed)
  }

  func testCloseDoesNotRevokeProducerTransferThatWonFirst() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
    guard case .queued(let producer) = fixture.queue.enqueue(
      99, thread: 2, context: 20)
    else { return XCTFail("producer did not queue") }

    XCTAssertEqual(fixture.queue.tryDequeue(), .value(1))
    XCTAssertEqual(
      fixture.queue.close(),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 1, closedProducers: 0, closedConsumers: 0)))
    XCTAssertEqual(
      fixture.queue.finish(producer, as: .timeout),
      .alreadyWoken(.transferred(1)))
    XCTAssertEqual(fixture.queue.consumeWake(producer), .consumed(.transferred(1)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(99))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  func testCloseDoesNotOverwriteDirectConsumerTransferThatWonFirst() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    guard case .queued(let consumer) = fixture.queue.dequeue(thread: 4, context: 40) else {
      return XCTFail("consumer did not queue")
    }
    var transferWakes: [EdgeWake] = []
    XCTAssertEqual(
      fixture.queue.enqueue(77, thread: 1, context: 10) { transferWakes.append($0) },
      .transferred)
    XCTAssertEqual(transferWakes.count, 1)
    XCTAssertEqual(
      fixture.queue.close(),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 0, closedProducers: 0, closedConsumers: 0)))
    XCTAssertEqual(
      fixture.queue.finish(consumer, as: .cancelled),
      .alreadyWoken(.transferred(77)))
    XCTAssertEqual(fixture.queue.consumeWake(consumer), .consumed(.transferred(77)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  func testBlockingProducerCloseWinningBeforeTimeoutIsClosedNotTimeout() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(7, thread: 1, context: 10), .stored)
    var machine = BoundedQueueMachine()
    machine.onPark = { machine, _ in
      _ = fixture.queue.close { wake in machine.wakeEdgeWait(wake) }
      return .timeout
    }

    XCTAssertEqual(
      fixture.queue.enqueueBlocking(
        99, thread: 2, context: 20, deadline: 30, machine: &machine),
      .closed)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(7))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  func testBlockingConsumerCloseWinningBeforeTimeoutIsClosedNotTimeout() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var machine = BoundedQueueMachine()
    machine.onPark = { machine, _ in
      _ = fixture.queue.close { wake in machine.wakeEdgeWait(wake) }
      return .timeout
    }

    XCTAssertEqual(
      fixture.queue.dequeueBlocking(
        thread: 2, context: 20, deadline: 30, machine: &machine),
      .closed)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  func testBlockingOperationsAfterCloseReturnTerminalEvidenceWithoutParking() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(
      fixture.queue.close(),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 0, closedProducers: 0, closedConsumers: 0)))
    var machine = BoundedQueueMachine()
    XCTAssertEqual(
      fixture.queue.enqueueBlocking(
        4, thread: 1, context: 10, deadline: 30, machine: &machine),
      .closed)
    XCTAssertEqual(
      fixture.queue.dequeueBlocking(
        thread: 2, context: 20, deadline: 30, machine: &machine),
      .closed)
    XCTAssertEqual(machine.parks.count, 0)
    XCTAssertEqual(machine.wakes.count, 0)
  }

  func testCloseInterruptsMasksExactlyTheClosePublicationEdge() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    guard case .queued(let consumer) = fixture.queue.dequeue(thread: 4, context: 40) else {
      return XCTFail("consumer did not queue")
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }
    var wakes: [EdgeWake] = []
    XCTAssertEqual(
      fixture.queue.closeInterrupts(
        ready: { wakes.append($0) }, mask: mask, restore: restore),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 0, closedProducers: 0, closedConsumers: 1)))
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(
      fixture.queue.consumeWakeInterrupts(consumer, mask: mask, restore: restore),
      .consumed(.closed))
    XCTAssertEqual(events, ["mask", "restore:91", "mask", "restore:91"])
  }

  func testBlockingConsumerTimeoutAndGrantBeforeTimeoutRace() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var machine = BoundedQueueMachine()
    machine.parkEnds = [.timeout]
    XCTAssertEqual(
      fixture.queue.dequeueBlocking(
        thread: 1, context: 10, deadline: 12, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(fixture.queue.snapshot().queuedConsumers, 0)

    machine.onPark = { machine, _ in
      _ = fixture.queue.tryEnqueue(88) { wake in machine.wakeEdgeWait(wake) }
      return .timeout
    }
    XCTAssertEqual(
      fixture.queue.dequeueBlocking(
        thread: 2, context: 20, deadline: 12, machine: &machine),
      .value(88))
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  func testBlockingProducerGrantDoesNotRequireRetryOrOvertakingRace() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(7, thread: 1, context: 10), .stored)
    var machine = BoundedQueueMachine()
    machine.onPark = { machine, _ in
      _ = fixture.queue.tryDequeue { wake in machine.wakeEdgeWait(wake) }
      return .timeout
    }

    XCTAssertEqual(
      fixture.queue.enqueueBlocking(
        99, thread: 2, context: 20, deadline: 30, machine: &machine),
      .enqueued)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(99))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  func testBlockingInterruptFormParksOutsideArchitectureMask() throws {
    final class Probe: @unchecked Sendable {
      var events: [String] = []
    }
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    let probe = Probe()
    func mask() -> UInt64 {
      probe.events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      probe.events.append("restore:\(token)")
    }
    var machine = BoundedQueueMachine()
    machine.onPark = { _, _ in
      probe.events.append(
        probe.events.last == "restore:91" ? "park-unmasked" : "park-masked")
      return .timeout
    }

    XCTAssertEqual(
      fixture.queue.dequeueBlockingInterrupts(
        thread: 1, context: 10, deadline: 12,
        machine: &machine, mask: mask, restore: restore),
      .timeout)
    XCTAssertTrue(probe.events.contains("park-unmasked"))
    XCTAssertFalse(probe.events.contains("park-masked"))
    XCTAssertEqual(probe.events.first, "mask")
    XCTAssertEqual(probe.events.last, "restore:91")
    XCTAssertEqual(fixture.queue.snapshot().queuedConsumers, 0)
  }

  func testInterruptFormsMaskExactlyAccountingEdges() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.queue.enqueueInterrupts(
        1, thread: 1, context: 10, mask: mask, restore: restore),
      .stored)
    guard case .queued(let producer) = fixture.queue.enqueueInterrupts(
      2, thread: 2, context: 20, mask: mask, restore: restore)
    else { return XCTFail("producer did not queue") }
    XCTAssertEqual(
      fixture.queue.tryDequeueInterrupts(mask: mask, restore: restore),
      .value(1))
    XCTAssertEqual(
      fixture.queue.finishInterrupts(
        producer, as: .timeout, mask: mask, restore: restore),
      .alreadyWoken(.transferred(1)))
    XCTAssertEqual(
      fixture.queue.consumeWakeInterrupts(producer, mask: mask, restore: restore),
      .consumed(.transferred(1)))
    XCTAssertEqual(
      fixture.queue.snapshotInterrupts(mask: mask, restore: restore).occupancy,
      1)
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
    ])
  }

  /// Deterministic hostile-operation parity with an independent accounting
  /// model. Every wake is consumed immediately here so the model's simple FIFO
  /// populations represent usable fixed slots; the separate lifecycle tests
  /// cover the deliberately retained unconsumed completions.
  func testHostileOperationParityWithIndependentAccountingModel() throws {
    let capacity = 4
    let waiterSlots = 6
    let fixture = try XCTUnwrap(
      BoundedWordQueueFixture(
        capacity: capacity,
        producerWaiters: waiterSlots,
        consumerWaiters: waiterSlots))
    var buffer: [UInt64] = []
    var modelProducers: [(id: Int, value: UInt64)] = []
    var modelConsumers: [Int] = []
    var producerTickets: [Int: (ticket: BoundedWordQueueTicket, value: UInt64)] = [:]
    var consumerTickets: [Int: BoundedWordQueueTicket] = [:]
    var nextIdentity = 1
    var nextValue: UInt64 = 1
    var sawDirectConsumerTransfer = false
    var sawProducerTransfer = false
    var sawProducerBackpressure = false
    var sawConsumerAdmission = false
    var random = UInt64(0x9E3779B97F4A7C15)

    func draw() -> UInt64 {
      random = random &* 6364136223846793005 &+ 1442695040888963407
      return random >> 11
    }

    for _ in 0..<700 {
      if draw() & 1 == 0 {
        let identity = nextIdentity
        nextIdentity += 1
        let value = nextValue
        nextValue = nextValue &+ 1
        var wakes: [EdgeWake] = []
        let result = fixture.queue.enqueue(
          value, thread: UInt64(identity), context: UInt64(identity * 100)
        ) { wakes.append($0) }

        if !modelConsumers.isEmpty {
          let consumer = modelConsumers.removeFirst()
          XCTAssertEqual(result, .transferred)
          XCTAssertEqual(wakes.count, 1)
          XCTAssertEqual(wakes[0].thread, UInt64(consumer))
          XCTAssertEqual(wakes[0].snapshot, value)
          sawDirectConsumerTransfer = true
          let ticket = try XCTUnwrap(consumerTickets.removeValue(forKey: consumer))
          XCTAssertEqual(wakes[0].ticket, ticket.wait)
          XCTAssertEqual(fixture.queue.consumeWake(ticket), .consumed(.transferred(value)))
        } else if buffer.count < capacity {
          XCTAssertEqual(result, .stored)
          XCTAssertTrue(wakes.isEmpty)
          buffer.append(value)
        } else if modelProducers.count == waiterSlots {
          XCTAssertEqual(result, .waitStorageFull)
          XCTAssertTrue(wakes.isEmpty)
          sawProducerBackpressure = true
        } else {
          guard case .queued(let ticket) = result else {
            return XCTFail("model expected producer admission to queue")
          }
          XCTAssertTrue(wakes.isEmpty)
          modelProducers.append((identity, value))
          producerTickets[identity] = (ticket, value)
        }
      } else {
        let identity = nextIdentity
        nextIdentity += 1
        var wakes: [EdgeWake] = []
        let result = fixture.queue.dequeue(
          thread: UInt64(identity), context: UInt64(identity * 100)
        ) { wakes.append($0) }

        if !buffer.isEmpty {
          let expected = buffer.removeFirst()
          XCTAssertEqual(result, .value(expected))
          if !modelProducers.isEmpty {
            let occupancyAfterRefill = buffer.count + 1
            let producer = modelProducers.removeFirst()
            buffer.append(producer.value)
            XCTAssertEqual(wakes.count, 1)
            XCTAssertEqual(wakes[0].thread, UInt64(producer.id))
            let entry = try XCTUnwrap(producerTickets.removeValue(forKey: producer.id))
            XCTAssertEqual(wakes[0].ticket, entry.ticket.wait)
            XCTAssertEqual(
              fixture.queue.consumeWake(entry.ticket),
              .consumed(.transferred(UInt64(occupancyAfterRefill))))
            sawProducerTransfer = true
          } else {
            XCTAssertTrue(wakes.isEmpty)
          }
        } else if modelConsumers.count == waiterSlots {
          XCTAssertEqual(result, .waitStorageFull)
          XCTAssertTrue(wakes.isEmpty)
        } else {
          guard case .queued(let ticket) = result else {
            return XCTFail("model expected consumer admission to queue")
          }
          XCTAssertTrue(wakes.isEmpty)
          modelConsumers.append(identity)
          consumerTickets[identity] = ticket
          sawConsumerAdmission = true
        }
      }

      let snapshot = fixture.queue.snapshot()
      XCTAssertEqual(snapshot.occupancy, buffer.count)
      XCTAssertEqual(snapshot.queuedProducers, modelProducers.count)
      XCTAssertEqual(snapshot.queuedConsumers, modelConsumers.count)
    }
    // Close is part of the same accounting model: queued unpublished producer
    // words vanish, queued consumers receive terminal evidence, and circular
    // contents remain draining in exact FIFO order.
    var terminalWakes: [EdgeWake] = []
    XCTAssertEqual(
      fixture.queue.close { terminalWakes.append($0) },
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: buffer.count,
        closedProducers: modelProducers.count,
        closedConsumers: modelConsumers.count)))
    XCTAssertEqual(terminalWakes.count, modelProducers.count + modelConsumers.count)
    for producer in modelProducers {
      let entry = try XCTUnwrap(producerTickets.removeValue(forKey: producer.id))
      XCTAssertEqual(fixture.queue.consumeWake(entry.ticket), .consumed(.closed))
    }
    for consumer in modelConsumers {
      let ticket = try XCTUnwrap(consumerTickets.removeValue(forKey: consumer))
      XCTAssertEqual(fixture.queue.consumeWake(ticket), .consumed(.closed))
    }
    while !buffer.isEmpty {
      let expected = buffer.removeFirst()
      XCTAssertEqual(fixture.queue.tryDequeue(), .value(expected))
    }
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)

    XCTAssertTrue(sawDirectConsumerTransfer)
    XCTAssertTrue(sawProducerTransfer)
    XCTAssertTrue(sawProducerBackpressure)
    XCTAssertTrue(sawConsumerAdmission)
  }

  /// A full circular edge accepts only the exact prefix that fits and leaves
  /// the unpublished suffix owned by the caller. Draining then publishing a
  /// second batch preserves FIFO order across both batches.
  func testEnqueueAndDequeueBatchesUseExactPrefixesAndFifoOrder() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 3))
    let first: [UInt64] = [1, 2, 3, 4, 5]
    let firstReport = first.withUnsafeBufferPointer { input in
      fixture.queue.tryEnqueueBatch(input)
    }
    XCTAssertEqual(
      firstReport,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 3, stored: 3, transferred: 0, stop: .full))
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 3)

    var firstOut = [UInt64](repeating: 0, count: 2)
    let firstDrain = firstOut.withUnsafeMutableBufferPointer { output in
      fixture.queue.tryDequeueBatch(into: output)
    }
    XCTAssertEqual(
      firstDrain,
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 2, producerTransfers: 0, stop: .complete))
    XCTAssertEqual(firstOut, [1, 2])

    let secondReport = first[3...].withUnsafeBufferPointer { input in
      fixture.queue.tryEnqueueBatch(input)
    }
    XCTAssertEqual(
      secondReport,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 2, stored: 2, transferred: 0, stop: .complete))

    var finalOut = [UInt64](repeating: 0, count: 8)
    let finalDrain = finalOut.withUnsafeMutableBufferPointer { output in
      fixture.queue.tryDequeueBatch(into: output)
    }
    XCTAssertEqual(
      finalDrain,
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 3, producerTransfers: 0, stop: .empty))
    XCTAssertEqual(Array(finalOut[..<finalDrain.dequeued]), [3, 4, 5])
  }

  /// Empty batches are complete no-ops rather than hidden probes of full or
  /// closed state. They mutate neither occupancy nor wake state even when a
  /// nonempty batch at the same instant would stop immediately.
  func testEmptyBatchesAreCompleteNoOps() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.tryEnqueue(9), .stored)
    XCTAssertEqual(fixture.queue.close(), .closed(KernelBoundedWordQueueCloseReport(
      occupancy: 1, closedProducers: 0, closedConsumers: 0)))

    let emptyInput = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    XCTAssertEqual(
      fixture.queue.tryEnqueueBatch(emptyInput),
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 0, stored: 0, transferred: 0, stop: .complete))
    let emptyOutput = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
    XCTAssertEqual(
      fixture.queue.tryDequeueBatch(into: emptyOutput),
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 0, producerTransfers: 0, stop: .complete))
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
  }

  /// Direct consumer handoffs in one batch occur in input order and freeze
  /// each word as that consumer's exact wake snapshot. Once queued consumers
  /// are satisfied, remaining input enters circular storage in the same edge.
  func testEnqueueBatchDirectlyWakesConsumersBeforeCircularStorage() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 4))
    var consumerTickets: [BoundedWordQueueTicket] = []
    for index in 1...2 {
      guard case .queued(let ticket) = fixture.queue.dequeue(
        thread: UInt64(index), context: UInt64(100 + index))
      else { return XCTFail("consumer did not queue") }
      consumerTickets.append(ticket)
    }

    var wakes: [EdgeWake] = []
    let input: [UInt64] = [11, 12, 13]
    let report = input.withUnsafeBufferPointer { words in
      fixture.queue.tryEnqueueBatch(words) { wakes.append($0) }
    }
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 3, stored: 1, transferred: 2, stop: .complete))
    XCTAssertEqual(wakes.count, 2)
    XCTAssertEqual(wakes.map(\.snapshot), [11, 12])
    XCTAssertEqual(wakes.map(\.ticket.slot), consumerTickets.map { $0.wait.slot })

    for (index, ticket) in consumerTickets.enumerated() {
      XCTAssertEqual(
        fixture.queue.consumeWake(ticket),
        .consumed(.transferred(UInt64(11 + index))))
    }
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(13))
  }

  /// Batch draining cannot overtake waiting producers: every removed value
  /// immediately admits the oldest retained producer word before its exact
  /// wake is published, and subsequent consumers see the transferred FIFO
  /// suffix rather than the unreclaimed producer slots.
  func testDequeueBatchTransfersQueuedProducersInFifoOrder() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(1), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(2), .stored)

    var producerTickets: [BoundedWordQueueTicket] = []
    for index in 3...4 {
      guard case .queued(let ticket) = fixture.queue.enqueue(
        UInt64(index), thread: UInt64(index), context: UInt64(100 + index))
      else { return XCTFail("producer did not queue") }
      producerTickets.append(ticket)
    }

    var wakes: [EdgeWake] = []
    var output = [UInt64](repeating: 0, count: 2)
    let report = output.withUnsafeMutableBufferPointer { destination in
      fixture.queue.tryDequeueBatch(into: destination) { wakes.append($0) }
    }
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 2, producerTransfers: 2, stop: .complete))
    XCTAssertEqual(output, [1, 2])
    XCTAssertEqual(wakes.count, 2)
    XCTAssertEqual(wakes.map(\.snapshot), [2, 2])
    XCTAssertEqual(wakes.map(\.ticket.slot), producerTickets.map { $0.wait.slot })

    for ticket in producerTickets {
      XCTAssertEqual(fixture.queue.consumeWake(ticket), .consumed(.transferred(2)))
    }

    var transferred = [UInt64](repeating: 0, count: 4)
    let drained = transferred.withUnsafeMutableBufferPointer { destination in
      fixture.queue.tryDequeueBatch(into: destination)
    }
    XCTAssertEqual(drained.dequeued, 2)
    XCTAssertEqual(drained.producerTransfers, 0)
    XCTAssertEqual(drained.stop, .empty)
    XCTAssertEqual(Array(transferred[..<drained.dequeued]), [3, 4])
  }

  /// Scheduler-forwarding nonblocking publication and batch publication use
  /// the primitive's exact direct-transfer edges. Neither operation parks;
  /// the machine receives one frozen wake for each satisfied consumer in
  /// input order.
  func testEnqueueBlockingFormsForwardExactConsumerWakes() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 4))
    guard case .queued(let first) = fixture.queue.dequeue(thread: 1, context: 101) else {
      return XCTFail("first consumer did not queue")
    }
    var machine = BoundedQueueMachine()

    XCTAssertEqual(fixture.queue.tryEnqueueBlocking(61, machine: &machine), .transferred)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].snapshot, 61)
    XCTAssertEqual(fixture.queue.consumeWake(first), .consumed(.transferred(61)))

    guard case .queued(let second) = fixture.queue.dequeue(thread: 2, context: 102) else {
      return XCTFail("second consumer did not queue")
    }
    let input: [UInt64] = [62, 63]
    let report = input.withUnsafeBufferPointer { words in
      fixture.queue.tryEnqueueBatchBlocking(words, machine: &machine)
    }
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 2, stored: 1, transferred: 1, stop: .complete))
    XCTAssertEqual(machine.wakes.count, 2)
    XCTAssertEqual(machine.wakes[1].thread, 2)
    XCTAssertEqual(machine.wakes[1].snapshot, 62)
    XCTAssertEqual(fixture.queue.consumeWake(second), .consumed(.transferred(62)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(63))
  }

  /// Scheduler-forwarding consumption and batch consumption publish retained
  /// producer grants only after the freed positions have received their exact
  /// words. The machine therefore cannot ready a producer for a position a
  /// faster producer could still steal.
  func testDequeueBlockingFormsForwardExactProducerWakes() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(71), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(72), .stored)
    guard case .queued(let first) = fixture.queue.enqueue(
      73, thread: 3, context: 103)
    else { return XCTFail("first producer did not queue") }
    var machine = BoundedQueueMachine()

    XCTAssertEqual(fixture.queue.tryDequeueBlocking(machine: &machine), .value(71))
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 3)
    XCTAssertEqual(machine.wakes[0].snapshot, 2)
    XCTAssertEqual(fixture.queue.consumeWake(first), .consumed(.transferred(2)))

    guard case .queued(let second) = fixture.queue.enqueue(
      74, thread: 4, context: 104)
    else { return XCTFail("second producer did not queue") }
    var output = [UInt64](repeating: 0, count: 1)
    let report = output.withUnsafeMutableBufferPointer { destination in
      fixture.queue.tryDequeueBatchBlocking(into: destination, machine: &machine)
    }
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 1, producerTransfers: 1, stop: .complete))
    XCTAssertEqual(output[0], 72)
    XCTAssertEqual(machine.wakes.count, 2)
    XCTAssertEqual(machine.wakes[1].thread, 4)
    XCTAssertEqual(fixture.queue.consumeWake(second), .consumed(.transferred(2)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(73))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(74))
  }

  /// Close is itself a publication edge: the scheduler-forwarding form wakes
  /// a queued producer with exact terminal evidence and does not publish its
  /// retained word into circular storage.
  func testCloseBlockingForwardsTerminalProducerEvidence() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.tryEnqueue(81), .stored)
    guard case .queued(let ticket) = fixture.queue.enqueue(
      82, thread: 5, context: 105)
    else { return XCTFail("producer did not queue") }
    var machine = BoundedQueueMachine()

    XCTAssertEqual(
      fixture.queue.closeBlocking(machine: &machine),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 1, closedProducers: 1, closedConsumers: 0)))
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 5)
    XCTAssertEqual(machine.wakes[0].snapshot, 0)
    XCTAssertEqual(fixture.queue.consumeWake(ticket), .consumed(.closed))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(81))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  /// Interrupt-safe scheduler forwarding preserves the primitive's exact
  /// mask token around close while delivering the same terminal evidence.
  func testCloseBlockingInterruptsForwardsInsideOneMaskPair() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.tryEnqueue(91), .stored)
    guard case .queued = fixture.queue.enqueue(92, thread: 6, context: 106) else {
      return XCTFail("producer did not queue")
    }
    var machine = BoundedQueueMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 66
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.queue.closeBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 1, closedProducers: 1, closedConsumers: 0)))
    XCTAssertEqual(events, ["mask", "restore:66"])
    XCTAssertEqual(machine.wakes.map(\.thread), [6])
  }

  /// A batch without interleaving is behaviorally equivalent to the same
  /// sequence of single-word operations on an independent reference queue.
  /// This is parity of observable ownership transfer, not constant matching.
  func testBatchTransferMatchesSingleOperationReference() throws {
    let batch = try XCTUnwrap(BoundedWordQueueFixture(capacity: 5))
    let reference = try XCTUnwrap(BoundedWordQueueFixture(capacity: 5))
    let words: [UInt64] = [31, 32, 33, 34, 35]

    let batchReport = words.withUnsafeBufferPointer { input in
      batch.queue.tryEnqueueBatch(input)
    }
    XCTAssertEqual(batchReport.stop, .complete)
    for word in words {
      XCTAssertEqual(reference.queue.tryEnqueue(word), .stored)
    }
    XCTAssertEqual(batch.queue.snapshot(), reference.queue.snapshot())

    var batchOut = [UInt64](repeating: 0, count: words.count)
    let drained = batchOut.withUnsafeMutableBufferPointer { output in
      batch.queue.tryDequeueBatch(into: output)
    }
    XCTAssertEqual(drained.dequeued, words.count)
    var referenceOut: [UInt64] = []
    for _ in words {
      guard case .value(let word) = reference.queue.tryDequeue() else {
        return XCTFail("reference queue lost a word")
      }
      referenceOut.append(word)
    }
    XCTAssertEqual(batchOut, referenceOut)
    XCTAssertEqual(batch.queue.snapshot(), reference.queue.snapshot())
  }

  /// Batch interrupt forms perform one exact mask/restore pair around the
  /// whole caller-selected edge. They do not re-enter architecture masking per
  /// word and they restore the exact token accepted by the primitive gate.
  func testBatchInterruptFormsMaskOnceAndRestoreExactTokens() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 8))
    var events: [String] = []
    var token = UInt64(0)
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { value in
      events.append("restore:\(value)")
    }

    let input: [UInt64] = [41, 42, 43]
    let enqueueReport = input.withUnsafeBufferPointer { words in
      fixture.queue.tryEnqueueBatchInterrupts(words, mask: mask, restore: restore)
    }
    XCTAssertEqual(enqueueReport.accepted, 3)
    var output = [UInt64](repeating: 0, count: 8)
    let dequeueReport = output.withUnsafeMutableBufferPointer { destination in
      fixture.queue.tryDequeueBatchInterrupts(into: destination, mask: mask, restore: restore)
    }
    XCTAssertEqual(dequeueReport.dequeued, 3)
    XCTAssertEqual(Array(output[..<3]), input)
    XCTAssertEqual(events, ["mask:1", "restore:1", "mask:2", "restore:2"])
  }

  /// Close remains monotonic for batches: publication accepts nothing after
  /// the edge, while circular words already owned by the queue drain exactly
  /// before the terminal empty-closed evidence is reported.
  func testBatchesRespectCloseWithoutDiscardingBufferedWords() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(51), .stored)
    XCTAssertEqual(fixture.queue.close(), .closed(KernelBoundedWordQueueCloseReport(
      occupancy: 1, closedProducers: 0, closedConsumers: 0)))

    let input: [UInt64] = [52]
    let enqueueReport = input.withUnsafeBufferPointer { words in
      fixture.queue.tryEnqueueBatch(words)
    }
    XCTAssertEqual(
      enqueueReport,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 0, stored: 0, transferred: 0, stop: .closed))

    var output = [UInt64](repeating: 0, count: 4)
    let firstDrain = output.withUnsafeMutableBufferPointer { destination in
      fixture.queue.tryDequeueBatch(into: destination)
    }
    XCTAssertEqual(firstDrain.dequeued, 1)
    XCTAssertEqual(output[0], 51)
    XCTAssertEqual(firstDrain.stop, .closed)
    XCTAssertEqual(fixture.queue.close(), .alreadyClosed)
  }

  /// The caller-shaped pause belongs to the short outer accounting gate, not
  /// to producer or consumer waiting. Direct-transfer wake publication is
  /// inside that gate, so contenders started there can enter only through
  /// the shaped spinlock retry. The same edge covers producer admission and
  /// cancellation resolution without making queue waiting itself a spin.
  func testAccountingGatePauseShapesProducerAndCancellationContentionOnly() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var fastStorePauses = 0
    XCTAssertEqual(
      fixture.queue.tryEnqueue(pause: { fastStorePauses += 1 }, 10),
      .stored)
    XCTAssertEqual(fastStorePauses, 0)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(10))

    var fastWaitPauses = 0
    guard case .queued(let consumerTicket) = fixture.queue.dequeue(
      pause: { fastWaitPauses += 1 },
      thread: 1, context: 2)
    else { return XCTFail("empty dequeue did not queue") }
    XCTAssertEqual(fastWaitPauses, 0)

    let producerPauses = Atomic<Int>(0)
    let finishPauses = Atomic<Int>(0)
    let producerResult = BoundedWordResultBox<BoundedWordEnqueueResult>()
    let finishResult = BoundedWordResultBox<BoundedWordFinishResult>()
    let producer = Thread {
      producerResult.store(fixture.queue.enqueue(
        pause: { producerPauses.wrappingAdd(1, ordering: .relaxed) },
        43, thread: 3, context: 4))
    }
    let timer = Thread {
      finishResult.store(fixture.queue.finish(
        pause: { finishPauses.wrappingAdd(1, ordering: .relaxed) },
        consumerTicket, as: .timeout))
    }
    var observedProducerPauseInsideGate = false
    var observedFinishPauseInsideGate = false
    var holderPauses = 0

    XCTAssertEqual(
      fixture.queue.tryEnqueue(
        pause: { holderPauses += 1 },
        42,
        ready: { wake in
          XCTAssertEqual(wake.ticket, consumerTicket.wait)
          producer.start()
          timer.start()
          var spins = 0
          while (producerPauses.load(ordering: .relaxed) == 0
            || finishPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
          {
            spins += 1
          }
          observedProducerPauseInsideGate = producerPauses.load(ordering: .relaxed) != 0
          observedFinishPauseInsideGate = finishPauses.load(ordering: .relaxed) != 0
        }),
      .transferred)
    while !producer.isFinished || !timer.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertEqual(holderPauses, 0)
    XCTAssertTrue(observedProducerPauseInsideGate)
    XCTAssertTrue(observedFinishPauseInsideGate)
    XCTAssertEqual(try XCTUnwrap(producerResult.load()), .stored)
    XCTAssertEqual(
      try XCTUnwrap(finishResult.load()),
      .alreadyWoken(.transferred(42)))
    XCTAssertEqual(fixture.queue.consumeWake(consumerTicket), .consumed(.transferred(42)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(43))
    XCTAssertEqual(
      fixture.queue.snapshot(),
      KernelBoundedWordQueueSnapshot(
        capacity: 1, occupancy: 0, queuedProducers: 0, queuedConsumers: 0))
  }

  /// Batch turnover measures the optimized hot path at fixed input scale: one
  /// accounting edge publishes a full circular batch and one drains it. This
  /// catches accidental per-history scans while retaining exact FIFO behavior.
  func testBatchTurnoverBenchmark() throws {
    let capacity = 1024
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: capacity))
    let input = (0..<capacity).map { UInt64($0) }
    var output = [UInt64](repeating: 0, count: capacity)
    measure {
      input.withUnsafeBufferPointer { words in
        let published = fixture.queue.tryEnqueueBatch(words)
        XCTAssertEqual(published.stop, .complete)
      }
      output.withUnsafeMutableBufferPointer { destination in
        let drained = fixture.queue.tryDequeueBatch(into: destination)
        XCTAssertEqual(drained.dequeued, capacity)
      }
    }
    XCTAssertEqual(output, input)
  }

  /// Concurrent turnover validates the behavioral contract rather than a
  /// timing constant: every distinct word must be consumed exactly once, even
  /// while producers see full edges and consumers see empty edges. The fixed
  /// circular capacity deliberately stays small so both edges are hot.
  func testConcurrentTransferDeliversEveryWordExactlyOnceAtScale() throws {
    let producers = 4
    let consumers = 4
    let perProducer = 2_048
    let operations = producers * perProducer
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 32))
    let recorder = BoundedWordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: producers + consumers) { index in
      if index < producers {
        let base = index * perProducer
        for local in 0..<perProducer {
          let value = UInt64(base + local)
          while fixture.queue.tryEnqueue(value) == .full {}
        }
      } else {
        while recorder.observedCount < operations {
          if case .value(let value) = fixture.queue.tryDequeue() {
            recorder.record(value)
          }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// Concurrent batch turnover exercises the same ownership contract as the
  /// single-word scale test while repeatedly hitting partial-full edges.
  /// Producer batches are republished from their exact unaccepted suffix;
  /// consumer batches record only their exact filled prefix.
  func testConcurrentBatchTransferDeliversEveryWordExactlyOnceAtScale() throws {
    let producers = 4
    let consumers = 4
    let perProducer = 512
    let operations = producers * perProducer
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 32))
    let recorder = BoundedWordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: producers + consumers) { index in
      if index < producers {
        let base = index * perProducer
        var next = 0
        while next < perProducer {
          let end = min(next + 8, perProducer)
          let words = (next..<end).map { UInt64(base + $0) }
          let report = words.withUnsafeBufferPointer { input in
            fixture.queue.tryEnqueueBatch(input)
          }
          if report.stop == .closed {
            recorder.record(UInt64.max)
            break
          }
          next += report.accepted
        }
      } else {
        var output = [UInt64](repeating: 0, count: 16)
        while recorder.observedCount < operations {
          let report = output.withUnsafeMutableBufferPointer { destination in
            fixture.queue.tryDequeueBatch(into: destination)
          }
          for position in 0..<report.dequeued {
            recorder.record(output[position])
          }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// Closing is terminal work proportional to the bounded waiters it actually
  /// terminates. The setup is linear for the same population, so a quadratic
  /// close scan or accidental circular-buffer scan remains visible even though
  /// fixed-storage construction is included in this host measurement.
  func testCloseTerminationBenchmarkAtFixedWaiterScale() throws {
    let waiters = 256
    measure {
      guard let fixture = BoundedWordQueueFixture(
        capacity: 1, producerWaiters: waiters, consumerWaiters: 1)
      else {
        XCTFail("could not pin close benchmark storage")
        return
      }
      XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
      for index in 0..<waiters {
        guard case .queued = fixture.queue.enqueue(
          UInt64(index + 2), thread: UInt64(index + 2), context: UInt64(index + 20))
        else {
          XCTFail("close benchmark producer did not queue")
          return
        }
      }
      guard case .closed(let report) = fixture.queue.close() else {
        XCTFail("close benchmark did not perform the close edge")
        return
      }
      XCTAssertEqual(report.closedProducers, waiters)
    }
  }

  /// The uncontended hot path is one gate-protected circular store and one
  /// removal. This benchmark catches accidental waiter scans or lock-free-ring
  /// retry machinery entering the blocking primitive's empty/fast turnover.
  func testUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1024))
    measure {
      for value in UInt64(0)..<UInt64(20_000) {
        XCTAssertEqual(fixture.queue.tryEnqueue(value), .stored)
        guard case .value(value) = fixture.queue.tryDequeue() else {
          XCTFail("bounded queue turnover lost a value")
          return
        }
      }
    }
  }

  /// A scoped publication runs its body before the publication edge and
  /// pairs a normal result with exact enqueued evidence. The body observes
  /// the queue before its word exists; after return the exact word is
  /// drainable in circular FIFO order.
  func testScopedPublicationPublishesExactWordAfterBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()

    let result: BlockingScopedWordPublicationResult<Int> =
      fixture.queue.withPublicationBlocking(
        word: 91, thread: 1, context: 101, machine: &machine
      ) {
        XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
        return 42
      }
    guard case .enqueued(let value) = consume result else {
      return XCTFail("scoped publication was not enqueued")
    }
    XCTAssertEqual(value, 42)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(91))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// Timeout evidence is paired with the body result because the body had
  /// already run when its publication was admitted. Retraction is exact:
  /// the timed-out word never enters circular storage and no producer slot
  /// remains occupied.
  func testScopedPublicationTimeoutCarriesBodyResultAndPublishesNothing() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.tryEnqueue(50), .stored)
    var machine = BoundedQueueMachine()
    machine.parkEnds = [.timeout]

    let result: BlockingScopedWordPublicationResult<Int> =
      fixture.queue.withPublicationBlocking(
        word: 92, thread: 1, context: 101, deadline: 44, machine: &machine
      ) {
        return 7
      }
    guard case .timeout(let value) = consume result else {
      return XCTFail("scoped publication did not preserve timeout evidence")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.snapshot().queuedProducers, 0)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(50))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)

    var invalidBodyRuns = 0
    let invalid: BlockingScopedWordPublicationResult<Int> =
      fixture.queue.withPublicationBlocking(
        word: 93, thread: 0, context: 1, machine: &machine
      ) {
        invalidBodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped publication was not invalid")
    }
    XCTAssertEqual(invalidBodyRuns, 0)
    // The pre-stored word was drained above and invalid input published
    // nothing, so circular storage is exactly empty.
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// A throwing producer still publishes its exact word before the error
  /// escapes, so a consumer the composition represented as the work's
  /// continuation cannot be stranded by producer failure.
  func testScopedPublicationPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedWordPublicationResult<Int> =
        try fixture.queue.withPublicationBlocking(
          word: 94, thread: 1, context: 101, machine: &machine
        ) { () -> Int in
          bodyRuns += 1
          throw ScopedWordFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped publication body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWordFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(94))
  }

  /// Close winning before the scoped publication is exact terminal evidence
  /// carrying the body result; the word stays caller-owned and circular
  /// storage is not mutated.
  func testScopedPublicationClosedCarriesBodyResult() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var machine = BoundedQueueMachine()
    guard case .closed = fixture.queue.close() else {
      return XCTFail("close edge did not complete")
    }

    let result: BlockingScopedWordPublicationResult<Int> =
      fixture.queue.withPublicationBlocking(
        word: 95, thread: 1, context: 101, machine: &machine
      ) {
        return 5
      }
    guard case .closed(let value) = consume result else {
      return XCTFail("scoped publication after close was not closed evidence")
    }
    XCTAssertEqual(value, 5)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// The interrupt-safe scoped publication keeps the arbitrary body outside
  /// the architecture mask while the publication edge itself is masked.
  func testScopedPublicationInterruptsMasksOnlyPublicationEdges() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()
    var maskDepth = 0
    var maxDepth = 0
    var bodySawMasked = false
    let mask: () -> UInt64 = {
      maskDepth += 1
      maxDepth = max(maxDepth, maskDepth)
      return UInt64(maskDepth)
    }
    let restore: (UInt64) -> Void = { _ in maskDepth -= 1 }

    let result: BlockingScopedWordPublicationResult<Int> =
      fixture.queue.withPublicationBlockingInterrupts(
        word: 96, thread: 1, context: 101, machine: &machine,
        mask: mask, restore: restore
      ) {
        bodySawMasked = maskDepth != 0
        return 3
      }
    guard case .enqueued(let value) = consume result else {
      return XCTFail("interrupt scoped publication was not enqueued")
    }
    XCTAssertEqual(value, 3)
    XCTAssertFalse(bodySawMasked)
    XCTAssertEqual(maxDepth, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(96))
  }

  /// A scoped consumption delivers exactly the oldest word to its body and
  /// pairs the body result with that exact word. Consumption is complete
  /// before the body runs.
  func testScopedConsumptionDeliversExactWordToBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(81), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(82), .stored)
    var machine = BoundedQueueMachine()

    let result: BlockingScopedWordConsumptionResult<Int> =
      fixture.queue.withConsumptionBlocking(thread: 1, context: 101, machine: &machine) { word in
        XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
        return Int(word) + 1
      }
    guard case .value(let value, let word) = consume result else {
      return XCTFail("scoped consumption did not deliver a word")
    }
    XCTAssertEqual(word, 81)
    XCTAssertEqual(value, 82)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(82))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// A consuming body that throws still consumes exactly once: no
  /// compensating publication re-enters the stream and the remaining words
  /// keep their circular order.
  func testScopedConsumptionThrowingBodyConsumesExactlyOnce() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(83), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(84), .stored)
    var machine = BoundedQueueMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedWordConsumptionResult<Int> =
        try fixture.queue.withConsumptionBlocking(
          thread: 1, context: 101, machine: &machine
        ) { word -> Int in
          bodyRuns += 1
          XCTAssertEqual(word, 83)
          throw ScopedWordFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped consumption body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWordFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(84))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// Timeout, close and invalid input run no consuming body because no word
  /// ever exists for the scope.
  func testScopedConsumptionRefusalsRunNoBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var machine = BoundedQueueMachine()
    machine.parkEnds = [.timeout]
    var bodyRuns = 0

    let timedOut: BlockingScopedWordConsumptionResult<Int> =
      fixture.queue.withConsumptionBlocking(
        thread: 1, context: 101, deadline: 9, machine: &machine
      ) { word in
        bodyRuns += 1
        return Int(word)
      }
    guard case .timeout = consume timedOut else {
      return XCTFail("empty scoped consumption did not time out")
    }
    XCTAssertEqual(bodyRuns, 0)

    let invalid: BlockingScopedWordConsumptionResult<Int> =
      fixture.queue.withConsumptionBlocking(thread: 0, context: 1, machine: &machine) { word in
        bodyRuns += 1
        return Int(word)
      }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped consumption was not invalid")
    }
    XCTAssertEqual(bodyRuns, 0)

    guard case .closed = fixture.queue.close() else {
      return XCTFail("close edge did not complete")
    }
    let closed: BlockingScopedWordConsumptionResult<Int> =
      fixture.queue.withConsumptionBlocking(thread: 1, context: 101, machine: &machine) { word in
        bodyRuns += 1
        return Int(word)
      }
    guard case .closed = consume closed else {
      return XCTFail("closed empty scoped consumption was not closed evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
  }

  /// The interrupt-safe scoped consumption keeps the arbitrary body outside
  /// the architecture mask while consumption edges are masked, and a queued
  /// consumer whose producer grants the word mid-park still delivers the
  /// frozen transfer word to its body.
  func testScopedConsumptionInterruptsAndQueuedGrantDelivery() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var machine = BoundedQueueMachine()
    var maskDepth = 0
    var maxDepth = 0
    var bodySawMasked = false
    let mask: () -> UInt64 = {
      maskDepth += 1
      maxDepth = max(maxDepth, maskDepth)
      return UInt64(maskDepth)
    }
    let restore: (UInt64) -> Void = { _ in maskDepth -= 1 }

    machine.onPark = { machineInstance, ticket in
      // The producer edge runs while the consumer is parked: direct transfer
      // grants this exact ticket before the scheduler wake exists.
      XCTAssertEqual(fixture.queue.tryEnqueue(97), .transferred)
      return .woken
    }

    let result: BlockingScopedWordConsumptionResult<Int> =
      fixture.queue.withConsumptionBlockingInterrupts(
        thread: 1, context: 101, machine: &machine,
        mask: mask, restore: restore
      ) { word in
        bodySawMasked = maskDepth != 0
        return Int(word) + 1
      }
    guard case .value(let value, let word) = consume result else {
      return XCTFail("queued scoped consumption did not deliver its grant")
    }
    XCTAssertEqual(word, 97)
    XCTAssertEqual(value, 98)
    XCTAssertFalse(bodySawMasked)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertGreaterThanOrEqual(maxDepth, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// A scoped nonblocking publication runs its body before the transfer edge
  /// and pairs the result with exact stored evidence. No waiter admission,
  /// park or hidden retry exists on the uncontended fast path.
  func testScopedTryPublicationStoresAfterBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()

    let result: BlockingScopedWordTryPublicationResult<Int> =
      fixture.queue.withTryPublicationBlocking(word: 91, machine: &machine) {
        XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
        return 42
      }
    guard case .stored(let value) = consume result else {
      return XCTFail("scoped try publication was not stored")
    }
    XCTAssertEqual(value, 42)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(91))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// When a consumer is already queued, the scoped nonblocking publication's
  /// word moves directly into that consumer's frozen snapshot and the exact
  /// scheduler wake is forwarded through the same machine edge.
  func testScopedTryPublicationDirectlyTransfersToQueuedConsumer() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    guard case .queued(let ticket) = fixture.queue.dequeue(thread: 7, context: 70) else {
      return XCTFail("consumer did not queue behind empty queue")
    }
    var machine = BoundedQueueMachine()

    let result: BlockingScopedWordTryPublicationResult<Int> =
      fixture.queue.withTryPublicationBlocking(word: 98, machine: &machine) {
        return 8
      }
    guard case .transferred(let value) = consume result else {
      return XCTFail("scoped try publication did not directly transfer")
    }
    XCTAssertEqual(value, 8)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 7)
    XCTAssertEqual(machine.wakes[0].context, 70)
    XCTAssertEqual(machine.wakes[0].snapshot, 98)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
    XCTAssertEqual(fixture.queue.consumeWake(ticket), .consumed(.transferred(98)))
  }

  /// Full and closed edges are exact nonblocking evidence carrying the body
  /// result: the producing work happened, while its word remained caller-
  /// owned and neither circular storage nor waiter state was mutated.
  func testScopedTryPublicationFullAndClosedCarryBodyResult() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.tryEnqueue(50), .stored)
    var machine = BoundedQueueMachine()
    var bodyRuns = 0

    let full: BlockingScopedWordTryPublicationResult<Int> =
      fixture.queue.withTryPublicationBlocking(word: 51, machine: &machine) {
        bodyRuns += 1
        return 5
      }
    guard case .full(let fullValue) = consume full else {
      return XCTFail("full scoped try publication did not preserve exact evidence")
    }
    XCTAssertEqual(fullValue, 5)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.snapshot().queuedProducers, 0)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(50))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)

    guard case .closed = fixture.queue.close() else {
      return XCTFail("close edge did not complete")
    }
    let closed: BlockingScopedWordTryPublicationResult<Int> =
      fixture.queue.withTryPublicationBlocking(word: 52, machine: &machine) {
        bodyRuns += 1
        return 6
      }
    guard case .closed(let closedValue) = consume closed else {
      return XCTFail("closed scoped try publication did not preserve exact evidence")
    }
    XCTAssertEqual(closedValue, 6)
    XCTAssertEqual(bodyRuns, 2)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
    XCTAssertTrue(machine.parks.isEmpty)
  }

  /// A throwing producer still attempts its exact nonblocking publication
  /// before the error escapes. Failure of the producing work does not drop a
  /// word the composition represented as complete.
  func testScopedTryPublicationPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedWordTryPublicationResult<Int> =
        try fixture.queue.withTryPublicationBlocking(word: 94, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedWordFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped try publication body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWordFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(94))
  }

  /// The interrupt-safe scoped try publication masks only the atomic queue
  /// edge. The arbitrary producing body remains outside the architecture
  /// mask and no parking machinery is involved.
  func testScopedTryPublicationInterruptsMasksOnlyQueueEdge() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()
    var maskDepth = 0
    var maxDepth = 0
    var bodySawMasked = false
    let mask: () -> UInt64 = {
      maskDepth += 1
      maxDepth = max(maxDepth, maskDepth)
      return UInt64(maskDepth)
    }
    let restore: (UInt64) -> Void = { _ in maskDepth -= 1 }

    let result: BlockingScopedWordTryPublicationResult<Int> =
      fixture.queue.withTryPublicationBlockingInterrupts(
        word: 96, machine: &machine, mask: mask, restore: restore
      ) {
        bodySawMasked = maskDepth != 0
        return 3
      }
    guard case .stored(let value) = consume result else {
      return XCTFail("interrupt scoped try publication was not stored")
    }
    XCTAssertEqual(value, 3)
    XCTAssertFalse(bodySawMasked)
    XCTAssertEqual(maxDepth, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(96))
  }

  /// A scoped nonblocking consumption removes the exact oldest word before
  /// running its body. The result pairs the body value with that word and
  /// leaves the remaining stream in circular FIFO order.
  func testScopedTryConsumptionDeliversExactWordToBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(81), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(82), .stored)
    var machine = BoundedQueueMachine()

    let result: BlockingScopedWordTryConsumptionResult<Int> =
      fixture.queue.withTryConsumptionBlocking(machine: &machine) { word in
        XCTAssertEqual(word, 81)
        XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
        return Int(word) + 1
      }
    guard case .value(let value, let word) = consume result else {
      return XCTFail("scoped try consumption did not deliver a word")
    }
    XCTAssertEqual(word, 81)
    XCTAssertEqual(value, 82)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(82))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// Freeing a full circular position transfers the oldest queued producer's
  /// retained word in the same scoped nonblocking consumption edge and
  /// forwards exactly that producer wake through the scheduler machine.
  func testScopedTryConsumptionForwardsProducerGrant() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.enqueue(1, thread: 1, context: 10), .stored)
    guard case .queued(let producer) = fixture.queue.enqueue(99, thread: 9, context: 90) else {
      return XCTFail("producer did not queue behind full storage")
    }
    var machine = BoundedQueueMachine()

    let result: BlockingScopedWordTryConsumptionResult<Int> =
      fixture.queue.withTryConsumptionBlocking(machine: &machine) { word in
        XCTAssertEqual(word, 1)
        return Int(word)
      }
    guard case .value(let value, let word) = consume result else {
      return XCTFail("scoped try consumption did not deliver the buffered word")
    }
    XCTAssertEqual(value, 1)
    XCTAssertEqual(word, 1)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 9)
    XCTAssertEqual(machine.wakes[0].context, 90)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.consumeWake(producer), .consumed(.transferred(1)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(99))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// Empty and drained-closed nonblocking consumption evidence runs no body:
  /// no word ever exists for the scope, and no waiter is manufactured merely
  /// to retry later.
  func testScopedTryConsumptionEmptyAndClosedRunNoBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var machine = BoundedQueueMachine()
    var bodyRuns = 0

    let empty: BlockingScopedWordTryConsumptionResult<Int> =
      fixture.queue.withTryConsumptionBlocking(machine: &machine) { word in
        bodyRuns += 1
        return Int(word)
      }
    guard case .empty = consume empty else {
      return XCTFail("empty scoped try consumption did not preserve exact evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.parks.isEmpty)

    guard case .closed = fixture.queue.close() else {
      return XCTFail("close edge did not complete")
    }
    let closed: BlockingScopedWordTryConsumptionResult<Int> =
      fixture.queue.withTryConsumptionBlocking(machine: &machine) { word in
        bodyRuns += 1
        return Int(word)
      }
    guard case .closed = consume closed else {
      return XCTFail("closed scoped try consumption did not preserve exact evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.parks.isEmpty)
  }

  /// A throwing consuming body still consumes exactly once. No compensating
  /// publication reorders the stream or duplicates a later consumer's grant.
  func testScopedTryConsumptionThrowingBodyConsumesExactlyOnce() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(83), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(84), .stored)
    var machine = BoundedQueueMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedWordTryConsumptionResult<Int> =
        try fixture.queue.withTryConsumptionBlocking(machine: &machine) { word -> Int in
          bodyRuns += 1
          XCTAssertEqual(word, 83)
          throw ScopedWordFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped try consumption body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWordFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(84))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// The interrupt-safe scoped try consumption masks only the atomic queue
  /// edge. The consuming body runs after restoration even when consumption
  /// succeeded immediately.
  func testScopedTryConsumptionInterruptsMasksOnlyQueueEdge() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(97), .stored)
    var machine = BoundedQueueMachine()
    var maskDepth = 0
    var maxDepth = 0
    var bodySawMasked = false
    let mask: () -> UInt64 = {
      maskDepth += 1
      maxDepth = max(maxDepth, maskDepth)
      return UInt64(maskDepth)
    }
    let restore: (UInt64) -> Void = { _ in maskDepth -= 1 }

    let result: BlockingScopedWordTryConsumptionResult<Int> =
      fixture.queue.withTryConsumptionBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) { word in
        bodySawMasked = maskDepth != 0
        return Int(word) + 1
      }
    guard case .value(let value, let word) = consume result else {
      return XCTFail("interrupt scoped try consumption did not deliver a word")
    }
    XCTAssertEqual(value, 98)
    XCTAssertEqual(word, 97)
    XCTAssertFalse(bodySawMasked)
    XCTAssertEqual(maxDepth, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// Uncontended scoped nonblocking single-word turnover is the bounded
  /// queue's hot path: one publication scope plus one consumption scope, both
  /// fixed gate work with no parking, scanning or allocation. Each rotation
  /// restores the empty steady state before the next measurement iteration.
  func testScopedTryWordQueueUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 4))
    var machine = BoundedQueueMachine()
    var failed = false

    measure {
      for word in UInt64(0)..<UInt64(10_000) {
        let publication: BlockingScopedWordTryPublicationResult<Void> =
          fixture.queue.withTryPublicationBlocking(word: word, machine: &machine) {}
        guard case .stored = consume publication else {
          failed = true
          continue
        }
        let consumption: BlockingScopedWordTryConsumptionResult<Void> =
          fixture.queue.withTryConsumptionBlocking(machine: &machine) { consumed in
            if consumed != word { failed = true }
          }
        guard case .value = consume consumption else {
          failed = true
          continue
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// Scoped batch publication runs the producing body before one serialized
  /// publication edge. The result carries both the body value and the exact
  /// batch accounting, and the accepted words drain in input FIFO order.
  func testScopedPublicationBatchPublishesExactPrefixAfterBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 4))
    var machine = BoundedQueueMachine()
    let input: [UInt64] = [31, 32, 33]
    var bodyRuns = 0

    let outcome = input.withUnsafeBufferPointer { words -> (Int, KernelBoundedWordQueueEnqueueBatchReport)? in
      let result: BlockingScopedWordBatchPublicationResult<Int> =
        fixture.queue.withPublicationBatchBlocking(words: words, machine: &machine) {
          bodyRuns += 1
          XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
          return 19
        }
      guard case .published(let value, report: let report) = consume result else {
        return nil
      }
      return (value, report)
    }
    let (value, report) = try XCTUnwrap(outcome)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(value, 19)
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 3, stored: 3, transferred: 0, stop: .complete))
    XCTAssertTrue(machine.wakes.isEmpty)

    var output = [UInt64](repeating: 0, count: 4)
    let drained = output.withUnsafeMutableBufferPointer { destination in
      fixture.queue.tryDequeueBatch(into: destination)
    }
    XCTAssertEqual(drained.dequeued, 3)
    XCTAssertEqual(Array(output[..<drained.dequeued]), input)
  }

  /// Capacity exhaustion in a batch is exact report evidence rather than a
  /// hidden retry. The body result is preserved, the unpublished suffix
  /// remains caller-owned input and only the accepted prefix enters the
  /// circular stream.
  func testScopedPublicationBatchFullReportPreservesBodyAndSuffixOwnership() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()
    let input: [UInt64] = [41, 42, 43, 44]

    let outcome = input.withUnsafeBufferPointer { words -> (Int, KernelBoundedWordQueueEnqueueBatchReport)? in
      let result: BlockingScopedWordBatchPublicationResult<Int> =
        fixture.queue.withPublicationBatchBlocking(words: words, machine: &machine) {
          return 6
        }
      guard case .published(let value, report: let report) = consume result else {
        return nil
      }
      return (value, report)
    }
    let (value, report) = try XCTUnwrap(outcome)
    XCTAssertEqual(value, 6)
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 2, stored: 2, transferred: 0, stop: .full))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(41))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(42))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)

    // The caller still owns the suffix and can publish it later without any
    // manufactured duplication of the first batch's accepted prefix.
    let retryReport = input[2...].withUnsafeBufferPointer { words in
      fixture.queue.tryEnqueueBatch(words)
    }
    XCTAssertEqual(retryReport.accepted, 2)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(43))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(44))
  }

  /// A throwing batch producer still performs its serialized publication
  /// before the error escapes. This is completion assistance for consumers
  /// already represented as depending on the batch, not admission of extra
  /// words beyond the exact input prefix the queue can accept.
  func testScopedPublicationBatchPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 3))
    var machine = BoundedQueueMachine()
    let input: [UInt64] = [45, 46]
    var bodyRuns = 0

    do {
      try input.withUnsafeBufferPointer { words in
        let throwing: BlockingScopedWordBatchPublicationResult<Int> =
          try fixture.queue.withPublicationBatchBlocking(words: words, machine: &machine) { () -> Int in
            bodyRuns += 1
            throw ScopedWordFailure()
          }
        _ = consume throwing
      }
      XCTFail("throwing scoped batch publication body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWordFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 2)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(45))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(46))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// Direct consumer handoffs inside scoped batch publication remain exact:
  /// the first input words freeze in FIFO consumer wake snapshots and only
  /// the remainder enters circular storage. Empty input is a complete empty
  /// publication and still invokes its body once.
  func testScopedPublicationBatchDirectTransferAndEmptyBatch() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 4))
    var machine = BoundedQueueMachine()
    guard case .queued(let consumer) = fixture.queue.dequeue(thread: 7, context: 107) else {
      return XCTFail("consumer did not queue")
    }
    let input: [UInt64] = [47, 48]

    let report = input.withUnsafeBufferPointer { words -> KernelBoundedWordQueueEnqueueBatchReport? in
      let result: BlockingScopedWordBatchPublicationResult<Void> =
        fixture.queue.withPublicationBatchBlocking(words: words, machine: &machine) {
          XCTAssertEqual(fixture.queue.snapshot().queuedConsumers, 1)
        }
      guard case .published(_, report: let report) = consume result else { return nil }
      return report
    }
    XCTAssertEqual(
      try XCTUnwrap(report),
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 2, stored: 1, transferred: 1, stop: .complete))
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 7)
    XCTAssertEqual(machine.wakes[0].snapshot, 47)
    XCTAssertEqual(fixture.queue.consumeWake(consumer), .consumed(.transferred(47)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(48))

    let emptyInput = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    var emptyBodyRuns = 0
    let emptyResult: BlockingScopedWordBatchPublicationResult<Int> =
      fixture.queue.withPublicationBatchBlocking(words: emptyInput, machine: &machine) {
        emptyBodyRuns += 1
        return 2
      }
    guard case .published(let emptyValue, report: let emptyReport) = consume emptyResult else {
      return XCTFail("empty scoped publication batch did not complete")
    }
    XCTAssertEqual(emptyBodyRuns, 1)
    XCTAssertEqual(emptyValue, 2)
    XCTAssertEqual(
      emptyReport,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 0, stored: 0, transferred: 0, stop: .complete))
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// Close before scoped batch publication is exact terminal batch evidence:
  /// the body result is preserved, no word is accepted and circular storage
  /// remains untouched even though nonempty input was supplied.
  func testScopedPublicationBatchClosedReportPublishesNothingAfterBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()
    guard case .closed = fixture.queue.close() else {
      return XCTFail("close edge did not complete")
    }
    let input: [UInt64] = [95, 96]
    var bodyRuns = 0

    let outcome = input.withUnsafeBufferPointer { words -> (Int, KernelBoundedWordQueueEnqueueBatchReport)? in
      let result: BlockingScopedWordBatchPublicationResult<Int> =
        fixture.queue.withPublicationBatchBlocking(words: words, machine: &machine) {
          bodyRuns += 1
          return 11
        }
      guard case .published(let value, report: let report) = consume result else { return nil }
      return (value, report)
    }
    let (value, report) = try XCTUnwrap(outcome)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(value, 11)
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 0, stored: 0, transferred: 0, stop: .closed))
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  /// The interrupt-safe batch publication masks the complete serialized
  /// accounting edge once, never the arbitrary producer body.
  func testScopedPublicationBatchInterruptsMasksOnlyBatchEdge() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    var machine = BoundedQueueMachine()
    let input: [UInt64] = [49]
    var maskDepth = 0
    var maxDepth = 0
    var bodySawMasked = false
    let mask: () -> UInt64 = {
      maskDepth += 1
      maxDepth = max(maxDepth, maskDepth)
      return UInt64(maskDepth)
    }
    let restore: (UInt64) -> Void = { _ in maskDepth -= 1 }

    let outcome = input.withUnsafeBufferPointer { words -> Int? in
      let result: BlockingScopedWordBatchPublicationResult<Int> =
        fixture.queue.withPublicationBatchBlockingInterrupts(
          words: words, machine: &machine, mask: mask, restore: restore
        ) {
          bodySawMasked = maskDepth != 0
          return 8
        }
      guard case .published(let value, report: let report) = consume result else { return nil }
      XCTAssertEqual(report.accepted, 1)
      return value
    }
    XCTAssertEqual(try XCTUnwrap(outcome), 8)
    XCTAssertFalse(bodySawMasked)
    XCTAssertEqual(maxDepth, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(49))
  }

  /// Scoped batch consumption removes the exact FIFO prefix before invoking
  /// its body. The body sees only initialized consumed words, and the result
  /// carries the complete serialized batch report.
  func testScopedConsumptionBatchDeliversExactFifoPrefix() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 4))
    for word in [UInt64(51), 52, 53] {
      XCTAssertEqual(fixture.queue.tryEnqueue(word), .stored)
    }
    var machine = BoundedQueueMachine()
    var output = [UInt64](repeating: 0, count: 2)
    var bodyWords: [UInt64] = []

    let outcome = output.withUnsafeMutableBufferPointer { destination -> (Int, KernelBoundedWordQueueDequeueBatchReport)? in
      let result: BlockingScopedWordBatchConsumptionResult<Int> =
        fixture.queue.withConsumptionBatchBlocking(into: destination, machine: &machine) { words in
          XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
          bodyWords = Array(words)
          return words.reduce(0) { $0 + Int($1) }
        }
      guard case .consumed(let value, report: let report) = consume result else { return nil }
      return (value, report)
    }
    let (value, report) = try XCTUnwrap(outcome)
    XCTAssertEqual(bodyWords, [51, 52])
    XCTAssertEqual(value, 103)
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 2, producerTransfers: 0, stop: .complete))
    XCTAssertEqual(output, [51, 52])
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(53))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// A throwing batch-consuming body cannot compensate the removal edge.
  /// Every consumed word remains exactly consumed, while words the batch did
  /// not reach remain in circular FIFO order.
  func testScopedConsumptionBatchThrowingBodyConsumesExactlyOnce() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 4))
    for word in [UInt64(61), 62, 63] {
      XCTAssertEqual(fixture.queue.tryEnqueue(word), .stored)
    }
    var machine = BoundedQueueMachine()
    var output = [UInt64](repeating: 0, count: 2)
    var bodyRuns = 0

    do {
      try output.withUnsafeMutableBufferPointer { destination in
        let throwing: BlockingScopedWordBatchConsumptionResult<Int> =
          try fixture.queue.withConsumptionBatchBlocking(into: destination, machine: &machine) { words -> Int in
            bodyRuns += 1
            XCTAssertEqual(Array(words), [61, 62])
            throw ScopedWordFailure()
          }
        _ = consume throwing
      }
      XCTFail("throwing scoped batch consumption body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWordFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(output, [61, 62])
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(63))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// Partial and drained-close batch evidence reaches the body as an exact
  /// possibly-empty prefix. Empty output is a complete empty consumption,
  /// not an invalid input invention.
  func testScopedConsumptionBatchPartialCloseAndEmptyOutputEvidence() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(71), .stored)
    var machine = BoundedQueueMachine()
    var output = [UInt64](repeating: 0, count: 3)
    var firstBodyWords: [UInt64]? = nil

    let firstReport = output.withUnsafeMutableBufferPointer { destination -> KernelBoundedWordQueueDequeueBatchReport? in
      let result: BlockingScopedWordBatchConsumptionResult<Void> =
        fixture.queue.withConsumptionBatchBlocking(into: destination, machine: &machine) { words in
          firstBodyWords = Array(words)
        }
      guard case .consumed(_, report: let report) = consume result else { return nil }
      return report
    }
    XCTAssertEqual(firstBodyWords, [71])
    XCTAssertEqual(
      try XCTUnwrap(firstReport),
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 1, producerTransfers: 0, stop: .empty))

    guard case .closed = fixture.queue.close() else {
      return XCTFail("close edge did not complete")
    }
    var closeBodyRuns = 0
    let closeReport = output.withUnsafeMutableBufferPointer { destination -> KernelBoundedWordQueueDequeueBatchReport? in
      let result: BlockingScopedWordBatchConsumptionResult<Void> =
        fixture.queue.withConsumptionBatchBlocking(into: destination, machine: &machine) { words in
          closeBodyRuns += 1
          XCTAssertEqual(words.count, 0)
        }
      guard case .consumed(_, report: let report) = consume result else { return nil }
      return report
    }
    XCTAssertEqual(closeBodyRuns, 1)
    XCTAssertEqual(
      try XCTUnwrap(closeReport),
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 0, producerTransfers: 0, stop: .closed))

    let emptyOutput = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
    var emptyBodyRuns = 0
    let emptyResult: BlockingScopedWordBatchConsumptionResult<Int> =
      fixture.queue.withConsumptionBatchBlocking(into: emptyOutput, machine: &machine) { words in
        emptyBodyRuns += 1
        XCTAssertEqual(words.count, 0)
        return 4
      }
    guard case .consumed(let emptyValue, report: let emptyReport) = consume emptyResult else {
      return XCTFail("empty scoped consumption batch did not complete")
    }
    XCTAssertEqual(emptyBodyRuns, 1)
    XCTAssertEqual(emptyValue, 4)
    XCTAssertEqual(
      emptyReport,
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 0, producerTransfers: 0, stop: .complete))
  }

  /// Batch consumption transfers queued producer words into the positions it
  /// frees before the body runs. The machine receives exact producer wake
  /// evidence and the consumed output remains the original FIFO prefix.
  func testScopedConsumptionBatchTransfersQueuedProducersBeforeBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(81), .stored)
    XCTAssertEqual(fixture.queue.tryEnqueue(82), .stored)
    guard case .queued(let producer) = fixture.queue.enqueue(
      83, thread: 9, context: 109)
    else { return XCTFail("producer did not queue") }
    var machine = BoundedQueueMachine()
    var output = [UInt64](repeating: 0, count: 2)
    var bodyWords: [UInt64] = []

    let report = output.withUnsafeMutableBufferPointer { destination -> KernelBoundedWordQueueDequeueBatchReport? in
      let result: BlockingScopedWordBatchConsumptionResult<Void> =
        fixture.queue.withConsumptionBatchBlocking(into: destination, machine: &machine) { words in
          bodyWords = Array(words)
          XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
        }
      guard case .consumed(_, report: let report) = consume result else { return nil }
      return report
    }
    XCTAssertEqual(bodyWords, [81, 82])
    XCTAssertEqual(
      try XCTUnwrap(report),
      KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 2, producerTransfers: 1, stop: .complete))
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 9)
    XCTAssertEqual(machine.wakes[0].snapshot, 2)
    XCTAssertEqual(fixture.queue.consumeWake(producer), .consumed(.transferred(2)))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(83))
    XCTAssertEqual(fixture.queue.tryDequeue(), .empty)
  }

  /// The interrupt-safe batch consumption masks the complete serialized
  /// removal edge once, never the arbitrary consuming body.
  func testScopedConsumptionBatchInterruptsMasksOnlyBatchEdge() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    XCTAssertEqual(fixture.queue.tryEnqueue(91), .stored)
    var machine = BoundedQueueMachine()
    var output = [UInt64](repeating: 0, count: 1)
    var maskDepth = 0
    var maxDepth = 0
    var bodySawMasked = false
    let mask: () -> UInt64 = {
      maskDepth += 1
      maxDepth = max(maxDepth, maskDepth)
      return UInt64(maskDepth)
    }
    let restore: (UInt64) -> Void = { _ in maskDepth -= 1 }

    let outcome = output.withUnsafeMutableBufferPointer { destination -> Int? in
      let result: BlockingScopedWordBatchConsumptionResult<Int> =
        fixture.queue.withConsumptionBatchBlockingInterrupts(
          into: destination, machine: &machine, mask: mask, restore: restore
        ) { words in
          bodySawMasked = maskDepth != 0
          XCTAssertEqual(Array(words), [91])
          return 10
        }
      guard case .consumed(let value, report: let report) = consume result else { return nil }
      XCTAssertEqual(report.dequeued, 1)
      return value
    }
    XCTAssertEqual(try XCTUnwrap(outcome), 10)
    XCTAssertFalse(bodySawMasked)
    XCTAssertEqual(maxDepth, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(fixture.queue.snapshot().occupancy, 0)
  }

  /// A scoped close runs its body before the close edge and pairs a normal
  /// result with the exact winning close report. The body observes the
  /// queue still open; after return the queued producer holds exact terminal
  /// evidence and the buffered word remains drainable.
  func testScopedCloseTerminatesQueueAfterBody() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    XCTAssertEqual(fixture.queue.tryEnqueue(71), .stored)
    guard case .queued(let producer) = fixture.queue.enqueue(
      72, thread: 3, context: 103)
    else { return XCTFail("producer did not queue") }
    var machine = BoundedQueueMachine()

    let result: BlockingScopedWordCloseResult<Int> =
      fixture.queue.withCloseBlocking(machine: &machine) {
        XCTAssertEqual(fixture.queue.snapshot().occupancy, 1)
        XCTAssertEqual(fixture.queue.snapshot().queuedProducers, 1)
        return 42
      }
    guard case .closed(let value, report: let report) = consume result else {
      return XCTFail("scoped close did not win the close edge")
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(
      report,
      KernelBoundedWordQueueCloseReport(
        occupancy: 1, closedProducers: 1, closedConsumers: 0))
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 3)
    XCTAssertEqual(fixture.queue.consumeWake(producer), .consumed(.closed))
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(71))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  /// A close edge that already won is exact redundant evidence: the body
  /// still runs exactly once and its result is carried, while no further
  /// waiter termination or queue mutation exists.
  func testScopedCloseAlreadyClosedCarriesBodyResult() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    var machine = BoundedQueueMachine()
    guard case .closed = fixture.queue.close() else {
      return XCTFail("close edge did not complete")
    }
    var bodyRuns = 0

    let result: BlockingScopedWordCloseResult<Int> =
      fixture.queue.withCloseBlocking(machine: &machine) {
        bodyRuns += 1
        return 9
      }
    guard case .alreadyClosed(let value) = consume result else {
      return XCTFail("scoped close after close was not already-closed evidence")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  /// A throwing producer composition still closes the queue before the
  /// error escapes, so consumers the composition represented as terminating
  /// cannot be stranded behind a queue whose producing work already failed.
  func testScopedClosePublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    guard case .queued(let consumer) = fixture.queue.dequeue(
      thread: 4, context: 104)
    else { return XCTFail("consumer did not queue") }
    var machine = BoundedQueueMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedWordCloseResult<Int> =
        try fixture.queue.withCloseBlocking(machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedWordFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped close body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWordFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [4])
    XCTAssertEqual(fixture.queue.consumeWake(consumer), .consumed(.closed))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  /// The interrupt-safe scoped close keeps the arbitrary body outside the
  /// architecture mask while the monotonic close transition and its exact
  /// waiter termination forwarding run inside one mask/restore pair.
  func testScopedCloseInterruptsMasksOnlyCloseEdge() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    guard case .queued = fixture.queue.dequeue(thread: 5, context: 105) else {
      return XCTFail("consumer did not queue")
    }
    var machine = BoundedQueueMachine()
    var maskDepth = 0
    var maxDepth = 0
    var bodySawMasked = false
    let mask: () -> UInt64 = {
      maskDepth += 1
      maxDepth = max(maxDepth, maskDepth)
      return UInt64(maskDepth)
    }
    let restore: (UInt64) -> Void = { _ in maskDepth -= 1 }

    let result: BlockingScopedWordCloseResult<Int> =
      fixture.queue.withCloseBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) {
        bodySawMasked = maskDepth != 0
        return 10
      }
    guard case .closed(let value, report: let report) = consume result else {
      return XCTFail("interrupt-safe scoped close did not win the close edge")
    }
    XCTAssertEqual(value, 10)
    XCTAssertEqual(report.closedConsumers, 1)
    XCTAssertFalse(bodySawMasked)
    XCTAssertEqual(maxDepth, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(machine.wakes.map(\.thread), [5])
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }
}
