#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import XCTest

@testable import TarwinNetHosted

final class NetHostedTests: XCTestCase {
  let v4 = NetAddress.loopback(.v4)

  func net(_ rules: [NetRule] = [], client: Bool = true, server: Bool = false) -> HostedNetwork {
    let p = NetPolicy(rules: rules)
    p.setEntitlements(NetEntitlements(client: client, server: server), for: "app")
    return HostedNetwork(policy: p)
  }
  func ready(_ fd: Int32, write: Bool = false, timeout: Int32 = 2000) -> Bool {
    var p = pollfd(fd: fd, events: Int16(write ? POLLOUT : POLLIN), revents: 0)
    return poll(&p, 1, timeout) == 1
  }
  func wait(_ fd: Int32, write: Bool = false) {
    XCTAssertTrue(ready(fd, write: write))
  }

  func testAddressesAndPrefixes() {
    XCTAssertEqual(NetAddress("10.1.2.3", port: 80)?.description, "10.1.2.3:80")
    XCTAssertEqual(NetAddress("::1", port: 5)?.description, "[::1]:5")
    XCTAssertNil(NetAddress("example.com", port: 1), "no name lookups")
    let mapped = NetAddress("::ffff:10.0.0.1", port: 0)!
    XCTAssertTrue(NetPrefix("10.0.0.0/8")!.contains(mapped))
    XCTAssertFalse(NetPrefix("10.0.0.0/8")!.contains(NetAddress("11.0.0.1", port: 0)!))
    XCTAssertTrue(NetPrefix("fe80::/10")!.contains(NetAddress("fe80::1", port: 0)!))
    XCTAssertNil(NetPrefix("10.0.0.0/33"))
    XCTAssertTrue(mapped.unmapped.family == .v4)
    XCTAssertTrue(NetAddress("169.254.1.2", port: 0)!.isLinkLocal)
    XCTAssertTrue(NetAddress("fe80::1%3", port: 0)!.isLinkLocal)
    XCTAssertTrue(NetAddress("239.255.255.250", port: 0)!.isMulticast)
    XCTAssertTrue(NetAddress("ff02::fb", port: 0)!.isMulticast)
    XCTAssertFalse(NetAddress("240.0.0.1", port: 0)!.isMulticast, "240/4 is reserved, not multicast")
    XCTAssertTrue(NetAddress("255.255.255.255", port: 0)!.isLimitedBroadcast)
    XCTAssertFalse(NetAddress("255.255.255.255", port: 0)!.isMulticast)
    XCTAssertFalse(NetAddress("192.168.1.255", port: 0)!.isLimitedBroadcast,
      "directed broadcast depends on an interface prefix")
  }

  func testScopedIPv6AddressesAreNumericAndExact() {
    let scoped = NetAddress("fe80::1%3", port: 443)!
    XCTAssertEqual(scoped.zone, 3)
    XCTAssertEqual(scoped.description, "[fe80::1%3]:443")
    XCTAssertEqual(NetAddress("fe80::1%3", port: 443), scoped)
    XCTAssertNil(NetAddress("fe80::1%lo0", port: 443), "interface names are lookups, not numeric addresses")
    XCTAssertNil(NetAddress("fe80::1%4294967296", port: 443))
    XCTAssertNil(NetAddress("127.0.0.1%1", port: 443))
    XCTAssertNotEqual(scoped, NetAddress("fe80::1%4", port: 443))
    XCTAssertTrue(NetPrefix("fe80::/10")!.contains(scoped))
    XCTAssertTrue(NetPrefix("fe80::1%3/128")!.contains(scoped))
    XCTAssertFalse(NetPrefix("fe80::1%4/128")!.contains(scoped))

    var storage = sockaddr_storage()
    withUnsafeMutableBytes(of: &storage) { destination in
      scoped.withSockaddr { source, length in
        destination.copyBytes(from: UnsafeRawBufferPointer(start: source, count: Int(length)))
      }
    }
    XCTAssertEqual(withUnsafePointer(to: &storage) { NetAddress(storage: $0) }, scoped)
  }

  func testIPv6LoopbackTcpAndUdp() throws {
    let n = net()
    let listener = try n.listen(app: "app", on: .loopback(.v6))
    let port = try XCTUnwrap(listener.local?.port)
    let client = try n.connect(app: "app", to: .loopback(.v6, port: port))
    wait(listener.fd)
    let server = try listener.accept()
    XCTAssertEqual(server.family, .v6)
    XCTAssertTrue(server.remote?.isLoopback == true)
    wait(client.fd, write: true)
    XCTAssertEqual(client.connectResult(), .some(nil))
    XCTAssertEqual(Array("v6".utf8).withUnsafeBytes { client.send($0) }, .bytes(2))
    wait(server.fd)
    var tcp = [UInt8](repeating: 0, count: 4)
    XCTAssertEqual(tcp.withUnsafeMutableBytes { server.receive(into: $0) }, .bytes(2))

    let a = try n.datagram(app: "app", on: .loopback(.v6))
    let b = try n.datagram(app: "app", on: .loopback(.v6))
    let bAddress = try XCTUnwrap(b.local)
    XCTAssertEqual(try Array("u6".utf8).withUnsafeBytes { try a.sendDatagram($0, to: bAddress) }, .bytes(2))
    wait(b.fd)
    var udp = [UInt8](repeating: 0, count: 4)
    let received = try udp.withUnsafeMutableBytes { try b.receiveDatagram(into: $0) }
    XCTAssertEqual(received?.0, 2)
    XCTAssertEqual(received?.1.family, .v6)
  }

  func testMappedIPv4UsesTheIPv4Transport() throws {
    let n = net()
    let listener = try n.listen(app: "app", on: .loopback(.v4))
    let port = try XCTUnwrap(listener.local?.port)
    let mapped = NetAddress("::ffff:127.0.0.1", port: port)!
    let client = try n.connect(app: "app", to: mapped)
    XCTAssertEqual(client.family, .v4)
    XCTAssertEqual(client.remote?.family, .v4)
    wait(listener.fd)
    let server = try listener.accept()
    XCTAssertEqual(server.family, .v4)
    wait(client.fd, write: true)
    XCTAssertEqual(client.connectResult(), .some(nil))

    let v6 = try n.datagram(app: "app", on: .loopback(.v6))
    XCTAssertThrowsError(
      try Array("x".utf8).withUnsafeBytes { try v6.sendDatagram($0, to: mapped) }
    ) { XCTAssertEqual($0 as? NetError, .host(EAFNOSUPPORT)) }
  }

