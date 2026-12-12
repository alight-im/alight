import XCTest

@testable import TarwinNet

final class EndpointFilterAttachmentTableTests: XCTestCase {
  private func makeTable(
    attachments: Int = 4, endpoints: Int = 2
  ) -> (EndpointFilterAttachmentTable, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = EndpointFilterAttachmentTable.objectBytes(attachments: attachments)!
    let wordCount = EndpointFilterAttachmentTable.storageWords(
      attachments: attachments, endpoints: endpoints)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<EndpointFilterAttachment>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let table = EndpointFilterAttachmentTable(
      formatting: objects, words: words, attachments: attachments, endpoints: endpoints)!
    return (table, objects, words)
  }

  private func release(
    _ table: EndpointFilterAttachmentTable, _ objects: UnsafeMutableRawBufferPointer,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }

  func testChainsPreserveAttachmentOrderAcrossMiddleDetach() {
    let (table, objects, words) = makeTable()
    defer { release(table, objects, words) }
    XCTAssertTrue(table.insert(token: 1, endpoint: 7, chainLimit: 3) { _ in .pass })
    XCTAssertTrue(table.insert(token: 2, endpoint: 7, chainLimit: 3) { _ in .pass })
    XCTAssertTrue(table.insert(token: 3, endpoint: 7, chainLimit: 3) { _ in .pass })
    XCTAssertEqual(table.count(for: 7), 3)
    XCTAssertEqual(table.remove(token: 2)?.token, 2)
    XCTAssertTrue(table.insert(token: 4, endpoint: 7, chainLimit: 3) { _ in .pass })

    var order: [UInt64] = []
    table.forEach(endpoint: 7) { attachment in
      order.append(attachment.token)
      return true
    }
    XCTAssertEqual(order, [1, 3, 4])
    XCTAssertEqual(table.endpoint(ofToken: 4), 7)
  }

  func testEndpointIndexAndSlotsAreReusedWithoutGrowth() {
    let (table, objects, words) = makeTable(attachments: 2, endpoints: 2)
    defer { release(table, objects, words) }
    XCTAssertTrue(table.insert(token: 1, endpoint: 7, chainLimit: 2) { _ in .pass })
    XCTAssertTrue(table.insert(token: 2, endpoint: 7, chainLimit: 2) { _ in .pass })
    XCTAssertFalse(table.insert(token: 3, endpoint: 8, chainLimit: 2) { _ in .pass })
    XCTAssertFalse(table.contains(token: 3))

    XCTAssertEqual(table.removeAll(forEndpoint: 7), 2)
    XCTAssertEqual(table.count, 0)
    XCTAssertTrue(table.insert(token: 3, endpoint: 8, chainLimit: 2) { _ in .pass })
    XCTAssertTrue(table.insert(token: 4, endpoint: 9, chainLimit: 2) { _ in .pass })
    XCTAssertEqual(table.count(for: 8), 1)
    XCTAssertEqual(table.count(for: 9), 1)
  }

  func testRefusalsAreAtomic() {
    let (table, objects, words) = makeTable(attachments: 2, endpoints: 1)
    defer { release(table, objects, words) }
    XCTAssertTrue(table.insert(token: 1, endpoint: 7, chainLimit: 2) { _ in .pass })
    XCTAssertFalse(table.insert(token: 0, endpoint: 7, chainLimit: 2) { _ in .pass })
    XCTAssertFalse(table.insert(token: 1, endpoint: 7, chainLimit: 2) { _ in .pass })
    XCTAssertTrue(table.insert(token: 2, endpoint: 7, chainLimit: 2) { _ in .pass })
    XCTAssertFalse(table.insert(token: 3, endpoint: 7, chainLimit: 2) { _ in .pass })
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.count(for: 7), 2)
    XCTAssertNil(table.remove(token: 3))
  }
}
