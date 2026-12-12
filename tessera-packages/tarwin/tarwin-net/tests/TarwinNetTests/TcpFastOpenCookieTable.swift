import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Behavioral and scale coverage for the fixed client Fast Open cookie
/// cache (decision NET-132). The oracle is the hosted dictionary/FIFO shape
/// the worker previously used; the implementation under test must agree with
/// it through collisions, updates, expiry removal and capacity eviction.
final class TcpFastOpenCookieTableTests: XCTestCase {
  private struct RemoteKey: Hashable {
    var address: NetAddress
    var port: UInt16
  }

  private func withTable<R>(
    capacity: Int, _ body: (TcpFastOpenCookieTable) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0, count: TcpFastOpenCookieTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(TcpFastOpenCookieTable(formatting: $0, capacity: capacity)!)
    }
  }

  private func cookie(_ seed: Int, bytes: Int = 16) -> TcpOptionBytes {
    TcpOptionBytes((0..<bytes).map { UInt8(truncatingIfNeeded: seed &* 31 &+ $0 &* 17) })!
  }

  private func remote(_ index: Int, v6: Bool = false) -> NetAddress {
    if v6 {
      return NetAddress(
        v6High: 0x2001_0db8_0000_0000 | UInt64(index >> 16),
        low: UInt64(index & 0xffff) << 32 | 1)
    }
    return NetAddress(v4: UInt32(0xc000_0200 + index))
  }

  func testExactKeysExpiryAndWireShape() {
    withTable(capacity: 8) { table in
      let v4 = remote(7)
      let sameServiceAnotherPort = remote(7)
      let v6 = remote(7, v6: true)
      let first = cookie(1)
      XCTAssertTrue(table.insert(remote: v4, port: 443, cookie: first, expiry: 100))
      XCTAssertEqual(table.cookie(remote: v4, port: 443, at: 99), first)
      XCTAssertNil(table.cookie(remote: sameServiceAnotherPort, port: 444, at: 99))
      XCTAssertNil(table.cookie(remote: v6, port: 443, at: 99))

      XCTAssertEqual(table.cookie(remote: v4, port: 443, at: 100), nil)
      XCTAssertEqual(table.count, 0, "expiry lookup must remove the dead entry")

      let odd = TcpOptionBytes([1, 2, 3])!
      let long = TcpOptionBytes(Array(1...18).map(UInt8.init))!
      XCTAssertFalse(table.insert(remote: v4, port: 443, cookie: odd, expiry: .max))
      XCTAssertFalse(table.insert(remote: v4, port: 443, cookie: long, expiry: .max))
      XCTAssertEqual(table.count, 0)

      let replacement = cookie(2, bytes: 6)
      XCTAssertTrue(table.insert(remote: v4, port: 443, cookie: first, expiry: .max))
      XCTAssertTrue(table.insert(remote: v4, port: 443, cookie: replacement, expiry: .max))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.cookie(remote: v4, port: 443, at: 0), replacement)
    }
  }

  func testAgreesWithDictionaryFifoOracleThroughUpdatesAndEviction() {
    let capacity = 64
    withTable(capacity: capacity) { table in
      var oracle: [RemoteKey: (cookie: TcpOptionBytes, expiry: UInt64)] = [:]
      var order: [RemoteKey] = []
      var state: UInt64 = 0x853c_49e6_748f_ea9b
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }

      for step in 0..<20_000 {
        let index = Int(random() % UInt64(capacity * 3))
        let key = RemoteKey(
          address: remote(index, v6: index % 5 == 0), port: UInt16(1024 + index % 17))
        let held = cookie(Int(random() & 0xffff), bytes: 4 + 2 * Int(random() % 7))
        if oracle[key] != nil {
          order.removeAll { $0 == key }
        } else if oracle.count == capacity, let oldest = order.first {
          order.removeFirst()
          oracle[oldest] = nil
        }
        order.append(key)
        oracle[key] = (held, .max)
        XCTAssertTrue(
          table.insert(remote: key.address, port: key.port, cookie: held, expiry: .max))
        if step % 997 == 0 { XCTAssertEqual(table.count, oracle.count) }
      }

      XCTAssertEqual(table.count, oracle.count)
      for (key, expected) in oracle {
        XCTAssertEqual(
          table.cookie(remote: key.address, port: key.port, at: 0), expected.cookie,
          "fixed table disagreed with the FIFO oracle after eviction")
      }
    }
  }

  func testExpiredEntriesReturnSlotsWithoutDisturbingIndependentKeys() {
    withTable(capacity: 4) { table in
      let keys = (0..<4).map {
        RemoteKey(address: remote($0), port: UInt16(4_000 + $0))
      }
      for (index, key) in keys.enumerated() {
        XCTAssertTrue(
          table.insert(
            remote: key.address, port: key.port, cookie: cookie(index),
            expiry: index == 1 ? 50 : .max))
      }
      XCTAssertNil(table.cookie(remote: keys[1].address, port: keys[1].port, at: 50))
      XCTAssertEqual(table.count, 3)
      XCTAssertNotNil(table.cookie(remote: keys[0].address, port: keys[0].port, at: 50))
      XCTAssertNotNil(table.cookie(remote: keys[2].address, port: keys[2].port, at: 50))
      XCTAssertNotNil(table.cookie(remote: keys[3].address, port: keys[3].port, at: 50))

      // Capacity still has one live vacancy. A further insertion must use it
      // rather than evicting an independent unexpired key.
      let extra = RemoteKey(address: remote(9, v6: true), port: 4_009)
      XCTAssertTrue(
        table.insert(remote: extra.address, port: extra.port, cookie: cookie(9), expiry: .max))
      XCTAssertEqual(table.count, 4)
      XCTAssertNotNil(table.cookie(remote: keys[0].address, port: keys[0].port, at: 50))
    }
  }

  func testV4RemovalPreservesEveryIndependentKeyInCollisionRuns() {
    let capacity = 64
    withTable(capacity: capacity) { table in
      let keys = (0..<capacity).map {
        RemoteKey(address: remote($0), port: UInt16(3_000 + $0 % 7))
      }
      for (index, key) in keys.enumerated() {
        XCTAssertTrue(
          table.insert(
            remote: key.address, port: key.port, cookie: cookie(index),
            expiry: index % 2 == 0 ? 80 : .max))
      }
      for (index, key) in keys.enumerated() where index % 2 == 0 {
        XCTAssertNil(table.cookie(remote: key.address, port: key.port, at: 80))
      }
      XCTAssertEqual(table.count, capacity / 2)
      for (index, key) in keys.enumerated() where index % 2 == 1 {
        XCTAssertEqual(
          table.cookie(remote: key.address, port: key.port, at: 80), cookie(index),
          "removing v4 entries broke the probe run of an independent key")
      }
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testLookupCostDoesNotGrowWithCacheInventory() {
    let capacity = 1_024
    withTable(capacity: capacity) { table in
      let keys = (0..<capacity).map {
        RemoteKey(address: remote($0, v6: $0 % 3 == 0), port: UInt16(20_000 + $0 % 101))
      }
      var failures = 0
      func populate(to end: Int) {
        for index in 0..<end {
          if !table.insert(
            remote: keys[index].address, port: keys[index].port, cookie: cookie(index),
            expiry: .max)
          { failures += 1 }
        }
      }
      let lookups = 20_000
      func measure() -> UInt64 {
        var total = 0
        let start = Self.nanoseconds()
        for iteration in 0..<lookups {
          let key = keys[iteration % 64]
          guard let found = table.cookie(remote: key.address, port: key.port, at: 0) else {
            failures += 1
            continue
          }
          total += found.count
        }
        XCTAssertGreaterThan(total, 0)
        return Self.nanoseconds() - start
      }

      populate(to: 256)
      let sparse = measure()
      populate(to: capacity)
      let dense = measure()
      XCTAssertEqual(failures, 0)
      print(
        "Fast Open cookie lookup: sparse \(sparse), dense \(dense), " +
          "\(Double(dense) / Double(lookups)) ns per lookup")
      XCTAssertLessThanOrEqual(
        dense, sparse * 3, "lookup cost grew as unrelated cookies filled the fixed table")
      XCTAssertLessThan(Double(dense) / Double(lookups), 200_000)

      var probes = 0
      for key in keys[0..<64] { probes += table.probeCount(remote: key.address, port: key.port) }
      XCTAssertLessThanOrEqual(
        probes, 64 * 8,
        "exact-key lookup degenerated into scanning at fixed-table capacity")
    }
  }
}
