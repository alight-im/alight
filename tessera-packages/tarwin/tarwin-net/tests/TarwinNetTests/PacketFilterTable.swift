import XCTest

@testable import TarwinNet

final class PacketFilterAttachmentTableTests: XCTestCase {
  private func makeTable(
    attachments: Int = 3
  ) -> (PacketFilterAttachmentTable, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = PacketFilterAttachmentTable.objectBytes(attachments: attachments)!
    let wordCount = PacketFilterAttachmentTable.storageWords(attachments: attachments)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<PacketFilterAttachment>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let table = PacketFilterAttachmentTable(
      formatting: objects, words: words, attachments: attachments)!
    return (table, objects, words)
  }

  private func release(
    _ table: PacketFilterAttachmentTable, _ objects: UnsafeMutableRawBufferPointer,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }

  func testAttachmentOrderSurvivesMiddleDetachAndReuse() {
    let (table, objects, words) = makeTable()
    defer { release(table, objects, words) }
    XCTAssertTrue(table.insert(token: 1, direction: .ingress) { _ in .pass })
    XCTAssertTrue(table.insert(token: 2, direction: .egress) { _ in .pass })
    XCTAssertTrue(table.insert(token: 3, direction: .ingress) { _ in .pass })
    XCTAssertFalse(table.insert(token: 4, direction: .ingress) { _ in .pass })
    XCTAssertEqual(table.remove(token: 2)?.direction, .egress)
    XCTAssertTrue(table.insert(token: 4, direction: .egress) { _ in .pass })

    var order: [UInt64] = []
    table.forEach { attachment in
      order.append(attachment.token)
      return true
    }
    XCTAssertEqual(order, [1, 3, 4])
  }

  func testRefusalsAndDetachAreAtomic() {
    let (table, objects, words) = makeTable(attachments: 2)
    defer { release(table, objects, words) }
    XCTAssertFalse(table.insert(token: 0, direction: .ingress) { _ in .pass })
    XCTAssertTrue(table.insert(token: 1, direction: .ingress) { _ in .pass })
    XCTAssertFalse(table.insert(token: 1, direction: .egress) { _ in .pass })
    XCTAssertTrue(table.insert(token: 2, direction: .egress) { _ in .pass })
    XCTAssertFalse(table.insert(token: 3, direction: .ingress) { _ in .pass })
    XCTAssertEqual(table.count, 2)
    XCTAssertNil(table.remove(token: 3))
    XCTAssertTrue(table.contains(token: 1))
    XCTAssertTrue(table.contains(token: 2))
  }
}
