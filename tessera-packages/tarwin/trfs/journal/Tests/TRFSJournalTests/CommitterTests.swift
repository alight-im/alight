import XCTest
@testable import TRFSJournal

final class TRFSJournalCommitterTests: XCTestCase {
  private func formattedCommitter(
    _ media: MemoryMedia, scratch: UnsafeMutableRawBufferPointer
  ) -> TRFSJournalCommitter<MemoryMedia> {
    var committer = TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
    XCTAssertTrue(committer.formatBlank())
    return committer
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
      first.withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 2) }
      second.withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 3) }
      XCTAssertTrue(committer.commit(head: reference(to: second, sector: 3)))

      XCTAssertEqual(
        media.events,
        ["discard:2+6", "durable:1", "write:2", "write:3", "flush", "durable:0"])
      XCTAssertEqual(committer.anchor?.generation, 2)
      XCTAssertEqual(committer.anchor?.firstUnused, 4)
      XCTAssertEqual(committer.sectors.highWater, 4)
      XCTAssertEqual(media.stable[2], first)
      XCTAssertEqual(media.stable[3], second)

      media.stable[0].withUnsafeBytes { anchorBytes in
        switch TRFSJournalAnchors.decode(anchorBytes, slot: 0, volumeSectors: 8) {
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
      var format = TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(format.formatBlank())

      let power = TRFSJournalPowerCutMedia(base: media)
      var committer = TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      XCTAssertEqual(committer.recover(), .selected(format.anchor!))
      power.cutBeforeFlush = 1
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(31).withUnsafeBytes { XCTAssertNotNil(committer.appendSector($0)) }
      XCTAssertFalse(committer.commit(head: reference(to: sectorBytes(31), sector: 2)))
      XCTAssertTrue(committer.fenced)

      let rebooted = media.reboot()
      var recovered = TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = recovered.recover() else {
        return XCTFail("cut volume did not recover")
      }
      XCTAssertEqual(anchor.generation, 1)
      XCTAssertEqual(anchor.firstUnused, 2)
      XCTAssertTrue(recovered.beginTransaction())
      sectorBytes(32).withUnsafeBytes { XCTAssertEqual(recovered.appendSector($0), 2) }
    }
  }

  func testPowerCutAfterFlushBeforeAnchorLeavesOldAnchorAndUnreachableStableSectors() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var format = TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      XCTAssertTrue(format.formatBlank())
      let power = TRFSJournalPowerCutMedia(base: media)
      var committer = TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
      XCTAssertEqual(committer.recover(), .selected(format.anchor!))

      let bytes = sectorBytes(41)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertNotNil(committer.appendSector($0)) }
      power.cutAfterFlush = 1
      XCTAssertFalse(committer.commit(head: reference(to: bytes, sector: 2)))

      // The data may have reached stable storage, but the old anchor is still
      // the only committed state and the next transaction starts at sector 2.
      XCTAssertEqual(media.stable[2], bytes)
      let rebooted = media.reboot()
      var recovered = TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = recovered.recover() else {
        return XCTFail("cut volume did not recover")
      }
      XCTAssertEqual(anchor.generation, 1)
      XCTAssertEqual(anchor.firstUnused, 2)
      XCTAssertTrue(recovered.beginTransaction())
      sectorBytes(42).withUnsafeBytes { XCTAssertEqual(recovered.appendSector($0), 2) }
    }
  }

  func testUncertainDurableWriteFencesWriterEvenWhenNewAnchorReachedMedia() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      media.durableWritesThenFails = true
      var committer = TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
      // Formatting would itself be uncertain, so install a well-formed initial
      // anchor directly as the pre-existing stable state of this test volume.
      media.stable[1] = encodedAnchor(
        TRFSJournalAnchor(generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty))
      XCTAssertEqual(committer.recover(), .selected(TRFSJournalAnchor(
        generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty)))

      let bytes = sectorBytes(51)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertNotNil(committer.appendSector($0)) }
      XCTAssertFalse(committer.commit(head: reference(to: bytes, sector: 2)))
      XCTAssertTrue(committer.fenced)
      XCTAssertFalse(committer.beginTransaction())
      XCTAssertEqual(committer.lastFailure, .fenced)

      let rebooted = media.reboot()
      var recovered = TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = recovered.recover() else {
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
      bytes.withUnsafeBytes { XCTAssertNotNil(committer.appendSector($0)) }
      XCTAssertTrue(committer.commit(head: reference(to: bytes, sector: 2)))
      XCTAssertEqual(committer.anchor?.generation, 2)

      // Keep only a prefix of the new anchor, as a non-atomic device may.
      var torn = media.stable[0]
      for i in 512..<4096 { torn[i] = 0 }
      media.stable[0] = torn
      var recovered = TRFSJournalCommitter(media: media.reboot(), scratch: scratch, mount: 2)!
      guard case .selected(let anchor) = recovered.recover() else {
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
      sectorBytes(71).withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 2) }
      committer.abandonTransaction()
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(72).withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 2) }
      XCTAssertTrue(committer.commit(head: reference(to: sectorBytes(72), sector: 2)))
      XCTAssertEqual(committer.sectors.highWater, 3)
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
        var format = TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
        XCTAssertTrue(format.formatBlank())
        let power = TRFSJournalPowerCutMedia(base: media)
        var committer = TRFSJournalCommitter(media: power, scratch: scratch, mount: 1)!
        XCTAssertEqual(committer.recover(), .selected(format.anchor!))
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
        one.withUnsafeBytes { _ = committer.appendSector($0) }
        two.withUnsafeBytes { _ = committer.appendSector($0) }
        _ = committer.commit(head: reference(to: two, sector: 3))

        let rebooted = media.reboot()
        var recovered = TRFSJournalCommitter(media: rebooted, scratch: scratch, mount: 2)!
        guard case .selected(let anchor) = recovered.recover() else {
          return XCTFail("cut \(cut) made the volume unmountable")
        }
        if anchor.generation == 1 {
          XCTAssertEqual(anchor.firstUnused, 2, "cut \(cut) exposed part of the transaction")
        } else {
          XCTAssertEqual(anchor.generation, 2, "cut \(cut) recovered an impossible generation")
          XCTAssertEqual(anchor.firstUnused, 4, "cut \(cut) exposed a partial high-water mark")
          XCTAssertEqual(media.stable[2], one)
          XCTAssertEqual(media.stable[3], two)
        }
      }
    }
  }
}
