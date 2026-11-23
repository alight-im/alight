import XCTest

@testable import TRFS

final class FileLockTests: XCTestCase {
  private func slabs(
    _ lockCount: Int, _ waitCount: Int
  ) -> (
    UnsafeMutableBufferPointer<TrfsLockSegment>, UnsafeMutableBufferPointer<TrfsLockWaiter>
  ) {
    let locks = UnsafeMutableBufferPointer<TrfsLockSegment>.allocate(capacity: lockCount)
    let waits = UnsafeMutableBufferPointer<TrfsLockWaiter>.allocate(capacity: waitCount)
    locks.initialize(repeating: TrfsLockSegment())
    waits.initialize(repeating: TrfsLockWaiter())
    return (locks, waits)
  }
  private func release(
    _ locks: UnsafeMutableBufferPointer<TrfsLockSegment>,
    _ waits: UnsafeMutableBufferPointer<TrfsLockWaiter>
  ) {
    locks.deinitialize()
    locks.deallocate()
    waits.deinitialize()
    waits.deallocate()
  }

  func testByteRangeConflictsOwnerOverlayAndPartialUnlock() {
    let (locks, waits) = slabs(8, 2)
    defer { release(locks, waits) }
    var table = TrfsFileLockTable(segments: locks, waiters: waits)!

    XCTAssertEqual(table.lock(file: 1, offset: 0, length: 100, mode: .exclusive), .acquired)
    XCTAssertEqual(table.lock(file: 2, offset: 10, length: 10, mode: .shared), .waiting(1))
    XCTAssertEqual(table.lock(file: 2, offset: 100, length: 1, mode: .exclusive), .acquired)
    XCTAssertEqual(table.lock(file: 1, offset: 40, length: 20, mode: .shared), .acquired)

    // The owner's exclusive coverage was split around the shared middle.
    XCTAssertEqual(table.lock(file: 3, offset: 0, length: 40, mode: .shared), .waiting(2))
    XCTAssertEqual(table.lock(file: 3, offset: 40, length: 20, mode: .shared), .acquired)
    table.cancel(2)
    XCTAssertEqual(table.unlock(file: 1, offset: 30, length: 40), .ok)

    // The unlocked hole is exactly [30,70). Ranges touching only its edges do
    // not overlap the surviving exclusive segments [0,30) and [70,100).
    XCTAssertEqual(table.lock(file: 3, offset: 30, length: 40, mode: .exclusive), .acquired)
    XCTAssertEqual(table.lock(file: 5, offset: 25, length: 50, mode: .exclusive), .waiting(3))

    table.close(file: 1)
    // Closing File 1 leaves File 3's lock on [30,70); the wide overlapping
    // waiter must remain waiting rather than being retroactively cancelled.
    XCTAssertEqual(table.poll(3), .waiting)
    XCTAssertEqual(table.unlock(file: 3, offset: 30, length: 40), .ok)
    XCTAssertEqual(table.poll(3), .acquired)
  }

  func testWaitingLocksPromoteInTicketOrderAndCancelOnlyBeforeAcquisition() {
    let (locks, waits) = slabs(8, 4)
    defer { release(locks, waits) }
    var table = TrfsFileLockTable(segments: locks, waiters: waits)!

    XCTAssertEqual(table.lock(file: 10, offset: 0, length: 100, mode: .exclusive), .acquired)
    XCTAssertEqual(table.lock(file: 11, offset: 0, length: 1, mode: .exclusive), .waiting(1))
    XCTAssertEqual(table.lock(file: 12, offset: 50, length: 10, mode: .shared), .waiting(2))
    XCTAssertEqual(table.unlock(file: 10, offset: 0, length: 1), .ok)
    XCTAssertEqual(table.poll(1), .acquired)
    XCTAssertEqual(table.poll(2), .waiting)
    table.cancel(1)
    // Cancellation after acquisition is not an unlock: File 11 still owns
    // [0,1), so another owner cannot take it.
    XCTAssertEqual(table.lock(file: 13, offset: 0, length: 1, mode: .exclusive), .waiting(3))
    table.close(file: 11)
    XCTAssertEqual(table.poll(3), .acquired)
    table.close(file: 10)
    XCTAssertEqual(table.poll(2), .acquired)
  }

  func testFixedStorageExhaustionIsAtomicAndCloseReleasesEverything() {
    let (locks, waits) = slabs(1, 1)
    defer { release(locks, waits) }
    var table = TrfsFileLockTable(segments: locks, waiters: waits)!

    XCTAssertEqual(table.lock(file: 7, offset: 0, length: 100, mode: .exclusive), .acquired)
    // Splitting [0,100) around [40,60) would need two canonical segments in a
    // one-segment slab. Failure is atomic; it must not unlock the whole range.
    XCTAssertEqual(table.unlock(file: 7, offset: 40, length: 20), .full)
    XCTAssertEqual(table.lock(file: 8, offset: 10, length: 1, mode: .shared), .waiting(1))
    XCTAssertEqual(table.lock(file: 9, offset: 200, length: 1, mode: .shared), .full)
    table.close(file: 7)
    XCTAssertEqual(table.poll(1), .acquired)
    table.close(file: 8)
    table.close(file: 9)
    XCTAssertEqual(table.lock(file: 10, offset: 0, length: 0, mode: .exclusive), .acquired)
    XCTAssertEqual(table.lock(file: 10, offset: .max, length: 0, mode: .exclusive), .invalid)
    XCTAssertEqual(
      table.lock(file: 10, offset: .max - 1, length: 2, mode: .exclusive), .invalid)
  }

