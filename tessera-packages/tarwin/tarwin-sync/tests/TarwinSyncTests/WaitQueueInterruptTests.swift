import XCTest

@testable import TarwinSync

/// Interrupt-safe forms of the §15.1 wait queue and completion. The important
/// behavior is the edge ordering: architecture masking surrounds the complete
/// gate critical section, including the exclusion predicate, the FIFO drain
/// and the ready publications that make each wake edge atomic.
final class WaitQueueInterruptTests: XCTestCase {
  private func withWaitQueue(
    capacity: Int = 4, _ body: (borrowing KernelWaitQueue) throws -> Void
  ) rethrows {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    defer {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
    }
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      return XCTFail("wait queue setup")
    }
    try body(queue)
  }

  private func withCompletion(
    capacity: Int = 4, _ body: (borrowing KernelCompletion) throws -> Void
  ) rethrows {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    defer {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
    }
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      return XCTFail("wait queue setup")
    }
    let completion = KernelCompletion(queue: consume queue)
    try body(completion)
  }

  /// Interrupt-safe admission composes the caller's architecture token with
  /// the same intrusive FIFO insertion rather than inventing a second queue.
  func testInterruptPrepareMasksBeforeGateAndRestoresExactToken() throws {
    try withWaitQueue { queue in
      var events: [String] = []
      let ticket = try XCTUnwrap(queue.prepareInterrupts(
        thread: 7, context: 70,
        mask: {
          events.append("mask")
          return 41
        },
        restore: { token in events.append("restore:\(token)") }))
      XCTAssertEqual(events, ["mask", "restore:41"])
      XCTAssertEqual(queue.queuedCount(), 1)

      events.removeAll()
      XCTAssertTrue(queue.cancelInterrupts(
        ticket,
        mask: {
          events.append("mask")
          return 42
        },
        restore: { token in events.append("restore:\(token)") }))
      XCTAssertEqual(events, ["mask", "restore:42"])
      XCTAssertEqual(queue.queuedCount(), 0)

      // A cancelled ticket is stale evidence: the generation no longer names
      // a queued waiter, inside or outside the masked form.
      XCTAssertFalse(queue.cancelInterrupts(ticket, mask: { 0 }, restore: { _ in }))
    }
  }

  /// The interrupt wake holds the mask across the whole FIFO drain, so every
  /// ready publication keeps its exact position inside the atomic queue
  /// mutation and the interrupt state returns only after the drain.
  func testInterruptWakeKeepsFIFOPublicationsInsideTheMask() {
    withWaitQueue { queue in
      for thread: UInt64 in [1, 2, 3] {
        XCTAssertNotNil(queue.prepare(thread: thread, context: thread * 10))
      }
      var events: [String] = []
      var threads: [UInt64] = []
      let woken = queue.wakeInterrupts(
        count: .max,
        ready: { wake in
          events.append("ready:\(wake.thread)")
          threads.append(wake.thread)
        },
        mask: {
          events.append("mask")
          return 55
        },
        restore: { token in events.append("restore:\(token)") })
      XCTAssertEqual(woken, 3)
      XCTAssertEqual(threads, [1, 2, 3])
      XCTAssertEqual(events, ["mask", "ready:1", "ready:2", "ready:3", "restore:55"])
      XCTAssertEqual(queue.queuedCount(), 0)
    }
  }

  /// The exclusion predicate is evaluated inside the queue gate; in the
  /// interrupt form it must additionally sit inside the masked section, or a
  /// completion-style producer racing an interrupt could split the edge.
  func testInterruptPrepareUnlessKeepsTheExclusionEdgeInsideTheMask() {
    withWaitQueue { queue in
      var events: [String] = []
      var excluded = false
      let result = queue.prepareUnlessInterrupts(
        thread: 9, context: 90,
        exclude: {
          events.append("exclude")
          return excluded
        },
        mask: {
          events.append("mask")
          return 61
        },
        restore: { token in events.append("restore:\(token)") })
      guard case .queued = result else { return XCTFail("first admission did not queue") }
      XCTAssertEqual(events, ["mask", "exclude", "restore:61"])

      excluded = true
      events.removeAll()
      let refused = queue.prepareUnlessInterrupts(
        thread: 10, context: 100,
        exclude: {
          events.append("exclude")
          return excluded
        },
        mask: {
          events.append("mask")
          return 62
        },
        restore: { token in events.append("restore:\(token)") })
      XCTAssertEqual(refused, .excluded)
      XCTAssertEqual(events, ["mask", "exclude", "restore:62"])
      XCTAssertEqual(queue.queuedCount(), 1)
    }
  }

  /// Queued cardinality is gate-protected metadata: the interrupt-safe read
  /// takes the gate under the mask rather than racing an interrupted mutation.
  func testInterruptQueuedCountReadsInsideTheMask() {
    withWaitQueue { queue in
      XCTAssertNotNil(queue.prepare(thread: 1, context: 0))
      var events: [String] = []
      let count = queue.queuedCountInterrupts(
        mask: {
          events.append("mask")
          return 71
        },
        restore: { token in events.append("restore:\(token)") })
      XCTAssertEqual(count, 1)
      XCTAssertEqual(events, ["mask", "restore:71"])
    }
  }

  /// An interrupt-driven completion publishes the permanent done word before
  /// the masked drain, exactly as the unmasked form publishes it before the
  /// gate; waiters queued either way wake in FIFO order.
  func testInterruptCompletionWakesEveryWaiterInsideTheMask() {
    withCompletion { completion in
      var events: [String] = []
      for thread: UInt64 in [1, 2] {
        guard case .queued = completion.waitInterrupts(
          thread: thread, context: thread,
          mask: {
            events.append("mask")
            return UInt64(thread) + 80
          },
          restore: { token in events.append("restore:\(token)") })
        else {
          return XCTFail("waiter \(thread) did not queue")
        }
      }
      XCTAssertEqual(events, ["mask", "restore:81", "mask", "restore:82"])

      events.removeAll()
      var threads: [UInt64] = []
      let woken = completion.completeInterrupts(
        ready: { wake in
          events.append("ready:\(wake.thread)")
          threads.append(wake.thread)
        },
        mask: {
          events.append("mask")
          return 91
        },
        restore: { token in events.append("restore:\(token)") })
      XCTAssertEqual(woken, 2)
      XCTAssertEqual(threads, [1, 2])
      XCTAssertEqual(events, ["mask", "ready:1", "ready:2", "restore:91"])
      XCTAssertTrue(completion.isComplete())

      // A completion is permanent: a later interrupt-context wait completes
      // immediately rather than queueing behind nothing.
      guard case .alreadyComplete = completion.waitInterrupts(
        thread: 3, context: 3, mask: { 0 }, restore: { _ in })
      else {
        return XCTFail("late wait did not complete immediately")
      }
    }
  }

  /// Cancellation of a completion wait composes the queue's interrupt-safe
  /// cancellation: the generation proof and list surgery are unchanged.
  func testInterruptCompletionCancellationRemovesExactlyThatWaiter() {
    withCompletion { completion in
      guard case .queued(let first) = completion.wait(thread: 1, context: 1),
        case .queued(let second) = completion.wait(thread: 2, context: 2)
      else {
        return XCTFail("waiters did not queue")
      }
      var events: [String] = []
      XCTAssertTrue(completion.cancelInterrupts(
        first,
        mask: {
          events.append("mask")
          return 95
        },
        restore: { token in events.append("restore:\(token)") }))
      XCTAssertEqual(events, ["mask", "restore:95"])

      var threads: [UInt64] = []
      XCTAssertEqual(completion.complete(ready: { threads.append($0.thread) }), 1)
      XCTAssertEqual(threads, [2])
      _ = second
    }
  }
}
