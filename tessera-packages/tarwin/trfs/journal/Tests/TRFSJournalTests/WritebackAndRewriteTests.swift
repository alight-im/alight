import XCTest
@testable import TRFSJournal

final class TRFSJournalWritebackAndRewriteTests: XCTestCase {
  /// A mutable writer is bound to the mount incarnation and anchor generation,
  /// never merely to the immutable head digest. Republishing the same head as
  /// a fork creates a new generation, so the old writer's epoch dies even
  /// though the digest is byte-for-byte identical.
  func testMutationEpochDiesAcrossForkAndRemountEvenForTheSameHead() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = TRFSJournalCommitter(media: media, scratch: scratch, mount: 11)!
      XCTAssertTrue(committer.formatBlank())
      guard let generationOne = committer.mutationEpoch else {
        return XCTFail("formatted volume had no mutation epoch")
      }
      XCTAssertTrue(committer.admitsMutationEpoch(generationOne))

      let bytes = sectorBytes(111)
      XCTAssertTrue(committer.beginTransaction())
      bytes.withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 2) }
      let head = reference(to: bytes, sector: 2)
      XCTAssertTrue(committer.commit(head: head))
      guard let generationTwo = committer.mutationEpoch else {
        return XCTFail("committed volume had no mutation epoch")
      }
      XCTAssertFalse(committer.admitsMutationEpoch(generationOne))
      XCTAssertTrue(committer.admitsMutationEpoch(generationTwo))

      // A zero-append fork republishes the same head. Its digest is unchanged,
      // but generation 3 is a different writable-state epoch.
      XCTAssertTrue(committer.beginTransaction())
      XCTAssertTrue(committer.commit(head: head))
      XCTAssertEqual(committer.anchor?.generation, 3)
      XCTAssertFalse(committer.admitsMutationEpoch(generationTwo))

      var remounted = TRFSJournalCommitter(
        media: media.reboot(), scratch: scratch, mount: 12)!
      guard case .selected(let anchor) = remounted.recover() else {
        return XCTFail("forked volume did not recover")
      }
      XCTAssertEqual(anchor.generation, 3)
      XCTAssertFalse(remounted.admitsMutationEpoch(committer.mutationEpoch!))
      guard let remountedEpoch = remounted.mutationEpoch else {
        return XCTFail("remounted volume had no mutation epoch")
      }
      XCTAssertTrue(remounted.admitsMutationEpoch(remountedEpoch))
    }
  }

  func testFencingInvalidatesTheOrdinaryMutationEpoch() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      media.durableWritesThenFails = true
      media.stable[1] = encodedAnchor(
        TRFSJournalAnchor(generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty))
      var committer = TRFSJournalCommitter(media: media, scratch: scratch, mount: 13)!
      XCTAssertEqual(committer.recover(), .selected(TRFSJournalAnchor(
        generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty)))
      let epoch = committer.mutationEpoch!
      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(112).withUnsafeBytes { XCTAssertNotNil(committer.appendSector($0)) }
      XCTAssertFalse(committer.commit(head: reference(to: sectorBytes(112), sector: 2)))
      XCTAssertTrue(committer.fenced)
      XCTAssertFalse(committer.admitsMutationEpoch(epoch))
    }
  }

  /// Copy-on-write index nodes are the one object a transaction may revise in
  /// place: only a sector already in that transaction's contiguous append run,
  /// and only before the anchor that would commit it exists.
  func testTransactionRewriteIsInPlaceAndCannotReachCommittedOrFutureSectors() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var committer = TRFSJournalCommitter(media: media, scratch: scratch, mount: 14)!
      XCTAssertTrue(committer.formatBlank())
      let original = sectorBytes(113)
      let revised = sectorBytes(114)

      XCTAssertTrue(committer.beginTransaction())
      original.withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 2) }
      revised.withUnsafeBytes { input in
        XCTAssertTrue(committer.rewriteTransactionSector(2, from: input))
        XCTAssertFalse(committer.rewriteTransactionSector(3, from: input))
      }
      XCTAssertTrue(committer.commit(head: reference(to: revised, sector: 2)))
      XCTAssertEqual(media.events.filter { $0 == "write:2" }.count, 2)
      XCTAssertEqual(media.stable[2], revised)

      revised.withUnsafeBytes { input in
        XCTAssertFalse(committer.rewriteTransactionSector(2, from: input))
      }
      XCTAssertEqual(committer.lastFailure, .transactionInactive)
    }
  }

  func testUncertainRewriteAbandonsTheWholeTransactionBeforeTailReuse() {
    withScratch { scratch in
      let media = MemoryMedia(sectors: 8)
      var format = TRFSJournalCommitter(media: media, scratch: scratch, mount: 15)!
      XCTAssertTrue(format.formatBlank())
      let power = TRFSJournalPowerCutMedia(base: media)
      var committer = TRFSJournalCommitter(media: power, scratch: scratch, mount: 15)!
      XCTAssertEqual(committer.recover(), .selected(format.anchor!))

      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(115).withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 2) }
      power.failAfterWrite = 2
      sectorBytes(116).withUnsafeBytes { input in
        XCTAssertFalse(committer.rewriteTransactionSector(2, from: input))
      }
      XCTAssertFalse(committer.sectors.transactionActive)

      XCTAssertTrue(committer.beginTransaction())
      sectorBytes(117).withUnsafeBytes { XCTAssertEqual(committer.appendSector($0), 2) }
    }
  }
}
