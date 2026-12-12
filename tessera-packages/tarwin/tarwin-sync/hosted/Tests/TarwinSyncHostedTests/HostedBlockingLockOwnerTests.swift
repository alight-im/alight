import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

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
}
