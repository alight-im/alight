import Tarboot
import XCTest

final class ELFAdmissionEvidenceTests: XCTestCase {
  private func refusal(
    _ bytes: [UInt8], machine: UInt16 = ElfMachine.x64, finalized: Bool = false,
    entry: Bool = true, records: Bool = false
  ) -> ELFInspectionRefusal? {
    bytes.withUnsafeBytes {
      inspectELFRefusal(
        $0, target: machine, addressLimit: 0x10000,
        finalized: finalized, requiresEntry: entry, requiresLoaderRecords: records)
    }
  }

  func testExactEvidenceIsAbsentOnlyForAStructurallyAdmittedSignedImage() {
    let image = ImageFixture(ElfMachine.x64, finalizer: false)
    XCTAssertNil(refusal(image.bytes))
    var exact: ELFInspectionRefusal?
    let inspected = image.bytes.withUnsafeBytes {
      inspectELFAdmission(
        $0, target: ElfMachine.x64, addressLimit: 0x10000,
        finalized: false, requiresEntry: true, refusal: &exact)
    }
    XCTAssertNotNil(inspected)
    XCTAssertNil(exact)
  }

  func testContainerAndHeaderDamageNameTheirExactBoundary() {
    XCTAssertEqual(refusal([]), .malformedSnapshot)

    var padded = ImageFixture(ElfMachine.x64, finalizer: false)
    padded.bytes[9] = 1
    XCTAssertEqual(refusal(padded.bytes), .nonzeroIdentificationPadding(index: 9))

    let wrongTarget = ImageFixture(ElfMachine.x64, finalizer: false)
    XCTAssertEqual(refusal(wrongTarget.bytes, machine: ElfMachine.aarch64), .invalidImageHeader)

    var dynamic = ImageFixture(ElfMachine.x64, finalizer: false)
    dynamic.put(2, at: 64, width: 4)
    XCTAssertEqual(refusal(dynamic.bytes), .forbiddenProgramHeader(kind: 2))
  }

  func testLoadAndEntryFailuresAreNotCollapsedIntoBadELF() {
    var unaligned = ImageFixture(ElfMachine.x64, finalizer: false)
    unaligned.put(3, at: 112, width: 8)
    XCTAssertEqual(refusal(unaligned.bytes), .invalidLoadSegment)

    var noEntry = ImageFixture(ElfMachine.x64, finalizer: false)
    noEntry.put(0, at: 24, width: 8)
    XCTAssertEqual(refusal(noEntry.bytes), .entryOutsideExecutableImage)
    XCTAssertNil(refusal(noEntry.bytes, entry: false))
  }

  func testNoteDamageAndRequiredNoteAbsenceHaveDistinctEvidence() {
    let noteStart = Int(imagePage(ElfMachine.x64))

    var badHeader = ImageFixture(ElfMachine.x64, finalizer: false)
    badHeader.put(0x1000, at: 136, width: 8)
    XCTAssertEqual(refusal(badHeader.bytes), .invalidNoteProgramHeader)

    var badRecord = ImageFixture(ElfMachine.x64, finalizer: false)
    badRecord.put(9, at: noteStart, width: 4)
    XCTAssertEqual(refusal(badRecord.bytes), .malformedTesseraNote)

    // Entitlements are kind 3, after the build-ID and signature records.
    var noEntitlements = ImageFixture(ElfMachine.x64, finalizer: false)
    noEntitlements.bytes[noteStart + 52 + 24 + 12] = 88
    XCTAssertEqual(refusal(noEntitlements.bytes), .missingRequiredNote(.entitlements))

    var noBuildID = ImageFixture(ElfMachine.x64, finalizer: false)
    noBuildID.bytes[noteStart + 12] = 88
    XCTAssertEqual(refusal(noBuildID.bytes), .missingRequiredNote(.buildID))
  }

  func testFinalizerSignatureAndLoaderRecordEvidenceIsExact() {
    let unfinished = ImageFixture(ElfMachine.x64, finalizer: false)
    XCTAssertEqual(refusal(unfinished.bytes, finalized: true), .missingFinalizer)

    let finished = ImageFixture(ElfMachine.x64, finalizer: true)
    XCTAssertEqual(refusal(finished.bytes), .unexpectedFinalizer)
    XCTAssertNil(refusal(finished.bytes, finalized: true))

    XCTAssertEqual(refusal(unfinished.bytes, records: true), .missingLoaderRecords)

    // Removing only the signature record leaves a structurally valid Tessera
    // image; signed-image admission then fails at the signature boundary.
    var unsigned = unfinished
    let noteStart = Int(imagePage(ElfMachine.x64))
    unsigned.bytes.removeSubrange((noteStart + 52)..<(noteStart + 76))
    unsigned.put(148, at: 152, width: 8)
    XCTAssertEqual(refusal(unsigned.bytes), .missingSignature)
  }

  func testSectionInventoryDamageIsExactAfterStructuralInspection() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    image.addSections()
    image.put(1, at: 1160, width: 8)
    XCTAssertEqual(refusal(image.bytes, records: true), .invalidSectionInventory)
  }

  func testExactEvidenceSurvivesAHundredfoldUnknownNotePrefix() {
    var image = ImageFixture(ElfMachine.x64, finalizer: false)
    let noteStart = Int(imagePage(ElfMachine.x64))
    var prefix: [UInt8] = []
    for index in 0..<256 {
      prefix += [2, 0, 0, 0, 0, 0, 0, 0, UInt8(index & 0xfe) + 1, 0, 0, 0]
      prefix += Array("X\0\0\0".utf8)
    }
    image.bytes.insert(contentsOf: prefix, at: noteStart)
    image.put(UInt64(noteStart + prefix.count), at: 128, width: 8)
    XCTAssertEqual(prefix.count, 4096)
    XCTAssertNil(refusal(image.bytes))
    XCTAssertNotNil(image.inspect(ElfMachine.x64))
  }

  func testOptionalInspectionAndExactEvidenceAgreeAcrossSystematicDamage() {
    let image = ImageFixture(ElfMachine.x64, finalizer: false)
    for offset in stride(from: 0, to: image.bytes.count, by: 97) {
      var damaged = image
      damaged.bytes[offset] ^= 0x40
      let pair = damaged.bytes.withUnsafeBytes {
        (
          inspectELF(
            $0, target: ElfMachine.x64, addressLimit: 0x10000,
            finalized: false, requiresEntry: true),
          inspectELFRefusal(
            $0, target: ElfMachine.x64, addressLimit: 0x10000,
            finalized: false, requiresEntry: true)
        )
      }
      XCTAssertEqual(pair.0 == nil, pair.1 != nil, "offset \(offset)")
    }
  }
}
