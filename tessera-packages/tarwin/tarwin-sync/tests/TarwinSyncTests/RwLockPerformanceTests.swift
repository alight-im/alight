import XCTest

@testable import TarwinSync

final class RwLockPerformanceTests: XCTestCase {
  /// Writer admission and handoff are lock hot paths. Keep a large writer
  /// chain permanently occupied and rotate ownership through it: slot-index
  /// searching makes every requeue cost grow with system size, while the
  /// intrusive FIFO plus free-chain representation performs the same work at
  /// every capacity. The rotation is self-restoring, so XCTest measurement
  /// repetitions measure the same steady-state population.
  func testWriterAdmissionAndHandoffBenchmarkAtScale() {
    let capacity = 1024
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 1)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: capacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock setup")
    }

    var owner: UInt64 = 1
    XCTAssertEqual(lock.writeLock(thread: owner, context: 101, precedence: 4), .acquired)
    for thread in 2...UInt64(capacity) {
      guard case .queued = lock.writeLock(
        thread: thread, context: thread * 100, precedence: 5)
      else { return XCTFail("initial writer \(thread) did not queue") }
    }

    var failed = false
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable lock rather than the lock itself.
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for round in 0..<512 {
          let old = owner
          var next: UInt64 = 0
          if lockPointer.pointee.unlockWrite(thread: old, wake: { next = $0.thread }) != .handedOff || next == 0 {
            failed = true
            continue
          }
          owner = next
          guard case .queued = lockPointer.pointee.writeLock(
            thread: old, context: UInt64(10_000 + round), precedence: 5)
          else {
            failed = true
            continue
          }
        }
      }
    }
    XCTAssertFalse(failed)
  }

  /// Read unlock and reacquire resolve their owner record on every lock hot
  /// path. At a full owner table those operations must use the intrusive
  /// thread-id index rather than probe inactive capacity; the self-restoring
  /// rotation below keeps all owner slots occupied across repetitions.
  func testReaderReleaseAndReacquireBenchmarkAtScale() {
    let capacity = 1024
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: capacity)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 1)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock reader benchmark setup")
    }
    var active: [UInt64] = []
    active.reserveCapacity(capacity)
    for thread in 1...UInt64(capacity) {
      guard lock.readLock(thread: thread, context: thread &+ 1000, precedence: 4) == .acquired
      else { return XCTFail("initial reader \(thread) did not acquire") }
      active.append(thread)
    }

    var random: UInt64 = 0x243F_6A88_85A3_08D3
    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<1024 {
          random ^= random << 13
          random ^= random >> 7
          random ^= random << 17
          let index = Int(random % UInt64(active.count))
          let thread = active[index]
          if lockPointer.pointee.unlockRead(thread: thread) != .unlocked {
            failed = true
            continue
          }
          if lockPointer.pointee.readLock(thread: thread, context: thread &+ 1000, precedence: 4) != .acquired {
            failed = true
          }
        }
      }
    }
    XCTAssertFalse(failed)
  }

  /// Cancellation inheritance publication visits exactly the live owners it
  /// can affect, while waiter removal and re-admission stay heap/FIFO work.
  /// Keep every reader slot active and a large writer queue occupied so a
  /// scan of inactive owner or waiter capacity would be visible in the
  /// measurement shape.
  func testCancellationPublishesOnlyLiveOwnerInheritanceBenchmark() {
    let readersCapacity = 256
    let writersCapacity = 256
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: readersCapacity)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: writersCapacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock cancellation benchmark setup")
    }

    for thread in 1...UInt64(readersCapacity) {
      guard lock.readLock(thread: thread, context: thread + 1_000, precedence: 4) == .acquired
      else { return XCTFail("initial reader \(thread) did not acquire") }
    }
    var ticket: RwTicket?
    for offset in 1...UInt64(writersCapacity) {
      let thread = UInt64(readersCapacity) + offset
      guard case .queued(let queued) = lock.writeLock(
        thread: thread, context: thread + 2_000, precedence: 8)
      else { return XCTFail("initial writer \(thread) did not queue") }
      ticket = queued
    }
    guard var current = ticket else { return XCTFail("tail ticket missing") }

    let tailThread = UInt64(readersCapacity + writersCapacity)
    var failed = false
    var publications = 0
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for round in 0..<64 {
          guard lockPointer.pointee.cancel(
            current, publishInheritance: { _ in publications &+= 1 })
          else {
            failed = true
            continue
          }
          guard case .queued(let queued) = lockPointer.pointee.writeLock(
            thread: tailThread, context: UInt64(30_000 + round), precedence: 8)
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

  /// Conversion admission and cancellation stay bounded even when the writer
  /// inheritance heap and FIFO are populated. The repeatedly requeued
  /// conversion preserves the converting thread's read ownership throughout;
  /// this benchmark therefore measures the exact intrusive unlink/reinsert,
  /// heap membership and owner publication work a timed-out scheduler retry
  /// would perform at the fixed-table boundary.
  func testUpgradeCancellationBenchmarkWithPopulatedWriterQueue() {
    let readersCapacity = 2
    let waitersCapacity = 16
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: readersCapacity)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: waitersCapacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock upgrade benchmark setup")
    }
    XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
    XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
    for offset in 0..<(waitersCapacity - 1) {
      let thread = UInt64(10 + offset)
      guard case .queued = lock.writeLock(
        thread: thread, context: thread * 100, precedence: UInt32(6 + (offset & 3)))
      else { return XCTFail("writer \(thread) did not queue") }
    }

    var failed = false
    var publications = 0
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<1024 {
          guard case .queued(let ticket) = lockPointer.pointee.upgradeRead(thread: 1),
            lockPointer.pointee.cancel(
              ticket, publishInheritance: { _ in publications &+= 1 })
          else {
            failed = true
            break
          }
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(publications, 0)
  }

  /// Uncontended nonblocking reader and writer acquisition are the hot paths
  /// for callers that cannot sleep. They exercise the same fixed owner
  /// records as sleeping fast paths without allocating or scanning waiters.
  func testUncontendedTryLockBenchmark() {
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 2)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 1)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock try benchmark setup")
    }
    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for round in 0..<500_000 {
          if round & 1 == 0 {
            guard lockPointer.pointee.tryReadLock(thread: 1, context: 101, precedence: 4) == .acquired,
              lockPointer.pointee.unlockRead(thread: 1) == .unlocked
            else {
              failed = true
              break
            }
          } else {
            guard lockPointer.pointee.tryWriteLock(thread: 1, context: 101, precedence: 4) == .acquired,
              lockPointer.pointee.unlockWrite(thread: 1) == .unlocked
            else {
              failed = true
              break
            }
          }
        }
      }
    }
    XCTAssertFalse(failed)
  }
}
