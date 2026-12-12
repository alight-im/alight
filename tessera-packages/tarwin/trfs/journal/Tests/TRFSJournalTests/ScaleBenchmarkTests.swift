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
      XCTAssertEqual(unsafe TRFSJournalAnchors.recover(media: small, scratch: scratch), .selected(
        TRFSJournalAnchor(
          generation: 1, firstUnused: 4, volumeSectors: 8,
          head: reference(to: sectorBytes(9), sector: 2))))
      let large = volume(sectors: 4096, highWater: 4000)
      XCTAssertEqual(unsafe TRFSJournalAnchors.recover(media: large, scratch: scratch), .selected(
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

  func testReservationCostDoesNotGrowWithExtentOrHistory() {
    func measure(extent: UInt64, highWater: UInt64) -> UInt64 {
      var sectors = TRFSJournalCommittedSectors(
        volumeSectors: 20_000_000, highWater: highWater)!
      var admitted = 0
      let start = ContinuousClock.now
      for _ in 0..<100_000 {
        guard sectors.beginTransaction() else {
          XCTFail("reservation benchmark could not begin a transaction")
          return UInt64.max
        }
        if sectors.allocateExtent(sectors: extent, mount: 1) != nil { admitted += 1 }
        sectors.abandonTransaction()
      }
      let elapsed = ContinuousClock.now - start
      print(
        "TRFS reservation admission at extent \(extent), high-water \(highWater): "
          + "\(elapsed) for \(admitted) transactions")
      XCTAssertEqual(admitted, 100_000)
      return UInt64(
        elapsed.components.seconds * 1_000_000_000
          + elapsed.components.attoseconds / 1_000_000_000)
    }

    let small = measure(extent: 1, highWater: 2)
    let large = measure(extent: 100_000, highWater: 15_000_000)
    print("TRFS reservation admission nanoseconds: small \(small), large \(large)")
    XCTAssertLessThan(large, small * 20 + 10_000_000)
  }

  func testReservedExtentOpenCostDoesNotGrowWithExtentOrHistory() {
    func measure(extent: UInt64, highWater: UInt64) -> UInt64 {
      let sectors = TRFSJournalCommittedSectors(
        volumeSectors: 20_000_000, highWater: highWater)!
      var opened = 0
      let start = ContinuousClock.now
      for _ in 0..<100_000 {
        if sectors.openReservedExtent(
          first: 2, sectors: extent, mount: 1, recordedInHead: { _, _ in true }) != nil
        {
          opened += 1
        }
      }
      let elapsed = ContinuousClock.now - start
      print(
        "TRFS reserved-extent open at extent \(extent), high-water \(highWater): "
          + "\(elapsed) for \(opened) openings")
      XCTAssertEqual(opened, 100_000)
      return UInt64(
        elapsed.components.seconds * 1_000_000_000
          + elapsed.components.attoseconds / 1_000_000_000)
    }

    let small = measure(extent: 1, highWater: 3)
    let large = measure(extent: 100_000, highWater: 15_000_000)
    print("TRFS reserved-extent open nanoseconds: small \(small), large \(large)")
    XCTAssertLessThan(large, small * 20 + 10_000_000)
  }

  func testReservedExtentDiscardAdmissionCostDoesNotGrowWithExtentOrHistory() {
    func measure(extent: UInt64, highWater: UInt64) -> UInt64 {
      let sectors = TRFSJournalCommittedSectors(
        volumeSectors: 20_000_000, highWater: highWater)!
      let lease = TRFSJournalExtentLease(first: 2, sectors: extent, mount: 1)
      var admitted = 0
      let start = ContinuousClock.now
      for _ in 0..<100_000 {
        if sectors.admitsReservedDiscard(lease, mount: 1) { admitted += 1 }
      }
      let elapsed = ContinuousClock.now - start
      print(
        "TRFS reserved-extent discard admission at extent \(extent), high-water \(highWater): "
          + "\(elapsed) for \(admitted) admissions")
      XCTAssertEqual(admitted, 100_000)
      return UInt64(
        elapsed.components.seconds * 1_000_000_000
          + elapsed.components.attoseconds / 1_000_000_000)
    }

    let small = measure(extent: 1, highWater: 3)
    let large = measure(extent: 100_000, highWater: 15_000_000)
    print("TRFS reserved-extent discard admission nanoseconds: small \(small), large \(large)")
    XCTAssertLessThan(large, small * 20 + 10_000_000)
  }

  func testReservedSlotIOCostDoesNotGrowWithExtentOrHistory() {
    func measure(extent: UInt64, history: UInt64) -> UInt64 {
      let volumeSectors = UInt64(20_000_000)
      let highWater = 2 + extent + history
      let media = SparseMedia(sectors: volumeSectors)
      media.stored[1] = encodedAnchor(
        TRFSJournalAnchor(
          generation: 1, firstUnused: highWater, volumeSectors: volumeSectors, head: .empty))
      let lease = TRFSJournalExtentLease(first: 2, sectors: extent, mount: 1)
      let written = sectorBytes(107)
      var readback = Array(repeating: UInt8(0), count: 4096)

      return withScratch { scratch in
        var committer = unsafe TRFSJournalCommitter(media: media, scratch: scratch, mount: 1)!
        guard case .selected = unsafe committer.recover() else {
          XCTFail("sparse recovered volume fixture did not mount")
          return UInt64.max
        }
        let iterations = UInt64(2_000)
        var ioFailed = false
        let start = ContinuousClock.now
        for iteration in 0..<iterations {
          // Slot positions are arithmetic in the slot number. Choosing them
          // modulo the extent exercises positions across the extent without
          // making the benchmark itself scan the extent.
          let slot = (iteration &* 65_537) % extent
          let sector = lease.first + slot
          written.withUnsafeBytes { input in
            if unsafe committer.writeReservedSector(sector, lease: lease, from: input) == false {
              ioFailed = true
            }
          }
          if ioFailed { break }
          readback.withUnsafeMutableBytes { output in
            if unsafe committer.readReservedSector(sector, lease: lease, into: output) == false {
              ioFailed = true
            }
          }
          if ioFailed { break }
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertFalse(ioFailed)
        XCTAssertEqual(readback, written)
        print(
          "TRFS reserved slot I/O at extent \(extent), history \(history): "
            + "\(elapsed) for \(iterations) round trips")
        return UInt64(
          elapsed.components.seconds * 1_000_000_000
            + elapsed.components.attoseconds / 1_000_000_000)
      }
    }

    let small = measure(extent: 1, history: 0)
    let large = measure(extent: 100_000, history: 5_000_000)
    print("TRFS reserved slot I/O nanoseconds: small \(small), large \(large)")
    XCTAssertLessThan(large, small * 20 + 20_000_000)
  }
}
