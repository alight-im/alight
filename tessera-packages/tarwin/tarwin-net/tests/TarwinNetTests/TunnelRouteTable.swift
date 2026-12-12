import TarwinNetIPv6
import TarwinNet
import XCTest

/// The tunnel selection table against a plain model, and its cost as the
/// routes and tunnels of others grow.
final class TunnelRouteTableTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withTable(
    routes: Int, tunnels: Int, limit: Int, memo: Int = 64, _ body: (TunnelRouteTable) -> Void
  ) {
    let needed = TunnelRouteTable.storageWords(
      routes: routes, tunnels: tunnels, routeLimitPerTunnel: limit, memoSlots: memo)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0xdead_beef)
    defer { words.deallocate() }
    body(
      TunnelRouteTable(
        formatting: words, routes: routes, tunnels: tunnels, routeLimitPerTunnel: limit,
        memoSlots: memo, key: (0x1234, 0x5678))!)
  }

  private func v4(_ a: UInt32, _ length: UInt8) -> TunnelRoute {
    TunnelRoute(prefix: NetAddress(v4: a), prefixLength: length)!
  }

  private func replace(_ table: TunnelRouteTable, _ tunnel: UInt64, _ routes: [TunnelRoute])
    -> TunnelRouteTable.Replace
  {
    routes.withUnsafeBufferPointer { table.replace(tunnel: tunnel, routes: $0) }
  }

  func testStorageIsRefusedWhenShortOrOutOfRange() {
    XCTAssertNil(
      TunnelRouteTable.storageWords(routes: 0, tunnels: 1, routeLimitPerTunnel: 1, memoSlots: 1))
    XCTAssertNil(
      TunnelRouteTable.storageWords(routes: 4, tunnels: 0, routeLimitPerTunnel: 1, memoSlots: 1))
    XCTAssertNil(
      TunnelRouteTable.storageWords(routes: 4, tunnels: 1, routeLimitPerTunnel: 5, memoSlots: 1),
      "a tunnel cannot hold more routes than the table")
    XCTAssertNil(
      TunnelRouteTable.storageWords(routes: 4, tunnels: 1, routeLimitPerTunnel: 2, memoSlots: 3),
      "the memo is a power of two")
    let needed = TunnelRouteTable.storageWords(
      routes: 8, tunnels: 2, routeLimitPerTunnel: 4, memoSlots: 8)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])
    XCTAssertNil(
      TunnelRouteTable(
        formatting: short, routes: 8, tunnels: 2, routeLimitPerTunnel: 4, memoSlots: 8,
        key: (1, 2)))
    XCTAssertNil(TunnelRouteTable(attaching: words), "unformatted words are not a table")
    let table = TunnelRouteTable(
      formatting: words, routes: 8, tunnels: 2, routeLimitPerTunnel: 4, memoSlots: 8, key: (1, 2))!
    XCTAssertEqual(replace(table, 7, [v4(0xc000_0200, 24)]), .replaced)
    XCTAssertNil(TunnelRouteTable(attaching: short))
    let again = TunnelRouteTable(attaching: words)!
    XCTAssertEqual(again.tunnel(for: NetAddress(v4: 0xc000_0209)), 7)
    XCTAssertEqual(again.routeCapacity, 8)
    XCTAssertEqual(again.tunnelCapacity, 2)
  }

  func testRekeyRenewsOnlyAnEmptyTable() {
    withTable(routes: 4, tunnels: 2, limit: 2) { table in
      XCTAssertTrue(table.rekey(key: (9, 10)))
      XCTAssertEqual(replace(table, 7, [v4(0xc000_0200, 24)]), .replaced)
      XCTAssertFalse(table.rekey(key: (11, 12)))
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0xc000_0209)), 7)
      table.remove(tunnel: 7)
      XCTAssertNil(table.tunnel(for: NetAddress(v4: 0xc000_0209)))
      XCTAssertTrue(table.rekey(key: (11, 12)))
      XCTAssertEqual(replace(table, 8, [v4(0xc000_0200, 24)]), .replaced)
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0xc000_0209)), 8)
    }
  }

  func testHostBitsAreNotIdentityAndTheLongestPrefixWins() {
    XCTAssertNil(TunnelRoute(prefix: NetAddress(v4: 0), prefixLength: 33))
    XCTAssertNil(TunnelRoute(prefix: NetAddress(v6High: 0, low: 0), prefixLength: 129))
    XCTAssertEqual(v4(0xc000_024d, 24), v4(0xc000_0200, 24))
    withTable(routes: 16, tunnels: 4, limit: 8) { table in
      XCTAssertEqual(replace(table, 1, [v4(0, 0)]), .replaced)
      XCTAssertEqual(replace(table, 2, [v4(0xc000_024d, 24)]), .replaced)
      XCTAssertEqual(replace(table, 3, [v4(0xc000_0209, 32)]), .replaced)
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0xc000_0209)), 3)
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0xc000_020a)), 2)
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0xc633_6409)), 1)
      XCTAssertNil(table.tunnel(for: NetAddress(v6High: 0, low: 1)), "no IPv6 route is installed")
      XCTAssertEqual(table.owner(of: v4(0xc000_0200, 24)), 2)

      let documentation = TunnelRoute(
        prefix: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 0), prefixLength: 32)!
      let host = TunnelRoute(
        prefix: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 9), prefixLength: 128)!
      let half = TunnelRoute(
        prefix: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 0xffff << 48), prefixLength: 72)!
      XCTAssertEqual(replace(table, 4, [documentation, host, half]), .replaced)
      XCTAssertEqual(table.tunnel(for: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 9)), 4)
      XCTAssertEqual(table.tunnel(for: NetAddress(v6High: 0x2001_0db8_ffff_0000, low: 1)), 4)
      XCTAssertNil(table.tunnel(for: NetAddress(v6High: 0x2001_0db9_0000_0000, low: 1)))
      // The IPv4 answers stand beside the IPv6 ones.
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0x2001_0db8)), 1)
    }
  }

  func testAReplacementIsWholeOrNothing() {
    withTable(routes: 6, tunnels: 2, limit: 4) { table in
      XCTAssertEqual(replace(table, 1, [v4(0x0a00_0000, 8), v4(0x0a01_0000, 16)]), .replaced)
      XCTAssertEqual(replace(table, 2, [v4(0xc000_0200, 24)]), .replaced)

      // Another tunnel's route, after routes that could be entered.
      XCTAssertEqual(
        replace(table, 1, [v4(0x0b00_0000, 8), v4(0x0a00_0000, 8), v4(0xc000_0200, 24)]), .refused)
      // The same route twice, new or held.
      XCTAssertEqual(replace(table, 1, [v4(0x0b00_0000, 8), v4(0x0b00_0001, 8)]), .refused)
      XCTAssertEqual(replace(table, 1, [v4(0x0a00_0000, 8), v4(0x0a00_0000, 8)]), .refused)
      // More than a tunnel may hold.
      XCTAssertEqual(
        replace(table, 1, (0..<5).map { v4(UInt32($0) << 24, 8) }), .refused)
      // No tunnel slot is left for a third tunnel; a tunnel of no routes
      // needs none.
      XCTAssertEqual(replace(table, 3, [v4(0x0c00_0000, 8)]), .full)
      XCTAssertEqual(replace(table, 3, []), .replaced)
      // Six routes fit; tunnel 2 asking for four beside tunnel 1's two
      // fits, a seventh does not.
      XCTAssertEqual(replace(table, 0, [v4(0x0c00_0000, 8)]), .refused, "zero names no tunnel")

      for _ in 0..<2 {
        XCTAssertEqual(table.routeCount, 3)
        XCTAssertEqual(table.routeCount(for: 1), 2)
        XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0x0a01_0203)), 1)
        XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0x0a02_0203)), 1)
        XCTAssertNil(table.tunnel(for: NetAddress(v4: 0x0b02_0203)))
        XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0xc000_0203)), 2)
      }

      // A replacement keeps what both sets name, drops the rest and
      // forgets what was remembered for a destination.
      XCTAssertEqual(replace(table, 1, [v4(0x0a01_0000, 16), v4(0x0b00_0000, 8)]), .replaced)
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0x0a01_0203)), 1)
      XCTAssertNil(table.tunnel(for: NetAddress(v4: 0x0a02_0203)))
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0x0b02_0203)), 1)
      XCTAssertEqual(table.routeCount(for: 1), 2)

      // The table holds six routes: tunnel 2 may take its fourth only
      // while the total stays within six.
      XCTAssertEqual(
        replace(table, 2, (0..<4).map { v4(0xc000_0000 | UInt32($0) << 8, 24) }), .replaced)
      XCTAssertEqual(table.routeCount, 6)
      XCTAssertEqual(replace(table, 1, [v4(0x0a01_0000, 16), v4(0x0b00_0000, 8), v4(0, 0)]), .full)
      XCTAssertEqual(table.routeCount(for: 1), 2)
      XCTAssertNil(table.tunnel(for: NetAddress(v4: 0x0102_0304)))
      // At capacity a tunnel still exchanges all its routes for others.
      XCTAssertEqual(
        replace(table, 2, (4..<8).map { v4(0xc000_0000 | UInt32($0) << 8, 24) }), .replaced)
      XCTAssertNil(table.tunnel(for: NetAddress(v4: 0xc000_0001)))
      XCTAssertEqual(table.tunnel(for: NetAddress(v4: 0xc000_0701)), 2)

      table.remove(tunnel: 2)
      XCTAssertEqual(table.routeCount, 2)
      XCTAssertEqual(table.tunnelCount, 1)
      XCTAssertNil(table.tunnel(for: NetAddress(v4: 0xc000_0701)))
      XCTAssertEqual(replace(table, 1, []), .replaced)
      XCTAssertEqual(table.routeCount, 0)
      XCTAssertEqual(table.tunnelCount, 0)
      XCTAssertNil(table.tunnel(for: NetAddress(v4: 0x0a01_0203)))
    }
  }

  func testThePacketNamesItsDestination() {
    withTable(routes: 4, tunnels: 2, limit: 2) { table in
      let six = TunnelRoute(
        prefix: NetAddress(v6High: 0xfd00 << 48, low: 0), prefixLength: 8)!
      XCTAssertEqual(replace(table, 5, [v4(0xc633_6400, 24), six]), .replaced)
      var four = [UInt8](repeating: 0, count: 20)
      four[0] = 0x45
      four[16...19] = [198, 51, 100, 7]
      var packet6 = [UInt8](repeating: 0, count: 40)
      packet6[0] = 0x60
      packet6[24] = 0xfd
      func owner(_ bytes: [UInt8]) -> UInt64? {
        bytes.withUnsafeBytes { table.tunnel(forPacket: PacketBytes($0)) }
      }
      XCTAssertEqual(owner(four), 5)
      XCTAssertEqual(owner(packet6), 5)
      XCTAssertNil(owner(Array(four[0..<19])), "the destination is not all there")
      XCTAssertNil(owner(Array(packet6[0..<39])))
      four[16] = 199
      XCTAssertNil(owner(four))
      four[0] = 0x55
      XCTAssertNil(owner(four), "neither IPv4 nor IPv6")
    }
  }

  /// A plain model: every route with its owner, searched by scanning.
  private struct Key: Hashable {
    let high: UInt64
    let low: UInt64
    let isV6: Bool
    let prefixLength: UInt8

    init(_ route: TunnelRoute) {
      high = route.prefix.high
      low = route.prefix.low
      isV6 = route.prefix.isV6
      prefixLength = route.prefixLength
    }
  }

  private struct Model {
    var owners: [Key: UInt64] = [:]

    func tunnel(_ destination: NetAddress) -> UInt64? {
      var best: (length: UInt8, owner: UInt64)?
      for (route, owner) in owners where route.isV6 == destination.isV6 {
        guard let masked = TunnelRoute(prefix: destination, prefixLength: route.prefixLength),
          Key(masked) == route
        else { continue }
        if best == nil || route.prefixLength > best!.length { best = (route.prefixLength, owner) }
      }
      return best?.owner
    }
  }

  func testRandomReplacementsAgreeWithAModel() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func random(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
    func randomRoute() -> TunnelRoute {
      // Few distinct prefixes, so sets collide across and within tunnels.
      if random(3) == 0 {
        let length = [0, 16, 48, 64, 65, 128][random(6)]
        return TunnelRoute(
          prefix: NetAddress(
            v6High: 0x2001_0db8_0000_0000 | UInt64(random(3)) << 16, low: UInt64(random(3))),
          prefixLength: UInt8(length))!
      }
      let length = [0, 8, 16, 24, 31, 32][random(6)]
      return v4(0x0a00_0000 | UInt32(random(3)) << 16 | UInt32(random(3)), UInt8(length))
    }
    func randomAddress() -> NetAddress {
      random(3) == 0
        ? NetAddress(
          v6High: 0x2001_0db8_0000_0000 | UInt64(random(4)) << 16, low: UInt64(random(4)))
        : NetAddress(v4: 0x0a00_0000 | UInt32(random(4)) << 16 | UInt32(random(4)))
    }
    withTable(routes: 12, tunnels: 3, limit: 5, memo: 8) { table in
      var model = Model()
      for step in 0..<6000 {
        let tunnel = UInt64(1 + random(4))
        if random(8) == 0 {
          table.remove(tunnel: tunnel)
          model.owners = model.owners.filter { $0.value != tunnel }
        } else {
          let routes = (0..<random(7)).map { _ in randomRoute() }
          let keys = routes.map(Key.init)
          let others = model.owners.filter { $0.value != tunnel }
          let expected: TunnelRouteTable.Replace
          if routes.count > 5 || Set(keys).count != keys.count
            || keys.contains(where: { others[$0] != nil })
          {
            expected = .refused
          } else if others.count + routes.count > 12
            || (!routes.isEmpty && !model.owners.values.contains(tunnel)
              && Set(model.owners.values).count == 3)
          {
            expected = .full
          } else {
            expected = .replaced
            model.owners = others
            for key in keys { model.owners[key] = tunnel }
          }
          XCTAssertEqual(replace(table, tunnel, routes), expected, "step \(step)")
        }
        XCTAssertEqual(table.routeCount, model.owners.count, "step \(step)")
        XCTAssertEqual(table.tunnelCount, Set(model.owners.values).count)
        for owner in 1...4 {
          XCTAssertEqual(
            table.routeCount(for: UInt64(owner)),
            model.owners.values.filter { $0 == UInt64(owner) }.count)
        }
        for _ in 0..<6 {
          let destination = randomAddress()
          XCTAssertEqual(table.tunnel(for: destination), model.tunnel(destination), "step \(step)")
        }
      }
    }
  }

  func testMovingKeepsEveryRouteAndEmptiesTheSource() {
    withTable(routes: 8, tunnels: 3, limit: 4) { small in
      XCTAssertEqual(replace(small, 1, [v4(0, 0), v4(0x0a00_0000, 8)]), .replaced)
      XCTAssertEqual(replace(small, 2, [v4(0x0a01_0000, 16)]), .replaced)
      withTable(routes: 4, tunnels: 3, limit: 4) { tooSmall in
        XCTAssertFalse(small.move(into: tooSmall))
      }
      withTable(routes: 16, tunnels: 6, limit: 4) { large in
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.routeCount, 0)
        XCTAssertEqual(small.tunnelCount, 0)
        XCTAssertNil(small.tunnel(for: NetAddress(v4: 0x0a01_0101)))
        XCTAssertEqual(replace(small, 9, [v4(0x0a01_0000, 16)]), .replaced, "the source is usable")
        XCTAssertEqual(large.routeCount, 3)
        XCTAssertEqual(large.routeCount(for: 1), 2)
        XCTAssertEqual(large.tunnel(for: NetAddress(v4: 0x0a01_0101)), 2)
        XCTAssertEqual(large.tunnel(for: NetAddress(v4: 0x0a02_0101)), 1)
        XCTAssertEqual(large.tunnel(for: NetAddress(v4: 0x0b02_0101)), 1)
        XCTAssertEqual(replace(large, 1, [v4(0x0a00_0000, 8)]), .replaced)
        XCTAssertNil(large.tunnel(for: NetAddress(v4: 0x0b02_0101)))
        XCTAssertFalse(small.move(into: large), "the destination must be empty")
      }
    }
  }

  /// A lookup and a replacement cost what they answer: neither grows with
  /// the routes and tunnels of others.
  func testLookupAndReplacementDoNotGrowWithOtherTunnels() {
    func measure(others: Int) -> (lookup: Double, replace: Double) {
      var result = (0.0, 0.0)
      // A memo of one slot: every lookup of a new destination walks the
      // installed lengths.
      withTable(routes: others * 4 + 64, tunnels: others + 2, limit: 32, memo: 1) { table in
        for other in 0..<others {
          let routes = (0..<4).map { v4(0x4000_0000 | UInt32(other) << 8 | UInt32($0) << 6, 26) }
          XCTAssertEqual(replace(table, UInt64(100 + other), routes), .replaced)
        }
        XCTAssertEqual(replace(table, 1, [v4(0, 0), v4(0x0a00_0000, 8), v4(0x0a01_0000, 16)]), .replaced)
        var best = UInt64.max
        for _ in 0..<12 {
          var matched: UInt64 = 0
          let start = Self.nanoseconds()
          for i in 0..<4000 {
            matched &+= table.tunnel(for: NetAddress(v4: 0x0a01_0000 | UInt32(i))) ?? 0
          }
          best = min(best, Self.nanoseconds() - start)
          XCTAssertEqual(matched, 4000)
        }
        result.0 = Double(best) / 4000
        let a = (0..<32).map { v4(0x0b00_0000 | UInt32($0) << 8, 24) }
        let b = (0..<32).map { v4(0x0c00_0000 | UInt32($0) << 8, 24) }
        best = UInt64.max
        for _ in 0..<12 {
          let start = Self.nanoseconds()
          for _ in 0..<20 {
            XCTAssertEqual(replace(table, 2, a), .replaced)
            XCTAssertEqual(replace(table, 2, b), .replaced)
          }
          best = min(best, Self.nanoseconds() - start)
        }
        result.1 = Double(best) / 40
      }
      return result
    }
    let few = measure(others: 4)
    let many = measure(others: 100_000)
    print(
      "tunnel selection ns/lookup with 4 other tunnels", few.lookup, "with 100,000", many.lookup)
    print(
      "tunnel replacement of 32 routes ns with 4 other tunnels", few.replace, "with 100,000",
      many.replace)
    XCTAssertLessThan(many.lookup, few.lookup * 8 + 200)
    XCTAssertLessThan(many.replace, few.replace * 8 + 2000)
  }
}
