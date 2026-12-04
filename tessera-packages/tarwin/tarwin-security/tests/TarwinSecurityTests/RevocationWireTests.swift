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

private func serialRecordBytes(_ role: SigningRole, _ serial: [UInt8]) -> [UInt8] {
  var record: [UInt8] = [wireRole(role), UInt8(serial.count), 0, 0]
  record.append(contentsOf: serial)
  record.append(contentsOf: [UInt8](repeating: 0, count: 20 - serial.count))
  return record
}

private func writeWireList(
  train: TarwinTrainVersion = wireTrain(),
  identifiers: [UInt8], serials: [UInt8], into output: UnsafeMutableRawBufferPointer
) -> Bool {
  identifiers.withUnsafeBytes { builds in
    serials.withUnsafeBytes { records in
      writeRevocationWireList(
        train: train, buildIdentifiers: builds, serialRecords: records, into: output)
    }
  }
}

private func sentinelOutput(_ count: Int) -> UnsafeMutableRawBufferPointer {
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
  output.initializeMemory(as: UInt8.self, repeating: 0xa5)
  return output
}

private func expectUnchanged(_ output: UnsafeMutableRawBufferPointer) -> Bool {
  output.allSatisfy { $0 == 0xa5 }
}

final class RevocationWireWriterTests: XCTestCase {
  override class func tearDown() {
    super.tearDown()
  }

  func testWriterProducesBytesTheValidatorAcceptsAndLookupAnswers() {
    let builds = wireIdentifier(1) + wireIdentifier(2) + wireIdentifier(500)
    let serials = serialRecordBytes(.release, [1]) + serialRecordBytes(.device, [3])
      + serialRecordBytes(.developer, [2])
    let count = revocationWireListByteCount(buildIdentifierCount: 3, serialCount: 3)!
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
    defer { output.deallocate() }
    XCTAssertTrue(writeWireList(identifiers: builds, serials: serials, into: output))

    // Parity: the production writer and the independent test encoding of the
    // same canonical facts agree byte for byte.
    let expected = revocationWireBytes(
      identifiers: [wireIdentifier(1), wireIdentifier(2), wireIdentifier(500)],
      serials: [(.release, [1]), (.device, [3]), (.developer, [2])])
    XCTAssertEqual(Array(UnsafeRawBufferPointer(output)), expected)

    let list = RevocationWireList(UnsafeRawBufferPointer(output))
    XCTAssertNotNil(list)
    XCTAssertEqual(list?.buildIdentifierCount, 3)
    XCTAssertEqual(list?.serialCount, 3)
    XCTAssertEqual(list?.train, wireTrain())
    wireIdentifier(2).withUnsafeBytes { XCTAssertTrue(list!.buildIdentifierRevoked($0)) }
    wireIdentifier(3).withUnsafeBytes { XCTAssertFalse(list!.buildIdentifierRevoked($0)) }
    [UInt8(1)].withUnsafeBytes { XCTAssertTrue(list!.serialRevoked(role: .release, serial: $0)) }
    [UInt8(1)].withUnsafeBytes { XCTAssertFalse(list!.serialRevoked(role: .device, serial: $0)) }
  }

  func testWriterProducesCanonicalEmptyMember() {
    let count = revocationWireListByteCount(buildIdentifierCount: 0, serialCount: 0)!
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
    defer { output.deallocate() }
    XCTAssertTrue(writeWireList(identifiers: [], serials: [], into: output))
    XCTAssertNotNil(RevocationWireList(UnsafeRawBufferPointer(output)))
  }

  func testWriterRefusesUnsortedAndDuplicateInputBeforeWriting() {
    let serials = serialRecordBytes(.release, [1])
    let count = revocationWireListByteCount(buildIdentifierCount: 2, serialCount: 1)!

    let unsorted = wireIdentifier(2) + wireIdentifier(1)
    let out1 = sentinelOutput(count)
    defer { out1.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: unsorted, serials: serials, into: out1))
    XCTAssertTrue(expectUnchanged(out1))

