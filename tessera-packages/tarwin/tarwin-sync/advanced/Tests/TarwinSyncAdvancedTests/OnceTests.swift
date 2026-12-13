import Synchronization
import XCTest

@testable import TarwinSyncAdvanced

/// Fixed-storage fixture mirroring how a kernel composition pins the primitive
/// while allowing tests and dispatch edges to reach it through a reference.
private final class OnceFixture: @unchecked Sendable {
  let waiters: UnsafeMutableBufferPointer<OnceWaiter>
  let state: UnsafeMutablePointer<OnceQueueState>
  let once: KernelOnce

  init?(capacity: Int = 4) {
    let waiters = UnsafeMutableBufferPointer<OnceWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<OnceQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: OnceWaiter())
    state.initialize(to: OnceQueueState())
    guard let once = KernelOnce(waiters: waiters, state: state) else {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      return nil
    }
    self.waiters = waiters
    self.state = state
    self.once = once
  }

  deinit {
    waiters.deinitialize()
    waiters.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
}

private struct OnceScopedFailure: Error, Equatable {}

private final class OnceMachine: OnceBlockingMachine, @unchecked Sendable {
  var end: BlockingOnceParkEnd = .woken(.complete)
  var parkAction: (() -> Void)?
  var parks: [OnceTicket] = []
  var wakes: [OnceWake] = []
  var donations: [OnceDonation] = []
  var inheritance: [OnceOwnerState] = []

  func parkOnce(_ ticket: OnceTicket, deadline: UInt64) -> BlockingOnceParkEnd {
    parks.append(ticket)
    parkAction?()
    return end
  }

  func wakeOnce(_ wake: OnceWake) {
    wakes.append(wake)
  }

  func donateOnce(_ donation: OnceDonation) {
    donations.append(donation)
  }

  func publishOnceInheritance(_ state: OnceOwnerState) {
    inheritance.append(state)
  }
}

/// Sendable host-test storage for one begin result produced on a contending
/// thread. The primitive itself remains fixed noncopyable storage.
private final class OnceBeginResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: OnceBeginResult?

  func store(_ result: OnceBeginResult) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> OnceBeginResult? {
    lock.lock()
    let result = value
    lock.unlock()
    return result
  }
}

/// Sendable host-test storage for handing a started thread back to the test
/// after a scripted machine edge starts it.
private final class OnceThreadBox: @unchecked Sendable {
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

final class OnceTests: XCTestCase {
  private func queued(_ result: OnceBeginResult) -> (OnceTicket, OnceDonation?)? {
    guard case .queued(let ticket, donation: let donation) = result else { return nil }
    return (ticket, donation)
  }

  private func queuedTicket(_ result: OnceBeginResult) -> OnceTicket? {
    queued(result)?.0
  }

