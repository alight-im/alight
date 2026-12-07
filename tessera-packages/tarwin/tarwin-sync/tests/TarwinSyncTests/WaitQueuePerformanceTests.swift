import XCTest

@testable import TarwinSync

final class WaitQueuePerformanceTests: XCTestCase {
  /// Timeout cancellation and waiter admission are synchronization hot paths.
  /// Keep every lower slot occupied and churn only the highest slot: an
  /// implementation that scans either the sleeper array or the queued list is
  /// quadratic in this benchmark, while the required free-list plus intrusive
  /// doubly-linked-list representation performs the same slot surgery at any
  /// system size.
  func testPrepareAndCancelBenchmarkAtScale() {
    let capacity = 1024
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
    guard var queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      return XCTFail("wait queue setup")
    }

    var tickets: [WaitTicket] = []
    tickets.reserveCapacity(capacity)
    for i in 0..<capacity {
      guard let ticket = queue.prepare(thread: UInt64(i + 1), context: UInt64(i)) else {
        return XCTFail("initial waiter \(i) did not queue")
      }
      tickets.append(ticket)
    }
    XCTAssertNil(queue.prepare(thread: 10_000, context: 0))
    XCTAssertTrue(queue.cancel(tickets.removeLast()))
    XCTAssertEqual(queue.queuedCount(), capacity - 1)

    var failed = false
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable queue rather than the queue itself.
    withUnsafeMutablePointer(to: &queue) { queuePointer in
      measure {
        for round in 0..<4096 {
          guard let churn = queuePointer.pointee.prepare(thread: 20_000, context: UInt64(round)) else {
            failed = true
            continue
          }
          if !queuePointer.pointee.cancel(churn) { failed = true }
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertEqual(queue.queuedCount(), capacity - 1)

    // The 1,023 permanent waiters must still be one FIFO list after thousands
    // of tail cancellations; losing a link here is exactly what the benchmark
    // is meant to catch.
    var threads: [UInt64] = []
    XCTAssertEqual(
      queue.wake(count: .max, ready: { threads.append($0.thread) }), UInt32(capacity - 1))
    XCTAssertEqual(threads, (1..<capacity).map(UInt64.init))
    XCTAssertEqual(queue.queuedCount(), 0)
  }

  /// Scheduler diagnostics and completion admission may ask for cardinality
  /// on a full queue. The answer must already exist as queue metadata; walking
  /// the FIFO chain would make every query proportional to unrelated sleepers.
  func testQueuedCountBenchmarkAtScale() {
    let capacity = 1024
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
    guard var queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      return XCTFail("wait queue setup")
    }
    for i in 0..<capacity {
      XCTAssertNotNil(queue.prepare(thread: UInt64(i + 1), context: 0))
    }
    var wrong = false
    withUnsafeMutablePointer(to: &queue) { queuePointer in
      measure {
        for _ in 0..<16_384 {
          if queuePointer.pointee.queuedCount() != capacity { wrong = true }
        }
      }
    }
    XCTAssertFalse(wrong)
  }

  /// Completion admission is one predicate evaluation inside the queue gate
  /// plus the queue's own slot surgery. Churning a waiter on an uncompleted
  /// completion must stay constant-time when every lower slot is occupied,
  /// exactly as the underlying queue's prepare/cancel edge does.
  func testCompletionAdmissionCancellationBenchmarkAtScale() {
    let capacity = 1024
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
    var completion = KernelCompletion(queue: consume queue)

    var tickets: [CompletionTicket] = []
    tickets.reserveCapacity(capacity)
    for i in 0..<(capacity - 1) {
      guard case .queued(let ticket) = completion.wait(
        thread: UInt64(i + 1), context: UInt64(i))
      else { return XCTFail("initial waiter \(i) did not queue") }
      tickets.append(ticket)
    }

    var failed = false
    withUnsafeMutablePointer(to: &completion) { completionPointer in
      measure {
        for round in 0..<4096 {
          guard case .queued(let churn) = completionPointer.pointee.wait(
            thread: 20_000, context: UInt64(round))
          else {
            failed = true
            continue
          }
          if !completionPointer.pointee.cancel(churn) { failed = true }
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertFalse(completion.isComplete())

    // Every permanent waiter must still drain in exact FIFO order after the
    // churn; completion order is the evidence the benchmark exists to keep.
    var threads: [UInt64] = []
    XCTAssertEqual(
      completion.complete(ready: { threads.append($0.thread) }), UInt32(capacity - 1))
    XCTAssertEqual(threads, (1..<capacity).map(UInt64.init))
    XCTAssertEqual(completion.wait(thread: 30_000, context: 0), .alreadyComplete)
  }
}
