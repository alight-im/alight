import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class TcpStateTableTests: XCTestCase {
  private let states: [TcpState] = [
    .idle, .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2, .closing,
    .lastAck, .timeWait, .closed, .reset, .timedOut,
  ]

  private func withTable<R>(capacity: Int, _ body: (TcpStateTable) -> R) -> R {
    var words = [UInt64](repeating: 0, count: TcpStateTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(TcpStateTable(formatting: $0, capacity: capacity)!)
    }
  }

  func testAgreesWithADictionaryThroughChurn() {
    withTable(capacity: 64) { table in
      var oracle: [UInt64: TcpState] = [:]
      var random: UInt64 = 17
      func next() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
      }
      for _ in 0..<10_000 {
        let key = next() % 100
        let state = states[Int(next() % UInt64(states.count))]
        if next() % 3 == 0 {
          XCTAssertEqual(table.remove(key), oracle.removeValue(forKey: key) != nil)
        } else {
          let admitted = table.upsert(key, state)
          if oracle[key] == nil && oracle.count == 64 {
            XCTAssertFalse(admitted)
          } else {
            XCTAssertTrue(admitted)
            oracle[key] = state
          }
        }
        XCTAssertEqual(table.count, oracle.count)
        XCTAssertEqual(table.state(of: key), oracle[key])
      }
      for key in 0..<UInt64(100) { XCTAssertEqual(table.state(of: key), oracle[key]) }
    }
  }

  func testMovingKeepsEverySnapshotAndStorageIsValidated() {
    withTable(capacity: 2) { small in
      withTable(capacity: 5) { large in
        XCTAssertTrue(small.upsert(0, .synSent))
        XCTAssertTrue(small.upsert(9, .established))
        XCTAssertFalse(small.upsert(10, .closed))
        XCTAssertTrue(small.upsert(9, .closeWait), "replacing a held key never needs more room")
        XCTAssertFalse(small.move(into: small))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertEqual(large.count, 2)
        XCTAssertEqual(large.state(of: 0), .synSent)
        XCTAssertEqual(large.state(of: 9), .closeWait)
        XCTAssertNil(small.state(of: 0))
      }
    }
    let needed = TcpStateTable.storageWords(capacity: 2)!
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      let short = UnsafeMutableBufferPointer(rebasing: storage[..<(needed - 1)])
      XCTAssertNil(TcpStateTable(formatting: short, capacity: 2))
      XCTAssertNil(TcpStateTable(attaching: storage), "never formatted")
      XCTAssertNotNil(TcpStateTable(formatting: storage, capacity: 2))
      XCTAssertNotNil(TcpStateTable(attaching: storage))
      XCTAssertNil(TcpStateTable(attaching: short))
    }
    XCTAssertNil(TcpStateTable.storageWords(capacity: 0))
  }

  func testHostedStateStoreUsesExactConnectionCapacity() {
    let store = TcpStateTableStore(capacity: 2)!
    let map = store.table
    map.upsert(1, .synSent)
    map.upsert(2, .established)
    XCTAssertEqual(map.state(of: 1), .synSent)
    XCTAssertTrue(map.remove(1))
    map.upsert(3, .closed)
    XCTAssertEqual(map.state(of: 3), .closed)
    XCTAssertNil(map.state(of: 1))
    XCTAssertFalse(map.remove(1))
    XCTAssertTrue(map.contains(2))
  }
}

final class TcpTransitionLogTests: XCTestCase {
  private let states: [TcpState] = [
    .idle, .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2, .closing,
    .lastAck, .timeWait, .closed, .reset, .timedOut,
  ]

  private func withLog<R>(
    connections: Int, _ body: (TcpTransitionLog, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: TcpTransitionLog.storageWords(connections: connections)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(TcpTransitionLog(formatting: storage, connections: connections)!, storage)
    }
  }

  private func transition(_ index: Int) -> (id: UInt64, from: TcpState, to: TcpState) {
    (
      id: UInt64(100 + index), from: states[index % states.count],
      to: states[(index + 1) % states.count]
    )
  }

  func testExactCapacityFifoAndWraparoundThroughAttach() {
    withLog(connections: 1) { log, storage in
      XCTAssertEqual(log.capacity, TcpTransitionLog.transitionsPerConnection)
      for index in 0..<log.capacity {
        let expected = transition(index)
        XCTAssertTrue(log.append(id: expected.id, from: expected.from, to: expected.to))
      }
      let overflow = transition(log.capacity)
      XCTAssertFalse(log.append(id: overflow.id, from: overflow.from, to: overflow.to))
      XCTAssertEqual(log.count, log.capacity)

      for index in 0..<5 {
        XCTAssertEqual(log.popFirst()?.id, transition(index).id)
      }
      for index in log.capacity..<(log.capacity + 5) {
        let expected = transition(index)
        XCTAssertTrue(log.append(id: expected.id, from: expected.from, to: expected.to),
          "popped slots are reusable after the ring wraps")
      }
      let attached = TcpTransitionLog(attaching: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached?.count, log.capacity)
      for index in 5..<(log.capacity + 5) {
        let expected = transition(index)
        let actual = attached?.popFirst()
        XCTAssertEqual(actual?.id, expected.id)
        XCTAssertEqual(actual?.from, expected.from)
        XCTAssertEqual(actual?.to, expected.to)
      }
      XCTAssertTrue(attached?.isEmpty == true)
      XCTAssertNil(attached?.popFirst())
    }
  }

  func testRemoveAllAndStorageValidation() {
    XCTAssertNil(TcpTransitionLog.storageWords(connections: 0))
    withLog(connections: 2) { log, storage in
      XCTAssertEqual(log.capacity, 2 * TcpTransitionLog.transitionsPerConnection)
      let first = transition(0)
      XCTAssertTrue(log.append(id: first.id, from: first.from, to: first.to))
      log.removeAll()
      XCTAssertTrue(log.isEmpty)
      XCTAssertNil(log.popFirst())

      let needed = TcpTransitionLog.storageWords(connections: 2)!
      let short = UnsafeMutableBufferPointer(rebasing: storage[..<(needed - 1)])
      XCTAssertNil(TcpTransitionLog(formatting: short, connections: 2))
      XCTAssertNil(TcpTransitionLog(attaching: short))
    }
  }
}

/// A state snapshot lookup/update is one keyed probe, never a scan of
/// unrelated connections.
final class TcpStateTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testSnapshotCostDoesNotGrowWithTheConnectionsHeld() {
    func measure(connections: Int) -> UInt64 {
      var words = [UInt64](repeating: 0, count: TcpStateTable.storageWords(capacity: connections)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let table = TcpStateTable(formatting: storage, capacity: connections)!
        for n in 0..<UInt64(connections) { XCTAssertTrue(table.upsert(n, .idle)) }
        var best = UInt64.max
        var held: UInt64 = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<100_000 {
            let key = UInt64(round % connections)
            XCTAssertTrue(table.upsert(key, round % 2 == 0 ? .established : .closeWait))
            if table.state(of: key) != nil { held &+= 1 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(held, 500_000)
        XCTAssertEqual(table.count, connections)
        return best
      }
    }
    let sparse = measure(connections: 64)
    let dense = measure(connections: 131_072)
    print("tcp-state sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "state snapshots grew from \(sparse) to \(dense) ns with connections held")
  }
}
