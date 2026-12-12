import TarwinNetIPv6
import XCTest
@testable import TarwinNet

final class PumpTrafficMarksTests: XCTestCase {
  private func withMarks<R>(
    connections: Int, listeners: Int,
    _ body: (PumpTrafficMarks, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef,
      count: PumpTrafficMarks.storageWords(connections: connections, listeners: listeners)!)
    return words.withUnsafeMutableBufferPointer { storage in
      guard let marks = PumpTrafficMarks(
        formatting: storage, connections: connections, listeners: listeners)
      else { fatalError("valid traffic-mark storage rejected") }
      return body(marks, storage)
    }
  }

  func testPresenceIdempotenceAndRemoval() {
    withMarks(connections: 4, listeners: 4) { marks, _ in
      let connection: UInt64 = 17
      let listener = UInt64(1) << 63 | 17
      XCTAssertFalse(marks.contains(connection))
      XCTAssertTrue(marks.insert(connection))
      XCTAssertTrue(marks.insert(connection))
      XCTAssertTrue(marks.insert(listener))
      XCTAssertTrue(marks.contains(connection))
      XCTAssertTrue(marks.contains(listener))
      XCTAssertEqual(marks.count, 2)
      XCTAssertFalse(marks.remove(18))
      XCTAssertTrue(marks.remove(connection))
      XCTAssertFalse(marks.contains(connection))
      XCTAssertTrue(marks.contains(listener))
      XCTAssertEqual(marks.count, 1)
    }
  }

  func testFullImageRefusesUnknownMembershipWithoutEviction() {
    withMarks(connections: 1, listeners: 1) { marks, _ in
      let connection: UInt64 = 1
      let listener = UInt64(1) << 63 | 1
      XCTAssertTrue(marks.insert(connection))
      XCTAssertTrue(marks.insert(listener))
      XCTAssertFalse(marks.insert(2), "fixed owner memory does not evict or grow")
      XCTAssertEqual(marks.count, 2)
      XCTAssertTrue(marks.contains(connection))
      XCTAssertTrue(marks.contains(listener))
      XCTAssertFalse(marks.contains(2))
    }
  }

  func testAttachmentPreservesMembershipAcrossOwnerHandoff() {
    withMarks(connections: 8, listeners: 8) { marks, storage in
      let live: [UInt64] = [3, 9, UInt64(1) << 63 | 4]
      for id in live { XCTAssertTrue(marks.insert(id)) }
      guard let attached = PumpTrafficMarks(attaching: storage)
      else { return XCTFail("formatted traffic-mark memory rejected") }
      for id in live { XCTAssertTrue(attached.contains(id)) }
      XCTAssertEqual(attached.count, live.count)
    }
  }

  func testChurnAgreesWithSetOracle() {
    withMarks(connections: 32, listeners: 32) { marks, _ in
      var oracle = Set<UInt64>()
      var random = SystemRandomNumberGenerator()
      for _ in 0..<600 {
        let base = UInt64.random(in: 0..<40, using: &random)
        let id = base % 2 == 0 ? base : UInt64(1) << 63 | base
        if Bool.random(using: &random) {
          XCTAssertTrue(marks.insert(id))
          oracle.insert(id)
        } else {
          XCTAssertEqual(marks.remove(id), oracle.remove(id) != nil)
        }
        XCTAssertEqual(marks.count, oracle.count)
        if let probe = oracle.randomElement() {
          XCTAssertTrue(marks.contains(probe))
        }
      }
    }
  }

  func testMovePreservesEveryMember() {
    withMarks(connections: 8, listeners: 8) { source, _ in
      let live: [UInt64] = [1, 2, UInt64(1) << 63 | 1, UInt64(1) << 63 | 8]
      for id in live { XCTAssertTrue(source.insert(id)) }
      withMarks(connections: 8, listeners: 8) { destination, _ in
        XCTAssertTrue(source.move(into: destination))
        XCTAssertEqual(source.count, 0)
        XCTAssertEqual(destination.count, live.count)
        for id in live { XCTAssertTrue(destination.contains(id)) }
      }
    }
  }
}
