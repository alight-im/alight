import XCTest

@testable import TarwinNet

final class TxPinReleaseTableTests: XCTestCase {
  private func makeTable(
    capacity: Int = 2
  ) -> (TxPinReleaseTable, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = TxPinReleaseTable.objectBytes(capacity: capacity)!
    let wordCount = TxPinReleaseTable.storageWords(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<TxPinReleaseTable.Release>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let table = TxPinReleaseTable(formatting: objects, words: words, capacity: capacity)!
    return (table, objects, words)
  }

  private func release(
    _ table: TxPinReleaseTable, _ objects: UnsafeMutableRawBufferPointer,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }

  func testExactPinLookupCapacityAndReuse() {
    let (table, objects, words) = makeTable()
    defer { release(table, objects, words) }
    XCTAssertFalse(table.insert(0) { _, _ in })
    XCTAssertTrue(table.insert(7) { _, _ in })
    XCTAssertFalse(table.insert(7) { _, _ in })
    XCTAssertTrue(table.insert(8) { _, _ in })
    XCTAssertFalse(table.insert(9) { _, _ in })
    XCTAssertEqual(table.count, 2)

    var seen: [(UInt64, TxDisposition)] = []
    XCTAssertNotNil(table.remove(7))
    XCTAssertTrue(table.insert(9) { pin, disposition in seen.append((pin, disposition)) })
    table.forEach { pin, release in release(pin, .deviceRemoved) }
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first?.0, 9)
    XCTAssertEqual(seen.first?.1, .deviceRemoved)
  }
}
