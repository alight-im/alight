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
}
