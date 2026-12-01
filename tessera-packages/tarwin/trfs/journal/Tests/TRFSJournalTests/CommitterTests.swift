import XCTest
@testable import TRFSJournal

final class TRFSJournalCommitterTests: XCTestCase {
  private func formattedCommitter(
    _ media: MemoryMedia, scratch: UnsafeMutableRawBufferPointer
  ) -> TRFSJournalCommitter<MemoryMedia> {
    var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
    XCTAssertTrue(unsafe committer.formatBlank())
    return committer
  }

  func testBlankRecoveryNeverAutoformatsOrWrites() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertEqual(unsafe committer.recover(), .blank)
      XCTAssertNil(committer.anchor)
      XCTAssertEqual(media.events, [])
      XCTAssertTrue(media.stable.allSatisfy { $0.allSatisfy { $0 == 0 } })
    }
  }

  func testFormatterAcceptsOnlyTwoReadableAllZeroAnchors() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      media.stable[0][100] = 1
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertFalse(unsafe committer.formatBlank())
      XCTAssertEqual(committer.lastFailure, .invalidInput)
      XCTAssertNil(committer.anchor)
      XCTAssertEqual(media.events, [])
      XCTAssertEqual(media.stable[0][100], 1)
    }
  }

  func testFormatAndCommitUseAppendFlushDurableAnchorOrder() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = formattedCommitter(media, scratch: scratch)
      XCTAssertEqual(committer.anchor?.generation, 1)
      XCTAssertEqual(media.discards.first?.0, 2)
      XCTAssertEqual(media.discards.first?.1, 6)

      let first = sectorBytes(11)
      let second = sectorBytes(22)
      XCTAssertTrue(committer.beginTransaction())
      first.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
      second.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 3) }
      XCTAssertTrue(unsafe committer.commit(head: reference(to: second, sector: 3)))

      XCTAssertEqual(
        media.events,
        ["discard:2+6", "durable:1", "write:2", "write:3", "flush", "durable:0"])
      XCTAssertEqual(committer.anchor?.generation, 2)
      XCTAssertEqual(committer.anchor?.firstUnused, 4)
      XCTAssertEqual(committer.sectors.highWater, 4)
      XCTAssertEqual(media.stable[2], first)
      XCTAssertEqual(media.stable[3], second)

      media.stable[0].withUnsafeBytes { anchorBytes in
        switch unsafe TRFSJournalAnchors.decode(anchorBytes, slot: 0, volumeSectors: 8) {
        case .valid(let recovered):
          XCTAssertEqual(recovered.generation, 2)
          XCTAssertEqual(recovered.firstUnused, 4)
        default:
          XCTFail("committed anchor did not decode")
        }
      }
    }
  }

  func testPowerCutBeforeFlushRecoversOldGenerationAndRewritesUnreachableSectors() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(unsafe format.formatBlank())

      let power = unsafe TRFSJournalPowerCutMedia(base: media)
      var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))
      power.cutBeforeFlush = 1
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(31).withUnsafeBytes { XCTAssertNotNil(unsafe committer.appendSector($0)) }
      XCTAssertFalse(unsafe committer.commit(head: reference(to: sectorBytes(31), sector: 2)))
      XCTAssertTrue(committer.fenced)

      let rebooted = media.reboot()
      var recovered = unsafe TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = unsafe recovered.recover() else {
        return XCTFail("cut volume did not recover")
      }
      XCTAssertEqual(anchor.generation, 1)
      XCTAssertEqual(anchor.firstUnused, 2)
      XCTAssertTrue(recovered.beginTransaction())
      sectorBytes(32).withUnsafeBytes { XCTAssertEqual(unsafe recovered.appendSector($0), 2) }
    }
  }

  func testPowerCutAfterFlushBeforeAnchorLeavesOldAnchorAndUnreachableStableSectors() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(unsafe format.formatBlank())
      let power = unsafe TRFSJournalPowerCutMedia(base: media)
      var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))

      let bytes = sectorBytes(41)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertNotNil(unsafe committer.appendSector($0)) }
      power.cutAfterFlush = 1
      XCTAssertFalse(unsafe committer.commit(head: reference(to: bytes, sector: 2)))

      // The data may have reached stable storage, but the old anchor is still
      // the only committed state and the next transaction starts at sector 2.
      XCTAssertEqual(media.stable[2], bytes)
      let rebooted = media.reboot()
      var recovered = unsafe TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = unsafe recovered.recover() else {
        return XCTFail("cut volume did not recover")
      }
      XCTAssertEqual(anchor.generation, 1)
      XCTAssertEqual(anchor.firstUnused, 2)
      XCTAssertTrue(recovered.beginTransaction())
      sectorBytes(42).withUnsafeBytes { XCTAssertEqual(unsafe recovered.appendSector($0), 2) }
    }
  }

  func testUncertainDurableWriteFencesWriterEvenWhenNewAnchorReachedMedia() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      media.durableWritesThenFails = true
      var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      // Formatting would itself be uncertain, so install a well-formed initial
      // anchor directly as the pre-existing stable state of this test volume.
      media.stable[1] = encodedAnchor(
        TRFSJournalAnchor(generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty))
      XCTAssertEqual(unsafe committer.recover(), .selected(TRFSJournalAnchor(
        generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty)))

      let bytes = sectorBytes(51)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertNotNil(unsafe committer.appendSector($0)) }
      XCTAssertFalse(unsafe committer.commit(head: reference(to: bytes, sector: 2)))
      XCTAssertTrue(committer.fenced)
      XCTAssertFalse(committer.beginTransaction())
      XCTAssertEqual(committer.lastFailure, .fenced)

      let rebooted = media.reboot()
      var recovered = unsafe TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = unsafe recovered.recover() else {
        return XCTFail("uncertain anchor did not recover")
      }
      XCTAssertEqual(anchor.generation, 2)
      XCTAssertEqual(anchor.firstUnused, 3)
      XCTAssertEqual(media.stable[2], bytes)
    }
  }

  func testTornAnchorIsIgnoredWithoutRelyingOnSectorAtomicity() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = formattedCommitter(media, scratch: scratch)
      let bytes = sectorBytes(61)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertNotNil(unsafe committer.appendSector($0)) }
      XCTAssertTrue(unsafe committer.commit(head: reference(to: bytes, sector: 2)))
      XCTAssertEqual(committer.anchor?.generation, 2)

      // Keep only a prefix of the new anchor, as a non-atomic device may.
      var torn = media.stable[0]
      for i in 512..<4096 { torn[i] = 0 }
      media.stable[0] = torn
      var recovered = unsafe TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = unsafe recovered.recover() else {
        return XCTFail("torn anchor did not fall back")
      }
      XCTAssertEqual(anchor.generation, 1)
      XCTAssertEqual(anchor.firstUnused, 2)
    }
  }

  func testAbandonedTransactionReusesOnlyUncommittedTail() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = formattedCommitter(media, scratch: scratch)
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(71).withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
      committer.abandonTransaction()
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(72).withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
      XCTAssertTrue(unsafe committer.commit(head: reference(to: sectorBytes(72), sector: 2)))
      XCTAssertEqual(committer.sectors.highWater, 3)
    }
  }

  func testFailedAppendAbandonsTheWholeTransactionBeforeReuse() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(unsafe format.formatBlank())
      let power = unsafe TRFSJournalPowerCutMedia(base: media)
      var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))
      power.failAfterWrite = 1

      let uncertain = sectorBytes(71)
      let replacement = sectorBytes(72)
      XCTAssertTrue(committer.beginTransaction())
      uncertain.withUnsafeBytes { XCTAssertNil(unsafe committer.appendSector($0)) }
      XCTAssertFalse(committer.sectors.transactionActive)
      XCTAssertFalse(unsafe committer.commit(head: reference(to: uncertain, sector: 2)))
      XCTAssertEqual(committer.lastFailure, .transactionInactive)

      // The false write answer may have left the first bytes in the device
      // cache, but they are in no anchor. A fresh transaction starts at the
      // same tail and replaces them before any publication can name them.
      XCTAssertTrue(committer.beginTransaction())
      replacement.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
      XCTAssertTrue(unsafe committer.commit(head: reference(to: replacement, sector: 2)))
      XCTAssertEqual(media.stable[2], replacement)
      XCTAssertEqual(committer.anchor?.generation, 2)
    }
  }

  func testPowerCutInsideWriteThenFlushAnchorRecoversExactlyOneSide() {
    for cutAfterAnchorWrite in [true, false] {
      withScratch { scratch in
        let media = WriteFlushMemoryMedia(sectors: 8)
        var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
        XCTAssertTrue(unsafe format.formatBlank())
        var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
        guard case .selected = unsafe committer.recover() else {
          return XCTFail("formatted write+flush volume did not recover")
        }

        let publicationSlot = ((committer.anchor?.generation ?? 1) + 1) & 1
        if cutAfterAnchorWrite {
          media.cutAfterWriteSector = publicationSlot
        } else {
          media.cutAfterFlushIncludingSector = publicationSlot
        }
        let bytes = sectorBytes(83)
        XCTAssertTrue(committer.beginTransaction())
        bytes.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
        let committed = unsafe committer.commit(head: reference(to: bytes, sector: 2))

        var recovered = unsafe TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 2)!
        guard case .selected(let anchor) = unsafe recovered.recover() else {
          return XCTFail("write+flush anchor cut made the volume unmountable")
        }
        if cutAfterAnchorWrite {
          XCTAssertFalse(committed)
          XCTAssertEqual(anchor.generation, 1)
          XCTAssertEqual(anchor.firstUnused, 2)
        } else {
          XCTAssertTrue(committed)
          XCTAssertEqual(anchor.generation, 2)
          XCTAssertEqual(anchor.firstUnused, 3)
          XCTAssertEqual(media.stable[2], bytes)
        }
      }
    }
  }

  func testEveryPublicationBoundaryRecoversEitherTheOldOrWholeNewGeneration() {
    enum Cut {
      case beforeWrite1, afterWrite1, beforeWrite2, afterWrite2
      case beforeFlush, afterFlush, beforeDurable, afterDurable
    }
    let cuts: [Cut] = [
      .beforeWrite1, .afterWrite1, .beforeWrite2, .afterWrite2,
      .beforeFlush, .afterFlush, .beforeDurable, .afterDurable,
    ]

    for cut in cuts {
      withScratch { scratch in
        let media = MemoryMedia(sectors: 8)
        var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
        XCTAssertTrue(unsafe format.formatBlank())
        let power = unsafe TRFSJournalPowerCutMedia(base: media)
        var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
        XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))
        switch cut {
        case .beforeWrite1: power.cutBeforeWrite = 1
        case .afterWrite1: power.cutAfterWrite = 1
        case .beforeWrite2: power.cutBeforeWrite = 2
        case .afterWrite2: power.cutAfterWrite = 2
        case .beforeFlush: power.cutBeforeFlush = 1
        case .afterFlush: power.cutAfterFlush = 1
        case .beforeDurable: power.cutBeforeDurableWrite = 1
        case .afterDurable: power.cutAfterDurableWrite = 1
        }

        let one = sectorBytes(81)
        let two = sectorBytes(82)
        XCTAssertTrue(committer.beginTransaction())
        one.withUnsafeBytes { _ = unsafe committer.appendSector($0) }
        two.withUnsafeBytes { _ = unsafe committer.appendSector($0) }
        _ = unsafe committer.commit(head: reference(to: two, sector: 3))

        let rebooted = media.reboot()
        var recovered = unsafe TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
        guard case .selected(let anchor) = unsafe recovered.recover() else {
          return XCTFail("cut \(cut) made the volume unmountable")
        }
        if cut == .afterDurable {
          // A cut after the durable anchor operation is after the point of
          // publication: the whole new generation is the only stable outcome.
          XCTAssertEqual(anchor.generation, 2, "cut \(cut) lost a durable publication")
          XCTAssertEqual(anchor.firstUnused, 4, "cut \(cut) exposed a partial high-water mark")
          XCTAssertEqual(media.stable[2], one)
          XCTAssertEqual(media.stable[3], two)
        } else {
          // Every earlier cut is before the point of publication. Unreachable
          // sectors may be in the device cache or even stable, but recovery
          // must select the complete old generation and reuse their tail.
          XCTAssertEqual(anchor.generation, 1, "cut \(cut) exposed part of the transaction")
          XCTAssertEqual(anchor.firstUnused, 2, "cut \(cut) exposed a partial high-water mark")
        }
      }
    }
  }
}
