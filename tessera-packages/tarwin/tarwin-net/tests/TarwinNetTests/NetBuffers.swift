import TarwinNetIPv6
@testable import TarwinNet
import XCTest

final class NetScatterTests: XCTestCase {
  private func store(
    _ sizes: [Int], limit: Int = 64
  ) -> (NetScatterStore, [UnsafeMutableRawBufferPointer])? {
    let spans = sizes.map {
      let memory = UnsafeMutableRawPointer.allocate(byteCount: max($0, 1), alignment: 1)
      memory.initializeMemory(as: UInt8.self, repeating: 0, count: max($0, 1))
      return UnsafeMutableRawBufferPointer(start: memory, count: $0)
    }
    guard let store = NetScatterStore(spans, limit: limit) else { return nil }
    return (store, spans)
  }

  func testCopyCrossesSpanBoundariesInOrder() {
    guard let (store, spans) = store([3, 5, 4]) else { return XCTFail("scatter refused") }
    XCTAssertEqual(store.capacity, 12)
    var scatter = store.scatter
    let payload: [UInt8] = Array(0..<12)
    payload.withUnsafeBytes { scatter.copy(PacketBytes($0)) }
    let expected: [[UInt8]] = [Array(0..<3), Array(3..<8), Array(8..<12)]
    for (span, expect) in zip(spans, expected) {
      XCTAssertEqual(Array(span), expect)
    }
  }

  func testEmptySpansAreSkipped() {
    guard let (store, spans) = store([2, 0, 3]) else { return XCTFail("scatter refused") }
    XCTAssertEqual(store.capacity, 5)
    var scatter = store.scatter
    let payload: [UInt8] = [10, 11, 12, 13, 14]
    payload.withUnsafeBytes { scatter.copy(PacketBytes($0)) }
    XCTAssertEqual(Array(spans[0]), [10, 11])
    XCTAssertEqual(Array(spans[2]), [12, 13, 14])
  }

  func testCursorResumesWhereTheLastCopyEnded() {
    guard let (store, spans) = store([4, 4]) else { return XCTFail("scatter refused") }
    var scatter = store.scatter
    for piece in [ArraySlice([UInt8](0..<3)), ArraySlice([UInt8](3..<8))] {
      piece.withUnsafeBytes { scatter.copy(PacketBytes($0)) }
    }
    XCTAssertEqual(Array(spans[0]), [0, 1, 2, 3])
    XCTAssertEqual(Array(spans[1]), [4, 5, 6, 7])
  }

  func testCopiedHandleIsAnIndependentCursor() {
    guard let (store, spans) = store([4]) else { return XCTFail("scatter refused") }
    var first = store.scatter
    var second = first
    [UInt8]([1, 2]).withUnsafeBytes { first.copy(PacketBytes($0)) }
    // The copy still starts at the beginning: it does not inherit the fill,
    // so its bytes land over the ones the first cursor wrote.
    [UInt8]([9, 9]).withUnsafeBytes { second.copy(PacketBytes($0)) }
    XCTAssertEqual(Array(spans[0]), [9, 9, 0, 0])
  }

