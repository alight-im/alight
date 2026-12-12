import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// §27.3 endpoint filters: a verdict on each packet delivered to one
/// endpoint. A drop consumes the packet for that endpoint only.
final class EndpointFilterTests: XCTestCase {
  private let host: [UInt8] = [192, 0, 2, 2]
  private let peer: [UInt8] = [192, 0, 2, 1]

  private func makeWorker() -> NetWorker {
    let worker = NetWorker(capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: host, prefixLength: 24)!
    ])
    return worker
  }

  private func udp(to port: UInt16, _ payload: [UInt8] = [1, 2, 3], destination: [UInt8]? = nil)
    -> [UInt8]
  {
    let route = UdpRoute(
      family: .v4, source: peer, destination: destination ?? host,
      sourcePort: 40_000, destinationPort: port, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, payload) else {
      XCTFail("UDP fixture did not encode")
      return []
    }
    return packet
  }

  private func bindDatagram(_ worker: NetWorker, koid: UInt64, port: UInt16) {
    XCTAssertTrue(worker.createEndpoint(koid: koid))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        koid, process: koid, local: [0, 0, 0, 0], port: port, packets: 8, bytes: 8192,
        entitlements: NetWorker.networkServer))
  }

  private func listen(_ worker: NetWorker, koid: UInt64, port: UInt16 = 80) -> UInt64? {
    XCTAssertTrue(worker.createEndpoint(koid: koid))
    XCTAssertNil(
      worker.listenEndpoint(
        koid, local: host, port: port, backlog: 4, receiveBytes: 4096,
        entitlements: NetWorker.networkServer))
    guard case .listener(let id)? = worker.binding(of: koid) else { return nil }
    return id
  }

  private func path(_ clientPort: UInt16, to port: UInt16 = 80) -> TcpPath {
    TcpPath(local: peer, remote: host, localPort: clientPort, remotePort: port, mtu: 1500)!
  }

  /// Completes a handshake from `clientPort`; returns the server's ISS.
  private func handshake(_ worker: NetWorker, clientPort: UInt16, to port: UInt16 = 80, at now: UInt64)
    -> UInt32?
  {
    let path = path(clientPort, to: port)
    worker.deliver(path.encode(500, 0, 2, 4096, [], []))
    worker.runPass(at: now)
    guard let synAck = worker.drainDriver().compactMap({ tcpSegment($0.bytes) }).first
    else { return nil }
    worker.deliver(path.encode(501, synAck.sequence &+ 1, 16, 4096, [], []))
    worker.runPass(at: now + 1)
    _ = worker.drainDriver()
    return synAck.sequence
  }

  // MARK: attachment

  func testAttachNeedsALiveEndpointAndAnUnusedToken() {
    let worker = makeWorker()
    bindDatagram(worker, koid: 21, port: 5000)
    XCTAssertFalse(worker.attachEndpointFilter(hookToken: 0, endpoint: 21) { _ in .pass })
    XCTAssertFalse(worker.attachEndpointFilter(hookToken: 1, endpoint: 99) { _ in .pass })
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 1, endpoint: 21) { _ in .pass })
    XCTAssertFalse(worker.attachEndpointFilter(hookToken: 1, endpoint: 21) { _ in .pass })
    XCTAssertEqual(worker.endpointFilterCount(21), 1)
    XCTAssertFalse(worker.detachEndpointFilter(hookToken: 2))
    XCTAssertTrue(worker.detachEndpointFilter(hookToken: 1))
    XCTAssertFalse(worker.detachEndpointFilter(hookToken: 1))
    XCTAssertEqual(worker.endpointFilterCount(21), 0)
  }

  func testAChainIsBoundedAndADetachReopensOneSlot() {
    let worker = makeWorker()
    bindDatagram(worker, koid: 21, port: 5000)
    bindDatagram(worker, koid: 22, port: 5001)
    var attached: UInt64 = 0
    while attached < 4096,
      worker.attachEndpointFilter(hookToken: attached + 1, endpoint: 21, handler: { _ in .pass })
    {
      attached += 1
    }
    XCTAssertGreaterThan(attached, 0)
    XCTAssertLessThan(attached, 4096, "one endpoint's chain must be bounded")
    // The bound is per endpoint: another endpoint still takes a filter.
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 10_000, endpoint: 22) { _ in .pass })
    XCTAssertTrue(worker.detachEndpointFilter(hookToken: 1))
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 10_001, endpoint: 21) { _ in .pass })
    XCTAssertFalse(worker.attachEndpointFilter(hookToken: 10_002, endpoint: 21) { _ in .pass })
  }

  func testFixedEndpointFilterMemoryRefusesGrowthHonestly() {
    let worker = NetWorker(
      capacity: 8, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) },
      endpointLimit: 3, endpointFilterCapacity: 2)
    XCTAssertEqual(worker.endpointFilterCapacity, 2)
    bindDatagram(worker, koid: 21, port: 5000)
    bindDatagram(worker, koid: 22, port: 5001)
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 1, endpoint: 21) { _ in .pass })
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 2, endpoint: 22) { _ in .pass })

    // Neither chain is at its per-endpoint limit; the refusal is the
    // composition's simultaneous attachment memory and changes nothing.
    XCTAssertFalse(worker.attachEndpointFilter(hookToken: 3, endpoint: 21) { _ in .pass })
    XCTAssertEqual(worker.endpointFilterCount(21), 1)
    XCTAssertEqual(worker.endpointFilterCount(22), 1)
    XCTAssertTrue(worker.detachEndpointFilter(hookToken: 1))
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 3, endpoint: 21) { _ in .pass })
    XCTAssertEqual(worker.endpointFilterCount(21), 1)
  }

  func testFiltersEndWithTheirEndpointObject() {
    let worker = makeWorker()
    bindDatagram(worker, koid: 21, port: 5000)
    var runs = 0
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 5, endpoint: 21) { _ in
        runs += 1
        return .drop
      })
    worker.destroyEndpoint(koid: 21)
    XCTAssertEqual(worker.endpointFilterCount(21), 0)
    // The same koid and token are free again and the old handler is gone.
    bindDatagram(worker, koid: 21, port: 5000)
    worker.deliver(udp(to: 5000))
    worker.runPass(at: 1)
    XCTAssertEqual(runs, 0)
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 1)
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 5, endpoint: 21) { _ in .pass })
  }

  // MARK: datagrams

  func testDatagramDropIsSilentAndOnlyForItsEndpoint() {
    let worker = makeWorker()
    bindDatagram(worker, koid: 21, port: 5000)
    bindDatagram(worker, koid: 22, port: 5001)
    var seen: [(endpoint: UInt64, transportProtocol: UInt8, byteCount: UInt64, flow: UInt64,
      destination: UInt64?, pastEnd: UInt64?)] = []
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 21) { context in
        seen.append((
          context.endpoint, context.transportProtocol, context.byteCount, context.flow,
          context.read(at: 22, width: 2), context.read(at: context.byteCount, width: 1)))
        return .drop
      })
    let packet = udp(to: 5000)
    worker.deliver(packet)
    worker.deliver(udp(to: 5001))
    worker.runPass(at: 1)
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 0)
    XCTAssertEqual(worker.pumpMailbox(22)?.count, 1)
    XCTAssertTrue(
      worker.drainDriver().isEmpty, "a filtered datagram is consumed: no port-unreachable")
    XCTAssertEqual(worker.endpointFilterDrops, 1)
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first?.endpoint, 21)
    XCTAssertEqual(seen.first?.transportProtocol, 17)
    XCTAssertEqual(seen.first?.byteCount, UInt64(packet.count))
    XCTAssertEqual(seen.first?.flow, packetFilterFacts(packet).flow)
    // The handler reads the delivered packet itself: UDP destination port.
    XCTAssertEqual(seen.first?.destination, 5000)
    XCTAssertNil(seen.first?.pastEnd)

    XCTAssertTrue(worker.detachEndpointFilter(hookToken: 1))
    worker.deliver(packet)
    worker.runPass(at: 2)
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 1)
  }

  func testChainRunsInAttachmentOrderAndStopsAtTheFirstDrop() {
    let worker = makeWorker()
    bindDatagram(worker, koid: 21, port: 5000)
    var order: [Int] = []
    var verdict = EndpointFilterVerdict.pass
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 21) { _ in
        order.append(1)
        return .pass
      })
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 2, endpoint: 21) { _ in
        order.append(2)
        return verdict
      })
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 3, endpoint: 21) { _ in
        order.append(3)
        return .pass
      })
    worker.deliver(udp(to: 5000))
    worker.runPass(at: 1)
    XCTAssertEqual(order, [1, 2, 3])
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 1)

    order = []
    verdict = .drop
    worker.deliver(udp(to: 5000))
    worker.runPass(at: 2)
    XCTAssertEqual(order, [1, 2])
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 1)
  }

  func testFilterCanChooseByPacketContents() {
    let worker = makeWorker()
    bindDatagram(worker, koid: 21, port: 5000)
    // Drop datagrams whose first payload byte is odd.
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 21) { context in
        (context.read(at: 28, width: 1) ?? 1) & 1 == 1 ? .drop : .pass
      })
    for first in UInt8(0)..<6 { worker.deliver(udp(to: 5000, [first, 9])) }
    worker.runPass(at: 1)
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 3)
    XCTAssertEqual(worker.endpointFilterDrops, 3)
  }

  func testUdpTrainFilterReadsEachReheadedPacket() {
    let worker = NetWorker(
      capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) },
      interfaceOffloads: [.udpSegmentation])
    bindDatagram(worker, koid: 21, port: 5000)
    var observed: [(byteCount: UInt64, udpLength: UInt64?, payload: UInt64?)] = []
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 21) { context in
        observed.append((
          context.byteCount, context.read(at: 24, width: 2), context.read(at: 28, width: 1)))
        return .pass
      })

    let first = [UInt8](repeating: 0xaa, count: 4)
    let second = [UInt8](repeating: 0xbb, count: 4)
    let third = [UInt8](repeating: 0xcc, count: 2)
    var train = udp(to: 5000, first) + second + third
    let total = train.count
    train[2] = UInt8(total >> 8)
    train[3] = UInt8(total & 0xff)
    XCTAssertTrue(worker.deliver(train, queue: 0, offloads: 12, segmentSize: 4))
    worker.runPass(at: 1)

    XCTAssertEqual(worker.pumpMailbox(21)?.count, 3)
    XCTAssertEqual(observed.map { $0.byteCount }, [32, 32, 30])
    XCTAssertEqual(observed.map { $0.udpLength }, [12, 12, 10])
    XCTAssertEqual(observed.map { $0.payload }, [0xaa, 0xbb, 0xcc])
  }

  // MARK: raw endpoints

  func testRawEndpointDropDoesNotChangeProtocolDemux() {
    let worker = makeWorker()
    bindDatagram(worker, koid: 21, port: 5000)
    XCTAssertTrue(worker.createEndpoint(koid: 30, family: 0, proto: 2))
    XCTAssertNil(
      worker.bindRawEndpoint(
        30, process: 30, local: [0, 0, 0, 0], port: 17, packets: 8, bytes: 8192,
        entitlements: NetWorker.networkRaw))
    worker.deliver(udp(to: 5000))
    worker.runPass(at: 1)
    XCTAssertEqual(worker.rawMailbox(30)?.count, 1, "the tap copies UDP input")

    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 1, endpoint: 30) { _ in .drop })
    worker.deliver(udp(to: 5000))
    worker.runPass(at: 2)
    XCTAssertEqual(worker.rawMailbox(30)?.count, 1, "the filtered copy never reaches the tap")
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 2, "the UDP endpoint still gets its datagram")
  }

  // MARK: streams

  func testListenerDropConsumesTheSynWithoutAReset() {
    let worker = makeWorker()
    guard let listener = listen(worker, koid: 1) else { return XCTFail("not listening") }
    var verdict = EndpointFilterVerdict.drop
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 1) { context in
        XCTAssertEqual(context.transportProtocol, 6)
        return verdict
      })
    worker.deliver(path(0x9000).encode(500, 0, 2, 4096, [], []))
    worker.runPass(at: 1)
    XCTAssertTrue(worker.drainDriver().isEmpty, "neither SYN/ACK nor RST")
    XCTAssertEqual(worker.endpointFilterDrops, 1)

    verdict = .pass
    XCTAssertNotNil(handshake(worker, clientPort: 0x9000, at: 2))
    XCTAssertEqual(worker.pendingPromotions(forListener: listener), 1)
  }

  func testAnotherListenersFilterDoesNotSeeTheSegment() {
    let worker = makeWorker()
    guard listen(worker, koid: 1, port: 80) != nil, let other = listen(worker, koid: 2, port: 443)
    else { return XCTFail("not listening") }
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 1, endpoint: 1) { _ in .drop })
    XCTAssertNotNil(handshake(worker, clientPort: 0x9000, to: 443, at: 1))
    XCTAssertEqual(worker.pendingPromotions(forListener: other), 1)
    XCTAssertEqual(worker.endpointFilterDrops, 0)
  }

  func testUnacceptedStreamStaysUnderItsListenersFilter() {
    let worker = makeWorker()
    guard let listener = listen(worker, koid: 1) else { return XCTFail("not listening") }
    guard let iss = handshake(worker, clientPort: 0x9000, at: 1) else {
      return XCTFail("no handshake")
    }
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 1, endpoint: 1) { _ in .drop })
    worker.deliver(path(0x9000).encode(501, iss &+ 1, 24, 4096, [], [7, 7, 7]))
    worker.runPass(at: 5)
    guard let connection = worker.takePromotion(forListener: listener) else {
      return XCTFail("nothing promoted")
    }
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    worker.rebindStream(2, connection: connection, inheritingFrom: 1)
    XCTAssertEqual(worker.streamReadable(2), 0, "data filtered before accept never arrives")
    XCTAssertTrue(worker.drainDriver().isEmpty, "a dropped segment is not acknowledged")
  }

  func testAcceptedStreamHasItsOwnFilterNotTheListeners() {
    let worker = makeWorker()
    guard let listener = listen(worker, koid: 1) else { return XCTFail("not listening") }
    guard let iss = handshake(worker, clientPort: 0x9000, at: 1),
      let connection = worker.takePromotion(forListener: listener)
    else { return XCTFail("no handshake") }
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    worker.rebindStream(2, connection: connection, inheritingFrom: 1)

    // The listener's filter no longer applies to the accepted stream.
    XCTAssertTrue(worker.attachEndpointFilter(hookToken: 1, endpoint: 1) { _ in .drop })
    let data = path(0x9000).encode(501, iss &+ 1, 24, 4096, [], [1, 2, 3])
    worker.deliver(data)
    worker.runPass(at: 5)
    XCTAssertEqual(worker.streamReadable(2), 3)
    _ = worker.drainDriver()

    // The stream's own filter does.
    var seen: UInt64 = 0
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 2, endpoint: 2) { context in
        seen = context.endpoint
        return .drop
      })
    let more = path(0x9000).encode(504, iss &+ 1, 24, 4096, [], [4, 5])
    worker.deliver(more)
    worker.runPass(at: 6)
    XCTAssertEqual(seen, 2)
    XCTAssertEqual(worker.streamReadable(2), 3)
    XCTAssertTrue(worker.drainDriver().isEmpty, "a dropped segment is not acknowledged")

    // Detached, the peer's retransmission is delivered.
    XCTAssertTrue(worker.detachEndpointFilter(hookToken: 2))
    worker.deliver(more)
    worker.runPass(at: 7)
    XCTAssertEqual(worker.streamReadable(2), 5)
  }

  func testLoopedSegmentsReachTheConnectingEndpointsFilter() {
    let worker = NetWorker(
      capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true)
    let server: [UInt8] = [127, 0, 0, 1]
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: server, prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(
      worker.listenEndpoint(
        1, local: server, port: 80, backlog: 4, receiveBytes: 4096,
        entitlements: NetWorker.networkServer))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard
      case .success(let connection) = worker.connectEndpoint(
        2, remote: server, remotePort: 80, localPort: 9999, receiveBytes: 4096, retries: 3,
        entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }
    // The client's filter drops what is delivered to the client: the
    // SYN/ACK. The listener, a different endpoint, still sees the SYN.
    var delivered = 0
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 2) { _ in
        delivered += 1
        return .drop
      })
    worker.runPass(at: 1)
    XCTAssertGreaterThan(delivered, 0)
    XCTAssertNotEqual(worker.pump.state(of: connection), .established)

    XCTAssertTrue(worker.detachEndpointFilter(hookToken: 1))
    XCTAssertTrue(worker.createEndpoint(koid: 3))
    guard
      case .success(let unfiltered) = worker.connectEndpoint(
        3, remote: server, remotePort: 80, localPort: 9998, receiveBytes: 4096, retries: 3,
        entitlements: NetWorker.networkClient, at: 1)
    else { return XCTFail("unfiltered connect refused") }
    worker.runPass(at: 2)
    XCTAssertEqual(worker.pump.state(of: unfiltered), .established)
  }

  // MARK: tunnels

  func testTunnelEndpointDropNeverLeaksToTheInterface() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 9))
    XCTAssertNil(
      worker.activateTunnelEndpoint(
        koid: 9, entitlements: NetWorker.networkVpn, packetLimit: 8, byteLimit: 1 << 20))
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 31, direction: .egress) { _ in .redirect(9) })
    XCTAssertNotNil(worker.ping(source: host, destination: peer, at: 1))
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 1)

    var endpoint: UInt64 = 0
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 9) { context in
        endpoint = context.endpoint
        XCTAssertEqual(context.transportProtocol, 1)
        return .drop
      })
    XCTAssertNotNil(worker.ping(source: host, destination: peer, at: 2))
    XCTAssertEqual(endpoint, 9)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 1, "the filtered packet is not queued")
    XCTAssertTrue(worker.drainDriver().isEmpty, "and does not fall back to the interface")
    XCTAssertEqual(worker.endpointFilterDrops, 1)
  }
}

