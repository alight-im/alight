import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class PacketFilterTests: XCTestCase {
  private func makeWorker(loopback: Bool = false) -> NetWorker {
    NetWorker(
      capacity: 8, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) },
      loopback: loopback)
  }

  private func makeTunnel(_ worker: NetWorker, koid: UInt64 = 9, packetLimit: Int = 8) {
    XCTAssertTrue(worker.createEndpoint(koid: koid))
    XCTAssertNil(worker.activateTunnelEndpoint(
      koid: koid, entitlements: NetWorker.networkVpn,
      packetLimit: packetLimit, byteLimit: 1 << 20))
  }

  private func udpPacket() -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [198, 51, 100, 2],
      sourcePort: 5000, destinationPort: 6000, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, [1, 2, 3, 4])
    else { XCTFail("UDP output did not encode"); return [] }
    return packet
  }

  func testContextAccessorAndScalarFacts() {
    let packet = udpPacket()
    let facts = packetFilterFacts(packet)
    XCTAssertEqual(facts.transportProtocol, 17)
    XCTAssertNotEqual(facts.flow, 0)
    packet.withPacketBytes { view in
      let context = PacketFilterContext(
        interface: 7, direction: .ingress, bytes: view,
        transportProtocol: facts.transportProtocol, flow: facts.flow)
      XCTAssertEqual(context.byteCount, UInt64(packet.count))
      XCTAssertEqual(context.read(at: 0, width: 1), 0x45)
      XCTAssertEqual(context.read(at: 2, width: 2), UInt64(packet.count))
      XCTAssertEqual(context.read(at: 12, width: 4), 0xc000_0201)
      XCTAssertNil(context.read(at: 0, width: 3))
      XCTAssertNil(context.read(at: UInt64(packet.count - 1), width: 2))
      XCTAssertNil(context.read(at: UInt64(packet.count) + 1, width: 1))
    }

    let tcp = wire(1, [], flags: 2)
    XCTAssertEqual(packetFilterFacts(tcp).transportProtocol, 6)
    XCTAssertEqual(packetFilterFacts(wire(1, [], flags: 2, v6: true)).transportProtocol, 6)
    let worker = makeWorker()
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    if let echo = worker.drainDriver().first?.bytes {
      let echoFacts = packetFilterFacts(echo)
      XCTAssertEqual(echoFacts.transportProtocol, 1)
      XCTAssertEqual(
        echoFacts.flow,
        flowKey(
          family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
          sourcePort: 0, destinationPort: 0, transportProtocol: 1),
        "ICMP type/code must not be mistaken for transport ports")
    }
    XCTAssertEqual(packetFilterFacts([0x45, 0]).flow, 0)
  }

  func testAttachValidationOrderingAndDetach() {
    let worker = makeWorker()
    XCTAssertFalse(worker.attachPacketFilter(hookToken: 0, direction: .egress) { _ in .pass })
    var order: [UInt64] = []
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 11, direction: .egress) { context in
      order.append(1)
      XCTAssertEqual(context.direction, .egress)
      return .pass
    })
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 12, direction: .egress) { _ in
      order.append(2)
      return .drop
    })
    XCTAssertFalse(worker.attachPacketFilter(hookToken: 11, direction: .ingress) { _ in .pass })
    XCTAssertEqual(worker.packetFilterCount(.egress), 2)
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    XCTAssertEqual(order, [1, 2])
    XCTAssertTrue(worker.drainDriver().isEmpty, "the second filter's drop consumes egress")

    XCTAssertFalse(worker.detachPacketFilter(hookToken: 99))
    XCTAssertTrue(worker.detachPacketFilter(hookToken: 12))
    XCTAssertEqual(worker.packetFilterCount(.egress), 1)
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 2))
    XCTAssertEqual(worker.drainDriver().count, 1)
  }

  func testAttachmentBoundIsFixedAndDetachReopensOneSlot() {
    let worker = makeWorker()
    var attached = 0
    while attached < 1024,
      worker.attachPacketFilter(
        hookToken: UInt64(attached + 1), direction: .ingress, handler: { _ in .pass })
    {
      attached += 1
    }
    XCTAssertGreaterThan(attached, 0)
    XCTAssertEqual(worker.packetFilterCount(.ingress), attached)
    XCTAssertFalse(worker.attachPacketFilter(
      hookToken: 10_000, direction: .egress) { _ in .pass },
      "the worker bound is fixed across both directions")
    XCTAssertTrue(worker.detachPacketFilter(hookToken: 1))
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 10_000, direction: .egress) { _ in .pass })
    XCTAssertFalse(worker.attachPacketFilter(hookToken: 10_001, direction: .ingress) { _ in .pass })
  }

  func testIngressDropConsumesBeforeDemuxAndDetachRestoresInput() {
    let worker = makeWorker()
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    guard let request = worker.drainDriver().first?.bytes
    else { return XCTFail("ping did not encode") }
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 21, direction: .ingress) { context in
      XCTAssertEqual(context.interface, 7)
      XCTAssertEqual(context.direction, .ingress)
      XCTAssertEqual(context.transportProtocol, 1)
      XCTAssertNotEqual(context.flow, 0)
      return .drop
    })
    XCTAssertTrue(worker.deliver(request))
    worker.runPass(at: 2)
    XCTAssertTrue(worker.drainDriver().isEmpty)

    XCTAssertTrue(worker.detachPacketFilter(hookToken: 21))
    XCTAssertTrue(worker.deliver(request))
    worker.runPass(at: 3)
    XCTAssertFalse(worker.drainDriver().isEmpty, "unfiltered echo input produces its ordinary reply")
  }

  func testEgressRedirectCapturesInTunnelWithoutRoutePolicy() {
    let worker = makeWorker()
    makeTunnel(worker)
    XCTAssertTrue(worker.packetFilterRedirectEndpointValid(9))
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 31, direction: .egress) { _ in .redirect(9) })
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    XCTAssertTrue(worker.drainDriver().isEmpty)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 1)
  }

  func testIngressRedirectCapturesInterfacePacketInTunnel() {
    let worker = makeWorker()
    makeTunnel(worker)
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    guard let request = worker.drainDriver().first?.bytes
    else { return XCTFail("ping did not encode") }
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 32, direction: .ingress) { _ in .redirect(9) })
    XCTAssertTrue(worker.deliver(request))
    worker.runPass(at: 2)
    XCTAssertTrue(worker.drainDriver().isEmpty)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 1)
    XCTAssertEqual(worker.drainTunnel(koid: 9, maxPackets: 1)?.first?.bytes, request)
  }

  func testInvalidRedirectFailsClosedAsDrop() {
    let worker = makeWorker()
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 0))
    guard let echoRequest = worker.drainDriver().first?.bytes
    else { return XCTFail("ping did not encode") }
    XCTAssertTrue(worker.createEndpoint(koid: 3))
    XCTAssertFalse(worker.packetFilterRedirectEndpointValid(3))
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 33, direction: .egress) { _ in .redirect(3) })
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    XCTAssertTrue(worker.drainDriver().isEmpty)
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 34, direction: .ingress) { _ in .redirect(99) })
    XCTAssertTrue(worker.deliver(echoRequest))
    worker.runPass(at: 2)
    XCTAssertTrue(worker.drainDriver().isEmpty, "an unresolvable ingress redirect must not pass")
  }

  func testMarkTerminatesChainAnnotatesEgressAndReportsToSink() {
    let worker = makeWorker()
    var marks: [(UInt64, UInt64)] = []
    worker.packetMarkSink = { context, mark in
      marks.append((context.byteCount, mark))
    }
    var laterRan = false
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 41, direction: .egress) { _ in .mark(77) })
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 42, direction: .egress) { _ in
      laterRan = true
      return .drop
    })
    XCTAssertNotNil(worker.ping(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], at: 1))
    guard let egress = worker.drainDriver().first else { return XCTFail("marked packet missing") }
    XCTAssertEqual(egress.packetMark, 77)
    XCTAssertFalse(laterRan)
    XCTAssertEqual(marks.count, 1)
    XCTAssertEqual(marks[0].1, 77)
    XCTAssertEqual(marks[0].0, UInt64(egress.bytes.count))
  }

  func testPacketFilterChainCostBenchmark() {
    // Scale benchmark for the hot-path chain evaluator. The printed rates are
    // nanoseconds per packet evaluation; the call-count assertions keep the
    // measurement honest. The chain representation is a flat ordered array,
    // so cost is linear in the bounded hook count and independent of endpoint, packet or
    // connection-table scale.
    func measure(_ count: Int) -> Double {
      let worker = makeWorker()
      var calls = 0
      for index in 0..<count {
        XCTAssertTrue(worker.attachPacketFilter(
          hookToken: UInt64(index + 1), direction: .egress) { context in
          calls += 1
          _ = context.read(at: 0, width: 1)
          return .pass
        })
      }
      let packet = udpPacket()
      let iterations = 20_000
      var best = Double.greatestFiniteMagnitude
      for _ in 0..<5 {
        let start = Date()
        for _ in 0..<iterations {
          guard case .pass = worker.evaluatePacketFilters(
            bytes: packet, direction: .egress, flow: 123)
          else { XCTFail("benchmark pass chain altered a packet"); return .infinity }
        }
        best = min(best, Date().timeIntervalSince(start))
      }
      XCTAssertEqual(calls, count * iterations * 5)
      return best * 1_000_000_000 / Double(iterations)
    }
    let empty = measure(0)
    let one = measure(1)
    let full = measure(NetWorker.packetFilterLimit)
    print("packet-filter benchmark ns/packet: empty-chain \(empty), one \(one), full-chain \(full)")
    XCTAssertLessThan(empty, one, "the no-filter fast path must not pay hook dispatch cost")
    XCTAssertGreaterThan(full, one, "a saturated fixed bound must exercise every hook")
    XCTAssertLessThan(full, one * 128, "chain cost must stay linear in the fixed hook bound")
  }

  func testLoopbackIngressRedirectCapturesACopyInTunnel() {
    let worker = makeWorker(loopback: true)
    makeTunnel(worker)
    let server: [UInt8] = [127, 0, 0, 1]
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: server, prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: server, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer, multipathKeys: { 77 }))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success = worker.connectEndpoint(
      2, remote: server, remotePort: 80, localPort: 9999, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 52, direction: .ingress) { _ in .redirect(9) })
    worker.runPass(at: 1)
    XCTAssertEqual(worker.tunnelSnapshot(9)?.queuedPackets, 1)
    guard let redirected = worker.drainTunnel(koid: 9, maxPackets: 1)?.first,
      let segment = tcpSegment(redirected.bytes)
    else { return XCTFail("loopback redirect did not capture one TCP packet") }
    XCTAssertEqual(segment.destinationPort, 80)
    XCTAssertEqual(segment.destination, server)
  }

  func testLoopbackIngressFilterAppliesToReinjectedFrames() {
    let worker = makeWorker(loopback: true)
    let server: [UInt8] = [127, 0, 0, 1]
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: server, prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: server, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer, multipathKeys: { 77 }))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success(let connection) = worker.connectEndpoint(
      2, remote: server, remotePort: 80, localPort: 9999, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }
    XCTAssertTrue(worker.attachPacketFilter(hookToken: 51, direction: .ingress) { _ in .drop })
    worker.runPass(at: 1)
    XCTAssertFalse(worker.pump.state(of: connection) == .established)
    XCTAssertNil(worker.nextPromotion())

    XCTAssertTrue(worker.detachPacketFilter(hookToken: 51))
    XCTAssertTrue(worker.createEndpoint(koid: 3))
    guard case .success(let unfiltered) = worker.connectEndpoint(
      3, remote: server, remotePort: 80, localPort: 9998, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 1)
    else { return XCTFail("unfiltered connect refused") }
    worker.runPass(at: 2)
    XCTAssertEqual(worker.pump.state(of: unfiltered), .established)
    XCTAssertNotNil(worker.nextPromotion())
  }
}
