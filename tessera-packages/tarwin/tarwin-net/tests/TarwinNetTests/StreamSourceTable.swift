import XCTest

@testable import TarwinNet

final class StreamSourceTableTests: XCTestCase {
  private func source(_ released: UnsafeMutablePointer<Int>? = nil) -> StreamSendSource {
    StreamSendSource(
      read: { _, _ in nil }, checksum: { _, _ in nil },
      pin: { _, _, _ in nil }, releasePin: { _ in },
      released: { _ in released?.pointee += 1 })
  }

  private func makeTable(
    capacity: Int = 2
  ) -> (StreamSourceTable, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = StreamSourceTable.objectBytes(capacity: capacity)!
    let wordCount = StreamSourceTable.storageWords(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<StreamSendSource>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    return (StreamSourceTable(formatting: objects, words: words, capacity: capacity)!, objects, words)
  }

  func testExactLookupCapacityAndSlotReuse() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    XCTAssertTrue(table.insert(token: 1, connection: 11, source: source()))
    XCTAssertTrue(table.insert(token: 2, connection: 12, source: source()))
    XCTAssertFalse(table.insert(token: 3, connection: 13, source: source()))
    XCTAssertFalse(table.insert(token: 1, connection: 13, source: source()))
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.connection(1), 11)
    XCTAssertNotNil(table.source(2))
    XCTAssertNil(table.source(3))

    let removed = table.remove(1)
    XCTAssertEqual(removed?.connection, 11)
    XCTAssertNil(table.source(1))
    XCTAssertTrue(table.insert(token: 3, connection: 13, source: source()))
    XCTAssertEqual(table.connection(3), 13)
    XCTAssertEqual(table.count, 2)
  }
}
