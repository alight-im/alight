import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private struct GroupOwnerScopedFailure: Error {}

private final class GroupOwnerResultBox<Value>: @unchecked Sendable {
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

private final class GroupOwnerAsync<Value>: @unchecked Sendable {
  let box = GroupOwnerResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runGroupOwnerAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> GroupOwnerAsync<Value> {
  let result = GroupOwnerAsync<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForGroupOwner(_ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishGroupOwner<Value>(_ result: GroupOwnerAsync<Value>) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish")
    return nil
  }
  return result.box.load()
}

final class HostedBlockingGroupOwnerTests: XCTestCase {
  /// Every current-thread form answers nil before touching primitive state
  /// when the calling host thread owns no machine binding. Direct primitive
  /// use of the same objects remains possible unchanged.
  func testUnboundFormsDoNotMutate() throws {
    let machine = HostedBlockingMachine()

    let once = try XCTUnwrap(HostedOnce(capacity: 2))
    XCTAssertNil(
      once.beginCurrentThreadBlocking(context: 1, precedence: 1, machine: machine))
    XCTAssertNil(once.finishCurrentThreadBlocking(machine: machine))
    XCTAssertNil(once.abandonCurrentThreadBlocking(machine: machine))
    var unboundOnceTryBodyRuns = 0
    XCTAssertNil(
      once.tryExecuteCurrentThreadBlocking(context: 1, precedence: 1, machine: machine) {
        unboundOnceTryBodyRuns += 1
      })
    XCTAssertEqual(unboundOnceTryBodyRuns, 0)
    XCTAssertEqual(
      once.once.begin(thread: 9, context: 9, precedence: 1), .execute)
    XCTAssertEqual(once.once.abandon(thread: 9), .idle)

    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    XCTAssertNil(
      condition.waitCurrentThreadBlocking(
        mutex: mutex, context: 1, precedence: 1, ownerRunning: false, machine: machine))
    XCTAssertNil(condition.signalCurrentThreadBlocking(mutex: mutex, machine: machine))
    XCTAssertNil(condition.broadcastCurrentThreadBlocking(mutex: mutex, machine: machine))
    XCTAssertEqual(condition.condition.queuedCount(), 0)

    let phaser = try XCTUnwrap(HostedPhaser(partyCapacity: 2))
    guard case .registered(let registration) = phaser.phaser.register() else {
      return XCTFail("registration failed")
    }
    XCTAssertNil(
      phaser.arriveCurrentThreadBlocking(registration, context: 1, machine: machine))
    XCTAssertEqual(phaser.phaser.snapshot().registered, 1)
    XCTAssertEqual(phaser.phaser.snapshot().arrived, 0)

    let group = try XCTUnwrap(HostedWorkGroup(capacity: 2, maximumActive: 8))
    XCTAssertEqual(group.group.add(), .added(active: 1))
    XCTAssertNil(group.waitCurrentThreadBlocking(context: 1, machine: machine))
    var unboundGroupBodyRuns = 0
    let unboundGroup: HostedBlockingScopedWorkGroupWaitResult<Int> =
      group.withWaitCurrentThreadBlocking(context: 1, machine: machine) {
        unboundGroupBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundGroup else {
      return XCTFail("unbound scoped work-group wait did not answer unbound")
    }
    XCTAssertEqual(unboundGroupBodyRuns, 0)
    // The refused waits queued nothing: the single added item still drains to
    // the inactive edge with no waiter releases.
    XCTAssertEqual(group.group.done(), .inactive(releases: 0))
  }

  /// A blocked once waiter admitted through the bound form is woken by the
  /// executor's bound finish with the exact completion grant: parking,
  /// wake matching and the completion edge all follow the binding rather
  /// than any caller-supplied identifier.
  func testOnceBoundExecutorWakesBoundWaiter() throws {
    let once = try XCTUnwrap(HostedOnce(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      once.beginCurrentThreadBlocking(context: 11, precedence: 1, machine: machine),
      .execute)

    let waiter = runGroupOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return once.beginCurrentThreadBlocking(context: 21, precedence: 4, machine: machine)
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })
    guard case .completed(let woken) = once.finishCurrentThreadBlocking(machine: machine)
    else {
      return XCTFail("bound finish did not publish completion")
    }
    XCTAssertEqual(woken, 1)
    XCTAssertEqual(finishGroupOwner(waiter), .complete)

    // The completion edge is permanent: a fresh bound begin completes
    // without parking at all.
    XCTAssertEqual(
      once.beginCurrentThreadBlocking(context: 12, precedence: 1, machine: machine),
      .complete)
  }

