import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class MulticastTests: XCTestCase {
  private let v4group: [UInt8] = [239, 1, 2, 3]
  private let v6group: [UInt8] = [0xff, 0x02] + Array(repeating: 0, count: 13) + [7]
  private func endpoint(_ v6: Bool) -> UdpEndpoint {
    var e = UdpEndpoint(process: 9, family: v6 ? .v6 : .v4, port: 5000, limit: 1)
    // A unicast local binding: multicast delivery must not reach it until
    // the group is joined.
    e.local = v6 ? [0xfe, 0x80] + Array(repeating: 0, count: 13) + [2] : [192, 0, 2, 2]
    return e
  }
  private func packet(to dst: [UInt8], v6: Bool) -> [UInt8] {
    let src: [UInt8] = v6 ? [0xfe, 0x80] + Array(repeating: 0, count: 13) + [9] : [192, 0, 2, 9]
    let route = UdpRoute(
      family: v6 ? .v6 : .v4, source: src, destination: dst, sourcePort: 4000,
      destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(route, [1, 2, 3]) else {
      XCTFail()
      return []
    }
    return ip
  }
  private func matches(_ e: UdpEndpoint, _ bytes: [UInt8]) -> Bool {
    guard case .accepted(let d) = decodeUdp(bytes) else { return false }
    return e.matches(d, bytes, 1)
  }
  func testJoinValidation() {
    for v6 in [false, true] {
      var e = endpoint(v6)
      let group = v6 ? v6group : v4group
      XCTAssertTrue(e.join(group))
      // Joins are idempotent and wrong-family or unicast addresses reject.
      XCTAssertTrue(e.join(group))
      XCTAssertEqual(e.groups.count, 1)
      XCTAssertFalse(e.join(v6 ? v4group : v6group))
      XCTAssertFalse(e.join(v6 ? [0xfe, 0x80] + Array(repeating: 0, count: 14) : [192, 0, 2, 1]))
      XCTAssertEqual(e.groups.count, 1)
      XCTAssertTrue(e.leave(group))
      XCTAssertTrue(e.leave(group))
      XCTAssertTrue(e.groups.isEmpty)
    }
  }
  func testMulticastDeliveryRequiresMembership() {
    for v6 in [false, true] {
      var e = endpoint(v6)
      let group = v6 ? v6group : v4group
      let wire = packet(to: group, v6: v6)
      // Before joining, the unicast-bound endpoint does not match.
      XCTAssertFalse(matches(e, wire))
      XCTAssertTrue(e.join(group))
      XCTAssertTrue(matches(e, wire))
      XCTAssertTrue(e.leave(group))
      XCTAssertFalse(matches(e, wire))
    }
  }
  func testUnjoinedMulticastGroupsDoNotMatch() {
    var e = endpoint(false)
    XCTAssertTrue(e.join(v4group))
    let other = packet(to: [239, 9, 9, 9], v6: false)
    XCTAssertFalse(matches(e, other))
    // A unicast datagram to the bound address still matches while joined.
    XCTAssertTrue(matches(e, packet(to: [192, 0, 2, 2], v6: false)))
  }
  func testMulticastTtlOverridesRouteHops() {
    var e = endpoint(false)
    // Default multicast TTL is 1 regardless of the route's unicast hops.
    XCTAssertEqual(e.effectiveHops(destination: v4group, routeHops: 64), 1)
    // Unicast keeps the route value.
    XCTAssertEqual(e.effectiveHops(destination: [192, 0, 2, 9], routeHops: 64), 64)
    e.multicastTtl = 8
    XCTAssertEqual(e.effectiveHops(destination: v4group, routeHops: 64), 8)
    XCTAssertEqual(e.effectiveHops(destination: [192, 0, 2, 9], routeHops: 64), 64)
    // IPv6 same shape.
    var e6 = endpoint(true)
    XCTAssertEqual(e6.effectiveHops(destination: v6group, routeHops: 64), 1)
    e6.multicastTtl = 32
    XCTAssertEqual(e6.effectiveHops(destination: v6group, routeHops: 64), 32)
    XCTAssertEqual(
      e6.effectiveHops(destination: [0xfe, 0x80] + Array(repeating: 0, count: 13) + [9], routeHops: 64), 64)
    // Loop flag defaults to the socket-standard true.
    XCTAssertTrue(e.multicastLoop)
    XCTAssertTrue(e6.multicastLoop)
  }
  func testUnboundEndpointAlsoRequiresMembership() {
    // An endpoint with no local binding matches any unicast destination,
    // but multicast always requires the join: it is the receiver's only
    // declaration of interest.
    var e = UdpEndpoint(process: 9, family: .v4, port: 5000, limit: 1)
    XCTAssertTrue(matches(e, packet(to: [192, 0, 2, 2], v6: false)))
    XCTAssertFalse(matches(e, packet(to: v4group, v6: false)))
    XCTAssertTrue(e.join(v4group))
    XCTAssertTrue(matches(e, packet(to: v4group, v6: false)))
  }
}