  func testInitialExecutorCompletesAndLaterBeginsAreComplete() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 3), .execute)
    XCTAssertEqual(fixture.once.finish(thread: 1), .completed(woken: 0))
    XCTAssertTrue(fixture.once.isComplete())
    XCTAssertEqual(fixture.once.begin(thread: 2, context: 20, precedence: 9), .complete)
    XCTAssertEqual(fixture.once.abandon(thread: 1), .invalid)
    XCTAssertEqual(fixture.once.finish(thread: 1), .invalid)
  }

  func testCompletionWakesFIFOAndGrantsAreConsumedExactlyOnce() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let first = try XCTUnwrap(queued(fixture.once.begin(thread: 2, context: 20, precedence: 5)))
    let second = try XCTUnwrap(queued(fixture.once.begin(thread: 3, context: 30, precedence: 4)))
    XCTAssertEqual(first.1, OnceDonation(executor: 1, context: 20, precedence: 5))
    XCTAssertNil(second.1)
    XCTAssertEqual(fixture.once.queuedCount(), 2)

    var wakes: [OnceWake] = []
    XCTAssertEqual(fixture.once.finish(thread: 1) { wakes.append($0) }, .completed(woken: 2))
    XCTAssertEqual(wakes.map(\.thread), [2, 3])
    XCTAssertEqual(wakes.map(\.kind), [.complete, .complete])
    XCTAssertEqual(fixture.once.queuedCount(), 0)
    XCTAssertEqual(fixture.once.consumeGrant(first.0), .complete)
    XCTAssertEqual(fixture.once.consumeGrant(second.0), .complete)
    XCTAssertEqual(fixture.once.consumeGrant(first.0), .stale)
    XCTAssertEqual(fixture.once.cancel(first.0), .stale)
  }

  func testAbandonHandsExecutionToOldestWaiterWithRemainingInheritance() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let executorTicket = try XCTUnwrap(
      queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5)))
    let remainingTicket = try XCTUnwrap(
      queuedTicket(fixture.once.begin(thread: 3, context: 30, precedence: 7)))

    guard case .handedOff(let handoff) = fixture.once.abandon(thread: 1) else {
      return XCTFail("abandon did not hand off execution")
    }
    XCTAssertEqual(handoff.ticket, executorTicket)
    XCTAssertEqual(handoff.thread, 2)
    XCTAssertEqual(handoff.context, 20)
    XCTAssertEqual(handoff.kind, .execute)
    XCTAssertEqual(handoff.inheritedContext, 30)
    XCTAssertEqual(handoff.inheritedPrecedence, 7)
    XCTAssertEqual(fixture.once.queuedCount(), 1)

    var publications: [OnceOwnerState] = []
    XCTAssertEqual(
      fixture.once.cancel(remainingTicket) { publications.append($0) }, .cancelled)
    XCTAssertEqual(publications, [
      OnceOwnerState(
        thread: 2, context: 20, basePrecedence: 5,
        inheritedContext: 20, inheritedPrecedence: 5)
    ])
    XCTAssertEqual(fixture.once.consumeGrant(executorTicket), .execute)
    XCTAssertEqual(fixture.once.finish(thread: 2), .completed(woken: 0))
  }

  func testAbandonWithNoWaitersMakesOnceIdleForANewAttempt() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    XCTAssertEqual(fixture.once.abandon(thread: 1), .idle)
    XCTAssertEqual(fixture.once.begin(thread: 2, context: 20, precedence: 4), .execute)
    XCTAssertEqual(fixture.once.finish(thread: 2), .completed(woken: 0))
  }

  func testReentrantExecutorAndInvalidIdentityAreRefused() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    XCTAssertEqual(fixture.once.begin(thread: 0, context: 10, precedence: 1), .invalid)
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 0, precedence: 1), .invalid)
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 1), .execute)
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 1), .invalid)
    XCTAssertEqual(fixture.once.abandon(thread: 2), .invalid)
    XCTAssertEqual(fixture.once.finish(thread: 2), .invalid)
  }

  func testUnconsumedExecutionGrantOccupiesFixedCapacityUntilConsumption() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 1))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let ticket = try XCTUnwrap(queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5)))
    guard case .handedOff = fixture.once.abandon(thread: 1) else {
      return XCTFail("abandon did not hand off execution")
    }
    XCTAssertEqual(fixture.once.queuedCount(), 0)
    XCTAssertEqual(fixture.once.begin(thread: 3, context: 30, precedence: 1), .full)
    XCTAssertEqual(fixture.once.consumeGrant(ticket), .execute)
    XCTAssertNotNil(queued(fixture.once.begin(thread: 3, context: 30, precedence: 1)))
  }

  func testCancellationRemovesQueuedTicketAndCannotKillSuccessorUse() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 1))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let ticket = try XCTUnwrap(queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5)))
    XCTAssertEqual(fixture.once.cancel(ticket), .cancelled)
    XCTAssertEqual(fixture.once.cancel(ticket), .stale)
    let successor = try XCTUnwrap(queuedTicket(fixture.once.begin(thread: 2, context: 21, precedence: 5)))
    XCTAssertNotEqual(successor, ticket)
    XCTAssertEqual(fixture.once.cancel(successor), .cancelled)
  }

  func testCancellationAfterGrantConsumesExactOutcome() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let executeTicket = try XCTUnwrap(queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5)))
    XCTAssertNotNil(queuedTicket(fixture.once.begin(thread: 3, context: 30, precedence: 6)))

    guard case .handedOff = fixture.once.abandon(thread: 1) else {
      return XCTFail("abandon did not hand off execution")
    }
    XCTAssertEqual(fixture.once.cancel(executeTicket), .execute)
    // The consumed grant transferred executor duty exactly once: thread 2 can
    // now complete initialization and complete the waiter left behind it.
    XCTAssertEqual(fixture.once.finish(thread: 2), .completed(woken: 1))

    // Construct the completion race in a fresh fixture: completion wins before
    // the ticket's timeout cancellation and cancellation consumes that exact
    // grant rather than reporting timeout.
    let completed = try XCTUnwrap(OnceFixture(capacity: 1))
    XCTAssertEqual(completed.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let ticket = try XCTUnwrap(queuedTicket(completed.once.begin(thread: 2, context: 20, precedence: 5)))
    var wakes: [OnceWake] = []
    XCTAssertEqual(completed.once.finish(thread: 1) { wakes.append($0) }, .completed(woken: 1))
    XCTAssertEqual(wakes.first?.kind, .complete)
    XCTAssertEqual(completed.once.cancel(ticket), .complete)
    XCTAssertEqual(completed.once.cancel(ticket), .stale)
  }

  func testBlockingTimeoutLosingToExecutionHandoffReturnsExecutorDuty() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 1))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let machine = OnceMachine()
    machine.end = .timeout
    machine.parkAction = {
      _ = fixture.once.abandon(thread: 1)
    }
    var blockingMachine: OnceMachine = machine
    XCTAssertEqual(
      fixture.once.beginBlocking(
        thread: 2, context: 20, precedence: 5, machine: &blockingMachine),
      .execute)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(machine.inheritance.count, 0)
  }

  func testBlockingTimeoutLosingToCompletionReturnsComplete() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 1))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let machine = OnceMachine()
    machine.end = .timeout
    machine.parkAction = {
      _ = fixture.once.finish(thread: 1)
    }
    var blockingMachine: OnceMachine = machine
    XCTAssertEqual(
      fixture.once.beginBlocking(
        thread: 2, context: 20, precedence: 5, machine: &blockingMachine),
      .complete)
  }

  func testBlockingAdmissionDonatesAndPublishesCancellationInheritance() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let machine = OnceMachine()
    machine.end = .timeout
    var blockingMachine: OnceMachine = machine
    XCTAssertEqual(
      fixture.once.beginBlocking(
        thread: 2, context: 20, precedence: 5, machine: &blockingMachine),
      .timeout)
    XCTAssertEqual(machine.donations, [OnceDonation(executor: 1, context: 20, precedence: 5)])
    XCTAssertEqual(machine.inheritance.count, 1)
    XCTAssertEqual(machine.inheritance.first?.inheritedPrecedence, 2)
  }

  func testBlockingPublicationRoutesFrozenHandoffAndCompletionWakes() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let executorTicket = try XCTUnwrap(queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5)))
    let completionTicket = try XCTUnwrap(queuedTicket(fixture.once.begin(thread: 3, context: 30, precedence: 4)))
    let machine = OnceMachine()
    var blockingMachine: OnceMachine = machine

    guard case .handedOff(let handoff) = fixture.once.abandonBlocking(
      thread: 1, machine: &blockingMachine)
    else { return XCTFail("blocking abandon did not hand off") }
    XCTAssertEqual(machine.wakes, [handoff])
    XCTAssertEqual(machine.wakes.first?.kind, .execute)
    XCTAssertEqual(fixture.once.consumeGrant(executorTicket), .execute)

    XCTAssertEqual(fixture.once.finishBlocking(thread: 2, machine: &blockingMachine), .completed(woken: 1))
    XCTAssertEqual(machine.wakes.count, 2)
    XCTAssertEqual(machine.wakes.last?.ticket, completionTicket)
    XCTAssertEqual(machine.wakes.last?.kind, .complete)
  }

  func testInterruptFormsMaskExactlyTheGateAndRestoreCallerToken() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    var depth = 0
    var events: [String] = []
    func mask() -> UInt64 {
      depth += 1
      events.append("mask\(depth)")
      return UInt64(depth + 40)
    }
    func restore(_ token: UInt64) {
      events.append("restore\(token)")
      depth -= 1
    }

    XCTAssertEqual(
      fixture.once.beginInterrupts(
        thread: 1, context: 10, precedence: 2, mask: mask, restore: restore),
      .execute)
    XCTAssertEqual(events, ["mask1", "restore41"])
    events.removeAll()

    guard case .queued(let ticket, _) = fixture.once.beginInterrupts(
      thread: 2, context: 20, precedence: 5, mask: mask, restore: restore)
    else { return XCTFail("interrupt begin did not queue") }
    XCTAssertEqual(events, ["mask1", "restore41"])
    events.removeAll()

    guard case .handedOff = fixture.once.abandonInterrupts(
      thread: 1, mask: mask, restore: restore)
    else { return XCTFail("interrupt abandon did not hand off") }
    XCTAssertEqual(events, ["mask1", "restore41"])
    events.removeAll()

    XCTAssertEqual(
      fixture.once.consumeGrantInterrupts(ticket, mask: mask, restore: restore),
      .execute)
    XCTAssertEqual(events, ["mask1", "restore41"])
    XCTAssertEqual(depth, 0)
  }

  /// Nonblocking admission never manufactures a waiter behind a running
  /// executor: running evidence consumes no fixed slot, publishes no donation
  /// and leaves the running executor undisturbed. Idle admission carries the
  /// same executor obligation as ordinary begin.
  func testTryBeginNeverQueuesBehindRunningExecutor() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    XCTAssertEqual(fixture.once.tryBegin(thread: 0, context: 10, precedence: 1), .invalid)
    XCTAssertEqual(fixture.once.tryBegin(thread: 1, context: 0, precedence: 1), .invalid)
    XCTAssertEqual(fixture.once.tryBegin(thread: 1, context: 10, precedence: 2), .execute)

    XCTAssertEqual(fixture.once.tryBegin(thread: 2, context: 20, precedence: 9), .running)
    XCTAssertEqual(fixture.once.tryBegin(thread: 1, context: 10, precedence: 2), .invalid)
    XCTAssertEqual(fixture.once.queuedCount(), 0)
    XCTAssertEqual(fixture.once.abandon(thread: 1), .idle)

    XCTAssertEqual(fixture.once.tryBegin(thread: 2, context: 20, precedence: 4), .execute)
    XCTAssertEqual(fixture.once.finish(thread: 2), .completed(woken: 0))
    XCTAssertEqual(fixture.once.tryBegin(thread: 3, context: 30, precedence: 8), .complete)
  }

  /// Interrupt-safe nonblocking admission masks exactly its queue-gate edge.
  /// No second mask exists because the operation never parks, queues or
  /// resolves cancellation.
  func testTryBeginInterruptsMaskExactlyTheAdmissionGate() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 81
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.once.tryBeginInterrupts(
        thread: 1, context: 10, precedence: 2, mask: mask, restore: restore),
      .execute)
    XCTAssertEqual(events, ["mask", "restore:81"])
    XCTAssertEqual(fixture.once.abandon(thread: 1), .idle)
  }

  /// Nonblocking executor claim and idle abandonment are constant-time gate
  /// operations. This turnover measures their exact pair at fixed waiter
  /// storage scale rather than a scan of unrelated waiters.
  func testTryBeginTurnoverBenchmarkAtFixedScale() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 128))

    measure {
      for _ in 0..<4_000 {
        XCTAssertEqual(
          fixture.once.tryBegin(thread: 1, context: 10, precedence: 2),
          .execute)
        XCTAssertEqual(fixture.once.abandon(thread: 1), .idle)
      }
    }
  }

  /// Scoped nonblocking execution publishes completion through the machine
  /// even though its own admission never parked: other threads can queue
  /// behind the body and are owed exact FIFO completion evidence on the
  /// deferred finish edge.
  func testTryExecutePublishesQueuedCompletionWakes() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    var machine = OnceMachine()
    var first: OnceTicket?
    var second: OnceTicket?

    XCTAssertEqual(
      fixture.once.tryExecuteBlocking(
        thread: 1, context: 10, precedence: 2, machine: &machine
      ) {
        first = self.queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5))
        second = self.queuedTicket(fixture.once.begin(thread: 3, context: 30, precedence: 4))
        XCTAssertTrue(machine.wakes.isEmpty)
      },
      .executed)
    XCTAssertEqual(machine.wakes.map(\.thread), [2, 3])
    XCTAssertEqual(machine.wakes.map(\.kind), [.complete, .complete])
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(fixture.once.consumeGrant(try XCTUnwrap(first)), .complete)
    XCTAssertEqual(fixture.once.consumeGrant(try XCTUnwrap(second)), .complete)
  }

  /// Running and already-complete evidence never enters the body and never
  /// consumes waiter storage. The scope cannot fall back to sleeping because
  /// doing so would change the caller's chosen nonblocking admission.
  func testTryExecuteRunningAndCompleteEvidenceRunNoBody() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    var machine = OnceMachine()
    var bodyCount = 0
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)

    XCTAssertEqual(
      fixture.once.tryExecuteBlocking(
        thread: 2, context: 20, precedence: 5, machine: &machine
      ) {
        bodyCount += 1
      },
      .running)
    XCTAssertEqual(bodyCount, 0)
    XCTAssertEqual(fixture.once.queuedCount(), 0)
    XCTAssertTrue(machine.parks.isEmpty)

    XCTAssertEqual(fixture.once.finish(thread: 1), .completed(woken: 0))
    XCTAssertEqual(
      fixture.once.tryExecuteBlocking(
        thread: 2, context: 20, precedence: 5, machine: &machine
      ) {
        bodyCount += 1
      },
      .complete)
    XCTAssertEqual(bodyCount, 0)
  }

  /// A throwing nonblocking executor still abandons before its error escapes.
  /// Waiters that joined during the body receive exact execution handoff
  /// through the machine rather than being stranded behind a scoped try edge
  /// that itself never queued.
  func testTryExecuteThrowingBodyAbandonsAndHandsExecutionToOldestWaiter() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    var machine = OnceMachine()
    var waiterTicket: OnceTicket?
    var bodyCount = 0

    XCTAssertThrowsError(
      try fixture.once.tryExecuteBlocking(
        thread: 1, context: 10, precedence: 2, machine: &machine
      ) {
        bodyCount += 1
        waiterTicket = self.queuedTicket(
          fixture.once.begin(thread: 2, context: 20, precedence: 5))
        throw OnceScopedFailure()
      }
    ) { error in
      XCTAssertEqual(error as? OnceScopedFailure, OnceScopedFailure())
      XCTAssertEqual(machine.wakes.count, 1)
      XCTAssertEqual(machine.wakes.first?.kind, .execute)
      XCTAssertEqual(machine.wakes.first?.thread, 2)
    }

    XCTAssertEqual(bodyCount, 1)
    XCTAssertFalse(fixture.once.isComplete())
    let ticket = try XCTUnwrap(waiterTicket)
    XCTAssertEqual(fixture.once.consumeGrant(ticket), .execute)
    XCTAssertEqual(fixture.once.finish(thread: 2), .completed(woken: 0))
  }

  /// Interrupt-safe scoped try execution masks admission and publication as
  /// independent primitive edges. There is no park, and the initialization
  /// body runs after the admission token has been restored.
  func testTryExecuteInterruptsMaskPrimitiveEdgesButNotBody() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    var machine = OnceMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 82
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.once.tryExecuteBlockingInterrupts(
        thread: 1, context: 10, precedence: 2, machine: &machine,
        mask: mask, restore: restore
      ) {
        events.append("body")
      },
      .executed)
    XCTAssertEqual(events, [
      "mask", "restore:82",
      "body",
      "mask", "restore:82",
    ])
    XCTAssertTrue(fixture.once.isComplete())
  }

  /// Scoped execution hides executor-ticket pairing without hiding evidence:
  /// the first caller runs the body once, publishes permanent completion, and
  /// a later caller observes completion without invoking its own body.
  func testScopedExecutionRunsBodyOnceAndLaterCallersOnlyObserveCompletion() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    var machine = OnceMachine()
    var bodyCount = 0

    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 1, context: 10, precedence: 2, machine: &machine
      ) {
        bodyCount += 1
      },
      .executed)
    XCTAssertEqual(bodyCount, 1)
    XCTAssertTrue(fixture.once.isComplete())

    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 2, context: 20, precedence: 5, machine: &machine
      ) {
        bodyCount += 1
      },
      .complete)
    XCTAssertEqual(bodyCount, 1)
  }

  /// Publication is part of the scoped success edge: waiters frozen behind
  /// the executor receive their completion wakes through the same machine
  /// before `.executed` returns, in the primitive's exact FIFO order.
  func testScopedExecutionPublicationRoutesFIFOObserverWakes() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    let machine = OnceMachine()
    var blockingMachine: OnceMachine = machine
    var first: OnceTicket?
    var second: OnceTicket?

    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 1, context: 10, precedence: 2, machine: &blockingMachine
      ) {
        first = self.queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5))
        second = self.queuedTicket(fixture.once.begin(thread: 3, context: 30, precedence: 4))
        XCTAssertTrue(machine.wakes.isEmpty)
      },
      .executed)
    XCTAssertEqual(machine.wakes.map(\.thread), [2, 3])
    XCTAssertEqual(machine.wakes.map(\.kind), [.complete, .complete])
    XCTAssertEqual(fixture.once.consumeGrant(try XCTUnwrap(first)), .complete)
    XCTAssertEqual(fixture.once.consumeGrant(try XCTUnwrap(second)), .complete)
  }

  /// Refused scoped admission is exact evidence, not execution. A timeout is
  /// resolution of the primitive ticket after the scheduler park; because no
  /// grant won, the body remains silent and the original executor is
  /// undisturbed.
  func testScopedExecutionRefusalsRunNoBody() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    var machine = OnceMachine()
    var bodyCount = 0

    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 0, context: 10, precedence: 2, machine: &machine
      ) {
        bodyCount += 1
      },
      .invalid)
    XCTAssertEqual(bodyCount, 0)

    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    machine.end = .timeout
    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 2, context: 20, precedence: 5, machine: &machine
      ) {
        bodyCount += 1
      },
      .timeout)
    XCTAssertEqual(bodyCount, 0)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(fixture.once.finish(thread: 1), .completed(woken: 0))
  }

  /// Cancellation after the park and fixed-storage exhaustion before it are
  /// likewise evidence edges rather than initialization attempts. Neither
  /// enters the body, and the waiter storage they leave behind remains exact.
  func testScopedExecutionCancellationAndCapacityRefusalsRunNoBody() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 1))
    var machine = OnceMachine()
    machine.end = .cancelled
    var bodyCount = 0
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)

    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 2, context: 20, precedence: 5, machine: &machine
      ) {
        bodyCount += 1
      },
      .cancelled)
    XCTAssertEqual(bodyCount, 0)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(fixture.once.queuedCount(), 0)

    let parked = try XCTUnwrap(queuedTicket(fixture.once.begin(thread: 3, context: 30, precedence: 4)))
    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 4, context: 40, precedence: 6, machine: &machine
      ) {
        bodyCount += 1
      },
      .full)
    XCTAssertEqual(bodyCount, 0)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(fixture.once.queuedCount(), 1)

    XCTAssertEqual(fixture.once.finish(thread: 1), .completed(woken: 1))
    XCTAssertEqual(fixture.once.consumeGrant(parked), .complete)
  }

  /// A throwing executor does not strand the waiters behind it. The scoped
  /// composition publishes retryable abandonment before rethrowing, and the
  /// exact oldest-waiter execution handoff is visible in the machine's wake
  /// evidence before the error reaches the caller.
  func testScopedThrowingBodyAbandonsBeforeErrorAndHandsExecutionToOldestWaiter() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    var machine = OnceMachine()
    var waiterTicket: OnceTicket?
    var bodyCount = 0

    XCTAssertThrowsError(
      try fixture.once.executeBlocking(
        thread: 1, context: 10, precedence: 2, machine: &machine
      ) {
        bodyCount += 1
        waiterTicket = self.queuedTicket(
          fixture.once.begin(thread: 2, context: 20, precedence: 5))
        throw OnceScopedFailure()
      }
    ) { error in
      XCTAssertEqual(error as? OnceScopedFailure, OnceScopedFailure())
      XCTAssertEqual(machine.wakes.count, 1)
      XCTAssertEqual(machine.wakes.first?.kind, .execute)
      XCTAssertEqual(machine.wakes.first?.thread, 2)
    }

    XCTAssertEqual(bodyCount, 1)
    XCTAssertFalse(fixture.once.isComplete())
    let ticket = try XCTUnwrap(waiterTicket)
    XCTAssertEqual(fixture.once.consumeGrant(ticket), .execute)
    XCTAssertEqual(fixture.once.finish(thread: 2), .completed(woken: 0))
    XCTAssertTrue(fixture.once.isComplete())
  }

  /// Timeout or cancellation can lose to an execution grant. The scoped
  /// composition treats that grant exactly like immediate executor admission:
  /// the inherited caller runs the body once and finishes permanent
  /// completion rather than reporting timeout for an attempt it now owns.
  func testScopedExecutionHandoffVictoryRunsInheritedBodyAndCompletes() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 1))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let machine = OnceMachine()
    machine.end = .woken(.execute)
    machine.parkAction = {
      let ticket = machine.parks[0]
      XCTAssertEqual(fixture.once.abandon(thread: 1), .handedOff(
        OnceWake(
          ticket: ticket,
          thread: 2, context: 20, kind: .execute,
          inheritedContext: 20, inheritedPrecedence: 5)))
    }
    var blockingMachine: OnceMachine = machine
    var bodyCount = 0

    XCTAssertEqual(
      fixture.once.executeBlocking(
        thread: 2, context: 20, precedence: 5, machine: &blockingMachine
      ) {
        bodyCount += 1
      },
      .executed)
    XCTAssertEqual(bodyCount, 1)
    XCTAssertTrue(fixture.once.isComplete())
    XCTAssertEqual(machine.parks.count, 1)
  }

  /// Interrupt-safe scoped execution masks only the primitive gate mutations.
  /// Admission is one mask/restore pair, the arbitrary initialization body is
  /// outside the architecture mask, and completion publication is the second
  /// pair. The body must never become unbounded interrupt-masked work merely
  /// because primitive state needs interrupt exclusion.
  func testScopedExecutionInterruptsMaskGateEdgesButNotBody() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    var machine = OnceMachine()
    var depth = 0
    var events: [String] = []
    func mask() -> UInt64 {
      depth += 1
      events.append("mask\(depth)")
      return UInt64(depth + 40)
    }
    func restore(_ token: UInt64) {
      events.append("restore\(token)")
      depth -= 1
    }

    XCTAssertEqual(
      fixture.once.executeBlockingInterrupts(
        thread: 1, context: 10, precedence: 2, machine: &machine,
        mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(depth, 0)
      },
      .executed)
    XCTAssertEqual(events, ["mask1", "restore41", "body", "mask1", "restore41"])
    XCTAssertEqual(depth, 0)
    XCTAssertTrue(fixture.once.isComplete())
  }

  /// A throwing interrupt-form body is likewise outside the mask. The
  /// abandonment gate edge is complete before the exact body error escapes,
  /// leaving the once idle rather than complete or permanently running.
  func testScopedThrowingInterruptBodyAbandonsOutsideMaskBeforeErrorEscapes() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    var machine = OnceMachine()
    var depth = 0
    var events: [String] = []
    func mask() -> UInt64 {
      depth += 1
      events.append("mask")
      return 42
    }
    func restore(_ token: UInt64) {
      events.append("restore\(token)")
      depth -= 1
    }

    XCTAssertThrowsError(
      try fixture.once.executeBlockingInterrupts(
        thread: 1, context: 10, precedence: 2, machine: &machine,
        mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(depth, 0)
        throw OnceScopedFailure()
      }
    ) { error in
      XCTAssertEqual(error as? OnceScopedFailure, OnceScopedFailure())
      XCTAssertEqual(events, ["mask", "restore42", "body", "mask", "restore42"])
    }
    XCTAssertEqual(depth, 0)
    XCTAssertFalse(fixture.once.isComplete())
    XCTAssertEqual(fixture.once.begin(thread: 2, context: 20, precedence: 4), .execute)
    XCTAssertEqual(fixture.once.finish(thread: 2), .completed(woken: 0))
  }

  /// The caller-shaped pause belongs to the short internal queue gate, not to
  /// initialization waiting. Starting the contender only after cancellation's
  /// inheritance publication is already inside that gate makes the race exact:
  /// its admission can make progress only through the shaped spinlock retry.
  func testStateGatePauseShapesContentionOnly() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 2))
    var fastPauses = 0
    XCTAssertEqual(
      fixture.once.begin(
        pause: { fastPauses += 1 },
        thread: 1, context: 10, precedence: 2),
      .execute)
    XCTAssertEqual(fastPauses, 0)
    let cancelledTicket = try XCTUnwrap(
      queuedTicket(fixture.once.begin(thread: 2, context: 20, precedence: 5)))

    let pauses = Atomic<Int>(0)
    let result = OnceBeginResultBox()
    let contender = Thread {
      result.store(fixture.once.begin(
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 3, context: 30, precedence: 4))
    }
    var observedPauseInsideGate = false
    XCTAssertEqual(
      fixture.once.cancel(cancelledTicket) { _ in
        contender.start()
        var spins = 0
        while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = pauses.load(ordering: .relaxed) != 0
      },
      .cancelled)
    while !contender.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    guard case .queued(let contenderTicket, _) = try XCTUnwrap(result.load()) else {
      return XCTFail("gate contender did not queue")
    }
    XCTAssertEqual(fixture.once.cancel(contenderTicket), .cancelled)
    XCTAssertEqual(fixture.once.finish(thread: 1), .completed(woken: 0))
  }

  /// Blocking resolution re-enters the same primitive gate after the machine
  /// returns a timeout. The adapter must carry the caller's architecture hint
  /// through that re-entry rather than dropping it at the scheduler boundary.
  /// An auxiliary cancellation holds the gate in its inheritance publication
  /// until the timeout path's pause is observed, making the race deterministic.
  func testBlockingCancellationForwardsPauseToStateGate() throws {
    let fixture = try XCTUnwrap(OnceFixture(capacity: 3))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    let auxiliaryTicket = try XCTUnwrap(
      queuedTicket(fixture.once.begin(thread: 3, context: 30, precedence: 4)))

    let pauses = Atomic<Int>(0)
    let holderInsideGate = Atomic<Int>(0)
    let observedPauseInsideGate = Atomic<Int>(0)
    let holderBox = OnceThreadBox()
    let machine = OnceMachine()
    machine.end = .timeout
    machine.parkAction = {
      let holder = Thread {
        _ = fixture.once.cancel(auxiliaryTicket) { _ in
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
    }

    var blockingMachine: OnceMachine = machine
    XCTAssertEqual(
      fixture.once.beginBlocking(
        thread: 2, context: 20, precedence: 5,
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        machine: &blockingMachine),
      .timeout)
    let holder = try XCTUnwrap(holderBox.load())
    while !holder.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertEqual(holderInsideGate.load(ordering: .relaxed), 1)
    XCTAssertEqual(observedPauseInsideGate.load(ordering: .relaxed), 1)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(fixture.once.finish(thread: 1), .completed(woken: 0))
  }

  /// Cancellation and re-admission at a large mixed-precedence population are
  /// the timeout hot paths. The intrusive FIFO/free chains and inheritance
  /// heap keep each iteration bounded rather than scanning the fixed capacity.
  func testCancellationAndAdmissionBenchmarkAtScale() throws {
    let capacity = 1024
    let fixture = try XCTUnwrap(OnceFixture(capacity: capacity))
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 10, precedence: 2), .execute)
    func precedence(_ thread: UInt64) -> UInt32 {
      UInt32((thread &* 1_103_515_245 &+ 12_345) % 8192)
    }
    var current: OnceTicket?
    for thread in 2...UInt64(capacity) {
      guard case .queued(let ticket, _) = fixture.once.begin(
        thread: thread, context: thread * 100, precedence: precedence(thread))
      else { return XCTFail("initial thread \(thread) did not queue") }
      current = ticket
    }
    guard var ticket = current else { return XCTFail("tail ticket missing") }

    var failed = false
    var publications = 0
    measure {
      for round in 0..<256 {
        guard fixture.once.cancel(ticket, publishInheritance: { _ in publications &+= 1 }) == .cancelled
        else {
          failed = true
          continue
        }
        let thread = UInt64(capacity)
        guard case .queued(let replacement, _) = fixture.once.begin(
          thread: thread,
          context: UInt64(20_000 + round),
          precedence: precedence(thread))
        else {
          failed = true
          continue
        }
        ticket = replacement
      }
    }
    XCTAssertFalse(failed)
    XCTAssertNotEqual(publications, 0)
  }
}
