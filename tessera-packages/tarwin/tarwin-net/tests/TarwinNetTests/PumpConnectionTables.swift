import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Fixed pump connection-index behavior (decision NET-141). The oracle
/// comparisons are with the dictionary/array shapes these tables replace:
/// exact keyed facts must survive replacement, removal and attachment, while
/// retry and adoption order remain the order the pump observed.
final class PumpConnectionTableTests: XCTestCase {
  private func withTables<R>(
    capacity: Int, _ body: (PumpConnectionTables, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: PumpConnectionTables.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(PumpConnectionTables(formatting: storage, capacity: capacity)!, storage)
    }
  }

  func testKeyedConnectionFactsReplaceRemoveAndAttachExactly() {
    withTables(capacity: 4) { tables, storage in
      for connection in 0..<UInt64(4) {
        XCTAssertTrue(
          tables.subflows.setBinding(
            session: connection + 20, subflow: connection + 40, for: connection))
        XCTAssertTrue(tables.pendingJoins.setSession(connection + 60, for: connection))
        XCTAssertTrue(
          tables.multipathTokens.setToken(UInt32(connection + 80), for: connection))
      }
      XCTAssertEqual(tables.subflows.count, 4)
      XCTAssertFalse(
        tables.subflows.setBinding(session: 99, subflow: 99, for: 4),
        "a fifth distinct connection cannot fit four connection slots")
      XCTAssertNil(tables.subflows.binding(of: 4))

      XCTAssertTrue(
        tables.subflows.setBinding(session: 100, subflow: 101, for: 3),
        "replacement at capacity reuses the connection's record")
      XCTAssertEqual(tables.subflows.binding(of: 3)?.session, 100)
      XCTAssertEqual(tables.subflows.binding(of: 3)?.subflow, 101)
      XCTAssertTrue(tables.pendingJoins.setSession(102, for: 3))
      XCTAssertTrue(tables.multipathTokens.setToken(103, for: 3))

      let attached = PumpConnectionTables(attaching: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached?.subflows.binding(of: 0)?.session, 20)
      XCTAssertEqual(attached?.subflows.binding(of: 3)?.subflow, 101)
      XCTAssertEqual(attached?.pendingJoins.session(of: 3), 102)
      XCTAssertEqual(attached?.multipathTokens.token(of: 3), 103)

      XCTAssertEqual(tables.pendingJoins.take(3), 102)
      XCTAssertNil(tables.pendingJoins.session(of: 3))
      XCTAssertEqual(tables.multipathTokens.take(3), 103)
      XCTAssertNil(tables.multipathTokens.token(of: 3))
      XCTAssertTrue(tables.subflows.remove(3))
      XCTAssertFalse(tables.subflows.remove(3))
      XCTAssertNil(tables.subflows.binding(of: 3))
      XCTAssertEqual(tables.subflows.binding(of: 2)?.session, 22)
    }
  }

