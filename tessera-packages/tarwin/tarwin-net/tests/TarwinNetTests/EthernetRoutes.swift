import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class EthernetRouteTableTests: XCTestCase {
  private func withTable(
    capacity: Int, key: (UInt64, UInt64) = (0x243f_6a88_85a3_08d3, 0x1319_8a2e_0370_7344),
    _ body: (EthernetRouteTable) -> Void
  ) {
    guard let needed = EthernetRouteTable.storageWords(capacity: capacity) else {
      return XCTFail("route table storage was refused")
    }
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      guard let table = EthernetRouteTable(formatting: storage, capacity: capacity, key: key) else {
        return XCTFail("route table formatting was refused")
      }
      body(table)
      XCTAssertNotNil(EthernetRouteTable(attaching: storage))
    }
  }

  func testLongestPrefixAndDuplicateReferences() {
    withTable(capacity: 8) { table in
      let v4default = NetAddress(v4: 0)
      let v4ten8 = NetAddress(v4: 0x0a00_0000)
      let v4ten24 = NetAddress(v4: 0x0a00_0200)
      let host = NetAddress(v4: 0x0a00_0201)
      XCTAssertTrue(table.add(prefix: v4default, length: 0))
      XCTAssertTrue(table.add(prefix: v4ten8, length: 8))
      XCTAssertTrue(table.add(prefix: v4ten24, length: 24))
      XCTAssertEqual(table.onLinkLength(host), 24)
      XCTAssertEqual(table.onLinkLength(NetAddress(v4: 0x0a01_0203)), 8)
      XCTAssertEqual(table.onLinkLength(NetAddress(v4: 0xc000_0201)), 0)

      XCTAssertTrue(table.add(prefix: v4ten24, length: 24))
      XCTAssertEqual(table.count, 3)
      XCTAssertTrue(table.remove(prefix: v4ten24, length: 24))
      XCTAssertTrue(table.contains(prefix: v4ten24, length: 24))
      XCTAssertTrue(table.remove(prefix: v4ten24, length: 24))
      XCTAssertFalse(table.contains(prefix: v4ten24, length: 24))
      XCTAssertEqual(table.onLinkLength(host), 8)
      XCTAssertFalse(table.remove(prefix: v4ten24, length: 24))

      let v6net = NetAddress(v6High: 0x2001_0db8_0000_0000, low: 0)
      let v6subnet = NetAddress(v6High: 0x2001_0db8_0000_0100, low: 0)
      let v6host = NetAddress(v6High: 0x2001_0db8_0000_0100, low: 0x0123_4567_89ab_cdef)
      XCTAssertTrue(table.add(prefix: v6net, length: 32))
      XCTAssertTrue(table.add(prefix: v6subnet, length: 64))
      XCTAssertTrue(table.add(prefix: v6host, length: 128))
      XCTAssertEqual(table.onLinkLength(v6host), 128)
      XCTAssertTrue(table.remove(prefix: v6host, length: 128))
      XCTAssertEqual(table.onLinkLength(v6host), 64)
      XCTAssertTrue(table.remove(prefix: v6subnet, length: 64))
      XCTAssertEqual(table.onLinkLength(v6host), 32)
    }
  }

  func testRejectsNoncanonicalAndInvalidPrefixesWithoutChangingTheTable() {
    withTable(capacity: 4) { table in
      let canonical = NetAddress(v4: 0xac10_0000)
      XCTAssertFalse(table.add(prefix: NetAddress(v4: 0xac10_0001), length: 16))
      XCTAssertFalse(table.add(prefix: canonical, length: 33))
      XCTAssertEqual(table.count, 0)
      XCTAssertTrue(table.add(prefix: canonical, length: 16))
      XCTAssertFalse(table.remove(prefix: NetAddress(v4: 0xac10_0001), length: 16))
      XCTAssertEqual(table.count, 1)

      let v6 = NetAddress(v6High: 0x2001_0db8_0000_0000, low: 0)
      XCTAssertFalse(table.add(prefix: v6, length: 129))
      XCTAssertTrue(table.add(prefix: v6, length: 32))
      XCTAssertEqual(table.onLinkLength(NetAddress(v6High: 0x2001_0db8_ffff_0000, low: 1)), 32)
    }
  }

  func testGatewayValidationAndClearing() {
    withTable(capacity: 4) { table in
      let gateway4 = NetAddress(v4: 0xc000_0201)
      let gateway6 = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1)
      XCTAssertTrue(table.setGateway(family: .v4, gateway4))
      XCTAssertEqual(table.gateway(.v4), gateway4)
      XCTAssertTrue(table.setGateway(family: .v6, gateway6))
      XCTAssertEqual(table.gateway(.v6), gateway6)
      XCTAssertFalse(table.setGateway(family: .v4, gateway6))
      XCTAssertFalse(table.setGateway(family: .v4, NetAddress(v4: 0x7f00_0001)))
      XCTAssertFalse(
        table.setGateway(family: .v6, NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)))
      XCTAssertEqual(table.gateway(.v4), gateway4)
      XCTAssertTrue(table.setGateway(family: .v4, nil))
      XCTAssertNil(table.gateway(.v4))
      XCTAssertEqual(table.gateway(.v6), gateway6)
    }
  }

  func testCapacityRefusesOnlyANewDistinctPrefix() {
    withTable(capacity: 2) { table in
      let one = NetAddress(v4: 0x0a00_0000)
      let two = NetAddress(v4: 0xac10_0000)
      XCTAssertTrue(table.add(prefix: one, length: 8))
      XCTAssertTrue(table.add(prefix: two, length: 16))
      XCTAssertFalse(table.add(prefix: NetAddress(v4: 0xc000_0000), length: 24))
      XCTAssertEqual(table.count, 2)
      XCTAssertTrue(table.add(prefix: one, length: 8))
      XCTAssertEqual(table.count, 2)
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Lookup cost is the keyed exact-prefix probe, not a scan of unrelated
  /// routes: thousands of same-length prefixes cannot make one lookup
  /// proportionally slower.
  func testLookupCostDoesNotGrowWithRouteCount() {
    func measure(prefixes: Int) -> Double {
      var result = 0.0
      withTable(capacity: 4096) { table in
        XCTAssertTrue(table.add(prefix: NetAddress(v4: 0x0a00_0200), length: 24))
        for index in 0..<prefixes {
          XCTAssertTrue(
            table.add(
              prefix: NetAddress(
                v4: UInt32(172) << 24 | UInt32(16 + index / 256) << 16
                  | UInt32(index % 256) << 8),
              length: 24))
        }
        let destination = NetAddress(v4: 0x0a00_0201)
        let rounds = 50_000
        var best = UInt64.max
        var sink = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for _ in 0..<rounds { sink += table.onLinkLength(destination) ?? 0 }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(sink, 24 * rounds * 5)
        result = Double(best) / Double(rounds)
      }
      return result
    }
    let small = measure(prefixes: 1)
    let large = measure(prefixes: 2_000)
    print("EthernetRouteTable lookup ns: 2 routes \(small), 2001 routes \(large)")
    XCTAssertLessThanOrEqual(large, small * 3 + 50)
  }
}
