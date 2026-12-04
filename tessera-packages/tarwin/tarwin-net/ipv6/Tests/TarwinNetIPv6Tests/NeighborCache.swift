import XCTest

@testable import TarwinNetIPv6

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free neighbor cache (decision NET-041) over storage the
/// test owns. `NeighborTests` covers the protocol through the owning form.
final class NeighborCacheTests: XCTestCase {
  private let us = NeighborLink(mac: LinkAddress(0x0200_0000_0001), address: NetAddress(v4: 0xc000_0201))!

  private func ip(_ n: Int) -> NetAddress { NetAddress(v4: 0x0a00_0000 + UInt32(n) + 2) }
  private func mac(_ n: Int) -> LinkAddress { LinkAddress(0x0200_0001_0000 + UInt64(n)) }

  private func withCache<R>(
    limit: Int, retry: UInt64 = 10, reachable: UInt64 = 20, attempts: Int = 2, delay: UInt64 = 5,
    _ body: (NeighborCache) throws -> R
  ) rethrows -> R {
    var words = [UInt64](repeating: 0xdead_beef, count: NeighborCache.storageWords(limit: limit)!)
    return try words.withUnsafeMutableBufferPointer {
      try body(
        NeighborCache(
          formatting: $0, link: us, limit: limit, retryNs: retry, reachableNs: reachable,
          attempts: attempts, delayNs: delay, key: (7, 11))!)
    }
  }

