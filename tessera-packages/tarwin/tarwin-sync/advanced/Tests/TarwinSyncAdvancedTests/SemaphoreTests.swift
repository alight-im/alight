import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

/// Fixed pinned storage for one counting semaphore. The reference object is
/// only the host test's pinning box; the primitive remains noncopyable and
/// performs no allocation after initialization.
private final class SemaphoreFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelSemaphoreState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let semaphore: KernelSemaphore

  init?(capacity: Int = 8, initial: UInt64 = 0, maximum: UInt64 = 8) {
    let state = UnsafeMutablePointer<KernelSemaphoreState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelSemaphoreState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let semaphore = KernelSemaphore(
        state: state, queue: consume queue,
        initialPermits: initial, maximumPermits: maximum)
    else {
      state.deinitialize(count: 1)
      state.deallocate()
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.state = state
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.semaphore = semaphore
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class SemaphoreMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var wakes: [WaitWake] = []
  var onParkWait: ((SemaphoreMachine, WaitTicket) -> BlockingParkEnd)?

  func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    events.append("park")
    waitParks.append(ticket)
    if let onParkWait { return onParkWait(self, ticket) }
    return waitEnds.isEmpty ? .woken : waitEnds.removeFirst()
  }

  func wakeWait(_ wake: WaitWake) {
    events.append("wake\(wake.thread)")
    wakes.append(wake)
  }
}

