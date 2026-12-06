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

  func openFDs() -> Int {
    (0..<256).filter { fcntl(Int32($0), F_GETFD) != -1 }.count
  }
}
