import Foundation
import Synchronization
import XCTest

@testable import TarwinSync

private final class WaitQueueResultBox<Value>: @unchecked Sendable {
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

/// Heap-pinned wait queue for deterministic contention races. Foundation
/// threads require a sendable capture; every thread is joined before this
/// storage is deinitialized.
private final class WaitQueuePauseRig: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let queue: UnsafeMutablePointer<KernelWaitQueue>

  init?(capacity: Int = 4) {
    sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let value = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    queue = UnsafeMutablePointer<KernelWaitQueue>.allocate(capacity: 1)
    queue.initialize(to: value)
  }

  deinit {
    queue.deinitialize(count: 1)
    queue.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

/// Heap-pinned completion owner for the same deterministic contention race.
private final class CompletionPauseRig: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let completion: UnsafeMutablePointer<KernelCompletion>

  init?(capacity: Int = 4) {
    sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    completion = UnsafeMutablePointer<KernelCompletion>.allocate(capacity: 1)
    completion.initialize(to: KernelCompletion(queue: consume queue))
  }

  deinit {
    completion.deinitialize(count: 1)
    completion.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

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

  /// The caller-shaped pause belongs to the short queue gate, not to waiting.
  /// Wake publication runs inside that gate, so contenders started there can
  /// enter only through the shaped spinlock retry. Completion forwarding uses
  /// the same gate hint without making permanent-completion waiting a spin.
  func testQueueGatePauseShapesAdmissionCancellationAndCompletionContentionOnly() throws {
    do {
      guard let waitRig = WaitQueuePauseRig() else { return XCTFail("wait queue rig setup") }
      var fastPauses = 0
      let first = try XCTUnwrap(waitRig.queue.pointee.prepare(
        pause: { fastPauses += 1 }, thread: 1, context: 10))
      XCTAssertEqual(fastPauses, 0)

      let admissionPauses = Atomic<Int>(0)
      let cancelPauses = Atomic<Int>(0)
      let admissionResult = WaitQueueResultBox<WaitTicket?>()
      let cancelResult = WaitQueueResultBox<Bool>()
      let waiter = Thread {
        admissionResult.store(waitRig.queue.pointee.prepare(
          pause: { admissionPauses.wrappingAdd(1, ordering: .relaxed) },
          thread: 2, context: 20))
      }
      let canceller = Thread {
        cancelResult.store(waitRig.queue.pointee.cancel(
          pause: { cancelPauses.wrappingAdd(1, ordering: .relaxed) }, first))
      }
      var observedAdmissionPauseInsideGate = false
      var observedCancelPauseInsideGate = false

      XCTAssertEqual(
        waitRig.queue.pointee.wake(count: 1) { wake in
          XCTAssertEqual(wake.ticket, first)
          waiter.start()
          canceller.start()
          var spins = 0
          while (admissionPauses.load(ordering: .relaxed) == 0
            || cancelPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
          {
            spins += 1
          }
          observedAdmissionPauseInsideGate = admissionPauses.load(ordering: .relaxed) != 0
          observedCancelPauseInsideGate = cancelPauses.load(ordering: .relaxed) != 0
        },
        1)
      while !waiter.isFinished || !canceller.isFinished {
        Thread.sleep(forTimeInterval: 0.001)
      }

      XCTAssertTrue(observedAdmissionPauseInsideGate)
      XCTAssertTrue(observedCancelPauseInsideGate)
      let second = try XCTUnwrap(try XCTUnwrap(admissionResult.load()))
      XCTAssertEqual(try XCTUnwrap(cancelResult.load()), false)
      XCTAssertEqual(waitRig.queue.pointee.queuedCount(), 1)
      XCTAssertTrue(waitRig.queue.pointee.cancel(second))
      XCTAssertEqual(waitRig.queue.pointee.queuedCount(), 0)
    }

    do {
      guard let completionRig = CompletionPauseRig() else { return XCTFail("completion rig setup") }
      var fastPauses = 0
      guard case .queued(let first) = completionRig.completion.pointee.wait(
        pause: { fastPauses += 1 }, thread: 1, context: 10)
      else { return XCTFail("completion wait did not queue") }
      XCTAssertEqual(fastPauses, 0)

      let waitPauses = Atomic<Int>(0)
      let cancelPauses = Atomic<Int>(0)
      let waitResult = WaitQueueResultBox<CompletionWaitResult>()
      let cancelResult = WaitQueueResultBox<Bool>()
      let waiter = Thread {
        waitResult.store(completionRig.completion.pointee.wait(
          pause: { waitPauses.wrappingAdd(1, ordering: .relaxed) },
          thread: 2, context: 20))
      }
      let canceller = Thread {
        cancelResult.store(completionRig.completion.pointee.cancel(
          pause: { cancelPauses.wrappingAdd(1, ordering: .relaxed) }, first))
      }
      var observedWaitPauseInsideGate = false
      var observedCancelPauseInsideGate = false

      XCTAssertEqual(
        completionRig.completion.pointee.complete { wake in
          XCTAssertEqual(wake.ticket, first.ticket)
          waiter.start()
          canceller.start()
          var spins = 0
          while (waitPauses.load(ordering: .relaxed) == 0
            || cancelPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
          {
            spins += 1
          }
          observedWaitPauseInsideGate = waitPauses.load(ordering: .relaxed) != 0
          observedCancelPauseInsideGate = cancelPauses.load(ordering: .relaxed) != 0
        },
        1)
      while !waiter.isFinished || !canceller.isFinished {
        Thread.sleep(forTimeInterval: 0.001)
      }

      XCTAssertTrue(observedWaitPauseInsideGate)
      XCTAssertTrue(observedCancelPauseInsideGate)
      XCTAssertEqual(try XCTUnwrap(waitResult.load()), .alreadyComplete)
      XCTAssertEqual(try XCTUnwrap(cancelResult.load()), false)
      XCTAssertTrue(completionRig.completion.pointee.isComplete())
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
