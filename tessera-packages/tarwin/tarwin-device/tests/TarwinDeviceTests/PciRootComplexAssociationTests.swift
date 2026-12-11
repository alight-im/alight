import TarwinDevice
import XCTest

private func rcecHeader(_ id: UInt32, version: UInt32, next: UInt32 = 0) -> UInt32 {
  next << 20 | version << 16 | id
}

private func rcecWords(_ words: [UInt32: UInt32]) -> (UInt32) -> UInt32? {
  { offset in words[offset] ?? 0 }
}

final class PciRootComplexAssociationTests: XCTestCase {
  func testDecodePreservesBitmapVersionAndAssociatedBusRange() {
    let read = rcecWords([
      0x100: rcecHeader(0x0007, version: 2),
      0x104: 0x0000_0024,
      0x108: 2 << 8 | 4 << 16,
    ])

    guard case .success(let decoded) = PciRootComplexEventCollectorAssociation.decode(read: read),
      let association = decoded
    else { return XCTFail("valid collector association rejected") }
    XCTAssertEqual(association.capabilityOffset, 0x100)
    XCTAssertEqual(association.version, 2)
    XCTAssertEqual(association.sameBusDeviceBitmap, 0x24)
    XCTAssertEqual(association.associatedBuses, .range(next: 2, last: 4))
  }

  func testVersionOneOmitsBusNumbersAndVersionTwoSentinelMeansSameBusOnly() {
    let versionOne = rcecWords([
      0x100: rcecHeader(0x0007, version: 1),
      0x104: 4,
      0x108: 0xffff_ffff,
    ])
    guard case .success(let decodedOne) = PciRootComplexEventCollectorAssociation.decode(
      read: versionOne)
    else { return XCTFail("version-one association rejected") }
    XCTAssertEqual(decodedOne?.associatedBuses, .capabilityOmitsBusNumbers)

    let sentinel = rcecWords([
      0x100: rcecHeader(0x0007, version: 2),
      0x104: 4,
      0x108: 0xff << 8,
    ])
    guard case .success(let decodedSentinel) = PciRootComplexEventCollectorAssociation.decode(
      read: sentinel)
    else { return XCTFail("sentinel association rejected") }
    XCTAssertEqual(decodedSentinel?.associatedBuses, .sameBusOnly)
  }

  func testAssociationUsesSameBusBitmapAndOtherBusRangeExactly() {
    guard let association = PciRootComplexEventCollectorAssociation(
      capabilityOffset: 0x100, version: 2, sameBusDeviceBitmap: 1 << 4 | 1 << 5,
      associatedBuses: .range(next: 0, last: 3))
    else { return XCTFail("valid collector association rejected") }

    // The collector is bus 0. On that bus the bitmap, not the numerically
    // overlapping bus range, decides association; function bits do not.
    XCTAssertTrue(association.includes(collectorRequester: 0x001f, candidateRequester: 0x0020))
    XCTAssertTrue(association.includes(collectorRequester: 0x001f, candidateRequester: 0x0027))
    XCTAssertFalse(association.includes(collectorRequester: 0x001f, candidateRequester: 0x0030))
    // Every device on another in-range bus is associated; buses outside it
    // are not, including when a version-one capability has no range at all.
    XCTAssertTrue(association.includes(collectorRequester: 0x001f, candidateRequester: 0x0200))
    XCTAssertTrue(association.includes(collectorRequester: 0x001f, candidateRequester: 0x03f8))
    XCTAssertFalse(association.includes(collectorRequester: 0x001f, candidateRequester: 0x0400))
  }

  func testConstructionRejectsVersionAndExtentInconsistentEvidence() {
    XCTAssertNil(
      PciRootComplexEventCollectorAssociation(
        capabilityOffset: 0x100, version: 2, sameBusDeviceBitmap: 1,
        associatedBuses: .capabilityOmitsBusNumbers))
    XCTAssertNil(
      PciRootComplexEventCollectorAssociation(
        capabilityOffset: 0x100, version: 1, sameBusDeviceBitmap: 1,
        associatedBuses: .sameBusOnly))
    XCTAssertNil(
      PciRootComplexEventCollectorAssociation(
        capabilityOffset: 0xff8, version: 2, sameBusDeviceBitmap: 1,
        associatedBuses: .sameBusOnly))
    XCTAssertNil(
      PciRootComplexEventCollectorAssociation(
        capabilityOffset: 0x100, version: 0x10, sameBusDeviceBitmap: 1,
        associatedBuses: .capabilityOmitsBusNumbers))
  }

  func testMalformedAssociationBytesFailClosedExactly() {
    let inverted = rcecWords([
      0x100: rcecHeader(0x0007, version: 2),
      0x104: 1,
      0x108: 4 << 8 | 2 << 16,
    ])
    XCTAssertEqual(
      PciRootComplexEventCollectorAssociation.decode(read: inverted),
      .failure(.malformedAssociationCapability))

    let reserved = rcecWords([
      0x100: rcecHeader(0x0007, version: 2),
      0x104: 1,
      0x108: 1,
    ])
    XCTAssertEqual(
      PciRootComplexEventCollectorAssociation.decode(read: reserved),
      .failure(.malformedAssociationCapability))

    let overlappingNext = rcecWords([
      0x100: rcecHeader(0x0007, version: 1, next: 0x104),
      0x104: rcecHeader(0x000f, version: 1),
    ])
    XCTAssertEqual(
      PciRootComplexEventCollectorAssociation.decode(read: overlappingNext),
      .failure(.malformedAssociationCapability))

    let duplicated = rcecWords([
      0x100: rcecHeader(0x0007, version: 1, next: 0x110),
      0x104: 1,
      0x110: rcecHeader(0x0007, version: 1),
      0x114: 2,
    ])
    XCTAssertEqual(
      PciRootComplexEventCollectorAssociation.decode(read: duplicated),
      .failure(.malformedAssociationCapability))
  }

  func testDroppedAssociationRegisterReadCarriesConfigurationFailure() {
    let read: (UInt32) -> UInt32? = { offset in
      if offset == 0x104 { return nil }
      if offset == 0x100 { return rcecHeader(0x0007, version: 1) }
      return 0
    }
    XCTAssertEqual(
      PciRootComplexEventCollectorAssociation.decode(read: read),
      .failure(.malformedConfigurationRead))
  }
}
