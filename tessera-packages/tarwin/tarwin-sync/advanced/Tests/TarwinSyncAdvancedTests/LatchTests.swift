import Dispatch
import Foundation
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

/// Fixed pinned storage for one countdown latch. The reference object is only
/// the host test's pinning box; the primitive remains noncopyable and performs
/// no allocation after initialization.
private final class LatchFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelLatchState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let latch: KernelLatch

  init?(capacity: Int = 8, count: UInt64 = 2) {
    let state = UnsafeMutablePointer<KernelLatchState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelLatchState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let latch = KernelLatch(state: state, queue: consume queue, count: count)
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
    self.latch = latch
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

private final class LatchMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var wakes: [WaitWake] = []
  var onParkWait: ((LatchMachine, WaitTicket) -> BlockingParkEnd)?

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

private final class CountDownResults: @unchecked Sendable {
  private let lock = NSLock()
  private var counted = 0
  private var opened = 0
  private var other = 0

  func record(_ result: LatchCountDownResult) {
    lock.lock()
    switch result {
    case .counted: counted += 1
    case .opened: opened += 1
    case .alreadyOpen: other += 1
    }
    lock.unlock()
  }

  func counts() -> (counted: Int, opened: Int, other: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (counted, opened, other)
  }
}

final class LatchTests: XCTestCase {
  func testZeroCountAndThreadZeroAreRefused() throws {
    XCTAssertNil(LatchFixture(count: 0))
    let fixture = try XCTUnwrap(LatchFixture(count: 1))
    XCTAssertEqual(fixture.latch.wait(thread: 0, context: 10), .invalid)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 1, queued: 0))
  }

  func testFinalCountDownOpensExactFifoBatchAndLateWaitIsImmediate() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 2, count: 3))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.latch.wait(thread: thread, context: 100 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    XCTAssertEqual(fixture.latch.countDown(), .counted(remaining: 2))
    XCTAssertEqual(fixture.latch.countDown(), .counted(remaining: 1))
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 3, remaining: 1, queued: 2))

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.latch.countDown(release: { wakes.append($0) }),
      .opened(releases: 2))
    XCTAssertEqual(wakes.map(\.thread), [1, 2])
    XCTAssertEqual(wakes.map(\.context), [101, 102])
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 3, remaining: 0, queued: 0))
    XCTAssertEqual(fixture.latch.wait(thread: 3, context: 103), .open)
    XCTAssertEqual(fixture.latch.countDown(), .alreadyOpen)
  }

  func testCancellationDoesNotRestoreCountAndStaleTicketCannotRetractReusedSlot() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 2))
    guard case .queued(let cancelled) = fixture.latch.wait(thread: 1, context: 101) else {
      return XCTFail("first wait did not queue")
    }
    XCTAssertTrue(fixture.latch.cancel(cancelled))
    guard case .queued(let replacement) = fixture.latch.wait(thread: 2, context: 102) else {
      return XCTFail("cancelled fixed slot was not reusable")
    }
    XCTAssertEqual(replacement.slot, cancelled.slot)
    XCTAssertFalse(fixture.latch.cancel(cancelled))
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 2, remaining: 2, queued: 1))

    XCTAssertEqual(fixture.latch.countDown(), .counted(remaining: 1))
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.latch.countDown(release: { wakes.append($0) }),
      .opened(releases: 1))
    XCTAssertEqual(wakes.map(\.thread), [2])
  }

  func testOpenWinsLateCancellationAndFullWaitIsUncountedBackpressure() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 1))
    guard case .queued(let ticket) = fixture.latch.wait(thread: 1, context: 101) else {
      return XCTFail("first wait did not queue")
    }
    XCTAssertEqual(fixture.latch.wait(thread: 2, context: 102), .full)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 1, queued: 1))

    XCTAssertEqual(fixture.latch.countDown(), .opened(releases: 1))
    XCTAssertFalse(fixture.latch.cancel(ticket))
    XCTAssertEqual(fixture.latch.wait(thread: 2, context: 102), .open)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 0, queued: 0))
  }

  func testInterruptFormsMaskExactlyTheOuterCompositionEdges() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 2))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    guard case .queued(let ticket) = fixture.latch.waitInterrupts(
      thread: 1, context: 101, mask: mask, restore: restore)
    else { return XCTFail("masked wait did not queue") }
    XCTAssertEqual(
      fixture.latch.countDownInterrupts(mask: mask, restore: restore),
      .counted(remaining: 1))
    XCTAssertEqual(
      fixture.latch.countDownInterrupts(mask: mask, restore: restore),
      .opened(releases: 1))
    XCTAssertFalse(fixture.latch.cancelInterrupts(ticket, mask: mask, restore: restore))
    XCTAssertEqual(
      fixture.latch.snapshotInterrupts(mask: mask, restore: restore),
      KernelLatchSnapshot(count: 2, remaining: 0, queued: 0))
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
    ])
  }

  func testBlockingTimeoutAndCancellationRetractWaitsAndFullDoesNotPark() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 2))
    var machine = LatchMachine()
    machine.waitEnds = [.timeout]
    XCTAssertEqual(
      fixture.latch.waitBlocking(
        thread: 1, context: 101, deadline: 44, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 2, remaining: 2, queued: 0))

    machine.waitEnds = [.cancelled]
    XCTAssertEqual(
      fixture.latch.waitBlocking(thread: 2, context: 102, machine: &machine),
      .cancelled)
    XCTAssertEqual(machine.waitParks.count, 2)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 2, remaining: 2, queued: 0))

    guard case .queued = fixture.latch.wait(thread: 3, context: 103) else {
      return XCTFail("third wait did not queue")
    }
    machine.waitEnds = []
    XCTAssertEqual(
      fixture.latch.waitBlocking(thread: 4, context: 104, machine: &machine),
      .full)
    XCTAssertEqual(machine.waitParks.count, 2)
  }

  func testBlockingOpenBeforeTimeoutIsOpenAndWakeIsForwarded() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 1))
    var machine = LatchMachine()
    machine.onParkWait = { machine, _ in
      var releases: [WaitWake] = []
      XCTAssertEqual(
        fixture.latch.countDown(release: { releases.append($0) }),
        .opened(releases: 1))
      for release in releases { machine.wakeWait(release) }
      return .timeout
    }
    XCTAssertEqual(
      fixture.latch.waitBlocking(
        thread: 1, context: 101, deadline: 44, machine: &machine),
      .open)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 101)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 0, queued: 0))
  }

  func testBlockingInterruptTimeoutMasksAdmissionAndCancellationButNotPark() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 1))
    var machine = LatchMachine()
    machine.waitEnds = [.timeout]
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.latch.waitBlockingInterrupts(
        thread: 1, context: 101, deadline: 44, machine: &machine,
        mask: mask, restore: restore),
      .timeout)
    XCTAssertEqual(machine.events, ["park"])
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 1, queued: 0))
    XCTAssertEqual(events, [
      "mask", "restore:55",
      "mask", "restore:55",
    ])
  }

  func testCountDownBlockingForwardsOpenReleaseAndInterruptMaskingIsExact() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 1))
    guard case .queued = fixture.latch.wait(thread: 1, context: 101) else {
      return XCTFail("wait did not queue")
    }
    var machine = LatchMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.latch.countDownBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore),
      .opened(releases: 1))
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(events, ["mask", "restore:77"])
  }

  func testConcurrentCountDownsProduceExactlyOneOpenEdgeAtScale() throws {
    let count = 256
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: UInt64(count)))
    let results = CountDownResults()
    DispatchQueue.concurrentPerform(iterations: count) { _ in
      results.record(fixture.latch.countDown())
    }
    let counts = results.counts()
    XCTAssertEqual(counts.counted, count - 1)
    XCTAssertEqual(counts.opened, 1)
    XCTAssertEqual(counts.other, 0)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: UInt64(count), remaining: 0, queued: 0))
    XCTAssertEqual(fixture.latch.countDown(), .alreadyOpen)
  }

  func testFixedStorageReleaseBatchIsFifoAtScale() throws {
    let waiters = 128
    let fixture = try XCTUnwrap(LatchFixture(capacity: waiters, count: 1))
    for index in 0..<waiters {
      let thread = UInt64(index + 1)
      guard case .queued = fixture.latch.wait(thread: thread, context: 1_000 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.latch.countDown(release: { wakes.append($0) }),
      .opened(releases: UInt32(waiters)))
    XCTAssertEqual(wakes.count, waiters)
    XCTAssertEqual(wakes.map(\.thread), (1...waiters).map { UInt64($0) })
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 0, queued: 0))
  }
}
