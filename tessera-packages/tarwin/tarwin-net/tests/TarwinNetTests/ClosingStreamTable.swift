import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class ClosingStreamTableTests: XCTestCase {
  private struct Record: Equatable {
    var deadline: UInt64
    var application: UInt64
    var session: UInt64
  }

  private func withTable<R>(capacity: Int, _ body: (ClosingStreamTable) -> R) -> R {
    var words = [UInt64](repeating: 0, count: ClosingStreamTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(ClosingStreamTable(formatting: $0, capacity: capacity)!)
    }
  }

  func testAgreesWithADictionaryThroughChurn() {
    withTable(capacity: 64) { table in
      var oracle: [UInt64: Record] = [:]
      var random: UInt64 = 29
      func next() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
      }
      for _ in 0..<10_000 {
        let key = next() % 100
        let record = Record(deadline: next() % 1_000, application: next() % 7, session: next() % 11)
        switch next() % 5 {
        case 0:
          XCTAssertEqual(table.forget(key), oracle.removeValue(forKey: key) != nil)
        case 1:
          XCTAssertEqual(
            table.setDeadline(key, to: record.deadline), oracle[key] != nil)
          if oracle[key] != nil { oracle[key]!.deadline = record.deadline }
        default:
          let admitted = table.track(
            connection: key, deadline: record.deadline, application: record.application,
            session: record.session)
          if oracle[key] == nil && oracle.count == 64 {
            XCTAssertFalse(admitted)
          } else {
            XCTAssertTrue(admitted)
            oracle[key] = record
          }
        }
        XCTAssertEqual(table.count, oracle.count)
        XCTAssertEqual(table.deadline(of: key), oracle[key]?.deadline)
        XCTAssertEqual(table.application(of: key), oracle[key]?.application)
        XCTAssertEqual(table.session(of: key), oracle[key]?.session)
      }
      for key in 0..<UInt64(100) {
        XCTAssertEqual(table.deadline(of: key), oracle[key]?.deadline)
        XCTAssertEqual(table.application(of: key), oracle[key]?.application)
        XCTAssertEqual(table.session(of: key), oracle[key]?.session)
        XCTAssertEqual(table.contains(key), oracle[key] != nil)
      }
    }
  }

  func testForEachVisitsEveryRecordExactlyOnce() {
    withTable(capacity: 32) { table in
      var expected: [UInt64: Record] = [:]
      for key in 1..<UInt64(30) {
        XCTAssertTrue(table.track(connection: key, deadline: key * 10, application: key % 3, session: key + 40))
        expected[key] = Record(deadline: key * 10, application: key % 3, session: key + 40)
      }
      var seen: [UInt64: Record] = [:]
      table.forEach { connection, deadline, application, session in
        XCTAssertNil(seen[connection], "one visit per connection")
        seen[connection] = Record(deadline: deadline, application: application, session: session)
      }
      XCTAssertEqual(seen, expected)
    }
  }

  func testMovingKeepsEveryRecordAndStorageIsValidated() {
    withTable(capacity: 2) { small in
      withTable(capacity: 5) { large in
        XCTAssertTrue(small.track(connection: 4, deadline: 40, application: 2, session: 14))
        XCTAssertTrue(small.track(connection: 9, deadline: 90, application: 1, session: 19))
        XCTAssertFalse(small.track(connection: 10, deadline: 0, application: 0))
        XCTAssertTrue(
          small.track(connection: 9, deadline: 91, application: 3, session: 29),
          "replacing a held key never needs more room")
        XCTAssertFalse(small.move(into: small))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertNil(small.deadline(of: 4))
        XCTAssertEqual(large.count, 2)
        XCTAssertEqual(large.deadline(of: 4), 40)
        XCTAssertEqual(large.application(of: 4), 2)
        XCTAssertEqual(large.session(of: 4), 14)
        XCTAssertEqual(large.deadline(of: 9), 91)
        XCTAssertEqual(large.application(of: 9), 3)
        XCTAssertEqual(large.session(of: 9), 29)
      }
    }
  }

  func testAttachingRejectsForeignStorage() {
    withTable(capacity: 4) { table in
      XCTAssertTrue(table.track(connection: 1, deadline: 2, application: 3))
      var oneValueWords = [UInt64](
        repeating: 0, count: TcpStateTable.storageWords(capacity: 4)!)
      oneValueWords.withUnsafeMutableBufferPointer { storage in
        _ = TcpStateTable(formatting: storage, capacity: 4)
        XCTAssertNil(
          ClosingStreamTable(attaching: storage),
          "a one-value word map is not closing-stream storage")
      }
    }
  }

  func testHostedOwnerGrowsWithoutLosingRecords() {
    var owner = ClosingStreamMap()
    var oracle: [UInt64: Record] = [:]
    for key in 0..<UInt64(600) {
      owner.track(connection: key, deadline: key &+ 100, application: key % 5, session: key &+ 200)
      oracle[key] = Record(deadline: key &+ 100, application: key % 5, session: key &+ 200)
    }
    XCTAssertEqual(owner.count, oracle.count)
    for key in 0..<UInt64(600) {
      XCTAssertEqual(owner.deadline(of: key), oracle[key]?.deadline)
      XCTAssertEqual(owner.application(of: key), oracle[key]?.application)
      XCTAssertEqual(owner.session(of: key), oracle[key]?.session)
    }
    for key in stride(from: 0, to: UInt64(600), by: 2) {
      XCTAssertTrue(owner.forget(key))
      oracle.removeValue(forKey: key)
    }
    XCTAssertEqual(owner.count, oracle.count)
    var visited = 0
    for entry in owner.snapshot() {
      XCTAssertEqual(entry.deadline, oracle[entry.connection]?.deadline)
      XCTAssertEqual(entry.application, oracle[entry.connection]?.application)
      XCTAssertEqual(entry.session, oracle[entry.connection]?.session)
      visited += 1
    }
    XCTAssertEqual(visited, oracle.count)
  }
}

