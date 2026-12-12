import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class FlowTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, key: (UInt64, UInt64) = (0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210),
    _ body: (FlowTable) -> R
  ) -> R {
    var words = [UInt64](repeating: 0xdead_beef, count: FlowTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(FlowTable(formatting: $0, capacity: capacity, key: key)!)
    }
  }

  private func flow(_ n: UInt64) -> TcpFlow {
    // Even numbers are IPv4 flows, odd ones IPv6; ports and addresses vary.
    let port = UInt16(truncatingIfNeeded: n)
    if n % 2 == 0 {
      return TcpFlow(
        local: NetAddress(v4: 0xc000_0201), remote: NetAddress(v4: UInt32(truncatingIfNeeded: n >> 16)),
        localPort: 443, remotePort: port)
    }
    return TcpFlow(
      local: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1),
      remote: NetAddress(v6High: 0x2001_0db8_0000_0000, low: n >> 16), localPort: port,
      remotePort: 443)
  }

  func testAgreesWithADictionaryThroughChurn() {
    let capacity = 200
    withTable(capacity: capacity) { table in
      var oracle: [UInt64: UInt64] = [:]  // flow number -> id
      var dead: [UInt64] = []
      var state: UInt64 = 99
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for _ in 0..<40_000 {
        let n = random() % 500
        if let id = oracle[n] {
          if random() % 2 == 0 {
            XCTAssertNotNil(table.remove(id))
            XCTAssertNil(table.remove(id))
            oracle[n] = nil
            dead.append(id)
          } else {
            // A registered tuple is never registered twice.
            XCTAssertNil(table.insert(flow(n)))
            XCTAssertEqual(table.find(flow(n)), id)
            XCTAssertEqual(table.flow(of: id), flow(n))
          }
        } else if let id = table.insert(flow(n)) {
          XCTAssertFalse(oracle.values.contains(id), "an id names two streams")
          oracle[n] = id
        } else {
          XCTAssertEqual(oracle.count, capacity)
        }
        XCTAssertEqual(table.count, oracle.count)
      }
      for n in 0..<UInt64(500) { XCTAssertEqual(table.find(flow(n)), oracle[n]) }
      // No id of a removed stream names anything, however slots were reused.
      let live = Set(oracle.values)
      for id in dead where !live.contains(id) {
        XCTAssertNil(table.slot(of: id))
        XCTAssertNil(table.flow(of: id))
      }
      // Walking the slots visits exactly the live streams.
      let walked = (0..<capacity).compactMap { table.id(atSlot: $0) }
      XCTAssertEqual(Set(walked), live)
      XCTAssertEqual(walked.count, live.count)
    }
  }

  func testTuplesThatDifferOnlyInOneFieldAreDistinctStreams() {
    withTable(capacity: 16) { table in
      let base = TcpFlow(
        local: NetAddress(v4: 0x0a00_0001), remote: NetAddress(v4: 0x0a00_0002), localPort: 80,
        remotePort: 5000)
      let variants = [
        base, base.reversed,
        TcpFlow(local: base.local, remote: base.remote, localPort: 81, remotePort: 5000),
        TcpFlow(local: base.local, remote: base.remote, localPort: 80, remotePort: 5001),
        TcpFlow(
          local: base.local, remote: NetAddress(v4: 0x0a00_0003), localPort: 80, remotePort: 5000),
        // The same leading bytes spelled as IPv6 addresses.
        TcpFlow(
          local: NetAddress(v6High: 0x0a00_0001_0000_0000, low: 0),
          remote: NetAddress(v6High: 0x0a00_0002_0000_0000, low: 0), localPort: 80,
          remotePort: 5000),
      ]
      let ids = variants.map { table.insert($0) }
      XCTAssertEqual(Set(ids.compactMap { $0 }).count, variants.count)
      for (variant, id) in zip(variants, ids) {
        XCTAssertEqual(table.find(variant), id)
        XCTAssertEqual(id.flatMap { table.flow(of: $0) }, variant)
      }
    }
  }

  func testAReusedSlotDoesNotAnswerToItsOldId() {
    withTable(capacity: 1) { table in
      let first = table.insert(flow(2))!
      XCTAssertNil(table.insert(flow(4)), "the table is full")
      let slot = table.remove(first)
      let second = table.insert(flow(4))!
      XCTAssertEqual(table.slot(of: second), slot)
      XCTAssertNotEqual(first, second)
      XCTAssertNil(table.slot(of: first))
      XCTAssertNil(table.remove(first))
      XCTAssertNil(table.find(flow(2)))
      XCTAssertEqual(table.find(flow(4)), second)
    }
  }

  func testMovingKeepsEveryIdAndKeepsStaleIdsStale() {
    withTable(capacity: 8) { small in
      withTable(capacity: 32, key: (7, 9)) { large in
        var ids: [UInt64: UInt64] = [:]
        for n in 0..<UInt64(8) { ids[n] = small.insert(flow(n))! }
        // Leave holes and a reused slot behind.
        let stale = [ids[1]!, ids[4]!, ids[6]!]
        for id in stale { XCTAssertNotNil(small.remove(id)) }
        ids[1] = nil
        ids[4] = nil
        ids[6] = small.insert(flow(100))!
        ids[100] = ids[6]
        ids[6] = nil

        XCTAssertFalse(small.move(into: small))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertEqual(large.count, ids.count)
        for (n, id) in ids {
          XCTAssertEqual(large.find(flow(n)), id)
          XCTAssertEqual(large.flow(of: id), flow(n))
          XCTAssertNil(small.slot(of: id))
          XCTAssertNil(small.find(flow(n)))
        }
        for id in stale { XCTAssertNil(large.slot(of: id)) }
        // The larger table fills to its own capacity, with fresh ids.
        var fresh = Set(ids.values)
        for n in 200..<UInt64(200 + 32 - ids.count) {
          let id = large.insert(flow(n))
          XCTAssertNotNil(id)
          if let id { XCTAssertTrue(fresh.insert(id).inserted) }
          for old in stale { XCTAssertNotEqual(id, old) }
        }
        XCTAssertNil(large.insert(flow(999)))
        // The emptied table is usable again, and is no destination for a
        // table larger than it.
        XCTAssertNotNil(small.insert(flow(2)))
        XCTAssertFalse(large.move(into: small))
        XCTAssertEqual(large.count, 32)
      }
    }
  }

  func testRefusesStorageThatDoesNotHoldTheTable() {
    let needed = FlowTable.storageWords(capacity: 10)!
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      let short = UnsafeMutableBufferPointer(rebasing: storage[..<(needed - 1)])
      XCTAssertNil(FlowTable(formatting: short, capacity: 10, key: (1, 2)))
      XCTAssertNil(FlowTable(attaching: storage), "never formatted")
      XCTAssertNotNil(FlowTable(formatting: storage, capacity: 10, key: (1, 2)))
      XCTAssertNotNil(FlowTable(attaching: storage))
      XCTAssertNil(FlowTable(attaching: short))
    }
    XCTAssertNil(FlowTable.storageWords(capacity: 0))
    XCTAssertNil(FlowTable.storageWords(capacity: FlowTable.capacityLimit + 1))
  }
}