  func testDualStackStreamKeepsIPv4PeersInMappedEndpointSurface() throws {
    let n = net(server: true)
    let listener = try n.listen(app: "app", on: .any(.v6), dualStack: true)
    XCTAssertTrue(listener.dualStack)
    let port = try XCTUnwrap(listener.local?.port)
    let mapped = NetAddress("::ffff:127.0.0.1", port: port)!
    let client = try n.connect(app: "app", to: mapped, dualStack: true)
    XCTAssertEqual(client.family, .v6)
    XCTAssertTrue(client.dualStack)
    XCTAssertEqual(client.remote, mapped)

    wait(listener.fd)
    let server = try listener.accept()
    XCTAssertEqual(server.family, .v6)
    XCTAssertTrue(server.dualStack)
    XCTAssertEqual(server.remote?.family, .v6)
    XCTAssertTrue(server.remote?.isIPv4Mapped == true)
    XCTAssertEqual(server.remote?.unmapped.family, .v4)
    XCTAssertTrue(server.remote?.unmapped.isLoopback == true)
    wait(client.fd, write: true)
    XCTAssertEqual(client.connectResult(), .some(nil))

    XCTAssertEqual(Array("d4".utf8).withUnsafeBytes { client.send($0) }, .bytes(2))
    wait(server.fd)
    var input = [UInt8](repeating: 0, count: 4)
    XCTAssertEqual(input.withUnsafeMutableBytes { server.receive(into: $0) }, .bytes(2))
    XCTAssertEqual(Array(input.prefix(2)), Array("d4".utf8))
  }

