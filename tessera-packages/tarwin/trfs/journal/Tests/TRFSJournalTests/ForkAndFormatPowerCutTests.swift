import XCTest
@testable import TRFSJournal

/// Fork high-water semantics and power loss while reserving or formatting:
/// the remaining publication-boundary cases of the TRFS storage protocol.
final class TRFSJournalForkAndFormatPowerCutTests: XCTestCase {

  /// A fork republishes an older immutable head in a new anchor. The
  /// high-water mark is not part of the forked state: allocation after the
  /// fork still begins after every sector the pre-fork generations committed,
  /// including a reserved extent whose record the forked head does not name.
  func testAllocationAfterAnExtentAcrossAForkStaysAfterTheExtent() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 16)
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 3)!
      XCTAssertTrue(unsafe committer.formatBlank())

      // Generation 2: one ordinary record sector; its reference is the head
      // the later fork republishes.
      let preExtent = sectorBytes(41)
      XCTAssertTrue(committer.beginTransaction())
      preExtent.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
      let forkHead = reference(to: preExtent, sector: 2)
      XCTAssertTrue(unsafe committer.commit(head: forkHead))
      XCTAssertEqual(committer.anchor?.firstUnused, 3)

      // Generation 3: reserve a four-sector extent. Its sectors are committed
      // allocation even though the pre-extent head names nothing about them.
      XCTAssertTrue(committer.beginTransaction())
      let lease = committer.reserveExtent(sectors: 4)!
      XCTAssertEqual(lease.first, 3)
      XCTAssertTrue(unsafe committer.commit(head: forkHead))
      XCTAssertEqual(committer.anchor?.firstUnused, 7)

      // Generation 4: fork back to the pre-extent head. The anchor must keep
      // the high-water mark, because the extent's sectors can never become
      // ordinary allocation again regardless of what the head chain names.
      XCTAssertTrue(committer.beginTransaction())
      XCTAssertTrue(unsafe committer.commit(head: forkHead))
      XCTAssertEqual(committer.anchor?.firstUnused, 7)
      XCTAssertEqual(committer.sectors.highWater, 7)

      // Generation 5: the first append after the fork is after the extent.
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(42).withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 7) }

      // The extent lease of this same mount incarnation survives the fork:
      // forking never made its sectors available to any other allocation.
      sectorBytes(43).withUnsafeBytes { input in
        XCTAssertTrue(unsafe committer.writeReservedSector(3, lease: lease, from: input))
        XCTAssertTrue(unsafe committer.writeReservedSector(6, lease: lease, from: input))
        XCTAssertFalse(unsafe committer.writeReservedSector(7, lease: lease, from: input))
      }
    }
  }

  /// Power loss while reserving, at every publication boundary of a
  /// transaction that carries both a metadata record and the extent it
  /// names. Recovery must select exactly one of two complete states: the old
  /// generation with none of the transaction, or the whole new generation
  /// with the record and the full extent. No outcome may expose a partial
  /// extent or a high-water mark that covers only part of the reservation.
  func testPowerCutWhileReservingRecoversExactlyOneCompleteState() {
    enum Cut {
      case beforeRecordWrite, afterRecordWrite
      case beforeFlush, afterFlush
      case beforeDurable, afterDurable
    }
    let cuts: [Cut] = [
      .beforeRecordWrite, .afterRecordWrite, .beforeFlush, .afterFlush,
      .beforeDurable, .afterDurable,
    ]
    for cut in cuts {
      withScratch { scratch in
        let media = MemoryMedia(sectors: 16)
        var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
        XCTAssertTrue(unsafe format.formatBlank())
        let power = unsafe TRFSJournalPowerCutMedia(base: media)
        var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
        XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))
        switch cut {
        case .beforeRecordWrite: power.cutBeforeWrite = 1
        case .afterRecordWrite: power.cutAfterWrite = 1
        case .beforeFlush: power.cutBeforeFlush = 1
        case .afterFlush: power.cutAfterFlush = 1
        case .beforeDurable: power.cutBeforeDurableWrite = 1
        case .afterDurable: power.cutAfterDurableWrite = 1
        }

        let record = sectorBytes(51)
        XCTAssertTrue(committer.beginTransaction())
        record.withUnsafeBytes { _ = unsafe committer.appendSector($0) }
        let lease = committer.reserveExtent(sectors: 3)
        _ = unsafe committer.commit(head: reference(to: record, sector: 2))

        var recovered = unsafe TRFSJournalCommitter(
          media: media.reboot(), scratch: scratch, mount: 2)!
        guard case .selected(let anchor) = unsafe recovered.recover() else {
          return XCTFail("reservation cut \(cut) made the volume unmountable")
        }
        if cut == .afterDurable {
          // Publication completed: the record and the whole extent are
          // committed together. The remount inherits the high-water mark but
          // not the dead mount incarnation's lease.
          XCTAssertEqual(anchor.firstUnused, 6, "cut \(cut) exposed a partial reservation")
          XCTAssertTrue(recovered.sectors.highWater == 6)
          if let lease {
            XCTAssertFalse(recovered.sectors.admitsReservedWrite(3, lease: lease, mount: 2))
            XCTAssertFalse(recovered.sectors.admitsReservedWrite(5, lease: lease, mount: 2))
          }
          // Allocation after recovery continues after the whole extent.
          XCTAssertTrue(recovered.beginTransaction())
          sectorBytes(52).withUnsafeBytes { XCTAssertEqual(unsafe recovered.appendSector($0), 6) }
        } else {
          // Every earlier cut is before publication: the reservation never
          // happened, its sectors are unreachable, and the next transaction
          // reuses the tail from sector 2.
          XCTAssertEqual(anchor.generation, 1, "cut \(cut) exposed part of the reservation")
          XCTAssertEqual(anchor.firstUnused, 2, "cut \(cut) exposed a partial high-water mark")
          XCTAssertTrue(recovered.beginTransaction())
          sectorBytes(53).withUnsafeBytes { XCTAssertEqual(unsafe recovered.appendSector($0), 2) }
          if let lease {
            XCTAssertFalse(recovered.sectors.admitsReservedWrite(3, lease: lease, mount: 1))
          }
        }
      }
    }
  }

  /// A power cut inside formatting — before or after the discard, before or
  /// after the first anchor's durable write — leaves either a readable blank
  /// device or a complete generation 1. It never leaves a partial state that
  /// recovery would mistake for a formatted volume, and a blank outcome is
  /// never autoformatted by recovery.
  func testPowerCutDuringFormatLeavesBlankOrCompleteGenerationOne() {
    for cutBeforeDurable in [true, false] {
      withScratch { scratch in
        let media = MemoryMedia(sectors: 8)
        let power = unsafe TRFSJournalPowerCutMedia(base: media)
        if cutBeforeDurable {
          power.cutBeforeDurableWrite = 1
        } else {
          power.cutAfterDurableWrite = 1
        }
        var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
        let formatted = unsafe committer.formatBlank()

        var recovered = unsafe TRFSJournalCommitter(
          media: media.reboot(), scratch: scratch, mount: 2)!
        if cutBeforeDurable {
          XCTAssertFalse(formatted)
          XCTAssertEqual(unsafe recovered.recover(), .blank)
          // Recovery of the blank outcome writes nothing and decides nothing:
          // autoformat is the caller's explicit choice, never recovery's.
          XCTAssertEqual(media.events.filter { $0.hasPrefix("write") || $0.hasPrefix("durable") },
                         [])
        } else {
          // The durable write of generation 1 completed before the cut. In a
          // synchronous completion model the operation's own answer remains
          // truthful: the caller learned of the format, and only the machine
          // was lost immediately afterwards.
          XCTAssertTrue(formatted)
          guard case .selected(let anchor) = unsafe recovered.recover() else {
            return XCTFail("completed format anchor did not recover")
          }
          XCTAssertEqual(anchor.generation, 1)
          XCTAssertEqual(anchor.firstUnused, 2)
          XCTAssertTrue(anchor.head.isEmpty)
        }
      }
    }
  }

  /// When formatting's anchor write is uncertain — the device may hold
  /// generation 1 even though the answer was failure — the writer is fenced
  /// and a later format attempt on the same media instance is refused,
  /// because the anchors are no longer certainly blank.
  func testUncertainFormatFencesAndNeverDoubleFormats() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      media.durableWritesThenFails = true
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertFalse(unsafe committer.formatBlank())
      XCTAssertTrue(committer.fenced)
      XCTAssertNil(committer.anchor)
      // The fenced writer cannot retry the format on this media instance:
      // its anchors are no longer certainly blank.
      XCTAssertFalse(unsafe committer.formatBlank())

      // The anchor did reach media. A fresh mount recovers generation 1; the
      // uncertain writer's fence is exactly what prevents it from continuing
      // to append against a tail the anchor may already have published past.
      var recovered = unsafe TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = unsafe recovered.recover() else {
        return XCTFail("uncertain format anchor did not recover")
      }
      XCTAssertEqual(anchor.generation, 1)
      XCTAssertEqual(anchor.firstUnused, 2)
    }
  }

  /// A power cut between the format-time discard and the first anchor write
  /// leaves a blank volume: the discard is advisory and carries no
  /// publication meaning, so nothing partial can become visible.
  func testPowerCutBetweenDiscardAndFirstAnchorLeavesBlankVolume() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      let power = unsafe TRFSJournalPowerCutMedia(base: media)
      var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      // Cut power after the discard but before the durable anchor write by
      // hand: the injector numbers operations, and discard is not one of
      // them, so the harness drives the interleaving directly.
      XCTAssertTrue(power.discard(2, count: 6))
      power.powerCut()
      XCTAssertFalse(unsafe committer.formatBlank())

      var recovered = unsafe TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 2)!
      XCTAssertEqual(unsafe recovered.recover(), .blank)
      XCTAssertTrue(media.stable.allSatisfy { $0.allSatisfy { $0 == 0 } })
    }
  }
}