  func testKeyedFactsAgreeWithDictionaryOracleThroughChurn() {
    let capacity = 64
    withTables(capacity: capacity) { tables, _ in
      var subflows: [UInt64: (UInt64, UInt64)] = [:]
      var joins: [UInt64: UInt64] = [:]
      var tokens: [UInt64: UInt32] = [:]
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for _ in 0..<30_000 {
        let connection = random() % 96
        switch random() % 7 {
        case 0, 1:
          if subflows[connection] != nil || subflows.count < capacity {
            let value = (random(), random())
            XCTAssertTrue(
              tables.subflows.setBinding(
                session: value.0, subflow: value.1, for: connection))
            subflows[connection] = value
          } else {
            XCTAssertFalse(
              tables.subflows.setBinding(session: random(), subflow: random(), for: connection))
          }
        case 2:
          XCTAssertEqual(tables.subflows.remove(connection), subflows.removeValue(forKey: connection) != nil)
        case 3:
          if joins[connection] != nil || joins.count < capacity {
            let session = random()
            XCTAssertTrue(tables.pendingJoins.setSession(session, for: connection))
            joins[connection] = session
          }
        case 4:
          XCTAssertEqual(
            tables.pendingJoins.remove(connection), joins.removeValue(forKey: connection) != nil)
        case 5:
          if tokens[connection] != nil || tokens.count < capacity {
            let token = UInt32(truncatingIfNeeded: random())
            XCTAssertTrue(tables.multipathTokens.setToken(token, for: connection))
            tokens[connection] = token
          }
        default:
          XCTAssertEqual(
            tables.multipathTokens.remove(connection), tokens.removeValue(forKey: connection) != nil)
        }
        XCTAssertEqual(tables.subflows.count, subflows.count)
        XCTAssertEqual(tables.pendingJoins.count, joins.count)
        XCTAssertEqual(tables.multipathTokens.count, tokens.count)
      }
      for connection in 0..<UInt64(96) {
        XCTAssertEqual(
          tables.subflows.binding(of: connection)?.session, subflows[connection]?.0)
        XCTAssertEqual(
          tables.subflows.binding(of: connection)?.subflow, subflows[connection]?.1)
        XCTAssertEqual(tables.pendingJoins.session(of: connection), joins[connection])
        XCTAssertEqual(tables.multipathTokens.token(of: connection), tokens[connection])
      }
    }
  }

  func testRetryMembershipIsExactAndRemovalSafe() {
    withTables(capacity: 8) { tables, storage in
      let retries = tables.egressRetries
      for id in [UInt64(7), 1, 5, 0, 3, 2] { XCTAssertTrue(retries.insert(id)) }
      XCTAssertTrue(retries.insert(5), "duplicate retry membership is idempotent")
      var ordered: [UInt64] = []
      retries.forEach { ordered.append($0) }
      XCTAssertEqual(Set(ordered), [0, 1, 2, 3, 5, 7])
      XCTAssertEqual(ordered.count, 6)
      XCTAssertTrue(retries.contains(3))
      XCTAssertFalse(retries.contains(4))
      XCTAssertTrue(retries.remove(3))
      XCTAssertFalse(retries.remove(3))
      XCTAssertTrue(retries.insert(4))
      ordered = []
      retries.forEach { ordered.append($0) }
      XCTAssertEqual(Set(ordered), [0, 1, 2, 4, 5, 7])
      XCTAssertEqual(ordered.count, 6)

      let attached = PumpConnectionTables(attaching: storage)
      XCTAssertNotNil(attached)
      var attachedOrder: [UInt64] = []
      attached?.egressRetries.forEach { attachedOrder.append($0) }
      XCTAssertEqual(Set(attachedOrder), Set(ordered))

      var largerWords = [UInt64](
        repeating: 0, count: PumpConnectionTables.storageWords(capacity: 9)!)
      largerWords.withUnsafeMutableBufferPointer { largerStorage in
        let larger = PumpConnectionTables(formatting: largerStorage, capacity: 9)!
        XCTAssertTrue(retries.move(into: larger.egressRetries))
        XCTAssertEqual(retries.count, 0)
        var moved: [UInt64] = []
        larger.egressRetries.forEach { moved.append($0) }
        XCTAssertEqual(Set(moved), Set(ordered))
      }
    }
  }

  func testAdoptionFifoPreservesOrderAcrossWrapAndMove() {
    withTables(capacity: 4) { tables, storage in
      let adoptions = tables.multipathAdoptions
      XCTAssertTrue(adoptions.append(10))
      XCTAssertTrue(adoptions.append(11))
      XCTAssertTrue(adoptions.append(12))
      XCTAssertEqual(adoptions.popFirst(), 10)
      XCTAssertTrue(adoptions.append(13))
      XCTAssertTrue(adoptions.append(14))
      XCTAssertFalse(adoptions.append(15), "one adoption slot exists per connection")
      XCTAssertTrue(adoptions.contains(12))
      XCTAssertFalse(adoptions.contains(10))
      var order: [UInt64] = []
      adoptions.forEach { order.append($0) }
      XCTAssertEqual(order, [11, 12, 13, 14])

      let attached = PumpConnectionTables(attaching: storage)
      XCTAssertEqual(attached?.multipathAdoptions.first(), 11)

      var largerWords = [UInt64](
        repeating: 0, count: PumpConnectionTables.storageWords(capacity: 8)!)
      largerWords.withUnsafeMutableBufferPointer { largerStorage in
        let larger = PumpConnectionTables(formatting: largerStorage, capacity: 8)!
        XCTAssertTrue(adoptions.move(into: larger.multipathAdoptions))
        XCTAssertTrue(adoptions.isEmpty)
        var moved: [UInt64] = []
        while let id = larger.multipathAdoptions.popFirst() { moved.append(id) }
        XCTAssertEqual(moved, [11, 12, 13, 14])
      }
    }
  }

