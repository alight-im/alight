import XCTest

@testable import TarwinNetIPv6

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free neighbor runtime (decision NET-053) over storage the
/// test owns. `NdRuntimeTests` covers the protocol through the owning form.
final class NeighborRuntimeTests: XCTestCase {
  private let second: UInt64 = 1_000_000_000
  private let v4 = NeighborLink(mac: LinkAddress(0x0200_0000_0001), address: NetAddress(v4: 0x0a00_0001))!
  private let v6 = NeighborLink(
    mac: LinkAddress(0x0200_0000_0001), address: NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1))!

  /// Identifiers that are the same for every prefix.
  private struct Fixed: AddressIdentifiers {
    func stable(prefix: UInt64, attempt: UInt8) -> UInt64 { 0x0102_0304_0506_0708 + UInt64(attempt) }
    func random() -> UInt64 { 0 }
  }

  private func ip(_ n: Int) -> NetAddress { NetAddress(v4: 0x0a00_0002 + UInt32(n)) }

  /// A runtime in fresh words with a frame buffer of `room` bytes.
  private func withRuntime<R>(
    _ link: NeighborLink, limit: Int = 16, reachable: UInt64 = 30_000_000_000,
    room: Int = NeighborRuntime.frameBytes, discovery: Bool = false,
    _ body: (inout NeighborRuntime, UnsafeMutableRawBufferPointer) throws -> R
  ) rethrows -> R {
    let cacheWords = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: NeighborCache.storageWords(limit: limit)!)
    cacheWords.initialize(repeating: 0xdead_beef)
    let tableWords = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: RouterDiscoveryTable.storageWords(capacity: 16)!)
    tableWords.initialize(repeating: 0xdead_beef)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: room, alignment: 8)
    defer {
      cacheWords.deallocate()
      tableWords.deallocate()
      scratch.deallocate()
    }
    let cache = NeighborCache(
      formatting: cacheWords, link: link, limit: limit, retryNs: second, reachableNs: reachable,
      key: (7, 11))!
    let table = discovery ? RouterDiscoveryTable(formatting: tableWords, link: link) : nil
    var runtime = NeighborRuntime(cache: cache, discovery: table)!
    return try body(&runtime, scratch)
  }

  private func bytes(_ frame: PacketBytes) -> [UInt8] { (0..<frame.count).map { frame[$0] } }

  /// Neighbor `n`'s answer to the solicitation `request`.
  private func answer(_ n: Int, to request: [UInt8]) -> [UInt8]? {
    let peer = NeighborLink(mac: LinkAddress(0x0200_0001_0000 + UInt64(n)), address: ip(n))!
    var reply = [UInt8](repeating: 0, count: NeighborLink.frameBytes)
    let count: Int? = reply.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      return request.withPacketBytes { peer.writeReply(to: $0, into: &writer) } ? writer.count : nil
    }
    return count.map { Array(reply[..<$0]) }
  }

  /// Resolve neighbor `n` and take its answer; true when it is then cached.
  private func learn(
    _ runtime: inout NeighborRuntime, _ n: Int, at now: UInt64, _ scratch: UnsafeMutableRawBufferPointer
  ) -> Bool {
    var probe: [UInt8] = []
    guard
      runtime.resolve(ip(n), at: now, scratch: scratch, emit: { probe = self.bytes($0); return true })
        == .send, let reply = answer(n, to: probe)
    else { return false }
    var identifiers = Fixed()
    return reply.withPacketBytes {
      runtime.inputFrame(
        $0, at: now, identifiers: &identifiers, scratch: scratch, allowRouter: { _, _ in true },
        emit: { _ in true })
    }
  }

  func testDiscoveryOfAnotherLinkIsRefused() {
    var cacheWords = [UInt64](repeating: 0, count: NeighborCache.storageWords(limit: 4)!)
    var tableWords = [UInt64](repeating: 0, count: RouterDiscoveryTable.storageWords(capacity: 16)!)
    let other = NeighborLink(
      mac: LinkAddress(0x0200_0000_0002), address: NetAddress(v6High: 0xfe80_0000_0000_0000, low: 2))!
    cacheWords.withUnsafeMutableBufferPointer { cacheStorage in
      tableWords.withUnsafeMutableBufferPointer { tableStorage in
        let cache = NeighborCache(
          formatting: cacheStorage, link: v6, limit: 4, retryNs: 1, reachableNs: 1, key: (0, 0))!
        let table = RouterDiscoveryTable(formatting: tableStorage, link: other)!
        XCTAssertNil(NeighborRuntime(cache: cache, discovery: table))
        XCTAssertNotNil(NeighborRuntime(cache: cache))
      }
    }
  }

  func testResolutionIsHandedToEmitAndCompletedByTheAnswer() {
    withRuntime(v4) { runtime, scratch in
      XCTAssertTrue(learn(&runtime, 0, at: 0, scratch))
      var emitted = 0
      let step = runtime.resolve(ip(0), at: 1, scratch: scratch) { _ in emitted += 1; return true }
      XCTAssertEqual(step, .resolved(LinkAddress(0x0200_0001_0000)))
      XCTAssertEqual(emitted, 0)
    }
  }

  func testAProbeTheInterfaceRefusesIsUnavailableAndRetriedByService() {
    withRuntime(v4) { runtime, scratch in
      XCTAssertEqual(runtime.resolve(ip(0), at: 0, scratch: scratch) { _ in false }, .unavailable)
      var identifiers = Fixed()
      var probes: [[UInt8]] = []
      let deadline = runtime.neighborDeadline()
      XCTAssertNotNil(deadline)
      _ = runtime.service(at: deadline!, identifiers: &identifiers, scratch: scratch) {
        probes.append(self.bytes($0))
        return true
      }
      XCTAssertEqual(probes.count, 1)
      XCTAssertNotNil(answer(0, to: probes[0]))
    }
  }

  /// A frame buffer too small for a frame sends nothing and loses nothing:
  /// the probe that was due is sent by the next pass that has room.
  func testServiceWithoutRoomLeavesWhatIsDueDue() {
    withRuntime(v4) { runtime, scratch in
      XCTAssertEqual(runtime.resolve(ip(0), at: 0, scratch: scratch) { _ in true }, .send)
      let deadline = runtime.neighborDeadline()!
      var identifiers = Fixed()
      let small = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<20])
      var sent = 0
      let next = runtime.service(at: deadline, identifiers: &identifiers, scratch: small) { _ in
        sent += 1
        return true
      }
      XCTAssertEqual(sent, 0)
      XCTAssertEqual(next, deadline)
      _ = runtime.service(at: deadline, identifiers: &identifiers, scratch: scratch) { _ in
        sent += 1
        return true
      }
      XCTAssertEqual(sent, 1)
    }
  }

  func testAnIPv4RuntimeHasNoRouterExchange() {
    withRuntime(v4) { runtime, scratch in
      XCTAssertNil(runtime.startRouterSolicitations(at: 0))
      var writer = PacketWriter(scratch)
      XCTAssertFalse(runtime.writeRouterSolicitation(into: &writer))
      XCTAssertEqual(writer.count, 0)
      var identifiers = Fixed()
      var visited = 0
      runtime.forEachRouter(at: 0, identifiers: &identifiers) { _ in visited += 1 }
      runtime.forEachAddress(at: 0, identifiers: &identifiers) { _ in visited += 1 }
      XCTAssertEqual(visited, 0)
    }
  }

  /// The exchange sends as many solicitations as the interface accepts up
  /// to its budget, never two in one pass, and reports each next deadline.
  func testRouterSolicitationsAreSpacedAndBounded() {
    withRuntime(v6, discovery: true) { runtime, scratch in
      var identifiers = Fixed()
      var solicitations: [UInt64] = []
      var now = runtime.startRouterSolicitations(at: 5, delayNs: 7)
      XCTAssertEqual(now, 12)
      XCTAssertNil(runtime.startRouterSolicitations(at: 5))
      var refused = false
      while let at = now {
        let accept = !(solicitations.count == 1 && !refused)
        if !accept { refused = true }
        let before = solicitations.count
        let next = runtime.service(at: at, identifiers: &identifiers, scratch: scratch) {
          guard $0.count > 54, $0[54] == 133 else { return true }
          if accept { solicitations.append(at) }
          return accept
        }
        XCTAssertLessThanOrEqual(solicitations.count - before, 1)
        if let next { XCTAssertGreaterThan(next, at) }
        now = next
      }
      // One refused transmission delayed the exchange and was not counted.
      XCTAssertEqual(solicitations.count, 3)
      XCTAssertEqual(Set(solicitations).count, 3)
      XCTAssertGreaterThan(solicitations[1] - solicitations[0], solicitations[2] - solicitations[1])
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  /// Benchmark: an egress resolution and a timer pass with nothing due cost
  /// the same over a full cache of the largest size as over a small one.
  func testResolveAndIdleServiceCostDoesNotGrowWithTheCache() {
    func measure(limit: Int) -> Double {
      withRuntime(v4, limit: limit, reachable: 1 << 40) { runtime, scratch in
        for n in 0..<limit { XCTAssertTrue(learn(&runtime, n, at: UInt64(n + 1), scratch)) }
        let now = UInt64(limit + 1)
        let iterations = 200_000
        var identifiers = Fixed()
        var found = 0
        var sent = 0
        let start = Self.nanoseconds()
        for i in 0..<iterations {
          if case .resolved = runtime.resolve(ip(i % limit), at: now, scratch: scratch, emit: { _ in
            sent += 1
            return true
          }) { found += 1 }
          if runtime.service(at: now, identifiers: &identifiers, scratch: scratch, emit: { _ in
            sent += 1
            return true
          }) != nil { found += 1 }
        }
        let elapsed = Self.nanoseconds() - start
        XCTAssertEqual(found, 2 * iterations)
        XCTAssertEqual(sent, 0)
        return Double(elapsed) / Double(iterations)
      }
    }
    let small = measure(limit: 16)
    let large = measure(limit: NeighborCache.limitBound)
    print("neighbor runtime resolve + idle service: \(small) ns at 16 neighbors, \(large) ns at \(NeighborCache.limitBound)")
    // A scan of the cache would be hundreds of times slower at the bound;
    // the allowance is for cache misses and a noisy shared machine.
    XCTAssertLessThan(large, small * 20 + 2_000)
  }
}
