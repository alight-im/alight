import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class HandleLifecycleWireEdgeTests: XCTestCase {
  private let object = HandleObjectIdentity(koid: 0x1122_3344_5566_7788, kind: 4)

  func testHandleCloseEvidenceOrderAndLastHandleEdge() {
    let missing = assessHandleCloseWire(.notCloseable)
    XCTAssertEqual(missing.outcome, .invalidHandle)
    XCTAssertEqual(missing.steps, [])
    XCTAssertNil(missing.identity)

    let ordinary = assessHandleCloseWire(.closeable(identity: object, lastHandle: false))
    XCTAssertEqual(ordinary.outcome, .ok)
    XCTAssertEqual(
      ordinary.steps,
      [.removePublication, .invalidateOperations, .releaseObjectReference])
    XCTAssertEqual(ordinary.identity, object)

    let last = assessHandleCloseWire(.closeable(identity: object, lastHandle: true))
    XCTAssertEqual(last.outcome, .ok)
    XCTAssertEqual(
      last.steps,
      [.removePublication, .invalidateOperations, .releaseObjectReference,
       .publishLastHandleClosed])
    XCTAssertEqual(last.identity, object)
  }

  func testHandleCloseManyZeroCountPerformsNoAccess() {
    let plan = assessHandleCloseManyWire(
      address: 1, count: 0, userRange: 0..<0, wordEvidence: [])
    XCTAssertEqual(plan.outcome, .success)
    XCTAssertEqual(plan.steps, [.validateCount])
    XCTAssertTrue(plan.closedEntries.isEmpty)
    XCTAssertNil(plan.copyFaultChunk)
  }

  func testHandleCloseManyCountAndSpanRefusalsPrecedeEveryClose() {
    let tooMany = assessHandleCloseManyWire(
      address: 0x1000, count: UInt64(UInt32.max) + 1,
      userRange: 0x1000..<0x2000, wordEvidence: [])
    XCTAssertEqual(tooMany.outcome, .refused(.invalidArgument))
    XCTAssertEqual(tooMany.steps, [.validateCount])

    for address: UInt64 in [0x1001, 0x0fff, 0x2000] {
      let plan = assessHandleCloseManyWire(
        address: address, count: 1, userRange: 0x1000..<0x2000,
        wordEvidence: [.closeable(identity: object, lastHandle: true)])
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateCount, .validateInputSpan])
      XCTAssertTrue(plan.closedEntries.isEmpty)
      XCTAssertTrue(plan.lastHandleIdentities.isEmpty)
    }
  }

  func testHandleCloseManyContinuesPastInvalidEntriesInListOrder() {
    let second = HandleObjectIdentity(koid: 99, kind: 7)
    let plan = assessHandleCloseManyWire(
      address: 0x1000, count: 4, userRange: 0x1000..<0x2000,
      wordEvidence: [
        .closeable(identity: object, lastHandle: false),
        .notCloseable,
        .closeable(identity: second, lastHandle: true),
        .notCloseable,
      ])
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(plan.invalidEntries, [1, 3])
    XCTAssertEqual(plan.closedEntries, [0, 2])
    XCTAssertEqual(plan.lastHandleIdentities, [second])
    XCTAssertEqual(
      plan.steps,
      [.validateCount, .validateInputSpan, .copyChunk(0),
       .closeEntry(0), .closeEntry(1), .closeEntry(2), .closeEntry(3)])
  }

  func testHandleCloseManyDuplicatedNameIsClosedThenObservedStale() {
    let plan = assessHandleCloseManyWire(
      address: 0x1000, count: 2, userRange: 0x1000..<0x2000,
      wordEvidence: [
        .closeable(identity: object, lastHandle: true),
        .notCloseable,
      ])
    XCTAssertEqual(plan.outcome, .refused(.invalidHandle))
    XCTAssertEqual(plan.closedEntries, [0])
    XCTAssertEqual(plan.invalidEntries, [1])
    XCTAssertEqual(plan.lastHandleIdentities, [object])
  }

  func testHandleCloseManyCopyFaultIsChunkExactAndStopsLaterChunks() {
    let surviving = HandleObjectIdentity(koid: 1, kind: 2)
    let hidden = HandleObjectIdentity(koid: 2, kind: 3)
    var words: [HandleCloseTableEvidence?] = [
      .closeable(identity: surviving, lastHandle: true),
      .notCloseable,
    ]
    while words.count < 8 { words.append(.notCloseable) }
    words.append(.closeable(identity: hidden, lastHandle: true))
    words.append(nil)

    let plan = assessHandleCloseManyWire(
      address: 0x1000, count: 10, userRange: 0x1000..<0x2000,
      wordEvidence: words)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.copyFaultChunk, 1)
    XCTAssertEqual(plan.closedEntries, [0])
    XCTAssertEqual(plan.lastHandleIdentities, [surviving])
    // Entry eight was non-nil logical memory but belonged to the failed
    // eight-word copy batch, so it was never interpreted as a close.
    XCTAssertFalse(plan.closedEntries.contains(8))
    XCTAssertEqual(plan.invalidEntries, (1..<8).map { UInt64($0) })
    XCTAssertFalse(plan.steps.contains(.closeEntry(8)))
  }

  func testHandleInfoOutputSpanPrecedesHandleResolution() {
    let invalidSpan = assessHandleInfoWire(
      address: 0x1fff, userRange: 0x1000..<0x2000,
      resolution: .missing, write: .fault)
    XCTAssertEqual(invalidSpan.outcome, .invalidArgument)
    XCTAssertEqual(invalidSpan.steps, [.validateOutputSpan])
    XCTAssertTrue(invalidSpan.record.isEmpty)

    let missing = assessHandleInfoWire(
      address: 0x1001, userRange: 0x1000..<0x2000,
      resolution: .missing, write: .written)
    XCTAssertEqual(missing.outcome, .invalidHandle)
    XCTAssertEqual(missing.steps, [.validateOutputSpan, .resolveHandle])
    XCTAssertTrue(missing.record.isEmpty)
  }

  func testHandleInfoRecordIsExactAndUnalignedOutputIsValid() {
    let evidence = HandleInfoEvidence(
      kind: 0x1234_5678, rights: 0x89ab_cdef_0123_4567,
      objectID: 0xfedc_ba98_7654_3210)
    let plan = assessHandleInfoWire(
      address: 0x1001, userRange: 0x1000..<0x2000,
      resolution: .found(evidence), write: .written)
    XCTAssertEqual(plan.outcome, .ok)
    XCTAssertEqual(
      plan.steps,
      [.validateOutputSpan, .resolveHandle, .serializeRecord, .writeRecord])
    XCTAssertEqual(plan.record.count, 32)
    XCTAssertEqual(Array(plan.record[0..<4]), [0x78, 0x56, 0x34, 0x12])
    XCTAssertEqual(Array(plan.record[4..<8]), [0, 0, 0, 0])
    XCTAssertEqual(Array(plan.record[8..<16]), [0x67, 0x45, 0x23, 0x01, 0xef, 0xcd, 0xab, 0x89])
    XCTAssertEqual(Array(plan.record[16..<24]), [0x10, 0x32, 0x54, 0x76, 0x98, 0xba, 0xdc, 0xfe])
    XCTAssertEqual(Array(plan.record[24..<32]), [UInt8](repeating: 0, count: 8))

    let writeFault = assessHandleInfoWire(
      address: 0x1001, userRange: 0x1000..<0x2000,
      resolution: .found(evidence), write: .fault)
    XCTAssertEqual(writeFault.outcome, .invalidArgument)
    XCTAssertTrue(writeFault.record.isEmpty)
  }

  func testHandleDerivationWireShapePrecedesSourceEvidence() {
    let table = HandleDerivationTableEvidence(
      unusedFreeSlotAvailable: true, closeableHandleCountAvailable: true,
      publishedName: 0x2000)
    let replaceSame = assessHandleDerivationWire(
      operation: .replace, name: 0x1000, rights: .max,
      source: .missing, table: table)
    XCTAssertEqual(replaceSame.outcome, .refused(.invalidArgument))
    XCTAssertEqual(replaceSame.steps, [.validateRights])

    let reserved = assessHandleDerivationWire(
      operation: .duplicate, name: 0x1000, rights: 0x1_0000_0000,
      source: .missing, table: table)
    XCTAssertEqual(reserved.outcome, .refused(.invalidArgument))
    XCTAssertEqual(reserved.steps, [.validateRights])
  }

  func testDuplicateAuthorityStorageAndBorrowedPermanentPreservation() {
    let table = HandleDerivationTableEvidence(
      unusedFreeSlotAvailable: true, closeableHandleCountAvailable: true,
      publishedName: 0xaaaa)
    let source = HandleDerivationSourceFacts(rights: 0b1011, borrowed: false, permanent: false)
    let same = assessHandleDerivationWire(
      operation: .duplicate, name: 0x1000, rights: .max,
      source: .present(source), table: table)
    XCTAssertEqual(same.outcome, .installed(name: 0xaaaa, rights: 0b1011))
    XCTAssertEqual(
      same.steps,
      [.validateRights, .resolveSource, .proveDerivationAuthority,
       .proveInstallationStorage, .mintDuplicate])

    let noDuplicateBit = HandleDerivationSourceFacts(rights: 0b1110, borrowed: false, permanent: false)
    let denied = assessHandleDerivationWire(
      operation: .duplicate, name: 0x1000, rights: 0,
      source: .present(noDuplicateBit), table: table)
    XCTAssertEqual(denied.outcome, .refused(.accessDenied))

    let amplified = assessHandleDerivationWire(
      operation: .duplicate, name: 0x1000, rights: 0b0100,
      source: .present(source), table: table)
    XCTAssertEqual(amplified.outcome, .refused(.accessDenied))

    let noSlot = HandleDerivationTableEvidence(
      unusedFreeSlotAvailable: false, closeableHandleCountAvailable: true,
      publishedName: 0xaaaa)
    XCTAssertEqual(
      assessHandleDerivationWire(
        operation: .duplicate, name: 0x1000, rights: 1,
        source: .present(source), table: noSlot).outcome,
      .refused(.tooManyHandles))

    let countFull = HandleDerivationTableEvidence(
      unusedFreeSlotAvailable: true, closeableHandleCountAvailable: false,
      publishedName: 0xaaaa)
    XCTAssertEqual(
      assessHandleDerivationWire(
        operation: .duplicate, name: 0x1000, rights: 1,
        source: .present(source), table: countFull).outcome,
      .refused(.tooManyHandles))

    let borrowedPermanent = HandleDerivationSourceFacts(
      rights: 1, borrowed: true, permanent: true)
    let borrowed = assessHandleDerivationWire(
      operation: .duplicate, name: 0x1000, rights: .max,
      source: .present(borrowedPermanent), table: countFull)
    XCTAssertEqual(borrowed.outcome, .installed(name: 0xaaaa, rights: 1))
    XCTAssertTrue(borrowed.derivedIsBorrowed)
    XCTAssertTrue(borrowed.derivedIsPermanent)
  }

  func testReplacementIsAtomicAndDoesNotRequireDuplicateAuthority() {
    let terminalFreeName = (UInt64(4) << 20) | 3
    let table = HandleDerivationTableEvidence(
      unusedFreeSlotAvailable: false, closeableHandleCountAvailable: false,
      publishedName: 0xbbbb)
    let source = HandleDerivationSourceFacts(rights: 0b1100, borrowed: false, permanent: false)
    let plan = assessHandleDerivationWire(
      operation: .replace, name: terminalFreeName, rights: 0b0100,
      source: .present(source), table: table)
    XCTAssertEqual(plan.outcome, .installed(name: 0xbbbb, rights: 0b0100))
    XCTAssertEqual(
      plan.steps,
      [.validateRights, .resolveSource, .proveDerivationAuthority,
       .proveInstallationStorage, .removeOldPublication, .publishReplacement,
       .propagateReplacement])
    XCTAssertEqual(
      plan.replacement,
      HandleReplacementWireEvidence(
        oldName: terminalFreeName, replacementName: 0xbbbb,
        sourceRights: 0b1100, replacementRights: 0b0100))
    XCTAssertEqual(plan.replacement?.revokedRights, 0b1000)

    let permanent = HandleDerivationSourceFacts(rights: .max, borrowed: true, permanent: true)
    XCTAssertEqual(
      assessHandleDerivationWire(
        operation: .replace, name: terminalFreeName, rights: 1,
        source: .present(permanent), table: table).outcome,
      .refused(.invalidHandle))

    let amplified = assessHandleDerivationWire(
      operation: .replace, name: terminalFreeName, rights: 0b0101,
      source: .present(source), table: table)
    XCTAssertEqual(amplified.outcome, .refused(.accessDenied))
    XCTAssertNil(amplified.replacement)
    XCTAssertEqual(
      amplified.steps,
      [.validateRights, .resolveSource, .proveDerivationAuthority])
  }

  func testReplacementTerminalGenerationNeedsOneUnusedSlot() {
    let terminalName = (UInt64(0xf_ffff_ffff) << 20) | 3
    let source = HandleDerivationSourceFacts(rights: 1, borrowed: false, permanent: false)
    let full = HandleDerivationTableEvidence(
      unusedFreeSlotAvailable: false, closeableHandleCountAvailable: true,
      publishedName: 0xcccc)
    let refused = assessHandleDerivationWire(
      operation: .replace, name: terminalName, rights: 1,
      source: .present(source), table: full)
    XCTAssertEqual(refused.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(
      refused.steps,
      [.validateRights, .resolveSource, .proveDerivationAuthority,
       .proveInstallationStorage])
    XCTAssertNil(refused.replacement)

    let oneFree = HandleDerivationTableEvidence(
      unusedFreeSlotAvailable: true, closeableHandleCountAvailable: true,
      publishedName: 0xcccc)
    let installed = assessHandleDerivationWire(
      operation: .replace, name: terminalName, rights: 1,
      source: .present(source), table: oneFree)
    XCTAssertEqual(installed.outcome, .installed(name: 0xcccc, rights: 1))
    XCTAssertEqual(installed.replacement?.oldName, terminalName)
  }
}