  func testSameModeExtensionFitsThroughCoalescingInAnExactSlab() {
    let (locks, waits) = slabs(1, 1)
    defer { release(locks, waits) }
    var table = TrfsFileLockTable(segments: locks, waiters: waits)!

    XCTAssertEqual(table.lock(file: 30, offset: 0, length: 10, mode: .exclusive), .acquired)
    // The final canonical form is one segment [0,20). Capacity admission must
    // account for that coalescing instead of requiring two transient slots.
    XCTAssertEqual(table.lock(file: 30, offset: 10, length: 10, mode: .exclusive), .acquired)
    XCTAssertEqual(table.lock(file: 31, offset: 5, length: 10, mode: .shared), .waiting(1))
  }

  func testOverlappedSameModeAndModeReplacementCoalesceWithoutTransientSlots() {
    let (exactLocks, exactWaits) = slabs(1, 1)
    defer { release(exactLocks, exactWaits) }
    var exact = TrfsFileLockTable(segments: exactLocks, waiters: exactWaits)!
    XCTAssertEqual(exact.lock(file: 40, offset: 0, length: 100, mode: .exclusive), .acquired)
    // Re-locking the middle in the same mode is still one canonical segment.
    // It neither needs two transient split pieces nor truncates the outer range.
    XCTAssertEqual(exact.lock(file: 40, offset: 40, length: 20, mode: .exclusive), .acquired)
    XCTAssertEqual(exact.lock(file: 41, offset: 90, length: 20, mode: .shared), .waiting(1))

    let (locks, waits) = slabs(2, 1)
    defer { release(locks, waits) }
    var table = TrfsFileLockTable(segments: locks, waiters: waits)!
    XCTAssertEqual(table.lock(file: 50, offset: 0, length: 10, mode: .shared), .acquired)
    XCTAssertEqual(table.lock(file: 50, offset: 10, length: 10, mode: .exclusive), .acquired)
    // Replacing the exclusive middle mode with the neighboring shared mode
    // coalesces through it: [0,20) becomes one segment, leaving the second
    // fixed slot available for an independent owner's disjoint lock.
    XCTAssertEqual(table.lock(file: 50, offset: 10, length: 10, mode: .shared), .acquired)
    XCTAssertEqual(table.lock(file: 51, offset: 20, length: 10, mode: .exclusive), .acquired)
    // No exclusive residue remains inside [0,20): another owner's shared lock
    // would not conflict, while the independent exclusive lock still owns [20,30).
    XCTAssertFalse(table.locked(file: 52, offset: 5, length: 10, mode: .shared))
    XCTAssertTrue(table.locked(file: 52, offset: 20, length: 10, mode: .shared))
  }

  func testAdjacentSameOwnerSameModeRangesCoalesce() {
    let (locks, waits) = slabs(2, 1)
    defer { release(locks, waits) }
    var table = TrfsFileLockTable(segments: locks, waiters: waits)!

    XCTAssertEqual(table.lock(file: 20, offset: 0, length: 10, mode: .exclusive), .acquired)
    XCTAssertEqual(table.lock(file: 20, offset: 10, length: 10, mode: .exclusive), .acquired)
    // If the touching ranges did not coalesce into one segment, this second
    // owner's disjoint range would not fit in the two-segment slab.
    XCTAssertEqual(table.lock(file: 21, offset: 20, length: 10, mode: .exclusive), .acquired)
    XCTAssertTrue(table.locked(file: 22, offset: 19, length: 1, mode: .shared))
  }

  func testATableIsEmptyOnlyWhenNothingIsHeldOrAwaited() {
    let (locks, waits) = slabs(4, 2)
    defer { release(locks, waits) }
    var table = TrfsFileLockTable(segments: locks, waiters: waits)!
    XCTAssertTrue(table.isEmpty)
    XCTAssertEqual(table.lock(file: 1, offset: 0, length: 8, mode: .exclusive), .acquired)
    XCTAssertFalse(table.isEmpty)
    guard case .waiting(let ticket) = table.lock(file: 2, offset: 0, length: 8, mode: .shared)
    else { return XCTFail("the conflicting lock did not wait") }
    table.close(file: 1)
    // File 2 was promoted and now holds the range.
    XCTAssertFalse(table.isEmpty)
    table.cancel(ticket)
    XCTAssertFalse(table.isEmpty, "cancelling an acquired ticket released a lock")
    table.close(file: 2)
    XCTAssertTrue(table.isEmpty)
    // A waiter alone keeps the table in use.
    XCTAssertEqual(table.lock(file: 1, offset: 0, length: 8, mode: .exclusive), .acquired)
    guard case .waiting(let second) = table.lock(file: 2, offset: 0, length: 8, mode: .shared)
    else { return XCTFail("the conflicting lock did not wait") }
    table.cancel(second)
    table.close(file: 1)
    XCTAssertTrue(table.isEmpty)
  }
}