/// Delivery cost must not grow with the endpoints, or the filters on other
/// endpoints, a worker holds.
final class EndpointFilterBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testDeliveryCostDoesNotGrowWithOtherEndpointsFilters() {
    // Fixed-memory geometry is explicit: the dense measurement below
    // admits endpoints up to koid 4097, so the worker is composed with
    // exactly that simultaneous-endpoint inventory.
    let worker = NetWorker(
      capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) },
      endpointLimit: 4097)
    func bind(_ koid: UInt64, port: UInt16) {
      XCTAssertTrue(worker.createEndpoint(koid: koid))
      XCTAssertNil(
        worker.bindDatagramEndpoint(
          koid, process: koid, local: [0, 0, 0, 0], port: port, packets: 4, bytes: 4096,
          entitlements: NetWorker.networkServer))
    }
    bind(1, port: 5000)
    var passed = 0
    XCTAssertTrue(
      worker.attachEndpointFilter(hookToken: 1, endpoint: 1) { _ in
        passed += 1
        return .pass
      })
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      sourcePort: 40_000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, [1, 2, 3, 4]) else {
      return XCTFail("fixture")
    }
    let rounds = 20_000
    func measure() -> UInt64 {
      var best = UInt64.max
      for _ in 0..<3 {
        let start = Self.nanoseconds()
        for tick in 0..<UInt64(rounds) {
          worker.deliver(packet)
          worker.runPass(at: tick + 1)
          _ = worker.readMailboxMessage(1)
        }
        best = min(best, Self.nanoseconds() - start)
      }
      return best
    }
    func populate(_ range: Range<UInt64>) {
      for koid in range {
        bind(koid, port: UInt16(10_000 + koid))
        XCTAssertTrue(worker.attachEndpointFilter(hookToken: koid, endpoint: koid) { _ in .drop })
      }
    }
    populate(2..<66)
    let sparse = measure()
    populate(66..<4098)
    let dense = measure()
    XCTAssertEqual(passed, rounds * 6)
    XCTAssertEqual(worker.endpointFilterDrops, 0)
    print(
      "endpoint-filter delivery sparse=\(sparse)ns dense=\(dense)ns per-packet=\(dense / UInt64(rounds))ns"
    )
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "filtered delivery grew from \(sparse) to \(dense) ns as other endpoints' filters filled")
  }
}
