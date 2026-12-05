import XCTest
@testable import TRFSJournal

/// A media failure may write part of the caller's buffer before reporting
/// failure. Authenticated reads must scrub that partial prefix too.
private final class PartiallyFailingReadMedia: TRFSJournalMedia {
  let base: MemoryMedia
  var fillBytes = 129
  var fillValue: UInt8 = 0x55

  init(base: MemoryMedia) {
    self.base = base
  }

  var sectors: UInt64 { base.sectors }

  // Invariant: `bytes` addresses writable memory for its whole count.
  @unsafe func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    for i in 0..<min(fillBytes, bytes.count) { unsafe bytes[i] = fillValue }
    return false
  }

  // Invariant: `bytes` addresses readable memory for its whole count.
  @unsafe func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    unsafe base.writeSector(sector, from: bytes)
  }

  func flush() -> Bool { base.flush() }

  @discardableResult
  func discard(_ first: UInt64, count: UInt64) -> Bool {
    base.discard(first, count: count)
  }
}

final class TRFSJournalAuthenticatedReadTests: XCTestCase {
  func testAuthenticatedReadReturnsExactlyTheNamedSector() {
    let media = MemoryMedia(sectors: 8)
    let bytes = sectorBytes(101)
    media.stable[2] = bytes
    let reference = reference(to: bytes, sector: 2)
    var outputBytes = Array(repeating: UInt8(0xaa), count: 4096)

    outputBytes.withUnsafeMutableBytes { output in
      XCTAssertTrue(unsafe TRFSJournalAuthenticatedRead.read(
        reference, media: media, before: 3, into: output))
    }
    XCTAssertEqual(outputBytes, bytes)
  }

  func testCorruptSectorFailsAndDisclosesNoPrefix() {
    let media = MemoryMedia(sectors: 8)
    var bytes = sectorBytes(102)
    let reference = reference(to: bytes, sector: 2)
    bytes[17] ^= 1
    media.stable[2] = bytes
    var outputBytes = Array(repeating: UInt8(0xaa), count: 4096)

    outputBytes.withUnsafeMutableBytes { output in
      XCTAssertFalse(unsafe TRFSJournalAuthenticatedRead.read(
        reference, media: media, before: 3, into: output))
    }
    XCTAssertEqual(outputBytes, Array(repeating: UInt8(0), count: 4096))
  }

  func testMediaFailureThatPartiallyFilledOutputDisclosesNoPrefix() {
    let media = MemoryMedia(sectors: 8)
    let bytes = sectorBytes(103)
    media.stable[2] = bytes
    let partial = PartiallyFailingReadMedia(base: media)
    let reference = reference(to: bytes, sector: 2)
    var outputBytes = Array(repeating: UInt8(0xaa), count: 4096)

    outputBytes.withUnsafeMutableBytes { output in
      XCTAssertFalse(unsafe TRFSJournalAuthenticatedRead.read(
        reference, media: partial, before: 3, into: output))
    }
    XCTAssertEqual(outputBytes, Array(repeating: UInt8(0), count: 4096))
  }

  func testBackwardBoundAndEmptyReferenceArePartOfAuthenticatedAdmission() {
    let media = MemoryMedia(sectors: 8)
    let bytes = sectorBytes(104)
    media.stable[2] = bytes
    let reference = reference(to: bytes, sector: 2)
    var outputBytes = Array(repeating: UInt8(0xaa), count: 4096)

    outputBytes.withUnsafeMutableBytes { output in
      XCTAssertFalse(unsafe TRFSJournalAuthenticatedRead.read(
        reference, media: media, before: 2, into: output))
      XCTAssertFalse(unsafe TRFSJournalAuthenticatedRead.read(
        .empty, media: media, before: 8, into: output))
    }
    XCTAssertEqual(outputBytes, Array(repeating: UInt8(0), count: 4096))
    XCTAssertEqual(media.readCount, 0)
  }

  func testHeadReadAuthenticatesWithoutRequiringAContainingRecordBound() {
    let media = MemoryMedia(sectors: 8)
    let bytes = sectorBytes(105)
    media.stable[2] = bytes
    let reference = reference(to: bytes, sector: 2)
    var outputBytes = Array(repeating: UInt8(0), count: 4096)

    outputBytes.withUnsafeMutableBytes { output in
      XCTAssertTrue(unsafe TRFSJournalAuthenticatedRead.readHead(
        reference, media: media, into: output))
    }
    XCTAssertEqual(outputBytes, bytes)
  }
}
