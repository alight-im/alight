import XCTest

@testable import TarwinNetIPv6

/// IPv6 next-hop selection and link destination derivation: the host
/// packet-path contract over on-link prefixes and configured gateways.
final class IPv6RoutingTests: XCTestCase {
  private func global(_ low: UInt64) -> NetAddress {
    NetAddress(v6High: 0x2001_0db8_0000_0000, low: low)
  }

  /// Owner memory for one route table, kept alive for the whole test.
  private final class RouteStorage {
    let words: UnsafeMutableBufferPointer<UInt64>
    init(capacity: Int) {
      words = .allocate(capacity: EthernetRouteTable.storageWords(capacity: capacity)!)
    }
    deinit { words.deallocate() }
  }

  private func table(
    capacity: Int = 8, storage: RouteStorage
  ) -> EthernetRouteTable {
    EthernetRouteTable(
      formatting: storage.words, capacity: capacity, key: (0x1234_5678, 0x9abc_def0))!
  }

  func testMulticastSelectsMappedGroupWithoutResolution() {
    let group = NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)
    switch selectIPv6NextHop(destination: group, onLink: false, gateway: nil) {
    case .multicast(let address): XCTAssertEqual(address, group)
    default: XCTFail("multicast must select its mapped group")
    }
  }

  func testOnLinkUnicastResolvesDestinationItself() {
    let destination = global(7)
    switch selectIPv6NextHop(destination: destination, onLink: true, gateway: nil) {
    case .resolve(let nextHop): XCTAssertEqual(nextHop, destination)
    default: XCTFail("an on-link destination is its own next hop")
    }
  }

  func testOffLinkUnicastResolvesGateway() {
    let gateway = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1)
    switch selectIPv6NextHop(destination: global(9), onLink: false, gateway: gateway) {
    case .resolve(let nextHop): XCTAssertEqual(nextHop, gateway)
    default: XCTFail("an off-link destination resolves its gateway")
    }
  }

  func testOffLinkWithoutGatewayIsUnavailable() {
    XCTAssertEqual(
      selectIPv6NextHop(destination: global(9), onLink: false, gateway: nil), .unavailable)
  }

  func testNonUnicastGatewayDoesNotSubstitute() {
    let multicast = NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)
    XCTAssertEqual(
      selectIPv6NextHop(destination: global(9), onLink: false, gateway: multicast), .unavailable)
  }

  func testUnspecifiedLoopbackAndV4AreUnavailable() {
    XCTAssertEqual(
      selectIPv6NextHop(
        destination: NetAddress.unspecified(.v6), onLink: true, gateway: nil), .unavailable)
    XCTAssertEqual(
      selectIPv6NextHop(
        destination: NetAddress(v6High: 0, low: 1), onLink: true, gateway: nil), .unavailable)
    XCTAssertEqual(
      selectIPv6NextHop(
        destination: NetAddress(v4: 0x0a00_0001), onLink: true, gateway: nil), .unavailable)
  }

  func testRouteTableSelectionUsesLongestCoveringPrefix() {
    let storage = RouteStorage(capacity: 8)
    let table = table(capacity: 8, storage: storage)
    let prefix = NetAddress(v6High: 0x2001_0db8_0000_0000, low: 0)
    XCTAssertTrue(table.add(prefix: prefix, length: 32))
    let destination = global(5)
    switch selectIPv6NextHop(destination: destination, routes: table) {
    case .resolve(let nextHop): XCTAssertEqual(nextHop, destination)
    default: XCTFail("a covering prefix makes the destination on-link")
    }
  }

  func testRouteTableSelectionFallsBackToGateway() {
    let storage = RouteStorage(capacity: 8)
    let table = table(capacity: 8, storage: storage)
    let gateway = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1)
    XCTAssertTrue(table.setGateway(family: .v6, gateway))
    switch selectIPv6NextHop(destination: global(5), routes: table) {
    case .resolve(let nextHop): XCTAssertEqual(nextHop, gateway)
    default: XCTFail("no covering prefix selects the gateway")
    }
  }

  func testMulticastLinkDestinationIsRfc2464Mapped() {
    let group = NetAddress(v6High: 0xff02_0000_0000_0000, low: 0x0000_0001_ffab_cdef)
    guard case .link(let mac) = ipv6LinkDestination(.multicast(group)) else {
      return XCTFail("multicast maps to a link address")
    }
    XCTAssertEqual(mac.value, 0x3333_ffab_cdef)
  }

  func testResolvedUnicastLinkDestination() {
    let resolved = LinkAddress(0x0200_0000_00aa)
    XCTAssertEqual(
      ipv6LinkDestination(.resolve(global(1)), resolved: resolved), .link(resolved))
  }

  func testUnresolvedUnicastLinkDestination() {
    XCTAssertEqual(ipv6LinkDestination(.resolve(global(1))), .unresolved)
  }

  func testInvalidNextHopHasNoLinkDestination() {
    let loopback = NetAddress(v6High: 0, low: 1)
    XCTAssertEqual(
      ipv6LinkDestination(.resolve(loopback), resolved: LinkAddress(0x0200_0000_00aa)),
      .unavailable)
  }

  func testUnavailableNextHopHasNoLinkDestination() {
    XCTAssertEqual(ipv6LinkDestination(.unavailable), .unavailable)
  }
}
