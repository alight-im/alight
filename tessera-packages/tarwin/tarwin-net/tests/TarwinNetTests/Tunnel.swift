import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TunnelTests: XCTestCase {
  private func v4Packet(_ destination: [UInt8]) -> [UInt8] {
    var packet = [UInt8](repeating: 0, count: 20)
    packet[0] = 0x45
    packet[2] = 20
    for i in 0..<4 { packet[16 + i] = destination[i] }
    return packet
  }

  private func v6Packet(_ destination: [UInt8]) -> [UInt8] {
    var packet = [UInt8](repeating: 0, count: 40)
    packet[0] = 0x60
    for i in 0..<16 { packet[24 + i] = destination[i] }
    return packet
  }

  func testLongestPrefixSelectionAndAtomicReplacement() {
    var table = NetworkTunnelTable()
    let defaultV4 = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    // Host bits are spelling, not identity: this is the 192.0.2.0/24 route.
    let part = NetworkTunnelRoute(family: .v4, prefix: [192, 0, 2, 77], prefixLength: 24)!
    XCTAssertTrue(table.replace(tunnel: 1, routes: [defaultV4]))
    XCTAssertTrue(table.replace(tunnel: 2, routes: [part]))

    XCTAssertEqual(table.tunnel(forPacket: v4Packet([192, 0, 2, 9])), 2)
    XCTAssertEqual(table.tunnel(forPacket: v4Packet([198, 51, 100, 9])), 1)
    XCTAssertNil(table.tunnel(forPacket: v6Packet(Array(repeating: 0, count: 15) + [1])))

    // A conflicting exact normalized prefix rejects the whole replacement:
    // tunnel 1 keeps its old default-route generation and tunnel 2 keeps
    // the contested /24 rather than either side becoming half-installed.
    let conflict = NetworkTunnelRoute(family: .v4, prefix: [192, 0, 2, 0], prefixLength: 24)!
    XCTAssertFalse(table.replace(tunnel: 1, routes: [defaultV4, conflict]))
    XCTAssertEqual(table.tunnel(forPacket: v4Packet([192, 0, 2, 9])), 2)
    XCTAssertEqual(table.tunnel(forPacket: v4Packet([198, 51, 100, 9])), 1)

    // Successful replacement invalidates exact-destination memos too: the
    // second address was cached under tunnel 1's default route above.
    XCTAssertTrue(table.replace(tunnel: 1, routes: []))
    XCTAssertNil(table.tunnel(forPacket: v4Packet([198, 51, 100, 9])))
  }

  func testV6LongestPrefixSelection() {
    var table = NetworkTunnelTable()
    let defaultV6 = NetworkTunnelRoute(
      family: .v6, prefix: Array(repeating: 0, count: 16), prefixLength: 0)!
    var prefix = Array(repeating: UInt8(0), count: 16)
    prefix[0] = 0x20
    prefix[1] = 0x01
    prefix[2] = 0x0d
    prefix[3] = 0xb8
    let documentation = NetworkTunnelRoute(family: .v6, prefix: prefix, prefixLength: 32)!
    XCTAssertTrue(table.replace(tunnel: 4, routes: [defaultV6]))
    XCTAssertTrue(table.replace(tunnel: 5, routes: [documentation]))
    var destination = prefix
    destination[15] = 9
    XCTAssertEqual(table.tunnel(forPacket: v6Packet(destination)), 5)
    destination[2] = 0x0d
    destination[3] = 0xb9
    XCTAssertEqual(table.tunnel(forPacket: v6Packet(destination)), 4)
  }

  private func makeWorker() -> NetWorker {
    NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
  }

  @discardableResult
  private func makeTunnel(_ worker: NetWorker, koid: UInt64 = 9, packetLimit: Int = 8) -> Bool {
    XCTAssertTrue(worker.createEndpoint(koid: koid))
    XCTAssertEqual(
      worker.activateTunnelEndpoint(
        koid: koid, entitlements: NetWorker.networkVpn, packetLimit: packetLimit, byteLimit: 1 << 20),
      nil)
    return worker.binding(of: koid) != nil
  }

  func testFixedTunnelObjectTableCapacityMutationAndReuse() {
    let store = TunnelObjectStore(capacity: 1, packetLimit: 2, byteLimit: 64)!
    XCTAssertTrue(store.table.insert(11, packetLimit: 1, byteLimit: 16))
    XCTAssertFalse(
      store.table.insert(22, packetLimit: 2, byteLimit: 64),
      "fixed tunnel-object geometry is full")
    let egress = NetEgress(connection: 1, bytes: [1, 2, 3], notBefore: 0, flow: 7, background: false)
    XCTAssertEqual(store.table.withTunnel(11) { $0.enqueue(egress) }, true)
    XCTAssertEqual(store.table.withTunnel(11) { $0.queuedPackets }, 1)

    XCTAssertTrue(store.table.remove(11))
    XCTAssertTrue(store.table.insert(22, packetLimit: 2, byteLimit: 64))
    XCTAssertEqual(store.table.withTunnel(22) { $0.queuedPackets }, 0)
  }


  func testTunnelObjectGeometryIsExplicitAtActivation() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
      tunnelCapacity: 1, tunnelSlotPacketLimit: 4, tunnelSlotByteLimit: 512)
    XCTAssertTrue(worker.createEndpoint(koid: 9))
    XCTAssertEqual(
      worker.activateTunnelEndpoint(
        koid: 9, entitlements: NetWorker.networkVpn, packetLimit: 5, byteLimit: 512),
      .tableFull)
    XCTAssertEqual(
      worker.activateTunnelEndpoint(
        koid: 9, entitlements: NetWorker.networkVpn, packetLimit: 4, byteLimit: 513),
      .tableFull)
    XCTAssertNil(
      worker.activateTunnelEndpoint(
        koid: 9, entitlements: NetWorker.networkVpn, packetLimit: 4, byteLimit: 512))
    XCTAssertTrue(worker.createEndpoint(koid: 10))
    XCTAssertEqual(
      worker.activateTunnelEndpoint(
        koid: 10, entitlements: NetWorker.networkVpn, packetLimit: 2, byteLimit: 128),
      .tableFull,
      "the one fixed tunnel-object slot is occupied")
    worker.destroyEndpoint(koid: 9)
    XCTAssertNil(
      worker.activateTunnelEndpoint(
        koid: 10, entitlements: NetWorker.networkVpn, packetLimit: 2, byteLimit: 128))
  }

  func testTunnelSelectionKeyDrawsRemainAtActivation() {
    var draws = 0
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1,
      entropy: {
        draws += 1
        return (UInt32(draws), nil)
      })
    let constructed = draws
    XCTAssertTrue(makeTunnel(worker, koid: 9))
    XCTAssertEqual(draws - constructed, 4, "the first empty selection is keyed at activation")
    worker.destroyEndpoint(koid: 9)
    XCTAssertTrue(makeTunnel(worker, koid: 10))
    XCTAssertEqual(draws - constructed, 8, "an emptied selection is keyed afresh")
  }

  func testFixedTunnelRouteMemoryRefusesGrowthHonestly() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
      endpointLimit: 2, tunnelRouteCapacity: 1, tunnelRouteLimitPerTunnel: 1)
    XCTAssertEqual(worker.tunnelRouteCapacity, 1)
    XCTAssertTrue(makeTunnel(worker, koid: 9))
    XCTAssertTrue(worker.createEndpoint(koid: 10))
    XCTAssertNil(
      worker.activateTunnelEndpoint(koid: 10, entitlements: NetWorker.networkVpn))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    let host = NetworkTunnelRoute(family: .v4, prefix: [192, 0, 2, 9], prefixLength: 32)!
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [captureAll], entitlements: NetWorker.networkVpn))

    // The second tunnel's nonconflicting route would need a second fixed
    // route slot. Nothing half-installs and the first tunnel's selection
    // remains intact.
    XCTAssertEqual(
      worker.configureTunnel(koid: 10, routes: [host], entitlements: NetWorker.networkVpn),
      .tableFull)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.routes, 1)
    XCTAssertEqual(worker.tunnelSnapshot(10)?.routes, 0)

    // Withdrawing the first selection reuses fixed memory; it is not growth
    // deferred until a later configuration.
    XCTAssertNil(worker.clearTunnelRoutes(koid: 9, entitlements: NetWorker.networkVpn))
    XCTAssertNil(worker.configureTunnel(koid: 10, routes: [host], entitlements: NetWorker.networkVpn))
    XCTAssertEqual(worker.tunnelSnapshot(10)?.routes, 1)
  }

  func testTunnelRouteLimitIsAtomicPolicyRefusal() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
      endpointLimit: 1, tunnelRouteCapacity: 2, tunnelRouteLimitPerTunnel: 1)
    XCTAssertTrue(makeTunnel(worker, koid: 9))
    let first = NetworkTunnelRoute(family: .v4, prefix: [192, 0, 2, 0], prefixLength: 24)!
    let second = NetworkTunnelRoute(family: .v4, prefix: [198, 51, 100, 0], prefixLength: 24)!
    XCTAssertEqual(
      worker.configureTunnel(koid: 9, routes: [first, second], entitlements: NetWorker.networkVpn),
      .invalidTuple)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.routes, 0)
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [first], entitlements: NetWorker.networkVpn))
    XCTAssertEqual(worker.tunnelSnapshot(9)?.routes, 1)
  }

  func testTunnelRequiresVpnEntitlementAndCapturesSelectedEgress() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 9))
    XCTAssertEqual(
      worker.activateTunnelEndpoint(koid: 9, entitlements: NetWorker.networkClient), .denied)
    XCTAssertNil(
      worker.activateTunnelEndpoint(koid: 9, entitlements: NetWorker.networkVpn))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [captureAll], entitlements: NetWorker.networkVpn))

    let source: [UInt8] = [192, 0, 2, 1]
    let destination: [UInt8] = [192, 0, 2, 2]
    XCTAssertNotNil(worker.ping(source: source, destination: destination, at: 1))
    XCTAssertTrue(worker.drainDriver().isEmpty)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 1)
    XCTAssertEqual(worker.endpointSignals(9) & 3, 3)  // readable and writable

    let drained = worker.drainTunnel(koid: 9, maxPackets: 1)
    XCTAssertEqual(drained?.count, 1)
    XCTAssertEqual(Array(drained?[0].bytes[16..<20] ?? []), destination)
    XCTAssertGreaterThan(drained?[0].notBefore ?? 0, 0)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 0)
  }

  func testTunnelHandoffCompletesChecksumOffloadSeedsAndPreservesMetadata() {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [198, 51, 100, 2],
      sourcePort: 5000, destinationPort: 6000, hops: 64, mtu: 1500)
    guard case .packet(let partial) = udpOutput(route, [1, 2, 3, 4], checksumOffload: true),
      case .packet(let complete) = udpOutput(route, [1, 2, 3, 4], checksumOffload: false)
    else { return XCTFail("UDP output did not encode") }
    XCTAssertNotEqual(partial, complete)

    let tunnelStore = TunnelObjectStore(capacity: 1, packetLimit: 2, byteLimit: 4096)!
    XCTAssertTrue(tunnelStore.table.insert(1, packetLimit: 2, byteLimit: 4096))
    let egress = NetEgress(
      connection: 44, bytes: partial, notBefore: 99, flow: 77, background: true)
    XCTAssertEqual(tunnelStore.table.withTunnel(1) { $0.enqueue(egress, finishUdpChecksum: true) }, true)
    guard
      let selected = tunnelStore.table.withTunnel(1, { $0.drain(maxPackets: 1) })?.first
    else { return XCTFail("no tunnel packet") }
    XCTAssertEqual(selected.bytes, complete)
    XCTAssertEqual(selected.connection, 44)
    XCTAssertEqual(selected.notBefore, 99)
    XCTAssertEqual(selected.flow, 77)
    XCTAssertTrue(selected.background)

    let softwareStore = TunnelObjectStore(capacity: 1, packetLimit: 1, byteLimit: 4096)!
    XCTAssertTrue(softwareStore.table.insert(1, packetLimit: 1, byteLimit: 4096))
    let wireExact = NetEgress(
      connection: 44, bytes: partial, notBefore: 99, flow: 77, background: true)
    XCTAssertEqual(softwareStore.table.withTunnel(1) { $0.enqueue(wireExact) }, true)
    XCTAssertEqual(
      softwareStore.table.withTunnel(1) { $0.drain(maxPackets: 1) }?.first?.bytes, partial)
  }

  func testTunnelCaptureExpandsTcpSuperframeIntoWirePackets() {
    let local: [UInt8] = [192, 0, 2, 2]
    let remote: [UInt8] = [192, 0, 2, 1]
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
      interfaceOffloads: .tcpSegmentation)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: local, prefixLength: 24)!
    ])
    XCTAssertTrue(makeTunnel(worker))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [captureAll], entitlements: NetWorker.networkVpn))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success = worker.connectEndpoint(
      2, remote: remote, remotePort: 80, localPort: 0x8144, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 1_000_000)
    else { return XCTFail("connect refused") }
    guard let capturedSyn = worker.drainTunnel(koid: 9, maxPackets: 1)?.first,
      let syn = tcpSegment(capturedSyn.bytes)
    else { return XCTFail("tunnel did not capture SYN") }
    let synAck = wire(
      70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: syn.sequence &+ 1, window: 60_000)
    XCTAssertTrue(worker.injectTunnel(koid: 9, frame: synAck))
    worker.runPass(at: 2_000_000)
    _ = worker.drainTunnel(koid: 9, maxPackets: 8)
    // BBR's initial congestion window admits one segment. Acknowledging it
    // grows the window; the next write is the one large enough to batch.
    let firstPayload = [UInt8](repeating: 10, count: 1460)
    XCTAssertEqual(worker.writeStream(2, firstPayload[...], at: 3_000_000), firstPayload.count)
    guard let first = worker.drainTunnel(koid: 9, maxPackets: 8)?
      .compactMap({ tcpSegment($0.bytes) }).first(where: { !$0.payload.isEmpty })
    else { return XCTFail("first data packet missing") }
    let acknowledge = wire(
      71, [], ack: first.sequence &+ UInt32(first.payload.count), window: 60_000)
    XCTAssertTrue(worker.injectTunnel(koid: 9, frame: acknowledge))
    worker.runPass(at: 4_000_000)
    _ = worker.drainTunnel(koid: 9, maxPackets: 8)
    let payload = [UInt8](repeating: 11, count: 2920)
    XCTAssertEqual(worker.writeStream(2, payload[...], at: 5_000_000), payload.count)
    guard let captured = Optional(worker.drainTunnel(koid: 9, maxPackets: 8) ?? [])
    else { return XCTFail("tunnel drain failed") }
    let data = captured.compactMap { tcpSegment($0.bytes) }.filter { !$0.payload.isEmpty }
    XCTAssertEqual(data.count, 2)
    XCTAssertEqual(data.reduce(0) { $0 + $1.payload.count }, payload.count)
    if data.count == 2 {
      XCTAssertEqual(data[1].sequence, data[0].sequence &+ UInt32(data[0].payload.count))
      XCTAssertEqual(Array(data[0].payload) + Array(data[1].payload), payload)
    }
    XCTAssertTrue(worker.drainDriver().isEmpty)
  }

  /// An explicit segmentation scratch smaller than one wire segment is
  /// capture backpressure, and all-or-none admission means no leading segment
  /// enters the endpoint. The write remains retryable in the TCP pump rather
  /// than being partially committed.
  func testTunnelCaptureSmallSegmentationScratchIsAtomicBackpressure() {
    let local: [UInt8] = [192, 0, 2, 2]
    let remote: [UInt8] = [192, 0, 2, 1]
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
      interfaceOffloads: .tcpSegmentation, tunnelSegmentScratchBytes: 64)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: local, prefixLength: 24)!
    ])
    XCTAssertTrue(makeTunnel(worker))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [captureAll], entitlements: NetWorker.networkVpn))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success = worker.connectEndpoint(
      2, remote: remote, remotePort: 80, localPort: 0x8144, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 1_000_000)
    else { return XCTFail("connect refused") }
    guard let capturedSyn = worker.drainTunnel(koid: 9, maxPackets: 1)?.first,
      let syn = tcpSegment(capturedSyn.bytes)
    else { return XCTFail("tunnel did not capture SYN") }
    let synAck = wire(
      70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: syn.sequence &+ 1, window: 60_000)
    XCTAssertTrue(worker.injectTunnel(koid: 9, frame: synAck))
    worker.runPass(at: 2_000_000)
    _ = worker.drainTunnel(koid: 9, maxPackets: 8)
    // Open the congestion window with one ordinary segment exactly as the
    // positive expansion test does; scratch applies only to a multi-packet
    // software expansion, not to this one wire packet.
    let firstPayload = [UInt8](repeating: 10, count: 1460)
    XCTAssertEqual(worker.writeStream(2, firstPayload[...], at: 3_000_000), firstPayload.count)
    guard let first = worker.drainTunnel(koid: 9, maxPackets: 8)?
      .compactMap({ tcpSegment($0.bytes) }).first(where: { !$0.payload.isEmpty })
    else { return XCTFail("first data packet missing") }
    let acknowledge = wire(
      71, [], ack: first.sequence &+ UInt32(first.payload.count), window: 60_000)
    XCTAssertTrue(worker.injectTunnel(koid: 9, frame: acknowledge))
    worker.runPass(at: 4_000_000)
    _ = worker.drainTunnel(koid: 9, maxPackets: 8)
    let payload = [UInt8](repeating: 11, count: 2920)
    XCTAssertEqual(worker.writeStream(2, payload[...], at: 5_000_000), payload.count)
    XCTAssertEqual(worker.drainTunnel(koid: 9, maxPackets: 8)?.count ?? 0, 0)
  }

  func testTunnelBackpressureDoesNotLeakSelectedTraffic() {
    let worker = makeWorker()
    XCTAssertTrue(makeTunnel(worker, packetLimit: 1))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [captureAll], entitlements: NetWorker.networkVpn))
    let source: [UInt8] = [192, 0, 2, 1]
    let destination: [UInt8] = [192, 0, 2, 2]
    XCTAssertNotNil(worker.ping(source: source, destination: destination, at: 1))
    // The second packet cannot enter the bounded application handoff. It is
    // backpressure/loss inside the VPN path, never a fallback leak to the NIC.
    XCTAssertNil(worker.ping(source: source, destination: destination, at: 2))
    XCTAssertTrue(worker.drainDriver().isEmpty)
    XCTAssertEqual(worker.drainTunnel(koid: 9, maxPackets: 1)?.count, 1)
    XCTAssertNotNil(worker.ping(source: source, destination: destination, at: 3))
    XCTAssertTrue(worker.drainDriver().isEmpty)
  }

  func testDecapsulatedInputUsesOrdinaryNetworkInput() {
    let worker = makeWorker()
    XCTAssertTrue(makeTunnel(worker))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [captureAll], entitlements: NetWorker.networkVpn))
    let source: [UInt8] = [192, 0, 2, 1]
    let destination: [UInt8] = [192, 0, 2, 2]
    XCTAssertNotNil(worker.ping(source: source, destination: destination, at: 1))
    guard let request = worker.drainTunnel(koid: 9, maxPackets: 1)?.first
    else { return XCTFail("no captured echo request") }

    XCTAssertTrue(worker.injectTunnel(koid: 9, frame: request.bytes))
    worker.runPass(at: 2)
    guard let reply = worker.drainTunnel(koid: 9, maxPackets: 1)?.first
    else { return XCTFail("decapsulated request produced no echo reply") }
    XCTAssertEqual(reply.bytes[20], 0)  // ICMP echo reply, generated by ordinary input
    XCTAssertEqual(worker.tunnelSnapshot(9)?.sentBytes, UInt64(request.bytes.count))
  }

  func testTunnelInjectionIsBoundedUntilPassConsumesInput() {
    let worker = makeWorker()
    XCTAssertTrue(makeTunnel(worker, packetLimit: 1))
    let frame = v4Packet([192, 0, 2, 2])  // structurally short input: dropped by ordinary validation
    XCTAssertTrue(worker.injectTunnel(koid: 9, frame: frame))
    XCTAssertFalse(worker.injectTunnel(koid: 9, frame: frame))
    XCTAssertEqual(worker.endpointSignals(9) & 2, 0)  // not writable while input memory is occupied
    worker.runPass(at: 1)
    XCTAssertTrue(worker.injectTunnel(koid: 9, frame: frame))
  }

  func testTunnelWireCompletionAtPacketScale() {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [198, 51, 100, 2],
      sourcePort: 5000, destinationPort: 6000, hops: 64, mtu: 1500)
    let payload = [UInt8](repeating: 0x5a, count: 1200)
    guard case .packet(let partial) = udpOutput(route, payload, checksumOffload: true)
    else { return XCTFail("UDP output did not encode") }
    let tunnelStore = TunnelObjectStore(capacity: 1, packetLimit: 1_024, byteLimit: 2 << 20)!
    XCTAssertTrue(tunnelStore.table.insert(1, packetLimit: 1_024, byteLimit: 2 << 20))
    var best = Int64.max
    for _ in 0..<12 {
      let start = ContinuousClock.now
      for index in 0..<1_000 {
        let admitted = tunnelStore.table.withTunnel(1) {
          $0.enqueue(
            NetEgress(
              connection: 1, bytes: partial, notBefore: UInt64(index), flow: 7,
              background: false),
            finishUdpChecksum: true)
        }
        if admitted != true {
          XCTFail("bounded tunnel refused within its batch capacity")
        }
      }
      let drained = tunnelStore.table.withTunnel(1) { $0.drain(maxPackets: 1_024) }?.count
      let elapsed = ContinuousClock.now - start
      let parts = elapsed.components
      best = min(best, parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000)
      XCTAssertEqual(drained, 1_000)
    }
    print("tunnel wire-complete handoff ns/packet at 1200-byte payload", Double(best) / 1_000)
    XCTAssertGreaterThan(best, 0)
  }

  func testTunnelLookupAtInstalledPrefixLengthScale() {
    var table = NetworkTunnelTable()
    let defaultV4 = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertTrue(table.replace(tunnel: 1, routes: [defaultV4]))
    // Fill every non-default IPv4 prefix length with a distinct route owner.
    // Lookup cost is then a function of the 32-bit address-shape ceiling,
    // never of how many tunnels or same-length routes the policy contains.
    for length in 1...31 {
      let route = NetworkTunnelRoute(
        family: .v4, prefix: [UInt8(length), 0, 0, 0], prefixLength: UInt8(length))!
      XCTAssertTrue(table.replace(tunnel: UInt64(length + 1), routes: [route]))
    }
    let packet = v4Packet([198, 51, 100, 9])
    var best = Int64.max
    for _ in 0..<20 {
      var matched: UInt64 = 0
      let start = ContinuousClock.now
      for _ in 0..<2_000 {
        if let owner = table.tunnel(forPacket: packet) { matched &+= owner }
      }
      let elapsed = ContinuousClock.now - start
      let parts = elapsed.components
      best = min(best, parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000)
      XCTAssertEqual(matched, 2_000)
    }
    print("tunnel longest-prefix lookup ns/lookup at 32 lengths", Double(best) / 2_000)
    XCTAssertGreaterThan(best, 0)
  }

  func testDestroyingTunnelWithdrawsRoutesAndQueue() {
    let worker = makeWorker()
    XCTAssertTrue(makeTunnel(worker))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertNil(worker.configureTunnel(koid: 9, routes: [captureAll], entitlements: NetWorker.networkVpn))
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 1)
    worker.destroyEndpoint(koid: 9)
    XCTAssertNil(worker.tunnelSnapshot(9))
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 2))
    XCTAssertEqual(worker.drainDriver().count, 1)
  }
}