final class SemaphoreTests: XCTestCase {
  func testInvalidCapacityShapesAndThreadZeroAreRefused() throws {
    XCTAssertNil(SemaphoreFixture(initial: 0, maximum: 0))
    XCTAssertNil(SemaphoreFixture(initial: 2, maximum: 1))
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 1))
    XCTAssertEqual(fixture.semaphore.wait(thread: 0, context: 1), .invalid)
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
  }

  func testImmediateAccountingDirectGrantAndMaximumValidation() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 2, maximum: 4))
    XCTAssertEqual(fixture.semaphore.wait(thread: 1, context: 101), .acquired)
    XCTAssertTrue(fixture.semaphore.tryWait())
    XCTAssertFalse(fixture.semaphore.tryWait())
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)

    guard case .queued = fixture.semaphore.wait(thread: 2, context: 202) else {
      return XCTFail("empty semaphore did not queue")
    }
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 1)
    XCTAssertEqual(fixture.semaphore.signal(count: 0), .invalid)

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 2) { wake in wakes.append(wake) },
      .signaled(grants: 1, freePermits: 1))
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(wakes[0].thread, 2)
    XCTAssertEqual(wakes[0].context, 202)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertTrue(fixture.semaphore.tryWait())
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  func testOverflowIsNonDestructiveAndDoesNotPartiallyGrant() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 2))
    guard case .queued = fixture.semaphore.wait(thread: 1, context: 10) else {
      return XCTFail("waiter did not queue")
    }
    // One direct grant plus three free permits would take the count above
    // capacity two. The primitive must not grant the direct half and then
    // report overflow for the rest.
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 4) { wake in wakes.append(wake) },
      .atMaximum)
    XCTAssertTrue(wakes.isEmpty)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 1)

    XCTAssertEqual(
      fixture.semaphore.signal(count: 2) { wake in wakes.append(wake) },
      .signaled(grants: 1, freePermits: 1))
    XCTAssertEqual(wakes.map(\.thread), [1])
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
  }

  func testCancelledMiddleWaiterDoesNotDisturbFifoGrantOrder() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 3))
    var tickets: [SemaphoreTicket] = []
    for thread in UInt64(1)...3 {
      guard case .queued(let ticket) = fixture.semaphore.wait(
        thread: thread, context: thread * 100)
      else { return XCTFail("waiter did not queue") }
      tickets.append(ticket)
    }
    XCTAssertTrue(fixture.semaphore.cancel(tickets[1]))
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 2) { wake in wakes.append(wake) },
      .signaled(grants: 2, freePermits: 0))
    XCTAssertEqual(wakes.map(\.thread), [1, 3])
    XCTAssertEqual(wakes.map(\.context), [100, 300])
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  func testCancellationBeforeGrantAndGrantBeforeCancellationAreExact() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 2))
    guard case .queued(let first) = fixture.semaphore.wait(thread: 1, context: 10) else {
      return XCTFail("first waiter did not queue")
    }
    XCTAssertTrue(fixture.semaphore.cancel(first))
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.signal(), .signaled(grants: 0, freePermits: 1))
    XCTAssertTrue(fixture.semaphore.tryWait())

    guard case .queued(let second) = fixture.semaphore.wait(thread: 2, context: 20) else {
      return XCTFail("second waiter did not queue")
    }
    XCTAssertEqual(fixture.semaphore.signal(), .signaled(grants: 1, freePermits: 0))
    XCTAssertFalse(fixture.semaphore.cancel(second))
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertFalse(fixture.semaphore.tryWait())
  }

  func testSignalUsesExactFifoOrderAtFixedStorageScale() throws {
    let queuedThreads = 128
    let fixture = try XCTUnwrap(
      SemaphoreFixture(capacity: queuedThreads, initial: 0, maximum: 256))
    for index in 0..<queuedThreads {
      let thread = UInt64(index + 1)
      guard case .queued = fixture.semaphore.wait(
        thread: thread, context: UInt64(1_000 + index))
      else { return XCTFail("waiter \(thread) did not queue") }
    }
    XCTAssertEqual(fixture.semaphore.queuedCount(), queuedThreads)

    var firstWakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 64) { wake in firstWakes.append(wake) },
      .signaled(grants: 64, freePermits: 0))
    XCTAssertEqual(firstWakes.map(\.thread), (1...64).map { UInt64($0) })
    XCTAssertEqual(fixture.semaphore.queuedCount(), 64)

    var secondWakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 128) { wake in secondWakes.append(wake) },
      .signaled(grants: 64, freePermits: 64))
    XCTAssertEqual(secondWakes.map(\.thread), (65...128).map { UInt64($0) })
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 64)
    for _ in 0..<64 { XCTAssertTrue(fixture.semaphore.tryWait()) }
    XCTAssertFalse(fixture.semaphore.tryWait())
  }

  func testInterruptFormsMaskExactlyTheirPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.semaphore.waitInterrupts(
        thread: 1, context: 10, mask: mask, restore: restore),
      .acquired)
    guard case .queued(let ticket) = fixture.semaphore.waitInterrupts(
      thread: 2, context: 20, mask: mask, restore: restore)
    else { return XCTFail("second waiter did not queue") }
    XCTAssertEqual(
      fixture.semaphore.signalInterrupts(count: 2, mask: mask, restore: restore),
      .signaled(grants: 1, freePermits: 1))
    XCTAssertFalse(fixture.semaphore.cancelInterrupts(ticket, mask: mask, restore: restore))
    XCTAssertEqual(fixture.semaphore.permitCountInterrupts(mask: mask, restore: restore), 1)
    XCTAssertEqual(fixture.semaphore.queuedCountInterrupts(mask: mask, restore: restore), 0)
    XCTAssertTrue(fixture.semaphore.tryWaitInterrupts(mask: mask, restore: restore))
    XCTAssertEqual(events, [
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
    ])
  }

  func testBlockingTimeoutRetractsTicketAndFullStorageIsReported() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 1, initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.waitEnds = [.timeout]
    XCTAssertEqual(
      fixture.semaphore.waitBlocking(
        thread: 1, context: 10, deadline: 12, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)

    guard case .queued = fixture.semaphore.wait(thread: 2, context: 20) else {
      return XCTFail("fixture waiter did not queue")
    }
    machine.waitEnds = []
    XCTAssertEqual(
      fixture.semaphore.waitBlocking(thread: 3, context: 30, machine: &machine),
      .full)
    XCTAssertEqual(machine.waitParks.count, 1)
  }

  func testBlockingGrantBeforeTimeoutIsAcquisitionAndWakeIsForwarded() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.onParkWait = { machine, _ in
      XCTAssertEqual(
        fixture.semaphore.signal { wake in machine.wakeWait(wake) },
        .signaled(grants: 1, freePermits: 0))
      return .timeout
    }
    XCTAssertEqual(
      fixture.semaphore.waitBlocking(
        thread: 1, context: 10, deadline: 12, machine: &machine),
      .acquired)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 10)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  func testBlockingSignalWakesLargeFifoBatchInOrder() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 32, initial: 0, maximum: 64))
    for index in 0..<32 {
      guard case .queued = fixture.semaphore.wait(
        thread: UInt64(index + 1), context: UInt64(500 + index))
      else { return XCTFail("waiter did not queue") }
    }
    var machine = SemaphoreMachine()
    XCTAssertEqual(
      fixture.semaphore.signalBlocking(count: 40, machine: &machine),
      .signaled(grants: 32, freePermits: 8))
    XCTAssertEqual(machine.wakes.count, 32)
    XCTAssertEqual(machine.wakes.map(\.thread), (1...32).map { UInt64($0) })
    XCTAssertEqual(machine.wakes.map(\.context), (500...531).map { UInt64($0) })
    XCTAssertTrue(machine.waitParks.isEmpty)
  }
}
