import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed endpoint-local records (decision NET-148). The oracle shape is the
/// collection of sets and the last-rendered dictionary the worker used before
/// integration: exact flags, exact presence of an all-zero rendered bit word,
/// replacement in the same record and explicit removal.
final class EndpointLocalStateTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, _ body: (EndpointLocalStateTable, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: EndpointLocalStateTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointLocalStateTable(formatting: storage, capacity: capacity)!, storage)
    }
  }

  func testCompleteStateRoundTripsExactlyThroughAttach() {
    withTable(capacity: 2) { table, storage in
      let state = EndpointLocalState(background: true, readShut: true, lastSignaled: 0)
      XCTAssertTrue(table.set(state, for: 77))
      XCTAssertEqual(table.state(of: 77), state)
      let attached = EndpointLocalStateTable(attaching: storage)
      XCTAssertEqual(attached?.state(of: 77), state)
      XCTAssertEqual(attached?.state(of: 77)?.lastSignaled, 0,
        "a rendered zero word is presence, not the never-rendered default")
    }
  }

  func testCapacityReplacementRemovalMoveAndChurnOracle() {
    withTable(capacity: 8) { table, _ in
      var oracle: [UInt64: EndpointLocalState] = [:]
      var random: UInt64 = 0x9e37_79b9_7f4a_7c15
      func next() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
      }
      for _ in 0..<5_000 {
        let key = next() % 12
        switch next() % 4 {
        case 0, 1:
          let value = EndpointLocalState(
            background: next() % 2 == 0,
            readShut: next() % 2 == 0,
            lastSignaled: next() % 3 == 0 ? nil : UInt32(truncatingIfNeeded: next()))
          if oracle[key] == nil && oracle.count == 8 {
            XCTAssertFalse(table.set(value, for: key))
          } else {
            XCTAssertTrue(table.set(value, for: key))
            oracle[key] = value.isEmpty ? nil : value
            table[key] = value.isEmpty ? nil : value
          }
        case 2:
          XCTAssertEqual(table.remove(key), oracle.removeValue(forKey: key) != nil)
        default:
          XCTAssertEqual(table.state(of: key), oracle[key])
        }
        XCTAssertEqual(table.count, oracle.count)
      }

      var largerWords = [UInt64](
        repeating: 0, count: EndpointLocalStateTable.storageWords(capacity: 16)!)
      largerWords.withUnsafeMutableBufferPointer { storage in
        let destination = EndpointLocalStateTable(formatting: storage, capacity: 16)!
        XCTAssertTrue(table.move(into: destination))
        XCTAssertEqual(table.count, 0)
        for key in 0..<UInt64(12) {
          XCTAssertEqual(destination.state(of: key), oracle[key])
        }
      }
    }
  }
}
