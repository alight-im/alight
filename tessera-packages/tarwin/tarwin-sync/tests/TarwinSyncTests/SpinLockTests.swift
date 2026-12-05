import Dispatch
import Synchronization
import XCTest

@testable import TarwinSync

private final class Guarded: @unchecked Sendable {
  let lock = KernelSpinLock()
  // Written only under `lock`; a lost update is a mutual-exclusion failure.
  var counter = 0
}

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
