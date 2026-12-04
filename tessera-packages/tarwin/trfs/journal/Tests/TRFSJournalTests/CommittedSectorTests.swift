import XCTest
@testable import TRFSJournal

final class TRFSJournalCommittedSectorTests: XCTestCase {
  func testAppendAllocationIsSequentialAndCommitMovesOnlyForward() {
    var sectors = TRFSJournalCommittedSectors(volumeSectors: 10, highWater: 2)!
    XCTAssertTrue(sectors.admitsAnchorWrite(0))
    XCTAssertTrue(sectors.admitsAnchorWrite(1))
    XCTAssertFalse(sectors.admitsAnchorWrite(2))

    XCTAssertTrue(sectors.beginTransaction())
    XCTAssertEqual(sectors.allocateAppend(), 2)
    XCTAssertTrue(sectors.admitsTransactionWrite(2))
    XCTAssertEqual(sectors.allocateAppend(), 3)
    XCTAssertFalse(sectors.admitsTransactionWrite(4))
    XCTAssertTrue(sectors.commitTransaction())
    XCTAssertEqual(sectors.highWater, 4)

    XCTAssertFalse(sectors.installRecoveredHighWater(3))
    XCTAssertEqual(sectors.highWater, 4)
    XCTAssertTrue(sectors.installRecoveredHighWater(6))
    XCTAssertEqual(sectors.highWater, 6)
  }

  func testAbandonedTransactionRewindsBecauseItsSectorsAreUnreachable() {
    var sectors = TRFSJournalCommittedSectors(volumeSectors: 10, highWater: 4)!
    XCTAssertTrue(sectors.beginTransaction())
    XCTAssertEqual(sectors.allocateAppend(), 4)
    XCTAssertEqual(sectors.allocateAppend(), 5)
    sectors.abandonTransaction()
    XCTAssertEqual(sectors.highWater, 4)
    XCTAssertTrue(sectors.beginTransaction())
    XCTAssertEqual(sectors.allocateAppend(), 4)
  }

  func testCommittedSectorsAndAnchorsAreNeverOrdinaryOverwriteTargets() {
    var sectors = TRFSJournalCommittedSectors(volumeSectors: 10, highWater: 5)!
    XCTAssertFalse(sectors.admitsUncommittedOverwrite(0))
    XCTAssertFalse(sectors.admitsUncommittedOverwrite(1))
    XCTAssertFalse(sectors.admitsUncommittedOverwrite(2))
    XCTAssertFalse(sectors.admitsUncommittedOverwrite(4))
    XCTAssertTrue(sectors.admitsUncommittedOverwrite(5))
    XCTAssertTrue(sectors.beginTransaction())
    XCTAssertEqual(sectors.allocateAppend(), 5)
    XCTAssertTrue(sectors.admitsUncommittedOverwrite(5))
    XCTAssertFalse(sectors.admitsUncommittedOverwrite(6))
  }

  func testReservedExtentRewriteRequiresCommittedBoundsAndSameMount() {
    var sectors = TRFSJournalCommittedSectors(volumeSectors: 20, highWater: 2)!
    XCTAssertTrue(sectors.beginTransaction())
    let lease = sectors.allocateExtent(sectors: 4, mount: 7)!
    XCTAssertEqual(lease.first, 2)
    XCTAssertEqual(lease.end, 6)

    // Before publication the extent is just uncommitted transaction space.
    XCTAssertFalse(sectors.admitsReservedWrite(3, lease: lease, mount: 7))
    XCTAssertTrue(sectors.commitTransaction())

    XCTAssertTrue(sectors.admitsReservedWrite(2, lease: lease, mount: 7))
    XCTAssertTrue(sectors.admitsReservedWrite(5, lease: lease, mount: 7))
    XCTAssertFalse(sectors.admitsReservedWrite(6, lease: lease, mount: 7))
    XCTAssertFalse(sectors.admitsReservedWrite(3, lease: lease, mount: 8))

    var remounted = TRFSJournalCommittedSectors(volumeSectors: 20, highWater: 2)!
    XCTAssertTrue(remounted.installRecoveredHighWater(6))
    XCTAssertFalse(remounted.admitsReservedWrite(3, lease: lease, mount: 8))
  }

  func testDiscardAdmissionIsConstantTimeAndNeverCrossesCommittedHighWater() {
    var sectors = TRFSJournalCommittedSectors(volumeSectors: 100, highWater: 40)!
    XCTAssertFalse(sectors.admitsDiscard(first: 0, count: 2))
    XCTAssertFalse(sectors.admitsDiscard(first: 2, count: 1))
    XCTAssertFalse(sectors.admitsDiscard(first: 39, count: 2))
    XCTAssertTrue(sectors.admitsDiscard(first: 40, count: 60))
    XCTAssertFalse(sectors.admitsDiscard(first: 99, count: 2))
    XCTAssertTrue(sectors.beginTransaction())
    XCTAssertFalse(sectors.admitsDiscard(first: 40, count: 60))
    sectors.abandonTransaction()
    XCTAssertTrue(sectors.admitsDiscard(first: 40, count: 60))
  }

  func testMalformedExtentCannotOverflowIntoAdmission() {
    let sectors = TRFSJournalCommittedSectors(volumeSectors: 100, highWater: 90)!
    let overflowing = TRFSJournalExtentLease(first: UInt64.max - 2, sectors: 8, mount: 1)
    XCTAssertFalse(overflowing.wellFormed)
    XCTAssertFalse(sectors.admitsReservedWrite(3, lease: overflowing, mount: 1))
  }
}
