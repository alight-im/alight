import TarwinNetIPv6
@testable import TarwinNet
import XCTest

final class DatagramScatterBatchTests: XCTestCase {
  private func allocation(_ sizes: [Int]) -> [UnsafeMutableRawBufferPointer] {
    sizes.map { size in
      let memory = UnsafeMutableRawPointer.allocate(byteCount: max(size, 1), alignment: 1)
      memory.initializeMemory(as: UInt8.self, repeating: 0, count: max(size, 1))
      return UnsafeMutableRawBufferPointer(start: memory, count: size)
    }
  }

  private func release(_ spans: [UnsafeMutableRawBufferPointer]) {
    for span in spans { span.baseAddress?.deallocate() }
  }

  private func formatted(
    messages: Int = 3, vectors: Int = 5
  ) -> (UnsafeMutableBufferPointer<UInt64>, DatagramScatterBatch)? {
    guard let needed = DatagramScatterBatch.storageWords(messages: messages, vectors: vectors)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let batch = DatagramScatterBatch(formatting: words, messages: messages, vectors: vectors)
    else {
      words.deallocate()
      return nil
    }
    return (words, batch)
  }

  func testGeometryIsExactAndIncludesPerMessageHeaders() {
    XCTAssertNil(DatagramScatterBatch.storageWords(messages: 0, vectors: 1))
    XCTAssertNil(DatagramScatterBatch.storageWords(messages: 1, vectors: 0))
    // Eight header words, three index words, three two-word scatter headers
    // and five two-word spans: small messages honestly cost their headers.
    XCTAssertEqual(DatagramScatterBatch.storageWords(messages: 3, vectors: 5), 8 + 3 + 6 + 10)
    guard let needed = DatagramScatterBatch.storageWords(messages: 3, vectors: 5) else {
      return XCTFail("geometry refused")
    }
    let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed - 1)
    defer { short.deallocate() }
    XCTAssertNil(DatagramScatterBatch(formatting: short, messages: 3, vectors: 5))
  }

  func testMessagesRetainExactSpansInInsertionOrder() {
    guard let (words, batch) = formatted() else { return XCTFail("format") }
    defer { words.deallocate() }
    let spans = allocation([2, 0, 3])
    defer { release(spans) }

    XCTAssertTrue(batch.beginMessage(spans: 2))
    XCTAssertTrue(batch.add(spans[0]))
    XCTAssertTrue(batch.add(spans[1]))
    XCTAssertTrue(batch.complete(0))
    XCTAssertTrue(batch.beginMessage(spans: 1))
    XCTAssertTrue(batch.add(spans[2]))
    XCTAssertTrue(batch.complete(1))

    XCTAssertEqual(batch.count, 2)
    XCTAssertEqual(batch.spansUsed, 3)
    guard var first = batch.scatter(at: 0), var second = batch.scatter(at: 1) else {
      return XCTFail("scatter missing")
    }
    XCTAssertEqual(first.capacity, 2)
    XCTAssertEqual(second.capacity, 3)
    [UInt8]([8, 9]).withUnsafeBytes { first.copy(PacketBytes($0)) }
    [UInt8]([5, 6, 7]).withUnsafeBytes { second.copy(PacketBytes($0)) }
    XCTAssertEqual(Array(spans[0]), [8, 9])
    XCTAssertEqual(Array(spans[2]), [5, 6, 7])
  }

  func testCopiedScattersAreIndependentCursorsOverTheSameSpans() {
    guard let (words, batch) = formatted(messages: 1, vectors: 1) else { return XCTFail("format") }
    defer { words.deallocate() }
    let spans = allocation([4])
    defer { release(spans) }
    XCTAssertTrue(batch.beginMessage(spans: 1))
    XCTAssertTrue(batch.add(spans[0]))
    guard var first = batch.scatter(at: 0), var second = batch.scatter(at: 0) else {
      return XCTFail("scatter missing")
    }
    [UInt8]([1, 2]).withUnsafeBytes { first.copy(PacketBytes($0)) }
    [UInt8]([7, 7]).withUnsafeBytes { second.copy(PacketBytes($0)) }
    XCTAssertEqual(Array(spans[0]), [7, 7, 0, 0])
  }

  func testCapacityRefusalChangesNothing() {
    guard let (words, batch) = formatted(messages: 2, vectors: 2) else { return XCTFail("format") }
    defer { words.deallocate() }
    let spans = allocation([1, 1])
    defer { release(spans) }
    XCTAssertTrue(batch.beginMessage(spans: 2))
    XCTAssertTrue(batch.add(spans[0]))
    XCTAssertFalse(batch.beginMessage(spans: 1))
    XCTAssertEqual(batch.count, 1)
    XCTAssertEqual(batch.spansUsed, 2)
    XCTAssertFalse(batch.add(spans[1]))
    XCTAssertTrue(batch.complete(0) == false)
    XCTAssertTrue(batch.add(spans[1]))
    XCTAssertFalse(batch.add(spans[1]))
    XCTAssertEqual(batch.scatter(at: 0)?.spanCount, 2)
  }

  func testResetReusesTheSameFixedGeometry() {
    guard let (words, batch) = formatted(messages: 1, vectors: 2) else { return XCTFail("format") }
    defer { words.deallocate() }
    let spans = allocation([1, 2])
    defer { release(spans) }
    XCTAssertTrue(batch.beginMessage(spans: 2))
    XCTAssertTrue(batch.add(spans[0]))
    batch.removeAll()
    XCTAssertTrue(batch.isEmpty)
    XCTAssertEqual(batch.spansUsed, 0)
    XCTAssertNil(batch.scatter(at: 0))
    XCTAssertTrue(batch.beginMessage(spans: 1))
    XCTAssertTrue(batch.add(spans[1]))
    XCTAssertTrue(batch.complete(0))
    XCTAssertEqual(batch.scatter(at: 0)?.capacity, 2)
  }

  func testAttachAcceptsFormattedStateAndRejectsInconsistentLayout() {
    guard let (words, batch) = formatted(messages: 2, vectors: 3) else { return XCTFail("format") }
    defer { words.deallocate() }
    let spans = allocation([1, 1, 1])
    defer { release(spans) }
    XCTAssertTrue(batch.beginMessage(spans: 2))
    XCTAssertTrue(batch.add(spans[0]))
    XCTAssertTrue(batch.add(spans[1]))
    XCTAssertTrue(batch.beginMessage(spans: 1))
    XCTAssertTrue(batch.add(spans[2]))
    guard let attached = DatagramScatterBatch(attaching: words) else { return XCTFail("attach") }
    XCTAssertEqual(attached.count, 2)
    XCTAssertEqual(attached.spansUsed, 3)
    XCTAssertEqual(attached.scatter(at: 1)?.capacity, 1)

    func formattedCopy() -> UnsafeMutableBufferPointer<UInt64> {
      let copy = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words.count)
      for index in words.indices { copy[index] = words[index] }
      return copy
    }

    // Count beyond the formatted message slots.
    do {
      let corrupt = formattedCopy()
      defer { corrupt.deallocate() }
      corrupt[0] = 3
      XCTAssertNil(DatagramScatterBatch(attaching: corrupt))
    }
    // The payload frontier must be exactly the end of the last scatter.
    do {
      let corrupt = formattedCopy()
      defer { corrupt.deallocate() }
      corrupt[3] += 2
      XCTAssertNil(DatagramScatterBatch(attaching: corrupt))
    }
    // The span count must be exactly the sum of message capacities.
    do {
      let corrupt = formattedCopy()
      defer { corrupt.deallocate() }
      corrupt[4] -= 1
      XCTAssertNil(DatagramScatterBatch(attaching: corrupt))
    }
    // Message offsets must be monotonic scatter boundaries.
    do {
      let corrupt = formattedCopy()
      defer { corrupt.deallocate() }
      corrupt[9] = 0
      XCTAssertNil(DatagramScatterBatch(attaching: corrupt))
    }
    // The format mark distinguishes arbitrary owner memory.
    do {
      let corrupt = formattedCopy()
      defer { corrupt.deallocate() }
      corrupt[5] = 0
      XCTAssertNil(DatagramScatterBatch(attaching: corrupt))
    }
  }

  func testEmptySpansRemainInGeometryAndAreSkippedByCopies() {
    guard let (words, batch) = formatted(messages: 1, vectors: 3) else { return XCTFail("format") }
    defer { words.deallocate() }
    let spans = allocation([1, 0, 1])
    defer { release(spans) }
    XCTAssertTrue(batch.beginMessage(spans: 3))
    for span in spans { XCTAssertTrue(batch.add(span)) }
    guard var scatter = batch.scatter(at: 0) else { return XCTFail("scatter missing") }
    [UInt8]([4, 5]).withUnsafeBytes { scatter.copy(PacketBytes($0)) }
    XCTAssertEqual(Array(spans[0]), [4])
    XCTAssertEqual(Array(spans[2]), [5])
    XCTAssertEqual(scatter.spanCount, 3)
    XCTAssertEqual(scatter.capacity, 2)
  }
}
