import XCTest
@testable import TRFSJournal

final class TRFSJournalAnchorTests: XCTestCase {
  func testReferenceCanAuthenticateExactlyOneSector() {
    let bytes = sectorBytes(5)
    bytes.withUnsafeBytes { input in
      XCTAssertEqual(
        TRFSJournalReference(sector: 2, plaintext: input),
        reference(to: bytes, sector: 2))
      XCTAssertNil(TRFSJournalReference(
        sector: 2,
        plaintext: UnsafeRawBufferPointer(rebasing: input[..<4095])))
    }
  }

  func testAnchorRoundTripAndTornWriteClassification() {
    let head = reference(to: sectorBytes(7), sector: 2)
    let anchor = TRFSJournalAnchor(
      generation: 3, firstUnused: 4, volumeSectors: 8, head: head)
    let bytes = encodedAnchor(anchor)
    XCTAssertEqual(decoded(bytes, slot: 1, volumeSectors: 8), .valid(anchor))

    var torn = bytes
    torn[100] ^= 1
    XCTAssertEqual(decoded(torn, slot: 1, volumeSectors: 8), .torn)

    var malformed = bytes
    malformed[72] = 1
    rehash(&malformed)
    XCTAssertEqual(decoded(malformed, slot: 1, volumeSectors: 8), .malformed)
  }

  func testGenerationOneIsExactlyTheFormattedEmptyAnchor() {
    func generationOneBytes(firstUnused: UInt64, head: TRFSJournalReference) -> [UInt8] {
      var bytes = encodedAnchor(TRFSJournalAnchor(
        generation: 3, firstUnused: firstUnused, volumeSectors: 8, head: head))
      putJournalWord(1, into: &bytes, at: 8)
      rehash(&bytes)
      return bytes
    }

    let head = reference(to: sectorBytes(7), sector: 2)
    XCTAssertEqual(
      decoded(generationOneBytes(firstUnused: 3, head: head), slot: 1, volumeSectors: 8),
      .malformed)
    XCTAssertEqual(
      decoded(generationOneBytes(firstUnused: 3, head: .empty), slot: 1, volumeSectors: 8),
      .malformed)

    let media = MemoryMedia(sectors: 8)
    media.stable[1] = generationOneBytes(firstUnused: 3, head: head)
    withScratch { scratch in
      XCTAssertEqual(unsafe TRFSJournalAnchors.recover(media: media, scratch: scratch), .malformed)
    }

    let withHead = TRFSJournalAnchor(
      generation: 1, firstUnused: 3, volumeSectors: 8, head: head)
    var output = Array(repeating: UInt8(0xaa), count: 4096)
    output.withUnsafeMutableBytes { bytes in
      XCTAssertFalse(unsafe TRFSJournalAnchors.encode(withHead, into: bytes))
    }
    XCTAssertEqual(output, Array(repeating: UInt8(0xaa), count: 4096))

    let formatted = TRFSJournalAnchor(
      generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty)
    XCTAssertEqual(
      decoded(encodedAnchor(formatted), slot: 1, volumeSectors: 8), .valid(formatted))
    let formattedMedia = MemoryMedia(sectors: 8)
    formattedMedia.stable[1] = encodedAnchor(formatted)
    withScratch { scratch in
      XCTAssertEqual(
        unsafe TRFSJournalAnchors.recover(media: formattedMedia, scratch: scratch),
        .selected(formatted))
    }
  }

  func testChecksumValidMalformedAnchorFailsRecoveryEvenWhenOtherAnchorIsValid() {
    let media = MemoryMedia(sectors: 8)
    let older = TRFSJournalAnchor(
      generation: 1, firstUnused: 2, volumeSectors: 8, head: .empty)
    media.stable[1] = encodedAnchor(older)
    var malformed = encodedAnchor(
      TRFSJournalAnchor(generation: 2, firstUnused: 3, volumeSectors: 8, head: .empty))
    malformed[8] = 0  // generation zero is outside the format, with a valid checksum
    malformed[9] = 0
    rehash(&malformed)
    media.stable[0] = malformed

    withScratch { scratch in
      XCTAssertEqual(
        unsafe TRFSJournalAnchors.recover(media: media, scratch: scratch), .malformed)
    }
  }

  func testRecoverySelectsNewestValidGenerationAndIgnoresTornAnchor() {
    let media = MemoryMedia(sectors: 8)
    let oldHead = reference(to: sectorBytes(1), sector: 2)
    let newHead = reference(to: sectorBytes(2), sector: 3)
    let older = TRFSJournalAnchor(
      generation: 2, firstUnused: 3, volumeSectors: 8, head: oldHead)
    let newer = TRFSJournalAnchor(
      generation: 3, firstUnused: 4, volumeSectors: 8, head: newHead)
    media.stable[0] = encodedAnchor(older)
    media.stable[1] = encodedAnchor(newer)

    withScratch { scratch in
      XCTAssertEqual(
        unsafe TRFSJournalAnchors.recover(media: media, scratch: scratch), .selected(newer))
    }

    var tornNewer = media.stable[1]
    tornNewer[512] ^= 1
    media.stable[1] = tornNewer
    withScratch { scratch in
      XCTAssertEqual(
        unsafe TRFSJournalAnchors.recover(media: media, scratch: scratch), .selected(older))
    }
  }

  func testRecoveryRejectsBackwardHighWaterAcrossValidAnchors() {
    let media = MemoryMedia(sectors: 16)
    let head = reference(to: sectorBytes(3), sector: 2)
    media.stable[1] = encodedAnchor(
      TRFSJournalAnchor(generation: 3, firstUnused: 12, volumeSectors: 16, head: head))
    media.stable[0] = encodedAnchor(
      TRFSJournalAnchor(generation: 2, firstUnused: 8, volumeSectors: 16, head: head))

    withScratch { scratch in
      XCTAssertEqual(
        unsafe TRFSJournalAnchors.recover(media: media, scratch: scratch), .malformed)
    }
  }

  func testHeadVerificationFailureIsDamageNeverAbsence() {
    let media = MemoryMedia(sectors: 8)
    let head = reference(to: sectorBytes(4), sector: 2)
    let anchor = TRFSJournalAnchor(
      generation: 3, firstUnused: 3, volumeSectors: 8, head: head)
    media.stable[1] = encodedAnchor(anchor)

    withScratch { scratch in
      XCTAssertEqual(
        unsafe TRFSJournalAnchors.recover(media: media, scratch: scratch) { _ in false },
        .headInvalid(anchor))
    }
  }

  func testIOFailureIsNotBlankOrTorn() {
    let media = MemoryMedia(sectors: 8)
    media.failReads = true
    withScratch { scratch in
      XCTAssertEqual(
        unsafe TRFSJournalAnchors.recover(media: media, scratch: scratch), .mediaFailure)
    }
  }

  func testSHA256KnownAnswer() {
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    let digest = unsafe TRFSJournalSHA256.hash(empty)
    var encoded = Array(repeating: UInt8(0), count: 32)
    encoded.withUnsafeMutableBytes { output in
      XCTAssertTrue(digest.encode(into: output))
    }
    XCTAssertEqual(encoded, [
      0xe3, 0xb0, 0xc4, 0x42, 0x98, 0xfc, 0x1c, 0x14,
      0x9a, 0xfb, 0xf4, 0xc8, 0x99, 0x6f, 0xb9, 0x24,
      0x27, 0xae, 0x41, 0xe4, 0x64, 0x9b, 0x93, 0x4c,
      0xa4, 0x95, 0x99, 0x1b, 0x78, 0x52, 0xb8, 0x55,
    ])
  }
}
