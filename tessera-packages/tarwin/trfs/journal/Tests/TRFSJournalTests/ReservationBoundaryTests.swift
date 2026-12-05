import XCTest
@testable import TRFSJournal

final class TRFSJournalReservationBoundaryTests: XCTestCase {
  func testReservedExtentPublicationIsAtomicAndMountBound() {
    for cutAfterFlush in [false, true] {
      withScratch { scratch in
        let media = MemoryMedia(sectors: 8)
        var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
        XCTAssertTrue(unsafe format.formatBlank())
        let power = unsafe TRFSJournalPowerCutMedia(base: media)
        var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
        XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))

        XCTAssertTrue(committer.beginTransaction())
        let lease = committer.reserveExtent(sectors: 2)!
        XCTAssertEqual(lease.first, 2)
        if cutAfterFlush { power.cutAfterFlush = 1 }
        let committed = unsafe committer.commit(head: .empty)

        var recovered = unsafe TRFSJournalCommitter(
          media: media.reboot(), scratch: scratch, mount: 2)!
        guard case .selected(let anchor) = unsafe recovered.recover() else {
          return XCTFail("reservation cut made the volume unmountable")
        }
        if cutAfterFlush {
          XCTAssertFalse(committed)
          XCTAssertEqual(anchor.generation, 1)
          XCTAssertEqual(anchor.firstUnused, 2)
          XCTAssertFalse(recovered.sectors.admitsReservedWrite(2, lease: lease, mount: 2))
        } else {
          XCTAssertTrue(committed)
          XCTAssertEqual(anchor.generation, 2)
          XCTAssertEqual(anchor.firstUnused, 4)
          // The reservation was bound to the mount that created it. A remount
          // sees the committed high-water mark but not the old mount's lease.
          XCTAssertFalse(recovered.sectors.admitsReservedWrite(2, lease: lease, mount: 2))
        }
        XCTAssertEqual(media.events.filter { $0 == "write:2" || $0 == "write:3" }, [])
      }
    }
  }

  func testCommittedExtentIsMutableForItsOwnMountAndLaterAllocationStaysAfterIt() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 7)!
      XCTAssertTrue(unsafe committer.formatBlank())
      XCTAssertTrue(committer.beginTransaction())
      let lease = committer.reserveExtent(sectors: 3)!
      XCTAssertTrue(unsafe committer.commit(head: .empty))
      XCTAssertTrue(committer.sectors.admitsReservedWrite(4, lease: lease, mount: 7))
      XCTAssertFalse(committer.sectors.admitsReservedWrite(5, lease: lease, mount: 7))

      // A branch that adds no sectors keeps the extent behind the high-water
      // mark; later normal allocation still starts after the whole reservation.
      XCTAssertTrue(committer.beginTransaction())
      XCTAssertTrue(unsafe committer.commit(head: .empty))
      XCTAssertEqual(committer.anchor?.firstUnused, 5)
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(91).withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 5) }
    }
  }

  func testReservedSectorIOIsMountBoundAndSurvivesWriterFencing() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 7)!
      XCTAssertTrue(unsafe committer.formatBlank())
      XCTAssertTrue(committer.beginTransaction())
      let lease = committer.reserveExtent(sectors: 2)!
      let first = sectorBytes(96)

      // Until the reservation transaction publishes, its sectors are merely
      // uncommitted tail space and are not yet mutable extent contents.
      first.withUnsafeBytes { input in
        XCTAssertFalse(unsafe committer.writeReservedSector(2, lease: lease, from: input))
      }
      XCTAssertTrue(unsafe committer.commit(head: .empty))

      first.withUnsafeBytes { input in
        XCTAssertTrue(unsafe committer.writeReservedSector(2, lease: lease, from: input))
        XCTAssertFalse(unsafe committer.writeReservedSector(4, lease: lease, from: input))
      }
      var readback = Array(repeating: UInt8(0), count: 4096)
      readback.withUnsafeMutableBytes { output in
        XCTAssertTrue(unsafe committer.readReservedSector(2, lease: lease, into: output))
      }
      XCTAssertEqual(readback, first)

      // A failed or uncertain publication fences transactions, not the already
      // committed extent. The fence cannot make those sectors allocatable by
      // another writer, so swap-style boot-scoped access remains safe.
      media.durableWritesThenFails = true
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(97).withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 4) }
      XCTAssertFalse(unsafe committer.commit(head: reference(to: sectorBytes(97), sector: 4)))
      XCTAssertTrue(committer.fenced)
      sectorBytes(98).withUnsafeBytes { input in
        XCTAssertTrue(unsafe committer.writeReservedSector(3, lease: lease, from: input))
      }

      var remounted = unsafe TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 8)!
      guard case .selected = unsafe remounted.recover() else {
        return XCTFail("uncertain extent volume did not recover")
      }
      sectorBytes(99).withUnsafeBytes { input in
        XCTAssertFalse(unsafe remounted.writeReservedSector(3, lease: lease, from: input))
      }
    }
  }

  func testUncertainFlushCompletionFencesEvenThoughDataReachedStableStorage() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(unsafe format.formatBlank())
      let power = unsafe TRFSJournalPowerCutMedia(base: media)
      var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))
      power.failAfterFlush = 1

      let bytes = sectorBytes(92)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertNotNil(unsafe committer.appendSector($0)) }
      XCTAssertFalse(unsafe committer.commit(head: reference(to: bytes, sector: 2)))
      XCTAssertTrue(committer.fenced)
      XCTAssertEqual(media.stable[2], bytes)

      var recovered = unsafe TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = unsafe recovered.recover() else {
        return XCTFail("uncertain flush made the volume unmountable")
      }
      XCTAssertEqual(anchor.generation, 1)
      XCTAssertEqual(anchor.firstUnused, 2)
    }
  }

  func testPowerCutInjectorCanLoseTheDurableWriteAnswerAfterWritingIt() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(unsafe format.formatBlank())
      let power = unsafe TRFSJournalPowerCutMedia(base: media)
      var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))
      power.failAfterDurableWrite = 1

      let bytes = sectorBytes(93)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertNotNil(unsafe committer.appendSector($0)) }
      XCTAssertFalse(unsafe committer.commit(head: reference(to: bytes, sector: 2)))
      XCTAssertTrue(committer.fenced)

      var recovered = unsafe TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = unsafe recovered.recover() else {
        return XCTFail("written uncertain anchor did not recover")
      }
      XCTAssertEqual(anchor.generation, 2)
      XCTAssertEqual(anchor.firstUnused, 3)
    }
  }

  func testReserveExtentRejectsZeroAndOutOfCapacityWithoutPartialAllocation() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 5)
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(unsafe committer.formatBlank())
      XCTAssertTrue(committer.beginTransaction())
      XCTAssertNil(committer.reserveExtent(sectors: 0))
      XCTAssertEqual(committer.lastFailure, .invalidInput)
      XCTAssertNil(committer.reserveExtent(sectors: 4))
      XCTAssertEqual(committer.lastFailure, .volumeFull)
      XCTAssertEqual(committer.sectors.proposedFirstUnused, 2)
    }
  }

  func testCapacityExhaustionIsAnErrorNeverACommittedSectorOverwrite() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 4)
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(unsafe committer.formatBlank())
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(94).withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
      sectorBytes(95).withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 3) }
      sectorBytes(96).withUnsafeBytes { XCTAssertNil(unsafe committer.appendSector($0)) }
      XCTAssertEqual(committer.lastFailure, .volumeFull)
      XCTAssertTrue(unsafe committer.commit(head: reference(to: sectorBytes(95), sector: 3)))
      XCTAssertEqual(committer.sectors.highWater, 4)

      // Every data sector is now committed allocation. Opening state for a
      // zero-append fork remains legal, but allocation itself is NoSpace —
      // never reuse of anything a snapshot can name.
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(96).withUnsafeBytes { XCTAssertNil(unsafe committer.appendSector($0)) }
      XCTAssertEqual(committer.lastFailure, .volumeFull)
      XCTAssertTrue(unsafe committer.commit(head: .empty))
      XCTAssertEqual(committer.anchor?.firstUnused, 4)
    }
  }

  func testGenerationExhaustionRefusesPublicationBeforeAnyWrite() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      media.stable[1] = encodedAnchor(
        TRFSJournalAnchor(
          generation: UInt64.max, firstUnused: 2, volumeSectors: 8, head: .empty))
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      guard case .selected(let anchor) = unsafe committer.recover() else {
        return XCTFail("maximum-generation fixture did not recover")
      }
      XCTAssertEqual(anchor.generation, UInt64.max)
      XCTAssertTrue(committer.beginTransaction())
      XCTAssertFalse(unsafe committer.commit(head: .empty))
      XCTAssertEqual(committer.lastFailure, .generationExhausted)
      XCTAssertEqual(media.events, [])
    }
  }
}
