import XCTest

@testable import TarwinSync

final class MutexPerformanceTests: XCTestCase {
  /// Mutex admission, cancellation unlinking, inheritance recomputation and
  /// handoff are lock hot paths. Keep a large mixed-precedence waiter queue
  /// occupied and rotate ownership through it: slot-index or chain scanning
  /// makes every iteration grow with system size, while the free chain,
  /// intrusive FIFO and binary inheritance heap perform bounded queue work.
  /// The rotation is self-restoring, so XCTest repetitions measure the same
  /// steady-state population.
  func testAdmissionInheritanceAndHandoffBenchmarkAtScale() {
    let capacity = 1024
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard var mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }

    func precedence(_ thread: UInt64) -> UInt32 {
      UInt32((thread &* 1_103_515_245 &+ 12_345) % 8192)
    }
    var owner: UInt64 = 1
    XCTAssertEqual(
      mutex.lock(thread: owner, context: 101, precedence: precedence(owner), ownerRunning: false),
      .acquired)
    for thread in 2...UInt64(capacity) {
      guard case .queued = mutex.lock(
        thread: thread, context: thread * 100, precedence: precedence(thread), ownerRunning: false)
      else { return XCTFail("initial thread \(thread) did not queue") }
    }

    var failed = false
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable mutex rather than the mutex itself.
    withUnsafeMutablePointer(to: &mutex) { mutexPointer in
      measure {
        for round in 0..<512 {
          let old = owner
          var next: UInt64 = 0
          guard case .handedOff(let handoff) = mutexPointer.pointee.unlock(thread: old)
          else {
            failed = true
            continue
          }
          next = handoff.thread
          owner = next
          guard case .queued = mutexPointer.pointee.lock(
            thread: old, context: UInt64(10_000 + round), precedence: precedence(old), ownerRunning: false)
          else {
            failed = true
            continue
          }
        }
      }
    }
    XCTAssertFalse(failed)
  }

  /// Cancellation and its serialized inheritance publication are timeout hot
  /// paths. Keep a maximum-size mixed-precedence queue occupied while the tail
  /// waiter is cancelled and re-admitted: the operation must remain bounded
  /// by the intrusive heap, never by a scan of the queue capacity.
  func testCancellationInheritancePublicationBenchmarkAtScale() {
    let capacity = 1024
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard var mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }

    XCTAssertEqual(
      mutex.lock(thread: 1, context: 101, precedence: 4, ownerRunning: false), .acquired)
    var ticket: MutexTicket?
    for thread in 2...UInt64(capacity) {
      guard case .queued(let queued, _) = mutex.lock(
        thread: thread, context: thread * 100,
        precedence: UInt32(5 + (thread % 7)), ownerRunning: false)
      else { return XCTFail("initial thread \(thread) did not queue") }
      ticket = queued
    }
    guard var current = ticket else { return XCTFail("tail ticket missing") }

    var failed = false
    var publications = 0
    withUnsafeMutablePointer(to: &mutex) { mutexPointer in
      measure {
        for round in 0..<256 {
          let thread = UInt64(capacity)
          guard mutexPointer.pointee.cancel(
            current, publishInheritance: { _ in publications &+= 1 })
          else {
            failed = true
            continue
          }
          guard case .queued(let queued, _) = mutexPointer.pointee.lock(
            thread: thread, context: UInt64(20_000 + round), precedence: 6,
            ownerRunning: false)
          else {
            failed = true
            continue
          }
          current = queued
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(publications, 0)
  }

  /// Uncontended nonblocking acquisition is the hot path used when a
  /// composition cannot sleep but must not pay sleeping-queue admission. It
  /// is serialized owner publication plus release, with no waiter storage or
  /// adaptive-spin loop.
  func testUncontendedTryLockBenchmark() {
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 1)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard var mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }
    var failed = false
    withUnsafeMutablePointer(to: &mutex) { mutexPointer in
      measure {
        for _ in 0..<1_000_000 {
          guard mutexPointer.pointee.tryLock(thread: 1, context: 101, precedence: 5) == .acquired,
            mutexPointer.pointee.unlock(thread: 1) == .unlocked
          else {
            failed = true
            break
          }
        }
      }
    }
    XCTAssertFalse(failed)
  }
}