    let duplicate = wireIdentifier(2) + wireIdentifier(2)
    let out2 = sentinelOutput(count)
    defer { out2.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: duplicate, serials: serials, into: out2))
    XCTAssertTrue(expectUnchanged(out2))

    // Serial order is role first: a device serial before a release serial is
    // not the canonical member even though one serial byte is smaller.
    let wrongSerialOrder = serialRecordBytes(.device, [1]) + serialRecordBytes(.release, [9])
    let count2 = revocationWireListByteCount(buildIdentifierCount: 0, serialCount: 2)!
    let out3 = sentinelOutput(count2)
    defer { out3.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: [], serials: wrongSerialOrder, into: out3))
    XCTAssertTrue(expectUnchanged(out3))
  }

  func testWriterRefusesMalformedSerialShapeBeforeWriting() {
    let count = revocationWireListByteCount(buildIdentifierCount: 0, serialCount: 1)!

    // Nonzero padding after the serial content bytes.
    var padded = serialRecordBytes(.release, [1, 2])
    padded[4 + 2] = 1
    let out1 = sentinelOutput(count)
    defer { out1.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: [], serials: padded, into: out1))
    XCTAssertTrue(expectUnchanged(out1))

    // Nonzero reserved byte.
    var reserved = serialRecordBytes(.release, [1, 2])
    reserved[2] = 1
    let out2 = sentinelOutput(count)
    defer { out2.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: [], serials: reserved, into: out2))
    XCTAssertTrue(expectUnchanged(out2))

    // A record count that is not a whole number of wire records.
    let out3 = sentinelOutput(count)
    defer { out3.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: [], serials: [UInt8](serialRecordBytes(.release, [1]).dropLast()), into: out3))
    XCTAssertTrue(expectUnchanged(out3))
  }

  func testWriterRefusesWrongOutputLengthBeforeWriting() {
    let builds = wireIdentifier(1)
    let count = revocationWireListByteCount(buildIdentifierCount: 1, serialCount: 0)!
    let short = sentinelOutput(count - 1)
    defer { short.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: builds, serials: [], into: short))
    XCTAssertTrue(expectUnchanged(short))

    let long = sentinelOutput(count + 1)
    defer { long.deallocate() }
    XCTAssertFalse(writeWireList(identifiers: builds, serials: [], into: long))
    XCTAssertTrue(expectUnchanged(long))
  }

  func testWriterRefusesOverlappingInputBeforeWritingAndAdmitsEndToStart() {
    let count = revocationWireListByteCount(buildIdentifierCount: 1, serialCount: 0)!
    let allocation = UnsafeMutableRawBufferPointer.allocate(byteCount: count + 32, alignment: 1)
    defer { allocation.deallocate() }
    // Input identifiers in the first 32 bytes, output overlapping them.
    let input = UnsafeRawBufferPointer(rebasing: allocation[0..<32])
    var ascending = [UInt8](repeating: 0, count: 32)
    ascending[0] = 1
    for index in 0..<32 { allocation[index] = ascending[index] }
    let output = UnsafeMutableRawBufferPointer(rebasing: allocation[16..<(16 + count)])
    XCTAssertFalse(writeRevocationWireList(
      train: wireTrain(), buildIdentifiers: input,
      serialRecords: UnsafeRawBufferPointer(start: nil, count: 0), into: output))

    // End-to-start adjacency is not overlap: the output beginning exactly
    // where the input ends is a valid write.
    let adjacent = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 + count, alignment: 1)
    defer { adjacent.deallocate() }
    for index in 0..<32 { adjacent[index] = ascending[index] }
    let adjacentInput = UnsafeRawBufferPointer(rebasing: adjacent[0..<32])
    let adjacentOutput = UnsafeMutableRawBufferPointer(rebasing: adjacent[32..<(32 + count)])
    XCTAssertTrue(writeRevocationWireList(
      train: wireTrain(), buildIdentifiers: adjacentInput,
      serialRecords: UnsafeRawBufferPointer(start: nil, count: 0), into: adjacentOutput))
    XCTAssertNotNil(RevocationWireList(UnsafeRawBufferPointer(adjacentOutput)))
  }

  func testWrittenMembersComposeIntoTheUpdateRule() {
    // The update rule's superset argument is meaningful only when both
    // members exist; the writer is how a train's tooling produces them.
    let currentCount = revocationWireListByteCount(buildIdentifierCount: 1, serialCount: 1)!
    let currentOutput = UnsafeMutableRawBufferPointer.allocate(byteCount: currentCount, alignment: 1)
    defer { currentOutput.deallocate() }
    XCTAssertTrue(writeWireList(
      identifiers: wireIdentifier(1), serials: serialRecordBytes(.release, [1]), into: currentOutput))

    let updateCount = revocationWireListByteCount(buildIdentifierCount: 2, serialCount: 1)!
    let updateOutput = UnsafeMutableRawBufferPointer.allocate(byteCount: updateCount, alignment: 1)
    defer { updateOutput.deallocate() }
    XCTAssertTrue(writeWireList(
      train: TarwinTrainVersion(year: 26, month: 11, week: 2)!,
      identifiers: wireIdentifier(1) + wireIdentifier(2),
      serials: serialRecordBytes(.release, [1]), into: updateOutput))

    let current = RevocationWireList(UnsafeRawBufferPointer(currentOutput))!
    let update = RevocationWireList(UnsafeRawBufferPointer(updateOutput))!
    XCTAssertTrue(revocationWireUpdatePermitted(current: current, update: update))
    XCTAssertFalse(revocationWireUpdatePermitted(current: update, update: current))
  }
}