  func testDualStackExplicitlyMappedListenerAdmitsIPv4AndOwnsItsShadow() throws {
    let n = net(server: true)
    let probe = try n.listen(app: "app", on: .loopback(.v4))
    let port = try XCTUnwrap(probe.local?.port)
    probe.close()
    let mappedLocal = NetAddress("::ffff:127.0.0.1", port: port)!
    let listener = try n.listen(app: "app", on: mappedLocal, dualStack: true)
    XCTAssertEqual(listener.local, mappedLocal)
    XCTAssertThrowsError(try n.listen(app: "app", on: .loopback(.v4, port: port))) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE))
    }

    let client = try n.connect(app: "app", to: .loopback(.v4, port: port))
    wait(listener.fd)
    let server = try listener.accept()
    XCTAssertTrue(server.remote?.isIPv4Mapped == true)
    XCTAssertEqual(server.local, mappedLocal)
    wait(client.fd, write: true)
    XCTAssertEqual(client.connectResult(), .some(nil))
  }

  func testDualStackDatagramUsesMappedSurfaceForIPv4WireTraffic() throws {
    let n = net(server: true)
    let receiver = try n.datagram(app: "app", on: .any(.v6), dualStack: true)
    XCTAssertTrue(receiver.dualStack)
    let port = try XCTUnwrap(receiver.local?.port)
    let mapped = NetAddress("::ffff:127.0.0.1", port: port)!
    let sender = try n.connectDatagram(
      app: "app", on: .any(.v6), to: mapped, dualStack: true)
    XCTAssertEqual(sender.family, .v6)
    XCTAssertTrue(sender.dualStack)
    XCTAssertEqual(sender.remote, mapped)

    let payload = Array("mapped-udp".utf8)
    XCTAssertEqual(payload.withUnsafeBytes { sender.send(vector: [$0]) }, .bytes(payload.count))
    wait(receiver.fd)
    var input = [UInt8](repeating: 0, count: 32)
    let received = try input.withUnsafeMutableBytes {
      try receiver.receiveDatagramDetailed(vector: [$0])
    }
    XCTAssertEqual(received?.transferred, payload.count)
    XCTAssertEqual(received?.source.family, .v6)
    XCTAssertTrue(received?.source.isIPv4Mapped == true)
    XCTAssertEqual(received?.source.unmapped.family, .v4)
    let destination = try XCTUnwrap(received?.destination,
      "packet information carries the destination evidence of the IPv4 wire datagram")
    XCTAssertEqual(destination.family, .v6)
    XCTAssertTrue(destination.isIPv4Mapped)
    XCTAssertEqual(destination.unmapped.family, .v4)
    XCTAssertEqual(Array(input.prefix(payload.count)), payload)
  }

  func testDualStackEndpointsRefuseDirectIPv4SurfaceTuples() throws {
    let n = net(server: true)
    let v4Peer = NetAddress.loopback(.v4, port: 9)
    XCTAssertThrowsError(try n.connect(app: "app", to: v4Peer, dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EAFNOSUPPORT))
    }
    XCTAssertThrowsError(try n.connectDatagram(app: "app", to: v4Peer, dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EAFNOSUPPORT))
    }
    let endpoint = try n.datagram(app: "app", on: .any(.v6), dualStack: true)
    XCTAssertThrowsError(
      try Array("x".utf8).withUnsafeBytes { try endpoint.sendDatagram($0, to: v4Peer) }
    ) {
      XCTAssertEqual($0 as? NetError, .host(EAFNOSUPPORT))
    }
  }

  func testDualStackRejectsScopedMappedTuples() throws {
    let n = net(server: true)
    let scopedPeer = NetAddress("::ffff:127.0.0.1%1", port: 9)!
    XCTAssertThrowsError(try n.connect(app: "app", to: scopedPeer, dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    XCTAssertThrowsError(try n.connectDatagram(app: "app", to: scopedPeer, dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    XCTAssertThrowsError(try n.listen(app: "app", on: scopedPeer, dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    XCTAssertThrowsError(try n.datagram(app: "app", on: scopedPeer, dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    let endpoint = try n.datagram(app: "app", on: .any(.v6), dualStack: true)
    XCTAssertThrowsError(
      try Array("x".utf8).withUnsafeBytes { try endpoint.sendDatagram($0, to: scopedPeer) }
    ) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
  }

  func testDualStackListenerOwnsIPv4ShadowInEitherBindOrder() throws {
    let n = net(server: true)
    let first = try n.listen(app: "app", on: .any(.v4))
    let port = try XCTUnwrap(first.local?.port)
    XCTAssertThrowsError(try n.listen(app: "app", on: .any(.v6, port: port), dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE))
    }
    first.close()

    let dual = try n.listen(app: "app", on: .any(.v6, port: port), dualStack: true)
    XCTAssertThrowsError(try n.listen(app: "app", on: .any(.v4, port: port))) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE))
    }
    dual.close()
    let replacement = try n.listen(app: "app", on: .any(.v4, port: port))
    replacement.close()
  }

  func testDualStackDatagramOwnsIPv4ShadowInEitherBindOrder() throws {
    let n = net(server: true)
    let first = try n.datagram(app: "app", on: .any(.v4))
    let port = try XCTUnwrap(first.local?.port)
    XCTAssertThrowsError(try n.datagram(app: "app", on: .any(.v6, port: port), dualStack: true)) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE))
    }
    first.close()

    let dual = try n.datagram(app: "app", on: .any(.v6, port: port), dualStack: true)
    XCTAssertThrowsError(try n.datagram(app: "app", on: .any(.v4, port: port))) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE))
    }
    dual.close()
    let replacement = try n.datagram(app: "app", on: .any(.v4, port: port))
    replacement.close()
  }

  func testDualStackDatagramShadowSharingFollowsReuseAddress() throws {
    let n = net(server: true)
    let probe = try n.datagram(app: "app", on: .loopback(.v4))
    let port = try XCTUnwrap(probe.local?.port)
    probe.close()
    let wireTuple = NetAddress.loopback(.v4, port: port)
    let mappedTuple = NetAddress("::ffff:127.0.0.1", port: port)!
    let first = try n.datagram(app: "app", on: wireTuple, reuseAddress: true)
    let dual = try n.datagram(
      app: "app", on: mappedTuple, reuseAddress: true, dualStack: true)
    XCTAssertEqual(dual.local, mappedTuple,
      "when both endpoints carry ReuseAddress the IPv4 tuple and its dual shadow share the port")
    first.close()
    dual.close()

    let exclusive = try n.datagram(app: "app", on: wireTuple)
    XCTAssertThrowsError(
      try n.datagram(app: "app", on: mappedTuple, reuseAddress: true, dualStack: true)
    ) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE),
        "reuse remains bilateral across the dual-stack shadow boundary")
    }
    exclusive.close()
  }

  func testDualStackIPv4MulticastJoinFailsClosedWhenHostCannotRepresentIt() throws {
    #if os(macOS)
    let n = net(server: true)
    let endpoint = try n.datagram(app: "app", on: .any(.v6), dualStack: true)
    let group = NetAddress("::ffff:224.0.0.251", port: 0)!
    XCTAssertThrowsError(try endpoint.joinMulticast(group)) { error in
      guard let netError = error as? NetError, case .host = netError else {
        return XCTFail("expected a fail-closed host error, got \(error)")
      }
    }
    #endif
  }

  func testPolicyOrderAndEntitlements() {
    let p = NetPolicy(rules: [
      NetRule(.deny, app: "app", prefix: NetPrefix("192.168.0.0/16")),
      NetRule(.allow, app: "other", proto: .udp, direction: .outbound, ports: 53...53),
    ])
    p.setEntitlements(NetEntitlements(client: true), for: "app")
    p.setEntitlements(NetEntitlements(), for: "other")
    func f(_ app: String, _ d: NetDirection, _ a: String, _ port: UInt16 = 443,
      _ pr: NetProtocol = .tcp) -> NetVerdict
    { p.check(NetFlow(app: app, proto: pr, direction: d, address: NetAddress(a, port: port)!)) }
    XCTAssertEqual(f("app", .outbound, "1.1.1.1"), .allow)
    XCTAssertEqual(f("app", .outbound, "192.168.1.1"), .deny("rule"))
    XCTAssertEqual(f("app", .listen, "0.0.0.0", 8080), .deny("no server entitlement"))
    XCTAssertEqual(f("app", .listen, "127.0.0.1", 8080), .allow)
    XCTAssertEqual(f("app", .outbound, "224.0.0.251", 5353, .udp), .allow)
    XCTAssertEqual(f("other", .outbound, "1.1.1.1"), .deny("no client entitlement"))
    XCTAssertEqual(f("other", .outbound, "8.8.8.8", 53, .udp), .allow)
    XCTAssertEqual(f("ghost", .outbound, "1.1.1.1"), .deny("unknown app"))
  }

  func testLocalEntitlementIsLinkLocalAndMulticastDiscovery() {
    let p = NetPolicy()
    p.setEntitlements(NetEntitlements(local: true), for: "discovery")
    func f(_ direction: NetDirection, _ address: String, _ proto: NetProtocol = .udp) -> NetVerdict {
      p.check(NetFlow(
        app: "discovery", proto: proto, direction: direction,
        address: NetAddress(address, port: 5353)!))
    }
    XCTAssertEqual(f(.outbound, "169.254.1.2"), .allow)
    XCTAssertEqual(f(.outbound, "239.255.255.250"), .allow)
    XCTAssertEqual(f(.outbound, "fe80::1%3"), .allow)
    XCTAssertEqual(f(.outbound, "ff02::fb"), .allow)
    XCTAssertEqual(f(.outbound, "8.8.8.8"), .deny("no client entitlement"))
    XCTAssertEqual(f(.outbound, "127.0.0.1"), .deny("no client entitlement"))
    XCTAssertEqual(f(.outbound, "255.255.255.255"), .deny("broadcast"))
    XCTAssertEqual(f(.listen, "239.255.255.250"), .allow)
    XCTAssertEqual(f(.inbound, "169.254.1.2"), .allow)
    XCTAssertEqual(f(.inbound, "192.0.2.10"), .deny("no server entitlement"))
    XCTAssertEqual(
      p.check(NetFlow(
        app: "discovery", proto: .udp, direction: .inbound,
        address: NetAddress("192.0.2.10", port: 5353)!,
        local: NetAddress("239.255.255.250", port: 5353)!)),
      .allow,
      "destination evidence distinguishes multicast reception from its unicast source")
    XCTAssertEqual(
      p.check(NetFlow(
        app: "discovery", proto: .udp, direction: .inbound,
        address: NetAddress("192.0.2.10", port: 5353)!,
        local: NetAddress("192.0.2.5", port: 5353)!)),
      .deny("no server entitlement"))

    let broadcastRule = NetPolicy(rules: [
      NetRule(.allow, direction: .outbound, prefix: NetPrefix("255.255.255.255/32"))
    ])
    broadcastRule.setEntitlements(NetEntitlements(), for: "announcer")
    XCTAssertEqual(
      broadcastRule.check(NetFlow(
        app: "announcer", proto: .udp, direction: .outbound,
        address: NetAddress("255.255.255.255", port: 9)!)),
      .allow,
      "an explicit rule can authorize limited broadcast")
  }

  /// The hosted client fixture grant: app-bound allow 43871, deny 43872, terminal deny-all.
  func testClientFixtureGrant() throws {
    let p = NetPolicy(rules: [
      NetRule(.allow, app: "fixture", proto: .tcp, direction: .outbound, ports: 43871...43871),
      NetRule(.deny, app: "fixture", ports: 43872...43872),
      NetRule(.deny),
    ])
    p.setEntitlements(NetEntitlements(client: true), for: "fixture")
    let n = HostedNetwork(policy: p)
    let l = try HostedNetwork(policy: {
      let q = NetPolicy(); q.setEntitlements(NetEntitlements(client: true), for: "x"); return q
    }()).listen(app: "x", on: .loopback(.v4, port: 43871))
    defer { l.close() }
    let c = try n.connect(app: "fixture", to: .loopback(.v4, port: 43871))
    wait(c.fd, write: true)
    XCTAssertEqual(c.connectResult(), .some(nil))
    c.close()
    let before = openFDs()
    for port: UInt16 in [43872, 80] {
      XCTAssertThrowsError(try n.connect(app: "fixture", to: .loopback(.v4, port: port))) {
        XCTAssertEqual($0 as? NetError, .denied("rule"))
      }
    }
    XCTAssertThrowsError(try n.connect(app: "other", to: .loopback(.v4, port: 43871)))
    XCTAssertEqual(openFDs(), before, "no socket before a denial")
  }

  func testDeniedFlowNeverOpensASocket() throws {
    let n = net(client: false)
    let before = openFDs()
    XCTAssertThrowsError(try n.connect(app: "app", to: NetAddress("1.1.1.1", port: 443)!)) {
      XCTAssertEqual($0 as? NetError, .denied("no client entitlement"))
    }
    XCTAssertEqual(openFDs(), before)
    XCTAssertEqual(n.deniedCount, 1)
    XCTAssertEqual(n.openCount("app"), 0)
  }

  func testTcpLoopbackEcho() throws {
    let n = net()
    let l = try n.listen(app: "app", on: v4)
    let port = try XCTUnwrap(l.local?.port)
    let c = try n.connect(app: "app", to: .loopback(.v4, port: port))
    wait(l.fd)
    let s = try l.accept()
    XCTAssertTrue(s.remote?.isLoopback == true)
    wait(c.fd, write: true)
    XCTAssertEqual(c.connectResult(), .some(nil))
    let msg = Array("ping".utf8)
    XCTAssertEqual(msg.withUnsafeBytes { c.send($0) }, .bytes(4))
    wait(s.fd)
    var buf = [UInt8](repeating: 0, count: 16)
    XCTAssertEqual(buf.withUnsafeMutableBytes { s.receive(into: $0) }, .bytes(4))
    XCTAssertEqual(Array(buf.prefix(4)), msg)
    XCTAssertEqual(buf.withUnsafeMutableBytes { c.receive(into: $0) }, .wouldBlock)
    XCTAssertEqual(n.openCount("app"), 3)
    s.close()
    wait(c.fd)
    XCTAssertEqual(buf.withUnsafeMutableBytes { c.receive(into: $0) }, .closed)
    XCTAssertEqual(n.openCount("app"), 2)
  }

  func testEndpointSocketOptionsMatchNativeSemantics() throws {
    let n = net()
    let listener = try n.listen(app: "app", on: v4)
    let port = try XCTUnwrap(listener.local?.port)
    let client = try n.connect(app: "app", to: .loopback(.v4, port: port))
    wait(client.fd, write: true)
    XCTAssertEqual(client.connectResult(), .some(nil))

    XCTAssertFalse(try client.noDelay(), "NoDelay begins false, as in the native stack")
    try client.setNoDelay(true)
    XCTAssertTrue(try client.noDelay())
    try client.setNoDelay(false)
    XCTAssertFalse(try client.noDelay())

    XCTAssertFalse(try client.keepAlive())
    try client.setKeepAliveIdle(seconds: 5)
    try client.setKeepAliveInterval(seconds: 2)
    try client.setKeepAliveCount(2)
    try client.setKeepAlive(true)
    XCTAssertTrue(try client.keepAlive())
    XCTAssertEqual(try client.keepAliveIdle(), 5)
    XCTAssertEqual(try client.keepAliveInterval(), 2)
    XCTAssertEqual(try client.keepAliveCount(), 2)
    try client.setKeepAlive(false)
    XCTAssertFalse(try client.keepAlive())
    XCTAssertEqual(try client.keepAliveIdle(), 5,
      "disabling probes does not erase independently configured timing")
    XCTAssertThrowsError(try client.setKeepAliveIdle(seconds: 0)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    #if os(Linux)
    try client.setTcpUserTimeout(milliseconds: 1500)
    XCTAssertEqual(try client.tcpUserTimeout(), 1500)
    #else
    XCTAssertThrowsError(try client.setTcpUserTimeout(milliseconds: 1500)) {
      XCTAssertEqual($0 as? NetError, .host(ENOPROTOOPT),
        "Darwin has no TCP_USER_TIMEOUT mechanism, so the option fails closed")
    }
    #endif

    XCTAssertEqual(try client.lingerDeadline(), 0)
    try client.setLinger(seconds: 3)
    XCTAssertEqual(try client.lingerDeadline(), 3)
    try client.setLinger(seconds: 0)
    XCTAssertEqual(try client.lingerDeadline(), 0,
      "zero is Tarwin's graceful-background close rather than an immediate reset")
    XCTAssertThrowsError(try listener.setLinger(seconds: 3)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL),
        "Linger is stream state, not listener accept-queue state")
    }

    try client.setHopLimit(37)
    XCTAssertEqual(try client.hopLimit(), 37)
    try client.setTypeOfService(32)
    XCTAssertEqual(try client.typeOfService(), 32)
    XCTAssertThrowsError(try client.setHopLimit(0)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    XCTAssertThrowsError(try client.setTypeOfService(64)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    XCTAssertThrowsError(try listener.setHopLimit(64)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }

    let datagram = try n.datagram(app: "app", on: v4)
    try datagram.setReceiveBuffer(bytes: 65_536)
    XCTAssertEqual(try datagram.receiveBuffer(), 65_536)
    try datagram.setSendBuffer(bytes: 65_536)
    XCTAssertEqual(try datagram.sendBuffer(), 65_536)
    XCTAssertThrowsError(try datagram.setReceiveBuffer(bytes: 0)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    XCTAssertThrowsError(try client.setReceiveBuffer(bytes: 65_536)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL),
        "datagram buffer budgets are not stream resizing options")
    }

    try datagram.setBindToInterface(interfaceIndex: 1)
    XCTAssertEqual(try datagram.bindToInterface(), 1,
      "the numeric interface constraint round-trips without a host interface-name lookup")
    try datagram.setBindToInterface(interfaceIndex: 0)
    XCTAssertEqual(try datagram.bindToInterface(), 0)
    try datagram.setHopLimit(19)
    XCTAssertEqual(try datagram.hopLimit(), 19)
    try datagram.setTypeOfService(7)
    XCTAssertEqual(try datagram.typeOfService(), 7)
    XCTAssertThrowsError(try datagram.setNoDelay(true)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }

    let datagram6 = try n.datagram(app: "app", on: .loopback(.v6))
    try datagram6.setHopLimit(21)
    XCTAssertEqual(try datagram6.hopLimit(), 21)
    try datagram6.setTypeOfService(9)
    XCTAssertEqual(try datagram6.typeOfService(), 9)
    try datagram6.setBroadcastAllowed(true)
    XCTAssertTrue(try datagram6.broadcastAllowed(),
      "the gate is datagram endpoint state even though IPv6 has no limited-broadcast destination form")
  }

  func testBroadcastEndpointGateIsIndependentOfPolicy() throws {
    let broadcastPrefix = NetPrefix("255.255.255.255/32")!
    let broadcast = NetAddress("255.255.255.255", port: 9)!
    let p = NetPolicy(rules: [
      NetRule(.allow, proto: .udp, direction: .outbound, prefix: broadcastPrefix)
    ])
    p.setEntitlements(NetEntitlements(client: true), for: "app")
    let n = HostedNetwork(policy: p)
    let endpoint = try n.datagram(app: "app", on: v4)
    XCTAssertFalse(try endpoint.broadcastAllowed())
    let payload = Array("b".utf8)
    XCTAssertThrowsError(
      try payload.withUnsafeBytes { try endpoint.sendDatagram($0, to: broadcast) }
    ) {
      XCTAssertEqual($0 as? NetError, .denied("broadcast"),
        "a policy-allowed limited broadcast is still refused until the endpoint option is enabled")
    }
    XCTAssertEqual(n.deniedCount, 0,
      "the endpoint gate is not network-policy denial accounting")

    try endpoint.setBroadcastAllowed(true)
    XCTAssertTrue(try endpoint.broadcastAllowed())
    _ = try payload.withUnsafeBytes { try endpoint.sendDatagram($0, to: broadcast) }
    XCTAssertEqual(n.deniedCount, 0,
      "reaching the host routing decision means both endpoint and policy gates passed")

    let associated = try n.connectDatagram(app: "app", on: v4, to: broadcast)
    XCTAssertEqual(payload.withUnsafeBytes { associated.send(vector: [$0]) }, .denied,
      "endpointConnect cannot bypass the per-endpoint broadcast gate")
    XCTAssertThrowsError(
      try payload.withUnsafeBytes {
        var batch = [HostedDatagramSendMessage(buffers: [$0])]
        return try associated.sendDatagrams(&batch)
      }
    ) {
      XCTAssertEqual($0 as? NetError, .denied("broadcast"),
        "a batch whose first connected message hits the endpoint gate reports the refusal rather than an empty success")
    }
    try associated.setBroadcastAllowed(true)
    XCTAssertNotEqual(payload.withUnsafeBytes { associated.send(vector: [$0]) }, .denied,
      "once enabled, connected broadcast emission is decided by the host route rather than the endpoint gate")
  }

  func testDatagramReceiveTimestampsAndTruncationIPv4AndIPv6() throws {
    for family in [NetAddress.Family.v4, .v6] {
      let n = net()
      let receiver = try n.datagram(app: "app", on: .loopback(family))
      let sender = try n.datagram(app: "app", on: .loopback(family))
      let receiverAddress = try XCTUnwrap(receiver.local)
      try receiver.setReceiveTimestamps(true)
      XCTAssertTrue(try receiver.receiveTimestamps())

      let longPayload = Array("truncated".utf8)
      XCTAssertEqual(
        try longPayload.withUnsafeBytes { try sender.sendDatagram($0, to: receiverAddress) },
        .bytes(longPayload.count))
      wait(receiver.fd)
      var short = [UInt8](repeating: 0, count: 4)
      let truncated = try short.withUnsafeMutableBytes {
        try receiver.receiveDatagramDetailed(vector: [$0])
      }
      XCTAssertEqual(truncated?.transferred, short.count)
      XCTAssertEqual(truncated?.truncated, true,
        "the metadata keeps a datagram's loss-of-tail evidence instead of presenting it as a short stream read")
      let firstStamp = try XCTUnwrap(truncated?.timestampNanoseconds,
        "the host must attach receive-time evidence once the datagram timestamp option is enabled")
      XCTAssertGreaterThan(firstStamp, 0)
      XCTAssertEqual(truncated?.destination, NetAddress.loopback(family),
        "packet information exposes the local destination tuple fact rather than the sender or bound port")

      let fullPayload = Array("whole".utf8)
      XCTAssertEqual(
        try fullPayload.withUnsafeBytes { try sender.sendDatagram($0, to: receiverAddress) },
        .bytes(fullPayload.count))
      wait(receiver.fd)
      var whole = [UInt8](repeating: 0, count: 16)
      let complete = try whole.withUnsafeMutableBytes {
        try receiver.receiveDatagramDetailed(vector: [$0])
      }
      XCTAssertEqual(complete?.transferred, fullPayload.count)
      XCTAssertEqual(complete?.truncated, false)
      let secondStamp = try XCTUnwrap(complete?.timestampNanoseconds)
      XCTAssertGreaterThanOrEqual(secondStamp, firstStamp,
        "receive-time evidence is ordered with packet arrival, not with application inspection")
      XCTAssertEqual(Array(whole.prefix(fullPayload.count)), fullPayload)
      receiver.close()
      sender.close()
    }
  }

  func testListenerDropsFilteredPeers() throws {
    XCTAssertThrowsError(try net().listen(app: "app", on: .any(.v4))) {
      XCTAssertEqual($0 as? NetError, .denied("no server entitlement"))
    }
    let n = net([NetRule(.deny, direction: .inbound, prefix: NetPrefix("127.0.0.1/32"))], server: true)
    let l = try n.listen(app: "app", on: .any(.v4))
    let port = try XCTUnwrap(l.local?.port)
    let other = net()
    let c = try other.connect(app: "app", to: .loopback(.v4, port: port))
    wait(l.fd)
    XCTAssertThrowsError(try l.accept()) { XCTAssertEqual($0 as? NetError, .wouldBlock) }
    XCTAssertEqual(n.deniedCount, 1)
    wait(c.fd)
    var buf = [UInt8](repeating: 0, count: 4)
    XCTAssertEqual(buf.withUnsafeMutableBytes { c.receive(into: $0) }, .closed)
  }

  func testUdpFilteringAndReplies() throws {
    let n = net()
    let a = try n.datagram(app: "app", on: v4)
    let peer = HostedNetwork(policy: NetPolicy())
    peer.policy.setEntitlements(NetEntitlements(client: true), for: "peer")
    let b = try peer.datagram(app: "peer", on: v4)
    let bAddr = try XCTUnwrap(b.local)
    let aAddr = try XCTUnwrap(a.local)
    // b has not sent to a, and loopback inbound is allowed for client apps.
    XCTAssertEqual(try Array("hi".utf8).withUnsafeBytes { try a.sendDatagram($0, to: bAddr) }, .bytes(2))
    wait(b.fd)
    var buf = [UInt8](repeating: 0, count: 8)
    let got = try buf.withUnsafeMutableBytes { try b.receiveDatagram(into: $0) }
    XCTAssertEqual(got?.0, 2)
    XCTAssertEqual(got?.1, aAddr)
    // A rule denying the source drops the datagram unless the app sent to it.
    n.policy.setRules([NetRule(.deny, direction: .inbound, prefix: NetPrefix("127.0.0.0/8"))])
    let c = try peer.datagram(app: "peer", on: v4)
    _ = try Array("x".utf8).withUnsafeBytes { try c.sendDatagram($0, to: aAddr) }
    _ = try Array("y".utf8).withUnsafeBytes { try b.sendDatagram($0, to: aAddr) }
    wait(a.fd)
    usleep(50_000)
    let r = try buf.withUnsafeMutableBytes { try a.receiveDatagram(into: $0) }
    XCTAssertEqual(r?.1, bAddr, "reply from a contacted peer passes, stranger dropped")
    XCTAssertEqual(buf[0], UInt8(ascii: "y"))
    XCTAssertNil(try buf.withUnsafeMutableBytes { try a.receiveDatagram(into: $0) })
    XCTAssertGreaterThanOrEqual(n.deniedCount, 1)
    n.policy.setRules([NetRule(.deny, direction: .outbound, ports: 9...9)])
    XCTAssertThrowsError(
      try Array("z".utf8).withUnsafeBytes { try a.sendDatagram($0, to: .loopback(.v4, port: 9)) })
  }

  func testDatagramReuseAddressRequiresBothEndpoints() throws {
    let n = net(server: true)

    let exclusive = try n.datagram(app: "app", on: v4)
    let exclusivePort = try XCTUnwrap(exclusive.local?.port)
    let exclusiveTuple = NetAddress.loopback(.v4, port: exclusivePort)
    XCTAssertThrowsError(try n.datagram(app: "app", on: exclusiveTuple)) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE),
        "an endpoint without the creation bit cannot take an occupied tuple")
    }
    exclusive.close()

    let first = try n.datagram(app: "app", on: v4, reuseAddress: true)
    let port = try XCTUnwrap(first.local?.port)
    let tuple = NetAddress.loopback(.v4, port: port)
    XCTAssertThrowsError(try n.datagram(app: "app", on: tuple)) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE),
        "reuse is not unilateral: the newcomer must carry the bit as well")
    }
    let second = try n.datagram(app: "app", on: tuple, reuseAddress: true)
    XCTAssertEqual(second.local, tuple,
      "two datagram endpoints created with ReuseAddress share the exact tuple")

    let peer = try n.datagram(app: "app", on: v4)
    let payload = Array("shared".utf8)
    XCTAssertEqual(
      try payload.withUnsafeBytes { try peer.sendDatagram($0, to: tuple) }, .bytes(payload.count))
    XCTAssertTrue(ready(first.fd, timeout: 500) || ready(second.fd, timeout: 500),
      "the shared tuple remains a live datagram binding rather than a merely tolerated bind")
    let overlapping = try n.datagram(
      app: "app", on: .any(.v4, port: port), reuseAddress: true)
    XCTAssertEqual(overlapping.local?.port, port,
      "with ReuseAddress on both endpoints the native wildcard/specific overlap is shared")
    overlapping.close()

    let first6 = try n.datagram(app: "app", on: .loopback(.v6), reuseAddress: true)
    let port6 = try XCTUnwrap(first6.local?.port)
    let tuple6 = NetAddress.loopback(.v6, port: port6)
    XCTAssertThrowsError(try n.datagram(app: "app", on: tuple6)) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE),
        "the IPv6 ownership rule is the same as IPv4's")
    }
    let second6 = try n.datagram(app: "app", on: tuple6, reuseAddress: true)
    XCTAssertEqual(second6.local, tuple6,
      "ReuseAddress is transport-independent datagram endpoint state")
  }

  func testStreamAndDatagramBindingsShareOneTarwinPortNamespace() throws {
    let n = net(server: true)
    let datagram = try n.datagram(app: "app", on: .loopback(.v4))
    let port = try XCTUnwrap(datagram.local?.port)
    XCTAssertThrowsError(try n.listen(app: "app", on: .loopback(.v4, port: port))) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE),
        "Tarwin ownership is a (local, port) claim rather than host-independent TCP and UDP namespaces")
    }
    datagram.close()

    let listener = try n.listen(app: "app", on: .loopback(.v4, port: port))
    XCTAssertThrowsError(try n.datagram(app: "app", on: .loopback(.v4, port: port))) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE))
    }
    listener.close()
  }

  func testConnectedDatagramBindingParticipatesInTupleOwnership() throws {
    let n = net()
    let peer = NetAddress.loopback(.v4, port: 9)
    let probe = try n.datagram(app: "app", on: .loopback(.v4))
    let port = try XCTUnwrap(probe.local?.port)
    probe.close()
    let tuple = NetAddress.loopback(.v4, port: port)
    let first = try n.connectDatagram(
      app: "app", on: tuple, to: peer, reuseAddress: true)
    XCTAssertEqual(first.local, tuple)
    XCTAssertThrowsError(try n.datagram(app: "app", on: tuple)) {
      XCTAssertEqual($0 as? NetError, .host(EADDRINUSE),
        "a connected datagram binding owns its local tuple like an unconnected binding")
    }
    let second = try n.connectDatagram(
      app: "app", on: tuple, to: NetAddress.loopback(.v4, port: 10), reuseAddress: true)
    XCTAssertEqual(second.local, tuple,
      "the exact tuple can still be shared when both connected bindings carry ReuseAddress")
  }

  func testDatagramBroadcastOptionAndMulticastMembership() throws {
    let p = NetPolicy()
    p.setEntitlements(NetEntitlements(client: true), for: "app")
    let n = HostedNetwork(policy: p)
    let endpoint = try n.datagram(app: "app", on: v4)
    var enabled: Int32 = 0
    var length = socklen_t(MemoryLayout<Int32>.size)
    XCTAssertEqual(getsockopt(endpoint.fd, SOL_SOCKET, SO_BROADCAST, &enabled, &length), 0)
    XCTAssertNotEqual(enabled, 0)

    let group = NetAddress("224.0.0.1", port: 0)!
    XCTAssertThrowsError(try endpoint.joinMulticast(group)) {
      XCTAssertEqual($0 as? NetError, .denied("no server entitlement"))
    }
    XCTAssertEqual(n.deniedCount, 1)

    p.setEntitlements(NetEntitlements(client: true, local: true), for: "app")
    let loopbackInterface = if_nametoindex("lo0")
    XCTAssertNotEqual(loopbackInterface, 0)
    try endpoint.joinMulticast(group, interfaceIndex: loopbackInterface)
    try endpoint.joinMulticast(group, interfaceIndex: loopbackInterface)
    try endpoint.leaveMulticast(group, interfaceIndex: loopbackInterface)
    try endpoint.leaveMulticast(group, interfaceIndex: loopbackInterface)
    try endpoint.joinMulticast(NetAddress("224.0.0.1", port: 5353)!, interfaceIndex: loopbackInterface)
    try endpoint.leaveMulticast(group, interfaceIndex: loopbackInterface)
    XCTAssertThrowsError(try endpoint.joinMulticast(.loopback(.v4))) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    XCTAssertThrowsError(try endpoint.joinMulticast(NetAddress("ff02::1", port: 0)!)) {
      XCTAssertEqual($0 as? NetError, .host(EAFNOSUPPORT))
    }
  }

  func testMulticastDestinationAuthorizesDiscoveryResponse() throws {
    let interface = if_nametoindex("lo0")
    XCTAssertNotEqual(interface, 0)
    let p = NetPolicy()
    p.setEntitlements(NetEntitlements(local: true), for: "app")
    let n = HostedNetwork(policy: p)
    let receiver = try n.datagram(app: "app", on: .any(.v4))
    let port = try XCTUnwrap(receiver.local?.port)
    let group = NetAddress("224.0.0.250", port: 0)!
    try receiver.joinMulticast(group, interfaceIndex: interface)

    let sender = socket(AF_INET, SOCK_DGRAM, 0)
    XCTAssertGreaterThanOrEqual(sender, 0)
    defer { close(sender) }
    var loopback = in_addr()
    XCTAssertEqual(inet_pton(AF_INET, "127.0.0.1", &loopback), 1)
    XCTAssertEqual(
      setsockopt(sender, Int32(IPPROTO_IP), IP_MULTICAST_IF, &loopback, socklen_t(MemoryLayout<in_addr>.size)),
      0)
    let payload = Array("discovery".utf8)
    let sent = NetAddress("224.0.0.250", port: port)!.withSockaddr { address, length in
      payload.withUnsafeBytes { sendto(sender, $0.baseAddress, $0.count, 0, address, length) }
    }
    XCTAssertEqual(sent, payload.count)

    wait(receiver.fd)
    var buf = [UInt8](repeating: 0, count: 32)
    let received = try buf.withUnsafeMutableBytes { try receiver.receiveDatagram(into: $0) }
    XCTAssertEqual(received?.0, payload.count)
    XCTAssertEqual(Array(buf[..<payload.count]), payload)
    XCTAssertEqual(received?.1.isLoopback, true,
      "the unicast loopback source passes only because the destination was the authorized group")
  }

  func testMulticastTransmissionOptionsAndLoopControl() throws {
    let interface = if_nametoindex("lo0")
    XCTAssertNotEqual(interface, 0)
    let p = NetPolicy()
    p.setEntitlements(NetEntitlements(local: true), for: "app")
    let n = HostedNetwork(policy: p)
    let sender = try n.datagram(app: "app", on: .any(.v4))
    let receiver = try n.datagram(app: "app", on: .any(.v4))
    let port = try XCTUnwrap(receiver.local?.port)

    XCTAssertEqual(try sender.multicastTTL(), 1, "socket-standard and Tarwin multicast default")
    XCTAssertTrue(try sender.multicastLoop())
    XCTAssertEqual(try sender.multicastInterface(), 0)
    try sender.setMulticastTTL(8)
    XCTAssertEqual(try sender.multicastTTL(), 8)
    try sender.setMulticastTTL(0)
    XCTAssertEqual(try sender.multicastTTL(), 0, "zero is a valid multicast hop limit")
    try sender.setMulticastTTL(1)
    try sender.setMulticastInterface(interfaceIndex: interface)
    XCTAssertEqual(try sender.multicastInterface(), interface)

    let group = NetAddress("224.0.0.249", port: 0)!
    try receiver.joinMulticast(group, interfaceIndex: interface)
    let on = Array("loop on".utf8)
    let destination = NetAddress("224.0.0.249", port: port)!
    XCTAssertEqual(
      try on.withUnsafeBytes { try sender.sendDatagram($0, to: destination) }, .bytes(on.count))
    wait(receiver.fd)
    var buf = [UInt8](repeating: 0, count: 16)
    let looped = try buf.withUnsafeMutableBytes { try receiver.receiveDatagram(into: $0) }
    XCTAssertEqual(looped?.0, on.count)

    try sender.setMulticastLoop(false)
    XCTAssertFalse(try sender.multicastLoop())
    let off = Array("loop off".utf8)
    XCTAssertEqual(
      try off.withUnsafeBytes { try sender.sendDatagram($0, to: destination) }, .bytes(off.count))
    XCTAssertFalse(ready(receiver.fd, timeout: 100), "sender loop control suppresses the local copy")
    XCTAssertNil(try buf.withUnsafeMutableBytes { try receiver.receiveDatagram(into: $0) })

    let v6 = try n.datagram(app: "app", on: .loopback(.v6))
    try v6.setMulticastTTL(32)
    XCTAssertEqual(try v6.multicastTTL(), 32)
    try v6.setMulticastLoop(false)
    XCTAssertFalse(try v6.multicastLoop())
    try v6.setMulticastInterface(interfaceIndex: interface)
    XCTAssertEqual(try v6.multicastInterface(), interface)
  }

  func testScopedIPv6MulticastInterfaceValidation() throws {
    let p = NetPolicy()
    p.setEntitlements(NetEntitlements(local: true), for: "app")
    let n = HostedNetwork(policy: p)
    let endpoint = try n.datagram(app: "app", on: .loopback(.v6))
    let scoped = NetAddress("ff02::1%3", port: 0)!
    XCTAssertThrowsError(try endpoint.joinMulticast(scoped, interfaceIndex: 4)) {
      XCTAssertEqual($0 as? NetError, .host(EINVAL))
    }
    let loopbackInterface = if_nametoindex("lo0")
    XCTAssertNotEqual(loopbackInterface, 0)
    let loopbackGroup = try XCTUnwrap(NetAddress("ff02::1%\(loopbackInterface)", port: 0))
    try endpoint.joinMulticast(loopbackGroup)
    try endpoint.joinMulticast(loopbackGroup)
    try endpoint.leaveMulticast(loopbackGroup)
    try endpoint.leaveMulticast(loopbackGroup)
  }

  func testVectoredTcpIOAndEndpointInfo() throws {
    let n = net()
    let listener = try n.listen(app: "app", on: v4)
    let port = try XCTUnwrap(listener.local?.port)
    // Bind the client to a real local tuple before connecting. The port is
    // obtained from the host and released before use rather than hard-coded.
    let probe = try n.listen(app: "app", on: v4)
    let clientPort = try XCTUnwrap(probe.local?.port)
    probe.close()
    let client = try n.connect(
      app: "app", on: .loopback(.v4, port: clientPort), to: .loopback(.v4, port: port))
    wait(listener.fd)
    let server = try listener.accept()
    XCTAssertEqual(server.remote?.port, clientPort,
      "the pre-connect bind fixes the source tuple visible to the peer")
    wait(client.fd, write: true)
    XCTAssertEqual(client.connectResult(), .some(nil))
    try server.setReceiveTimestamps(true)
    XCTAssertTrue(try server.receiveTimestamps())

    let first = Array("he".utf8)
    let second = Array("llo".utf8)
    let sent = first.withUnsafeBytes { firstBytes in
      second.withUnsafeBytes { secondBytes in
        client.send(vector: [firstBytes, secondBytes])
      }
    }
    XCTAssertEqual(sent, .bytes(first.count + second.count))
    wait(server.fd)
    var head = [UInt8](repeating: 0, count: 2)
    var tail = [UInt8](repeating: 0, count: 8)
    let reception = head.withUnsafeMutableBytes { headBytes in
      tail.withUnsafeMutableBytes { tailBytes in
        server.receiveDetailed(vector: [headBytes, tailBytes])
      }
    }
    XCTAssertEqual(reception.outcome, .bytes(first.count + second.count))
    if let timestamp = reception.timestampNanoseconds {
      XCTAssertGreaterThan(timestamp, 0,
        "a host that exports stream receive timestamps supplies real nonzero packet evidence")
    }
    XCTAssertEqual(head + Array(tail.prefix(second.count)), first + second)

    let clientInfo = client.info()
    XCTAssertEqual(clientInfo.proto, .tcp)
    XCTAssertEqual(clientInfo.state, .connected)
    XCTAssertEqual(clientInfo.peer, .loopback(.v4, port: port))
    XCTAssertEqual(clientInfo.bytesSent, UInt64(first.count + second.count))
    let serverInfo = server.info()
    XCTAssertEqual(serverInfo.bytesReceived, UInt64(first.count + second.count))
    XCTAssertEqual(listener.info().state, .listening)
  }

  func testConnectedIPv6DatagramAndScatterGather() throws {
    let n = net()
    let server = try n.datagram(app: "app", on: .loopback(.v6))
    let serverAddress = try XCTUnwrap(server.local)
    let client = try n.connectDatagram(app: "app", on: .loopback(.v6), to: serverAddress)
    XCTAssertEqual(client.remote, serverAddress)
    XCTAssertEqual(client.info().state, .connected)
    XCTAssertEqual(client.info().proto, .udp)

    let first = Array("odd".utf8)
    let second = Array("-bound".utf8)
    let explicit = try first.withUnsafeBytes { firstBytes in
      try second.withUnsafeBytes { secondBytes in
        try client.sendDatagram(vector: [firstBytes, secondBytes], to: serverAddress)
      }
    }
    XCTAssertEqual(explicit, .bytes(first.count + second.count))
    let third = Array("-gather".utf8)
    let implicit = third.withUnsafeBytes { client.send(vector: [$0]) }
    XCTAssertEqual(implicit, .bytes(third.count))

    wait(server.fd)
    var head = [UInt8](repeating: 0, count: 2)
    var tail = [UInt8](repeating: 0, count: 16)
    let one = try head.withUnsafeMutableBytes { headBytes in
      try tail.withUnsafeMutableBytes { tailBytes in
        try server.receiveDatagram(vector: [headBytes, tailBytes])
      }
    }
    XCTAssertEqual(one?.0, first.count + second.count)
    XCTAssertEqual(
      Array(head.prefix(2)) + Array(tail.prefix(first.count + second.count - 2)),
      first + second,
      "one datagram is scattered in vector order across an odd boundary")

    wait(server.fd)
    var single = [UInt8](repeating: 0, count: 16)
    let two = try single.withUnsafeMutableBytes { try server.receiveDatagram(into: $0) }
    XCTAssertEqual(two?.0, third.count)
    XCTAssertEqual(Array(single.prefix(third.count)), third)

    XCTAssertThrowsError(
      try Array("x".utf8).withUnsafeBytes {
        try client.sendDatagram($0, to: .loopback(.v6, port: 9))
      }
    ) { XCTAssertEqual($0 as? NetError, .host(EISCONN)) }

    let clientAddress = try XCTUnwrap(client.local)
    let reply = Array("reply".utf8)
    XCTAssertEqual(
      try reply.withUnsafeBytes { try server.sendDatagram($0, to: clientAddress) },
      .bytes(reply.count))
    wait(client.fd)
    var inbound = [UInt8](repeating: 0, count: 8)
    let answer = try inbound.withUnsafeMutableBytes { try client.receiveDatagram(into: $0) }
    XCTAssertEqual(answer?.0, reply.count)
    XCTAssertEqual(answer?.1, serverAddress)

    let info = client.info()
    XCTAssertEqual(info.bytesSent, UInt64(first.count + second.count + third.count))
    XCTAssertEqual(info.bytesReceived, UInt64(reply.count))
    XCTAssertEqual(info.peer, serverAddress)

    let unconnected = try n.datagram(app: "app", on: .loopback(.v6))
    XCTAssertEqual(Array("x".utf8).withUnsafeBytes { unconnected.send(vector: [$0]) }, .closed,
      "plain send has no meaning before UDP connect fixes a peer")
  }

  func testDatagramBatchPreservesMessageBoundaries() throws {
    let n = net()
    let server = try n.datagram(app: "app", on: .loopback(.v4))
    try server.setReceiveTimestamps(true)
    let serverAddress = try XCTUnwrap(server.local)
    let client = try n.datagram(app: "app", on: .loopback(.v4))

    let first = Array("alpha".utf8)
    let second = Array("beta-and-gamma".utf8)
    let sent = try first.withUnsafeBytes { firstBytes in
      try second.withUnsafeBytes { secondBytes in
        var outgoing = [
          HostedDatagramSendMessage(buffers: [firstBytes], peer: serverAddress),
          HostedDatagramSendMessage(buffers: [secondBytes], peer: serverAddress),
        ]
        let count = try client.sendDatagrams(&outgoing)
        return (count, outgoing[0].transferred, outgoing[1].transferred)
      }
    }
    XCTAssertEqual(sent.0, 2)
    XCTAssertEqual(sent.1, first.count)
    XCTAssertEqual(sent.2, second.count)

    wait(server.fd)
    var firstIn = [UInt8](repeating: 0, count: 64)
    var secondIn = [UInt8](repeating: 0, count: 64)
    var thirdIn = [UInt8](repeating: 0, count: 64)
    let received = try firstIn.withUnsafeMutableBytes { firstBytes in
      try secondIn.withUnsafeMutableBytes { secondBytes in
        try thirdIn.withUnsafeMutableBytes { thirdBytes in
          var incoming = [
            HostedDatagramReceiveMessage(buffers: [firstBytes]),
            HostedDatagramReceiveMessage(buffers: [secondBytes]),
            HostedDatagramReceiveMessage(buffers: [thirdBytes]),
          ]
          let count = try server.receiveDatagrams(&incoming)
          if count > 0 {
            XCTAssertNotNil(incoming[0].timestampNanoseconds,
              "batch entries carry the same host receive-time evidence as singleton receives")
            XCTAssertEqual(incoming[0].destination, .loopback(.v4))
            XCTAssertFalse(incoming[0].truncated)
          }
          if count > 1 {
            XCTAssertNotNil(incoming[1].timestampNanoseconds)
            XCTAssertGreaterThanOrEqual(incoming[1].timestampNanoseconds!, incoming[0].timestampNanoseconds!)
          }
          return (
            count,
            incoming[0].transferred, Array(firstBytes.prefix(incoming[0].transferred)),
            incoming[1].transferred, Array(secondBytes.prefix(incoming[1].transferred)),
            incoming[2].transferred
          )
        }
      }
    }
    XCTAssertTrue(received.0 == 1 || received.0 == 2,
      "a nonblocking batch returns the prefix already queued; UDP does not promise both sends are visible at one instant")
    XCTAssertEqual(received.1, first.count)
    XCTAssertEqual(received.2, first)
    XCTAssertEqual(received.5, 0,
      "a batch receive never coalesces or duplicates a following datagram")
    if received.0 == 2 {
      XCTAssertEqual(received.3, second.count)
      XCTAssertEqual(received.4, second)
    } else {
      wait(server.fd)
      let later = try secondIn.withUnsafeMutableBytes { try server.receiveDatagram(into: $0) }
      XCTAssertEqual(later?.0, second.count)
      XCTAssertEqual(later.map { Array(secondIn.prefix($0.0)) }, second)
    }
    XCTAssertEqual(client.info().bytesSent, UInt64(first.count + second.count))
    XCTAssertEqual(server.info().bytesReceived, UInt64(first.count + second.count))
  }

  func testEmptyConnectedDatagramIsAValidMessage() throws {
    let n = net()
    let server = try n.datagram(app: "app", on: .loopback(.v4))
    let client = try n.connectDatagram(
      app: "app", on: .loopback(.v4), to: try XCTUnwrap(server.local))
    XCTAssertEqual(client.send(vector: []), .bytes(0),
      "zero is a valid UDP payload length, not end-of-stream")
    wait(server.fd)
    var inbound = [UInt8](repeating: 0, count: 1)
    let received = try inbound.withUnsafeMutableBytes { try server.receiveDatagram(into: $0) }
    XCTAssertEqual(received?.0, 0)
  }

  func testPerAppLimit() throws {
    let p = NetPolicy()
    p.setEntitlements(NetEntitlements(client: true), for: "app")
    let n = HostedNetwork(policy: p, perAppLimit: 2)
    let a = try n.datagram(app: "app", on: v4)
    let b = try n.datagram(app: "app", on: v4)
    XCTAssertThrowsError(try n.datagram(app: "app", on: v4)) {
      XCTAssertEqual($0 as? NetError, .limit)
    }
    a.close()
    XCTAssertNoThrow(try n.datagram(app: "app", on: v4))
    _ = b
  }

  func testBackgroundAttributionIsImmutableAndInheritedByAcceptedStreams() throws {
    let n = net(server: true)
    let listener = try n.listen(app: "app", on: v4, background: true)
    XCTAssertTrue(listener.creatorBackground)
    let port = try XCTUnwrap(listener.local?.port)
    let client = try n.connect(app: "app", to: .loopback(.v4, port: port))
    XCTAssertFalse(client.creatorBackground)
    wait(listener.fd)
    let accepted = try listener.accept()
    XCTAssertTrue(accepted.creatorBackground,
      "an accepted stream carries the service endpoint's immutable QoS attribution")

    let datagram = try n.datagram(app: "app", on: v4, background: true)
    XCTAssertTrue(datagram.creatorBackground)
    let connectedDatagram = try n.connectDatagram(
      app: "app", on: v4, to: .loopback(.v4, port: 9), background: true)
    XCTAssertTrue(connectedDatagram.creatorBackground)
  }

  func openFDs() -> Int {
    (0..<256).filter { fcntl(Int32($0), F_GETFD) != -1 }.count
  }
}
