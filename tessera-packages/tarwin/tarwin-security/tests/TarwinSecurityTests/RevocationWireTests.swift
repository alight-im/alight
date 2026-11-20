import XCTest

@testable import TarwinSecurity

private func wireTrain() -> TarwinTrainVersion {
  TarwinTrainVersion(year: 26, month: 11, week: 1)!
}

private func appendLe32(_ value: UInt32, into bytes: inout [UInt8]) {
  for shift in stride(from: 0, through: 24, by: 8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
  }
}

private func wireIdentifier(_ value: UInt64) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 32)
  for index in 0..<8 {
    bytes[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
  return bytes
}

private func wireRole(_ role: SigningRole) -> UInt8 {
  switch role {
  case .release: return 0
  case .device: return 1
  case .developer: return 2
  case .enrolledPlatform: return 3
  }
}

/// Encode the canonical test input exactly as TRV1 specifies. Inputs must
/// already be in canonical order; parser tests deliberately mutate order.
private func revocationWireBytes(
  train: TarwinTrainVersion = wireTrain(), identifiers: [[UInt8]], serials: [(SigningRole, [UInt8])]
) -> [UInt8] {
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, train.year, train.month, train.week, 0]
  appendLe32(UInt32(identifiers.count), into: &bytes)
  appendLe32(UInt32(serials.count), into: &bytes)
  appendLe32(0, into: &bytes)
  for identifier in identifiers {
    XCTAssertEqual(identifier.count, 32)
    bytes.append(contentsOf: identifier)
  }
  for (role, serial) in serials {
    XCTAssertTrue((1...20).contains(serial.count))
    bytes.append(wireRole(role))
    bytes.append(UInt8(serial.count))
    bytes.append(0)
    bytes.append(0)
    bytes.append(contentsOf: serial)
    bytes.append(contentsOf: [UInt8](repeating: 0, count: 20 - serial.count))
  }
  return bytes
}

private final class WireFixture {
  private let memory: UnsafeMutableRawBufferPointer
  let list: RevocationWireList?

  init(_ bytes: [UInt8]) {
    let allocated = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 1)
    bytes.withUnsafeBytes { allocated.copyMemory(from: $0) }
    memory = allocated
    list = RevocationWireList(UnsafeRawBufferPointer(allocated))
  }

  deinit {
    memory.deallocate()
  }
}

private func wireFixture(_ bytes: [UInt8]) -> WireFixture {
  WireFixture(bytes)
}

final class RevocationWireTests: XCTestCase {
  func testParsesEmptyAndPopulatedCanonicalMembers() {
    let empty = revocationWireBytes(identifiers: [], serials: [])
    XCTAssertEqual(empty.count, 20)
    let emptyFixture = wireFixture(empty)
    let emptyList = emptyFixture.list
    XCTAssertNotNil(emptyList)
    XCTAssertEqual(emptyList?.buildIdentifierCount, 0)
    XCTAssertEqual(emptyList?.serialCount, 0)
    XCTAssertEqual(emptyList?.train, wireTrain())

    let bytes = revocationWireBytes(
      identifiers: [wireIdentifier(1), wireIdentifier(2)],
      serials: [(.release, [1]), (.developer, [1, 2, 3])])
    let fixture = wireFixture(bytes)
    let list = fixture.list
    XCTAssertNotNil(list)
    XCTAssertEqual(list?.buildIdentifierCount, 2)
    XCTAssertEqual(list?.serialCount, 2)
  }

  func testBinaryLookupFindsExactIdentifierBytesOnly() {
    let bytes = revocationWireBytes(
      identifiers: [wireIdentifier(10), wireIdentifier(20), wireIdentifier(30)], serials: [])
    let fixture = wireFixture(bytes)
    let list = fixture.list!
    for value in [UInt64(10), 20, 30] {
      wireIdentifier(value).withUnsafeBytes { identifier in
        XCTAssertTrue(list.buildIdentifierRevoked(identifier))
      }
    }
    for value in [UInt64(9), 11, 31] {
      wireIdentifier(value).withUnsafeBytes { identifier in
        XCTAssertFalse(list.buildIdentifierRevoked(identifier))
      }
    }
    var short = wireIdentifier(10)
    short.removeLast()
    short.withUnsafeBytes { XCTAssertFalse(list.buildIdentifierRevoked($0)) }
  }

  func testSerialLookupIsNamespacedLengthSensitiveAndCopyFreeInput() {
    let bytes = revocationWireBytes(
      identifiers: [],
      serials: [
        (.release, [1, 2, 3]),
        (.device, [1, 2, 3]),
        (.developer, [1, 2]),
        (.enrolledPlatform, [1, 2, 3, 4]),
      ])
    let fixture = wireFixture(bytes)
    let list = fixture.list!
    for (role, serial) in [(SigningRole.release, [UInt8(1), 2, 3]), (.device, [1, 2, 3]), (.developer, [1, 2]), (.enrolledPlatform, [1, 2, 3, 4])] {
      serial.withUnsafeBytes { XCTAssertTrue(list.serialRevoked(role: role, serial: $0)) }
    }
    [UInt8(1), 2, 3].withUnsafeBytes { serial in
      XCTAssertFalse(list.serialRevoked(role: .enrolledPlatform, serial: serial))
    }
    [UInt8(1), 2, 3, 0].withUnsafeBytes { serial in
      XCTAssertFalse(list.serialRevoked(role: .release, serial: serial))
    }
    [UInt8]().withUnsafeBytes { serial in
      XCTAssertFalse(list.serialRevoked(role: .release, serial: serial))
    }
  }

