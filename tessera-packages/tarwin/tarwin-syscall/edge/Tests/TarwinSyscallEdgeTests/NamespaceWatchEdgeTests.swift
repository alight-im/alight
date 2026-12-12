import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class NamespaceWatchEdgeTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x2000

  func testNamespacePathWireCapSpanAndZeroLengthNoAccess() {
    XCTAssertEqual(
      assessNamespacePathWire(
        address: 0x1000, length: 4096, singleComponent: false, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessNamespacePathWire(
        address: 0x1000, length: 4097, singleComponent: false, userRange: userRange),
      .refused(.tooLong(limit: 4096)))
    XCTAssertEqual(
      assessNamespacePathWire(
        address: 0x1000, length: 255, singleComponent: true, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessNamespacePathWire(
        address: 0x1000, length: 256, singleComponent: true, userRange: userRange),
      .refused(.tooLong(limit: 255)))
    XCTAssertEqual(
      assessNamespacePathWire(address: 0, length: 0, singleComponent: true, userRange: userRange),
      .zeroLengthNoAccess)
    XCTAssertEqual(
      assessNamespacePathWire(
        address: 0x1ff0, length: 32, singleComponent: false, userRange: userRange),
      .refused(.invalidSpan(.extendsBeyondUserEnd)))
  }

  func testNamespaceOutputWireUInt32CapacityAndOptionalSpan() {
    XCTAssertEqual(
      assessNamespaceOutputWire(address: 0x1000, capacity: 128, userRange: userRange),
      .valid(capacity: 128))
    XCTAssertEqual(
      assessNamespaceOutputWire(address: 0, capacity: 0, userRange: userRange),
      .zeroLengthNoAccess)
    XCTAssertEqual(
      assessNamespaceOutputWire(
        address: 0x1000, capacity: UInt64(UInt32.max) + 1, userRange: userRange),
      .refused(.capacityNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessNamespaceOutputWire(address: 0x1fff, capacity: 2, userRange: userRange),
      .refused(.invalidSpan(.extendsBeyondUserEnd)))
  }

  func testNodeLookupWireRightsSentinelAndPath() {
    XCTAssertEqual(
      assessNodeLookupWire(pathAddress: 0x1000, pathLength: 1, rights: 0xffff_ffff, userRange: userRange),
      .valid(requestsSameRights: false))
    XCTAssertEqual(
      assessNodeLookupWire(pathAddress: 0x1000, pathLength: 1, rights: .max, userRange: userRange),
      .valid(requestsSameRights: true))
    XCTAssertEqual(
      assessNodeLookupWire(pathAddress: 0x1000, pathLength: 1, rights: 1 << 32, userRange: userRange),
      .refused(.invalidRights(1 << 32)))
    XCTAssertEqual(
      assessNodeLookupWire(pathAddress: 0x1000, pathLength: 1, rights: .max - 1, userRange: userRange),
      .refused(.invalidRights(.max - 1)))
    XCTAssertEqual(
      assessNodeLookupWire(pathAddress: 0xfff, pathLength: 1, rights: 0, userRange: userRange),
      .refused(.path(.invalidSpan(.belowUserRange))))
  }

  func testNodeCreateWireScalarVocabularyRightsAndName() {
    XCTAssertEqual(
      assessNodeCreateWire(
        nameAddress: 0x1000, nameLength: 4, kind: 1, options: 1, rights: 0xffff_ffff,
        userRange: userRange),
      .valid(directory: true, exclusive: true, openExisting: false))
    XCTAssertEqual(
      assessNodeCreateWire(
        nameAddress: 0x1000, nameLength: 4, kind: 0, options: 2, rights: 0,
        userRange: userRange),
      .valid(directory: false, exclusive: false, openExisting: true))
    XCTAssertEqual(
      assessNodeCreateWire(
        nameAddress: 0x1000, nameLength: 4, kind: 2, options: 0, rights: 0,
        userRange: userRange),
      .refused(.unknownKind(2)))
    XCTAssertEqual(
      assessNodeCreateWire(
        nameAddress: 0x1000, nameLength: 4, kind: 0, options: 4, rights: 0,
        userRange: userRange),
      .refused(.unknownOptions(4)))
    XCTAssertEqual(
      assessNodeCreateWire(
        nameAddress: 0x1000, nameLength: 4, kind: 0, options: 3, rights: 0,
        userRange: userRange),
      .refused(.contradictoryOptions))
    XCTAssertEqual(
      assessNodeCreateWire(
        nameAddress: 0x1000, nameLength: 4, kind: 0, options: 0, rights: .max,
        userRange: userRange),
      .refused(.invalidRights(.max)))
    XCTAssertEqual(
      assessNodeCreateWire(
        nameAddress: 0x1000, nameLength: 256, kind: 0, options: 0, rights: 0,
        userRange: userRange),
      .refused(.name(.tooLong(limit: 255))))
  }

  func testNodeDeleteWireIndependentOptionsAndNameSpan() {
    XCTAssertEqual(
      assessNodeDeleteWire(nameAddress: 0x1000, nameLength: 1, options: 3, userRange: userRange),
      .valid(recursive: true, permanent: true))
    XCTAssertEqual(
      assessNodeDeleteWire(nameAddress: 0x1000, nameLength: 1, options: 4, userRange: userRange),
      .unknownOptions(4))
    XCTAssertEqual(
      assessNodeDeleteWire(nameAddress: 0x1fff, nameLength: 2, options: 0, userRange: userRange),
      .invalidName(.invalidSpan(.extendsBeyondUserEnd)))
  }

  func testNodeRenameWireCombinationAndSourceBeforeDestination() {
    XCTAssertEqual(
      assessNodeRenameWire(
        sourceAddress: 0x1000, sourceLength: 1,
        destinationAddress: 0x1100, destinationLength: 1,
        options: 2, userRange: userRange),
      .valid(replace: false, exchange: true))
    XCTAssertEqual(
      assessNodeRenameWire(
        sourceAddress: 0x1000, sourceLength: 1,
        destinationAddress: 0x1100, destinationLength: 1,
        options: 4, userRange: userRange),
      .refused(.unknownOptions(4)))
    XCTAssertEqual(
      assessNodeRenameWire(
        sourceAddress: 0x1000, sourceLength: 1,
        destinationAddress: 0x1100, destinationLength: 1,
        options: 3, userRange: userRange),
      .refused(.contradictoryOptions))
    XCTAssertEqual(
      assessNodeRenameWire(
        sourceAddress: 0xfff, sourceLength: 1,
        destinationAddress: 0x1fff, destinationLength: 2,
        options: 0, userRange: userRange),
      .refused(.sourceName(.invalidSpan(.belowUserRange))))
    XCTAssertEqual(
      assessNodeRenameWire(
        sourceAddress: 0x1000, sourceLength: 1,
        destinationAddress: 0x1fff, destinationLength: 2,
        options: 0, userRange: userRange),
      .refused(.destinationName(.invalidSpan(.extendsBeyondUserEnd))))
  }

  func testNodeSetAttributesWireRequiresWholeFixedRecordSpan() {
    XCTAssertEqual(assessNodeSetAttributesWire(recordAddress: 0x1000, userRange: userRange), .valid)
    XCTAssertEqual(
      assessNodeSetAttributesWire(recordAddress: 0x1ff1, userRange: userRange),
      .invalidRecordSpan(.extendsBeyondUserEnd))
    XCTAssertEqual(
      assessNodeSetAttributesWire(recordAddress: 0x1000, userRange: 0x1000..<0x1000),
      .invalidRecordSpan(.emptyUserRange))
  }

  func testSharedContainerOpenWireNonemptyIdentifierAndOrdinaryRights() {
    XCTAssertEqual(
      assessSharedContainerOpenWire(
        identifierAddress: 0x1000, identifierLength: 9, rights: 0xffff_ffff,
        userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessSharedContainerOpenWire(
        identifierAddress: 0x1000, identifierLength: 9, rights: .max, userRange: userRange),
      .refused(.invalidRights(.max)))
    XCTAssertEqual(
      assessSharedContainerOpenWire(
        identifierAddress: 0x1000, identifierLength: 0, rights: 0, userRange: userRange),
      .refused(.emptyIdentifier))
    XCTAssertEqual(
      assessSharedContainerOpenWire(
        identifierAddress: 0x1000, identifierLength: 4097, rights: 0, userRange: userRange),
      .refused(.identifierTooLong(limit: 4096)))
    XCTAssertEqual(
      assessSharedContainerOpenWire(
        identifierAddress: 0x1fff, identifierLength: 2, rights: 0, userRange: userRange),
      .refused(.invalidIdentifierSpan(.extendsBeyondUserEnd)))
  }

  func testFileOpenWireClosedModeAndRightsDerivation() {
    guard case .valid(let readOnly) = assessFileOpenWire(1) else {
      XCTFail("read mode")
      return
    }
    XCTAssertTrue(readOnly.requiresReadRight)
    XCTAssertFalse(readOnly.requiresWriteRight)
    guard case .valid(let truncateOnly) = assessFileOpenWire(8) else {
      XCTFail("truncate-only mode")
      return
    }
    XCTAssertTrue(truncateOnly.truncate)
    XCTAssertFalse(truncateOnly.requiresReadRight)
    XCTAssertTrue(truncateOnly.requiresWriteRight)
    guard case .valid(let all) = assessFileOpenWire(0x3f) else {
      XCTFail("full mode")
      return
    }
    XCTAssertTrue(all.noCache)
    XCTAssertTrue(all.synchronous)
    XCTAssertTrue(all.requiresReadRight)
    XCTAssertTrue(all.requiresWriteRight)
    XCTAssertEqual(assessFileOpenWire(0x40), .refused(.unknownModeBits(0x40)))
    XCTAssertEqual(assessFileOpenWire(0), .refused(.noDataAccessMode))
    XCTAssertEqual(assessFileOpenWire(0x10), .refused(.noDataAccessMode))
    XCTAssertEqual(assessFileOpenWire(0x20), .refused(.noDataAccessMode))
  }

  func testNodeWatchWireEventClassesAndRecursiveModifier() {
    XCTAssertEqual(assessNodeWatchWire(1), .valid(recursive: false, eventClasses: 1))
    XCTAssertEqual(assessNodeWatchWire(0x11f), .valid(recursive: true, eventClasses: 0x1f))
    XCTAssertEqual(assessNodeWatchWire(0), .noEventClass)
    XCTAssertEqual(assessNodeWatchWire(0x100), .noEventClass)
    XCTAssertEqual(assessNodeWatchWire(0x200), .unknownMaskBits(0x200))
  }
}
