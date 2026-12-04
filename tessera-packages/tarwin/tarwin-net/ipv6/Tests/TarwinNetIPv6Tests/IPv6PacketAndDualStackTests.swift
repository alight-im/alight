import XCTest

@testable import TarwinNetIPv6

final class IPv6PacketAndDualStackTests: XCTestCase {
  private func v6(_ last: UInt64, prefix: UInt64 = 0x2001_0db8_0000_0000) -> NetAddress {
    NetAddress(v6High: prefix, low: last)
  }

  private func packet<R>(
    _ payload: [UInt8], path: IPv6PacketPath, nextHeader: UInt8 = 17,
    room: Int? = nil, body: ([UInt8], IPv6PacketWrite) -> R
  ) -> R {
    var bytes = [UInt8](repeating: 0, count: room ?? (40 + payload.count))
    let result = bytes.withUnsafeMutableBytes { storage -> IPv6PacketWrite in
      var writer = PacketWriter(storage)
      return payload.withPacketBytes { path.write(nextHeader: nextHeader, payload: $0, into: &writer) }
    }
    return body(bytes, result)
  }

  func testWrittenPacketParsesBackToTransportWithoutPadding() throws {
    let path = try XCTUnwrap(
      IPv6PacketPath(
        source: v6(1), destination: v6(2), hopLimit: 64, mtu: 1500,
        trafficClass: 0x2e, flowLabel: 0xabcde))
    return packet([9, 8, 7], path: path, room: 60) { bytes, result in
      XCTAssertEqual(result, .written)
      XCTAssertEqual(bytes[0] >> 4, 6)
      XCTAssertEqual(Int(word(bytes, 4)), 3)
      XCTAssertEqual(bytes[7], 64)
      let outcome = bytes.withPacketBytes { classifyIPv6Input($0) }
      guard case .transport(let header, 17, let offset, let end) = outcome else {
        return XCTFail("written packet did not classify as UDP transport: \(outcome)")
      }
      XCTAssertEqual(header.source, v6(1))
      XCTAssertEqual(header.destination, v6(2))
      XCTAssertEqual(header.trafficClass, 0x2e)
      XCTAssertEqual(header.flowLabel, 0xabcde)
      XCTAssertEqual(offset, 40)
      XCTAssertEqual(end, 43)
    }
  }

  func testMtuAndWriterRoomAreDistinctRefusals() throws {
    let path = try XCTUnwrap(
      IPv6PacketPath(source: v6(1), destination: v6(2), hopLimit: 64, mtu: 41))
    packet([0, 0], path: path) { _, result in XCTAssertEqual(result, .tooLarge) }
    let wide = try XCTUnwrap(
      IPv6PacketPath(source: v6(1), destination: v6(2), hopLimit: 64, mtu: 1500))
    packet([0, 0], path: wide, room: 41) { _, result in XCTAssertEqual(result, .noRoom) }
    XCTAssertNil(
      IPv6PacketPath(
        source: .unspecified(.v6), destination: v6(2), hopLimit: 64, mtu: 1500))
  }

  func testExtensionActionBitsDecideDeliveryOrParameterProblem() throws {
    let path = try XCTUnwrap(
      IPv6PacketPath(source: v6(1), destination: v6(2), hopLimit: 64, mtu: 1500))
    return packet([], path: path) { base, result in
      XCTAssertEqual(result, .written)
      func inserting(type: UInt8, options: [UInt8]) -> [UInt8] {
        var out = base
        out[6] = type
        out[5] = 8
        out.insert(contentsOf: [17, 0] + options, at: 40)
        return out
      }
      let skipped = inserting(type: 0, options: [5, 2, 0xaa, 0xbb, 0, 0])
      guard case .transport(_, 17, 48, 48) = skipped.withPacketBytes({ classifyIPv6Input($0) }) else {
        return XCTFail("skippable option blocked transport")
      }
      let discard = inserting(type: 0, options: [0x80, 0, 0, 0, 0, 0])
      guard case .parameterProblem(_, 2, 42) = discard.withPacketBytes({ classifyIPv6Input($0) }) else {
        return XCTFail("discard-with-error option did not carry exact evidence")
      }
      let silent = inserting(type: 0, options: [0x40, 0, 0, 0, 0, 0])
      guard case .unsupported = silent.withPacketBytes({ classifyIPv6Input($0) }) else {
        return XCTFail("silent-discard option was deliverable")
      }
    }
  }

