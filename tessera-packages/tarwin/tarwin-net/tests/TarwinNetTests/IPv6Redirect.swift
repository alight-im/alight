import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// ICMPv6 Redirect wire validation, exact-destination cache behavior and
/// the neighbor-cache evidence Redirect carries.
final class IPv6RedirectTests: XCTestCase {
  private let hostMac = LinkAddress(0x0200_0000_00aa)
  private let routerMac = LinkAddress(0x0200_0000_0101)
  private let targetMac = LinkAddress(0x0200_0000_0202)
  private let host = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 0x0200_00ff_fe00_00aa)
  private let firstHop = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1)

  private func global(_ low: UInt64) -> NetAddress {
    NetAddress(v6High: 0x2001_0db8_0000_0000, low: low)
  }

  private func linkLocal(_ low: UInt64) -> NetAddress {
    NetAddress(v6High: 0xfe80_0000_0000_0000, low: low)
  }

  private func copy(_ address: NetAddress, into bytes: inout [UInt8], at: Int) {
    for i in 0..<16 { bytes[at + i] = address[i] }
  }

  private func copy(_ mac: LinkAddress, into bytes: inout [UInt8], at: Int) {
    for i in 0..<6 { bytes[at + i] = mac[i] }
  }

  /// A wire redirect. The checksum is calculated after all explicit fields
  /// are written so mutations in individual tests can be checksummed again.
  private func redirectFrame(
    source: NetAddress? = nil, target: NetAddress, destination: NetAddress,
    targetLink: LinkAddress? = nil, hopLimit: UInt8 = 255, optionLengthUnit: UInt8 = 1
  ) -> [UInt8] {
    let optionBytes = targetLink == nil ? 0 : Int(optionLengthUnit) * 8
    let icmpBytes = 40 + optionBytes
    var frame = [UInt8](repeating: 0, count: 54 + icmpBytes)
    copy(hostMac, into: &frame, at: 0)
    copy(routerMac, into: &frame, at: 6)
    putWord(&frame, 12, 0x86dd)
    frame[14] = 0x60
    putWord(&frame, 18, UInt32(icmpBytes))
    frame[20] = 58
    frame[21] = hopLimit
    copy(source ?? firstHop, into: &frame, at: 22)
    copy(host, into: &frame, at: 38)
    frame[54] = 137
    copy(target, into: &frame, at: 62)
    copy(destination, into: &frame, at: 78)
    if let targetLink, optionBytes >= 8 {
      frame[94] = 2
      frame[95] = optionLengthUnit
      copy(targetLink, into: &frame, at: 96)
    }
    return frame
  }

  private func checksum(_ frame: inout [UInt8]) {
    frame[56] = 0
    frame[57] = 0
    let n = Int(word(frame, 18))
    let sum = ndSum(frame, n)
    putWord(&frame, 56, 0xffff ^ (sum & 0xffff))
  }

  private func validRedirect(
    target: NetAddress? = nil, destination: NetAddress? = nil, targetLink: LinkAddress? = nil,
    source: NetAddress? = nil, hopLimit: UInt8 = 255, optionLengthUnit: UInt8 = 1
  ) -> [UInt8] {
    var frame = redirectFrame(
      source: source, target: target ?? linkLocal(2), destination: destination ?? global(5),
      targetLink: targetLink, hopLimit: hopLimit, optionLengthUnit: optionLengthUnit)
    checksum(&frame)
    return frame
  }

  private func withCache<R>(
    capacity: Int = 4, _ body: (IPv6RedirectCache) throws -> R
  ) rethrows -> R {
    var words = [UInt64](repeating: 0, count: IPv6RedirectCache.storageWords(capacity: capacity)!)
    return try words.withUnsafeMutableBufferPointer {
      try body(IPv6RedirectCache(formatting: $0, capacity: capacity, key: (19, 23))!)
    }
  }

  func testValidRedirectParsesAndInstallsOnlyForTheCurrentFirstHop() throws {
    let frame = validRedirect(targetLink: targetMac)
    let parsed = try XCTUnwrap(frame.withPacketBytes { parseIPv6Redirect($0) })
    XCTAssertEqual(parsed.source, firstHop)
    XCTAssertEqual(parsed.target, linkLocal(2))
    XCTAssertEqual(parsed.destination, global(5))
    XCTAssertEqual(parsed.targetLink, targetMac)
    XCTAssertFalse(parsed.destinationIsOnLink)

    try withCache { cache in
      let wrong = linkLocal(9)
      XCTAssertNil(frame.withPacketBytes { cache.accept($0, firstHop: wrong) })
      XCTAssertEqual(cache.count, 0)
      let accepted = try XCTUnwrap(frame.withPacketBytes { cache.accept($0, firstHop: firstHop) })
      XCTAssertEqual(accepted.target, linkLocal(2))
      XCTAssertEqual(accepted.targetLink, targetMac)
      XCTAssertEqual(cache.lookup(global(5)), accepted)
      XCTAssertNil(cache.lookup(global(6)))
    }
  }

  func testInvalidRedirectEvidenceIsRefused() {
    // Hop limit other than 255 is not neighbor discovery evidence.
    var badHop = validRedirect()
    badHop[21] = 254
    checksum(&badHop)
    XCTAssertNil(badHop.withPacketBytes { parseIPv6Redirect($0) })

    // A multicast target can never be a next hop.
    let multicastTarget = validRedirect(
      target: NetAddress(v6High: 0xff02_0000_0000_0000, low: 5))
    XCTAssertNil(multicastTarget.withPacketBytes { parseIPv6Redirect($0) })

    // A target different from the destination must be the link-local
    // address of a router; a global address cannot claim to be that router.
    let globalRouter = validRedirect(target: global(9))
    XCTAssertNil(globalRouter.withPacketBytes { parseIPv6Redirect($0) })

    // A zero-length option violates the fixed unit-length option grammar.
    var badOption = validRedirect(targetLink: targetMac)
    badOption[95] = 0
    checksum(&badOption)
    XCTAssertNil(badOption.withPacketBytes { parseIPv6Redirect($0) })
  }

  func testDirectRedirectMeansTheDestinationItselfIsResolvedOnLink() throws {
    let frame = validRedirect(target: global(7), destination: global(7), targetLink: targetMac)
    try withCache { cache in
      let accepted = try XCTUnwrap(frame.withPacketBytes { cache.accept($0, firstHop: firstHop) })
      XCTAssertTrue(accepted.destinationIsOnLink)
      XCTAssertEqual(accepted.target, global(7))
      XCTAssertEqual(try XCTUnwrap(cache.lookup(global(7))).target, global(7))
    }
  }

  func testReplacementBecomesNewestAndCapacityEvictsTheOldestRedirect() throws {
    try withCache(capacity: 2) { cache in
      XCTAssertTrue(cache.install(destination: global(1), target: linkLocal(2)))
      XCTAssertTrue(cache.install(destination: global(2), target: linkLocal(3)))
      XCTAssertTrue(
        cache.install(destination: global(1), target: linkLocal(4), targetLink: targetMac))
      XCTAssertEqual(cache.count, 2)
      XCTAssertTrue(cache.install(destination: global(3), target: linkLocal(5)))
      XCTAssertEqual(cache.count, 2)
      // The replacement refreshed destination 1, so destination 2 was oldest.
      XCTAssertNotNil(cache.lookup(global(1)))
      XCTAssertNil(cache.lookup(global(2)))
      XCTAssertNotNil(cache.lookup(global(3)))
      XCTAssertEqual(try XCTUnwrap(cache.lookup(global(1))).target, linkLocal(4))
      XCTAssertEqual(try XCTUnwrap(cache.lookup(global(1))).targetLink, targetMac)

      XCTAssertTrue(cache.remove(global(1)))
      XCTAssertFalse(cache.remove(global(1)))
      XCTAssertTrue(cache.install(destination: global(4), target: linkLocal(6)))
      XCTAssertNotNil(cache.lookup(global(4)))
    }
  }

  func testRedirectTargetLinkEvidenceEntersNeighborCacheAsStale() throws {
    let link = try XCTUnwrap(
      NeighborLink(mac: hostMac, address: linkLocal(0x0200_00ff_fe00_00aa)))
    var words = [UInt64](repeating: 0, count: NeighborCache.storageWords(limit: 2)!)
    try words.withUnsafeMutableBufferPointer { storage in
      let cache = try XCTUnwrap(
        NeighborCache(
          formatting: storage, link: link, limit: 2, retryNs: 10, reachableNs: 100,
          key: (3, 5)))
      XCTAssertTrue(cache.learn(global(5), mac: targetMac, now: 1))
      XCTAssertEqual(cache.state(of: global(5), now: 1), .stale)

      var scratch = [UInt8](repeating: 0, count: NeighborLink.frameBytes)
      try scratch.withUnsafeMutableBytes { bytes in
        var writer = PacketWriter(bytes)
        XCTAssertEqual(cache.resolve(global(5), now: 2, into: &writer), .resolved(targetMac))
      }
      // Use of the stale mapping starts the RFC delay/probe path; Redirect
      // evidence itself must not be treated as fresh reachability proof.
      XCTAssertEqual(cache.state(of: global(5), now: 2), .delay)

      // A changed target link option replaces resolution evidence but
      // remains stale rather than leapfrogging NUD.
      let replacement = LinkAddress(0x0200_0000_0303)
      XCTAssertTrue(cache.learn(global(5), mac: replacement, now: 3))
      XCTAssertEqual(cache.state(of: global(5), now: 3), .stale)
    }
  }

  func testEthernetLinkRefusesRedirectFromAnotherSource() throws {
    let link = try XCTUnwrap(EthernetLink(mac: hostMac.bytes))
    let runtime = try XCTUnwrap(
      NdRuntime(interface: XCTUnwrap(NeighborInterface(mac: hostMac.bytes, address: host.bytes))))
    XCTAssertTrue(link.attach(runtime))
    XCTAssertTrue(link.setGateway(family: .v6, firstHop.bytes))

    let wrongSource = validRedirect(targetLink: targetMac, source: linkLocal(9))
    guard case .packet = link.input(wrongSource, at: 0, emit: { _ in true }) else {
      return XCTFail("a redirect from a non-current first hop was consumed as control traffic")
    }
    let payload: [UInt8] = [1]
    let packet = [0x60, 0, 0, 0, 0, UInt8(payload.count), 17, 64] + host.bytes + global(5).bytes
      + payload
    var controlOnly = false
    XCTAssertEqual(
      link.output(packet, at: 1, emit: { frame in
        controlOnly = frame.bytes.count > 54 && frame.bytes[20] == 58 && frame.bytes[54] == 135
        return true
      }), .queued)
    XCTAssertTrue(controlOnly, "the refused redirect must leave ordinary first-hop resolution in control")
  }

  func testEthernetLinkInstallsRedirectAndUsesTargetLinkEvidence() throws {
    let link = try XCTUnwrap(EthernetLink(mac: hostMac.bytes))
    let runtime = try XCTUnwrap(
      NdRuntime(interface: XCTUnwrap(NeighborInterface(mac: hostMac.bytes, address: host.bytes))))
    XCTAssertTrue(link.attach(runtime))
    XCTAssertTrue(link.setGateway(family: .v6, firstHop.bytes))

    let frame = validRedirect(targetLink: targetMac)
    XCTAssertEqual(link.input(frame, at: 0, emit: { _ in true }), .consumed)

    // The exact destination now resolves through the redirect target rather
    // than the original first hop. Because the redirect carried target
    // link-layer evidence, transmission needs no neighbor solicitation first.
    let payload: [UInt8] = [1, 2]
    let packet = [0x60, 0, 0, 0, 0, UInt8(payload.count), 17, 64] + host.bytes + global(5).bytes
      + payload
    var emitted: [LinkFrame] = []
    XCTAssertEqual(
      link.output(packet, at: 1, emit: { emitted.append($0); return true }), .sent)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(Array(emitted[0].bytes[0..<6]), targetMac.bytes)

    // A redirect for another exact destination does not widen into a prefix.
    var otherEmitted = false
    let otherPacket = [0x60, 0, 0, 0, 0, UInt8(payload.count), 17, 64] + host.bytes + global(6).bytes
      + payload
    XCTAssertEqual(
      link.output(otherPacket, at: 2, emit: { _ in otherEmitted = true; return true }), .queued)
    XCTAssertTrue(otherEmitted)  // The original first-hop solicitation, not data.
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  /// Benchmark: exact lookup and eviction replacement cost the keyed hash
  /// and constant-time eviction list, not the number of redirects held.
  func testRedirectCacheCostDoesNotGrowWithCapacity() throws {
    func measure(capacity: Int) throws -> (lookup: Double, replacement: Double) {
      try withCache(capacity: capacity) { cache in
        for i in 0..<capacity {
          XCTAssertTrue(cache.install(destination: global(UInt64(i + 1)), target: linkLocal(2)))
        }
        let iterations = 100_000
        var found = 0
        var start = Self.nanoseconds()
        for i in 0..<iterations {
          if cache.lookup(global(UInt64(i % capacity + 1))) != nil { found += 1 }
        }
        let lookup = Double(Self.nanoseconds() - start) / Double(iterations)
        XCTAssertEqual(found, iterations)

        start = Self.nanoseconds()
        for i in 0..<20_000 {
          _ = cache.install(
            destination: global(UInt64(capacity + 1 + i)), target: linkLocal(UInt64(3 + i % 8)))
        }
        let replacement = Double(Self.nanoseconds() - start) / 20_000
        XCTAssertEqual(cache.count, capacity)
        return (lookup, replacement)
      }
    }
    let small = try measure(capacity: 16)
    let large = try measure(capacity: IPv6RedirectCache.capacityBound)
    print(
      "ipv6 redirect cache: lookup \(small.lookup)->\(large.lookup) ns, replacement \(small.replacement)->\(large.replacement) ns"
    )
    XCTAssertLessThan(large.lookup, small.lookup * 20 + 1_000)
    XCTAssertLessThan(large.replacement, small.replacement * 20 + 1_000)
  }
}