  /// A retryable once attempt abandoned through the bound form hands
  /// execution to the exact bound waiter, whose parked admission resumes as
  /// the new executor.
  func testOnceBoundAbandonHandsOffExecution() throws {
    let once = try XCTUnwrap(HostedOnce(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      once.beginCurrentThreadBlocking(context: 11, precedence: 1, machine: machine),
      .execute)

    let waiter = runGroupOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = once.beginCurrentThreadBlocking(context: 21, precedence: 4, machine: machine)
      if end == .execute {
        _ = once.finishCurrentThreadBlocking(machine: machine)
      }
      return end
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })
    guard case .handedOff = once.abandonCurrentThreadBlocking(machine: machine) else {
      return XCTFail("bound abandon did not hand execution to the waiter")
    }
    XCTAssertEqual(finishGroupOwner(waiter), .execute)
  }

  /// Bound nonblocking once execution preserves exact running and complete
  /// evidence without parking or manufacturing waiter storage, while a fresh
  /// once admitted through the same binding executes and publishes permanent
  /// completion through the hosted machine.
  func testOnceBoundTryExecuteRunningCompleteAndSuccess() throws {
    let runningOnce = try XCTUnwrap(HostedOnce(capacity: 2))
    let freshOnce = try XCTUnwrap(HostedOnce(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      runningOnce.once.begin(thread: 9, context: 11, precedence: 1),
      .execute)
    var runningBodyRuns = 0
    XCTAssertEqual(
      runningOnce.tryExecuteCurrentThreadBlocking(
        context: 12, precedence: 3, machine: machine
      ) {
        runningBodyRuns += 1
      },
      .running)
    XCTAssertEqual(runningBodyRuns, 0)
    XCTAssertEqual(runningOnce.once.queuedCount(), 0)
    XCTAssertEqual(runningOnce.once.finish(thread: 9), .completed(woken: 0))

    var completeBodyRuns = 0
    XCTAssertEqual(
      runningOnce.tryExecuteCurrentThreadBlocking(
        context: 12, precedence: 3, machine: machine
      ) {
        completeBodyRuns += 1
      },
      .complete)
    XCTAssertEqual(completeBodyRuns, 0)

    var freshBodyRuns = 0
    XCTAssertEqual(
      freshOnce.tryExecuteCurrentThreadBlocking(
        context: 12, precedence: 3, machine: machine
      ) {
        freshBodyRuns += 1
      },
      .executed)
    XCTAssertEqual(freshBodyRuns, 1)
    XCTAssertTrue(freshOnce.once.isComplete())
  }

  /// The bound interrupt form preserves the primitive's independent masked
  /// admission and completion edges while leaving the initialization body
  /// outside every architecture mask.
  func testOnceBoundTryExecuteInterruptsMaskPrimitiveEdgesOnly() throws {
    let once = try XCTUnwrap(HostedOnce(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      once.tryExecuteCurrentThreadBlockingInterrupts(
        context: 11, precedence: 1, machine: machine,
        mask: mask, restore: restore
      ) {
        events.append("body")
      },
      .executed)
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "body",
      "mask", "restore:91",
    ])
  }

  /// A condition wait through the bound form performs the exact
  /// queue-before-release edge: the signaler cannot pass the waiter, the
  /// bound signal wakes exactly one parked waiter, and the waiter's
  /// reacquisition of the mutex completes the composition.
  func testConditionBoundWaitAndSignal() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runGroupOwnerAsync { () -> ConditionWaitEnd? in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      guard
        mutex.lockCurrentThreadBlocking(
          context: 21, precedence: 1, ownerRunning: false, machine: machine) == .acquired
      else { return nil }
      let end = condition.waitCurrentThreadBlocking(
        mutex: mutex, context: 21, precedence: 1, ownerRunning: true, machine: machine)
      if end != nil {
        _ = mutex.unlockCurrentThreadBlocking(machine: machine)
      }
      return end
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })

    // The waiter released the mutex as part of the wait composition, so the
    // signaler can acquire it through its own bound form.
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    XCTAssertEqual(
      condition.signalCurrentThreadBlocking(mutex: mutex, machine: machine),
      .woken(1))
    XCTAssertEqual(mutex.unlockCurrentThreadBlocking(machine: machine), .unlocked)

