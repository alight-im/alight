import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class DirectWriteTableTests: XCTestCase {
  private func makeTable(
    capacity: Int = 2
  ) -> (DirectWriteTable, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = DirectWriteTable.objectBytes(capacity: capacity)!
    let wordCount = DirectWriteTable.storageWords(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<DirectWriteTable.Write>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    return (DirectWriteTable(formatting: objects, words: words, capacity: capacity)!, objects, words)
  }

  private func release(
    _ table: DirectWriteTable, _ objects: UnsafeMutableRawBufferPointer,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }

  func testExactTokenLookupCapacityAndSlotReuse() {
    let (table, objects, words) = makeTable()
    defer { release(table, objects, words) }
    XCTAssertFalse(table.insert(0) { _ in true })
    XCTAssertTrue(table.insert(7) { _ in true })
    XCTAssertFalse(table.insert(7) { _ in true })
    XCTAssertTrue(table.insert(8) { _ in true })
    XCTAssertFalse(table.insert(9) { _ in true })
    XCTAssertEqual(table.count, 2)
    XCTAssertTrue(table.contains(7))
    XCTAssertTrue(table.contains(8))
    XCTAssertNotNil(table.remove(7))
    XCTAssertFalse(table.contains(7))
    XCTAssertTrue(table.insert(9) { _ in true })
    XCTAssertEqual(table.count, 2)
    XCTAssertTrue(table.contains(9))
  }

  func testPacketBytesWriterSeesTheExactInputView() {
    let (table, objects, words) = makeTable(capacity: 1)
    defer { release(table, objects, words) }
    var seen: [UInt8] = []
    var sawCount = -1
    var seenBase: UnsafeRawPointer?
    XCTAssertTrue(table.insert(31) { bytes in
      sawCount = bytes.count
      seenBase = bytes.base.baseAddress
      seen = []
      var at = 0
      while at < bytes.count {
        seen.append(bytes[at])
        at += 1
      }
      return bytes.count == 3
    })
    let payload: [UInt8] = [5, 6, 7]
    var expectedBase: UnsafeRawPointer?
    let accepted = payload.withUnsafeBytes { raw -> Bool? in
      expectedBase = raw.baseAddress
      return table.remove(31)?(PacketBytes(raw))
    }
    XCTAssertEqual(accepted, true)
    XCTAssertEqual(sawCount, 3)
    XCTAssertEqual(seen, payload)
    XCTAssertTrue(seenBase == expectedBase)
    XCTAssertNil(table.remove(31))
  }

  func testAttachAndRemoveAllRetireExactlyTheLiveWrites() {
    let (table, objects, words) = makeTable()
    defer { release(table, objects, words) }
    var retired: [UInt64] = []
    XCTAssertTrue(table.insert(41) { _ in retired.append(41); return true })
    XCTAssertTrue(table.insert(42) { _ in retired.append(42); return true })
    let attached = DirectWriteTable(attaching: objects, words: words)
    XCTAssertEqual(attached?.capacity, 2)
    XCTAssertEqual(attached?.count, 2)
    XCTAssertTrue(attached?.contains(41) == true)
    XCTAssertTrue(attached?.contains(42) == true)
    attached?.forEach { _, write in
      XCTAssertTrue(write(PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0))))
    }
    XCTAssertEqual(retired.sorted(), [41, 42])
    attached?.removeAll()
    XCTAssertEqual(table.count, 0)
    XCTAssertFalse(table.contains(41))
    XCTAssertFalse(table.contains(42))
  }
}