  func testTransportChecksumRoundTripsAndDetectsAChangedByte() throws {
    let source = v6(1), destination = v6(2)
    var message: [UInt8] = [1, 2, 0, 0, 9, 8, 7]
    let checksum = try XCTUnwrap(
      message.withPacketBytes {
        ipv6TransportChecksum(
          message: $0, source: source, destination: destination, transportProtocol: 17)
      })
    putWord(&message, 2, UInt32(checksum))
    XCTAssertTrue(
      message.withPacketBytes {
        ipv6TransportChecksumValid(
          message: $0, source: source, destination: destination, transportProtocol: 17)
      })
    message[6] ^= 1
    XCTAssertFalse(
      message.withPacketBytes {
        ipv6TransportChecksumValid(
          message: $0, source: source, destination: destination, transportProtocol: 17)
      })
  }

  func testPrefixClassificationAndSourceSelection() throws {
    XCTAssertTrue(NetAddress(v6High: 0xfc00_0000_0000_0000, low: 1).isUniqueLocalV6)
    XCTAssertTrue(NetAddress(v6High: 0xfdff_ffff_ffff_ffff, low: 1).isUniqueLocalV6)
    XCTAssertFalse(NetAddress(v6High: 0xfe00_0000_0000_0000, low: 1).isUniqueLocalV6)
    let prefix = try XCTUnwrap(IPv6Prefix(base: v6(0xabcd), length: 64))
    XCTAssertEqual(prefix.base.low, 0)
    XCTAssertTrue(prefix.contains(v6(99)))
    XCTAssertFalse(prefix.contains(NetAddress(v6High: 0x2001_0db8_0000_0001, low: 99)))
    let target = v6(0x0102_0304)
    XCTAssertEqual(
      target.solicitedNodeMulticastV6,
      NetAddress(v6High: 0xff02_0000_0000_0000, low: 0x0000_0001_ff02_0304))

    let stable = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 0x1111_0000_0000_0001),
        prefixLength: 64, preferred: true, interface: 1))
    let temporary = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 0x0000_0000_0000_0002),
        prefixLength: 64, preferred: true, temporary: true, interface: 1))
    let deprecated = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 3), prefixLength: 64,
        preferred: false, temporary: true, interface: 1))
    let destination = NetAddress(v6High: 0x2001_0db8_0000_0000, low: 9)
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: destination, outgoingInterface: 1,
        candidates: [deprecated, stable, temporary]),
      temporary)
    XCTAssertEqual(
      IPv6SourceSelection.choose(destination: destination, candidates: [deprecated, stable]),
      stable)
  }

  func testRFC6724ScopeLabelsAndLoopbackSourceSelection() throws {
    let loopback = NetAddress(v6High: 0, low: 1)
    let loopCandidate = try XCTUnwrap(
      IPv6SourceCandidate(address: loopback, prefixLength: 128, interface: 0))
    XCTAssertEqual(
      IPv6SourceSelection.choose(destination: loopback, candidates: [loopCandidate]),
      loopCandidate)

    let linkDestination = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 9)
    let linkSource = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1), prefixLength: 64,
        interface: 1))
    let globalSource = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1), prefixLength: 64,
        interface: 1))
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: linkDestination, outgoingInterface: 1, candidates: [globalSource, linkSource]),
      linkSource)

    // ULA destinations and ULA sources share label 13 in the default RFC
    // 6724 policy table; that rule precedes temporary preference and longest
    // prefix matching.
    let ulaDestination = NetAddress(v6High: 0xfd12_3456_0000_0000, low: 9)
    let ulaSource = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0xfd12_3456_0000_0000, low: 1), prefixLength: 48,
        interface: 1))
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: ulaDestination, outgoingInterface: 1, candidates: [globalSource, ulaSource]),
      ulaSource)
    XCTAssertEqual(IPv6DefaultAddressPolicy.facts(for: NetAddress(v4: 0xc000_0202)).label, 4)
  }

  func testRFC6724TieBreakersUseCompositionFactsAndPrefixCaps() throws {
    let destination = NetAddress(v6High: 0x2001_0db8_1234_5678, low: 9)
    let broad = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_1234_5678, low: 1), prefixLength: 64,
        interface: 1))
    let exact = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_1234_5678, low: 2), prefixLength: 128,
        interface: 1))
    // The broad candidate shares every bit it has, but RFC 6724 caps common
    // prefix length at its /64. The /128 candidate shares more than 64 bits
    // with the destination and therefore wins rule 8.
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: destination, outgoingInterface: 1, candidates: [broad, exact]),
      exact)

    let home = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0001, low: 1), prefixLength: 64,
        interface: 1, home: true))
    let careOf = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0001, low: 2), prefixLength: 64,
        interface: 1, careOf: true))
    let mobileDestination = NetAddress(v6High: 0x2001_0db8_0000_0001, low: 9)
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: mobileDestination, outgoingInterface: 1, candidates: [careOf, home]),
      home)
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: mobileDestination, outgoingInterface: 1, preferHome: false,
        candidates: [careOf, home]),
      careOf)

    let advertised = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0002, low: 1), prefixLength: 64,
        interface: 1, advertisedByNextHop: true))
    let otherRouter = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0002, low: 2), prefixLength: 64,
        interface: 1, advertisedByNextHop: false))
    let routedDestination = NetAddress(v6High: 0x2001_0db8_0000_0002, low: 9)
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: routedDestination, outgoingInterface: 1,
        candidates: [otherRouter, advertised]),
      advertised)

    let temporary = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0003, low: 1), prefixLength: 64,
        temporary: true, interface: 1))
    let stable = try XCTUnwrap(
      IPv6SourceCandidate(
        address: NetAddress(v6High: 0x2001_0db8_0000_0003, low: 2), prefixLength: 64,
        interface: 1))
    let privacyDestination = NetAddress(v6High: 0x2001_0db8_0000_0003, low: 9)
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: privacyDestination, outgoingInterface: 1, candidates: [stable, temporary]),
      temporary)
    XCTAssertEqual(
      IPv6SourceSelection.choose(
        destination: privacyDestination, outgoingInterface: 1, preferTemporary: false,
        candidates: [stable, temporary]),
      stable)
  }

  func testDualStackWireNormalizationIsExact() throws {
    let v4 = NetAddress(v4: 0xc000_0202)
    let mapped = try XCTUnwrap(v4.v4Mapped)
    let dual = DualStackEndpointSurface(family: .v6, dualStack: true)
    XCTAssertEqual(dual.wireRemote(surface: mapped), v4)
    XCTAssertEqual(dual.wireRemote(surface: v6(2)), v6(2))
    XCTAssertEqual(dual.surfaceAddress(wire: v4), mapped)
    XCTAssertNil(DualStackEndpointSurface(family: .v4).wireRemote(surface: mapped))

    let wildcard = NetAddress.unspecified(.v6)
    XCTAssertEqual(dual.wireLocal(bound: wildcard, wireRemote: v4), .unspecified(.v4))
    XCTAssertEqual(dual.wireLocal(bound: mapped, wireRemote: v4), v4)
    XCTAssertNil(dual.wireLocal(bound: v6(1), wireRemote: v4))
    XCTAssertNil(dual.wireLocal(bound: mapped, wireRemote: v6(2)))
    XCTAssertEqual(dual.shadowLocal(surface: wildcard), .unspecified(.v4))
    XCTAssertEqual(dual.shadowLocal(surface: mapped), v4)
    XCTAssertNil(dual.shadowLocal(surface: v6(1)))
  }

  func testDualStackShadowOwnsTheIPv4PortNamespace() throws {
    let dual = DualStackEndpointSurface(family: .v6, dualStack: true)
    let v6Only = DualStackEndpointSurface(family: .v6)
    let v4Surface = DualStackEndpointSurface(family: .v4)
    let v4 = NetAddress(v4: 0xc000_0202)
    let mapped = try XCTUnwrap(v4.v4Mapped)

    XCTAssertEqual(
      dualStackBindingsConflict(
        firstSurface: .unspecified(.v6), firstPort: 80, first: dual,
        secondSurface: v4, secondPort: 80, second: v4Surface),
      true)
    XCTAssertEqual(
      dualStackBindingsConflict(
        firstSurface: v6(1), firstPort: 80, first: dual,
        secondSurface: v4, secondPort: 80, second: v4Surface),
      false)
    XCTAssertEqual(
      dualStackBindingsConflict(
        firstSurface: mapped, firstPort: 80, first: dual,
        secondSurface: v4, secondPort: 80, second: v4Surface),
      true)
    XCTAssertEqual(
      dualStackBindingsConflict(
        firstSurface: mapped, firstPort: 80, first: v6Only,
        secondSurface: v4, secondPort: 80, second: v4Surface),
      false)
  }

  func testRouteSelectionUsesOnLinkBeforeGatewayAndMapsMulticast() throws {
    let destination = v6(2)
    let gateway = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1)
    XCTAssertEqual(
      selectIPv6NextHop(destination: destination, onLink: true, gateway: gateway),
      .resolve(destination))
    XCTAssertEqual(
      selectIPv6NextHop(destination: destination, onLink: false, gateway: gateway),
      .resolve(gateway))
    XCTAssertEqual(
      selectIPv6NextHop(destination: destination, onLink: false, gateway: nil), .unavailable)
    let group = NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)
    XCTAssertEqual(
      selectIPv6NextHop(destination: group, onLink: false, gateway: nil), .multicast(group))
    XCTAssertEqual(
      ipv6LinkDestination(.multicast(group)), .link(LinkAddress(0x3333_0000_0001)))
  }
}
