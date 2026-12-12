import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private struct ScopedLatchFailure: Error {}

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

/// Sendable host-test storage for one latch admission result produced on a
/// contending thread. The primitive itself remains fixed noncopyable storage.
private final class LatchWaitResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: LatchWaitResult?

  func store(_ result: LatchWaitResult) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> LatchWaitResult? {
    lock.lock()
    let result = value
    lock.unlock()
    return result
  }
}

/// Sendable host-test storage for handing a started thread back to the test
/// after a scripted machine edge starts it.
private final class LatchThreadBox: @unchecked Sendable {
  private let lock = NSLock()
  private var thread: Thread?

  func store(_ value: Thread) {
    lock.lock()
    thread = value
    lock.unlock()
  }

  func load() -> Thread? {
    lock.lock()
    let value = thread
    lock.unlock()
    return value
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

  /// A scoped latch observation runs its body only after the permanent open
  /// edge. Timeout and invalid admission preserve exact refusal evidence and
  /// never manufacture a body execution.
  func testScopedLatchWaitRunsBodyOnlyAfterOpen() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 2, count: 1))
    var machine = LatchMachine()
    var bodyRuns = 0
    var openOnPark = true
    machine.onParkWait = { _, _ in
      guard openOnPark else { return .woken }
      openOnPark = false
      XCTAssertEqual(fixture.latch.countDown(), .opened(releases: 1))
      return .woken
    }

    let result: BlockingScopedLatchWaitResult<Int> = fixture.latch.withWaitBlocking(
      thread: 1, context: 101, machine: &machine
    ) {
      bodyRuns += 1
      XCTAssertEqual(fixture.latch.snapshot().remaining, 0)
      return 42
    }
    guard case .open(let value) = consume result else {
      return XCTFail("scoped latch wait did not preserve open evidence")
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)

    let closed = try XCTUnwrap(LatchFixture(capacity: 2, count: 1))
    machine.onParkWait = nil
    machine.waitEnds = [.timeout]
    let timedOut: BlockingScopedLatchWaitResult<Int> = closed.latch.withWaitBlocking(
      thread: 2, context: 102, deadline: 9, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .timeout = consume timedOut else {
      return XCTFail("timeout did not preserve exact scoped latch refusal")
    }
    XCTAssertEqual(
      closed.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 1, queued: 0))

    let invalid: BlockingScopedLatchWaitResult<Int> = closed.latch.withWaitBlocking(
      thread: 0, context: 103, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped latch wait was not invalid")
    }
    XCTAssertEqual(bodyRuns, 1)
  }

  /// A throwing latch observation body escapes after exactly-once wait
  /// resolution; no count-down event is restored and no synthetic waiter is
  /// reinserted.
  func testScopedLatchWaitThrowingBodyPerformsNoCompensation() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 1))
    var machine = LatchMachine()
    machine.onParkWait = { _, _ in
      _ = fixture.latch.countDown()
      return .woken
    }
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedLatchWaitResult<Int> =
        try fixture.latch.withWaitBlocking(thread: 1, context: 101, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedLatchFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped latch observation returned normally")
    } catch {
      XCTAssertTrue(error is ScopedLatchFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 0, queued: 0))
  }

  /// Interrupt-safe scoped latch observation masks admission but neither the
  /// scheduler park nor the arbitrary body.
  func testScopedLatchWaitInterruptsMaskAdmissionButNotBody() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 1))
    var machine = LatchMachine()
    machine.onParkWait = { _, _ in
      _ = fixture.latch.countDown()
      return .woken
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 59
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedLatchWaitResult<Int> =
      fixture.latch.withWaitBlockingInterrupts(
        thread: 1, context: 101, machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 8
      }
    guard case .open(let value) = consume result else {
      return XCTFail("masked scoped latch wait did not open")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(events, ["mask", "restore:59", "body"])
    XCTAssertEqual(machine.waitParks.count, 1)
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

  /// A batch is atomic prefix consumption, not a convenience loop that can
  /// stop halfway or open repeatedly. Events beyond the open edge are exact
  /// extras, and the already committed FIFO release batch is published once.
  func testCountDownBatchConsumesExactPrefixAndOpensOnce() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 2, count: 5))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.latch.wait(thread: thread, context: 100 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }

    XCTAssertEqual(
      fixture.latch.countDownBatch(count: 3),
      .counted(consumed: 3, remaining: 2))
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.latch.countDownBatch(count: 4, release: { wakes.append($0) }),
      .opened(consumed: 2, releases: 2))
    XCTAssertEqual(wakes.map(\.thread), [1, 2])
    XCTAssertEqual(fixture.latch.countDownBatch(count: 7), .alreadyOpen)
    XCTAssertEqual(fixture.latch.countDownBatch(count: 0), .invalid)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 5, remaining: 0, queued: 0))
    XCTAssertEqual(fixture.latch.wait(thread: 3, context: 103), .open)
  }

  /// The scheduler-forwarding batch form publishes exactly the release batch
  /// of the primitive edge. Prefix consumption still stops at opening, and
  /// the machine receives the committed waiters in FIFO order rather than one
  /// synthetic batch token.
  func testCountDownBatchBlockingForwardsExactFifoReleaseBatch() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 3, count: 4))
    for thread in UInt64(1)...UInt64(3) {
      guard case .queued = fixture.latch.wait(thread: thread, context: 300 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var machine = LatchMachine()

    XCTAssertEqual(
      fixture.latch.countDownBatchBlocking(count: 2, machine: &machine),
      .counted(consumed: 2, remaining: 2))
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(
      fixture.latch.countDownBatchBlocking(count: 5, machine: &machine),
      .opened(consumed: 2, releases: 3))
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2, 3])
    XCTAssertEqual(machine.wakes.map(\.context), [301, 302, 303])
    XCTAssertEqual(machine.events, ["wake1", "wake2", "wake3"])
  }

  /// The interrupt-safe scheduler-forwarding batch keeps one exact mask pair
  /// around the complete prefix/open/release edge while still forwarding each
  /// waiter's exact evidence.
  func testCountDownBatchBlockingInterruptsForwardsInsideOneMaskPair() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 2, count: 2))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.latch.wait(thread: thread, context: 400 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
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
      fixture.latch.countDownBatchBlockingInterrupts(
        count: 4, machine: &machine, mask: mask, restore: restore),
      .opened(consumed: 2, releases: 2))
    XCTAssertEqual(events, ["mask", "restore:77"])
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2])
  }

  /// Mixed single and batch countdowns behave exactly as an independent
  /// prefix-consumption reference model over the same operation sequence.
  /// The comparison is behavioral: remaining count, open edge, release count
  /// and post-open rejection all agree rather than merely matching a constant.
  func testCountDownBatchParityWithIndependentSingleEventModel() throws {
    let initial: UInt64 = 113
    let fixture = try XCTUnwrap(LatchFixture(capacity: 3, count: initial))
    for thread in UInt64(1)...UInt64(3) {
      guard case .queued = fixture.latch.wait(thread: thread, context: 200 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var modelRemaining = initial
    var modelOpen = false
    var modelReleases: UInt32 = 0
    var actualReleases: UInt32 = 0
    var seed: UInt64 = 0x9E37_79B9

    while !modelOpen {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1
      let batch = UInt32((seed >> 32) % 9) + 1
      let before = modelRemaining
      var wakes: UInt32 = 0
      let result = fixture.latch.countDownBatch(
        count: batch,
        release: { _ in wakes += 1 })
      let consumed = UInt32(truncatingIfNeeded: min(UInt64(batch), before))
      modelRemaining = before - UInt64(consumed)
      if modelRemaining == 0 {
        modelOpen = true
        modelReleases = 3
        guard case .opened(let actualConsumed, let releases) = result else {
          return XCTFail("model opened but batch did not: \(result)")
        }
        XCTAssertEqual(actualConsumed, consumed)
        actualReleases = releases
      } else {
        XCTAssertEqual(result, .counted(consumed: consumed, remaining: modelRemaining))
      }
    }

    XCTAssertEqual(actualReleases, modelReleases)
    XCTAssertEqual(fixture.latch.countDown(), .alreadyOpen)
    XCTAssertEqual(fixture.latch.countDownBatch(count: 1), .alreadyOpen)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: initial, remaining: 0, queued: 0))
  }

  /// The masked batch form uses one architecture token pair for the complete
  /// accounting and release edge, rather than one pair for every event in the
  /// producer batch.
  func testCountDownBatchInterruptsMaskOneCompleteBatchEdge() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 3))
    guard case .queued = fixture.latch.wait(thread: 1, context: 101) else {
      return XCTFail("wait did not queue")
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.latch.countDownBatchInterrupts(
        count: 5, mask: mask, restore: restore),
      .opened(consumed: 3, releases: 1))
    XCTAssertEqual(events, ["mask", "restore:91"])
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 3, remaining: 0, queued: 0))
  }

  /// A scoped count-down pairs the body result with exact publication
  /// evidence on normal return. When the body throws, the same one event is
  /// still consumed before the error escapes; the latch cannot remain
  /// stranded because producer work failed after representing one fan-in unit.
  func testScopedCountDownReturnsEvidenceAndPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 2))
    var machine = LatchMachine()

    let result: BlockingScopedLatchCountDownResult<Int> =
      fixture.latch.withCountDownBlocking(machine: &machine) {
        XCTAssertEqual(fixture.latch.snapshot().remaining, 2)
        return 17
      }
    switch consume result {
    case .counted(let value, remaining: let remaining):
      XCTAssertEqual(value, 17)
      XCTAssertEqual(remaining, 1)
    default:
      XCTFail("first scoped count-down did not preserve counted evidence")
    }
    XCTAssertEqual(fixture.latch.snapshot().remaining, 1)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedLatchCountDownResult<Int> =
        try fixture.latch.withCountDownBlocking(machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedLatchFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped count-down body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedLatchFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    // The throwing body's deferred event was the final one: the latch opened
    // even though no result exists to carry that publication evidence.
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 2, remaining: 0, queued: 0))

    // An extra scoped producer still runs its body, but its exact evidence is
    // post-open rather than another consumed count.
    var extraBodyRuns = 0
    let extra: BlockingScopedLatchCountDownResult<Int> =
      fixture.latch.withCountDownBlocking(machine: &machine) {
        extraBodyRuns += 1
        return 4
      }
    guard case .alreadyOpen(let extraValue) = consume extra else {
      return XCTFail("post-open scoped count-down did not preserve already-open evidence")
    }
    XCTAssertEqual(extraValue, 4)
    XCTAssertEqual(extraBodyRuns, 1)
    XCTAssertEqual(fixture.latch.snapshot().remaining, 0)
  }

  /// The opening scoped event forwards the exact FIFO release batch through
  /// the scheduler machine before the scoped result returns. The result
  /// carries both the body value and that same open-edge evidence.
  func testScopedCountDownOpeningReleasesWaiterThroughMachine() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 2, count: 1))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.latch.wait(thread: thread, context: 500 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var machine = LatchMachine()

    let result: BlockingScopedLatchCountDownResult<Int> =
      fixture.latch.withCountDownBlocking(machine: &machine) { 23 }
    guard case .opened(let value, releases: let releases) = consume result else {
      return XCTFail("final scoped count-down did not preserve open evidence")
    }
    XCTAssertEqual(value, 23)
    XCTAssertEqual(releases, 2)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.wakes.map(\.context), [501, 502])
    XCTAssertEqual(machine.events, ["wake1", "wake2"])
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 0, queued: 0))
  }

  /// The interrupt-safe single-event scope has no admission edge: the body is
  /// entirely outside the architecture mask, and exactly one mask pair covers
  /// the deferred publication. A throwing body uses the same masked publication
  /// edge before its error escapes.
  func testScopedCountDownInterruptsMaskPublicationOnly() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 2))
    var machine = LatchMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedLatchCountDownResult<Int> =
      fixture.latch.withCountDownBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 6
      }
    guard case .counted(let value, remaining: let remaining) = consume result else {
      return XCTFail("masked scoped count-down did not preserve counted evidence")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(remaining, 1)
    XCTAssertEqual(events, ["mask", "restore:91"])

    do {
      let throwing: BlockingScopedLatchCountDownResult<Void> =
        try fixture.latch.withCountDownBlockingInterrupts(
          machine: &machine, mask: mask, restore: restore
        ) {
          XCTAssertEqual(events, ["mask", "restore:91"])
          throw ScopedLatchFailure()
        }
      _ = consume throwing
      XCTFail("throwing masked scoped count-down returned normally")
    } catch {
      XCTAssertTrue(error is ScopedLatchFailure)
    }
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
    ])
    XCTAssertEqual(fixture.latch.snapshot().remaining, 0)
  }

  /// A scoped batch validates its event count before running the body. For a
  /// valid batch the result preserves exact prefix consumption: events beyond
  /// the open edge are unneeded, and the machine receives every frozen FIFO
  /// release before the value escapes.
  func testScopedCountDownBatchPreservesPrefixEvidenceAndReleaseBatch() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 2, count: 3))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.latch.wait(thread: thread, context: 600 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var machine = LatchMachine()

    var invalidBodyRuns = 0
    let invalid: BlockingScopedLatchCountDownBatchResult<Int> =
      fixture.latch.withCountDownBatchBlocking(count: 0, machine: &machine) {
        invalidBodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("zero scoped batch was not invalid")
    }
    XCTAssertEqual(invalidBodyRuns, 0)
    XCTAssertEqual(fixture.latch.snapshot().remaining, 3)

    let result: BlockingScopedLatchCountDownBatchResult<Int> =
      fixture.latch.withCountDownBatchBlocking(count: 5, machine: &machine) {
        XCTAssertEqual(fixture.latch.snapshot().remaining, 3)
        return 29
      }
    guard case .opened(
      let value, consumed: let consumed, releases: let releases) = consume result
    else {
      return XCTFail("scoped batch did not preserve exact opening prefix evidence")
    }
    XCTAssertEqual(value, 29)
    XCTAssertEqual(consumed, 3)
    XCTAssertEqual(releases, 2)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.wakes.map(\.context), [601, 602])
    XCTAssertEqual(fixture.latch.snapshot().remaining, 0)
  }

  /// A throwing batch body publishes its complete batch before the error
  /// escapes. The interrupt form keeps the arbitrary body outside the mask
  /// and uses one token pair for the serialized publication edge.
  func testScopedCountDownBatchThrowsAfterPublicationAndInterruptMaskIsExact() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 4))
    var machine = LatchMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedLatchCountDownBatchResult<Int> =
        try fixture.latch.withCountDownBatchBlockingInterrupts(
          count: 3, machine: &machine, mask: mask, restore: restore
        ) { () -> Int in
          bodyRuns += 1
          XCTAssertTrue(events.isEmpty)
          throw ScopedLatchFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped batch returned normally")
    } catch {
      XCTAssertTrue(error is ScopedLatchFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(events, ["mask", "restore:77"])
    XCTAssertEqual(fixture.latch.snapshot().remaining, 1)

    let result: BlockingScopedLatchCountDownBatchResult<Int> =
      fixture.latch.withCountDownBatchBlockingInterrupts(
        count: 4, machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertEqual(events, ["mask", "restore:77"])
        return 8
      }
    guard case .opened(
      let value, consumed: let consumed, releases: let releases) = consume result
    else {
      return XCTFail("final scoped interrupt batch did not open")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(consumed, 1)
    XCTAssertEqual(releases, 0)
    XCTAssertEqual(events, [
      "mask", "restore:77",
      "mask", "restore:77",
    ])
    XCTAssertEqual(fixture.latch.snapshot().remaining, 0)
  }

  /// Batch countdown is the high-throughput fan-in edge: fixed producer
  /// batches cost one outer accounting edge per batch rather than one per
  /// event, while remaining below the opening edge for repeatable measurement.
  func testCountDownBatchTurnoverBenchmarkAtFixedBatchScale() throws {
    let batchCount = 64
    let fixture = try XCTUnwrap(
      LatchFixture(capacity: 1, count: UInt64(batchCount) * 1_000_000))
    measure {
      for _ in 0..<256 {
        guard case .counted = fixture.latch.countDownBatch(count: UInt32(batchCount)) else {
          XCTFail("batch countdown unexpectedly reached the open edge")
          return
        }
      }
    }
    XCTAssertNotEqual(fixture.latch.snapshot().remaining, 0)
  }

  func testCountDownAdmissionBenchmarkAtFixedStorageScale() throws {
    // A latch is single-use, so the producer hot edge is measured below the
    // opening count: every operation is the full counted fan-in edge rather
    // than the cheaper post-open rejection.
    let fanIn = 256
    let fixture = try XCTUnwrap(
      LatchFixture(capacity: 1, count: UInt64(fanIn) * 1_000_000))
    measure {
      for _ in 0..<fanIn {
        XCTAssertNotEqual(fixture.latch.countDown(), .alreadyOpen)
      }
    }
  }

  func testWaitAdmissionCancellationTurnoverBenchmarkAtFixedStorageScale() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 1, count: 1))
    guard case .queued(let initial) = fixture.latch.wait(thread: 1, context: 10) else {
      return XCTFail("initial wait did not queue")
    }
    var ticket = initial
    var failed = false
    measure {
      for round in 0..<256 {
        guard fixture.latch.cancel(ticket) else {
          failed = true
          continue
        }
        guard case .queued(let replacement) = fixture.latch.wait(
          thread: 1, context: UInt64(20_000 + round))
        else {
          failed = true
          continue
        }
        ticket = replacement
      }
    }
    XCTAssertFalse(failed)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 1, queued: 1))
  }

  /// The caller-shaped pause belongs to the short internal state gate, not to
  /// waiting for the open edge. Starting the contender only after release
  /// publication is already inside that gate makes the race exact: its wait
  /// admission can make progress only through the shaped spinlock retry.
  func testStateGatePauseShapesContentionOnly() throws {
    let fixture = try XCTUnwrap(LatchFixture(count: 2))
    var fastPauses = 0
    XCTAssertEqual(
      fixture.latch.countDown(pause: { fastPauses += 1 }),
      .counted(remaining: 1))
    XCTAssertEqual(fastPauses, 0)
    let batchFixture = try XCTUnwrap(LatchFixture(count: 4))
    var batchFastPauses = 0
    XCTAssertEqual(
      batchFixture.latch.countDownBatch(
        pause: { batchFastPauses += 1 }, count: 2),
      .counted(consumed: 2, remaining: 2))
    XCTAssertEqual(batchFastPauses, 0)
    guard case .queued = fixture.latch.wait(thread: 1, context: 10) else {
      return XCTFail("first waiter did not queue")
    }

    let pauses = Atomic<Int>(0)
    let result = LatchWaitResultBox()
    let contender = Thread {
      result.store(fixture.latch.wait(
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 2, context: 20))
    }
    var observedPauseInsideGate = false
    XCTAssertEqual(
      fixture.latch.countDown(release: { _ in
        contender.start()
        var spins = 0
        while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = pauses.load(ordering: .relaxed) != 0
      }),
      .opened(releases: 1))
    while !contender.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    guard case .open = try XCTUnwrap(result.load()) else {
      return XCTFail("gate contender did not observe the open latch")
    }
  }

  /// Blocking timeout resolution re-enters the same primitive gate after the
  /// machine resumes. An auxiliary release publication holds that gate until
  /// the timeout path's pause is observed. The open edge then wins the
  /// cancellation exactly as production semantics require, while the observed
  /// pause proves that resolution re-entered the shaped gate.
  func testBlockingCancellationForwardsPauseToStateGate() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 3, count: 1))
    guard case .queued = fixture.latch.wait(thread: 3, context: 30) else {
      return XCTFail("auxiliary waiter did not queue")
    }

    let pauses = Atomic<Int>(0)
    let holderInsideGate = Atomic<Int>(0)
    let observedPauseInsideGate = Atomic<Int>(0)
    let holderBox = LatchThreadBox()
    var machine = LatchMachine()
    machine.waitEnds = [.timeout]
    machine.onParkWait = { _, _ in
      let holder = Thread {
        _ = fixture.latch.countDown(release: { _ in
          holderInsideGate.store(1, ordering: .relaxed)
          var spins = 0
          while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
            spins += 1
          }
          if pauses.load(ordering: .relaxed) != 0 {
            observedPauseInsideGate.store(1, ordering: .relaxed)
          }
        })
      }
      holderBox.store(holder)
      holder.start()
      var spins = 0
      while holderInsideGate.load(ordering: .relaxed) == 0, spins < 10_000_000 {
        spins += 1
      }
      return .timeout
    }

    XCTAssertEqual(
      fixture.latch.waitBlocking(
        thread: 2, context: 20,
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        machine: &machine),
      .open)
    let holder = try XCTUnwrap(holderBox.load())
    while !holder.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertEqual(holderInsideGate.load(ordering: .relaxed), 1)
    XCTAssertEqual(observedPauseInsideGate.load(ordering: .relaxed), 1)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(
      fixture.latch.snapshot(),
      KernelLatchSnapshot(count: 1, remaining: 0, queued: 0))
  }
}
