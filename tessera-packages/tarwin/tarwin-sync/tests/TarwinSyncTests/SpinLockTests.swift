import Dispatch
import Synchronization
import XCTest

@testable import TarwinSync

private final class Guarded: @unchecked Sendable {
  let lock = KernelSpinLock()
  // Written only under `lock`; a lost update is a mutual-exclusion failure.
  var counter = 0
}

private struct ScopedSpinFailure: Error {}

private final class FairnessProbe: @unchecked Sendable {
  let lock = KernelSpinLock()
  // Written only under `lock`; the test reads it after both workers finish.
  var order: [Int] = []
}

private final class AddressBucketFairnessProbe: @unchecked Sendable {
  let bucket = AddressBucket()
  // Written only under `bucket`; the test reads it after both workers finish.
  var order: [Int] = []
}

private final class PauseProbe: @unchecked Sendable {
  let lock = KernelSpinLock()
}

/// One exactly paired admission race. With two single-use threads a pause
/// observed while `next` is still 1 can only be the loser's pre-ticket
/// compare-exchange retry: after that loser claims the second ticket `next`
/// is 2 for every owner-waiting pause.
private final class TicketAdmissionProbe: @unchecked Sendable {
  let lock = KernelSpinLock()
  let ready = Atomic<Int>(0)
  let start = Atomic<Int>(0)
  let sawPreTicketPause = Atomic<Int>(0)

  func worker() {
    ready.wrappingAdd(1, ordering: .relaxed)
    while start.load(ordering: .relaxed) == 0 {}
    lock.lock(pause: {
      if lock.ticketSnapshot.next == 1 {
        sawPreTicketPause.store(1, ordering: .relaxed)
      }
    })
    lock.unlock()
  }
}

private func ticketNextReaches(_ lock: borrowing KernelSpinLock, _ ticket: UInt64) -> Bool {
  for _ in 0..<1_000_000 {
    if lock.ticketSnapshot.next == ticket { return true }
  }
  return false
}

private func ticketNextReaches(_ bucket: borrowing AddressBucket, _ ticket: UInt64) -> Bool {
  for _ in 0..<1_000_000 {
    if bucket.ticketSnapshot.next == ticket { return true }
  }
  return false
}

final class SpinLockTests: XCTestCase {
  func testContendingThreadsNeverLoseAnUpdate() {
    let shared = Guarded()
    let threads = 4
    let rounds = 50_000
    let group = DispatchGroup()
    for _ in 0..<threads {
      DispatchQueue.global().async(group: group) {
        for _ in 0..<rounds { shared.lock.withLock { shared.counter += 1 } }
      }
    }
    group.wait()
    XCTAssertEqual(shared.counter, threads * rounds)
    XCTAssertTrue(shared.lock.tryLock())
    shared.lock.unlock()
  }

  func testTryLockFailsWhileHeldAndSucceedsAfterRelease() {
    let lock = KernelSpinLock()
    XCTAssertTrue(lock.tryLock())
    XCTAssertFalse(lock.tryLock())
    lock.unlock()
    lock.lock()
    XCTAssertFalse(lock.tryLock())
    lock.unlock()
    XCTAssertTrue(lock.tryLock())
    lock.unlock()
  }

  /// A scoped try acquisition hides the ownership edge inside the critical
  /// section: completion carries the body result and leaves the ticket queue
  /// empty, while exact contention runs no body and consumes no ticket.
  func testScopedTryLockCompletionAndContention() {
    let lock = KernelSpinLock()
    let completed: KernelSpinScopedTryLockResult<Int> = lock.withTryLock {
      XCTAssertFalse(lock.tryLock())
      return 42
    }
    guard case .completed(let value) = consume completed else {
      return XCTFail("uncontended scoped try lock did not complete")
    }
    XCTAssertEqual(value, 42)
    XCTAssertTrue(lock.tryLock())
    lock.unlock()

    var bodyRuns = 0
    lock.lock()
    let contended: KernelSpinScopedTryLockResult<Int> = lock.withTryLock {
      bodyRuns += 1
      return 1
    }
    guard case .contended = consume contended else {
      return XCTFail("held scoped try lock did not report contention")
    }
    XCTAssertEqual(bodyRuns, 0)
    lock.unlock()
    XCTAssertTrue(lock.tryLock())
    lock.unlock()
  }

