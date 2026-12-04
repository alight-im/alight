import XCTest
@testable import TRFSJournal

final class TRFSJournalScaleBenchmarkTests: XCTestCase {
  func testRecoveryReadsOnlyTheTwoAnchorsAsVolumeAndHistoryGrow() {
    func volume(sectors: Int, highWater: UInt64) -> MemoryMedia {
      let media = MemoryMedia(sectors: sectors)
      let head = reference(to: sectorBytes(9), sector: 2)
      media.stable[1] = encodedAnchor(
        TRFSJournalAnchor(
          generation: 1, firstUnused: highWater, volumeSectors: UInt64(sectors), head: head))
      return media
    }

    withScratch { scratch in
      let small = volume(sectors: 8, highWater: 4)
      XCTAssertEqual(TRFSJournalAnchors.recover(media: small, scratch: scratch), .selected(
        TRFSJournalAnchor(
          generation: 1, firstUnused: 4, volumeSectors: 8,
          head: reference(to: sectorBytes(9), sector: 2))))
      let large = volume(sectors: 4096, highWater: 4000)
      XCTAssertEqual(TRFSJournalAnchors.recover(media: large, scratch: scratch), .selected(
        TRFSJournalAnchor(
          generation: 1, firstUnused: 4000, volumeSectors: 4096,
          head: reference(to: sectorBytes(9), sector: 2))))
      XCTAssertEqual(small.readCount, 2)
      XCTAssertEqual(large.readCount, small.readCount)
      print("TRFS journal recovery sector reads: small \(small.readCount), large \(large.readCount)")
    }
  }

  func testCommittedSectorAdmissionCostDoesNotGrowWithHistory() {
    func measure(highWater: UInt64) -> UInt64 {
      var sectors = TRFSJournalCommittedSectors(volumeSectors: 1_000_000, highWater: highWater)!
      let start = ContinuousClock.now
      var admitted = 0
      for _ in 0..<100_000 {
        XCTAssertTrue(sectors.beginTransaction())
        if sectors.allocateAppend() != nil { admitted += 1 }
        sectors.abandonTransaction()
      }
      let elapsed = ContinuousClock.now - start
      print(
        "TRFS committed-sector admission at high-water \(highWater): "
          + "\(elapsed) for \(admitted) transactions")
      XCTAssertEqual(admitted, 100_000)
      let nanoseconds = elapsed.components.seconds * 1_000_000_000
        + elapsed.components.attoseconds / 1_000_000_000
      return UInt64(nanoseconds)
    }

    let early = measure(highWater: 2)
    let late = measure(highWater: 999_000)
    print("TRFS committed-sector admission nanoseconds: early \(early), late \(late)")
    // The algorithm is branch-only and performs no scan. The loose bound is a
    // regression tripwire on a shared host, not a machine performance contract.
    XCTAssertLessThan(late, early * 20 + 10_000_000)
  }
}