  /// The frame `body` writes into a buffer of `room` bytes, nil when it
  /// reports writing none.
  private func frame(room: Int = NeighborLink.frameBytes, _ body: (inout PacketWriter) -> Bool)
    -> [UInt8]?
  {
    var bytes = [UInt8](repeating: 0, count: room)
    let count: Int? = bytes.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      return body(&writer) ? writer.count : nil
    }
    return count.map { Array(bytes[..<$0]) }
  }

  private func resolve(_ cache: NeighborCache, _ n: Int, at now: UInt64, room: Int = NeighborLink.frameBytes)
    -> (NeighborResolution, [UInt8]?)
  {
    var step = NeighborResolution.unavailable
    let sent = frame(room: room) {
      step = cache.resolve(ip(n), now: now, into: &$0)
      return step == .send
    }
    return (step, sent)
  }

  /// Neighbor `n`'s answer to the solicitation `request`.
  private func answer(_ n: Int, to request: [UInt8]) -> [UInt8]? {
    let peer = NeighborLink(mac: mac(n), address: ip(n))!
    return frame { out in request.withPacketBytes { peer.writeReply(to: $0, into: &out) } }
  }

  @discardableResult
  private func learn(_ cache: NeighborCache, _ n: Int, at now: UInt64) throws -> Bool {
    let (step, request) = resolve(cache, n, at: now)
    XCTAssertEqual(step, .send)
    let reply = try XCTUnwrap(answer(n, to: try XCTUnwrap(request)))
    return reply.withPacketBytes { cache.confirm($0, now: now) }
  }

  /// The target address of an ARP request.
  private func target(_ request: [UInt8]) -> NetAddress? {
    request.withPacketBytes { NetAddress($0, at: 38, family: .v4) }
  }

  func testStorageShorterThanStatedAndBoundsOutsideTheLimitAreRefused() {
    XCTAssertNil(NeighborCache.storageWords(limit: 0))
    XCTAssertNil(NeighborCache.storageWords(limit: NeighborCache.limitBound + 1))
    let needed = NeighborCache.storageWords(limit: 8)!
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      let short = UnsafeMutableBufferPointer(rebasing: storage[..<(needed - 1)])
      XCTAssertNil(
        NeighborCache(
          formatting: short, link: us, limit: 8, retryNs: 1, reachableNs: 1, key: (0, 0)))
      XCTAssertNil(
        NeighborCache(
          formatting: storage, link: us, limit: 8, retryNs: 0, reachableNs: 1, key: (0, 0)))
      XCTAssertNotNil(
        NeighborCache(
          formatting: storage, link: us, limit: 8, retryNs: 1, reachableNs: 1, key: (0, 0)))
    }
  }

  func testFullCacheGivesUpATimedOutResolutionThenTheLongestStaleNeighbor() throws {
    try withCache(limit: 3) { cache in
      try learn(cache, 0, at: 1)
      try learn(cache, 1, at: 2)
      XCTAssertEqual(resolve(cache, 2, at: 3).0, .send)
      // Two fresh neighbors and a resolution in flight: nothing to give up.
      XCTAssertEqual(resolve(cache, 3, at: 4).0, .unavailable)
      XCTAssertEqual(cache.count, 3)

      // The resolution's retry deadline passes unanswered: it goes first.
      XCTAssertEqual(resolve(cache, 3, at: 13).0, .send)
      XCTAssertNil(cache.state(of: ip(2), now: 13))
      XCTAssertEqual(cache.state(of: ip(0), now: 13), .reachable)
      XCTAssertEqual(cache.state(of: ip(1), now: 13), .reachable)

      // Both neighbors age out; the one that went stale first is given up
      // and the other keeps its link address.
      XCTAssertEqual(cache.state(of: ip(0), now: 21), .stale)
      XCTAssertEqual(resolve(cache, 4, at: 22).0, .send)
      XCTAssertNil(cache.state(of: ip(0), now: 22))
      XCTAssertEqual(cache.state(of: ip(1), now: 22), .stale)
      XCTAssertEqual(resolve(cache, 1, at: 22).0, .resolved(mac(1)))

      // A neighbor in use (DELAY) and two live resolutions: full again.
      XCTAssertEqual(resolve(cache, 5, at: 22).0, .unavailable)
      XCTAssertEqual(cache.count, 3)
    }
  }

  func testAStaleNeighborUsedAgainIsNoLongerFirstToGo() throws {
    try withCache(limit: 2) { cache in
      try learn(cache, 0, at: 1)
      try learn(cache, 1, at: 2)
      XCTAssertEqual(cache.state(of: ip(0), now: 30), .stale)
      XCTAssertEqual(cache.state(of: ip(1), now: 30), .stale)
      // Traffic and then upper-layer progress make neighbor 0 fresh again.
      XCTAssertEqual(resolve(cache, 0, at: 30).0, .resolved(mac(0)))
      XCTAssertTrue(cache.confirmReachability(ip(0), now: 31))
      XCTAssertEqual(resolve(cache, 2, at: 32).0, .send)
      XCTAssertEqual(cache.state(of: ip(0), now: 32), .reachable)
      XCTAssertNil(cache.state(of: ip(1), now: 32))
    }
  }

  func testServiceWritesEveryDueProbeEarliestDeadlineFirst() throws {
    try withCache(limit: 4) { cache in
      XCTAssertEqual(resolve(cache, 2, at: 1).0, .send)
      XCTAssertEqual(resolve(cache, 0, at: 2).0, .send)
      XCTAssertEqual(resolve(cache, 1, at: 5).0, .send)
      XCTAssertEqual(cache.nextDeadline(), 11)

      XCTAssertTrue(cache.startService(now: 12))
      var targets: [NetAddress] = []
      while let probe = frame({ cache.serviceNext(into: &$0) }) {
        targets.append(try XCTUnwrap(target(probe)))
      }
      XCTAssertEqual(targets, [ip(2), ip(0)])
      XCTAssertEqual(cache.nextDeadline(), 15)

      // The clock never runs backwards for a pass.
      XCTAssertFalse(cache.startService(now: 11))

      // The attempt budget of two is spent: the unanswered go, the one
      // whose turn has not come stays.
      XCTAssertTrue(cache.startService(now: 22))
      targets = []
      while let probe = frame({ cache.serviceNext(into: &$0) }) {
        targets.append(try XCTUnwrap(target(probe)))
      }
      XCTAssertEqual(targets, [ip(1)])
      XCTAssertEqual(cache.count, 1)
      XCTAssertNil(cache.state(of: ip(2), now: 22))
      XCTAssertNil(cache.state(of: ip(0), now: 22))
    }
  }

  func testAWriterWithoutRoomForAFrameChangesNothing() throws {
    try withCache(limit: 2) { cache in
      let short = NeighborLink.frameBytes - 1
      XCTAssertEqual(resolve(cache, 0, at: 1, room: short).0, .unavailable)
      XCTAssertEqual(cache.count, 0)
      XCTAssertNil(cache.nextDeadline())

      XCTAssertEqual(resolve(cache, 0, at: 1).0, .send)
      XCTAssertTrue(cache.startService(now: 11))
      XCTAssertNil(frame(room: short) { cache.serviceNext(into: &$0) })
      XCTAssertEqual(cache.nextDeadline(), 11)
      let probe = try XCTUnwrap(frame { cache.serviceNext(into: &$0) })
      XCTAssertEqual(target(probe), ip(0))
      XCTAssertNil(frame { cache.serviceNext(into: &$0) })

      // A cached neighbor needs no writer at all.
      XCTAssertTrue(try XCTUnwrap(answer(0, to: probe)).withPacketBytes { cache.confirm($0, now: 12) })
      XCTAssertEqual(resolve(cache, 0, at: 13, room: 0).0, .resolved(mac(0)))
    }
  }

  func testAgreesWithItselfThroughChurnAcrossTheWholeCache() throws {
    // Every neighbor learned is found with its own link address after
    // thousands of others came and went through the same index.
    try withCache(limit: 64, reachable: 1_000_000) { cache in
      var now: UInt64 = 1
      for round in 0..<40 {
        for n in 0..<64 {
          now += 1
          XCTAssertTrue(try learn(cache, round * 64 + n, at: now))
        }
        for n in 0..<64 {
          XCTAssertEqual(resolve(cache, round * 64 + n, at: now).0, .resolved(mac(round * 64 + n)))
        }
        // Age everything out so the next round replaces it one by one.
        now += 1_000_001
      }
      XCTAssertEqual(cache.count, 64)
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  /// Benchmark: the egress lookup, the next deadline and a service pass
  /// with nothing due cost the same in a full cache of the largest size as
  /// in a small one.
  func testLookupAndIdleServiceCostDoesNotGrowWithTheCache() throws {
    func measure(limit: Int) throws -> Double {
      try withCache(limit: limit, reachable: 1 << 40) { cache in
        for n in 0..<limit { XCTAssertTrue(try learn(cache, n, at: UInt64(n + 1))) }
        let now = UInt64(limit + 1)
        let iterations = 200_000
        var found = 0
        var scratch = [UInt8](repeating: 0, count: NeighborLink.frameBytes)
        let start = Self.nanoseconds()
        scratch.withUnsafeMutableBytes {
          var writer = PacketWriter($0)
          for i in 0..<iterations {
            if case .resolved = cache.resolve(ip(i % limit), now: now, into: &writer) { found += 1 }
            if cache.nextDeadline() != nil, cache.startService(now: now),
              !cache.serviceNext(into: &writer)
            {
              found += 1
            }
          }
        }
        let elapsed = Self.nanoseconds() - start
        XCTAssertEqual(found, 2 * iterations)
        return Double(elapsed) / Double(iterations)
      }
    }
    let small = try measure(limit: 16)
    let large = try measure(limit: NeighborCache.limitBound)
    print("neighbor lookup + idle service: \(small) ns at 16 neighbors, \(large) ns at \(NeighborCache.limitBound)")
    // A scan of the cache would be hundreds of times slower at the bound;
    // the allowance is for cache misses and a noisy shared machine.
    XCTAssertLessThan(large, small * 20 + 2_000)
  }
}
