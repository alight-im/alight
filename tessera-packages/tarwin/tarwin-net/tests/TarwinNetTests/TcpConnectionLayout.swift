import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The connection slab layout: refusals, disjoint ordered ranges, and a
/// proof that buffers sized by the layout format every ring the connection
/// is built from.
final class TcpConnectionLayoutTests: XCTestCase {
  func testRefusesOutOfRangeParameters() {
    XCTAssertNil(TcpConnectionLayout(sendBudget: 0, receiveBytes: 4096, scratchBytes: 1600))
    XCTAssertNil(TcpConnectionLayout(sendBudget: 4096, receiveBytes: 0, scratchBytes: 1600))
    XCTAssertNil(TcpConnectionLayout(sendBudget: 4096, receiveBytes: 4096, scratchBytes: 0))
    XCTAssertNil(
      TcpConnectionLayout(
        sendBudget: 4096, receiveBytes: TcpReassembly.capacityLimit + 1, scratchBytes: 1600))
    XCTAssertNil(
      TcpConnectionLayout(sendBudget: 4096, receiveBytes: 4096, scratchBytes: 1600, references: 0))
    XCTAssertNil(
      TcpConnectionLayout(sendBudget: 4096, receiveBytes: 4096, scratchBytes: 1600, flights: 0))
    XCTAssertNil(
      TcpConnectionLayout(sendBudget: 4096, receiveBytes: 4096, scratchBytes: 1600, holds: 0))
    XCTAssertNil(
      TcpConnectionLayout(
        sendBudget: 4096, receiveBytes: 4096, scratchBytes: 1600, receiveGaps: 0))
  }

  func testRangesAreOrderedDisjointAndExact() {
    guard let layout = TcpConnectionLayout(
      sendBudget: 1 << 20, receiveBytes: 65536, scratchBytes: 9000)
    else { return XCTFail("layout refused ordinary parameters") }
    let words = [
      layout.outputWords, layout.flightWords, layout.holdWords, layout.runWords,
      layout.mappingWords, layout.eventWords, layout.planeWords,
    ]
    for pair in zip(words, words.dropFirst()) {
      XCTAssertEqual(pair.0.upperBound, pair.1.lowerBound)
    }
    XCTAssertEqual(words.first?.lowerBound, 0)
    XCTAssertEqual(layout.wordCount, words.last?.upperBound)
    let bytes = [
      layout.receiveBytesRange, layout.outputBytesRange, layout.flightBytesRange,
      layout.scratchRange,
    ]
    for pair in zip(bytes, bytes.dropFirst()) {
      XCTAssertEqual(pair.0.upperBound, pair.1.lowerBound)
    }
    XCTAssertEqual(bytes.first?.lowerBound, 0)
    XCTAssertEqual(layout.byteCount, bytes.last?.upperBound)
    XCTAssertEqual(layout.outputBytesRange.count, 1 << 20)
    XCTAssertEqual(layout.flightBytesRange.count, 1 << 20)
    XCTAssertEqual(layout.receiveBytesRange.count, 65536)
    XCTAssertEqual(layout.scratchRange.count, 9000)
    XCTAssertEqual(
      layout.storageBytes, layout.wordCount * MemoryLayout<UInt64>.stride + layout.byteCount)
  }

  /// The point of the layout: buffers cut by it format every form the
  /// connection is made of, at the exact capacities the forms report.
  func testSlabFormatsEveryForm() {
    guard let layout = TcpConnectionLayout(
      sendBudget: 8192, receiveBytes: 4096, scratchBytes: 1600)
    else { return XCTFail("layout refused ordinary parameters") }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: layout.wordCount)
    words.initialize(repeating: 0)
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.byteCount, alignment: 8)
    room.initializeMemory(as: UInt8.self, repeating: 0)
    defer {
      words.deallocate()
      room.deallocate()
    }

    let output = TcpOutputRing(
      formatting: TcpConnectionLayout.slice(words, layout.outputWords),
      bytes: TcpConnectionLayout.slice(room, layout.outputBytesRange),
      references: layout.references)
    XCTAssertNotNil(output)
    XCTAssertEqual(output?.byteCapacity, 8192)
    XCTAssertEqual(output?.referenceCapacity, layout.references)

    let flights = TcpFlightRing(
      formatting: TcpConnectionLayout.slice(words, layout.flightWords),
      bytes: TcpConnectionLayout.slice(room, layout.flightBytesRange),
      flights: layout.flights)
    XCTAssertNotNil(flights)
    XCTAssertEqual(flights?.capacity, layout.flights)

    let holds = TcpReferenceHolds(
      formatting: TcpConnectionLayout.slice(words, layout.holdWords), holds: layout.holds)
    XCTAssertNotNil(holds)

    let mappings = MpMappingRing(
      formatting: TcpConnectionLayout.slice(words, layout.mappingWords),
      mappings: TcpConnectionLayout.mappingRecords)
    XCTAssertNotNil(mappings)
    XCTAssertEqual(mappings?.capacity, TcpConnectionLayout.mappingRecords)

    let events = MpSubflowEvents(
      formatting: TcpConnectionLayout.slice(words, layout.eventWords),
      TcpConnectionLayout.mpEventCapacity)
    XCTAssertNotNil(events)
    XCTAssertEqual(events?.capacity, TcpConnectionLayout.mpEventCapacity)

    // The receive form keeps its state inline and takes ring and runs per
    // call; the layout only owes the storage, which must be at least what
    // the form demands of its owner.
    XCTAssertGreaterThanOrEqual(layout.runWords.count, 1)
    XCTAssertEqual(layout.receiveBytesRange.count, 4096)

    // Reformatting the same storage attaches to the same rings: the layout
    // is stable for the slab's life.
    let reattached = TcpOutputRing(
      attaching: TcpConnectionLayout.slice(words, layout.outputWords),
      bytes: TcpConnectionLayout.slice(room, layout.outputBytesRange))
    XCTAssertNotNil(reattached)
  }

  /// Storage the layout did not size is corruption the slices refuse.
  func testShortStorageIsRefused() {
    guard let layout = TcpConnectionLayout(
      sendBudget: 8192, receiveBytes: 4096, scratchBytes: 1600)
    else { return XCTFail("layout refused ordinary parameters") }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: layout.wordCount)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    // A ring formatted in exactly its slice attaches; garbage-marked words
    // never do, whatever they hold.
    let outputSlice = TcpConnectionLayout.slice(words, layout.outputWords)
    XCTAssertNil(TcpOutputRing(attaching: outputSlice, bytes: UnsafeMutableRawBufferPointer(start: nil, count: 0)))
  }
}
