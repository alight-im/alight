import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed dirty-readiness queue behavior. The oracle shape is the hosted set
/// plus drain copy the worker used before integration, with one additional
/// honest order guarantee: first invalidation is rendered first.
final class EndpointSignalDirtyTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, _ body: (EndpointSignalDirtyTable, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: EndpointSignalDirtyTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointSignalDirtyTable(formatting: storage, capacity: capacity)!, storage)
    }
  }

  func testDeduplicatedFifoZeroKeyCapacityAndAttach() {
    withTable(capacity: 2) { table, storage in
      XCTAssertTrue(table.insert(0))
      XCTAssertTrue(table.insert(7))
      XCTAssertTrue(table.insert(7), "re-marking an already dirty endpoint is idempotent")
      XCTAssertEqual(table.count, 2)
      XCTAssertFalse(table.insert(9), "a third distinct endpoint cannot fit two records")
      let attached = EndpointSignalDirtyTable(attaching: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached?.popFirst(), 0)
      XCTAssertEqual(attached?.popFirst(), 7)
      XCTAssertNil(attached?.popFirst())
      XCTAssertTrue(attached?.isEmpty == true)
    }
  }

  func testMiddleHeadAndTailRemovalPreserveRemainingOrder() {
    withTable(capacity: 8) { table, _ in
      for key in [UInt64(1), 2, 3, 4, 5] { XCTAssertTrue(table.insert(key)) }
      XCTAssertTrue(table.remove(3), "middle removal")
      XCTAssertTrue(table.remove(1), "head removal")
      XCTAssertTrue(table.remove(5), "tail removal")
      XCTAssertFalse(table.remove(3))
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(table.popFirst(), 2)
      XCTAssertEqual(table.popFirst(), 4)
      XCTAssertNil(table.popFirst())

      for key in [UInt64(6), 7, 8] { XCTAssertTrue(table.insert(key)) }
      XCTAssertTrue(table.remove(7))
      XCTAssertTrue(table.insert(7), "a removed endpoint can be dirtied again")
      XCTAssertEqual(table.popFirst(), 6)
      XCTAssertEqual(table.popFirst(), 8)
      XCTAssertEqual(table.popFirst(), 7)
    }
  }

  func testMovePreservesOrderAndChurnAgreesWithOracle() {
    withTable(capacity: 16) { table, _ in
      var oracle: [UInt64] = []
      var random: UInt64 = 0x9e37_79b9_7f4a_7c15
      func next() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
      }
      for _ in 0..<5_000 {
        let key = next() % 24
        switch next() % 4 {
        case 0, 1:
          if oracle.contains(key) {
            XCTAssertTrue(table.insert(key))
          } else if oracle.count == 16 {
            XCTAssertFalse(table.insert(key))
          } else {
            XCTAssertTrue(table.insert(key))
            oracle.append(key)
          }
        case 2:
          if let index = oracle.firstIndex(of: key) {
            oracle.remove(at: index)
            XCTAssertTrue(table.remove(key))
          } else {
            XCTAssertFalse(table.remove(key))
          }
        default:
          XCTAssertEqual(table.contains(key), oracle.contains(key))
        }
        XCTAssertEqual(table.count, oracle.count)
      }

      var destinationWords = [UInt64](
        repeating: 0, count: EndpointSignalDirtyTable.storageWords(capacity: 16)!)
      destinationWords.withUnsafeMutableBufferPointer { storage in
        let destination = EndpointSignalDirtyTable(formatting: storage, capacity: 16)!
        XCTAssertTrue(table.move(into: destination))
        XCTAssertTrue(table.isEmpty)
        for expected in oracle {
          XCTAssertEqual(destination.popFirst(), expected)
        }
        XCTAssertNil(destination.popFirst())
      }
    }
  }
}
