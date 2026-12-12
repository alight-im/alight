import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class PumpSignalTableTests: XCTestCase {
  private func withTable<R>(capacity: Int, _ body: (PumpSignalTable) -> R) -> R {
    var words = [UInt64](repeating: 0, count: PumpSignalTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(PumpSignalTable(formatting: $0, capacity: capacity)!)
    }
  }

  func testRepeatedMarksCostOneRecord() {
    withTable(capacity: 8) { table in
      for _ in 0..<1_000 {
        XCTAssertTrue(table.mark(7, mask: PumpSignalTable.connectionMask))
        XCTAssertTrue(table.mark(7, mask: PumpSignalTable.sessionMask))
      }
      XCTAssertEqual(table.count, 1, "packet-count repetition never grows storage")
      XCTAssertEqual(
        table.mask(of: 7), PumpSignalTable.connectionMask | PumpSignalTable.sessionMask)
      XCTAssertEqual(table.mask(of: 8), 0)
    }
  }

  func testKindsOfOneNumericIdShareOneRecord() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.mark(3, mask: PumpSignalTable.connectionMask))
      XCTAssertTrue(table.mark(3, mask: PumpSignalTable.datagramMask))
      XCTAssertTrue(table.mark(3, mask: PumpSignalTable.rawMask))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(
        table.mask(of: 3),
        PumpSignalTable.connectionMask | PumpSignalTable.datagramMask | PumpSignalTable.rawMask)
    }
  }

  func testAgreesWithASetThroughChurn() {
    withTable(capacity: 64) { table in
      var oracle: [UInt64: UInt64] = [:]
      let masks = [
        PumpSignalTable.connectionMask, PumpSignalTable.listenerMask, PumpSignalTable.sessionMask,
        PumpSignalTable.datagramMask, PumpSignalTable.rawMask,
      ]
      var random: UInt64 = 41
      func next() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
      }
      for _ in 0..<10_000 {
        let id = next() % 100
        let mask = masks[Int(next() % UInt64(masks.count))]
        let admitted = table.mark(id, mask: mask)
        if oracle[id] == nil && oracle.count == 64 {
          XCTAssertFalse(admitted)
        } else {
          XCTAssertTrue(admitted)
          oracle[id] = (oracle[id] ?? 0) | mask
        }
        XCTAssertEqual(table.count, oracle.count)
        XCTAssertEqual(table.mask(of: id), oracle[id] ?? 0)
      }
      var visited: [UInt64: UInt64] = [:]
      table.forEach { id, mask in
        XCTAssertNil(visited[id], "one visit per object")
        visited[id] = mask
      }
      XCTAssertEqual(visited, oracle)
    }
  }

  func testFullTableStillMarksAHeldId() {
    withTable(capacity: 2) { table in
      XCTAssertTrue(table.mark(1, mask: PumpSignalTable.connectionMask))
      XCTAssertTrue(table.mark(2, mask: PumpSignalTable.connectionMask))
      XCTAssertFalse(table.mark(3, mask: PumpSignalTable.connectionMask))
      XCTAssertTrue(
        table.mark(2, mask: PumpSignalTable.listenerMask),
        "a held id never needs more room for another kind")
      XCTAssertEqual(
        table.mask(of: 2), PumpSignalTable.connectionMask | PumpSignalTable.listenerMask)
    }
  }

  func testUnmarkDropsOnlyTheRetiredKindAndFreesEmptyRecords() {
    withTable(capacity: 2) { table in
      XCTAssertTrue(table.mark(7, mask: PumpSignalTable.connectionMask))
      XCTAssertTrue(table.mark(7, mask: PumpSignalTable.sessionMask))
      XCTAssertTrue(table.mark(8, mask: PumpSignalTable.rawMask))
      XCTAssertTrue(table.unmark(7, mask: PumpSignalTable.connectionMask))
      XCTAssertEqual(table.mask(of: 7), PumpSignalTable.sessionMask)
      XCTAssertEqual(table.count, 2)
      XCTAssertTrue(table.unmark(7, mask: PumpSignalTable.sessionMask))
      XCTAssertEqual(table.mask(of: 7), 0)
      XCTAssertEqual(table.count, 1)
      XCTAssertTrue(
        table.mark(9, mask: PumpSignalTable.datagramMask),
        "the retired object's record is capacity again")
      XCTAssertFalse(table.unmark(7, mask: PumpSignalTable.rawMask))
    }
  }

  func testRemoveAllDropsEveryMarkAndKeepsCapacity() {
    withTable(capacity: 16) { table in
      for id in 0..<UInt64(15) { XCTAssertTrue(table.mark(id, mask: PumpSignalTable.rawMask)) }
      XCTAssertEqual(table.count, 15)
      table.removeAll()
      XCTAssertEqual(table.count, 0)
      XCTAssertTrue(table.isEmpty)
      for id in 0..<UInt64(15) { XCTAssertEqual(table.mask(of: id), 0) }
      for id in 0..<UInt64(15) {
        XCTAssertTrue(
          table.mark(id, mask: PumpSignalTable.datagramMask),
          "the emptied table holds its capacity again")
      }
      XCTAssertEqual(table.count, 15)
    }
  }

  func testMovingKeepsEveryMark() {
    withTable(capacity: 2) { small in
      withTable(capacity: 5) { large in
        XCTAssertTrue(small.mark(4, mask: PumpSignalTable.connectionMask))
        XCTAssertTrue(small.mark(4, mask: PumpSignalTable.sessionMask))
        XCTAssertTrue(small.mark(9, mask: PumpSignalTable.listenerMask))
        XCTAssertFalse(small.move(into: small))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertEqual(large.count, 2)
        XCTAssertEqual(
          large.mask(of: 4), PumpSignalTable.connectionMask | PumpSignalTable.sessionMask)
        XCTAssertEqual(large.mask(of: 9), PumpSignalTable.listenerMask)
      }
    }
  }

  func testHostedOwnerGrowsAndDrainsTheExactSet() {
    var owner = PumpSignalMarks()
    var oracle: Set<PumpSignalObject> = []
    var random: UInt64 = 7
    func next() -> UInt64 {
      random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return random >> 33
    }
    for _ in 0..<4_000 {
      let id = next() % 300
      let object: PumpSignalObject
      switch next() % 5 {
      case 0: object = .connection(id)
      case 1: object = .listener(id)
      case 2: object = .session(id)
      case 3: object = .datagram(id)
      default: object = .raw(id)
      }
      owner.insert(object)
      oracle.insert(object)
    }
    XCTAssertFalse(owner.isEmpty)
    XCTAssertEqual(owner.drain(), oracle)
    XCTAssertTrue(owner.isEmpty)
    XCTAssertEqual(owner.drain(), [], "a drained owner holds no fact")
  }
}

final class PumpSignalTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testMarkingCostDoesNotGrowWithTheObjectsMarked() {
    func measure(objects: Int) -> UInt64 {
      var words = [UInt64](repeating: 0, count: PumpSignalTable.storageWords(capacity: objects)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let table = PumpSignalTable(formatting: storage, capacity: objects)!
        var best = UInt64.max
        var held: UInt64 = 0
        for _ in 0..<5 {
          table.removeAll()
          let start = Self.nanoseconds()
          for round in 0..<131_072 {
            let id = UInt64(round % objects)
            XCTAssertTrue(table.mark(id, mask: PumpSignalTable.connectionMask))
            if table.mask(of: id) != 0 { held &+= 1 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(held, 655_360)
        XCTAssertEqual(table.count, objects)
        return best
      }
    }
    let sparse = measure(objects: 64)
    let dense = measure(objects: 131_072)
    print("pump-signal sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "readiness marks grew from \(sparse) to \(dense) ns with objects marked")
  }
}
