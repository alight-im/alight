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
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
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
    measure {
      for round in 0..<512 {
        let old = owner
        var next: UInt64 = 0
        if lock.unlockWrite(thread: old, wake: { next = $0.thread }) != .handedOff || next == 0 {
          failed = true
          continue
        }
        owner = next
        guard case .queued = lock.writeLock(
          thread: old, context: UInt64(10_000 + round), precedence: 5)
        else {
          failed = true
          continue
        }
      }
    }
    XCTAssertFalse(failed)
  }
}