  func testFifoChurnAgreesWithArrayOracle() {
    withTables(capacity: 17) { tables, _ in
      let fifo = tables.multipathAdoptions
      var oracle: [UInt64] = []
      var state: UInt64 = 0x243f_6a88_85a3_08d3
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for round in 0..<10_000 {
        if oracle.isEmpty || random() % 3 != 0 {
          if oracle.count < 17 {
            let id = UInt64(round)
            XCTAssertTrue(fifo.append(id))
            oracle.append(id)
          } else {
            XCTAssertFalse(fifo.append(UInt64(round)))
          }
        } else {
          let expected = oracle.removeFirst()
          XCTAssertEqual(fifo.popFirst(), expected)
        }
        XCTAssertEqual(fifo.count, oracle.count)
        XCTAssertEqual(fifo.first(), oracle.first)
      }
      var drained: [UInt64] = []
      while let id = fifo.popFirst() { drained.append(id) }
      XCTAssertEqual(drained, oracle)
    }
  }
}

/// Exact-key lookup in the fixed connection indexes must not become a scan
/// as the connection table grows. This benchmark complements the generic
/// WordMap scale proof by exercising the complete owner image and its public
/// binding surface.
final class PumpConnectionTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testBindingLookupCostDoesNotGrowWithConnectionsHeld() {
    func measure(connections: Int) -> UInt64 {
      var words = [UInt64](
        repeating: 0, count: PumpConnectionTables.storageWords(capacity: connections + 1)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let tables = PumpConnectionTables(formatting: storage, capacity: connections + 1)!
        for connection in 0..<UInt64(connections) {
          XCTAssertTrue(
            tables.subflows.setBinding(
              session: connection &+ 17, subflow: connection &+ 31, for: connection))
        }
        let rounds = 100_000
        var best = UInt64.max
        var found = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<rounds {
            let connection = UInt64(round % connections)
            if tables.subflows.binding(of: connection)?.session == connection &+ 17 {
              found += 1
            }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(found, rounds * 5)
        return best
      }
    }
    let sparse = measure(connections: 1_000)
    let dense = measure(connections: 100_000)
    print("pump-connection-index sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12,
      "binding lookup grew from \(sparse) to \(dense) ns with connections held")
  }

  /// Retry membership is an exact-key index, not a shifting array: inserting
  /// and removing the working set must cost the same at small and large
  /// connection geometry.
  func testRetryMembershipChurnCostDoesNotGrowWithConnectionGeometry() {
    func measure(connections: Int) -> UInt64 {
      var words = [UInt64](
        repeating: 0, count: PumpConnectionTables.storageWords(capacity: connections)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let tables = PumpConnectionTables(formatting: storage, capacity: connections)!
        var best = UInt64.max
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<10_000 {
            let id = UInt64(round % connections)
            XCTAssertTrue(tables.egressRetries.insert(id))
            XCTAssertTrue(tables.egressRetries.remove(id))
          }
          best = min(best, Self.nanoseconds() - start)
        }
        return best
      }
    }
    let sparse = measure(connections: 1_000)
    let dense = measure(connections: 100_000)
    print("pump-retry-membership sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12,
      "retry churn grew from \(sparse) to \(dense) ns with connection geometry")
  }
}
