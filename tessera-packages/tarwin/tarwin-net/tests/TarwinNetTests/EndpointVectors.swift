import TarwinNetIPv6
@testable import TarwinNet
import XCTest

final class EndpointVectorTableTests: XCTestCase {
  private func formatted(
    capacity: Int = 4
  ) -> (UnsafeMutableBufferPointer<UInt64>, EndpointVectorTable)? {
    guard let needed = EndpointVectorTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointVectorTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    return (words, table)
  }

  private func encoded(_ spans: [(address: UInt64, length: UInt64)]) -> [UInt8] {
    var bytes: [UInt8] = []
    for span in spans {
      for shift in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: span.address >> (shift * 8))) }
      for shift in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: span.length >> (shift * 8))) }
    }
    return bytes
  }

  func testFormattingGeometryAndAppendValidation() {
    XCTAssertNil(EndpointVectorTable.storageWords(capacity: 0))
    XCTAssertEqual(EndpointVectorTable.storageWords(capacity: 4), 8 + 8)
    guard let (words, table) = formatted() else { return XCTFail("format") }
    defer { words.deallocate() }

    XCTAssertTrue(table.append(address: 0x1000, length: 20))
    XCTAssertTrue(table.append(address: 0, length: 0))
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.bytes, 20)
    XCTAssertEqual(table.entry(at: 0)?.address, 0x1000)
    XCTAssertEqual(table.entry(at: 0)?.length, 20)
    XCTAssertEqual(table.entry(at: 1)?.length, 0)
    XCTAssertNil(table.entry(at: 2))

    XCTAssertFalse(table.append(address: 0, length: 1))
    XCTAssertFalse(table.append(address: 1, length: Int(EndpointVectorTable.spanByteLimit) + 1))
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.bytes, 20)
  }

  func testCapacityAndTotalByteLimitRefuseWithoutMutation() {
    guard let (words, table) = formatted(capacity: 2) else { return XCTFail("format") }
    defer { words.deallocate() }
    XCTAssertTrue(table.append(address: 1, length: Int(EndpointVectorTable.spanByteLimit)))
    XCTAssertTrue(table.append(address: 2, length: Int(EndpointVectorTable.spanByteLimit)))
    XCTAssertEqual(table.bytes, EndpointVectorTable.spanByteLimit * 2)
    XCTAssertFalse(table.append(address: 3, length: 0))
    XCTAssertEqual(table.count, 2)

    guard let (otherWords, other) = formatted(capacity: 3) else { return XCTFail("format") }
    defer { otherWords.deallocate() }
    XCTAssertTrue(other.append(address: 1, length: Int(EndpointVectorTable.spanByteLimit)))
    XCTAssertTrue(other.append(address: 2, length: Int(EndpointVectorTable.spanByteLimit)))
    XCTAssertFalse(other.append(address: 3, length: 1))
    XCTAssertEqual(other.count, 2)
    XCTAssertEqual(other.bytes, EndpointVectorTable.spanByteLimit * 2)
  }

  func testDecodeInstallsExactLittleEndianEntries() {
    guard let (words, table) = formatted() else { return XCTFail("format") }
    defer { words.deallocate() }
    let bytes = encoded([(0x0102_0304_0506_0708, 3), (0, 0), (0x1000, 17)])
    XCTAssertTrue(bytes.withPacketBytes { table.decode($0, count: 3) })
    XCTAssertEqual(table.count, 3)
    XCTAssertEqual(table.bytes, 20)
    XCTAssertEqual(table.entry(at: 0)?.address, 0x0102_0304_0506_0708)
    XCTAssertEqual(table.entry(at: 0)?.length, 3)
    XCTAssertEqual(table.entry(at: 1)?.address, 0)
    XCTAssertEqual(table.entry(at: 1)?.length, 0)
    XCTAssertEqual(table.entry(at: 2)?.length, 17)
  }

  func testDecodeRefusalLeavesThePriorVectorUnchanged() {
    guard let (words, table) = formatted() else { return XCTFail("format") }
    defer { words.deallocate() }
    XCTAssertTrue(table.append(address: 0x4444, length: 9))
    let originalBytes = table.bytes

    let tooMany = encoded([(1, 1), (2, 2), (3, 3), (4, 4), (5, 5)])
    XCTAssertFalse(tooMany.withPacketBytes { table.decode($0, count: 5) })
    XCTAssertEqual(table.count, 1)
    XCTAssertEqual(table.entry(at: 0)?.address, 0x4444)
    XCTAssertEqual(table.bytes, originalBytes)

    let malformed = encoded([(0x1000, 1), (0, 2)])
    XCTAssertFalse(malformed.withPacketBytes { table.decode($0, count: 2) })
    XCTAssertEqual(table.count, 1)
    XCTAssertEqual(table.entry(at: 0)?.address, 0x4444)
    XCTAssertEqual(table.bytes, originalBytes)

    XCTAssertFalse(malformed.withPacketBytes { table.decode($0, count: 3) })
    XCTAssertEqual(table.count, 1)
  }

  func testAppendEncodedPreservesMessageBoundariesAndIsAtomic() {
    guard let (words, table) = formatted(capacity: 4) else { return XCTFail("format") }
    defer { words.deallocate() }
    let first = encoded([(0x1000, 3), (0, 0)])
    XCTAssertTrue(first.withPacketBytes { table.appendEncoded($0, count: 2) })
    let second = encoded([(0x2000, 5)])
    XCTAssertTrue(second.withPacketBytes { table.appendEncoded($0, count: 1) })
    XCTAssertEqual(table.count, 3)
    XCTAssertEqual(table.bytes, 8)
    XCTAssertEqual(table.entry(at: 0)?.address, 0x1000)
    XCTAssertEqual(table.entry(at: 1)?.length, 0)
    XCTAssertEqual(table.entry(at: 2)?.address, 0x2000)

    let malformed = encoded([(0, 2)])
    XCTAssertFalse(malformed.withPacketBytes { table.appendEncoded($0, count: 1) })
    XCTAssertEqual(table.count, 3)
    XCTAssertEqual(table.bytes, 8)
    XCTAssertNil(table.entry(at: 3))
  }

  func testAppendEncodedAppliesTheVectorByteLimitPerMessage() {
    guard let (words, table) = formatted(capacity: 2) else { return XCTFail("format") }
    defer { words.deallocate() }
    let maximum = EndpointVectorTable.spanByteLimit
    let first = encoded([(1, maximum)])
    let second = encoded([(2, maximum)])
    XCTAssertTrue(first.withPacketBytes { table.appendEncoded($0, count: 1) })
    // Two messages may each be a maximum logical vector even though their
    // batch aggregate is exactly the one-vector limit. Message boundaries,
    // not the shared storage, define the contract being enforced.
    XCTAssertTrue(second.withPacketBytes { table.appendEncoded($0, count: 1) })
    XCTAssertEqual(table.bytes, EndpointVectorTable.totalByteLimit)
    XCTAssertEqual(table.entry(at: 0)?.length, Int(maximum))
    XCTAssertEqual(table.entry(at: 1)?.length, Int(maximum))
  }

  func testAttachValidatesHeaderEntriesAndAggregateBytes() {
    guard let (words, table) = formatted(capacity: 2) else { return XCTFail("format") }
    defer { words.deallocate() }
    XCTAssertTrue(table.append(address: 0x1000, length: 4))
    XCTAssertTrue(table.append(address: 0, length: 0))
    guard let attached = EndpointVectorTable(attaching: words) else { return XCTFail("attach") }
    XCTAssertEqual(attached.count, 2)
    XCTAssertEqual(attached.bytes, 4)

    func copyWords() -> UnsafeMutableBufferPointer<UInt64> {
      let copy = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words.count)
      for index in words.indices { copy[index] = words[index] }
      return copy
    }
    do {
      let corrupt = copyWords()
      defer { corrupt.deallocate() }
      corrupt[0] = 3
      XCTAssertNil(EndpointVectorTable(attaching: corrupt))
    }
    do {
      let corrupt = copyWords()
      defer { corrupt.deallocate() }
      corrupt[2] += 1
      XCTAssertNil(EndpointVectorTable(attaching: corrupt))
    }
    do {
      let corrupt = copyWords()
      defer { corrupt.deallocate() }
      corrupt[8] = 0
      XCTAssertNil(EndpointVectorTable(attaching: corrupt))
    }
    do {
      let corrupt = copyWords()
      defer { corrupt.deallocate() }
      corrupt[3] = 0
      XCTAssertNil(EndpointVectorTable(attaching: corrupt))
    }
  }

  func testCursorsAreIndependentAndPreserveEmptyEntries() {
    guard let (words, table) = formatted() else { return XCTFail("format") }
    defer { words.deallocate() }
    XCTAssertTrue(table.append(address: 1, length: 2))
    XCTAssertTrue(table.append(address: 0, length: 0))
    XCTAssertTrue(table.append(address: 3, length: 4))
    var first = table.cursor
    var second = first
    XCTAssertEqual(first.next()?.length, 2)
    XCTAssertEqual(second.next()?.length, 2)
    XCTAssertEqual(first.next()?.length, 0)
    XCTAssertEqual(second.next()?.length, 0)
    XCTAssertEqual(first.next()?.length, 4)
    XCTAssertNil(first.next())
    XCTAssertEqual(second.next()?.length, 4)
  }
}
