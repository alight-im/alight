import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private final class OnceResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  func store(_ value: Value) {
    lock.lock()
    stored = value
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

private final class OnceAsyncResult<Value>: @unchecked Sendable {
  let box = OnceResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runOnceAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> OnceAsyncResult<Value> {
  let result = OnceAsyncResult<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForOnceCondition(
  _ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000
) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishOnce<Value>(
  _ result: OnceAsyncResult<Value>, file: StaticString = #filePath, line: UInt = #line
) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish", file: file, line: line)
    return nil
  }
  return result.box.load()
}

private func parkOnceWaiter(
  _ fixture: HostedOnce,
  machine: HostedBlockingMachine,
  thread: UInt64,
  context: UInt64,
  precedence: UInt32,
  deadline: UInt64 = .max
) -> OnceAsyncResult<BlockingOnceEnd> {
  runOnceAsync {
    var machine = machine
    XCTAssertTrue(machine.bindCurrentThread(thread))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    return fixture.once.beginBlocking(
      thread: thread, context: context, precedence: precedence,
      deadline: deadline, machine: &machine)
  }
}

private struct HostedOnceScopedFailure: Error {}

private final class HostedOnceCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  func increment() {
    lock.lock()
    value += 1
    lock.unlock()
  }

  func load() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

final class HostedOnceEvidenceTests: XCTestCase {
  /// Abandoning a retryable attempt hands execution to the oldest parked
  /// waiter inside the same gate edge. That waiter's wake kind is execution
  /// rather than completion, so it inherits the initialization duty: it must
  /// be the thread that finishes the once, and the completion then releases
  /// any waiter parked behind it.
  func testOnceAbandonHandsExecutionToOldestParkedWaiter() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)

    let waiter = parkOnceWaiter(fixture, machine: machine, thread: 71, context: 710, precedence: 5)
    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 71) })

    var mainMachine = machine
    guard case .handedOff(let handoff) = fixture.once.abandonBlocking(thread: 1, machine: &mainMachine)
    else {
      return XCTFail("abandon did not hand execution to the parked waiter")
    }
    XCTAssertEqual(handoff.thread, 71)
    XCTAssertEqual(handoff.kind, .execute)
    XCTAssertEqual(finishOnce(waiter), .execute)

    // The inherited executor now owns the attempt: its finish publishes
    // permanent completion, and a later begin observes completion without
    // ever parking.
    XCTAssertEqual(fixture.once.finishBlocking(thread: 71, machine: &mainMachine), .completed(woken: 0))
    var observingMachine = machine
    XCTAssertEqual(
      fixture.once.beginBlocking(thread: 2, context: 21, precedence: 1, machine: &observingMachine),
      .complete)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Execution handoff is exact FIFO across a population of parked waiters:
  /// each abandonment selects the oldest remaining waiter, never a younger
  /// one, and the final executor's completion releases nobody because every
  /// earlier waiter already left the queue as an executor.
  func testOnceExecutionHandoffFollowsFifoAcrossWaiters() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)

    let first = parkOnceWaiter(fixture, machine: machine, thread: 72, context: 720, precedence: 5)
    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 72) })
    let second = parkOnceWaiter(fixture, machine: machine, thread: 73, context: 730, precedence: 6)
    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 73) })

    var mainMachine = machine
    guard case .handedOff(let firstHandoff) = fixture.once.abandonBlocking(thread: 1, machine: &mainMachine)
    else {
      return XCTFail("first abandon did not hand off")
    }
    XCTAssertEqual(firstHandoff.thread, 72)
    XCTAssertEqual(finishOnce(first), .execute)
    // The younger waiter is still exactly parked: handoff is not a broadcast.
    XCTAssertTrue(machine.isParked(thread: 73))

    guard case .handedOff(let secondHandoff) = fixture.once.abandonBlocking(thread: 72, machine: &mainMachine)
    else {
      return XCTFail("second abandon did not hand off")
    }
    XCTAssertEqual(secondHandoff.thread, 73)
    XCTAssertEqual(finishOnce(second), .execute)

    XCTAssertEqual(fixture.once.finishBlocking(thread: 73, machine: &mainMachine), .completed(woken: 0))
    XCTAssertEqual(machine.parkedThreadCount, 0)
    // Both handoff wakes are exact diagnostic evidence in FIFO thread order.
    let handoffThreads = machine.events().compactMap { event -> UInt64? in
      if case .onceWake(let wake) = event, wake.kind == .execute { return wake.thread }
      return nil
    }
    XCTAssertEqual(handoffThreads, [72, 73])
  }

  /// Completion of the once releases every still parked waiter in one
  /// permanent edge. Both waiters resume with completion evidence rather than
  /// executor duty, and neither ever runs the initialization.
  func testOnceCompletionReleasesWholeParkedPopulation() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)

    let first = parkOnceWaiter(fixture, machine: machine, thread: 74, context: 740, precedence: 5)
    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 74) })
    let second = parkOnceWaiter(fixture, machine: machine, thread: 75, context: 750, precedence: 6)
    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 75) })

    var mainMachine = machine
    XCTAssertEqual(fixture.once.finishBlocking(thread: 1, machine: &mainMachine), .completed(woken: 2))
    XCTAssertEqual(finishOnce(first), .complete)
    XCTAssertEqual(finishOnce(second), .complete)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    // Completion wakes carry no inherited execution state.
    let completionWakes = machine.events().compactMap { event -> OnceWake? in
      if case .onceWake(let wake) = event, wake.kind == .complete { return wake }
      return nil
    }
    XCTAssertEqual(completionWakes.count, 2)
    XCTAssertEqual(completionWakes.map { $0.inheritedPrecedence }, [0, 0])
  }

  /// A timed-out waiter retracts only its own wait: the executor is
  /// undisturbed and still owns the attempt, completion later succeeds, and
  /// the once opens for every later caller.
  func testOnceWaiterTimeoutLeavesExecutionUndisturbed() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)

    let waiter = parkOnceWaiter(
      fixture, machine: machine, thread: 76, context: 760, precedence: 5,
      deadline: HostedBlockingMachine.monotonicNow() + 3_000_000)
    XCTAssertEqual(finishOnce(waiter), .timeout)
    XCTAssertEqual(machine.parkedThreadCount, 0)

    var mainMachine = machine
    XCTAssertEqual(fixture.once.finishBlocking(thread: 1, machine: &mainMachine), .completed(woken: 0))
    var observingMachine = machine
    XCTAssertEqual(
      fixture.once.beginBlocking(thread: 2, context: 21, precedence: 1, machine: &observingMachine),
      .complete)
  }

  /// A cancellation that loses to execution handoff still returns `.execute`:
  /// the grant edge won inside the primitive before the scheduler edge
  /// resumed the waiter, so the caller owns the initialization attempt even
  /// though cancellation is what ended its park.
  func testOnceCancellationLosingToHandoffStillInheritsExecution() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)

    let waiter = parkOnceWaiter(fixture, machine: machine, thread: 77, context: 770, precedence: 5)
    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 77) })

    var mainMachine = machine
    guard case .handedOff = fixture.once.abandonBlocking(thread: 1, machine: &mainMachine) else {
      return XCTFail("abandon did not hand off")
    }
    // The cancellation is published after the handoff grant. Publication
    // order makes it the loser: the adapter resolves the primitive race as
    // execution inheritance rather than cancellation.
    machine.cancelPark(thread: 77)
    XCTAssertEqual(finishOnce(waiter), .execute)

    XCTAssertEqual(fixture.once.finishBlocking(thread: 77, machine: &mainMachine), .completed(woken: 0))
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A waiter whose precedence exceeds the executor's inherited state
  /// publishes exact donation evidence naming the executor at admission time,
  /// before its park begins. Lower-precedence admission behind the same
  /// executor adds no second donation once inheritance already covers it.
  func testOnceAdmissionPublishesExactDonationEvidence() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)

    let waiter = parkOnceWaiter(fixture, machine: machine, thread: 78, context: 780, precedence: 9)
    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 78) })

    let donations = machine.events().compactMap { event -> OnceDonation? in
      if case .onceDonation(let donation) = event { return donation }
      return nil
    }
    XCTAssertEqual(donations.count, 1)
    XCTAssertEqual(donations.first?.executor, 1)
    XCTAssertEqual(donations.first?.precedence, 9)
    XCTAssertEqual(donations.first?.context, 780)

    var mainMachine = machine
    XCTAssertEqual(fixture.once.finishBlocking(thread: 1, machine: &mainMachine), .completed(woken: 1))
    XCTAssertEqual(finishOnce(waiter), .complete)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Abandonment with no waiter returns the once to idle rather than
  /// completing it: a later begin starts a fresh attempt as executor instead
  /// of observing completion, because no initialization ever succeeded.
  func testOnceIdleAbandonDoesNotComplete() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    var machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)
    XCTAssertEqual(fixture.once.abandonBlocking(thread: 1, machine: &machine), .idle)
    // The attempt was rolled back, so the next begin is a new executor, not
    // a completion observer.
    XCTAssertEqual(fixture.once.begin(thread: 2, context: 21, precedence: 1), .execute)
    XCTAssertEqual(fixture.once.finishBlocking(thread: 2, machine: &machine), .completed(woken: 0))
    XCTAssertEqual(fixture.once.begin(thread: 3, context: 31, precedence: 1), .complete)
  }

  /// The bound scoped form supplies only identity. Without a live host-thread
  /// binding it answers nil before touching the once: no executor is admitted
  /// and the initialization body is never invoked.
  func testScopedOnceCurrentThreadUnboundDoesNotTouchPrimitive() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    var bodyCount = 0

    XCTAssertNil(
      fixture.executeCurrentThreadBlocking(
        context: 900, precedence: 4, machine: machine
      ) {
        bodyCount += 1
      })
    XCTAssertEqual(bodyCount, 0)
    XCTAssertFalse(fixture.once.isComplete())
  }

  /// A bound scoped execution runs the body once and publishes permanent
  /// completion before returning. Re-entering from the same bound thread then
  /// observes completion rather than executing a second body.
  func testScopedOnceCurrentThreadBoundExecutionPublishesCompletion() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(90))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var bodyCount = 0

    XCTAssertEqual(
      fixture.executeCurrentThreadBlocking(
        context: 900, precedence: 4, machine: machine
      ) {
        bodyCount += 1
      },
      .executed)
    XCTAssertEqual(bodyCount, 1)
    XCTAssertTrue(fixture.once.isComplete())

    XCTAssertEqual(
      fixture.executeCurrentThreadBlocking(
        context: 900, precedence: 4, machine: machine
      ) {
        bodyCount += 1
      },
      .complete)
    XCTAssertEqual(bodyCount, 1)
  }

  /// The hosted interrupt form inherits the primitive boundary exactly:
  /// admission and completion publication are masked state mutations, while
  /// the arbitrary initialization body runs outside the architecture mask.
  func testScopedOnceCurrentThreadInterruptsMaskGateEdgesButNotBody() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(91))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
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

    XCTAssertEqual(
      fixture.executeCurrentThreadBlockingInterrupts(
        context: 910, precedence: 4, machine: machine,
        mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(depth, 0)
      },
      .executed)
    XCTAssertEqual(events, ["mask", "restore42", "body", "mask", "restore42"])
    XCTAssertEqual(depth, 0)
    XCTAssertTrue(fixture.once.isComplete())
  }

  /// A real host-thread executor that throws does not strand a parked peer.
  /// Abandonment is published before the error escapes the first scoped call;
  /// the oldest bound waiter resumes with executor duty, runs its body once
  /// and publishes completion. Neither body runs a second time.
  func testScopedOnceCurrentThreadThrowingExecutorHandsRetryToParkedBoundWaiter() throws {
    let fixture = try XCTUnwrap(HostedOnce())
    let machine = HostedBlockingMachine()
    let firstStarted = DispatchSemaphore(value: 0)
    let allowThrow = DispatchSemaphore(value: 0)
    let firstBodyCount = HostedOnceCounter()
    let inheritedBodyCount = HostedOnceCounter()

    let first = runOnceAsync { () -> String in
      XCTAssertTrue(machine.bindCurrentThread(92))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      do {
        _ = try fixture.executeCurrentThreadBlocking(
          context: 920, precedence: 4, machine: machine
        ) {
          firstBodyCount.increment()
          firstStarted.signal()
          _ = allowThrow.wait(timeout: .now() + 2)
          throw HostedOnceScopedFailure()
        }
        return "missing error"
      } catch {
        return error is HostedOnceScopedFailure ? "failure" : "wrong error"
      }
    }

    guard firstStarted.wait(timeout: .now() + 2) == .success else {
      return XCTFail("first scoped executor did not enter its body")
    }

    let second = runOnceAsync { () -> BlockingOnceExecutionResult? in
      XCTAssertTrue(machine.bindCurrentThread(93))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.executeCurrentThreadBlocking(
        context: 930, precedence: 5, machine: machine
      ) {
        inheritedBodyCount.increment()
      }
    }

    XCTAssertTrue(waitForOnceCondition { machine.isParked(thread: 93) })
    allowThrow.signal()

    XCTAssertEqual(finishOnce(first), "failure")
    XCTAssertEqual(finishOnce(second), .executed)
    XCTAssertEqual(firstBodyCount.load(), 1)
    XCTAssertEqual(inheritedBodyCount.load(), 1)
    XCTAssertTrue(fixture.once.isComplete())
    XCTAssertEqual(machine.parkedThreadCount, 0)

    XCTAssertTrue(machine.bindCurrentThread(94))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var observerBodyCount = 0
    XCTAssertEqual(
      fixture.executeCurrentThreadBlocking(
        context: 940, precedence: 1, machine: machine
      ) {
        observerBodyCount += 1
      },
      .complete)
    XCTAssertEqual(observerBodyCount, 0)
  }
}