  func testRejectsMalformedOrderingPaddingCountsAndTrains() {
    let good = revocationWireBytes(
      identifiers: [wireIdentifier(1), wireIdentifier(2)],
      serials: [(.release, [1]), (.developer, [2])])
    XCTAssertNil(wireFixture(Array(good.dropLast())).list)
    XCTAssertNil(wireFixture(good + [0]).list)
    var badMagic = good
    badMagic[0] = 0
    XCTAssertNil(wireFixture(badMagic).list)
    var badReserved = good
    badReserved[7] = 1
    XCTAssertNil(wireFixture(badReserved).list)
    var badHeaderReserved = good
    badHeaderReserved[19] = 1
    XCTAssertNil(wireFixture(badHeaderReserved).list)
    var badTrain = good
    badTrain[6] = 0
    XCTAssertNil(wireFixture(badTrain).list)

    let unorderedIdentifiers = revocationWireBytes(
      identifiers: [wireIdentifier(2), wireIdentifier(1)], serials: [])
    XCTAssertNil(wireFixture(unorderedIdentifiers).list)
    let duplicateIdentifiers = revocationWireBytes(
      identifiers: [wireIdentifier(1), wireIdentifier(1)], serials: [])
    XCTAssertNil(wireFixture(duplicateIdentifiers).list)

    let unorderedSerials = revocationWireBytes(
      identifiers: [], serials: [(.developer, [2]), (.release, [1])])
    XCTAssertNil(wireFixture(unorderedSerials).list)

    var badRole = revocationWireBytes(identifiers: [], serials: [(.release, [1])])
    badRole[20] = 4
    XCTAssertNil(wireFixture(badRole).list)
    var badLength = revocationWireBytes(identifiers: [], serials: [(.release, [1])])
    badLength[21] = 21
    XCTAssertNil(wireFixture(badLength).list)
    var badPadding = revocationWireBytes(identifiers: [], serials: [(.release, [1])])
    badPadding[25] = 1
    XCTAssertNil(wireFixture(badPadding).list)
  }

  func testUpdateRequiresSameOrLaterTrainAndExactSuperset() {
    let currentBytes = revocationWireBytes(
      identifiers: [wireIdentifier(1)],
      serials: [(.release, [1]), (.developer, [2])])
    let grownBytes = revocationWireBytes(
      train: TarwinTrainVersion(year: 26, month: 11, week: 2)!,
      identifiers: [wireIdentifier(1), wireIdentifier(2)],
      serials: [(.release, [1]), (.device, [3]), (.developer, [2])])
    let currentFixture = wireFixture(currentBytes)
    let current = currentFixture.list!
    let grownFixture = wireFixture(grownBytes)
    let grown = grownFixture.list!
    XCTAssertTrue(revocationWireUpdatePermitted(current: current, update: grown))

    let missingImageBytes = revocationWireBytes(
      train: TarwinTrainVersion(year: 26, month: 11, week: 2)!,
      identifiers: [wireIdentifier(2)],
      serials: [(.release, [1]), (.device, [3]), (.developer, [2])])
    let missingImageFixture = wireFixture(missingImageBytes)
    let missingImage = missingImageFixture.list!
    XCTAssertFalse(revocationWireUpdatePermitted(current: current, update: missingImage))

    let missingSerialBytes = revocationWireBytes(
      train: TarwinTrainVersion(year: 26, month: 11, week: 2)!,
      identifiers: [wireIdentifier(1), wireIdentifier(2)],
      serials: [(.release, [1]), (.device, [3])])
    let missingSerialFixture = wireFixture(missingSerialBytes)
    let missingSerial = missingSerialFixture.list!
    XCTAssertFalse(revocationWireUpdatePermitted(current: current, update: missingSerial))

    let olderBytes = revocationWireBytes(
      train: TarwinTrainVersion(year: 26, month: 10, week: 5)!,
      identifiers: [wireIdentifier(1), wireIdentifier(2)],
      serials: [(.release, [1]), (.device, [3]), (.developer, [2])])
    let olderFixture = wireFixture(olderBytes)
    let older = olderFixture.list!
    XCTAssertFalse(revocationWireUpdatePermitted(current: current, update: older))
  }

  func testTrainValidationUsesActualThursdayCalendar() {
    XCTAssertNotNil(TarwinTrainVersion(year: 26, month: 11, week: 4))
    XCTAssertNil(TarwinTrainVersion(year: 26, month: 11, week: 5))
    XCTAssertNotNil(TarwinTrainVersion(year: 26, month: 12, week: 5))
    XCTAssertNil(TarwinTrainVersion(year: 0, month: 1, week: 1))
    XCTAssertNil(TarwinTrainVersion(year: 26, month: 13, week: 1))
    XCTAssertLessThan(wireTrain(), TarwinTrainVersion(year: 26, month: 11, week: 2)!)
  }
}