  /// A throwing scoped try body still releases exactly the ownership it won.
  /// The following acquisition is immediate evidence that the deferred
  /// release ran before the error escaped.
  func testScopedTryLockReleasesAcrossThrow() {
    let lock = KernelSpinLock()
    var bodyRuns = 0
    do {
      let throwing: KernelSpinScopedTryLockResult<Int> = try lock.withTryLock { () -> Int in
        bodyRuns += 1
        throw ScopedSpinFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped try body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedSpinFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(lock.tryLock())
    lock.unlock()
  }

  /// Interrupt-safe scoped try acquisition keeps the successful claim, body,
  /// release and exact token restoration in one interval. Contention instead
  /// restores before refusal and never runs the body.
  func testScopedTryLockInterruptsCompletionAndContention() {
    let lock = KernelSpinLock()
    var events: [String] = []
    let mask: () -> UInt64 = {
      events.append("mask")
      return 77
    }
    let restore: (UInt64) -> Void = { token in
      events.append(token == 77 ? "restore" : "wrong-token")
    }

    let completed: KernelSpinScopedTryLockResult<Int> = lock.withTryLockInterrupts(
      mask: mask, restore: restore
    ) {
      events.append("body")
      return 9
    }
    guard case .completed(let value) = consume completed else {
      return XCTFail("interrupt scoped try lock did not complete")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, ["mask", "body", "restore"])
    XCTAssertTrue(lock.tryLock())
    lock.unlock()

    events.removeAll()
    var bodyRuns = 0
    lock.lock()
    let contended: KernelSpinScopedTryLockResult<Int> = lock.withTryLockInterrupts(
      mask: mask, restore: restore
    ) {
      bodyRuns += 1
      return 1
    }
    guard case .contended = consume contended else {
      return XCTFail("held interrupt scoped try lock did not report contention")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(events, ["mask", "restore"])
    lock.unlock()
  }

  /// A throwing interrupt-scoped try body still performs the ownership edge
  /// before exact token restoration. The error escapes only after both sides
  /// of the scoped release have completed.
  func testScopedTryLockInterruptsReleasesAndRestoresAcrossThrow() {
    let lock = KernelSpinLock()
    var events: [String] = []
    do {
      let throwing: KernelSpinScopedTryLockResult<Int> = try lock.withTryLockInterrupts(
        mask: {
          events.append("mask")
          return 19
        },
        restore: { token in
          events.append(token == 19 ? "restore" : "wrong-token")
        }
      ) { () -> Int in
        events.append("body")
        throw ScopedSpinFailure()
      }
      _ = consume throwing
      XCTFail("throwing interrupt scoped try body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedSpinFailure)
    }
    XCTAssertEqual(events, ["mask", "body", "restore"])
    XCTAssertTrue(lock.tryLock())
    lock.unlock()
  }

  func testWaitingAcquisitionIsFIFO() {
    let probe = FairnessProbe()
    let group = DispatchGroup()
    probe.lock.lock()
    var held = true
    defer { if held { probe.lock.unlock() } }

    DispatchQueue.global().async(group: group) {
      probe.lock.lock()
      probe.order.append(0)
      probe.lock.unlock()
    }
    XCTAssertTrue(ticketNextReaches(probe.lock, 2))
    DispatchQueue.global().async(group: group) {
      probe.lock.lock()
      probe.order.append(1)
      probe.lock.unlock()
    }
    XCTAssertTrue(ticketNextReaches(probe.lock, 3))

    probe.lock.unlock()
    held = false
    group.wait()
    XCTAssertEqual(probe.order, [0, 1])
  }

  func testAddressBucketWaitingAcquisitionIsFIFO() {
    let probe = AddressBucketFairnessProbe()
    let group = DispatchGroup()
    probe.bucket.acquire()
    var held = true
    defer { if held { probe.bucket.release() } }

    DispatchQueue.global().async(group: group) {
      probe.bucket.acquire()
      probe.order.append(0)
      probe.bucket.release()
    }
    XCTAssertTrue(ticketNextReaches(probe.bucket, 2))
    DispatchQueue.global().async(group: group) {
      probe.bucket.acquire()
      probe.order.append(1)
      probe.bucket.release()
    }
    XCTAssertTrue(ticketNextReaches(probe.bucket, 3))

    probe.bucket.release()
    held = false
    group.wait()
    XCTAssertEqual(probe.order, [0, 1])
  }

  func testInterruptMaskingBracketsTheCriticalSection() {
    let lock = KernelSpinLock()
    var events: [String] = []
    let ticket = lock.lockInterrupts {
      events.append("mask")
      return 0xA5
    }
    XCTAssertFalse(lock.tryLock())
    events.append("held")
    lock.unlockInterrupts(ticket) { token in
      XCTAssertTrue(lock.tryLock())
      lock.unlock()
      events.append(token == 0xA5 ? "restore" : "wrong token")
    }
    XCTAssertEqual(events, ["mask", "held", "restore"])
  }

  /// A contended shaped acquisition invokes the caller's pause only while an
  /// earlier ticket owns the lock; immediate acquisition has no hidden pause.
  func testPauseRunsOnlyWhileWaitingForAnEarlierTicket() {
    let probe = PauseProbe()
    var pauses = 0
    probe.lock.lock(pause: { pauses += 1 })
    XCTAssertEqual(pauses, 0)

    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let paused = Atomic<Int>(0)
    DispatchQueue.global().async {
      probe.lock.lock(pause: { paused.wrappingAdd(1, ordering: .relaxed) })
      entered.signal()
      _ = release.wait(timeout: .now() + 10)
      probe.lock.unlock()
      finished.signal()
    }
    XCTAssertTrue(ticketNextReaches(probe.lock, 2))
    var spins = 0
    while paused.load(ordering: .relaxed) == 0, spins < 1_000_000 { spins += 1 }
    XCTAssertGreaterThan(paused.load(ordering: .relaxed), 0)
    probe.lock.unlock()
    XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
    release.signal()
    XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
  }

  /// A lost ticket-admission compare-exchange is also shaped contention. The
  /// two-thread probe makes that phase observable exactly: while `next` is 1
  /// the loser has not yet claimed ticket 1, so the pause cannot be the later
  /// owner-waiting loop. Repetition only bounds host scheduling noise; every
  /// individual round is a fresh two-ticket race.
  func testPauseShapesLostTicketAdmissionCompareExchange() {
    var observed = false
    for _ in 0..<128 where !observed {
      let probe = TicketAdmissionProbe()
      let group = DispatchGroup()
      DispatchQueue.global().async(group: group) { probe.worker() }
      DispatchQueue.global().async(group: group) { probe.worker() }

      var spins = 0
      while probe.ready.load(ordering: .relaxed) != 2, spins < 1_000_000 {
        spins += 1
      }
      probe.start.store(1, ordering: .relaxed)
      group.wait()
      observed = probe.sawPreTicketPause.load(ordering: .relaxed) != 0
    }
    XCTAssertTrue(observed, "128 paired races never lost a ticket-admission compare-exchange")
  }

  /// Interrupt-safe try acquisition carries the token only on success. A
  /// contended try restores it immediately and leaves the ticket stream
  /// untouched, while a later empty-queue try can still acquire.
  func testTryLockInterruptsRestoresContendedTokenWithoutConsumingTicket() {
    let lock = KernelSpinLock()
    var events: [String] = []
    var nextToken: UInt64 = 0
    let mask: () -> UInt64 = {
      nextToken += 1
      events.append("mask:\(nextToken)")
      return nextToken
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    lock.lock()
    let ownerSnapshot = lock.ticketSnapshot
    var pauses = 0
    XCTAssertNil(lock.tryLockInterrupts(pause: { pauses += 1 }, mask: mask, restore: restore))
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(events, ["mask:1", "restore:1"])
    XCTAssertEqual(lock.ticketSnapshot.owner, ownerSnapshot.owner)
    XCTAssertEqual(lock.ticketSnapshot.next, ownerSnapshot.next)
    lock.unlock()

    guard let ticket = lock.tryLockInterrupts(mask: mask, restore: restore) else {
      XCTFail("the empty lock refused interrupt-safe try acquisition")
      return
    }
    XCTAssertEqual(events, ["mask:1", "restore:1", "mask:2"])
    lock.unlockInterrupts(ticket, restore: restore)
    XCTAssertEqual(events, ["mask:1", "restore:1", "mask:2", "restore:2"])
  }

  /// The scoped interrupt forms keep the body, release and exact token
  /// restore in order while the shaped overload preserves FIFO behavior.
  func testScopedInterruptFormsBracketBodyAndRelease() {
    let lock = KernelSpinLock()
    var events: [String] = []
    let mask: () -> UInt64 = {
      events.append("mask")
      return 77
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }
    let value = lock.withLockInterrupts(mask: mask, restore: restore) {
      events.append("body")
      return 9
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, ["mask", "body", "restore:77"])

    events.removeAll()
    let shaped = lock.withLockInterrupts(
      mask: mask,
      pause: { events.append("pause") },
      restore: restore
    ) {
      events.append("body")
      return 11
    }
    XCTAssertEqual(shaped, 11)
    XCTAssertEqual(events, ["mask", "body", "restore:77"])
  }

  func testUncontendedLockBenchmark() {
    var lock = KernelSpinLock()
    var taken = 0
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable lock rather than the lock itself.
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<1_000_000 {
          lockPointer.pointee.lock()
          taken &+= 1
          lockPointer.pointee.unlock()
        }
      }
    }
    XCTAssertGreaterThan(taken, 0)
  }

  /// Uncontended scoped try turnover is the ticket lock's nonblocking hot
  /// path: one empty-queue compare-exchange, the body and one owner-ticket
  /// release. Every rotation restores the same uncontended state and refusal
  /// or allocation machinery never enters the loop.
  func testUncontendedScopedTryLockBenchmark() {
    var lock = KernelSpinLock()
    var sections = 0
    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<100_000 {
          let section: KernelSpinScopedTryLockResult<Void> = lockPointer.pointee.withTryLock {}
          guard case .completed = consume section else {
            failed = true
            continue
          }
          sections &+= 1
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertTrue(lock.tryLock())
    lock.unlock()
  }

  func testContendedLockBenchmark() {
    let shared = Guarded()
    let threads = 4
    let rounds = 100_000
    measure {
      let group = DispatchGroup()
      for _ in 0..<threads {
        DispatchQueue.global().async(group: group) {
          for _ in 0..<rounds { shared.lock.withLock { shared.counter += 1 } }
        }
      }
      group.wait()
    }
    XCTAssertEqual(shared.counter % (threads * rounds), 0)
    XCTAssertGreaterThan(shared.counter, 0)
  }
}
