import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class TxPinTableTests: XCTestCase {
  private func withTable(capacity: Int, _ body: (TxPinTable) -> Void) {
    guard let needed = TxPinTable.storageWords(capacity: capacity) else {
      return XCTFail("transmit pin storage was refused")
    }
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      guard let table = TxPinTable(formatting: storage, capacity: capacity) else {
        return XCTFail("transmit pin formatting was refused")
      }
      body(table)
      XCTAssertNotNil(TxPinTable(attaching: storage))
    }
  }

  func testPoolAndReferencedPinsKeepTheirOwnNamespacesAndMetadata() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(
        table.insertPool(
          token: 1, slot: 3, flow: 20, offloads: 2, segmentSize: 1460, vlanTag: 0xa064))
      XCTAssertTrue(
        table.insertReferenced(
          token: 2, external: 1, flow: 30, scatterVectors: 0,
          offloads: 4, segmentSize: 1200, vlanTag: 0x2065))
      XCTAssertTrue(table.containsExternal(1))
      XCTAssertFalse(table.containsExternal(2))

      let pool = table.entry(1)
      XCTAssertEqual(pool?.kind, .pool)
      XCTAssertEqual(pool?.poolSlot, 3)
      XCTAssertEqual(pool?.flow, 20)
      XCTAssertEqual(pool?.offloads, 2)
      XCTAssertEqual(pool?.segmentSize, 1460)
      XCTAssertEqual(pool?.vlanTag, 0xa064)
      XCTAssertEqual(pool?.external, 0)

      let referenced = table.entry(2)
      XCTAssertEqual(referenced?.kind, .referenced)
      XCTAssertNil(referenced?.poolSlot)
      XCTAssertEqual(referenced?.external, 1)
      XCTAssertEqual(referenced?.flow, 30)
      XCTAssertEqual(referenced?.scatterVectors, 0)
      XCTAssertEqual(referenced?.vlanTag, 0x2065)

      XCTAssertFalse(table.insertPool(token: 1, slot: 4, flow: 21, offloads: 0, segmentSize: 0))
      XCTAssertFalse(
        table.insertReferenced(
          token: 3, external: 1, flow: 31, scatterVectors: 0,
          offloads: 0, segmentSize: 0))
      XCTAssertEqual(table.count, 2)

      XCTAssertEqual(table.remove(1)?.poolSlot, 3)
      XCTAssertNil(table.entry(1))
      XCTAssertTrue(table.containsExternal(1))
      XCTAssertEqual(table.remove(2)?.external, 1)
      XCTAssertFalse(table.containsExternal(1))
      XCTAssertNil(table.remove(1))
    }
  }

  func testFullTableRefusesOnlyANewPinAndDeletionKeepsEveryProbe() {
    withTable(capacity: 64) { table in
      for index in 0..<64 {
        if index % 2 == 0 {
          XCTAssertTrue(
            table.insertPool(
              token: UInt64(index + 1), slot: index, flow: UInt64(index + 100),
              offloads: 0, segmentSize: 0))
        } else {
          XCTAssertTrue(
            table.insertReferenced(
              token: UInt64(index + 1), external: UInt64(index + 1),
              flow: UInt64(index + 100), scatterVectors: UInt32(index % 3),
              offloads: 2, segmentSize: 1460))
        }
      }
      XCTAssertEqual(table.count, 64)
      XCTAssertFalse(table.insertPool(token: 65, slot: 0, flow: 200, offloads: 0, segmentSize: 0))
      XCTAssertNotNil(table.remove(1))
      XCTAssertTrue(table.insertPool(token: 65, slot: 0, flow: 200, offloads: 0, segmentSize: 0))
      XCTAssertNotNil(table.remove(65))
      XCTAssertTrue(table.insertPool(token: 1, slot: 0, flow: 100, offloads: 0, segmentSize: 0))

      for index in stride(from: 0, to: 64, by: 3) {
        XCTAssertNotNil(table.remove(UInt64(index + 1)))
      }
      for index in 0..<64 {
        XCTAssertEqual(table.entry(UInt64(index + 1)) != nil, index % 3 != 0)
        if index % 2 == 1 {
          XCTAssertEqual(table.containsExternal(UInt64(index + 1)), index % 3 != 0)
        }
      }
    }
  }

  func testFormattingRejectsBadGeometryAndShortStorage() {
    XCTAssertNil(TxPinTable.storageWords(capacity: 0))
    XCTAssertNil(TxPinTable.storageWords(capacity: TxPinTable.capacityLimit + 1))
    guard let needed = TxPinTable.storageWords(capacity: 2) else {
      return XCTFail("transmit pin storage was refused")
    }
    var short = [UInt64](repeating: 0, count: needed - 1)
    short.withUnsafeMutableBufferPointer {
      XCTAssertNil(TxPinTable(formatting: $0, capacity: 2))
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Dispatch and completion are keyed-index operations: unrelated packets
  /// waiting in the interface cannot make one pin proportionally slower.
  func testPinAccessCostDoesNotGrowWithUnrelatedPins() {
    func measure(capacity: Int) -> Double {
      var result = 0.0
      withTable(capacity: capacity) { table in
        for held in 0..<(capacity - 1) {
          XCTAssertTrue(
            table.insertPool(
              token: UInt64(held + 1), slot: held, flow: UInt64(held + 1),
              offloads: 0, segmentSize: 0))
        }
        let rounds = 100_000
        var best = UInt64.max
        var sink: UInt64 = 0
        var ok = true
        for round in 0..<5 {
          let start = Self.nanoseconds()
          for iteration in 0..<rounds {
            let token = UInt64(iteration + round) &+ (UInt64(1) << 40)
            ok = table.insertPool(
              token: token, slot: 1, flow: 99, offloads: 0, segmentSize: 0) && ok
            sink &+= table.entry(token)?.flow ?? 0
            ok = table.remove(token) != nil && ok
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(sink, UInt64(rounds * 5) * 99)
        result = Double(best) / Double(rounds)
      }
      return result
    }
    let small = measure(capacity: 16)
    let large = measure(capacity: 4096)
    print("TxPinTable access ns: 16 pins \(small), 4096 pins \(large)")
    XCTAssertLessThanOrEqual(large, small * 3 + 50)
  }
}
