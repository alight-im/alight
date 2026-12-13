import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private struct ScopedEventFailure: Error {}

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

/// Sendable host-test storage for one event admission result produced on a
/// contending thread. The primitive itself remains fixed noncopyable storage.
private final class EventWaitResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: EventWaitResult?

  func store(_ result: EventWaitResult) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> EventWaitResult? {
    lock.lock()
    let result = value
    lock.unlock()
    return result
  }
}

/// Sendable host-test storage for handing a started thread back to the test
/// after a scripted machine edge starts it.
private final class EventThreadBox: @unchecked Sendable {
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

  /// Scoped nonblocking observation consumes exactly one auto-reset token
  /// before its body and pairs the body result with signaled evidence. Once
  /// the token is gone, unsignaled evidence runs no body and manufactures no
  /// waiter.
  func testScopedTryWaitConsumesAutoResetTokenBeforeBody() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .autoReset, signaled: true))
    var bodyRuns = 0

    let signaled: KernelEventScopedTryWaitResult<Int> = fixture.event.withTryWait {
      bodyRuns += 1
      XCTAssertFalse(fixture.event.isSignaled())
      return 42
    }
    guard case .signaled(let value) = consume signaled else {
      return XCTFail("signaled scoped try wait did not complete")
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertFalse(fixture.event.isSignaled())

    let unsignaled: KernelEventScopedTryWaitResult<Int> = fixture.event.withTryWait {
      bodyRuns += 1
      return 1
    }
    guard case .unsignaled = consume unsignaled else {
      return XCTFail("unsignaled scoped try wait did not preserve exact evidence")
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.event.snapshot().queued, 0)
  }

  /// Manual-reset scoped observation is non-destructive: every scoped
  /// observer sees the same latched signal until an explicit reset edge.
  func testScopedTryWaitManualResetObservesWithoutConsuming() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset, signaled: true))

    for round in 0..<2 {
      let result: KernelEventScopedTryWaitResult<Int> = fixture.event.withTryWait {
        XCTAssertTrue(fixture.event.isSignaled())
        return round
      }
      guard case .signaled(let value) = consume result else {
        return XCTFail("manual scoped try wait did not observe the signal")
      }
      XCTAssertEqual(value, round)
      XCTAssertTrue(fixture.event.isSignaled())
    }
    XCTAssertTrue(fixture.event.reset())
    let unsignaled: KernelEventScopedTryWaitResult<Int> = fixture.event.withTryWait { 1 }
    guard case .unsignaled = consume unsignaled else {
      return XCTFail("reset manual event remained visible to scoped try wait")
    }
  }

  /// A throwing auto-reset consumer does not compensate-publish the token:
  /// consumption completed before the body and reinserting a token would
  /// manufacture a second signal edge.
  func testScopedTryWaitThrowingBodyConsumesWithoutCompensation() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .autoReset, signaled: true))
    var bodyRuns = 0

    do {
      let throwing: KernelEventScopedTryWaitResult<Int> = try fixture.event.withTryWait { () -> Int in
        bodyRuns += 1
        throw ScopedEventFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped try wait body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedEventFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertFalse(fixture.event.isSignaled())
    XCTAssertEqual(fixture.event.snapshot().queued, 0)
  }

  /// The interrupt-safe scoped try edge restores before the arbitrary body.
  /// Successful consumption is atomic inside the mask, but consumer work is
  /// never part of that architecture-masked interval.
  func testScopedTryWaitInterruptsRestoresBeforeBody() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .autoReset, signaled: true))
    var events: [String] = []
    let result: KernelEventScopedTryWaitResult<Int> = fixture.event.withTryWaitInterrupts(
      mask: {
        events.append("mask")
        return 31
      },
      restore: { token in
        events.append(token == 31 ? "restore" : "wrong-token")
      }
    ) {
      events.append("body")
      return 7
    }
    guard case .signaled(let value) = consume result else {
      return XCTFail("interrupt scoped try wait did not complete")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(events, ["mask", "restore", "body"])
    XCTAssertFalse(fixture.event.isSignaled())
  }

  /// Manual-reset scoped nonblocking observation is a fixed gate round trip:
  /// the signal remains latched, so every rotation measures the same steady
  /// state with no queue insertion, wake publication or compensation edge.
  func testScopedTryWaitManualObservationTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset, signaled: true))
    var sections = 0
    var failed = false
    measure {
      for _ in 0..<100_000 {
        let section: KernelEventScopedTryWaitResult<Void> = fixture.event.withTryWait {}
        guard case .signaled = consume section else {
          failed = true
          continue
        }
        sections &+= 1
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertTrue(fixture.event.isSignaled())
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

  /// A scoped event observation runs its body only after exact signal
  /// evidence. Timeout and invalid admission preserve refusal evidence and
  /// never manufacture a body execution.
  func testScopedEventWaitRunsBodyOnlyAfterSignal() throws {
    let fixture = try XCTUnwrap(EventFixture(capacity: 2, mode: .autoReset))
    var machine = EventMachine()
    var bodyRuns = 0
    var signalOnPark = true
    machine.onParkWait = { machine, _ in
      guard signalOnPark else { return .woken }
      signalOnPark = false
      XCTAssertEqual(
        fixture.event.set { wake in machine.wakeWait(wake) },
        .set(grants: 1, latched: false))
      return .woken
    }

    let result: BlockingScopedEventWaitResult<Int> = fixture.event.withWaitBlocking(
      thread: 1, context: 101, machine: &machine
    ) {
      bodyRuns += 1
      XCTAssertFalse(fixture.event.isSignaled())
      return 42
    }
    guard case .signaled(let value) = consume result else {
      return XCTFail("scoped event wait did not preserve signal evidence")
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)

    let unsignaled = try XCTUnwrap(EventFixture(capacity: 2, mode: .autoReset))
    machine.onParkWait = nil
    machine.waitEnds = [.timeout]
    let timedOut: BlockingScopedEventWaitResult<Int> = unsignaled.event.withWaitBlocking(
      thread: 2, context: 102, deadline: 9, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .timeout = consume timedOut else {
      return XCTFail("timeout did not preserve exact scoped event refusal")
    }
    XCTAssertEqual(unsignaled.event.snapshot().queued, 0)

    let invalid: BlockingScopedEventWaitResult<Int> = unsignaled.event.withWaitBlocking(
      thread: 0, context: 103, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped event wait was not invalid")
    }
    XCTAssertEqual(bodyRuns, 1)
  }

  /// A throwing auto-reset observation body escapes after the signal was
  /// consumed exactly once; the scope neither republishes it nor reinserts
  /// a synthetic waiter.
  func testScopedEventWaitThrowingBodyConsumesExactlyOnce() throws {
    let fixture = try XCTUnwrap(
      EventFixture(capacity: 1, mode: .autoReset, signaled: true))
    var machine = EventMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedEventWaitResult<Int> =
        try fixture.event.withWaitBlocking(thread: 1, context: 101, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedEventFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped event observation returned normally")
    } catch {
      XCTAssertTrue(error is ScopedEventFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(
      fixture.event.snapshot(),
      KernelEventSnapshot(signaled: false, manualReset: false, queued: 0))
  }

  /// Interrupt-safe scoped event observation masks admission but neither
  /// the scheduler park nor the arbitrary body.
  func testScopedEventWaitInterruptsMaskAdmissionButNotBody() throws {
    let fixture = try XCTUnwrap(EventFixture(capacity: 1, mode: .manualReset))
    var machine = EventMachine()
    machine.onParkWait = { machine, _ in
      _ = fixture.event.set { wake in machine.wakeWait(wake) }
      return .woken
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 61
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedEventWaitResult<Int> =
      fixture.event.withWaitBlockingInterrupts(
        thread: 1, context: 101, machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 8
      }
    guard case .signaled(let value) = consume result else {
      return XCTFail("masked scoped event wait did not observe the signal")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(events, ["mask", "restore:61", "body"])
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertTrue(fixture.event.isSignaled())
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

  /// The caller-shaped pause belongs to the short internal state gate, not to
  /// waiting for a signal. Starting the contender only after wake publication
  /// is already inside that gate makes the race exact: its wait admission can
  /// make progress only through the shaped spinlock retry.
  func testStateGatePauseShapesContentionOnly() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset))
    var fastPauses = 0
    XCTAssertEqual(
      fixture.event.set(pause: { fastPauses += 1 }),
      .set(grants: 0, latched: true))
    XCTAssertEqual(fastPauses, 0)
    XCTAssertTrue(fixture.event.reset())
    let automatic = try XCTUnwrap(EventFixture(mode: .autoReset, signaled: true))
    XCTAssertTrue(automatic.event.tryWait(pause: { fastPauses += 1 }))
    XCTAssertEqual(fastPauses, 0)
    guard case .queued = fixture.event.wait(thread: 1, context: 10) else {
      return XCTFail("first waiter did not queue")
    }

    let pauses = Atomic<Int>(0)
    let result = EventWaitResultBox()
    let contender = Thread {
      result.store(fixture.event.wait(
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 2, context: 20))
    }
    var observedPauseInsideGate = false
    XCTAssertEqual(
      fixture.event.set { _ in
        contender.start()
        var spins = 0
        while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = pauses.load(ordering: .relaxed) != 0
      },
      .set(grants: 1, latched: true))
    while !contender.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    guard case .signaled = try XCTUnwrap(result.load()) else {
      return XCTFail("gate contender did not observe the manual signal")
    }
  }

  /// Blocking timeout resolution re-enters the same primitive gate after the
  /// machine resumes. An auxiliary signal publication holds that gate until
  /// the timeout path's pause is observed. Signal transfer then wins the
  /// cancellation exactly as production semantics require, while the observed
  /// pause proves that resolution re-entered the shaped gate.
  func testBlockingCancellationForwardsPauseToStateGate() throws {
    let fixture = try XCTUnwrap(EventFixture(capacity: 3, mode: .manualReset))
    guard case .queued = fixture.event.wait(thread: 3, context: 30) else {
      return XCTFail("auxiliary waiter did not queue")
    }

    let pauses = Atomic<Int>(0)
    let holderInsideGate = Atomic<Int>(0)
    let observedPauseInsideGate = Atomic<Int>(0)
    let holderBox = EventThreadBox()
    var machine = EventMachine()
    machine.waitEnds = [.timeout]
    machine.onParkWait = { _, _ in
      let holder = Thread {
        _ = fixture.event.set { _ in
          holderInsideGate.store(1, ordering: .relaxed)
          var spins = 0
          while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
            spins += 1
          }
          if pauses.load(ordering: .relaxed) != 0 {
            observedPauseInsideGate.store(1, ordering: .relaxed)
          }
        }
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
      fixture.event.waitBlocking(
        thread: 2, context: 20,
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        machine: &machine),
      .signaled)
    let holder = try XCTUnwrap(holderBox.load())
    while !holder.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertEqual(holderInsideGate.load(ordering: .relaxed), 1)
    XCTAssertEqual(observedPauseInsideGate.load(ordering: .relaxed), 1)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(
      fixture.event.snapshot(),
      KernelEventSnapshot(signaled: true, manualReset: true, queued: 0))
  }

  /// A scoped signal pairs the body result with exact publication evidence
  /// on normal return. The body runs before publication, and a manual event's
  /// complete FIFO release batch is forwarded through the scheduler machine
  /// before the scoped result escapes.
  func testScopedSignalReturnsEvidenceAndForwardsManualReleaseBatch() throws {
    let fixture = try XCTUnwrap(EventFixture(capacity: 2, mode: .manualReset))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.event.wait(thread: thread, context: 700 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var machine = EventMachine()

    let result: BlockingScopedEventSignalResult<Int> =
      fixture.event.withSignalBlocking(machine: &machine) {
        XCTAssertFalse(fixture.event.isSignaled())
        XCTAssertEqual(fixture.event.queuedCount(), 2)
        return 31
      }
    guard case .set(
      let value, grants: let grants, latched: let latched) = consume result
    else {
      return XCTFail("scoped event signal did not preserve set evidence")
    }
    XCTAssertEqual(value, 31)
    XCTAssertEqual(grants, 2)
    XCTAssertTrue(latched)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.wakes.map(\.context), [701, 702])
    XCTAssertEqual(machine.events, ["wake1", "wake2"])
    XCTAssertEqual(
      fixture.event.snapshot(),
      KernelEventSnapshot(signaled: true, manualReset: true, queued: 0))
  }

  /// A throwing scoped producer still publishes its signal before the error
  /// escapes. A later normal scope on the visible signal preserves exact
  /// already-signaled evidence rather than manufacturing another token.
  func testScopedSignalPublishesAcrossThrowAndPreservesAlreadySignaled() throws {
    let fixture = try XCTUnwrap(EventFixture(capacity: 1, mode: .autoReset))
    var machine = EventMachine()

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedEventSignalResult<Int> =
        try fixture.event.withSignalBlocking(machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedEventFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped event signal returned normally")
    } catch {
      XCTAssertTrue(error is ScopedEventFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(fixture.event.isSignaled())
    XCTAssertTrue(machine.wakes.isEmpty)

    let result: BlockingScopedEventSignalResult<Int> =
      fixture.event.withSignalBlocking(machine: &machine) {
        XCTAssertTrue(fixture.event.isSignaled())
        return 9
      }
    guard case .alreadySignaled(let value) = consume result else {
      return XCTFail("scoped republication did not preserve already-signaled evidence")
    }
    XCTAssertEqual(value, 9)
    XCTAssertTrue(fixture.event.isSignaled())
    XCTAssertEqual(fixture.event.queuedCount(), 0)
  }

  /// The interrupt-safe scoped signal keeps the body outside the architecture
  /// mask and uses one token pair for the deferred publication. The throwing
  /// path uses the same masked publication edge before its error escapes.
  func testScopedSignalInterruptsMaskPublicationOnly() throws {
    let fixture = try XCTUnwrap(EventFixture(capacity: 1, mode: .manualReset))
    var machine = EventMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 63
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedEventSignalResult<Int> =
      fixture.event.withSignalBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 12
      }
    guard case .set(
      let value, grants: let grants, latched: let latched) = consume result
    else {
      return XCTFail("masked scoped signal did not preserve set evidence")
    }
    XCTAssertEqual(value, 12)
    XCTAssertEqual(grants, 0)
    XCTAssertTrue(latched)
    XCTAssertEqual(events, ["mask", "restore:63"])

    XCTAssertTrue(fixture.event.reset())
    do {
      let throwing: BlockingScopedEventSignalResult<Void> =
        try fixture.event.withSignalBlockingInterrupts(
          machine: &machine, mask: mask, restore: restore
        ) {
          XCTAssertEqual(events, ["mask", "restore:63"])
          throw ScopedEventFailure()
        }
      _ = consume throwing
      XCTFail("throwing masked scoped signal returned normally")
    } catch {
      XCTAssertTrue(error is ScopedEventFailure)
    }
    XCTAssertEqual(events, [
      "mask", "restore:63",
      "mask", "restore:63",
    ])
    XCTAssertTrue(fixture.event.isSignaled())
  }

}
