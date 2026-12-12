import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private struct HostedScopedLockFailure: Error {}

private final class LockOwnerResultBox<Value>: @unchecked Sendable {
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

private final class LockOwnerAsync<Value>: @unchecked Sendable {
  let box = LockOwnerResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runLockOwnerAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> LockOwnerAsync<Value> {
  let result = LockOwnerAsync<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForLockOwner(_ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishLockOwner<Value>(_ result: LockOwnerAsync<Value>) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish")
    return nil
  }
  return result.box.load()
}

final class HostedBlockingLockOwnerTests: XCTestCase {
  /// Every current-thread form answers nil before touching primitive state
  /// when the calling host thread owns no machine binding. The lock remains
  /// exactly as acquirable as before the refused operation.
  func testUnboundFormsDoNotMutate() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertNil(
      fixture.lockCurrentThreadBlocking(
        context: 1, precedence: 1, ownerRunning: false, machine: machine))
    XCTAssertNil(fixture.unlockCurrentThreadBlocking(machine: machine))
    // The refused acquisition changed nothing: an explicit primitive
    // acquisition still succeeds immediately.
    XCTAssertEqual(
      fixture.mutex.lock(thread: 9, context: 9, precedence: 1, ownerRunning: false), .acquired)
    XCTAssertEqual(fixture.mutex.unlock(thread: 9), .unlocked)

    let rw = try XCTUnwrap(HostedRwLock(capacity: 2))
    XCTAssertNil(
      rw.readLockCurrentThreadBlocking(context: 1, precedence: 1, machine: machine))
    XCTAssertNil(
      rw.writeLockCurrentThreadBlocking(context: 1, precedence: 1, machine: machine))
    XCTAssertNil(rw.upgradeReadCurrentThreadBlocking(machine: machine))
    XCTAssertNil(rw.unlockReadCurrentThreadBlocking(machine: machine))
    XCTAssertNil(rw.unlockWriteCurrentThreadBlocking(machine: machine))
    XCTAssertNil(rw.downgradeWriteCurrentThreadBlocking(machine: machine))
    XCTAssertEqual(
      rw.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
  }

  /// A contended mutex acquisition through the bound form parks on the exact
  /// bound identity, and the owner's bound release hands ownership to that
  /// waiter: the waiter's parked identity, wake matching and final ownership
  /// all follow the binding rather than any caller-supplied identifier.
  func testMutexBoundHandoffUsesExactIdentity() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      fixture.lockCurrentThreadBlocking(
        context: 11, precedence: 1, ownerRunning: false, machine: machine),
      .acquired)

    let waiter = runLockOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.lockCurrentThreadBlocking(
        context: 21, precedence: 8, ownerRunning: false, machine: machine)
      if end == .acquired {
        _ = fixture.unlockCurrentThreadBlocking(machine: machine)
      }
      return end
    }

    XCTAssertTrue(waitForLockOwner { machine.isParked(thread: 2) })
    XCTAssertFalse(machine.isParked(thread: 1))

