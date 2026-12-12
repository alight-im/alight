import XCTest

@testable import TarwinNet

final class PumpObjectListTests: XCTestCase {
  private func makeList(
    capacity: Int = 3
  ) -> (PumpObjectList, UnsafeMutableBufferPointer<UInt64>) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: PumpObjectList.storageWords(capacity: capacity)!)
    return (PumpObjectList(formatting: words, capacity: capacity)!, words)
  }

  func testAppendCapacityAndFifoOrder() {
    let (list, words) = makeList()
    defer { words.deallocate() }

    XCTAssertEqual(list.capacity, 3)
    XCTAssertTrue(list.isEmpty)
    XCTAssertTrue(list.append(0))
    XCTAssertTrue(list.append(17))
    XCTAssertTrue(list.append(.max))
    XCTAssertFalse(list.append(99))
    XCTAssertEqual(list.count, 3)

    XCTAssertEqual(list.popFirst(), 0)
    XCTAssertEqual(list.popFirst(), 17)
    XCTAssertEqual(list.popFirst(), .max)
    XCTAssertNil(list.popFirst())
    XCTAssertTrue(list.isEmpty)
  }

  func testCircularSlotsPreserveSubmissionOrder() {
    let (list, words) = makeList(capacity: 2)
    defer { words.deallocate() }

    XCTAssertTrue(list.append(1))
    XCTAssertTrue(list.append(2))
    XCTAssertEqual(list.popFirst(), 1)
    XCTAssertTrue(list.append(3))
    XCTAssertFalse(list.append(4))
    XCTAssertEqual(list.popFirst(), 2)
    XCTAssertTrue(list.append(4))
    XCTAssertEqual(list.popFirst(), 3)
    XCTAssertEqual(list.popFirst(), 4)
    XCTAssertNil(list.popFirst())
  }

  func testAttachReopensFormattedState() {
    let (list, words) = makeList(capacity: 4)
    defer { words.deallocate() }

    XCTAssertTrue(list.append(8))
    XCTAssertTrue(list.append(9))
    XCTAssertEqual(list.popFirst(), 8)
    XCTAssertTrue(list.append(10))

    let attached = PumpObjectList(attaching: words)!
    XCTAssertEqual(attached.capacity, 4)
    XCTAssertEqual(attached.count, 2)
    XCTAssertEqual(attached.popFirst(), 9)
    XCTAssertEqual(attached.popFirst(), 10)
    XCTAssertNil(attached.popFirst())
  }

  func testHostedStoreUsesExactObjectGeometry() {
    let store = PumpObjectListStore(capacity: 5)!
    XCTAssertEqual(store.list.capacity, 5)
    for index in 0..<5 {
      XCTAssertTrue(store.list.append(UInt64(index)))
    }
    XCTAssertFalse(store.list.append(5))
    for index in 0..<5 {
      XCTAssertEqual(store.list.popFirst(), UInt64(index))
    }
  }
}