    guard case .complete(.signalled)? = finishGroupOwner(waiter) else {
      return XCTFail("bound condition wait did not complete signalled")
    }
  }

  /// A bound predicate wait rewaits through wakeups that do not establish
  /// the predicate and completes only when the predicate holds under the
  /// reacquired mutex.
  func testConditionBoundWaitUntilRewaits() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    let ready = GroupOwnerResultBox<Bool>()
    ready.store(false)
    // The predicate is evaluated only by the one waiting thread, so the
    // count has a single writer; the box's lock publishes it to the test.
    let evaluations = GroupOwnerResultBox<Int>()
    evaluations.store(0)
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runGroupOwnerAsync { () -> ConditionWaitEnd? in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      guard
        mutex.lockCurrentThreadBlocking(
          context: 21, precedence: 1, ownerRunning: false, machine: machine) == .acquired
      else { return nil }
      let end = condition.waitCurrentThreadBlockingUntil(
        mutex: mutex, context: 21, precedence: 1, ownerRunning: true,
        machine: machine,
        until: {
          evaluations.store((evaluations.load() ?? 0) + 1)
          return ready.load() == true
        })
      if end != nil {
        _ = mutex.unlockCurrentThreadBlocking(machine: machine)
      }
      return end
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })

    // First signal without establishing the predicate: the waiter rewaits.
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    XCTAssertEqual(
      condition.signalCurrentThreadBlocking(mutex: mutex, machine: machine),
      .woken(1))
    // The unlock's exact evidence is timing-dependent: whether the woken
    // waiter has already queued for reacquisition decides between a plain
    // release and a handoff, and both are correct.
    guard let firstUnlock = mutex.unlockCurrentThreadBlocking(machine: machine) else {
      return XCTFail("unbound unlock")
    }
    switch firstUnlock {
    case .unlocked, .handedOff: break
    default: XCTFail("unexpected unlock evidence \(firstUnlock)")
    }

    // Park evidence alone cannot distinguish the consumed first admission
    // from the rewait: the woken thread may not have resumed yet. The
    // predicate runs only under the reacquired mutex, so a second evaluation
    // proves the first wake was consumed; the acquisition below then proves
    // the rewait's queue-before-release edge, because queue admission
    // precedes the mutex release that acquisition observes.
    XCTAssertTrue(waitForGroupOwner { (evaluations.load() ?? 0) >= 2 })

    // Second signal with the predicate established: the wait completes.
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    ready.store(true)
    XCTAssertEqual(
      condition.signalCurrentThreadBlocking(mutex: mutex, machine: machine),
      .woken(1))
    guard let secondUnlock = mutex.unlockCurrentThreadBlocking(machine: machine) else {
      return XCTFail("unbound unlock")
    }
    switch secondUnlock {
    case .unlocked, .handedOff: break
    default: XCTFail("unexpected unlock evidence \(secondUnlock)")
    }

    guard case .complete(.signalled)? = finishGroupOwner(waiter) else {
      return XCTFail("bound predicate wait did not complete signalled")
    }
  }

  /// An unbound scoped condition section refuses before touching either the
  /// mutex or condition and runs neither predicate nor body.
  func testScopedConditionUnboundRunsNothingAndDoesNotMutate() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    var predicateSamples = 0
    var bodyRuns = 0

    let result: HostedBlockingScopedConditionResult<Int> = condition
      .withMutexCurrentThreadBlockingUntil(
        mutex: mutex, context: 1, precedence: 1, ownerRunning: false,
        machine: machine,
        until: {
          predicateSamples += 1
          return true
        },
        {
          bodyRuns += 1
          return 1
        })
    guard case .unbound = consume result else {
      return XCTFail("unbound scoped condition was not refused")
    }
    XCTAssertEqual(predicateSamples, 0)
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(condition.condition.queuedCount(), 0)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
  }

  /// A bound already-satisfied scoped condition keeps the body inside mutex
  /// ownership and releases exactly that ownership before returning.
  func testScopedConditionBoundAlreadySatisfiedCompletesAndReleases() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var bodyRuns = 0

    let result: HostedBlockingScopedConditionResult<Int> = condition
      .withMutexCurrentThreadBlockingUntil(
        mutex: mutex, context: 11, precedence: 1, ownerRunning: false,
        machine: machine,
        until: { true },
        { () -> Int in
          bodyRuns += 1
          XCTAssertEqual(mutex.mutex.currentOwner(), 1)
          return 19
        })
    guard case .completed(let value, satisfaction: let satisfaction) = consume result else {
      return XCTFail("bound scoped condition did not complete")
    }
    XCTAssertEqual(value, 19)
    XCTAssertEqual(satisfaction, .alreadySatisfied)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
    XCTAssertEqual(condition.condition.queuedCount(), 0)
  }

  /// A throwing hosted scoped body cannot strand the hidden mutex ownership:
  /// the same deferred primitive release runs before the error escapes.
  func testScopedConditionBoundThrowingBodyReleasesMutex() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var bodyRuns = 0

    do {
      let result: HostedBlockingScopedConditionResult<Int> = try condition
        .withMutexCurrentThreadBlockingUntil(
          mutex: mutex, context: 11, precedence: 1, ownerRunning: false,
          machine: machine,
          until: { true },
          { () throws -> Int in
            bodyRuns += 1
            throw GroupOwnerScopedFailure()
          })
      _ = consume result
      XCTFail("throwing scoped condition body returned normally")
    } catch {
      XCTAssertTrue(error is GroupOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
  }

  /// The hosted scoped form uses the bound identity for the whole blocking
  /// composition: the waiter parks, the bound signaler establishes the
  /// predicate under the same mutex, and the waiter resumes into its body
  /// with ownership reacquired before the scoped release.
  func testScopedConditionBoundSignalCompletesParkedWaiter() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    let ready = GroupOwnerResultBox<Bool>()
    ready.store(false)
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runGroupOwnerAsync { () -> Int in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedConditionResult<Int> = condition
        .withMutexCurrentThreadBlockingUntil(
          mutex: mutex, context: 21, precedence: 1, ownerRunning: true,
          machine: machine,
          until: { ready.load() == true },
          { 33 })
      guard case .completed(let value, satisfaction: let satisfaction) = consume result else {
        return -1
      }
      return satisfaction == .signalled ? value : -2
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    ready.store(true)
    XCTAssertEqual(
      condition.signalCurrentThreadBlocking(mutex: mutex, machine: machine),
      .woken(1))
    guard let unlock = mutex.unlockCurrentThreadBlocking(machine: machine) else {
      return XCTFail("unbound unlock")
    }
    switch unlock {
    case .unlocked, .handedOff: break
    default: XCTFail("unexpected unlock evidence \(unlock)")
    }

    XCTAssertEqual(finishGroupOwner(waiter), 33)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
    XCTAssertEqual(condition.condition.queuedCount(), 0)
  }

  /// Interrupt-safe hosted scoped forms retain exact mask/restore balance
  /// across initial acquisition and the deferred release while the predicate
  /// and body execute outside the architecture mask.
  func testScopedConditionBoundInterruptFormBalancesMasks() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var masks = 0
    var restores = 0

    let result: HostedBlockingScopedConditionResult<Int> = condition
      .withMutexCurrentThreadBlockingUntilInterrupts(
        mutex: mutex, context: 11, precedence: 1, ownerRunning: false,
        machine: machine,
        mask: {
          masks += 1
          return UInt64(masks)
        },
        restore: { token in
          XCTAssertEqual(token, UInt64(masks))
          restores += 1
        },
        until: { true },
        { 24 })
    guard case .completed(let value, satisfaction: let satisfaction) = consume result else {
      return XCTFail("interrupt scoped condition did not complete")
    }
    XCTAssertEqual(value, 24)
    XCTAssertEqual(satisfaction, .alreadySatisfied)
    XCTAssertEqual(masks, restores)
    XCTAssertGreaterThanOrEqual(masks, 2)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
  }

  /// Unbound scoped signal and broadcast publication refuse before touching
  /// the condition or running either producing body. The refusal is binding
  /// evidence, not mutex-ownership evidence.
  func testScopedConditionPublicationUnboundRunsNothingAndDoesNotMutate() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    var signalBodyRuns = 0
    var broadcastBodyRuns = 0

    let signal: HostedBlockingScopedConditionSignalResult<Int> = condition
      .withSignalCurrentThreadBlocking(mutex: mutex, machine: machine) {
        signalBodyRuns += 1
        return 1
      }
    guard case .unbound = consume signal else {
      return XCTFail("unbound scoped condition signal was not refused")
    }
    let broadcast: HostedBlockingScopedConditionSignalResult<Int> = condition
      .withBroadcastCurrentThreadBlocking(mutex: mutex, machine: machine) {
        broadcastBodyRuns += 1
        return 2
      }
    guard case .unbound = consume broadcast else {
      return XCTFail("unbound scoped condition broadcast was not refused")
    }
    XCTAssertEqual(signalBodyRuns, 0)
    XCTAssertEqual(broadcastBodyRuns, 0)
    XCTAssertEqual(condition.condition.queuedCount(), 0)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
  }

  /// A bound thread that does not own the associated mutex is the advanced
  /// composition's upfront `.invalid` refusal. Ownership does not depend on
  /// the body, so neither publication shape runs its body or mutates the
  /// queue.
  func testScopedConditionPublicationNonOwnerRunsNothing() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    XCTAssertEqual(
      mutex.mutex.lock(thread: 9, context: 91, precedence: 7, ownerRunning: false),
      .acquired)
    var signalBodyRuns = 0
    var broadcastBodyRuns = 0
    var interruptEvents: [String] = []

    let signal: HostedBlockingScopedConditionSignalResult<Int> = condition
      .withSignalCurrentThreadBlocking(mutex: mutex, machine: machine) {
        signalBodyRuns += 1
        return 1
      }
    guard case .invalid = consume signal else {
      return XCTFail("non-owner scoped condition signal was not refused")
    }
    let broadcast: HostedBlockingScopedConditionSignalResult<Int> = condition
      .withBroadcastCurrentThreadBlockingInterrupts(
        mutex: mutex, machine: machine,
        mask: {
          interruptEvents.append("mask")
          return 71
        },
        restore: { token in
          interruptEvents.append("restore:\(token)")
        }
      ) {
        broadcastBodyRuns += 1
        return 2
      }
    guard case .invalid = consume broadcast else {
      return XCTFail("non-owner scoped condition broadcast was not refused")
    }
    XCTAssertEqual(signalBodyRuns, 0)
    XCTAssertEqual(broadcastBodyRuns, 0)
    XCTAssertEqual(interruptEvents, [])
    XCTAssertEqual(condition.condition.queuedCount(), 0)
    XCTAssertEqual(mutex.mutex.unlock(thread: 9), .unlocked)
  }

  /// A bound scoped signal uses the machine binding as the ownership
  /// identity. Its body runs once while that thread owns the mutex and
  /// before publication; the deferred edge then wakes the exact parked
  /// waiter and pairs the body result with the exact count.
  func testScopedConditionSignalBoundPublicationWakesParkedWaiter() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    let ready = GroupOwnerResultBox<Bool>()
    ready.store(false)
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runGroupOwnerAsync { () -> Int in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedConditionResult<Int> = condition
        .withMutexCurrentThreadBlockingUntil(
          mutex: mutex, context: 21, precedence: 1, ownerRunning: true,
          machine: machine,
          until: { ready.load() == true },
          { 33 })
      guard case .completed(let value, satisfaction: let satisfaction) = consume result else {
        return -1
      }
      return satisfaction == .signalled ? value : -2
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    ready.store(true)

    let publication: HostedBlockingScopedConditionSignalResult<Int> = condition
      .withSignalCurrentThreadBlocking(mutex: mutex, machine: machine) {
        XCTAssertEqual(mutex.mutex.currentOwner(), 1)
        XCTAssertEqual(condition.condition.queuedCount(), 1)
        return 57
      }
    guard case .woken(let value, count: let count) = consume publication else {
      return XCTFail("bound scoped condition signal did not publish")
    }
    XCTAssertEqual(value, 57)
    XCTAssertEqual(count, 1)
    guard let unlock = mutex.unlockCurrentThreadBlocking(machine: machine) else {
      return XCTFail("unbound unlock")
    }
    switch unlock {
    case .unlocked, .handedOff: break
    default: XCTFail("unexpected unlock evidence \(unlock)")
    }

    XCTAssertEqual(finishGroupOwner(waiter), 33)
    XCTAssertEqual(condition.condition.queuedCount(), 0)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
  }

  /// A throwing producer cannot strand a condition waiter behind the work
  /// it had already represented as ending: the bound scoped signal still
  /// publishes exactly once before the error escapes.
  func testScopedConditionSignalThrowingBodyStillWakesParkedWaiter() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    let ready = GroupOwnerResultBox<Bool>()
    ready.store(false)
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runGroupOwnerAsync { () -> Int in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedConditionResult<Int> = condition
        .withMutexCurrentThreadBlockingUntil(
          mutex: mutex, context: 21, precedence: 1, ownerRunning: true,
          machine: machine,
          until: { ready.load() == true },
          { 34 })
      guard case .completed(let value, satisfaction: let satisfaction) = consume result else {
        return -1
      }
      return satisfaction == .signalled ? value : -2
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    ready.store(true)
    var bodyRuns = 0

    do {
      let throwing: HostedBlockingScopedConditionSignalResult<Int> = try condition
        .withSignalCurrentThreadBlocking(mutex: mutex, machine: machine) { () throws -> Int in
          bodyRuns += 1
          throw GroupOwnerScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped condition signal returned normally")
    } catch {
      XCTAssertTrue(error is GroupOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    guard let unlock = mutex.unlockCurrentThreadBlocking(machine: machine) else {
      return XCTFail("unbound unlock")
    }
    switch unlock {
    case .unlocked, .handedOff: break
    default: XCTFail("unexpected unlock evidence \(unlock)")
    }

    XCTAssertEqual(finishGroupOwner(waiter), 34)
    XCTAssertEqual(condition.condition.queuedCount(), 0)
  }

  /// A bound scoped broadcast drains exactly the currently parked
  /// generation. The interrupt form keeps the producing body outside the
  /// architecture mask and performs the complete queue-gated drain in one
  /// mask/restore pair.
  func testScopedConditionBroadcastInterruptsDrainsParkedGeneration() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    let ready = GroupOwnerResultBox<Bool>()
    ready.store(false)
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    func waiter(_ thread: UInt64, context: UInt64, value: Int) -> GroupOwnerAsync<Int> {
      runGroupOwnerAsync { () -> Int in
        XCTAssertTrue(machine.bindCurrentThread(thread))
        defer { XCTAssertTrue(machine.unbindCurrentThread()) }
        let result: HostedBlockingScopedConditionResult<Int> = condition
          .withMutexCurrentThreadBlockingUntil(
            mutex: mutex, context: context, precedence: 1, ownerRunning: true,
            machine: machine,
            until: { ready.load() == true },
            { value })
        guard case .completed(let completed, satisfaction: let satisfaction) = consume result else {
          return -1
        }
        return satisfaction == .signalled ? completed : -2
      }
    }
    let first = waiter(2, context: 21, value: 31)
    let second = waiter(3, context: 31, value: 32)

    XCTAssertTrue(waitForGroupOwner {
      machine.isParked(thread: 2) && machine.isParked(thread: 3)
    })
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    ready.store(true)
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 63
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let publication: HostedBlockingScopedConditionSignalResult<Int> = condition
      .withBroadcastCurrentThreadBlockingInterrupts(
        mutex: mutex, machine: machine, mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(mutex.mutex.currentOwner(), 1)
        XCTAssertEqual(condition.condition.queuedCount(), 2)
        return 58
      }
    guard case .woken(let value, count: let count) = consume publication else {
      return XCTFail("bound scoped condition broadcast did not publish")
    }
    XCTAssertEqual(value, 58)
    XCTAssertEqual(count, 2)
    XCTAssertEqual(events, ["body", "mask", "restore:63"])
    guard let unlock = mutex.unlockCurrentThreadBlocking(machine: machine) else {
      return XCTFail("unbound unlock")
    }
    switch unlock {
    case .unlocked, .handedOff: break
    default: XCTFail("unexpected unlock evidence \(unlock)")
    }

    XCTAssertEqual(finishGroupOwner(first), 31)
    XCTAssertEqual(finishGroupOwner(second), 32)
    XCTAssertEqual(condition.condition.queuedCount(), 0)
    XCTAssertEqual(mutex.mutex.currentOwner(), 0)
  }

  /// The interrupt-safe scoped signal forwards the architecture masking
  /// closures unchanged. With no waiter the zero count is exact empty
  /// publication evidence, and the only masked interval is the deferred
  /// queue-gate edge after the body.
  func testScopedConditionSignalInterruptsEmptyPublicationMasksOnlyQueueGate() throws {
    let condition = try XCTUnwrap(HostedCondition(capacity: 2))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    XCTAssertEqual(
      mutex.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 41
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let publication: HostedBlockingScopedConditionSignalResult<Int> = condition
      .withSignalCurrentThreadBlockingInterrupts(
        mutex: mutex, machine: machine, mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(mutex.mutex.currentOwner(), 1)
        return 59
      }
    guard case .woken(let value, count: 0) = consume publication else {
      return XCTFail("empty scoped condition signal was not exact zero evidence")
    }
    XCTAssertEqual(value, 59)
    XCTAssertEqual(events, ["body", "mask", "restore:41"])
    XCTAssertEqual(mutex.unlockCurrentThreadBlocking(machine: machine), .unlocked)
  }

  /// Hosted scoped broadcast publication turnover at fixed scale. Each
  /// measured iteration refills the queue to capacity and drains it through
  /// one bound scope, so the measurement covers the complete hosted binding,
  /// body, queue-gate and scheduler-forwarding edge rather than a single
  /// convenient fast path.
  func testScopedConditionBroadcastTurnoverBenchmarkAtScale() throws {
    let count = 128
    let condition = try XCTUnwrap(HostedCondition(capacity: count))
    let mutex = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    measure {
      for index in 0..<count {
        let thread = UInt64(index + 2)
        let context = UInt64(2_000 + index)
        XCTAssertEqual(
          mutex.mutex.lock(
            thread: thread, context: context, precedence: 1, ownerRunning: false),
          .acquired)
        guard case .queued = condition.condition.prepareForWait(
          mutex: mutex.mutex, thread: thread, context: context)
        else {
          XCTFail("fixed waiter admission failed")
          return
        }
        XCTAssertEqual(mutex.mutex.unlock(thread: thread), .unlocked)
      }
      XCTAssertEqual(
        mutex.lockCurrentThreadBlocking(
          context: 11, precedence: 1, ownerRunning: false, machine: machine),
        .acquired)
      let publication: HostedBlockingScopedConditionSignalResult<Int> = condition
        .withBroadcastCurrentThreadBlocking(mutex: mutex, machine: machine) { 60 }
      guard case .woken(_, count: let woken) = consume publication else {
        XCTFail("hosted scoped condition broadcast did not complete")
        return
      }
      XCTAssertEqual(woken, UInt32(count))
      XCTAssertEqual(mutex.unlockCurrentThreadBlocking(machine: machine), .unlocked)
    }
    XCTAssertEqual(condition.condition.queuedCount(), 0)
  }

  /// A phaser arrival through the bound form parks on the exact bound
  /// identity and is released by the completing arrival of the other party.
  func testPhaserBoundArrivalReleasedByCompletion() throws {
    let phaser = try XCTUnwrap(HostedPhaser(partyCapacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    guard case .registered(let first) = phaser.phaser.register(),
      case .registered(let second) = phaser.phaser.register()
    else {
      return XCTFail("registration failed")
    }

    let waiter = runGroupOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return phaser.arriveCurrentThreadBlocking(first, context: 21, machine: machine)
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })

    // The completing arrival itself does not park: the phase completes at
    // the final arrival and every parked party is released.
    XCTAssertEqual(
      phaser.arriveCurrentThreadBlocking(second, context: 11, machine: machine),
      .released)
    XCTAssertEqual(finishGroupOwner(waiter), .released)
  }

  /// A phaser arrival with an already-expired deadline retracts the exact
  /// ticket instead of consuming a later phase release: the timeout is the
  /// answer even though a subsequent completion arrives.
  func testPhaserBoundArrivalTimeout() throws {
    let phaser = try XCTUnwrap(HostedPhaser(partyCapacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    // Two parties are registered so one arrival can never complete the
    // phase by itself: the bound arrival genuinely parks.
    guard case .registered(let first) = phaser.phaser.register(),
      case .registered = phaser.phaser.register()
    else {
      return XCTFail("registration failed")
    }

    let end = phaser.arriveCurrentThreadBlocking(
      first, context: 11,
      deadline: HostedBlockingMachine.monotonicNow() + 20_000_000,
      machine: machine)
    XCTAssertEqual(end, .timeout)
    XCTAssertFalse(machine.isParked(thread: 1))
    // The retraction is exact: the registration is not counted as arrived in
    // the still-incomplete phase.
    XCTAssertEqual(phaser.phaser.snapshot().arrived, 0)
  }

  /// An unbound scoped phaser arrival answers `.unbound` before touching
  /// primitive state: no entry validation, no body and no arrival happen for
  /// a host thread with no live machine binding.
  func testScopedPhaserArrivalUnboundRunsNothingAndDoesNotMutate() throws {
    let phaser = try XCTUnwrap(HostedPhaser(partyCapacity: 2))
    let machine = HostedBlockingMachine()
    guard case .registered(let registration) = phaser.phaser.register() else {
      return XCTFail("registration failed")
    }
    var bodyRuns = 0

    let result: HostedBlockingScopedPhaserArrivalResult<Int> = phaser
      .withArrivalCurrentThreadBlocking(registration, context: 1, machine: machine) {
        bodyRuns += 1
        return 5
      }
    guard case .unbound = consume result else {
      return XCTFail("unbound scoped phaser arrival was not refused")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(phaser.phaser.snapshot().registered, 1)
    XCTAssertEqual(phaser.phaser.snapshot().arrived, 0)
    XCTAssertEqual(phaser.phaser.snapshot().generation, 0)
  }

  /// A bound scoped phaser arrival runs its body once and then performs the
  /// party's exact arrival. The non-final party parks inside the scope and
  /// is released when the completing scoped arrival of the other party
  /// forwards the FIFO release batch through the machine.
  func testScopedPhaserArrivalBoundCompletionReleasesParkedParty() throws {
    let phaser = try XCTUnwrap(HostedPhaser(partyCapacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    guard case .registered(let first) = phaser.phaser.register(),
      case .registered(let second) = phaser.phaser.register()
    else {
      return XCTFail("registration failed")
    }

    let waiter = runGroupOwnerAsync { () -> Int in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedPhaserArrivalResult<Int> = phaser
        .withArrivalCurrentThreadBlocking(first, context: 21, machine: machine) { 33 }
      guard case .released(let value) = consume result else {
        return -1
      }
      return value
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })

    let result: HostedBlockingScopedPhaserArrivalResult<Int> = phaser
      .withArrivalCurrentThreadBlocking(second, context: 11, machine: machine) { 44 }
    guard case .released(let value) = consume result else {
      return XCTFail("completing scoped phaser arrival was not released")
    }
    XCTAssertEqual(value, 44)
    XCTAssertEqual(finishGroupOwner(waiter), 33)
    XCTAssertEqual(phaser.phaser.snapshot().generation, 1)
    XCTAssertEqual(phaser.phaser.snapshot().queued, 0)
  }

  /// A throwing scoped phaser body still performs the party's arrival
  /// before the error escapes. Here that deferred arrival is the
  /// generation's final one, so the parked other party is released even
  /// though the throwing composition produced no result.
  func testScopedPhaserArrivalBoundThrowingBodyStillArrives() throws {
    let phaser = try XCTUnwrap(HostedPhaser(partyCapacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    guard case .registered(let first) = phaser.phaser.register(),
      case .registered(let second) = phaser.phaser.register()
    else {
      return XCTFail("registration failed")
    }

    let waiter = runGroupOwnerAsync { () -> Bool in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      guard case .released = phaser.arriveCurrentThreadBlocking(
        first, context: 21, machine: machine)
      else {
        return false
      }
      return true
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })

    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedPhaserArrivalResult<Int> =
        try phaser.withArrivalCurrentThreadBlocking(second, context: 11, machine: machine) {
          bodyRuns += 1
          throw GroupOwnerScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped phaser arrival body returned normally")
    } catch {
      XCTAssertTrue(error is GroupOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(finishGroupOwner(waiter), true)
    XCTAssertEqual(phaser.phaser.snapshot().generation, 1)
  }

  /// Interrupt-safe hosted scoped phaser arrival retains exact mask/restore
  /// balance across entry validation and the primitive arrival edge while
  /// the body executes outside the architecture mask.
  func testScopedPhaserArrivalBoundInterruptFormBalancesMasks() throws {
    let phaser = try XCTUnwrap(HostedPhaser(partyCapacity: 1))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    guard case .registered(let registration) = phaser.phaser.register() else {
      return XCTFail("registration failed")
    }
    var masks = 0
    var restores = 0
    var bodyInsideMask = true

    let result: HostedBlockingScopedPhaserArrivalResult<Int> = phaser
      .withArrivalCurrentThreadBlockingInterrupts(
        registration, context: 11, machine: machine,
        mask: {
          masks += 1
          return UInt64(masks)
        },
        restore: { token in
          XCTAssertEqual(token, UInt64(masks))
          restores += 1
        }
      ) {
        bodyInsideMask = masks != restores
        return 24
      }
    guard case .released(let value) = consume result else {
      return XCTFail("interrupt scoped phaser arrival did not complete")
    }
    XCTAssertEqual(value, 24)
    XCTAssertFalse(bodyInsideMask)
    XCTAssertEqual(masks, restores)
    XCTAssertGreaterThanOrEqual(masks, 2)
    XCTAssertEqual(phaser.phaser.snapshot().generation, 1)
  }

  /// A work-group drain wait through the bound form parks until the exact
  /// zero transition, which releases the waiter through the machine.
  func testWorkGroupBoundDrainWait() throws {
    let group = try XCTUnwrap(HostedWorkGroup(capacity: 2, maximumActive: 8))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(group.group.add(count: 2), .added(active: 2))

    let waiter = runGroupOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return group.waitCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })

    // The first completion does not drain the group; the waiter stays
    // parked. The second reaches zero and its release evidence is forwarded
    // to the machine, waking exactly the one parked waiter.
    var boundary = machine
    XCTAssertEqual(group.group.doneBlocking(machine: &boundary), .active(remaining: 1))
    XCTAssertTrue(machine.isParked(thread: 2))
    XCTAssertEqual(group.group.doneBlocking(machine: &boundary), .inactive(releases: 1))
    XCTAssertEqual(finishGroupOwner(waiter), .inactive)

    // Once inactive, a fresh bound wait completes without parking.
    XCTAssertEqual(
      group.waitCurrentThreadBlocking(context: 11, machine: machine), .inactive)
  }

  /// The bound scoped work-group observation form parks on the exact bound
  /// identity and runs its body only after the real zero transition drains
  /// the active population.
  func testWorkGroupBoundScopedObservationRunsAfterDrain() throws {
    let group = try XCTUnwrap(HostedWorkGroup(capacity: 2, maximumActive: 8))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(group.group.add(), .added(active: 1))
    let waiter = runGroupOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedWorkGroupWaitResult<Int> =
        group.withWaitCurrentThreadBlocking(context: 21, machine: machine) {
          XCTAssertEqual(group.group.snapshot().active, 0)
          return 76
        }
      guard case .inactive(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForGroupOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(group.group.doneBlocking(machine: &boundary), .inactive(releases: 1))
    XCTAssertEqual(finishGroupOwner(waiter), 76)
  }

  /// Interrupt-safe bound forms pair every mask with its exact restore
  /// token in order and leave the interrupt state restored after the
  /// complete operation, including the once admission grant edge.
  func testBoundInterruptFormsBalanceMaskAndRestore() throws {
    let once = try XCTUnwrap(HostedOnce(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    final class MaskLog: @unchecked Sendable {
      private let lock = NSLock()
      private var events: [String] = []
      private var depth: UInt64 = 0

      func mask() -> UInt64 {
        lock.lock()
        depth += 1
        events.append("mask\(depth)")
        lock.unlock()
        return depth
      }

      func restore(_ token: UInt64) {
        lock.lock()
        events.append("restore\(token)")
        depth -= 1
        lock.unlock()
      }

      func snapshot() -> ([String], UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (events, depth)
      }
    }

    let log = MaskLog()
    XCTAssertEqual(
      once.beginCurrentThreadBlockingInterrupts(
        context: 11, precedence: 1, machine: machine,
        mask: { log.mask() }, restore: { log.restore($0) }),
      .execute)
    XCTAssertEqual(
      once.finishCurrentThreadBlockingInterrupts(
        machine: machine,
        mask: { log.mask() }, restore: { log.restore($0) }),
      .completed(woken: 0))

    let (events, depth) = log.snapshot()
    XCTAssertEqual(depth, 0)
    XCTAssertFalse(events.isEmpty)
    // Every mask is closed by the restore of its exact token.
    for event in events {
      if event.hasPrefix("mask") {
        XCTAssertTrue(events.contains("restore\(event.dropFirst(4))"))
      }
    }
  }
}
