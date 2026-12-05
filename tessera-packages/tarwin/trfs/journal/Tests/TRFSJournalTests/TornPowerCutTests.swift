import XCTest
@testable import TRFSJournal

/// Power loss inside the publication anchor write itself. TRFS makes no
/// 4 KiB atomicity assumption: a partially written anchor is torn and ignored,
/// while the complete-write edge case is an uncertain successful publication.
final class TRFSJournalTornPowerCutTests: XCTestCase {
  private func formattedPowerMedia(
    _ media: MemoryMedia,
    scratch: UnsafeMutableRawBufferPointer,
    tearScratch: UnsafeMutableRawBufferPointer,
    tornBytes: Int
  ) -> (TRFSJournalPowerCutMedia<MemoryMedia>, TRFSJournalCommitter<TRFSJournalPowerCutMedia<MemoryMedia>>) {
    var format = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 21)!
    XCTAssertTrue(unsafe format.formatBlank())
    let power = unsafe TRFSJournalPowerCutMedia(base: media, tearScratch: tearScratch)
    power.tornBytes = tornBytes
    var committer = unsafe TRFSJournalCommitter(media: power, scratch: scratch, mount: 21)!
    XCTAssertEqual(unsafe committer.recover(), .selected(format.anchor!))
    return (power, committer)
  }

  func testTornDurableAnchorWriteIsIgnoredAndRecoversTheOldGeneration() {
    withScratch { scratch in
      withScratch { tearScratch in
        let media = MemoryMedia(sectors: 8)
        var (power, committer) = formattedPowerMedia(
          media, scratch: scratch, tearScratch: tearScratch, tornBytes: 512)
        power.tearDurableWrite = 1

        let bytes = sectorBytes(121)
        XCTAssertTrue(committer.beginTransaction())
        bytes.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
        XCTAssertFalse(unsafe committer.commit(head: reference(to: bytes, sector: 2)))
        XCTAssertTrue(committer.fenced)

        // The durable-write model holds a composite of new prefix and prior
        // zeros. That is a checksum-invalid torn publication, not a valid
        // partial state and never a reason to fail the whole mount.
        XCTAssertEqual(media.stable[0][8], 2)  // generation field of the new prefix
        var recovered = unsafe TRFSJournalCommitter(
          media: media.reboot(), scratch: scratch, mount: 22)!
        guard case .selected(let anchor) = unsafe recovered.recover() else {
          return XCTFail("torn durable anchor made the volume unmountable")
        }
        XCTAssertEqual(anchor.generation, 1)
        XCTAssertEqual(anchor.firstUnused, 2)
        XCTAssertTrue(recovered.beginTransaction())
        sectorBytes(122).withUnsafeBytes { XCTAssertEqual(unsafe recovered.appendSector($0), 2) }
      }
    }
  }

  func testCompleteTornWriteEdgeIsAnUncertainSuccessfulPublication() {
    withScratch { scratch in
      withScratch { tearScratch in
        let media = MemoryMedia(sectors: 8)
        var (power, committer) = formattedPowerMedia(
          media, scratch: scratch, tearScratch: tearScratch, tornBytes: 4096)
        power.tearDurableWrite = 1

        let bytes = sectorBytes(123)
        XCTAssertTrue(committer.beginTransaction())
        bytes.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
        XCTAssertFalse(unsafe committer.commit(head: reference(to: bytes, sector: 2)))
        XCTAssertTrue(committer.fenced)

        // Every byte reached stable storage even though the answer was lost
        // with the machine. Recovery therefore sees the whole new generation;
        // the fence is what prevented the uncertain writer from continuing in
        // the old in-memory state.
        var recovered = unsafe TRFSJournalCommitter(
          media: media.reboot(), scratch: scratch, mount: 22)!
        guard case .selected(let anchor) = unsafe recovered.recover() else {
          return XCTFail("complete uncertain anchor did not recover")
        }
        XCTAssertEqual(anchor.generation, 2)
        XCTAssertEqual(anchor.firstUnused, 3)
        XCTAssertEqual(media.stable[2], bytes)
      }
    }
  }

  func testZeroByteTornWriteEdgeLeavesThePriorAnchorBytes() {
    withScratch { scratch in
      withScratch { tearScratch in
        let media = MemoryMedia(sectors: 8)
        var (power, committer) = formattedPowerMedia(
          media, scratch: scratch, tearScratch: tearScratch, tornBytes: 0)
        power.tearDurableWrite = 1

        let bytes = sectorBytes(124)
        XCTAssertTrue(committer.beginTransaction())
        bytes.withUnsafeBytes { XCTAssertEqual(unsafe committer.appendSector($0), 2) }
        XCTAssertFalse(unsafe committer.commit(head: reference(to: bytes, sector: 2)))

        var recovered = unsafe TRFSJournalCommitter(
          media: media.reboot(), scratch: scratch, mount: 22)!
        guard case .selected(let anchor) = unsafe recovered.recover() else {
          return XCTFail("zero-byte torn anchor made the volume unmountable")
        }
        XCTAssertEqual(anchor.generation, 1)
        XCTAssertEqual(anchor.firstUnused, 2)
        XCTAssertTrue(media.stable[0].allSatisfy { $0 == 0 })
      }
    }
  }
}
