import XCTest
@testable import TRFSJournal

final class TRFSJournalMalformedAnchorTests: XCTestCase {
  func testChecksumValidAnchorShapeBoundariesFailClosed() {
    let goodHead = reference(to: sectorBytes(12), sector: 2)
    var valid = encodedAnchor(
      TRFSJournalAnchor(generation: 1, firstUnused: 3, volumeSectors: 8, head: goodHead))

    let mutations: [(inout [UInt8]) -> Void] = [
      { putJournalWord(0, into: &$0, at: 8) },
      { putJournalWord(2, into: &$0, at: 8) },
      { putJournalWord(1, into: &$0, at: 16) },
      { putJournalWord(9, into: &$0, at: 16) },
      { putJournalWord(9, into: &$0, at: 24) },
      { putJournalWord(1, into: &$0, at: 32) },
      { putJournalWord(3, into: &$0, at: 32) },
      { bytes in
        for i in 40..<72 { bytes[i] = 0 }
      },
    ]

    for mutate in mutations {
      var malformed = valid
      mutate(&malformed)
      rehash(&malformed)
      XCTAssertEqual(decoded(malformed, slot: 1, volumeSectors: 8), .malformed)
    }

    // The unmutated fixture is valid, proving the mutations rather than the
    // harness are what recovery rejects.
    rehash(&valid)
    XCTAssertEqual(
      decoded(valid, slot: 1, volumeSectors: 8),
      .valid(TRFSJournalAnchor(
        generation: 1, firstUnused: 3, volumeSectors: 8, head: goodHead)))
  }

  func testEncoderRefusesOutOfFormatAnchorsWithoutWriting() {
    let head = reference(to: sectorBytes(12), sector: 2)
    let invalid = TRFSJournalAnchor(
      generation: 1, firstUnused: 2, volumeSectors: 8,
      head: TRFSJournalReference(sector: 2, digest: head.digest))
    var bytes = Array(repeating: UInt8(0xaa), count: 4096)
    bytes.withUnsafeMutableBytes { output in
      XCTAssertFalse(unsafe TRFSJournalAnchors.encode(invalid, into: output))
    }
    XCTAssertEqual(bytes, Array(repeating: UInt8(0xaa), count: 4096))
  }
}
