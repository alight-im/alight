import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed session subflow bindings (decision NET-163). Order is attach
/// order: service, control emission and reinjection revisit subflows in the
/// same sequence the growing tuple array preserved.
final class MpSubflowBindingsTests: XCTestCase {
  private func entries(_ bindings: MpSubflowBindings) -> [(subflow: UInt64, connection: UInt64)] {
    var out: [(subflow: UInt64, connection: UInt64)] = []
    bindings.forEach { subflow, connection in
      out.append((subflow: subflow, connection: connection))
    }
    return out
  }

  func testAttachLookupAndOrder() {
    var bindings = MpSubflowBindings()
    XCTAssertTrue(bindings.insert(subflow: 7, connection: 70))
    XCTAssertTrue(bindings.insert(subflow: 2, connection: 20))
    XCTAssertTrue(bindings.insert(subflow: 9, connection: 90))
    XCTAssertEqual(bindings.count, 3)
    XCTAssertFalse(bindings.isEmpty)
    XCTAssertTrue(bindings.contains(subflow: 2))
    XCTAssertFalse(bindings.contains(subflow: 3))
    XCTAssertEqual(bindings.connection(forSubflow: 9), 90)
    XCTAssertNil(bindings.connection(forSubflow: 3))
    XCTAssertEqual(bindings.first?.subflow, 7)
    XCTAssertEqual(bindings.first?.connection, 70)
    XCTAssertEqual(bindings.maximumSubflow, 9)
    XCTAssertEqual(
      entries(bindings).map { $0.subflow }, [7, 2, 9])
    XCTAssertEqual(
      entries(bindings).map { $0.connection }, [70, 20, 90])
  }

  func testDuplicatesAreRefusedWholeAndZeroIsOrdinary() {
    var bindings = MpSubflowBindings()
    XCTAssertTrue(bindings.insert(subflow: 7, connection: 70))
    XCTAssertFalse(bindings.insert(subflow: 7, connection: 71))
    XCTAssertFalse(bindings.insert(subflow: 8, connection: 70))
    XCTAssertTrue(bindings.insert(subflow: 0, connection: 71))
    XCTAssertTrue(bindings.insert(subflow: 8, connection: 0))
    XCTAssertEqual(bindings.count, 3)
    XCTAssertEqual(bindings.connection(forSubflow: 7), 70)
    XCTAssertEqual(bindings.connection(forSubflow: 0), 71)
  }

  func testRemovalPreservesSurvivorOrder() {
    var bindings = MpSubflowBindings()
    for index: UInt64 in 1...5 {
      XCTAssertTrue(bindings.insert(subflow: index * 10, connection: index))
    }
    XCTAssertTrue(bindings.remove(connection: 2))
    XCTAssertTrue(bindings.remove(connection: 4))
    XCTAssertEqual(entries(bindings).map { $0.connection }, [1, 3, 5])
    XCTAssertTrue(bindings.remove(connection: 1))
    XCTAssertTrue(bindings.remove(connection: 5))
    XCTAssertTrue(bindings.remove(connection: 3))
    XCTAssertEqual(bindings.count, 0)
    XCTAssertTrue(bindings.isEmpty)
    XCTAssertNil(bindings.first)
    XCTAssertNil(bindings.maximumSubflow)
    XCTAssertFalse(bindings.remove(connection: 3))
  }

  func testFixedGeometryIsThePipeSubflowBound() {
    var bindings = MpSubflowBindings()
    for index in 0..<MpSubflowBindings.capacity {
      XCTAssertTrue(bindings.insert(subflow: UInt64(index + 1), connection: UInt64(1000 + index)))
    }
    XCTAssertEqual(bindings.count, MpSubflowList.capacity)
    XCTAssertFalse(bindings.insert(subflow: 10_000, connection: 10_000))
    XCTAssertTrue(bindings.remove(connection: 1000))
    XCTAssertTrue(bindings.insert(subflow: 10_000, connection: 10_000))
    XCTAssertEqual(bindings.connection(forSubflow: 10_000), 10_000)
  }

  func testChurnAgreesWithAnArrayOracle() {
    var bindings = MpSubflowBindings()
    var oracle: [(subflow: UInt64, connection: UInt64)] = []
    var random: UInt64 = 17
    func next() -> UInt64 {
      random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return random >> 33
    }
    for _ in 0..<2_000 {
      if oracle.count < MpSubflowBindings.capacity, next() % 3 != 0 || oracle.isEmpty {
        let subflow = next() % 128 + 1
        let connection = next() % 128 + 1
        let expected = !oracle.contains { $0.subflow == subflow || $0.connection == connection }
        XCTAssertEqual(bindings.insert(subflow: subflow, connection: connection), expected)
        if expected { oracle.append((subflow: subflow, connection: connection)) }
      } else {
        let connection = next() % 128 + 1
        let expected = oracle.contains { $0.connection == connection }
        XCTAssertEqual(bindings.remove(connection: connection), expected)
        oracle.removeAll { $0.connection == connection }
      }
      XCTAssertEqual(bindings.count, oracle.count)
      XCTAssertEqual(entries(bindings).map { $0.subflow }, oracle.map { $0.subflow })
      XCTAssertEqual(entries(bindings).map { $0.connection }, oracle.map { $0.connection })
    }
  }
}
