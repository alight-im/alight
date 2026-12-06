import Dispatch
import Foundation
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

/// Fixed pinned storage for one kernel event. The reference object is only
/// the host test's pinning box; the primitive remains noncopyable and performs
/// no allocation after initialization.
private final class EventFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelEventState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let event: KernelEvent

  init?(
    capacity: Int = 8,
    mode: KernelEventMode = .autoReset,
    signaled: Bool = false
  ) {
    let state = UnsafeMutablePointer<KernelEventState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelEventState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let event = KernelEvent(
        state: state, queue: consume queue,
        mode: mode, initiallySignaled: signaled)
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
    self.event = event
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

private final class EventMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var wakes: [WaitWake] = []
  var onParkWait: ((EventMachine, WaitTicket) -> BlockingParkEnd)?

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

private final class EventWaitResults: @unchecked Sendable {
  private let lock = NSLock()
  private var signaled = 0
  private var queued = 0
  private var other = 0

  func record(_ result: EventWaitResult) {
    lock.lock()
    switch result {
    case .signaled: signaled += 1
    case .queued: queued += 1
    case .full, .invalid: other += 1
    }
    lock.unlock()
  }

  func counts() -> (signaled: Int, queued: Int, other: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (signaled, queued, other)
  }
}

final class EventTests: XCTestCase {
  func testInitialSignalModesAndThreadZeroValidation() throws {
    let manual = try XCTUnwrap(EventFixture(mode: .manualReset, signaled: true))
    XCTAssertEqual(manual.event.wait(thread: 0, context: 1), .invalid)
    XCTAssertTrue(manual.event.isSignaled())
    XCTAssertEqual(manual.event.wait(thread: 1, context: 10), .signaled)
    XCTAssertTrue(manual.event.tryWait())
    XCTAssertTrue(manual.event.isSignaled())

    let automatic = try XCTUnwrap(EventFixture(mode: .autoReset, signaled: true))
    XCTAssertEqual(automatic.event.wait(thread: 0, context: 1), .invalid)
    XCTAssertTrue(automatic.event.isSignaled())
    XCTAssertEqual(automatic.event.wait(thread: 1, context: 10), .signaled)
    XCTAssertFalse(automatic.event.isSignaled())
    XCTAssertFalse(automatic.event.tryWait())
    XCTAssertEqual(
      automatic.event.snapshot(),
      KernelEventSnapshot(signaled: false, manualReset: false, queued: 0))
  }

  func testManualSetReleasesCompleteFifoBatchAndStaysLatchedUntilReset() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset))
    for thread in UInt64(1)...4 {
      guard case .queued = fixture.event.wait(thread: thread, context: thread * 100) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.event.set { wake in wakes.append(wake) },
      .set(grants: 4, latched: true))
    XCTAssertEqual(wakes.map(\.thread), [1, 2, 3, 4])
    XCTAssertEqual(wakes.map(\.context), [100, 200, 300, 400])
    XCTAssertEqual(
      fixture.event.snapshot(),
      KernelEventSnapshot(signaled: true, manualReset: true, queued: 0))

    XCTAssertEqual(fixture.event.set(), .alreadySignaled)
    XCTAssertEqual(fixture.event.wait(thread: 9, context: 900), .signaled)
    XCTAssertTrue(fixture.event.isSignaled())
    XCTAssertTrue(fixture.event.reset())
    XCTAssertFalse(fixture.event.reset())
    XCTAssertFalse(fixture.event.isSignaled())
    guard case .queued = fixture.event.wait(thread: 10, context: 1_000) else {
      return XCTFail("post-reset wait did not queue")
    }
  }

  func testAutoResetSignalIsDirectTransferOrExactlyOneLatchedToken() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .autoReset))
    guard case .queued = fixture.event.wait(thread: 1, context: 100) else {
      return XCTFail("waiter did not queue")
    }
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.event.set { wake in wakes.append(wake) },
      .set(grants: 1, latched: false))
    XCTAssertEqual(wakes.map(\.thread), [1])
    XCTAssertFalse(fixture.event.isSignaled())
    XCTAssertEqual(fixture.event.queuedCount(), 0)

    XCTAssertEqual(fixture.event.set(), .set(grants: 0, latched: true))
    XCTAssertEqual(fixture.event.set(), .alreadySignaled)
    XCTAssertTrue(fixture.event.tryWait())
    XCTAssertFalse(fixture.event.tryWait())
    XCTAssertFalse(fixture.event.isSignaled())
  }

  func testAutoResetFifoOrderSurvivesCancellationOfMiddleWaiter() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .autoReset))
    var tickets: [EventTicket] = []
    for thread in UInt64(1)...4 {
      guard case .queued(let ticket) = fixture.event.wait(
        thread: thread, context: thread * 100)
      else { return XCTFail("waiter \(thread) did not queue") }
      tickets.append(ticket)
    }
    XCTAssertTrue(fixture.event.cancel(tickets[1]))

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.event.set { wake in wakes.append(wake) },
      .set(grants: 1, latched: false))
    XCTAssertEqual(
      fixture.event.set { wake in wakes.append(wake) },
      .set(grants: 1, latched: false))
    XCTAssertEqual(wakes.map(\.thread), [1, 3])
    XCTAssertEqual(wakes.map(\.context), [100, 300])
    XCTAssertEqual(fixture.event.snapshot().queued, 1)

    XCTAssertEqual(fixture.event.set(), .set(grants: 1, latched: false))
    XCTAssertEqual(fixture.event.snapshot().queued, 0)
    XCTAssertFalse(fixture.event.isSignaled())
  }

  func testResetNeverRetractsCommittedWaiter() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset))
    guard case .queued = fixture.event.wait(thread: 1, context: 100) else {
      return XCTFail("waiter did not queue")
    }
    XCTAssertFalse(fixture.event.reset())
    XCTAssertEqual(fixture.event.snapshot().queued, 1)

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.event.set { wake in wakes.append(wake) },
      .set(grants: 1, latched: true))
    XCTAssertEqual(wakes.map(\.thread), [1])
    XCTAssertEqual(fixture.event.snapshot().queued, 0)
  }

  func testFullStorageAndCancellationRaceEvidenceAreExact() throws {
    let fixture = try XCTUnwrap(EventFixture(capacity: 1, mode: .autoReset))
    guard case .queued(let ticket) = fixture.event.wait(thread: 1, context: 100) else {
      return XCTFail("first waiter did not queue")
    }
    XCTAssertEqual(fixture.event.wait(thread: 2, context: 200), .full)
    XCTAssertEqual(fixture.event.snapshot().queued, 1)

    XCTAssertTrue(fixture.event.cancel(ticket))
    XCTAssertEqual(fixture.event.set(), .set(grants: 0, latched: true))
    XCTAssertTrue(fixture.event.tryWait())

    guard case .queued(let granted) = fixture.event.wait(thread: 3, context: 300) else {
      return XCTFail("second waiter did not queue")
    }
    XCTAssertEqual(fixture.event.set(), .set(grants: 1, latched: false))
    XCTAssertFalse(fixture.event.cancel(granted))
    XCTAssertFalse(fixture.event.isSignaled())
  }

  func testInterruptFormsMaskExactlyTheirPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    guard case .queued(let ticket) = fixture.event.waitInterrupts(
      thread: 1, context: 100, mask: mask, restore: restore)
    else { return XCTFail("waiter did not queue") }
    XCTAssertEqual(
      fixture.event.setInterrupts(mask: mask, restore: restore),
      .set(grants: 1, latched: true))
    XCTAssertFalse(fixture.event.cancelInterrupts(ticket, mask: mask, restore: restore))
    XCTAssertTrue(fixture.event.isSignaledInterrupts(mask: mask, restore: restore))
    XCTAssertTrue(fixture.event.resetInterrupts(mask: mask, restore: restore))
    XCTAssertFalse(fixture.event.tryWaitInterrupts(mask: mask, restore: restore))
    XCTAssertEqual(
      fixture.event.snapshotInterrupts(mask: mask, restore: restore),
      KernelEventSnapshot(signaled: false, manualReset: true, queued: 0))
    guard case .queued = fixture.event.waitInterrupts(
      thread: 2, context: 200, mask: mask, restore: restore)
    else { return XCTFail("second waiter did not queue") }

    XCTAssertEqual(events, [
      "mask", "restore:77",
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
    let fixture = try XCTUnwrap(EventFixture(capacity: 1, mode: .autoReset))
    var machine = EventMachine()
    machine.waitEnds = [.timeout]
    XCTAssertEqual(
      fixture.event.waitBlocking(
        thread: 1, context: 100, deadline: 12, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(fixture.event.snapshot().queued, 0)

    guard case .queued = fixture.event.wait(thread: 2, context: 200) else {
      return XCTFail("fixture waiter did not queue")
    }
    machine.waitEnds = []
    XCTAssertEqual(
      fixture.event.waitBlocking(thread: 3, context: 300, machine: &machine),
      .full)
    XCTAssertEqual(machine.waitParks.count, 1)
  }

  func testBlockingSignalBeforeTimeoutIsSignaledAndWakeIsForwarded() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .autoReset))
    var machine = EventMachine()
    machine.onParkWait = { machine, _ in
      XCTAssertEqual(
        fixture.event.set { wake in machine.wakeWait(wake) },
        .set(grants: 1, latched: false))
      return .timeout
    }
    XCTAssertEqual(
      fixture.event.waitBlocking(
        thread: 1, context: 100, deadline: 12, machine: &machine),
      .signaled)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 100)
    XCTAssertEqual(fixture.event.snapshot().queued, 0)
    XCTAssertFalse(fixture.event.isSignaled())
  }

  func testBlockingSetWakesManualBatchInFifoOrder() throws {
    let waiters = 32
    let fixture = try XCTUnwrap(
      EventFixture(capacity: waiters, mode: .manualReset))
    for index in 0..<waiters {
      guard case .queued = fixture.event.wait(
        thread: UInt64(index + 1), context: UInt64(500 + index))
      else { return XCTFail("waiter did not queue") }
    }
    var machine = EventMachine()
    XCTAssertEqual(
      fixture.event.setBlocking(machine: &machine),
      .set(grants: UInt32(waiters), latched: true))
    XCTAssertEqual(machine.wakes.map(\.thread), (1...waiters).map { UInt64($0) })
    XCTAssertEqual(machine.wakes.map(\.context), (500..<(500 + waiters)).map { UInt64($0) })
    XCTAssertTrue(machine.waitParks.isEmpty)
  }

  func testConcurrentAutoResetWaitsConsumeExactlyOneLatchedSignalAtScale() throws {
    let attempts = 256
    let fixture = try XCTUnwrap(
      EventFixture(capacity: attempts, mode: .autoReset, signaled: true))
    let results = EventWaitResults()
    DispatchQueue.concurrentPerform(iterations: attempts) { index in
      results.record(fixture.event.wait(
        thread: UInt64(index + 1), context: UInt64(1_000 + index)))
    }
    let counts = results.counts()
    XCTAssertEqual(counts.signaled, 1)
    XCTAssertEqual(counts.queued, attempts - 1)
    XCTAssertEqual(counts.other, 0)
    XCTAssertEqual(
      fixture.event.snapshot(),
      KernelEventSnapshot(signaled: false, manualReset: false, queued: attempts - 1))
  }

  func testFixedStorageManualReleaseIsFifoAtScale() throws {
    let waiters = 128
    let fixture = try XCTUnwrap(
      EventFixture(capacity: waiters, mode: .manualReset))
    for index in 0..<waiters {
      let thread = UInt64(index + 1)
      guard case .queued = fixture.event.wait(
        thread: thread, context: 1_000 + thread)
      else { return XCTFail("waiter \(thread) did not queue") }
    }
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.event.set { wake in wakes.append(wake) },
      .set(grants: UInt32(waiters), latched: true))
    XCTAssertEqual(wakes.map(\.thread), (1...waiters).map { UInt64($0) })
    XCTAssertEqual(
      fixture.event.snapshot(),
      KernelEventSnapshot(signaled: true, manualReset: true, queued: 0))
  }
}