final class ClosingStreamSnapshotTests: XCTestCase {
  func testWholeRecordsRetainFifoOrderThroughCircularSlots() {
    let needed = ClosingStreamSnapshot.storageWords(capacity: 2)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    defer { words.deallocate() }
    let snapshot = ClosingStreamSnapshot(formatting: words, capacity: 2)!

    XCTAssertTrue(snapshot.append(connection: 1, deadline: 10, application: 100, session: 1_000))
    XCTAssertTrue(snapshot.append(connection: 2, deadline: 20, application: 200, session: 2_000))
    XCTAssertFalse(snapshot.append(connection: 3, deadline: 30, application: 300, session: 3_000))
    let first = snapshot.popFirst()
    XCTAssertEqual(first?.connection, 1)
    XCTAssertEqual(first?.deadline, 10)
    XCTAssertEqual(first?.application, 100)
    XCTAssertEqual(first?.session, 1_000)
    XCTAssertTrue(snapshot.append(connection: 3, deadline: 30, application: 300, session: 3_000))
    let second = snapshot.popFirst()
    XCTAssertEqual(second?.connection, 2)
    XCTAssertEqual(second?.deadline, 20)
    XCTAssertEqual(second?.application, 200)
    XCTAssertEqual(second?.session, 2_000)
    let third = snapshot.popFirst()
    XCTAssertEqual(third?.connection, 3)
    XCTAssertEqual(third?.deadline, 30)
    XCTAssertEqual(third?.application, 300)
    XCTAssertEqual(third?.session, 3_000)
    XCTAssertNil(snapshot.popFirst())
  }

  func testAttachReopensAndHostedStoreUsesConnectionGeometry() {
    let store = ClosingStreamSnapshotStore(capacity: 4)!
    XCTAssertTrue(store.snapshot.append(connection: 8, deadline: 80, application: 800, session: 8_000))
    let attached = ClosingStreamSnapshot(attaching: store.words)!
    XCTAssertEqual(attached.capacity, 4)
    XCTAssertEqual(attached.count, 1)
    let record = attached.popFirst()
    XCTAssertEqual(record?.connection, 8)
    XCTAssertEqual(record?.deadline, 80)
    XCTAssertEqual(record?.application, 800)
    XCTAssertEqual(record?.session, 8_000)
    XCTAssertNil(attached.popFirst())
  }
}

final class ClosingStreamTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testTrackingCostDoesNotGrowWithTheOrphansHeld() {
    func measure(orphans: Int) -> UInt64 {
      var words = [UInt64](repeating: 0, count: ClosingStreamTable.storageWords(capacity: orphans)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let table = ClosingStreamTable(formatting: storage, capacity: orphans)!
        for n in 0..<UInt64(orphans) {
          XCTAssertTrue(table.track(connection: n, deadline: n, application: n % 5))
        }
        var best = UInt64.max
        var held: UInt64 = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<100_000 {
            let key = UInt64(round % orphans)
            XCTAssertTrue(table.setDeadline(key, to: UInt64(round)))
            if table.deadline(of: key) != nil { held &+= 1 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(held, 500_000)
        XCTAssertEqual(table.count, orphans)
        return best
      }
    }
    let sparse = measure(orphans: 64)
    let dense = measure(orphans: 131_072)
    print("closing-stream sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "closing tracking grew from \(sparse) to \(dense) ns with orphans held")
  }
}