/// Input demultiplexing reads one probe run: its cost must not grow with
/// the streams the table holds, nor may a remote port sweep lengthen it.
final class FlowTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testLookupAndRecyclingCostDoesNotGrowWithTheStreamsHeld() {
    // One server address and port; the peers sweep addresses and ports in
    // order, the pattern a table sees from a load generator or a scan.
    func flow(_ n: UInt64) -> TcpFlow {
      TcpFlow(
        local: NetAddress(v4: 0xc000_0201), remote: NetAddress(v4: 0x0a00_0000 + UInt32(n >> 16)),
        localPort: 443, remotePort: UInt16(truncatingIfNeeded: n))
    }
    func measure(streams: Int) -> UInt64 {
      let capacity = streams + 1
      var words = [UInt64](repeating: 0, count: FlowTable.storageWords(capacity: capacity)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let table = FlowTable(formatting: storage, capacity: capacity, key: (11, 13))!
        for n in 0..<UInt64(streams) { _ = table.insert(flow(n)) }
        let rounds = 200_000
        var best = UInt64.max
        var found = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<rounds {
            if table.find(flow(UInt64(round % streams))) != nil { found += 1 }
            let fresh = flow(UInt64(streams + round))
            if let id = table.insert(fresh) { _ = table.remove(id) }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(found, rounds * 5)
        XCTAssertEqual(table.count, streams)
        return best
      }
    }
    let sparse = measure(streams: 1_000)
    let dense = measure(streams: 2_000_000)
    print("flow-table sparse=\(sparse)ns dense=\(dense)ns per-round=\(dense / 200_000)ns")
    // The dense table is far larger than the cache, so each probe may miss;
    // a scan would be thousands of times slower, not a small factor.
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "demultiplexing grew from \(sparse) to \(dense) ns with the streams held")
  }
}