    guard case .handedOff = fixture.unlockCurrentThreadBlocking(machine: machine) else {
      return XCTFail("bound release did not hand ownership to the bound waiter")
    }
    XCTAssertEqual(finishLockOwner(waiter), .acquired)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A deadline that fires before ownership transfer retracts the exact
  /// ticket through the bound form: the answer is `.timeout`, no waiter
  /// remains parked and a later release finds no handoff.
  func testMutexBoundTimeoutRetractsExactTicket() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let waiter = runLockOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.lockCurrentThreadBlocking(
        context: 21, precedence: 8, ownerRunning: false,
        deadline: HostedBlockingMachine.monotonicNow() + 30_000_000,
        machine: machine)
    }

    XCTAssertTrue(waitForLockOwner { machine.isParked(thread: 2) })
    XCTAssertEqual(finishLockOwner(waiter), .timeout)
    XCTAssertTrue(waitForLockOwner { machine.parkedThreadCount == 0 })
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// Interrupt-safe bound acquisition performs its mask/restore pairing
  /// around the mutex gate sections only, with the exact token restored that
  /// the mask produced, even when acquisition succeeds without parking.
  func testMutexInterruptMaskIntervalsAreExact() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let events = LockOwnerResultBox<[String]>()
    events.store([])
    func mask() -> UInt64 {
      var log = events.load() ?? []
      log.append("mask")
      events.store(log)
      return 42
    }
    func restore(_ token: UInt64) {
      var log = events.load() ?? []
      log.append("restore:\(token)")
      events.store(log)
    }

    XCTAssertEqual(
      fixture.lockCurrentThreadBlockingInterrupts(
        context: 11, precedence: 1, ownerRunning: false,
        machine: machine, mask: mask, restore: restore),
      .acquired)
    XCTAssertEqual(events.load(), ["mask", "restore:42"])

    guard case .unlocked = fixture.unlockCurrentThreadBlockingInterrupts(
      machine: machine, mask: mask, restore: restore)
    else {
      return XCTFail("bound interrupt-safe release did not succeed")
    }
    XCTAssertEqual(events.load(), ["mask", "restore:42", "mask", "restore:42"])
  }

  /// Reader-writer shared acquisition through the bound form admits active
  /// readers immediately, while an exclusive bound acquisition parks behind
  /// them and is granted only after the last bound reader release.
  func testRwLockBoundReadWriteHandoff() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 3))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      fixture.readLockCurrentThreadBlocking(context: 11, precedence: 1, machine: machine),
      .acquired)

    let writer = runLockOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.writeLockCurrentThreadBlocking(
        context: 21, precedence: 7, machine: machine)
      if end == .acquired {
        _ = fixture.unlockWriteCurrentThreadBlocking(machine: machine)
      }
      return end
    }

    XCTAssertTrue(waitForLockOwner { machine.isParked(thread: 2) })
    XCTAssertEqual(fixture.unlockReadCurrentThreadBlocking(machine: machine), .handedOff)
    XCTAssertEqual(finishLockOwner(writer), .acquired)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A sole reader's bound conversion to writer succeeds without parking,
  /// and the same thread's bound downgrade preserves continuous ownership:
  /// the downgrade never parks, and the lock then admits another bound
  /// reader immediately.
  func testRwLockBoundUpgradeAndDowngrade() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 3))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      fixture.readLockCurrentThreadBlocking(context: 11, precedence: 1, machine: machine),
      .acquired)
    XCTAssertEqual(fixture.upgradeReadCurrentThreadBlocking(machine: machine), .acquired)
    XCTAssertEqual(fixture.downgradeWriteCurrentThreadBlocking(machine: machine), .downgraded)

    let reader = runLockOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.readLockCurrentThreadBlocking(
        context: 21, precedence: 7, machine: machine)
      if end == .acquired {
        _ = fixture.unlockReadCurrentThreadBlocking(machine: machine)
      }
      return end
    }
    XCTAssertEqual(finishLockOwner(reader), .acquired)
    XCTAssertEqual(fixture.unlockReadCurrentThreadBlocking(machine: machine), .unlocked)
  }

  /// Writer preference survives the bound forms: a reader arriving while a
  /// writer is parked queues behind the writer even though read ownership is
  /// still active, and the writer's handoff wins first.
  func testRwLockBoundWriterPreference() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 4))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      fixture.readLockCurrentThreadBlocking(context: 11, precedence: 1, machine: machine),
      .acquired)

    let writer = runLockOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.writeLockCurrentThreadBlocking(
        context: 21, precedence: 7, machine: machine)
      if end == .acquired {
        _ = fixture.unlockWriteCurrentThreadBlocking(machine: machine)
      }
      return end
    }
    XCTAssertTrue(waitForLockOwner { machine.isParked(thread: 2) })

    let reader = runLockOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(3))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.readLockCurrentThreadBlocking(
        context: 31, precedence: 6, machine: machine)
      if end == .acquired {
        _ = fixture.unlockReadCurrentThreadBlocking(machine: machine)
      }
      return end
    }
    XCTAssertTrue(waitForLockOwner { machine.isParked(thread: 3) })

    XCTAssertEqual(fixture.unlockReadCurrentThreadBlocking(machine: machine), .handedOff)
    XCTAssertEqual(finishLockOwner(writer), .acquired)
    XCTAssertEqual(finishLockOwner(reader), .acquired)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Scoped forms make the same unbound refusal before touching primitive
  /// state as the explicit current-thread operations. In particular, no body
  /// can accidentally execute without the ownership discipline the machine
  /// binding supplies.
  func testUnboundScopedFormsDoNotRunOrMutate() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let rw = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    var bodyRuns = 0

    let mutexResult: HostedBlockingScopedLockResult<Int> = fixture.withLockCurrentThreadBlocking(
      context: 1, precedence: 1, ownerRunning: false, machine: machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume mutexResult {
    case .unbound:
      break
    default:
      XCTFail("unbound scoped mutex acquisition did not answer unbound")
    }

    let readResult: HostedBlockingScopedLockResult<Int> = rw.withReadLockCurrentThreadBlocking(
      context: 1, precedence: 1, machine: machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume readResult {
    case .unbound:
      break
    default:
      XCTFail("unbound scoped read acquisition did not answer unbound")
    }

    let writeResult: HostedBlockingScopedLockResult<Int> = rw.withWriteLockCurrentThreadBlocking(
      context: 1, precedence: 1, machine: machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume writeResult {
    case .unbound:
      break
    default:
      XCTFail("unbound scoped write acquisition did not answer unbound")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(
      fixture.mutex.lock(thread: 9, context: 9, precedence: 1, ownerRunning: false), .acquired)
    XCTAssertEqual(fixture.mutex.unlock(thread: 9), .unlocked)
    XCTAssertEqual(
      rw.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(rw.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// A bound scoped mutex body returns ordinary values while its hidden
  /// admission and ownership are retired by the composition. When the body
  /// throws, the same deferred release still runs before the error escapes,
  /// so a later explicit acquisition observes an unlocked mutex.
  func testMutexScopedCurrentThreadReturnsValueAndReleasesAcrossThrow() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedLockResult<Int> = fixture.withLockCurrentThreadBlocking(
      context: 11, precedence: 4, ownerRunning: false, machine: machine
    ) {
      XCTAssertEqual(fixture.mutex.currentOwner(), 1)
      return 44
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 44)
    default:
      XCTFail("bound uncontended scoped mutex acquisition did not complete")
    }
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)

    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedLockResult<Int> = try fixture.withLockCurrentThreadBlocking(
        context: 11, precedence: 4, ownerRunning: false, machine: machine
      ) { () -> Int in
        bodyRuns += 1
        throw HostedScopedLockFailure()
      }
      _ = consume throwing
      XCTFail("throwing bound scoped mutex body returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedLockFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
    XCTAssertEqual(
      fixture.mutex.lock(thread: 9, context: 9, precedence: 1, ownerRunning: false), .acquired)
    XCTAssertEqual(fixture.mutex.unlock(thread: 9), .unlocked)
  }

  /// Interrupt-safe hosted scoping keeps the sleeping mutex's mask intervals
  /// narrow: one pair around admission's gate edge and one around release's.
  /// The hosted body remains outside those intervals, exactly as in the
  /// primitive composition.
  func testMutexScopedInterruptIntervalsRemainPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let events = LockOwnerResultBox<[String]>()
    events.store([])
    func mask() -> UInt64 {
      var log = events.load() ?? []
      log.append("mask")
      events.store(log)
      return 42
    }
    func restore(_ token: UInt64) {
      var log = events.load() ?? []
      log.append("restore:\(token)")
      events.store(log)
    }

    let result: HostedBlockingScopedLockResult<Int> = fixture.withLockCurrentThreadBlockingInterrupts(
      context: 11, precedence: 4, ownerRunning: false,
      machine: machine, mask: mask, restore: restore
    ) {
      var log = events.load() ?? []
      log.append("body")
      events.store(log)
      return 6
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 6)
    default:
      XCTFail("bound interrupt-scoped mutex acquisition did not complete")
    }
    XCTAssertEqual(events.load(), ["mask", "restore:42", "body", "mask", "restore:42"])
  }

  /// Bound scoped reader-writer forms hide only the pairing, not primitive
  /// behavior: an exclusive body observes write ownership, its deferred
  /// release permits the next writer immediately, and a throwing shared body
  /// retires its active reader record before the error escapes.
  func testRwScopedCurrentThreadFormsReleaseExactOwnership() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let written: HostedBlockingScopedLockResult<Int> = fixture.withWriteLockCurrentThreadBlocking(
      context: 11, precedence: 4, machine: machine
    ) {
      return 17
    }
    switch consume written {
    case .completed(let value):
      XCTAssertEqual(value, 17)
    default:
      XCTFail("bound uncontended scoped writer acquisition did not complete")
    }
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)

    do {
      let throwing: HostedBlockingScopedLockResult<Int> = try fixture.withReadLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) { () -> Int in
        throw HostedScopedLockFailure()
      }
      _ = consume throwing
      XCTFail("throwing bound scoped reader body returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedLockFailure)
    }
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// Scoped ownership-transition forms make the same unbound refusal before
  /// touching primitive state as the other hosted scopes: no admission, no
  /// conversion and no body without a live machine binding.
  func testUnboundTransitionScopedFormsDoNotRunOrMutate() throws {
    let rw = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    var bodyRuns = 0

    let upgradeResult: HostedBlockingScopedUpgradeResult<Int> = rw.withUpgradedWriteLockCurrentThreadBlocking(
      context: 1, precedence: 1, machine: machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume upgradeResult {
    case .unbound:
      break
    default:
      XCTFail("unbound scoped upgrade did not answer unbound")
    }

    let downgradeResult: HostedBlockingScopedLockResult<Int> = rw.withDowngradedReadLockCurrentThreadBlocking(
      context: 1, precedence: 1, machine: machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume downgradeResult {
    case .unbound:
      break
    default:
      XCTFail("unbound scoped downgrade did not answer unbound")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(
      rw.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(rw.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// A bound scoped upgrade runs its body with continuous ownership the
  /// composition converted behind the hidden tickets. The deferred exclusive
  /// release runs before the value or error escapes, so later explicit
  /// admission observes an unlocked lock even when the body throws.
  func testRwScopedUpgradeCurrentThreadReturnsValueAndReleasesAcrossThrow() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedUpgradeResult<Int> = fixture.withUpgradedWriteLockCurrentThreadBlocking(
      context: 11, precedence: 4, machine: machine
    ) {
      // The body owns the writer side: a peer nonblocking exclusive
      // admission meets contention rather than winning while the scope is
      // live.
      XCTAssertEqual(
        fixture.lock.tryWriteLock(thread: 9, context: 9, precedence: 1),
        .contended)
      return 51
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 51)
    default:
      XCTFail("bound uncontended scoped upgrade did not complete")
    }
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)

    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedUpgradeResult<Int> = try fixture.withUpgradedWriteLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) { () -> Int in
        bodyRuns += 1
        throw HostedScopedLockFailure()
      }
      _ = consume throwing
      XCTFail("throwing bound scoped upgrade body returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedLockFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// A bound scoped upgrade whose conversion cannot win reports exact
  /// conversion evidence, runs no body and leaves no ownership behind: the
  /// intermediate shared ownership the scope acquired is released before the
  /// refusal returns.
  func testRwScopedUpgradeCurrentThreadTimeoutLeavesNoOwnership() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    // A peer reader holding shared ownership forces the conversion to queue;
    // the zero deadline makes the blocking edge resolve as a timeout.
    var peerBoundary = machine
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 8, context: 88, precedence: 2, machine: &peerBoundary), .acquired)

    var bodyRuns = 0
    let result: HostedBlockingScopedUpgradeResult<Int> = fixture.withUpgradedWriteLockCurrentThreadBlocking(
      context: 11, precedence: 4, deadline: 0, machine: machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("timed-out bound scoped conversion ran its body")
    case .upgradeTimeout:
      break
    default:
      XCTFail("conversion timeout was reported as incorrect bound scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)

    var boundary = machine
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 8, machine: &boundary), .unlocked)
    // No ownership survives the scope: exclusive admission wins immediately.
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// Interrupt-safe bound transition scopes keep every mask interval narrow:
  /// shared admission, conversion admission, conversion edge and both
  /// release edges are independent exact token pairs, and the hosted body is
  /// outside all of them.
  func testRwScopedTransitionInterruptIntervalsRemainPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let events = LockOwnerResultBox<[String]>()
    events.store([])
    func mask() -> UInt64 {
      var log = events.load() ?? []
      log.append("mask")
      events.store(log)
      return 42
    }
    func restore(_ token: UInt64) {
      var log = events.load() ?? []
      log.append("restore:\(token)")
      events.store(log)
    }

    let upgrade: HostedBlockingScopedUpgradeResult<Int> = fixture.withUpgradedWriteLockCurrentThreadBlockingInterrupts(
      context: 11, precedence: 4,
      machine: machine, mask: mask, restore: restore
    ) {
      var log = events.load() ?? []
      log.append("upgradeBody")
      events.store(log)
      return 3
    }
    switch consume upgrade {
    case .completed(let value):
      XCTAssertEqual(value, 3)
    default:
      XCTFail("bound interrupt-scoped upgrade did not complete")
    }
    XCTAssertEqual(events.load(), [
      "mask", "restore:42", "mask", "restore:42", "upgradeBody", "mask", "restore:42",
    ])

    events.store([])
    let downgrade: HostedBlockingScopedLockResult<Int> = fixture.withDowngradedReadLockCurrentThreadBlockingInterrupts(
      context: 11, precedence: 4,
      machine: machine, mask: mask, restore: restore
    ) {
      var log = events.load() ?? []
      log.append("downgradeBody")
      events.store(log)
      return 4
    }
    switch consume downgrade {
    case .completed(let value):
      XCTAssertEqual(value, 4)
    default:
      XCTFail("bound interrupt-scoped downgrade did not complete")
    }
    XCTAssertEqual(events.load(), [
      "mask", "restore:42", "mask", "restore:42", "downgradeBody", "mask", "restore:42",
    ])
  }

  /// A bound scoped downgrade observes shared ownership inside its body: a
  /// peer reader admitted there wins immediately because the conversion edge
  /// already traded exclusive for shared ownership. The deferred shared
  /// release retires exactly the scope's ownership across normal or throwing
  /// return.
  func testRwScopedDowngradeCurrentThreadBodyObservesSharedOwnership() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedLockResult<Int> = fixture.withDowngradedReadLockCurrentThreadBlocking(
      context: 11, precedence: 4, machine: machine
    ) {
      XCTAssertEqual(
        fixture.lock.readLock(thread: 9, context: 9, precedence: 1),
        .acquired)
      return 61
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 61)
    default:
      XCTFail("bound uncontended scoped downgrade did not complete")
    }
    XCTAssertEqual(fixture.lock.unlockRead(thread: 9), .unlocked)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)

    do {
      let throwing: HostedBlockingScopedLockResult<Int> = try fixture.withDowngradedReadLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) { () -> Int in
        throw HostedScopedLockFailure()
      }
      _ = consume throwing
      XCTFail("throwing bound scoped downgrade body returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedLockFailure)
    }
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// Unbound scoped try forms answer `.unbound` before touching primitive
  /// state and run no body, exactly as the blocking scoped forms do.
  func testUnboundScopedTryFormsDoNotRunOrMutate() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let rw = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    var bodyRuns = 0

    let mutexResult: HostedBlockingScopedMutexTryLockResult<Int> =
      fixture.withTryLockCurrentThreadBlocking(
        context: 1, precedence: 1, machine: machine
      ) {
        bodyRuns += 1
        return 0
      }
    var mutexUnbound = false
    if case .unbound = consume mutexResult { mutexUnbound = true }

    let readResult: HostedBlockingScopedRwTryLockResult<Int> =
      rw.withTryReadLockCurrentThreadBlocking(
        context: 1, precedence: 1, machine: machine
      ) {
        bodyRuns += 1
        return 0
      }
    var readUnbound = false
    if case .unbound = consume readResult { readUnbound = true }

    let writeResult: HostedBlockingScopedRwTryLockResult<Int> =
      rw.withTryWriteLockCurrentThreadBlocking(
        context: 1, precedence: 1, machine: machine
      ) {
        bodyRuns += 1
        return 0
      }
    var writeUnbound = false
    if case .unbound = consume writeResult { writeUnbound = true }

    let upgradeResult: HostedBlockingScopedRwTryUpgradeResult<Int> =
      rw.withTryUpgradedWriteLockCurrentThreadBlocking(
        context: 1, precedence: 1, machine: machine
      ) {
        bodyRuns += 1
        return 0
      }
    var upgradeUnbound = false
    if case .unbound = consume upgradeResult { upgradeUnbound = true }

    let downgradeResult: HostedBlockingScopedRwTryDowngradeResult<Int> =
      rw.withTryDowngradedReadLockCurrentThreadBlocking(
        context: 1, precedence: 1, machine: machine
      ) {
        bodyRuns += 1
        return 0
      }
    var downgradeUnbound = false
    if case .unbound = consume downgradeResult { downgradeUnbound = true }

    XCTAssertTrue(
      mutexUnbound && readUnbound && writeUnbound && upgradeUnbound && downgradeUnbound
        && bodyRuns == 0)
    XCTAssertEqual(
      fixture.mutex.lock(thread: 9, context: 9, precedence: 1, ownerRunning: false), .acquired)
    XCTAssertEqual(fixture.mutex.unlock(thread: 9), .unlocked)
    XCTAssertEqual(
      rw.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    XCTAssertEqual(rw.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// A bound scoped mutex try section resolves the owner identity from the
  /// binding, completes uncontended without parking and releases across a
  /// throwing body. Contention is exact evidence that runs no body.
  func testMutexScopedTryCurrentThreadCompletesAndReleasesAcrossThrow() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedMutexTryLockResult<Int> =
      fixture.withTryLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) {
        XCTAssertEqual(fixture.mutex.currentOwner(), 1)
        return 52
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 52 }
    XCTAssertTrue(completed && fixture.mutex.currentOwner() == 0)

    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedMutexTryLockResult<Int> =
        try fixture.withTryLockCurrentThreadBlocking(
          context: 11, precedence: 4, machine: machine
        ) { () -> Int in
          bodyRuns += 1
          throw HostedScopedLockFailure()
        }
      _ = consume throwing
      XCTFail("throwing bound scoped mutex try body returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedLockFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)

    XCTAssertEqual(
      fixture.mutex.lock(thread: 9, context: 9, precedence: 1, ownerRunning: false), .acquired)
    var contendedRuns = 0
    let refused: HostedBlockingScopedMutexTryLockResult<Int> =
      fixture.withTryLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) {
        contendedRuns += 1
        return 0
      }
    var contended = false
    if case .contended = consume refused { contended = true }
    XCTAssertTrue(contended && contendedRuns == 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 9), .unlocked)
  }

  /// Bound scoped reader-writer try sections complete uncontended through
  /// the bound identity and release across a throwing body, while a shared
  /// try behind active exclusive ownership is exact contention evidence.
  func testRwScopedTryCurrentThreadFormsReleaseExactOwnership() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let written: HostedBlockingScopedRwTryLockResult<Int> =
      fixture.withTryWriteLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) { 71 }
    var writeCompleted = false
    if case .completed(let value) = consume written { writeCompleted = value == 71 }

    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedRwTryLockResult<Int> =
        try fixture.withTryReadLockCurrentThreadBlocking(
          context: 11, precedence: 4, machine: machine
        ) { () -> Int in
          bodyRuns += 1
          throw HostedScopedLockFailure()
        }
      _ = consume throwing
      XCTFail("throwing bound scoped reader try body returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedLockFailure)
    }
    XCTAssertEqual(bodyRuns, 1)

    XCTAssertEqual(
      fixture.lock.writeLock(thread: 9, context: 9, precedence: 1, donate: { _ in }), .acquired)
    var contendedRuns = 0
    let refused: HostedBlockingScopedRwTryLockResult<Int> =
      fixture.withTryReadLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) {
        contendedRuns += 1
        return 0
      }
    var contended = false
    if case .contended = consume refused { contended = true }
    XCTAssertTrue(writeCompleted && contended && contendedRuns == 0)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// Bound scoped nonblocking ownership transitions resolve their identity
  /// from the host-thread binding. Upgrade contention releases only the
  /// scope's intermediate read ownership, while a completed downgrade is
  /// shared ownership inside the body rather than a hidden exclusive section.
  func testRwScopedTryTransitionCurrentThreadFormsReleaseExactOwnership() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let upgraded: HostedBlockingScopedRwTryUpgradeResult<Int> =
      fixture.withTryUpgradedWriteLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) {
        XCTAssertEqual(
          fixture.lock.tryWriteLock(thread: 9, context: 9, precedence: 1),
          .contended)
        return 81
      }
    var upgradeCompleted = false
    if case .completed(let value) = consume upgraded { upgradeCompleted = value == 81 }

    XCTAssertEqual(
      fixture.lock.readLock(thread: 9, context: 9, precedence: 1),
      .acquired)
    var contentionRuns = 0
    let refused: HostedBlockingScopedRwTryUpgradeResult<Int> =
      fixture.withTryUpgradedWriteLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) {
        contentionRuns += 1
        return 0
      }
    var upgradeContended = false
    if case .upgradeContended = consume refused { upgradeContended = true }
    XCTAssertEqual(fixture.lock.unlockRead(thread: 9), .unlocked)

    let downgraded: HostedBlockingScopedRwTryDowngradeResult<Int> =
      fixture.withTryDowngradedReadLockCurrentThreadBlocking(
        context: 11, precedence: 4, machine: machine
      ) {
        XCTAssertEqual(
          fixture.lock.readLock(thread: 9, context: 9, precedence: 1),
          .acquired)
        XCTAssertEqual(fixture.lock.unlockRead(thread: 9), .unlocked)
        return 82
      }
    var downgradeCompleted = false
    if case .completed(let value) = consume downgraded { downgradeCompleted = value == 82 }

    XCTAssertTrue(
      upgradeCompleted && upgradeContended && contentionRuns == 0 && downgradeCompleted)
    XCTAssertEqual(
      fixture.lock.tryWriteLock(thread: 9, context: 9, precedence: 1), .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 9), .unlocked)
  }

  /// Interrupt-safe bound transition scopes keep admission, conversion and
  /// release as separate primitive mask intervals. Neither continuous scope
  /// widens the architecture mask across its body.
  func testRwScopedTryTransitionInterruptIntervalsRemainPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(HostedRwLock(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let events = LockOwnerResultBox<[String]>()
    events.store([])
    var token: UInt64 = 0
    func mask() -> UInt64 {
      token += 1
      var log = events.load() ?? []
      log.append("mask:\(token)")
      events.store(log)
      return token
    }
    func restore(_ token: UInt64) {
      var log = events.load() ?? []
      log.append("restore:\(token)")
      events.store(log)
    }

    let upgraded: HostedBlockingScopedRwTryUpgradeResult<Int> =
      fixture.withTryUpgradedWriteLockCurrentThreadBlockingInterrupts(
        context: 11, precedence: 4,
        machine: machine, mask: mask, restore: restore
      ) {
        var log = events.load() ?? []
        log.append("upgradeBody")
        events.store(log)
        return 3
      }
    var upgradeCompleted = false
    if case .completed(let value) = consume upgraded { upgradeCompleted = value == 3 }

    let downgraded: HostedBlockingScopedRwTryDowngradeResult<Int> =
      fixture.withTryDowngradedReadLockCurrentThreadBlockingInterrupts(
        context: 11, precedence: 4,
        machine: machine, mask: mask, restore: restore
      ) {
        var log = events.load() ?? []
        log.append("downgradeBody")
        events.store(log)
        return 4
      }
    var downgradeCompleted = false
    if case .completed(let value) = consume downgraded { downgradeCompleted = value == 4 }

    XCTAssertTrue(
      upgradeCompleted && downgradeCompleted && events.load() == [
        "mask:1", "restore:1", "mask:2", "restore:2", "upgradeBody",
        "mask:3", "restore:3",
        "mask:4", "restore:4", "mask:5", "restore:5", "downgradeBody",
        "mask:6", "restore:6",
      ])
  }

  /// Interrupt-safe hosted scoped try forms keep both mask intervals narrow:
  /// one pair around the try admission gate and one around the deferred
  /// release gate, with the body outside both.
  func testMutexScopedTryInterruptIntervalsRemainPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let events = LockOwnerResultBox<[String]>()
    events.store([])
    func mask() -> UInt64 {
      var log = events.load() ?? []
      log.append("mask")
      events.store(log)
      return 42
    }
    func restore(_ token: UInt64) {
      var log = events.load() ?? []
      log.append("restore:\(token)")
      events.store(log)
    }

    let result: HostedBlockingScopedMutexTryLockResult<Int> =
      fixture.withTryLockCurrentThreadBlockingInterrupts(
        context: 11, precedence: 4,
        machine: machine, mask: mask, restore: restore
      ) {
        var log = events.load() ?? []
        log.append("body")
        events.store(log)
        return 7
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 7 }
    XCTAssertTrue(
      completed && events.load() == ["mask", "restore:42", "body", "mask", "restore:42"])
  }
}