  func testAddRefusesBeyondTheFormattedSpanCount() {
    guard let needed = NetScatter.storageWords(spans: 1) else { return XCTFail("no sizing") }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    defer { words.deallocate() }
    guard let scatter = NetScatter(formatting: words, spans: 1) else { return XCTFail("format") }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4, alignment: 1)
    defer { memory.deallocate() }
    XCTAssertTrue(scatter.add(memory))
    XCTAssertFalse(scatter.add(memory))
    XCTAssertEqual(scatter.spanCount, 1)
    XCTAssertEqual(scatter.spanLimit, 1)
  }

  func testAddRefusesMemorylessNonemptySpans() {
    guard let needed = NetScatter.storageWords(spans: 1) else { return XCTFail("no sizing") }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    defer { words.deallocate() }
    guard let scatter = NetScatter(formatting: words, spans: 1) else { return XCTFail("format") }
    XCTAssertTrue(scatter.add(UnsafeMutableRawBufferPointer(start: nil, count: 0)))
    XCTAssertEqual(scatter.capacity, 0)
  }

  func testFormattingAndAttachingValidateTheirStorage() {
    XCTAssertNil(NetScatter.storageWords(spans: 0))
    guard let needed = NetScatter.storageWords(spans: 2) else { return XCTFail("no sizing") }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    defer { words.deallocate() }
    // Exact room only.
    XCTAssertNil(NetScatter(formatting: words, spans: 3))
    guard let scatter = NetScatter(formatting: words, spans: 2) else { return XCTFail("format") }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 6, alignment: 1)
    defer { memory.deallocate() }
    XCTAssertTrue(scatter.add(memory))
    guard let attached = NetScatter(attaching: words) else { return XCTFail("attach") }
    XCTAssertEqual(attached.spanCount, 1)
    XCTAssertEqual(attached.capacity, 6)
    // A count word beyond the storage's span room is not a scatter.
    words[0] = 3
    XCTAssertNil(NetScatter(attaching: words))
  }

  func testStoreValidation() {
    XCTAssertNil(NetScatterStore([], limit: 4))
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4, alignment: 1)
    defer { memory.deallocate() }
    XCTAssertNil(NetScatterStore([memory, memory], limit: 1))
    XCTAssertNotNil(NetScatterStore([memory, memory], limit: 2))
  }
}

final class PeerRecordTests: XCTestCase {
  private func record(
    _ address: [UInt8], port: UInt16, interface: UInt32 = 0
  ) -> [UInt8] {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 1)
    defer { memory.deallocate() }
    storePeer(address, port: port, interface: interface, to: memory)
    return Array(memory)
  }

  func testV4RecordCarriesFamilyPortAndOctets() {
    let r = record([192, 0, 2, 1], port: 0x1234)
    XCTAssertEqual(r[0], 0)
    XCTAssertEqual(r[4], 0x34)
    XCTAssertEqual(r[5], 0x12)
    XCTAssertEqual(Array(r[8..<12]), [192, 0, 2, 1])
    XCTAssertEqual(r[6], 0)
    XCTAssertTrue(r[12..<32].allSatisfy { $0 == 0 })
  }

  func testV6RecordCarriesSixteenOctets() {
    var address = [UInt8](repeating: 0, count: 16)
    address[0] = 0x20
    address[15] = 0x7
    let r = record(address, port: 80)
    XCTAssertEqual(r[0], 1)
    XCTAssertEqual(Array(r[8..<24]), address)
  }

  func testLinkLocalV6RecordCarriesTheInterface() {
    var address = [UInt8](repeating: 0, count: 16)
    address[0] = 0xfe
    address[1] = 0x80
    let r = record(address, port: 1, interface: 0x01020304)
    XCTAssertEqual(r[6], 1)
    XCTAssertEqual(Array(r[24..<28]), [4, 3, 2, 1])
  }

  func testGlobalV6RecordHasNoScope() {
    var address = [UInt8](repeating: 0, count: 16)
    address[0] = 0x20
    let r = record(address, port: 1, interface: 7)
    XCTAssertEqual(r[6], 0)
    XCTAssertEqual(Array(r[24..<28]), [0, 0, 0, 0])
  }

  func testMappedFormsRoundTrip() {
    XCTAssertEqual(ipv4MappedBytes(ipv4MappedAddress([192, 0, 2, 99])), [192, 0, 2, 99])
    XCTAssertNil(ipv4MappedBytes([192, 0, 2, 99]))
    XCTAssertNil(ipv4MappedBytes([UInt8](repeating: 0, count: 16)))
    var notMapped = ipv4MappedAddress([10, 0, 0, 1])
    notMapped[9] = 1
    XCTAssertNil(ipv4MappedBytes(notMapped))
  }
}
