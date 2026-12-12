import Dispatch
import Foundation
import Synchronization
import XCTest

private struct ScopedWorkFailure: Error {}

@testable import TarwinSync
@testable import TarwinSyncAdvanced

/// Fixed pinned storage for one work group. The reference object is only the
/// host test's pinning box; the primitive remains noncopyable and performs no
/// allocation after initialization.
private final class WorkGroupFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelWorkGroupState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let group: KernelWorkGroup

  init?(capacity: Int = 8, initialActive: UInt64 = 0, maximumActive: UInt64 = 16) {
    let state = UnsafeMutablePointer<KernelWorkGroupState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelWorkGroupState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let group = KernelWorkGroup(
        state: state, queue: consume queue,
        initialActive: initialActive, maximumActive: maximumActive)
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
    self.group = group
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

private final class WorkGroupMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var wakes: [WaitWake] = []
  var onParkWait: ((WorkGroupMachine, WaitTicket) -> BlockingParkEnd)?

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

private final class DoneResults: @unchecked Sendable {
  private let lock = NSLock()
  private var active = 0
  private var inactive = 0
  private var underflow = 0
  private var invalid = 0

  func record(_ result: WorkGroupDoneResult) {
    lock.lock()
    switch result {
    case .active: active += 1
    case .inactive: inactive += 1
    case .underflow: underflow += 1
    case .invalid: invalid += 1
    }
    lock.unlock()
  }

  func counts() -> (active: Int, inactive: Int, underflow: Int, invalid: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (active, inactive, underflow, invalid)
  }
}

private final class WorkGroupBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value?

  func store(_ result: Value) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

/// Sequential model used as independent evidence for the exact accounting
/// contract. It deliberately does not share implementation code with the
/// primitive's pinned-state critical sections.
private enum WorkGroupModelWaitResult: Equatable {
  case inactive
  case queued
  case full
  case invalid
}

private struct WorkGroupModel {
  var active: UInt64
  let maximum: UInt64
  var queued: [UInt64] = []

  init(initialActive: UInt64, maximum: UInt64) {
    self.active = initialActive
    self.maximum = maximum
  }

  mutating func add(count: UInt32) -> WorkGroupAddResult {
    guard count != 0 else { return .invalid }
    let increase = UInt64(count)
    guard increase <= maximum, active <= maximum - increase else { return .atMaximum }
    active += increase
    return .added(active: active)
  }

  mutating func done(count: UInt32) -> (result: WorkGroupDoneResult, wakes: [UInt64]) {
    guard count != 0 else { return (.invalid, []) }
    guard active >= UInt64(count) else { return (.underflow, []) }
    active -= UInt64(count)
    guard active == 0 else { return (.active(remaining: active), []) }
    let wakes = queued
    queued.removeAll()
    return (.inactive(releases: UInt32(wakes.count)), wakes)
  }

  mutating func wait(thread: UInt64, waiterCapacity: Int) -> WorkGroupModelWaitResult {
    guard thread != 0 else { return .invalid }
    guard active != 0 else { return .inactive }
    guard queued.count < waiterCapacity else { return .full }
    queued.append(thread)
    return .queued
  }

  mutating func cancel(thread: UInt64) -> Bool {
    guard let index = queued.firstIndex(of: thread) else { return false }
    queued.remove(at: index)
    return true
  }
}

final class WorkGroupTests: XCTestCase {
  func testInvalidGeometryAndThreadZeroAreRefused() throws {
    XCTAssertNil(WorkGroupFixture(maximumActive: 0))
    XCTAssertNil(WorkGroupFixture(initialActive: 2, maximumActive: 1))
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 1, maximumActive: 4))
    XCTAssertEqual(fixture.group.wait(thread: 0, context: 10), .invalid)
    XCTAssertEqual(fixture.group.add(count: 0), .invalid)
    XCTAssertEqual(fixture.group.done(count: 0), .invalid)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 4, active: 1, queued: 0))
  }

  func testAddAndDoneValidateCompleteBatchesWithoutPartialMutation() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 2, maximumActive: 5))
    XCTAssertEqual(fixture.group.add(count: 3), .added(active: 5))
    XCTAssertEqual(fixture.group.add(count: 1), .atMaximum)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 5, active: 5, queued: 0))

    XCTAssertEqual(fixture.group.done(count: 6), .underflow)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 5, active: 5, queued: 0))
    XCTAssertEqual(fixture.group.done(count: 2), .active(remaining: 3))
    XCTAssertEqual(fixture.group.done(count: 3), .inactive(releases: 0))
    XCTAssertEqual(fixture.group.done(), .underflow)
    XCTAssertEqual(fixture.group.add(count: 2), .added(active: 2))
  }

  func testZeroTransitionReleasesExactFifoBatchAndLaterAddReusesGroup() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 2, initialActive: 3, maximumActive: 8))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.group.wait(thread: thread, context: 100 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    XCTAssertEqual(fixture.group.done(), .active(remaining: 2))
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 8, active: 2, queued: 2))

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.group.done(count: 2, release: { wakes.append($0) }),
      .inactive(releases: 2))
    XCTAssertEqual(wakes.map(\.thread), [1, 2])
    XCTAssertEqual(wakes.map(\.context), [101, 102])
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 8, active: 0, queued: 0))
    XCTAssertEqual(fixture.group.wait(thread: 3, context: 103), .inactive)

    XCTAssertEqual(fixture.group.add(count: 2), .added(active: 2))
    guard case .queued = fixture.group.wait(thread: 3, context: 103) else {
      return XCTFail("successor-epoch wait did not queue")
    }
    wakes.removeAll()
    XCTAssertEqual(
      fixture.group.done(count: 2, release: { wakes.append($0) }),
      .inactive(releases: 1))
    XCTAssertEqual(wakes.map(\.thread), [3])
  }

  func testAddingWhileWaitersAreQueuedExtendsSameAccountingEpoch() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 1, maximumActive: 4))
    guard case .queued = fixture.group.wait(thread: 1, context: 101) else {
      return XCTFail("wait did not queue")
    }
    XCTAssertEqual(fixture.group.add(count: 2), .added(active: 3))
    XCTAssertEqual(fixture.group.done(count: 2), .active(remaining: 1))
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 4, active: 1, queued: 1))
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.group.done(release: { wakes.append($0) }),
      .inactive(releases: 1))
    XCTAssertEqual(wakes.map(\.thread), [1])
  }

  func testCancellationDoesNotRestoreWorkAndStaleTicketCannotRetractReusedSlot() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 2, maximumActive: 4))
    guard case .queued(let cancelled) = fixture.group.wait(thread: 1, context: 101) else {
      return XCTFail("first wait did not queue")
    }
    XCTAssertTrue(fixture.group.cancel(cancelled))
    guard case .queued(let replacement) = fixture.group.wait(thread: 2, context: 102) else {
      return XCTFail("cancelled fixed slot was not reusable")
    }
    XCTAssertEqual(replacement.slot, cancelled.slot)
    XCTAssertFalse(fixture.group.cancel(cancelled))
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 4, active: 2, queued: 1))

    XCTAssertEqual(fixture.group.done(), .active(remaining: 1))
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.group.done(release: { wakes.append($0) }),
      .inactive(releases: 1))
    XCTAssertEqual(wakes.map(\.thread), [2])
  }

  func testZeroTransitionWinsLateCancellationAndFullWaitIsUncountedBackpressure() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 1, maximumActive: 2))
    guard case .queued(let ticket) = fixture.group.wait(thread: 1, context: 101) else {
      return XCTFail("first wait did not queue")
    }
    XCTAssertEqual(fixture.group.wait(thread: 2, context: 102), .full)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 1, queued: 1))

    XCTAssertEqual(fixture.group.done(), .inactive(releases: 1))
    XCTAssertFalse(fixture.group.cancel(ticket))
    XCTAssertEqual(fixture.group.wait(thread: 2, context: 102), .inactive)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 0, queued: 0))
  }

  func testInterruptFormsMaskExactlyTheOuterCompositionEdges() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 2, maximumActive: 4))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    guard case .queued(let ticket) = fixture.group.waitInterrupts(
      thread: 1, context: 101, mask: mask, restore: restore)
    else { return XCTFail("masked wait did not queue") }
    XCTAssertEqual(
      fixture.group.addInterrupts(count: 1, mask: mask, restore: restore),
      .added(active: 3))
    XCTAssertEqual(
      fixture.group.doneInterrupts(count: 2, mask: mask, restore: restore),
      .active(remaining: 1))
    XCTAssertEqual(
      fixture.group.doneInterrupts(mask: mask, restore: restore),
      .inactive(releases: 1))
    XCTAssertFalse(fixture.group.cancelInterrupts(ticket, mask: mask, restore: restore))
    XCTAssertEqual(
      fixture.group.snapshotInterrupts(mask: mask, restore: restore),
      KernelWorkGroupSnapshot(maximum: 4, active: 0, queued: 0))
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
    ])
  }

  func testBlockingTimeoutAndCancellationRetractWaitsAndFullDoesNotPark() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 2, maximumActive: 4))
    var machine = WorkGroupMachine()
    machine.waitEnds = [.timeout]
    XCTAssertEqual(
      fixture.group.waitBlocking(
        thread: 1, context: 101, deadline: 44, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 4, active: 2, queued: 0))

    machine.waitEnds = [.cancelled]
    XCTAssertEqual(
      fixture.group.waitBlocking(thread: 2, context: 102, machine: &machine),
      .cancelled)
    XCTAssertEqual(machine.waitParks.count, 2)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 4, active: 2, queued: 0))

    guard case .queued = fixture.group.wait(thread: 3, context: 103) else {
      return XCTFail("third wait did not queue")
    }
    machine.waitEnds = []
    XCTAssertEqual(
      fixture.group.waitBlocking(thread: 4, context: 104, machine: &machine),
      .full)
    XCTAssertEqual(machine.waitParks.count, 2)
  }

  func testBlockingZeroBeforeTimeoutIsInactiveAndWakeIsForwarded() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 1, maximumActive: 2))
    var machine = WorkGroupMachine()
    machine.onParkWait = { machine, _ in
      var releases: [WaitWake] = []
      XCTAssertEqual(
        fixture.group.done(release: { releases.append($0) }),
        .inactive(releases: 1))
      for release in releases { machine.wakeWait(release) }
      return .timeout
    }
    XCTAssertEqual(
      fixture.group.waitBlocking(
        thread: 1, context: 101, deadline: 44, machine: &machine),
      .inactive)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 101)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 0, queued: 0))
  }

  func testBlockingInterruptTimeoutMasksAdmissionAndCancellationButNotPark() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 1, maximumActive: 2))
    var machine = WorkGroupMachine()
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
      fixture.group.waitBlockingInterrupts(
        thread: 1, context: 101, deadline: 44, machine: &machine,
        mask: mask, restore: restore),
      .timeout)
    XCTAssertEqual(machine.events, ["park"])
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 1, queued: 0))
    XCTAssertEqual(events, [
      "mask", "restore:55",
      "mask", "restore:55",
    ])
  }

  /// A scoped work-group drain observation runs its body only after exact
  /// zero-transition evidence. Timeout and invalid admission preserve
  /// refusal evidence and never manufacture a body execution.
  func testScopedWorkGroupWaitRunsBodyOnlyAfterDrain() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 2, initialActive: 1, maximumActive: 4))
    var machine = WorkGroupMachine()
    var bodyRuns = 0
    var drainOnPark = true
    machine.onParkWait = { machine, _ in
      guard drainOnPark else { return .woken }
      drainOnPark = false
      XCTAssertEqual(
        fixture.group.done(release: { wake in machine.wakeWait(wake) }),
        .inactive(releases: 1))
      return .woken
    }

    let result: BlockingScopedWorkGroupWaitResult<Int> = fixture.group.withWaitBlocking(
      thread: 1, context: 101, machine: &machine
    ) {
      bodyRuns += 1
      XCTAssertEqual(fixture.group.snapshot().active, 0)
      return 42
    }
    guard case .inactive(let value) = consume result else {
      return XCTFail("scoped work-group wait did not preserve drain evidence")
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)

    let active = try XCTUnwrap(
      WorkGroupFixture(capacity: 2, initialActive: 1, maximumActive: 4))
    machine.onParkWait = nil
    machine.waitEnds = [.timeout]
    let timedOut: BlockingScopedWorkGroupWaitResult<Int> = active.group.withWaitBlocking(
      thread: 2, context: 102, deadline: 9, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .timeout = consume timedOut else {
      return XCTFail("timeout did not preserve exact scoped work-group refusal")
    }
    XCTAssertEqual(
      active.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 4, active: 1, queued: 0))

    let invalid: BlockingScopedWorkGroupWaitResult<Int> = active.group.withWaitBlocking(
      thread: 0, context: 103, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped work-group wait was not invalid")
    }
    XCTAssertEqual(bodyRuns, 1)
  }

  /// A throwing drain-observation body escapes after exactly-once wait
  /// resolution; the scope neither fabricates activity nor reinserts a
  /// synthetic waiter.
  func testScopedWorkGroupWaitThrowingBodyPerformsNoCompensation() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 1, maximumActive: 2))
    var machine = WorkGroupMachine()
    machine.onParkWait = { machine, _ in
      _ = fixture.group.done(release: { wake in machine.wakeWait(wake) })
      return .woken
    }
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedWorkGroupWaitResult<Int> =
        try fixture.group.withWaitBlocking(thread: 1, context: 101, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedWorkFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped work-group observation returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWorkFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 0, queued: 0))
  }

  /// Interrupt-safe scoped drain observation masks admission but neither
  /// the scheduler park nor the arbitrary body.
  func testScopedWorkGroupWaitInterruptsMaskAdmissionButNotBody() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 1, maximumActive: 2))
    var machine = WorkGroupMachine()
    machine.onParkWait = { machine, _ in
      _ = fixture.group.done(release: { wake in machine.wakeWait(wake) })
      return .woken
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 63
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedWorkGroupWaitResult<Int> =
      fixture.group.withWaitBlockingInterrupts(
        thread: 1, context: 101, machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 8
      }
    guard case .inactive(let value) = consume result else {
      return XCTFail("masked scoped work-group wait did not drain")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(events, ["mask", "restore:63", "body"])
    XCTAssertEqual(machine.waitParks.count, 1)
  }

  func testDoneBlockingForwardsZeroReleaseAndInterruptMaskingIsExact() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: 1, maximumActive: 2))
    guard case .queued = fixture.group.wait(thread: 1, context: 101) else {
      return XCTFail("wait did not queue")
    }
    var machine = WorkGroupMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.group.doneBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore),
      .inactive(releases: 1))
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(events, ["mask", "restore:77"])
  }

  func testSequentialAccountingParityWithIndependentModel() throws {
    let waiterCapacity = 6
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: waiterCapacity, initialActive: 1, maximumActive: 12))
    var model = WorkGroupModel(initialActive: 1, maximum: 12)
    var liveTickets: [(thread: UInt64, ticket: WorkGroupTicket)] = []
    var nextThread = UInt64(1)
    var opcode = UInt64(11)

    func advance() -> UInt64 {
      opcode = opcode &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return opcode >> 32
    }

    for step in 0..<500 {
      switch advance() % 5 {
      case 0:
        let count = UInt32(advance() % 5)
        XCTAssertEqual(
          fixture.group.add(count: count), model.add(count: count),
          "add parity diverged at step \(step)")
      case 1:
        let count = UInt32(advance() % 5)
        var productionWakes: [WaitWake] = []
        let production = fixture.group.done(
          count: count, release: { productionWakes.append($0) })
        let modelResult = model.done(count: count)
        XCTAssertEqual(
          production, modelResult.result,
          "done parity diverged at step \(step)")
        XCTAssertEqual(productionWakes.map(\.thread), modelResult.wakes)
        if case .inactive = production { liveTickets.removeAll() }
      case 2:
        let thread = nextThread
        nextThread += 1
        let production = fixture.group.wait(thread: thread, context: 200 + thread)
        let expected = model.wait(thread: thread, waiterCapacity: waiterCapacity)
        switch (production, expected) {
        case (.inactive, .inactive), (.full, .full), (.invalid, .invalid):
          break
        case (.queued(let ticket), .queued):
          liveTickets.append((thread, ticket))
        default:
          XCTFail("wait parity diverged at step \(step): \(production) vs \(expected)")
        }
      case 3:
        guard !liveTickets.isEmpty else {
          XCTAssertEqual(
            fixture.group.snapshot().queued, model.queued.count,
            "queue cardinality diverged at step \(step)")
          continue
        }
        let index = Int(advance() % UInt64(liveTickets.count))
        let candidate = liveTickets[index]
        let expectedRemoval = model.cancel(thread: candidate.thread)
        XCTAssertEqual(
          fixture.group.cancel(candidate.ticket), expectedRemoval,
          "cancel parity diverged at step \(step)")
        if expectedRemoval { liveTickets.remove(at: index) }
      default:
        let count = UInt32(1 + advance() % 3)
        XCTAssertEqual(
          fixture.group.add(count: count), model.add(count: count),
          "batched add parity diverged at step \(step)")
      }
      XCTAssertEqual(
        fixture.group.snapshot(),
        KernelWorkGroupSnapshot(
          maximum: model.maximum, active: model.active, queued: model.queued.count),
        "snapshot parity diverged at step \(step)")
    }
  }

  func testConcurrentDoneBatchesProduceExactlyOneZeroTransitionAtScale() throws {
    let count = 256
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 1, initialActive: UInt64(count), maximumActive: UInt64(count)))
    let results = DoneResults()
    DispatchQueue.concurrentPerform(iterations: count) { _ in
      results.record(fixture.group.done())
    }
    let counts = results.counts()
    XCTAssertEqual(counts.active, count - 1)
    XCTAssertEqual(counts.inactive, 1)
    XCTAssertEqual(counts.underflow, 0)
    XCTAssertEqual(counts.invalid, 0)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: UInt64(count), active: 0, queued: 0))
    XCTAssertEqual(fixture.group.done(), .underflow)
  }

  func testFixedStorageReleaseBatchIsFifoAtScale() throws {
    let waiters = 128
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: waiters, initialActive: 1, maximumActive: 2))
    for index in 0..<waiters {
      let thread = UInt64(index + 1)
      guard case .queued = fixture.group.wait(thread: thread, context: 1_000 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.group.done(release: { wakes.append($0) }),
      .inactive(releases: UInt32(waiters)))
    XCTAssertEqual(wakes.count, waiters)
    XCTAssertEqual(wakes.map(\.thread), (1...waiters).map { UInt64($0) })
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 0, queued: 0))
  }

  func testFixedStorageTurnoverAcrossManyActivityEpochsAtScale() throws {
    let waiters = 16
    let generations = 1_024
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: waiters, initialActive: 0, maximumActive: 1))
    for generation in 0..<generations {
      XCTAssertEqual(fixture.group.add(), .added(active: 1))
      for index in 0..<waiters {
        let thread = UInt64(index + 1)
        guard case .queued = fixture.group.wait(
          thread: thread, context: UInt64(generation * waiters + index))
        else { return XCTFail("generation \(generation) waiter \(index) did not queue") }
      }
      var releases = 0
      XCTAssertEqual(
        fixture.group.done(release: { _ in releases += 1 }),
        .inactive(releases: UInt32(waiters)))
      XCTAssertEqual(releases, waiters)
    }
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 1, active: 0, queued: 0))
  }

  /// The caller-shaped pause belongs to the short outer gate, not to waiting
  /// for work to drain. Zero-transition release publication is inside that
  /// gate, so contenders started there can enter only through the shaped
  /// spinlock retry. The same exact edge covers producer admission and
  /// cancellation without making drain waiting itself a spin.
  func testStateGatePauseShapesProducerAndCancellationContentionOnly() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 2, initialActive: 1, maximumActive: 2))
    var fastPauses = 0
    guard case .queued(let completedTicket) = fixture.group.wait(
      pause: { fastPauses += 1 },
      thread: 1, context: 101)
    else { return XCTFail("active-work wait did not queue") }
    XCTAssertEqual(fastPauses, 0)

    let addPauses = Atomic<Int>(0)
    let cancelPauses = Atomic<Int>(0)
    let addResult = WorkGroupBox<WorkGroupAddResult>()
    let cancelResult = WorkGroupBox<Bool>()
    let adder = Thread {
      addResult.store(fixture.group.add(
        pause: { addPauses.wrappingAdd(1, ordering: .relaxed) }))
    }
    let canceller = Thread {
      cancelResult.store(fixture.group.cancel(
        pause: { cancelPauses.wrappingAdd(1, ordering: .relaxed) },
        completedTicket))
    }
    var observedAddPauseInsideGate = false
    var observedCancelPauseInsideGate = false

    XCTAssertEqual(
      fixture.group.done(release: { _ in
        adder.start()
        canceller.start()
        var spins = 0
        while (addPauses.load(ordering: .relaxed) == 0
          || cancelPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
        {
          spins += 1
        }
        observedAddPauseInsideGate = addPauses.load(ordering: .relaxed) != 0
        observedCancelPauseInsideGate = cancelPauses.load(ordering: .relaxed) != 0
      }),
      .inactive(releases: 1))
    while !adder.isFinished || !canceller.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertTrue(observedAddPauseInsideGate)
    XCTAssertTrue(observedCancelPauseInsideGate)
    XCTAssertGreaterThan(addPauses.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(cancelPauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(try XCTUnwrap(addResult.load()), .added(active: 1))
    XCTAssertEqual(try XCTUnwrap(cancelResult.load()), false)
    XCTAssertEqual(fixture.group.done(), .inactive(releases: 0))
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 0, queued: 0))
  }

  func testActivityEpochTurnoverBenchmark() throws {
    let waiters = 8
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: waiters, initialActive: 0, maximumActive: 1))
    measure {
      for generation in 0..<256 {
        XCTAssertEqual(fixture.group.add(), .added(active: 1))
        for index in 0..<waiters {
          let thread = UInt64(index + 1)
          guard case .queued = fixture.group.wait(
            thread: thread, context: UInt64(generation * waiters + index))
          else { return }
        }
        XCTAssertEqual(fixture.group.done(), .inactive(releases: UInt32(waiters)))
      }
    }
  }

  /// Worker-side scoped completion runs before its publication edge and does
  /// not admit new work: the producer's active count remains intact inside
  /// the body, then exactly the selected pre-counted batch is consumed and
  /// its exact remaining count is returned with the body result.
  func testScopedDoneRunsBodyBeforeExactCompletion() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 2, maximumActive: 4))
    var machine = WorkGroupMachine()

    let result: BlockingScopedWorkDoneResult<Int> =
      fixture.group.withDoneBlocking(count: 1, machine: &machine) {
        XCTAssertEqual(fixture.group.snapshot().active, 2)
        return 51
      }
    guard case .active(let value, remaining: let remaining) = consume result else {
      return XCTFail("scoped worker completion did not preserve active evidence")
    }
    XCTAssertEqual(value, 51)
    XCTAssertEqual(remaining, 1)
    XCTAssertEqual(fixture.group.snapshot().active, 1)
    XCTAssertTrue(machine.wakes.isEmpty)
  }

  /// A throwing worker still publishes completion before its error escapes.
  /// If that completion drains the epoch, the exact waiter wake is forwarded
  /// inside the same deferred edge rather than being stranded behind the
  /// worker failure.
  func testScopedDoneCompletesAndReleasesWaiterAcrossThrow() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(capacity: 2, initialActive: 1, maximumActive: 2))
    var machine = WorkGroupMachine()
    guard case .queued = fixture.group.wait(thread: 9, context: 90) else {
      return XCTFail("fixture waiter did not queue")
    }

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedWorkDoneResult<Int> =
        try fixture.group.withDoneBlocking(machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedWorkFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped worker completion returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWorkFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 9)
    XCTAssertEqual(machine.wakes[0].context, 90)
    XCTAssertEqual(fixture.group.snapshot().active, 0)
    XCTAssertEqual(fixture.group.snapshot().queued, 0)
  }

  /// Zero-count completion is statically invalid and runs no body. Underflow
  /// is live completion evidence instead: the work ran, its result is
  /// preserved, and the too-large batch consumes nothing rather than being
  /// clamped into a partial completion.
  func testScopedDoneInvalidAndUnderflowEvidenceAreExact() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 1, maximumActive: 4))
    var machine = WorkGroupMachine()
    var bodyRuns = 0

    let invalid: BlockingScopedWorkDoneResult<Int> =
      fixture.group.withDoneBlocking(count: 0, machine: &machine) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-count worker completion was not refused upfront")
    }

    let underflow: BlockingScopedWorkDoneResult<Int> =
      fixture.group.withDoneBlocking(count: 2, machine: &machine) {
        bodyRuns += 1
        return 7
      }
    guard case .underflow(let value) = consume underflow else {
      return XCTFail("worker completion underflow did not carry the body result")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.group.snapshot().active, 1)
    XCTAssertTrue(machine.wakes.isEmpty)
  }

  /// The interrupt-safe worker completion scope masks only the deferred
  /// completion edge. The body itself runs before any mask because there is
  /// no admission edge in this pre-counted form.
  func testScopedDoneInterruptFormMasksCompletionButNotBody() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 1, maximumActive: 2))
    var machine = WorkGroupMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedWorkDoneResult<Int> =
      fixture.group.withDoneBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 6
      }
    guard case .inactive(let value, releases: let releases) = consume result else {
      return XCTFail("interrupt-safe scoped worker completion did not drain")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(releases, 0)
    XCTAssertEqual(events, ["mask", "restore:91"])
    XCTAssertEqual(fixture.group.snapshot().active, 0)
  }

  /// Worker-side completion composition adds no hidden retry or extra count
  /// mutation around the body. This fixed turnover measures pre-counted work
  /// admission outside the measured scope followed by scoped completion.
  func testScopedDoneTurnoverBenchmarkAtFixedScale() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 0, maximumActive: 1))
    var machine = WorkGroupMachine()

    measure {
      for _ in 0..<4_000 {
        XCTAssertEqual(fixture.group.add(), .added(active: 1))
        let result: BlockingScopedWorkDoneResult<Int> =
          fixture.group.withDoneBlocking(machine: &machine) { 0 }
        guard case .inactive(let value, releases: let releases) = consume result else {
          XCTFail("scoped worker completion turnover did not drain")
          return
        }
        XCTAssertEqual(value, 0)
        XCTAssertEqual(releases, 0)
      }
    }
  }

  /// A scoped work item runs its body exactly once while the item is active
  /// and completes exactly that item across normal or throwing return. The
  /// active count the admission raised is therefore exactly restored before
  /// the result or error escapes.
  func testScopedWorkReturnsValueAndCompletesAcrossThrow() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 0, maximumActive: 4))
    var machine = WorkGroupMachine()

    let result: BlockingScopedWorkResult<Int> = fixture.group.withActiveWorkBlocking(
      machine: &machine
    ) {
      XCTAssertEqual(fixture.group.snapshot().active, 1)
      return 31
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 31)
    default:
      XCTFail("uncontended scoped work admission did not complete")
    }
    XCTAssertEqual(fixture.group.snapshot().active, 0)
    XCTAssertTrue(machine.wakes.isEmpty)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedWorkResult<Int> = try fixture.group.withActiveWorkBlocking(
        machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw ScopedWorkFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped work body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWorkFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.group.snapshot().active, 0)
    // The epoch is reusable after a throwing scoped section: the drain was
    // exact rather than stranded at one active item.
    XCTAssertEqual(fixture.group.add(), .added(active: 1))
    XCTAssertEqual(fixture.group.done(), .inactive(releases: 0))
  }

  /// Scoped refusal is the primitive's exact admission evidence. Capacity
  /// overflow never runs the body and activates nothing.
  func testScopedWorkAtMaximumRunsNoBodyAndActivatesNothing() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(initialActive: 1, maximumActive: 1))
    var machine = WorkGroupMachine()
    var bodyRuns = 0

    let result: BlockingScopedWorkResult<Int> = fixture.group.withActiveWorkBlocking(
      machine: &machine
    ) {
      bodyRuns += 1
      return 1
    }
    guard case .atMaximum = consume result else {
      return XCTFail("capacity overflow was not preserved")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.group.snapshot().active, 1)
  }

  /// The deferred completion is an ordinary exact zero-transition edge: a
  /// waiter queued while the body held the item active is released in FIFO
  /// order, and the scheduler machine sees its frozen wake evidence before
  /// the scoped result returns.
  func testScopedWorkCompletionReleasesQueuedWaiterThroughMachine() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 2, initialActive: 0, maximumActive: 2))
    var machine = WorkGroupMachine()

    let result: BlockingScopedWorkResult<Int> = fixture.group.withActiveWorkBlocking(
      machine: &machine
    ) {
      guard case .queued = fixture.group.wait(thread: 2, context: 20) else {
        XCTFail("waiter did not queue inside the scoped section")
        return 0
      }
      return 5
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("scoped work admission did not complete")
    }
    XCTAssertEqual(value, 5)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 2)
    XCTAssertEqual(machine.wakes[0].context, 20)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 2, active: 0, queued: 0))
  }

  /// The interrupt-safe scoped form masks exactly the primitive gate
  /// sections of admission and the deferred completion. The body itself
  /// runs outside every architecture-masked interval.
  func testScopedWorkInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 0, maximumActive: 2))
    var machine = WorkGroupMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedWorkResult<Int> = fixture.group.withActiveWorkBlockingInterrupts(
      machine: &machine, mask: mask, restore: restore
    ) {
      XCTAssertEqual(events, ["mask", "restore:77"])
      return 9
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("scoped work admission did not complete")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, [
      "mask", "restore:77",
      "mask", "restore:77",
    ])
    XCTAssertEqual(fixture.group.snapshot().active, 0)
  }

  /// A scoped activity batch is admitted as one all-or-nothing accounting
  /// edge. The body observes every admitted unit active, and the deferred
  /// completion restores exactly that batch across normal and throwing
  /// return rather than completing a partial prefix.
  func testScopedWorkBatchReturnsValueAndCompletesAcrossThrow() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 1, maximumActive: 8))
    var machine = WorkGroupMachine()

    let result: BlockingScopedWorkBatchResult<Int> =
      fixture.group.withActiveWorkBatchBlocking(count: 3, machine: &machine) {
        XCTAssertEqual(fixture.group.snapshot().active, 4)
        return 41
      }
    guard case .completed(let value) = consume result else {
      return XCTFail("valid scoped work batch did not complete")
    }
    XCTAssertEqual(value, 41)
    XCTAssertEqual(fixture.group.snapshot().active, 1)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedWorkBatchResult<Int> =
        try fixture.group.withActiveWorkBatchBlocking(count: 2, machine: &machine) { () -> Int in
          bodyRuns += 1
          XCTAssertEqual(fixture.group.snapshot().active, 3)
          throw ScopedWorkFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped work batch returned normally")
    } catch {
      XCTAssertTrue(error is ScopedWorkFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.group.snapshot().active, 1)
  }

  /// Batch refusal is exact admission evidence: a zero count and capacity
  /// overflow both run no body and change no active accounting. In particular
  /// overflow is not partially admitted even when some prefix would fit.
  func testScopedWorkBatchRefusalRunsNoBodyAndActivatesNothing() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 2, maximumActive: 4))
    var machine = WorkGroupMachine()
    var bodyRuns = 0

    let zero: BlockingScopedWorkBatchResult<Int> =
      fixture.group.withActiveWorkBatchBlocking(count: 0, machine: &machine) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume zero else {
      return XCTFail("zero scoped work batch was not invalid")
    }

    let overflow: BlockingScopedWorkBatchResult<Int> =
      fixture.group.withActiveWorkBatchBlocking(count: 3, machine: &machine) {
        bodyRuns += 1
        return 2
      }
    guard case .atMaximum = consume overflow else {
      return XCTFail("overflowing scoped work batch was not exact capacity evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.group.snapshot().active, 2)
  }

  /// When a scoped batch drains the activity epoch, the machine receives the
  /// exact FIFO release batch before the scoped result escapes. The batch
  /// completion is one accounting edge rather than independent per-item
  /// completions that could interleave with wait admission.
  func testScopedWorkBatchDrainReleasesWaiterThroughMachine() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(capacity: 2, initialActive: 0, maximumActive: 4))
    var machine = WorkGroupMachine()

    let result: BlockingScopedWorkBatchResult<Int> =
      fixture.group.withActiveWorkBatchBlocking(count: 2, machine: &machine) {
        guard case .queued = fixture.group.wait(thread: 7, context: 70) else {
          XCTFail("drain waiter did not queue inside scoped batch")
          return 0
        }
        return 9
      }
    guard case .completed(let value) = consume result else {
      return XCTFail("valid scoped work batch did not complete")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 7)
    XCTAssertEqual(machine.wakes[0].context, 70)
    XCTAssertEqual(
      fixture.group.snapshot(),
      KernelWorkGroupSnapshot(maximum: 4, active: 0, queued: 0))
  }

  /// The interrupt-safe batch form masks exactly its two primitive accounting
  /// edges: all-or-nothing admission and the deferred completion. The caller
  /// body runs between those edges outside every architecture mask.
  func testScopedWorkBatchInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 0, maximumActive: 4))
    var machine = WorkGroupMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 88
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedWorkBatchResult<Int> =
      fixture.group.withActiveWorkBatchBlockingInterrupts(
        count: 2, machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertEqual(events, ["mask", "restore:88"])
        XCTAssertEqual(fixture.group.snapshot().active, 2)
        return 12
      }
    guard case .completed(let value) = consume result else {
      return XCTFail("valid interrupt scoped work batch did not complete")
    }
    XCTAssertEqual(value, 12)
    XCTAssertEqual(events, [
      "mask", "restore:88",
      "mask", "restore:88",
    ])
    XCTAssertEqual(fixture.group.snapshot().active, 0)
  }
}
