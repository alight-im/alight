import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class NetWorkerTests: XCTestCase {
  private final class KeyDraws {
    var values: [UInt64]
    var count = 0
    init(_ values: [UInt64]) { self.values = values }
    func next() -> UInt64 {
      count += 1
      if values.count > 1 { return values.removeFirst() }
      return values[0]
    }
  }

  private let collisionKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private let replacementKey: UInt64 = 0x5555_6666_7777_8888
  private let collisionServer: [UInt8] = [192, 0, 2, 2]
  private let collisionClient: [UInt8] = [192, 0, 2, 1]

  private func occupyMultipathToken(_ worker: NetWorker) {
    let path = TcpPath(
      local: collisionServer, remote: [192, 0, 2, 9], localPort: 4000, remotePort: 5000,
      mtu: 1500)!
    let connection = worker.pump.add(TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, multipathKey: collisionKey)!)!
    XCTAssertTrue(worker.pump.connect(connection, at: 0) { _ in true })
  }

  private func capableSynFrame(sourcePort: UInt16 = 5000) -> [UInt8] {
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: nil, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .syn, checksum: false)
    var options: [UInt8] = [30, UInt8(body.count + 2)] + body
    while options.count % 4 != 0 { options.append(1) }
    let path = TcpPath(
      local: collisionClient, remote: collisionServer, localPort: sourcePort, remotePort: 80, mtu: 1500)!
    return path.encode(100, 0, 2, 4096, options, [])
  }

  private func collisionSynAck(draws: KeyDraws) -> TcpSegment? {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    occupyMultipathToken(worker)
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: collisionServer, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer, multipathKeys: { draws.next() }))
    worker.deliver(capableSynFrame())
    worker.runPass(at: 1)
    return worker.drainDriver().compactMap { tcpSegment($0.bytes) }.first
  }

  func testMultipathTokenCollisionDrawsReplacementKey() {
    let draws = KeyDraws([collisionKey, replacementKey])
    guard let synAck = collisionSynAck(draws: draws) else { return XCTFail("no SYN/ACK") }
    guard let option = synAck.options.multipath.first(where: { $0.subtype == 0 }),
      let capable = MpCapable.decode(option.body[...])
    else { return XCTFail("SYN/ACK is not MP_CAPABLE") }
    XCTAssertEqual(capable.senderKey, replacementKey)
    XCTAssertEqual(draws.count, 2)
  }

  func testMultipathTokenCollisionWithoutAlternativeFallsBackToTcp() {
    let draws = KeyDraws([collisionKey])
    guard let synAck = collisionSynAck(draws: draws) else { return XCTFail("no SYN/ACK") }
    XCTAssertFalse(synAck.options.multipath.contains { $0.subtype == 0 })
    XCTAssertEqual(draws.count, 16)
  }

  func testMultipathCollisionAcrossHalfOpenListenersDrawsReplacement() {
    let draws = KeyDraws([collisionKey, replacementKey])
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: collisionServer, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer, multipathKeys: { draws.next() }))
    worker.deliver(capableSynFrame(sourcePort: 5000))
    worker.runPass(at: 1)
    worker.deliver(capableSynFrame(sourcePort: 5001))
    worker.runPass(at: 2)
    let replies = worker.drainDriver().compactMap { tcpSegment($0.bytes) }
    XCTAssertEqual(replies.count, 2)
    let keys = replies.compactMap { segment in
      segment.options.multipath.first(where: { $0.subtype == 0 }).flatMap {
        MpCapable.decode($0.body[...])?.senderKey
      }
    }
    XCTAssertEqual(keys, [collisionKey, replacementKey])
    XCTAssertEqual(draws.count, 2)
  }

  private func collidingActiveSyn(draws: KeyDraws) -> (worker: NetWorker, syn: TcpSegment)? {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    worker.pump.sessionEntropy = { draws.next() }
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: collisionServer, prefixLength: 24)!
    ])
    occupyMultipathToken(worker)
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success = worker.connectEndpoint(
      2, remote: collisionClient, remotePort: 5000, localPort: 6000,
      receiveBytes: 4096, retries: 3, entitlements: NetWorker.networkClient,
      multipathKey: collisionKey, at: 1)
    else { XCTFail("connect refused"); return nil }
    guard let syn = worker.drainDriver().compactMap({ tcpSegment($0.bytes) }).first
    else { return nil }
    return (worker, syn)
  }

  func testActiveOpenWithCollidingExplicitKeyDrawsReplacement() {
    let draws = KeyDraws([replacementKey])
    guard let open = collidingActiveSyn(draws: draws) else { return XCTFail("no SYN") }
    XCTAssertTrue(open.syn.options.multipath.contains { $0.subtype == 0 })
    XCTAssertTrue(
      open.worker.pump.multipathTokenInUse(mptcpToken(replacementKey, sha256: sha256)),
      "the replacement key, not the colliding explicit key, must own the receiver token")
    XCTAssertEqual(draws.count, 1)
  }

  func testActiveOpenWithCollidingExplicitKeyAndNoAlternativeFallsBackToTcp() {
    let draws = KeyDraws([collisionKey])
    guard let open = collidingActiveSyn(draws: draws) else { return XCTFail("no SYN") }
    XCTAssertFalse(open.syn.options.multipath.contains { $0.subtype == 0 })
    XCTAssertEqual(draws.count, 16)
  }

  /// Loopback pair: both ends local. The client connects from
  /// 127.0.0.1:9999 to the listener on 127.0.0.1:80.
  private let server: [UInt8] = [127, 0, 0, 1]

  private func makeWorker() -> NetWorker {
    NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
  }

  /// Loopback routing emulation: frames the pass published are reinjected —
  /// the loopback interface's transmit IS input reinjection (WORKER.md §4).
  private func route(_ worker: NetWorker) {
    for egress in worker.drainDriver() {
      XCTAssertTrue(worker.pump.publishLoopback(egress.bytes))
    }
  }

  private func pass(_ worker: NetWorker, at now: UInt64) {
    worker.runPass(at: now)
    route(worker)
  }


  func testIcmp6ParameterProblemUsesAssignedSourceForMulticastInput() {
    let worker = makeWorker()
    let assigned: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [9]
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v6, bytes: assigned, prefixLength: 64)!
    ])
    var packet = wire(7, [], flags: 0x10, v6: true)
    // Insert a Hop-by-Hop header whose first option has action bits 10:
    // discard and report the unrecognized option even to multicast input.
    let upper = packet[6]
    packet[6] = 0
    let payload = Int(word(packet, 4)) + 8
    packet[4] = UInt8(payload >> 8)
    packet[5] = UInt8(payload & 0xff)
    packet.insert(contentsOf: [upper, 0, 0x80, 0, 0, 0, 0, 0], at: 40)
    packet[24] = 0xff

    XCTAssertTrue(worker.deliver(packet))
    worker.runPass(at: 1)
    let output = worker.drainDriver()
    guard output.count == 1 else {
      return XCTFail("expected one Parameter Problem, got \(output.count)")
    }
    XCTAssertEqual(output[0].bytes[40], 4)
    XCTAssertEqual(output[0].bytes[41], 2)
    XCTAssertEqual(Array(output[0].bytes[8..<24]), assigned)
  }

  func testComposedLoopbackTransmitsThroughFairQueueInSamePass() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: server, prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: server, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer, multipathKeys: { 77 }))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success(let client) = worker.connectEndpoint(
      2, remote: server, remotePort: 80, localPort: 9999, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }

    // Loopback transmission is not driver egress, but it is still interface
    // transmission: the SYN waits in the worker's bounded fair-queue bridge
    // until a pass retires it into reinjection. A due packet completes the
    // whole loop inside that same pass, preserving the §21.6 latency shape.
    XCTAssertNotNil(worker.bridge)
    XCTAssertFalse(worker.pump.loopbackPending)
    XCTAssertTrue(worker.drainDriver().isEmpty)
    worker.runPass(at: 1)
    XCTAssertFalse(worker.pump.loopbackPending)
    XCTAssertTrue(worker.pump.state(of: client) == .established)
    XCTAssertNotNil(worker.nextPromotion())
  }


  func testLoopbackQueueDepartureFormsWorkerWakeDeadline() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true)
    guard let bridge = worker.bridge else { return XCTFail("loopback has no transmit queue") }
    XCTAssertNil(worker.nextDeadline())
    let frame = Array(repeating: UInt8(0), count: 60)
    XCTAssertTrue(
      bridge.publish(
        NetEgress(connection: 0, bytes: frame, notBefore: 500, flow: 42, background: false)))
    XCTAssertEqual(worker.nextDeadline(), 500)
    worker.runPass(at: 499)
    XCTAssertEqual(worker.nextDeadline(), 500)
    worker.runPass(at: 500)
    XCTAssertNil(worker.nextDeadline())
  }

  func testLoopbackRequestResponseRoundTripMeasurement() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: server, prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertNil(worker.listenEndpoint(
      1, local: server, port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: NetWorker.networkServer, multipathKeys: { 77 }))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    guard case .success(let clientConnection) = worker.connectEndpoint(
      2, remote: server, remotePort: 80, localPort: 9999, receiveBytes: 4096, retries: 3,
      entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }
    worker.runPass(at: 1)
    XCTAssertTrue(worker.pump.state(of: clientConnection) == .established)
    guard let serverConnection = worker.nextPromotion() else { return XCTFail("no promotion") }
    XCTAssertTrue(worker.createEndpoint(koid: 3))
    worker.rebindStream(3, connection: serverConnection)

    let request: [UInt8] = Array(repeating: 0x51, count: 32)
    let response: [UInt8] = Array(repeating: 0xa7, count: 32)
    var best = Int64.max
    var bestSimulated: UInt64 = .max
    var tick: UInt64 = 10

    // Pacing is part of the interface transmit path. Advance the simulated
    // clock until the fair queue retires the write rather than assuming that
    // every packet is due one nanosecond after submission.
    func readWithin8us(_ koid: UInt64, after start: UInt64) -> (bytes: [UInt8], at: UInt64)? {
      var now = start + 1
      while now <= start + 8_000 {
        worker.runPass(at: now)
        let bytes = worker.readStream(koid, upTo: 128, at: now)
        if !bytes.isEmpty { return (bytes, now) }
        now += 100
      }
      return nil
    }

    for _ in 0..<100 {
      let start = ContinuousClock.now
      let writeStart = tick
      let acceptedRequest = worker.writeStream(2, request[...], at: writeStart)
      guard acceptedRequest == request.count,
        let requestInput = readWithin8us(3, after: writeStart)
      else {
        XCTFail("loopback request did not arrive within the simulated target")
        return
      }
      let responseStart = requestInput.at
      let acceptedResponse = worker.writeStream(3, response[...], at: responseStart)
      guard acceptedResponse == response.count,
        let responseInput = readWithin8us(2, after: responseStart)
      else {
        XCTFail("loopback response did not arrive within the simulated target")
        return
      }
      let receivedRequest = requestInput.bytes
      let receivedResponse = responseInput.bytes
      let elapsed = ContinuousClock.now - start
      if receivedRequest != request || receivedResponse != response {
        XCTFail("loopback request-response data mismatch")
        return
      }
      let parts = elapsed.components
      best = min(best, parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000)
      bestSimulated = min(bestSimulated, responseInput.at - writeStart)
      tick = responseInput.at + 10
    }
    print("loopback request-response best host ns", best, "best simulated ns", bestSimulated)
    // The §21.6 limit is a reference-device release gate, not a host debug
    // assertion. This regression fixes the measurement harness, exercises
    // fair-queue pacing and proves the simulated fast path settles inside
    // the same 8 µs envelope the release gate measures.
    XCTAssertGreaterThan(best, 0)
    XCTAssertLessThanOrEqual(bestSimulated, 8_000)
  }

  func testActiveStreamInheritsBoundedDelayedAcknowledgementPolicy() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    guard case .success = worker.connectEndpoint(
      1, remote: [127, 0, 0, 1], remotePort: 80, localPort: 9999, receiveBytes: 4096,
      retries: 3, entitlements: NetWorker.networkClient, at: 0)
    else { return XCTFail("connect refused") }
    guard case .stream(let connection, _)? = worker.binding(of: 1),
      let delay = worker.pump.withConnectionAccess(connection, { $0.delayedAcknowledgementDelay })
    else { return XCTFail("active connection missing") }
    XCTAssertGreaterThan(delay, 0)
    XCTAssertLessThan(delay, 500_000_000)
  }

  func testLoopbackHandshakeAndDataThroughWorkerPasses() {
    let worker = makeWorker()
    // listener on 127.0.0.1:80
    _ = worker.pump.addListener(
      TcpListener(
        serverEntitled: true, local: server, port: 80, interface: 1, epoch: 1, backlog: 4,
        receiveBytes: 4096)!)
    // client connection 127.0.0.1:9999 -> 127.0.0.1:80
    let path = TcpPath(
      local: server, remote: server, localPort: 9999, remotePort: 80, mtu: 1500)!
    let client = worker.pump.add(
      TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3)!)!
    worker.pump.connect(client, at: 0) { e in
      worker.pump.publishLoopback(e.bytes)
    }
    // drive passes: handshake frames ping-pong through loopback reinjection
    var accepted: UInt64?
    for tick: UInt64 in 1...12 {
      // intercept promotion: runPass uses accept:{_ in} internally, so watch
      // the connection table instead — count connections before/after.
      worker.runPass(at: tick)
      route(worker)
      if accepted == nil, worker.pump.state(of: client) == .established {
        accepted = client
      }
    }
    XCTAssertEqual(worker.pump.state(of: client), .established)
    // the promoted server-side connection exists in the table: exactly one
    // connection beyond the client (client + server-side = 2 total)
    // client writes; server side must become readable after passes
    let payload: [UInt8] = [1, 2, 3, 4, 5]
    _ = worker.pump.write(client, payload[...], at: 20) { e in
      worker.pump.publishLoopback(e.bytes)
    }
    for tick: UInt64 in 21...32 {
      worker.runPass(at: tick)
      route(worker)
    }
    // the server-side connection surfaced through the worker's accept queue
    var serverReadable = 0
    var serverId: UInt64?
    while let promoted = worker.nextPromotion() { serverId = promoted }
    guard let serverId else { return XCTFail("no promoted connection") }
    _ = worker.pump.withConnectionAccess(serverId) { c in
      c.read(upTo: 64) { slice in
        serverReadable += slice.count
        return true
      }
    }
    XCTAssertEqual(serverReadable, payload.count)
  }

  func testUnboundEndpointLifecycle() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 42))
    XCTAssertNotNil(worker.binding(of: 42))
    XCTAssertFalse(worker.createEndpoint(koid: 42))
    worker.destroyEndpoint(koid: 42)
    XCTAssertNil(worker.binding(of: 42))
  }

  func testOperationPolledUntilComplete() {
    let worker = makeWorker()
    var polls = 0
    worker.submit(NetWorker.Operation(poll: { _ in
      polls += 1
      return polls >= 3
    }))
    worker.runPass(at: 1)
    worker.runPass(at: 2)
    XCTAssertEqual(polls, 2)
    worker.runPass(at: 3)
    worker.runPass(at: 4)
    XCTAssertEqual(polls, 3)  // dropped after completion — no fourth poll
  }
}

// MARK: - endpoint lifecycle (WORKER.md step 2)

final class NetWorkerEndpointTests: XCTestCase {
  private let server: UInt64 = 1 << 2, client: UInt64 = 1 << 1, local: UInt64 = 1 << 3

  private func makeWorker() -> NetWorker {
    NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
  }

  func testListenRequiresServerEntitlement() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 1)
    XCTAssertEqual(
      worker.listenEndpoint(
        1, local: [10, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096, entitlements: client),
      .denied)
    XCTAssertNil(
      worker.listenEndpoint(
        1, local: [10, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096, entitlements: server))
    guard case .listener? = worker.binding(of: 1) else {
      return XCTFail("not bound as listener")
    }
  }

  func testConnectRequiresClientEntitlement() {
    let worker = makeWorker()
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!
    ])
    _ = worker.createEndpoint(koid: 2)
    guard
      case .failure(let error) = worker.connectEndpoint(
        2, remote: [10, 0, 0, 2], remotePort: 80, localPort: 9999, initialSequence: 1000,
        receiveBytes: 4096, retries: 3, entitlements: local, at: 0)
    else { return XCTFail("local-only connect admitted") }
    XCTAssertEqual(error, .denied)
    guard
      case .success(let id) = worker.connectEndpoint(
        2, remote: [10, 0, 0, 2], remotePort: 80, localPort: 9999, initialSequence: 1000,
        receiveBytes: 4096, retries: 3, entitlements: client, at: 0)
    else { return XCTFail("entitled connect refused") }
    guard case .stream(let connection, _)? = worker.binding(of: 2) else {
      return XCTFail("not bound as stream")
    }
    XCTAssertEqual(connection, id)
    // the SYN went out through the worker's egress seam
    XCTAssertFalse(worker.drainDriver().isEmpty)
  }

  func testConnectClaimsEphemeralTuple() {
    let worker = makeWorker()
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    _ = worker.createEndpoint(koid: 10)
    _ = worker.createEndpoint(koid: 11)
    // first connect claims (127.0.0.1, 9999)
    guard
      case .success = worker.connectEndpoint(
        10, remote: [127, 0, 0, 1], remotePort: 80, localPort: 9999, initialSequence: 1000,
        receiveBytes: 4096, retries: 3, entitlements: client, at: 0)
    else { return XCTFail("first connect refused") }
    // second connect on the identical tuple conflicts — before the claim
    // composition both silently shared the ephemeral port and the
    // connection table dropped one.
    guard
      case .failure(let error) = worker.connectEndpoint(
        11, remote: [127, 0, 0, 1], remotePort: 80, localPort: 9999, initialSequence: 2000,
        receiveBytes: 4096, retries: 3, entitlements: client, at: 0)
    else { return XCTFail("conflicting connect admitted") }
    XCTAssertEqual(error, .addressInUse)
    // a different ephemeral port connects fine
    guard
      case .success = worker.connectEndpoint(
        11, remote: [127, 0, 0, 1], remotePort: 80, localPort: 9998, initialSequence: 2000,
        receiveBytes: 4096, retries: 3, entitlements: client, at: 0)
    else { return XCTFail("distinct-port connect refused") }
  }

  func testLocalOnlyBindRestrictedToLocalTuples() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 3)
    // link-local v4 admitted for local-only holders
    XCTAssertNil(
      worker.bindEndpoint(3, local: [169, 254, 1, 1], port: 5000, entitlements: local))
    // global tuple refused for the same holder on a fresh endpoint
    _ = worker.createEndpoint(koid: 4)
    XCTAssertEqual(
      worker.bindEndpoint(4, local: [8, 8, 8, 8], port: 5000, entitlements: local), .denied)
    // client holders bind anything
    _ = worker.createEndpoint(koid: 5)
    XCTAssertNil(
      worker.bindEndpoint(5, local: [8, 8, 8, 8], port: 5000, entitlements: client))
  }

  func testMulticastTuplesAreLocalOnly() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 6)
    XCTAssertNil(
      worker.bindEndpoint(6, local: [239, 1, 2, 3], port: 5000, entitlements: local))
    _ = worker.createEndpoint(koid: 7, family: 1)
    // v6 link-local fe80::/10
    XCTAssertNil(
      worker.bindEndpoint(
        7, local: [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1], port: 5000,
        entitlements: local))
  }

  func testDoubleListenIsWrongState() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 8)
    _ = worker.listenEndpoint(
      8, local: [10, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096, entitlements: server)
    XCTAssertEqual(
      worker.listenEndpoint(
        8, local: [10, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096, entitlements: server),
      .wrongState)
  }

  func testWildcardListenerAcceptsAnyLocalDestination() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 20)
    XCTAssertNil(
      worker.listenEndpoint(
        20, local: [0, 0, 0, 0], port: 80, backlog: 4, receiveBytes: 4096,
        entitlements: server))
    guard case .listener(let listener)? = worker.binding(of: 20) else {
      return XCTFail("wildcard listener not bound")
    }
    let serverAddress: [UInt8] = [192, 0, 2, 2]
    let clientPath = TcpPath(
      local: [192, 0, 2, 1], remote: serverAddress, localPort: 40_000,
      remotePort: 80, mtu: 1500)!
    worker.deliver(clientPath.encode(500, 0, 2, 4096, [], []))
    worker.runPass(at: 1)
    guard let synAckFrame = worker.drainDriver().first,
      let synAck = tcpSegment(synAckFrame.bytes)
    else { return XCTFail("wildcard listener emitted no SYN/ACK") }
    XCTAssertEqual(synAck.source, serverAddress)
    XCTAssertEqual(synAck.destination, [192, 0, 2, 1])
    XCTAssertEqual(synAck.ack, 501)
    worker.deliver(clientPath.encode(501, synAck.sequence &+ 1, 16, 4096, [], []))
    worker.runPass(at: 2)
    XCTAssertNotNil(worker.takePromotion(forListener: listener))
  }

  func testWildcardDatagramReceivesAndSelectsSource() {
    let worker = makeWorker()
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
    ])
    _ = worker.createEndpoint(koid: 21)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        21, process: 21, local: [0, 0, 0, 0], port: 5000, packets: 4, bytes: 4096,
        entitlements: server))
    let inbound = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      sourcePort: 40_000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(inbound, [1, 2, 3]) else {
      return XCTFail("fixture did not encode")
    }
    worker.deliver(packet)
    worker.runPass(at: 1)
    XCTAssertEqual(worker.pumpMailbox(21)?.count, 1)

    XCTAssertNil(
      worker.sendDatagramTo(
        21, destination: [192, 0, 2, 1], destinationPort: 40_000, payload: [4],
        hops: 64, at: 2))
    guard let egress = worker.drainDriver().first else { return XCTFail("no datagram egress") }
    XCTAssertEqual(Array(egress.bytes[12..<16]), [192, 0, 2, 2])
  }

  func testWildcardDatagramSendWithoutAddressInventoryFailsClosed() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 22)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        22, process: 22, local: [0, 0, 0, 0], port: 5000, packets: 4, bytes: 4096,
        entitlements: server))
    XCTAssertEqual(
      worker.sendDatagramTo(
        22, destination: [192, 0, 2, 1], destinationPort: 40_000, payload: [1],
        hops: 64, at: 1),
      .invalidTuple)
    XCTAssertTrue(worker.drainDriver().isEmpty)
  }

  func testWildcardAndSpecificPortBindingsConflictBothWays() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 30)
    _ = worker.createEndpoint(koid: 31)
    _ = worker.createEndpoint(koid: 32)
    XCTAssertNil(
      worker.bindEndpoint(30, local: [0, 0, 0, 0], port: 5000, entitlements: server))
    XCTAssertEqual(
      worker.bindEndpoint(31, local: [192, 0, 2, 2], port: 5000, entitlements: server),
      .addressInUse)
    XCTAssertEqual(
      worker.bindEndpoint(32, local: [0, 0, 0, 0], port: 5000, entitlements: server),
      .addressInUse)
    worker.destroyEndpoint(koid: 30)
    XCTAssertNil(
      worker.bindEndpoint(31, local: [192, 0, 2, 2], port: 5000, entitlements: server))
    XCTAssertEqual(
      worker.bindEndpoint(32, local: [0, 0, 0, 0], port: 5000, entitlements: server),
      .addressInUse)
    _ = worker.createEndpoint(koid: 33)
    XCTAssertNil(
      worker.bindEndpoint(33, local: [192, 0, 2, 3], port: 5000, entitlements: server))
  }

  func testUnboundConnectWithoutAddressInventoryFailsClosed() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 49)
    if case .failure(let error) = worker.connectEndpoint(
      49, remote: [192, 0, 2, 1], remotePort: 80, localPort: 40_000,
      receiveBytes: 4096, retries: 3, entitlements: client, at: 1
    ) {
      XCTAssertEqual(error, .invalidTuple)
    } else {
      XCTFail("unbound connect invented its peer as source")
    }
    XCTAssertTrue(worker.drainDriver().isEmpty)
  }

  func testWildcardConnectSelectsInterfaceSource() {
    let worker = makeWorker()
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [169, 254, 0, 2], prefixLength: 16)!,
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
    ])
    _ = worker.createEndpoint(koid: 50)
    XCTAssertNil(worker.bindEndpoint(50, local: [0, 0, 0, 0], port: 40_000, entitlements: client))
    if case .failure(let error) = worker.connectEndpoint(
      50, remote: [192, 0, 2, 1], remotePort: 80, localPort: 40_000, receiveBytes: 4096,
      retries: 3, entitlements: client, at: 1)
    { XCTFail("wildcard connect failed: \(error)") }
    guard let egress = worker.drainDriver().first, let syn = tcpSegment(egress.bytes) else {
      return XCTFail("wildcard connect emitted no SYN")
    }
    XCTAssertEqual(syn.source, [192, 0, 2, 2])
    XCTAssertNotEqual(syn.source, [0, 0, 0, 0])
  }

  func testWildcardConnectMigratesOwnershipAndRejectsTupleMismatch() {
    let worker = makeWorker()
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
    ])
    _ = worker.createEndpoint(koid: 52)
    XCTAssertNil(worker.bindEndpoint(52, local: [0, 0, 0, 0], port: 40_000, entitlements: client))
    if case .failure(let error) = worker.connectEndpoint(
      52, remote: [192, 0, 2, 1], remotePort: 80, localPort: 40_001, receiveBytes: 4096,
      retries: 3, entitlements: client, at: 1)
    { XCTAssertEqual(error, .invalidTuple) } else { XCTFail("mismatched bound port connected") }
    guard case .success = worker.connectEndpoint(
      52, remote: [192, 0, 2, 1], remotePort: 80, localPort: 40_000, receiveBytes: 4096,
      retries: 3, entitlements: client, at: 1)
    else { return XCTFail("wildcard connect refused") }
    XCTAssertEqual(worker.boundTuple(of: 52)?.local, [192, 0, 2, 2])
    worker.destroyEndpoint(koid: 52)
    _ = worker.createEndpoint(koid: 53)
    XCTAssertNil(
      worker.bindEndpoint(53, local: [192, 0, 2, 2], port: 40_000, entitlements: client))
  }

  func testWildcardBindingFixesSocketFamily() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 54)
    XCTAssertNil(worker.bindEndpoint(54, local: [0, 0, 0, 0], port: 40_000, entitlements: client))
    if case .failure(let error) = worker.connectEndpoint(
      54,
      remote: [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
      remotePort: 80, localPort: 40_000, receiveBytes: 4096, retries: 3,
      entitlements: client, at: 1)
    { XCTAssertEqual(error, .invalidTuple) } else { XCTFail("cross-family wildcard connected") }
  }

  func testIPv6BoundTupleRoundTripsThroughScalarFixedMemory() {
    let worker = makeWorker()
    let local: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0x12, 0x34, 0x56, 0x78,
      0x9a, 0xbc, 0xde, 0xf0, 0x11, 0x22, 0x33, 0x44]
    XCTAssertTrue(worker.createEndpoint(koid: 55, family: 1))
    XCTAssertNil(worker.bindEndpoint(55, local: local, port: 40_123, entitlements: client))
    XCTAssertEqual(worker.boundTuple(of: 55)?.local, local)
    XCTAssertEqual(worker.boundTuple(of: 55)?.port, 40_123)

    worker.destroyEndpoint(koid: 55)
    XCTAssertTrue(worker.createEndpoint(koid: 56, family: 1))
    XCTAssertNil(worker.bindEndpoint(56, local: local, port: 40_123, entitlements: client))
  }

  func testIpv6SourceSelectionPrefersTemporaryAddress() {
    let worker = makeWorker()
    let stable: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    let temporary: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3]
    let remote: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v6, bytes: stable, prefixLength: 64)!,
      InterfaceAddress(family: .v6, bytes: temporary, prefixLength: 64, temporary: true)!
    ])
    XCTAssertEqual(worker.sourceAddress(forRemote: remote, at: 1), temporary)

    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v6, bytes: stable, prefixLength: 64)!,
      InterfaceAddress(
        family: .v6, bytes: temporary, prefixLength: 64, validUntil: 100,
        preferredUntil: 0, temporary: true)!
    ])
    XCTAssertEqual(worker.sourceAddress(forRemote: remote, at: 1), stable)
  }

  func testIpv6SourceSelectionUsesRfc6724LongestPrefix() {
    let worker = makeWorker()
    let broad: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let close: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0x12, 0x34, 0x56, 0x78,
      0, 0, 0, 0, 0, 0, 0, 2]
    let remote: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0x12, 0x34, 0x56, 0x78,
      0, 0, 0, 0, 0, 0, 0, 9]
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v6, bytes: broad, prefixLength: 32)!,
      InterfaceAddress(family: .v6, bytes: close, prefixLength: 64)!
    ])
    XCTAssertEqual(worker.sourceAddress(forRemote: remote, at: 1), close)
  }

  func testInterfaceAddressReplacementHonorsFixedInventoryAtomically() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
      interfaceAddressLimit: 1)
    let first = InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
    let second = InterfaceAddress(family: .v4, bytes: [192, 0, 2, 3], prefixLength: 24)!
    XCTAssertTrue(worker.updateInterfaceAddresses([first]))
    XCTAssertFalse(worker.updateInterfaceAddresses([first, second]))
    XCTAssertEqual(worker.sourceAddress(forRemote: [192, 0, 2, 1], at: 1), first.bytes)
    XCTAssertTrue(worker.updateInterfaceAddresses([second]))
    XCTAssertEqual(worker.sourceAddress(forRemote: [192, 0, 2, 1], at: 1), second.bytes)
  }

  func testRegisteredInterfaceAddressLimitReachesWorkerInventory() {
    var registration = NetInterface(
      index: 1, kind: .loopback, mtuRange: 68...9000, queueCount: 0, addressLimit: 1)!
    let first = InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
    let second = InterfaceAddress(family: .v4, bytes: [192, 0, 2, 3], prefixLength: 24)!
    XCTAssertTrue(registration.assign(first, at: 0))
    XCTAssertFalse(registration.assign(second, at: 0))
    guard let worker = NetWorker(
      capacity: 8, registration: registration, linkMtu: 1500,
      entropy: { (0x1234_5678, nil) })
    else { return XCTFail("registered loopback worker did not compose") }
    XCTAssertFalse(worker.updateInterfaceAddresses([first, second]))
    XCTAssertEqual(worker.sourceAddress(forRemote: [192, 0, 2, 1], at: 1), first.bytes)
  }

  func testLinkLocalConnectPrefersLinkLocalSource() {
    let worker = makeWorker()
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!,
      InterfaceAddress(family: .v4, bytes: [169, 254, 0, 2], prefixLength: 16)!
    ])
    _ = worker.createEndpoint(koid: 51)
    if case .failure(let error) = worker.connectEndpoint(
      51, remote: [169, 254, 0, 1], remotePort: 80, localPort: 40_001, receiveBytes: 4096,
      retries: 3, entitlements: client, at: 1)
    { XCTFail("link-local connect failed: \(error)") }
    guard let egress = worker.drainDriver().first, let syn = tcpSegment(egress.bytes) else {
      return XCTFail("link-local connect emitted no SYN")
    }
    XCTAssertEqual(syn.source, [169, 254, 0, 2])
  }

  func testWildcardConflictLookupIgnoresUnrelatedPortScale() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
      endpointLimit: 4096)
    _ = worker.createEndpoint(koid: 900)
    XCTAssertNil(worker.bindEndpoint(900, local: [192, 0, 2, 2], port: 1, entitlements: server))
    for i: UInt64 in 0..<2_048 {
      XCTAssertTrue(worker.createEndpoint(koid: 1_000 + i))
      XCTAssertNil(
        worker.bindEndpoint(
          1_000 + i, local: [192, 0, 2, UInt8(i % 250 + 1)], port: UInt16(20_000 + i),
          entitlements: server))
    }
    var conflict = false
    var best = Int64.max
    for _ in 0..<30 {
      let start = ContinuousClock.now
      for _ in 0..<200 {
        conflict = worker.portConflict(9_999, local: [0, 0, 0, 0], port: 1)
      }
      let elapsed = ContinuousClock.now - start
      let parts = elapsed.components
      best = min(best, parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000)
    }
    print("wildcard port-conflict probe ns at 2048 unrelated bindings", Double(best) / 200)
    XCTAssertTrue(conflict)
    XCTAssertGreaterThan(best, 0)
  }

  func testReuseAddressDoesNotExistBeforeEndpointCreation() {
    let worker = makeWorker()
    worker.setReuseAddress(70, true)
    XCTAssertTrue(worker.createEndpoint(koid: 70))
    XCTAssertTrue(worker.createEndpoint(koid: 71))
    worker.setReuseAddress(71, true)
    XCTAssertNil(
      worker.bindEndpoint(71, local: [192, 0, 2, 2], port: 80, entitlements: server))
    XCTAssertEqual(
      worker.bindEndpoint(70, local: [192, 0, 2, 2], port: 80, entitlements: server),
      .addressInUse)
  }

  func testRevokedTransportEndpointDestructionReleasesItsPortClaim() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 90))
    XCTAssertNil(
      worker.bindEndpoint(90, local: [192, 0, 2, 2], port: 80, entitlements: server))

    worker.revokeEndpoint(90)
    worker.destroyEndpoint(koid: 90)
    XCTAssertTrue(worker.createEndpoint(koid: 91))
    XCTAssertNil(
      worker.bindEndpoint(91, local: [192, 0, 2, 2], port: 80, entitlements: server))
  }

  func testReuseAddressDoesNotSurviveEndpointDestruction() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 80))
    XCTAssertTrue(worker.createEndpoint(koid: 81))
    worker.setReuseAddress(80, true)
    worker.setReuseAddress(81, true)
    XCTAssertNil(
      worker.bindEndpoint(80, local: [192, 0, 2, 2], port: 80, entitlements: server))
    XCTAssertNil(
      worker.bindEndpoint(81, local: [192, 0, 2, 2], port: 80, entitlements: server))

    worker.destroyEndpoint(koid: 80)
    XCTAssertTrue(worker.createEndpoint(koid: 80))
    XCTAssertEqual(
      worker.bindEndpoint(80, local: [192, 0, 2, 2], port: 80, entitlements: server),
      .addressInUse)
  }

  func testListenerConflictsEvenWhenBothEndpointsReuseAddress() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 40)
    _ = worker.createEndpoint(koid: 41)
    worker.setReuseAddress(40, true)
    worker.setReuseAddress(41, true)
    XCTAssertNil(
      worker.bindEndpoint(40, local: [192, 0, 2, 2], port: 80, entitlements: server))
    XCTAssertNil(
      worker.listenEndpoint(
        40, local: [192, 0, 2, 2], port: 80, backlog: 4, receiveBytes: 4096,
        entitlements: server))
    XCTAssertNil(
      worker.bindEndpoint(41, local: [192, 0, 2, 2], port: 80, entitlements: server))
    XCTAssertEqual(
      worker.listenEndpoint(
        41, local: [192, 0, 2, 2], port: 80, backlog: 4, receiveBytes: 4096,
        entitlements: server),
      .addressInUse)
  }
}

// MARK: - promotion attribution (WORKER.md step 3)

final class NetWorkerPromotionTests: XCTestCase {
  /// Two listeners on different ports; a promotion on one must not be
  /// consumable through the other — accept operations match their own
  /// listener's promotions only (WORKER.md §3).
  func testPromotionsAreAttributedToTheirListener() {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    _ = worker.createEndpoint(koid: 1)
    _ = worker.createEndpoint(koid: 2)
    XCTAssertNil(
      worker.listenEndpoint(
        1, local: [127, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096,
        entitlements: 1 << 2))
    XCTAssertNil(
      worker.listenEndpoint(
        2, local: [127, 0, 0, 1], port: 443, backlog: 4, receiveBytes: 4096,
        entitlements: 1 << 2))
    guard case .listener(let listener80)? = worker.binding(of: 1),
      case .listener(let listener443)? = worker.binding(of: 2)
    else { return XCTFail("listeners not bound") }
    XCTAssertNotEqual(listener80, listener443)

    // SYN to port 443 completes a handshake: SYN then completing ACK.
    let path = TcpPath(
      local: [127, 0, 0, 1], remote: [127, 0, 0, 1], localPort: 0x9000, remotePort: 443,
      mtu: 1500)!
    worker.deliver(path.encode(500, 0, 2, 4, [], []))
    worker.runPass(at: 1)
    guard let synAck = worker.drainDriver().first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("no SYN/ACK") }
    worker.deliver(path.encode(501, synAck.sequence &+ 1, 16, 4, [], []))
    worker.runPass(at: 2)

    // the promotion is 443's — never consumable through 80's accept
    XCTAssertNil(worker.takePromotion(forListener: listener80))
    guard let promoted = worker.takePromotion(forListener: listener443) else {
      return XCTFail("no promotion attributed to listener 443")
    }
    XCTAssertEqual(worker.pump.state(of: promoted), .established)
    // consumed exactly once
    XCTAssertNil(worker.takePromotion(forListener: listener443))
  }

  func testListenerSequenceDependsOnClockAndTuple() {
    func sequence(at now: UInt64, remotePort: UInt16) -> UInt32? {
      let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (77, nil) })
      guard worker.createEndpoint(koid: 1),
        worker.listenEndpoint(
          1, local: [127, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096,
          entitlements: NetWorker.networkServer) == nil,
        let path = TcpPath(
          local: [127, 0, 0, 1], remote: [127, 0, 0, 1], localPort: remotePort,
          remotePort: 80, mtu: 1500)
      else { return nil }
      worker.deliver(path.encode(500, 0, 2, 4, [], []))
      worker.runPass(at: now)
      return worker.drainDriver().first.flatMap { tcpSegment($0.bytes)?.sequence }
    }
    guard let first = sequence(at: 4_000, remotePort: 0x9000),
      let later = sequence(at: 44_000, remotePort: 0x9000),
      let other = sequence(at: 4_000, remotePort: 0x9001)
    else { return XCTFail("no SYN/ACK") }
    XCTAssertEqual(later &- first, 10)
    XCTAssertNotEqual(first, other)
  }
}

// MARK: - stream data surface (WORKER.md step 4)

final class NetWorkerStreamTests: XCTestCase {
  private let clientBits: UInt64 = 1 << 1

  private func makeWorker() -> NetWorker {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!,
      InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!,
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!,
    ])
    return worker
  }

  private func route(_ worker: NetWorker) {
    for egress in worker.drainDriver() {
      XCTAssertTrue(worker.pump.publishLoopback(egress.bytes))
    }
  }

  /// Multipath peers must draw distinct keys. This worker follows the same
  /// loopback shape as `makeWorker`, with varying entropy so the listener
  /// and client do not accidentally offer the same key.
  private func makeMultipathWorker() -> NetWorker {
    var random: UInt32 = 70
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: {
      random &+= 1
      return (random, nil)
    })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    return worker
  }

  /// Establish a client endpoint through loopback against a listener,
  /// returning the client endpoint koid.
  private func establishedPair(_ worker: NetWorker) -> UInt64 {
    _ = worker.createEndpoint(koid: 10)  // listener endpoint
    _ = worker.listenEndpoint(
      10, local: [127, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: 1 << 2)
    _ = worker.createEndpoint(koid: 11)  // client endpoint
    guard
      case .success = worker.connectEndpoint(
        11, remote: [127, 0, 0, 1], remotePort: 80, localPort: 9999,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: clientBits, at: 0)
    else { XCTFail("connect refused"); return 11 }
    for tick: UInt64 in 1...12 {
      worker.runPass(at: tick)
      route(worker)
    }
    return 11
  }

  func testEndpointOffersMultipathAndFallsBackToPlainTcp() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 21))
    XCTAssertNil(worker.bindEndpoint(
      21, local: [192, 0, 2, 2], port: 0x8144, entitlements: clientBits))
    guard case .success(let connection) = worker.connectEndpoint(
      21, remote: [192, 0, 2, 1], remotePort: 80, localPort: 0x8144,
      initialSequence: 1000, receiveBytes: 4096, retries: 3, entitlements: clientBits, at: 0)
    else { return XCTFail("connect refused") }
    guard let syn = worker.drainDriver().first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("no SYN") }
    XCTAssertTrue(syn.options.multipath.contains { $0.subtype == 0 })
    worker.deliver(wire(70, [], flags: 18, ack: 1001, window: 60000))
    worker.runPass(at: 1)
    XCTAssertEqual(worker.pump.state(of: connection), .established)
    XCTAssertNil(worker.streamSession(of: 21))
    _ = worker.drainDriver()
    XCTAssertEqual(worker.writeStream(21, [7, 8][...], at: 2), 2)
    guard let data = worker.drainDriver().compactMap({ tcpSegment($0.bytes) })
      .first(where: { !$0.payload.isEmpty })
    else { return XCTFail("no TCP data") }
    XCTAssertEqual(Array(data.payload), [7, 8])
    XCTAssertTrue(data.options.multipath.isEmpty)
  }

  func testStreamWriteReadRoundtripThroughEndpointSurface() {
    var random: UInt32 = 70
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: {
      random &+= 1
      return (random, nil)
    })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    let client = establishedPair(worker)
    guard let connection = worker.streamConnection(of: client) else {
      return XCTFail("no stream binding")
    }
    XCTAssertEqual(worker.pump.state(of: connection), .established)

    // write through the endpoint surface; the server side reads it
    let payload: [UInt8] = [9, 8, 7, 6]
    XCTAssertEqual(worker.writeStream(client, payload[...], at: 20), payload.count)
    for tick: UInt64 in 21...32 {
      worker.runPass(at: tick)
      route(worker)
    }
    var serverId: UInt64?
    while let promoted = worker.nextPromotion() { serverId = promoted }
    guard let serverId else { return XCTFail("no promotion") }
    XCTAssertTrue(worker.createEndpoint(koid: 12))
    worker.rebindStream(12, connection: serverId)
    XCTAssertNotNil(worker.streamSession(of: client))
    XCTAssertNotNil(worker.streamSession(of: 12))
    guard let clientKeys = worker.pump.withConnectionAccess(connection, { $0.multipathSessionKeys }) ?? nil,
      let serverKeys = worker.pump.withConnectionAccess(serverId, { $0.multipathSessionKeys }) ?? nil
    else { return XCTFail("no negotiated keys") }
    XCTAssertEqual(clientKeys.localKey, serverKeys.peerKey)
    XCTAssertEqual(clientKeys.peerKey, serverKeys.localKey)
    XCTAssertNotEqual(clientKeys.localKey, clientKeys.peerKey)
    XCTAssertEqual(worker.readStream(12, upTo: 64, at: 32), payload)
  }

  func testMultipathStreamEmissionOptionsReachEveryAttachedSubflow() {
    let worker = makeMultipathWorker()
    let client = establishedPair(worker)
    guard let session = worker.streamSession(of: client) else { return XCTFail("no multipath session") }
    worker.setHopLimit(client, 9)
    worker.setDscp(client, 17)
    let subflows = worker.pump.sessionConnections(session)
    XCTAssertFalse(subflows.isEmpty)
    for connection in subflows {
      XCTAssertEqual(worker.pump.withConnectionAccess(connection) { $0.path.hops }, 9)
      XCTAssertEqual(worker.pump.withConnectionAccess(connection) { $0.path.dscp }, 17)
    }
  }

  func testNonStreamEndpointsRejectStreamOperations() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 20)
    XCTAssertEqual(worker.writeStream(20, [1][...], at: 0), 0)
    XCTAssertEqual(worker.readStream(20, upTo: 10, at: 0), [])
    XCTAssertFalse(worker.finishStream(20, at: 0))
    XCTAssertNil(worker.streamConnection(of: 20))
  }

  func testFinishStreamHalfCloses() {
    let worker = makeWorker()
    let client = establishedPair(worker)
    XCTAssertTrue(worker.finishStream(client, at: 40))
    for tick: UInt64 in 41...52 {
      worker.runPass(at: tick)
      route(worker)
    }
    guard let connection = worker.streamConnection(of: client) else {
      return XCTFail("no stream binding")
    }
    // after FIN the connection leaves plain established state
    XCTAssertNotEqual(worker.pump.state(of: connection), .established)
  }

  func testDestroyStreamEndpointStartsGracefulCloseButKeepsConnection() {
    let worker = makeWorker()
    let client = establishedPair(worker)
    guard let connection = worker.streamConnection(of: client) else {
      return XCTFail("no stream binding")
    }
    worker.destroyEndpoint(koid: client)
    XCTAssertNotNil(worker.pump.state(of: connection))
    // The empty MPTCP stream confirms the peer's keys before its FIN.
    var sawFin = false
    for tick: UInt64 in 13...18 {
      worker.runPass(at: tick)
      for egress in worker.drainDriver() {
        if let segment = tcpSegment(egress.bytes), segment.flags & 1 != 0 { sawFin = true }
        XCTAssertTrue(worker.pump.publishLoopback(egress.bytes))
      }
    }
    XCTAssertTrue(sawFin)
    // Without an owner the pump still owes the graceful close: FIN moves the
    // orphan out of established instead of leaving an open connection behind.
    XCTAssertNotEqual(worker.pump.state(of: connection), .established)
    XCTAssertNotNil(worker.pump.state(of: connection))
  }

  func testPositiveLingerDeadlineAbortsOrphanedClose() {
    let worker = makeMultipathWorker()
    let client = establishedPair(worker)
    guard let connection = worker.streamConnection(of: client) else {
      return XCTFail("no stream binding")
    }
    guard let session = worker.streamSession(of: client) else {
      return XCTFail("no multipath session")
    }
    XCTAssertTrue(worker.setLinger(client, seconds: 1))
    worker.destroyEndpoint(koid: client)
    // Do not route the FIN to the loopback peer: the local drain remains
    // unacknowledged, which is exactly what a positive Linger deadline bounds.
    XCTAssertNotNil(worker.pump.state(of: connection))
    worker.runPass(at: 1_000_000_019)
    XCTAssertTrue(worker.drainDriver().contains { $0.bytes.count > 33 && $0.bytes[33] & 4 != 0 })
    XCTAssertNil(worker.pump.state(of: connection))
    XCTAssertNil(worker.pump.sessionInfo(session))
  }

  func testPositiveLingerStopsOnceFinIsAcknowledged() {
    let worker = makeWorker()
    let client = establishedPair(worker)
    guard let connection = worker.streamConnection(of: client) else {
      return XCTFail("no stream binding")
    }
    XCTAssertTrue(worker.setLinger(client, seconds: 1))
    worker.destroyEndpoint(koid: client)
    for tick: UInt64 in 13...18 {
      worker.runPass(at: tick)
      route(worker)
    }
    XCTAssertEqual(worker.pump.state(of: connection), .finWait2)
    worker.runPass(at: 1_000_000_019)
    XCTAssertNotNil(worker.pump.state(of: connection))
    XCTAssertFalse(worker.drainDriver().contains { $0.bytes.count > 33 && $0.bytes[33] & 4 != 0 })
  }
}

// MARK: - options and info (WORKER.md step 5)

final class NetWorkerOptionTests: XCTestCase {
  private let clientBits: UInt64 = 1 << 1

  private func makeWorker() -> NetWorker {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!,
      InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!,
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!,
    ])
    return worker
  }

  func testPendingOptionsApplyAtConnect() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 1)
    // socket semantics: options precede connect
    XCTAssertNil(worker.setEndpointOption(1, .noDelay(true)))
    XCTAssertNil(worker.setEndpointOption(1, .userTimeout(5_000_000)))
    XCTAssertNil(worker.setEndpointOption(1, .keepAlive(idle: 100, interval: 50, count: 3)))
    guard
      case .success(let id) = worker.connectEndpoint(
        1, remote: [10, 0, 0, 2], remotePort: 80, localPort: 9999,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: clientBits, at: 0)
    else { return XCTFail("connect refused") }
    // applied live on the connection
    let applied = worker.pump.withConnectionAccess(id) { c in
      (!c.corkSmallWrites, c.userTimeout, c.keepalive?.count)
    }
    XCTAssertEqual(applied?.0, true)
    XCTAssertEqual(applied?.1, 5_000_000)
    XCTAssertEqual(applied?.2, 3)
  }

  func testDestroyDropsPendingOptions() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 9))
    XCTAssertNil(worker.setEndpointOption(9, .noDelay(true)))
    worker.destroyEndpoint(koid: 9)
    XCTAssertTrue(worker.createEndpoint(koid: 9))
    XCTAssertNil(worker.endpointOption(9, matching: "NoDelay"))
  }

  func testLiveOptionSetAndGet() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 2)
    guard
      case .success = worker.connectEndpoint(
        2, remote: [10, 0, 0, 2], remotePort: 80, localPort: 9998,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: clientBits, at: 0)
    else { return XCTFail("connect refused") }
    // default: corking on → NoDelay false
    XCTAssertEqual(worker.endpointOption(2, matching: "NoDelay"), .noDelay(false))
    XCTAssertNil(worker.setEndpointOption(2, .noDelay(true)))
    XCTAssertEqual(worker.endpointOption(2, matching: "NoDelay"), .noDelay(true))
    XCTAssertNil(worker.setEndpointOption(2, .userTimeout(7_000)))
    XCTAssertEqual(worker.endpointOption(2, matching: "TcpUserTimeout"), .userTimeout(7_000))
    // clearing the timeout reads back absent
    XCTAssertNil(worker.setEndpointOption(2, .userTimeout(0)))
    XCTAssertNil(worker.endpointOption(2, matching: "TcpUserTimeout"))
  }


  func testPendingKeepAlivePreservesSignedCountBitPattern() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 6)
    XCTAssertNil(worker.setEndpointOption(6, .keepAlive(idle: 100, interval: 50, count: -1)))
    XCTAssertEqual(
      worker.endpointOption(6, matching: "KeepAlive"),
      .keepAlive(idle: 100, interval: 50, count: -1))
  }

  func testFastOpenPendingLastSetWins() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 5)
    XCTAssertNil(worker.setEndpointOption(5, .tcpFastOpen(true)))
    XCTAssertNil(worker.setEndpointOption(5, .tcpFastOpen(false)))
    XCTAssertEqual(worker.endpointOption(5, matching: "TcpFastOpen"), .tcpFastOpen(false))
    XCTAssertNil(worker.setEndpointOption(5, .tcpFastOpen(true)))
    XCTAssertEqual(worker.endpointOption(5, matching: "TcpFastOpen"), .tcpFastOpen(true))
  }

  func testListenerRejectsStreamOptions() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 3)
    _ = worker.listenEndpoint(
      3, local: [10, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096,
      entitlements: 1 << 2)
    XCTAssertEqual(worker.setEndpointOption(3, .noDelay(true)), .wrongState)
  }

  func testEndpointInfoStateMapping() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 4)
    XCTAssertEqual(worker.endpointInfo(of: 4)?.state, .unbound)
    _ = worker.bindEndpoint(4, local: [10, 0, 0, 5], port: 5000, entitlements: clientBits)
    XCTAssertEqual(worker.endpointInfo(of: 4)?.state, .bound)
    guard
      case .success = worker.connectEndpoint(
        4, remote: [10, 0, 0, 2], remotePort: 80, localPort: 5000,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: clientBits, at: 0)
    else { return XCTFail("connect refused") }
    let info = worker.endpointInfo(of: 4)
    XCTAssertEqual(info?.state, .connecting)  // synSent before any answer
    XCTAssertEqual(info?.bytesSent, 0)
  }
}

// MARK: - datagram endpoints (WORKER.md step 6)

final class NetWorkerDatagramTests: XCTestCase {
  private let clientBits: UInt64 = 1 << 1

  private func makeWorker() -> NetWorker {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!,
      InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!,
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!,
    ])
    return worker
  }

  func testBindDatagramAndSendTo() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 30)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        30, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    guard case .datagram? = worker.binding(of: 30) else {
      return XCTFail("not a datagram binding")
    }
    XCTAssertNil(
      worker.sendDatagramTo(
        30, destination: [10, 0, 0, 2], destinationPort: 6000, payload: [1, 2, 3],
        hops: 64, at: 0))
    let egress = worker.drainDriver()
    XCTAssertEqual(egress.count, 1)
    // the packet carries the endpoint's source tuple, never a spoofed one
    let packet = egress[0].bytes
    XCTAssertEqual(Array(packet[12..<16]), [10, 0, 0, 1])  // v4 source
    XCTAssertEqual(Array(packet[16..<20]), [10, 0, 0, 2])  // destination
    XCTAssertEqual(worker.endpointInfo(of: 30)?.bytesSent, 3)
  }

  func testDatagramLocalOnlyEntitlement() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 31)
    XCTAssertEqual(
      worker.bindDatagramEndpoint(
        31, process: 7, local: [8, 8, 8, 8], port: 5000, packets: 4, bytes: 8192,
        entitlements: 1 << 3),
      .denied)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        31, process: 7, local: [239, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: 1 << 3))
  }

  func testStreamEndpointRejectsDatagramOperations() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 32)
    guard
      case .success = worker.connectEndpoint(
        32, remote: [10, 0, 0, 2], remotePort: 80, localPort: 9997,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: clientBits, at: 0)
    else { return XCTFail("connect refused") }
    XCTAssertEqual(
      worker.sendDatagramTo(
        32, destination: [10, 0, 0, 2], destinationPort: 6000, payload: [1],
        hops: 64, at: 0),
      .wrongState)
  }

  func testCoalescedUdpTrainSplitsIntoIndependentDatagrams() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) },
      interfaceOffloads: [.udpSegmentation])
    _ = worker.createEndpoint(koid: 36)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        36, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    let route = UdpRoute(
      family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
      sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
    let first = [UInt8](repeating: 0xaa, count: 100)
    let second = [UInt8](repeating: 0xbb, count: 100)
    let third = [UInt8](repeating: 0xcc, count: 40)
    guard case .packet(let head) = udpOutput(route, first) else { return XCTFail("no datagram") }
    // One coalesced wire frame: the singleton header over merged payload —
    // interior slices exactly segmentSize, only the last short.
    var train = head + second + third
    // IP total length covers the whole merged payload.
    let total = train.count
    train[2] = UInt8(total >> 8)
    train[3] = UInt8(total & 0xff)
    // zero checksum like udpOutput leaves it; inputDatagramTrain re-heads
    XCTAssertTrue(worker.deliver(train, queue: 0, offloads: 12, segmentSize: 100))
    var policyPackets: [Int] = []
    var arrayPolicyPayloads: [Int] = []
    worker.runPass(
      at: 1,
      datagramPacketPermit: { process, interface, packet in
        XCTAssertEqual(process, 7)
        XCTAssertEqual(interface, 1)
        policyPackets.append(packet.count)
        return true
      },
      datagramPermit: { process, interface, packet in
        XCTAssertEqual(process, 7)
        XCTAssertEqual(interface, 1)
        guard case .accepted(let datagram) = decodeUdp(packet) else {
          XCTFail("array train policy saw a segment that does not decode")
          return false
        }
        arrayPolicyPayloads.append(datagram.length)
        return true
      })
    XCTAssertEqual(policyPackets, [128, 128, 68])
    XCTAssertEqual(arrayPolicyPayloads, [100, 100, 40])
    var received: [[UInt8]] = []
    while let message = worker.readMailboxMessage(36) {
      received.append(message.bytes)
    }
    XCTAssertEqual(received, [first, second, third])

    // The same frame without the offload report is one ordinary — invalid
    // singleton — input, never a train.
    let worker2 = makeWorker()
    _ = worker2.createEndpoint(koid: 37)
    XCTAssertNil(
      worker2.bindDatagramEndpoint(
        37, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    XCTAssertTrue(worker2.deliver(train, queue: 0))
    worker2.runPass(at: 1)
    var ordinary: [[UInt8]] = []
    while let message = worker2.readMailboxMessage(37) {
      ordinary.append(message.bytes)
    }
    XCTAssertNotEqual(ordinary, [first, second, third])
  }

  func testRegistrationWithoutUdpSegmentationDropsReportedCoalescedTrain() {
    func makeTrain() -> [UInt8] {
      let route = UdpRoute(
        family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
        sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
      let first = [UInt8](repeating: 0xaa, count: 100)
      let second = [UInt8](repeating: 0xbb, count: 100)
      guard case .packet(let head) = udpOutput(route, first) else {
        XCTFail("no datagram")
        return []
      }
      var train = head + second
      let total = train.count
      train[2] = UInt8(total >> 8)
      train[3] = UInt8(total & 0xff)
      return train
    }
    func workerWithOffloads(_ offloads: InterfaceOffloads) -> NetWorker {
      let registration = NetInterface(
        index: 1, kind: .hardware, hardwareAddress: [2, 0, 0, 0, 0, 1],
        mtuRange: 1280...9000, queueCount: 1, offloads: offloads, link: .up)!
      return NetWorker(
        capacity: 8, registration: registration, linkMtu: 1500, entropy: { (77, nil) })!
    }
    func received(_ worker: NetWorker, _ koid: UInt64) -> [[UInt8]] {
      var out: [[UInt8]] = []
      while let message = worker.readMailboxMessage(koid) { out.append(message.bytes) }
      return out
    }
    let train = makeTrain()

    // A direct construction without interface facts has no negotiated
    // segmentation capability either; the same malformed report drops.
    let unnegotiated = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    _ = unnegotiated.createEndpoint(koid: 47)
    XCTAssertNil(
      unnegotiated.bindDatagramEndpoint(
        47, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    XCTAssertTrue(unnegotiated.deliver(train, queue: 0, offloads: 4, segmentSize: 100))
    unnegotiated.runPass(at: 1)
    XCTAssertEqual(received(unnegotiated, 47), [])

    let incapable = workerWithOffloads([])
    _ = incapable.createEndpoint(koid: 48)
    XCTAssertNil(
      incapable.bindDatagramEndpoint(
        48, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    XCTAssertTrue(incapable.deliver(train, queue: 0, offloads: 4, segmentSize: 100))
    incapable.runPass(at: 1)
    XCTAssertEqual(received(incapable, 48), [])

    let capable = workerWithOffloads([.udpSegmentation])
    _ = capable.createEndpoint(koid: 49)
    XCTAssertNil(
      capable.bindDatagramEndpoint(
        49, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    XCTAssertTrue(capable.deliver(train, queue: 0, offloads: 4, segmentSize: 100))
    capable.runPass(at: 1)
    XCTAssertEqual(
      received(capable, 49),
      [[UInt8](repeating: 0xaa, count: 100), [UInt8](repeating: 0xbb, count: 100)])
  }

  func testUdpChecksumValidationAndOffloadBypass() {
    func datagram(_ payload: [UInt8]) -> [UInt8] {
      let route = UdpRoute(
        family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
        sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
      guard case .packet(let encoded) = udpOutput(route, payload) else {
        XCTFail("no datagram")
        return []
      }
      return encoded
    }
    func binding(_ worker: NetWorker, _ koid: UInt64) {
      _ = worker.createEndpoint(koid: koid)
      XCTAssertNil(
        worker.bindDatagramEndpoint(
          koid, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
          entitlements: clientBits))
    }
    func received(_ worker: NetWorker, _ koid: UInt64) -> [[UInt8]] {
      var out: [[UInt8]] = []
      while let message = worker.readMailboxMessage(koid) { out.append(message.bytes) }
      return out
    }
    let valid = datagram([1, 2, 3])
    var corrupt = valid
    corrupt[26] ^= 0xff  // UDP checksum field: v4 header 20 + 6

    // Valid checksum admits.
    let worker = makeWorker()
    binding(worker, 40)
    XCTAssertTrue(worker.deliver(valid, queue: 0))
    worker.runPass(at: 1)
    XCTAssertEqual(received(worker, 40), [[1, 2, 3]])

    // Corrupt checksum drops silently — no demux, nothing readable.
    let dropped = makeWorker()
    binding(dropped, 41)
    XCTAssertTrue(dropped.deliver(corrupt, queue: 0))
    dropped.runPass(at: 1)
    XCTAssertEqual(received(dropped, 41), [])

    // A checksum report without the generation's negotiated checksum
    // capability is not evidence; software validation still drops the frame.
    let unnegotiated = makeWorker()
    binding(unnegotiated, 42)
    XCTAssertTrue(unnegotiated.deliver(corrupt, queue: 0, offloads: 1, segmentSize: 0))
    unnegotiated.runPass(at: 1)
    XCTAssertEqual(received(unnegotiated, 42), [])

    // The same corrupt frame passes when the interface generation carries
    // checksum offload and the driver reported validation: the report is
    // the proof, software does not second-guess it.
    let offloaded = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) },
      interfaceOffloads: [.checksum])
    binding(offloaded, 43)
    XCTAssertTrue(offloaded.deliver(corrupt, queue: 0, offloads: 1, segmentSize: 0))
    offloaded.runPass(at: 1)
    XCTAssertEqual(received(offloaded, 43), [[1, 2, 3]])
  }

  func testWorkerPingEmitsAndDrains() {
    let worker = makeWorker()
    let sequence = worker.ping(
      source: [10, 0, 0, 1], destination: [10, 0, 0, 2], at: 1_000)
    XCTAssertNotNil(sequence)
    let egress = worker.drainDriver()
    XCTAssertEqual(egress.count, 1)
    XCTAssertEqual(egress[0].bytes[20], 8)  // echo request
    // No completion yet; timeout sweep surfaces through the worker drain.
    XCTAssertEqual(worker.drainPingResults(at: 2_000), [])
    XCTAssertEqual(
      worker.drainPingResults(at: 1_000 + 3_000_000_000),
      [.timeout(sequence: sequence!)])
  }

  func testOversizedIPv4DatagramIsRefusedRatherThanSplitIntoDatagrams() {
    let worker = makeWorker()
    worker.pump.udpSegmentationOffload = true
    _ = worker.createEndpoint(koid: 45)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        45, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 8, bytes: 65536,
        entitlements: clientBits))
    let payload = [UInt8](repeating: 7, count: 3000)
    XCTAssertEqual(
      worker.sendDatagramTo(
        45, destination: [10, 0, 0, 2], destinationPort: 6000, payload: payload,
        hops: 64, at: 0),
      .invalidTuple)
    XCTAssertTrue(worker.drainDriver().isEmpty)
  }

  func testOversizedIPv6DatagramFragmentsAndReassemblesToOneDatagram() throws {
    let local: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let remote: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      try XCTUnwrap(InterfaceAddress(family: .v6, bytes: local, prefixLength: 64))
    ])
    // Even when UDP segmentation is available it cannot represent one
    // datagram: the only wire-preserving oversized IPv6 answer is source
    // fragmentation.
    worker.pump.udpSegmentationOffload = true
    worker.pump.udpChecksumOffload = true
    XCTAssertTrue(worker.createEndpoint(koid: 45, family: 1, proto: 1, dualStack: false))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        45, process: 7, local: local, port: 5000, packets: 8, bytes: 65536,
        entitlements: clientBits))
    let payload = [UInt8](repeating: 9, count: 3000)
    XCTAssertNil(
      worker.sendDatagramTo(
        45, destination: remote, destinationPort: 6000, payload: payload,
        hops: 64, at: 0))
    let egress = worker.drainDriver()
    guard egress.count == 3 else {
      return XCTFail("oversized IPv6 datagram emitted \(egress.count) fragments, not 3")
    }
    XCTAssertEqual(egress.map(\.bytes.count), [1496, 1496, 160])
    XCTAssertTrue(egress.allSatisfy { !$0.udpChecksumPartial })
    let identification = egress.map { frame in Array(frame.bytes[44..<48]) }
    XCTAssertEqual(identification[0], identification[1])
    XCTAssertEqual(identification[0], identification[2])
    for frame in egress {
      XCTAssertEqual(frame.bytes[6], 44, "every fragment carries a Fragment header")
      XCTAssertEqual(frame.bytes[40], 17, "the fragmented upper-layer protocol is UDP")
    }
    XCTAssertEqual(Int(egress[0].bytes[48]) << 8 | Int(egress[0].bytes[49]), 5000)
    var reassembler = try XCTUnwrap(IpReassembler())
    var completed: [UInt8]?
    for frame in [egress[2], egress[0], egress[1]] {
      switch reassembler.input(frame.bytes, at: 0) {
      case .complete(let datagram): completed = datagram
      case .fragment: break
      case let other: XCTFail("fragment input failed: \(other)")
      }
    }
    let datagram = try XCTUnwrap(completed)
    guard case .accepted(let udp) = decodeUdp(datagram) else {
      return XCTFail("reassembled IPv6 fragments did not form one valid UDP datagram")
    }
    XCTAssertEqual(Array(datagram[udp.payload..<udp.payload + udp.length]), payload)

    XCTAssertNil(
      worker.sendDatagramTo(
        45, destination: remote, destinationPort: 6000, payload: payload,
        hops: 64, at: 1))
    let second = worker.drainDriver()
    XCTAssertEqual(second.count, 3)
    XCTAssertNotEqual(
      Array(second[0].bytes[44..<48]), identification[0],
      "fragment identifications advance between datagrams to the same peer")
  }

  func testUndersizedDatagramUnaffectedBySegmentationOffload() {
    let worker = makeWorker()
    worker.pump.udpSegmentationOffload = true
    _ = worker.createEndpoint(koid: 45)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        45, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 8, bytes: 65536,
        entitlements: clientBits))
    XCTAssertNil(
      worker.sendDatagramTo(
        45, destination: [10, 0, 0, 2], destinationPort: 6000, payload: [1, 2, 3],
        hops: 64, at: 0))
    let egress = worker.drainDriver()
    XCTAssertEqual(egress.count, 1)
    XCTAssertEqual(egress[0].bytes.count, 3 + 28)
  }

  func testChecksumOffloadEncodesPartialAndMarksEgress() {
    func sendOne(_ offload: Bool) -> [UInt8] {
      let worker = makeWorker()
      worker.pump.udpChecksumOffload = offload
      _ = worker.createEndpoint(koid: 45)
      XCTAssertNil(
        worker.bindDatagramEndpoint(
          45, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
          entitlements: clientBits))
      XCTAssertNil(
        worker.sendDatagramTo(
          45, destination: [10, 0, 0, 2], destinationPort: 6000, payload: [1, 2, 3],
          hops: 64, at: 0))
      let egress = worker.drainDriver()
      XCTAssertEqual(egress.count, 1)
      return egress[0].bytes
    }
    let full = sendOne(false)
    let partial = sendOne(true)
    // Same frame except the checksum field.
    XCTAssertEqual(full.count, partial.count)
    XCTAssertNotEqual(full[26], partial[26])
    // Full encoding passes software validation; partial does not — only a
    // checksum-completing interface may carry it.
    XCTAssertTrue(decodeUdp(full) != .invalid)
    if case .accepted = decodeUdp(partial) { XCTFail("partial frame must not validate in software") }
    // The partial field is exactly the pseudo-header sum: completing it
    // over header+payload yields the same wire checksum as full encoding.
    // Emulate the hardware finalization — add the header+payload words to
    // the partial field and complement — and expect the full checksum.
    var sum = UInt32(partial[26]) << 8 | UInt32(partial[27])
    let udpLength = Int(partial[24]) << 8 | Int(partial[25])
    // Zero the checksum field for the completion pass, as hardware does.
    var completing = partial
    completing[26] = 0
    completing[27] = 0
    for i in stride(from: 20, to: 20 + udpLength - (udpLength % 2), by: 2) {
      sum += UInt32(completing[i]) << 8 | UInt32(completing[i + 1])
      sum = (sum & 0xffff) + (sum >> 16)
    }
    if udpLength % 2 != 0 {
      sum += UInt32(completing[20 + udpLength - 1]) << 8
    }
    sum = (sum & 0xffff) + (sum >> 16)
    let final = 0xffff ^ sum
    XCTAssertEqual(UInt8(final >> 8), full[26])
    XCTAssertEqual(UInt8(final & 0xff), full[27])
  }

  func testRssIngressReordersIndependentHardwareLanesInsideWorker() {
    let key = RssKey((0..<40).map { UInt8($0) })!
    let registration = NetInterface(
      index: 1, kind: .hardware, hardwareAddress: [0x02, 0, 0, 0, 0, 1],
      mtuRange: 68...9000, queueCount: 2, rssKey: key)!
    let worker = NetWorker(
      capacity: 8, interface: registration.index, epoch: registration.epoch,
      entropy: { (77, nil) }, rssIngress: registration.rssIngress()!)
    _ = worker.createEndpoint(koid: 34)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        34, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))

    func frame(_ sourcePort: UInt16, _ payload: UInt8) -> [UInt8] {
      let route = UdpRoute(
        family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
        sourcePort: sourcePort, destinationPort: 5000, hops: 64, mtu: 1500)
      guard case .packet(let encoded) = udpOutput(route, [payload]) else {
        XCTFail("no datagram")
        return []
      }
      return encoded
    }
    func lane(_ sourcePort: UInt16) -> Int {
      key.queue(
        of: 2, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
        sourcePort: sourcePort, destinationPort: 5000)!
    }
    var lane0: UInt16?, lane1: UInt16?
    for port: UInt16 in 6000..<6100 {
      if lane(port) == 0, lane0 == nil { lane0 = port }
      if lane(port) == 1, lane1 == nil { lane1 = port }
      if lane0 != nil && lane1 != nil { break }
    }
    guard let p0 = lane0, let p1 = lane1 else { return XCTFail("no two-lane ports") }

    // The lane-1 frame is submitted first. Multi-queue input is not a
    // single global FIFO: lane 0 is first in the initial round-robin cycle,
    // so its datagram reaches the mailbox first.
    XCTAssertTrue(worker.deliver(frame(p1, 0x11), queue: 1))
    XCTAssertTrue(worker.deliver(frame(p0, 0x10), queue: 0))
    worker.runPass(at: 1)
    XCTAssertEqual(worker.pumpMailbox(34)?.count, 2)
    XCTAssertEqual(worker.pumpMailbox(34)?.message(at: 0).bytes, [0x10])
    XCTAssertEqual(worker.pumpMailbox(34)?.message(at: 1).bytes, [0x11])
    XCTAssertFalse(worker.deliver(frame(p0, 0x12), queue: 2))
  }

  /// Ingress geometry is explicit input backpressure: fixed slots do not
  /// grow under a burst, an overlarge frame never occupies one, and a pass
  /// retires the slots it consumes.
  func testFixedIngressCapacityIsInputBackpressure() {
    let ingress = RssIngress(queueCount: 1, capacity: 2, frameBytes: 4)!
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) }, rssIngress: ingress)
    XCTAssertFalse(worker.deliver([0, 0, 0, 0, 0], queue: 0))
    XCTAssertTrue(worker.deliver([0, 1], queue: 0))
    XCTAssertTrue(worker.deliver([0, 2], queue: 0))
    XCTAssertFalse(worker.deliver([0, 3], queue: 0))
    worker.runPass(at: 1)
    XCTAssertTrue(worker.deliver([0, 3], queue: 0))
  }

  func testIPv6SourceFragmentationUsesWorkerLinkMtu() throws {
    let local: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let remote: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) }, linkMtu: 1280)
    worker.updateInterfaceAddresses([
      try XCTUnwrap(InterfaceAddress(family: .v6, bytes: local, prefixLength: 64))
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 46, family: 1, proto: 1, dualStack: false))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        46, process: 7, local: local, port: 5000, packets: 8, bytes: 65536,
        entitlements: clientBits))
    let payload = [UInt8](repeating: 5, count: 1300)
    XCTAssertNil(
      worker.sendDatagramTo(
        46, destination: remote, destinationPort: 6000, payload: payload,
        hops: 64, at: 0))
    let egress = worker.drainDriver()
    // A 1280-byte IPv6 fragment carries 1,232 bytes of upper-layer data per
    // non-atomic full fragment; the first includes the 8-byte UDP header,
    // leaving 76 payload bytes for the second.
    XCTAssertEqual(egress.map(\.bytes.count), [1280, 124])
    var reassembler = try XCTUnwrap(IpReassembler())
    var completed: [UInt8]?
    for frame in egress {
      switch reassembler.input(frame.bytes, at: 0) {
      case .complete(let datagram): completed = datagram
      case .fragment: break
      case let other: XCTFail("link-MTU fragment input failed: \(other)")
      }
    }
    let datagram = try XCTUnwrap(completed)
    guard case .accepted(let udp) = decodeUdp(datagram) else {
      return XCTFail("link-MTU fragments did not reassemble to valid UDP")
    }
    XCTAssertEqual(Array(datagram[udp.payload..<udp.payload + udp.length]), payload)
  }

  func testActiveConnectAdvertisesMssFromWorkerLinkMtu() {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, linkMtu: 1280)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: 47))
    guard
      case .success = worker.connectEndpoint(
        47, remote: [10, 0, 0, 2], remotePort: 80, localPort: 9999,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: clientBits, at: 0)
    else { return XCTFail("connect refused") }
    guard let frame = worker.drainDriver().first, let syn = tcpSegment(frame.bytes)
    else { return XCTFail("no outbound SYN") }
    XCTAssertEqual(syn.options.mss, 1280 - 20 - 20)
  }

  func testInboundDatagramReachesMailbox() {
    let worker = makeWorker()
    _ = worker.createEndpoint(koid: 33)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        33, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: clientBits))
    // inbound UDP frame: 10.0.0.2:6000 → 10.0.0.1:5000, payload 3 bytes
    let route = UdpRoute(
      family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
      sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let frame) = udpOutput(route, [5, 6, 7]) else {
      return XCTFail("no datagram encoded")
    }
    worker.deliver(frame)
    worker.runPass(at: 1)
    XCTAssertEqual(worker.pumpMailbox(33)?.count, 1)
    // Admission alone is not application delivery; EndpointInfo stays zero
    // until a receive operation copies the datagram out.
    XCTAssertEqual(worker.endpointInfo(of: 33)?.bytesReceived, 0)
  }
}

// MARK: - readiness signal rendering

final class NetWorkerSignalTests: XCTestCase {
  private let client: UInt64 = 1 << 1, server: UInt64 = 1 << 2

  func testSignalSinkReportsTransitionsOncePerChange() {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    var reports: [(UInt64, UInt32)] = []
    worker.signalSink = { reports.append(($0, $1)) }
    _ = worker.createEndpoint(koid: 50)
    _ = worker.connectEndpoint(
      50, remote: [127, 0, 0, 1], remotePort: 80, localPort: 9871, initialSequence: 1000,
      receiveBytes: 4096, retries: 3, entitlements: client | server, at: 0)
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        worker.runPass(at: tick)
        for frame in worker.drainDriver() { _ = worker.pump.publishLoopback(frame.bytes) }
      }
    }
    drive(1...4)
    // the endpoint reported at least once (synSent zero-bits then, once
    // the loopback listener answers, whatever the handshake reaches).
    XCTAssertFalse(reports.isEmpty)
    XCTAssertTrue(reports.allSatisfy { $0.0 == 50 })
    // no repeated identical reports — the sink fires on CHANGE only.
    let bits = reports.map { $0.1 }
    for i in 1..<bits.count {
      XCTAssertNotEqual(bits[i], bits[i - 1], "repeat report without a transition")
    }
    // quiet passes report nothing new
    let count = reports.count
    drive(5...8)
    XCTAssertEqual(reports.count, count)
  }

  func testDatagramInputInvalidatesOnlyOwningEndpoint() {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    var reports: [(UInt64, UInt32)] = []
    worker.signalSink = { reports.append(($0, $1)) }
    XCTAssertTrue(worker.createEndpoint(koid: 51))
    XCTAssertTrue(worker.createEndpoint(koid: 52))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        51, process: 7, local: [10, 0, 0, 1], port: 5000, packets: 4, bytes: 8192,
        entitlements: client))
    worker.runPass(at: 0)
    reports.removeAll()

    let route = UdpRoute(
      family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
      sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let frame) = udpOutput(route, [5, 6, 7]) else {
      return XCTFail("no datagram encoded")
    }
    XCTAssertTrue(worker.deliver(frame))
    worker.runPass(at: 1)
    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.0, 51)
    XCTAssertEqual(reports.first?.1, 3, "datagram input must report readable|writable")
    worker.runPass(at: 2)
    XCTAssertEqual(reports.count, 1, "a quiet pass republished unchanged readiness")
  }

  func testDirtySignalQueueForgetsDestroyedEndpoints() {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) })
    var reports: [(UInt64, UInt32)] = []
    worker.signalSink = { reports.append(($0, $1)) }
    for koid in [UInt64(60), 61, 62] {
      XCTAssertTrue(worker.createEndpoint(koid: koid))
      XCTAssertNil(
        worker.bindDatagramEndpoint(
          koid, process: 7, local: [10, 0, 0, 1], port: UInt16(5000 + koid - 60),
          packets: 4, bytes: 8192, entitlements: client))
    }
    worker.runPass(at: 0)
    reports.removeAll()
    func frame(port: UInt16, payload: UInt8) -> [UInt8] {
      let route = UdpRoute(
        family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
        sourcePort: 6000, destinationPort: port, hops: 64, mtu: 1500)
      guard case .packet(let encoded) = udpOutput(route, [payload]) else {
        XCTFail("no datagram encoded")
        return []
      }
      return encoded
    }
    XCTAssertTrue(worker.deliver(frame(port: 5000, payload: 1)))
    XCTAssertTrue(worker.deliver(frame(port: 5001, payload: 2)))
    XCTAssertTrue(worker.deliver(frame(port: 5002, payload: 3)))
    worker.destroyEndpoint(koid: 60)
    worker.runPass(at: 1)
    XCTAssertEqual(
      Set(reports.map { $0.0 }), [61, 62],
      "destruction removes a queued stale invalidation while both live endpoints report")
  }

  func testReadShutdownIsReadableEndOfStreamAndInvalidatesEndpoint() {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    var reports: [(UInt64, UInt32)] = []
    worker.signalSink = { reports.append(($0, $1)) }
    func route() {
      for egress in worker.drainDriver() { XCTAssertTrue(worker.pump.publishLoopback(egress.bytes)) }
    }
    XCTAssertTrue(worker.createEndpoint(koid: 10))
    XCTAssertNil(
      worker.listenEndpoint(
        10, local: [127, 0, 0, 1], port: 80, backlog: 4, receiveBytes: 4096,
        entitlements: server))
    XCTAssertTrue(worker.createEndpoint(koid: 11))
    guard
      case .success = worker.connectEndpoint(
        11, remote: [127, 0, 0, 1], remotePort: 80, localPort: 9999,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: client, at: 0)
    else { return XCTFail("connect refused") }
    for tick: UInt64 in 1...12 {
      worker.runPass(at: tick)
      route()
    }
    guard let connection = worker.streamConnection(of: 11),
      worker.pump.state(of: connection) == .established
    else { return XCTFail("client did not establish") }
    reports.removeAll()

    worker.shutRead(11)
    XCTAssertEqual(worker.endpointSignals(11) & 1, 1, "read shutdown is local end-of-stream")
    worker.runPass(at: 20)
    XCTAssertTrue(
      reports.contains { $0.0 == 11 && $0.1 & 1 == 1 },
      "read shutdown did not invalidate the endpoint's rendered signals: \(reports)")
  }
}

// MARK: - stream IP emission options

final class NetWorkerStreamEmissionOptionTests: XCTestCase {
  private let clientBits: UInt64 = 1 << 1

  func testStreamHopLimitAndDscpReachInitialSynAndLivePath() {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!
    ])
    _ = worker.createEndpoint(koid: 70)
    worker.setHopLimit(70, 9)
    worker.setDscp(70, 46)
    guard
      case .success(let connection) = worker.connectEndpoint(
        70, remote: [10, 0, 0, 2], remotePort: 80, localPort: 9996,
        initialSequence: 1000, receiveBytes: 4096, retries: 3,
        entitlements: clientBits, at: 0)
    else { return XCTFail("connect refused") }
    let frames = worker.drainDriver()
    guard let syn = frames.first else { return XCTFail("connect emitted no SYN") }
    XCTAssertEqual(syn.bytes[8], 9)
    XCTAssertEqual(syn.bytes[1], 46 << 2)
    // Live mutation reaches the connection path every later encode uses.
    worker.setHopLimit(70, 5)
    worker.setDscp(70, 1)
    let observed = worker.pump.withConnectionAccess(connection) { ($0.path.hops, $0.path.dscp) }
    XCTAssertEqual(observed?.0, 5)
    XCTAssertEqual(observed?.1, 1)
    XCTAssertEqual(worker.hopLimit(70), 5)
    XCTAssertEqual(worker.dscp(70), 1)
  }
}

// MARK: - IPv4-mapped dual-stack endpoints

final class NetWorkerDualStackTests: XCTestCase {
  private let client: UInt64 = 1 << 1
  private let server: UInt64 = 1 << 2
  private let wildcard6: [UInt8] = [UInt8](repeating: 0, count: 16)

  private func mapped(_ v4: [UInt8]) -> [UInt8] { ipv4MappedAddress(v4) }

  private func makeWorker() -> NetWorker {
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [10, 0, 0, 1], prefixLength: 24)!,
      InterfaceAddress(
        family: .v6,
        bytes: [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
        prefixLength: 64)!,
    ])
    return worker
  }

  func testDualStackUdpSendsMappedDestinationAsIPv4AndReceivesIPv4() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 1, family: 1, proto: 1, dualStack: true))
    XCTAssertNil(worker.bindDatagramEndpoint(
      1, process: 7, local: wildcard6, port: 5000, packets: 4, bytes: 8192,
      entitlements: client | server))
    XCTAssertNil(worker.sendDatagramTo(
      1, destination: mapped([10, 0, 0, 2]), destinationPort: 6000, payload: [1, 2, 3],
      hops: 64, at: 0))
    guard let egress = worker.drainDriver().first else { return XCTFail("no datagram egress") }
    XCTAssertEqual(egress.bytes[0] >> 4, 4, "mapped destination must use IPv4 wire transport")
    XCTAssertEqual(Array(egress.bytes[12..<16]), [10, 0, 0, 1])
    XCTAssertEqual(Array(egress.bytes[16..<20]), [10, 0, 0, 2])

    let inbound = UdpRoute(
      family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
      sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let frame) = udpOutput(inbound, [9, 8]) else {
      return XCTFail("no inbound datagram")
    }
    XCTAssertTrue(worker.deliver(frame))
    worker.runPass(at: 1)
    guard let message = worker.readMailboxMessage(1) else { return XCTFail("IPv4 input not delivered") }
    XCTAssertEqual(message.bytes, [9, 8])
    XCTAssertEqual(message.source, [10, 0, 0, 2], "wire evidence remains IPv4 inside the mailbox")
    XCTAssertEqual(worker.surfaceNetAddress(message.source, for: 1), mapped([10, 0, 0, 2]))
  }

  func testIPv6OnlyUdpDoesNotReceiveIPv4() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 1, family: 1, proto: 1, dualStack: false))
    XCTAssertNil(worker.bindDatagramEndpoint(
      1, process: 7, local: wildcard6, port: 5000, packets: 4, bytes: 8192,
      entitlements: client | server))
    let inbound = UdpRoute(
      family: .v4, source: [10, 0, 0, 2], destination: [10, 0, 0, 1],
      sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let frame) = udpOutput(inbound, [9]) else { return XCTFail("no datagram") }
    XCTAssertTrue(worker.deliver(frame))
    worker.runPass(at: 1)
    XCTAssertNil(worker.readMailboxMessage(1))
  }

  func testDualStackTcpConnectMappedPeerEmitsIPv4Syn() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 2, family: 1, proto: 0, dualStack: true))
    guard case .success = worker.connectEndpoint(
      2, remote: mapped([10, 0, 0, 2]), remotePort: 80, localPort: 9999,
      initialSequence: 1000, receiveBytes: 4096, retries: 3, entitlements: client, at: 0)
    else { return XCTFail("mapped connect refused") }
    guard let syn = worker.drainDriver().first.flatMap({ tcpSegment($0.bytes) }) else {
      return XCTFail("no SYN")
    }
    XCTAssertEqual(syn.source.count, 4)
    XCTAssertEqual(syn.destination.count, 4)
    XCTAssertEqual(syn.source, [10, 0, 0, 1])
    XCTAssertEqual(syn.destination, [10, 0, 0, 2])
  }

  func testDualStackTcpListenerAcceptsIPv4ThroughShadowAndCanonicalPromotion() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 3, family: 1, proto: 0, dualStack: true))
    XCTAssertNil(worker.bindEndpoint(3, local: wildcard6, port: 80, entitlements: server))
    XCTAssertNil(worker.listenEndpoint(
      3, local: wildcard6, port: 80, backlog: 4, receiveBytes: 4096, entitlements: server))
    guard case .listener(let listener)? = worker.binding(of: 3) else {
      return XCTFail("not listening")
    }
    guard let path = TcpPath(
      local: [10, 0, 0, 2], remote: [10, 0, 0, 1], localPort: 40000, remotePort: 80,
      mtu: 1500)
    else { return XCTFail("bad path") }
    worker.deliver(path.encode(500, 0, 2, 4096, [], []))
    worker.runPass(at: 1)
    guard let synAck = worker.drainDriver().first.flatMap({ tcpSegment($0.bytes) }) else {
      return XCTFail("IPv4 SYN did not reach dual-stack listener")
    }
    worker.deliver(path.encode(501, synAck.sequence &+ 1, 16, 4096, [], []))
    worker.runPass(at: 2)
    guard let promoted = worker.takePromotion(forListener: listener) else {
      return XCTFail("shadow promotion not canonicalized to the primary listener")
    }
    guard let acceptedPath = worker.pump.withConnectionAccess(promoted, { $0.path }) else {
      return XCTFail("accepted connection missing")
    }
    XCTAssertEqual(acceptedPath.remote, [10, 0, 0, 2])
    XCTAssertEqual(worker.surfaceNetAddress(acceptedPath.remote, for: 3), mapped([10, 0, 0, 2]))
  }

  func testIPv6OnlyOptionIsPrebindStateAndControlsAdmission() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 4, family: 1, proto: 1, dualStack: true))
    XCTAssertFalse(worker.ipV6Only(4) ?? true)
    XCTAssertNil(worker.setIpV6Only(4, true))
    XCTAssertTrue(worker.ipV6Only(4) ?? false)
    XCTAssertNil(worker.bindDatagramEndpoint(
      4, process: 7, local: wildcard6, port: 5100, packets: 4, bytes: 8192,
      entitlements: client))
    XCTAssertEqual(worker.setIpV6Only(4, false), .wrongState)
  }


  func testDualStackIcmpErrorMatchesMappedLocalAndPeer() {
    let pump = NetPump(capacity: 4)
    var binding = UdpEndpoint(process: 101, family: .v6, port: 5000, limit: 1)
    binding.local = mapped([10, 0, 0, 1])
    binding.peer = mapped([10, 0, 0, 2])
    binding.peerPort = 6000
    binding.dualStack = true
    pump.addMailbox(UdpMailbox(koid: 1, binding: binding, interface: 5, epoch: 1, packets: 1, bytes: 128)!)
    let error = IcmpError(
      family: .v4, kind: .portUnreachable, originalFamily: .v4, originalProtocol: 17,
      originalSource: [10, 0, 0, 1], originalDestination: [10, 0, 0, 2],
      sourcePort: 5000, destinationPort: 6000)
    XCTAssertEqual(pump.inputIcmpError(error, at: 1), .udpNotified)
    XCTAssertEqual(pump.mailbox(1)?.takeIcmpError(), .portUnreachable)
  }

  func testMappedMulticastBindUsesIPv4LocalityEvidence() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 7, family: 1, proto: 1, dualStack: true))
    XCTAssertNil(worker.bindDatagramEndpoint(
      7, process: 7, local: mapped([239, 0, 0, 1]), port: 5400, packets: 4, bytes: 8192,
      entitlements: NetWorker.networkLocal))
  }


  func testExactMappedUdpBindCannotConnectNativeIPv6Peer() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 8, family: 1, proto: 1, dualStack: true))
    XCTAssertNil(worker.bindDatagramEndpoint(
      8, process: 7, local: mapped([10, 0, 0, 1]), port: 5500, packets: 4, bytes: 8192,
      entitlements: client))
    XCTAssertEqual(
      worker.connectDatagram(
        8,
        peer: [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2],
        peerPort: 6000),
      .invalidTuple)
    XCTAssertNil(
      worker.connectDatagram(8, peer: mapped([10, 0, 0, 2]), peerPort: 6000))
  }

  func testDualStackWildcardOwnsTheIPv4WildcardPort() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 5, family: 1, proto: 1, dualStack: true))
    XCTAssertNil(worker.bindDatagramEndpoint(
      5, process: 7, local: wildcard6, port: 5200, packets: 4, bytes: 8192,
      entitlements: client))
    XCTAssertTrue(worker.createEndpoint(koid: 6, family: 0, proto: 1))
    XCTAssertEqual(
      worker.bindDatagramEndpoint(
        6, process: 7, local: [10, 0, 0, 1], port: 5200, packets: 4, bytes: 8192,
        entitlements: client),
      .addressInUse)

    // Destruction releases the scalar fixed-memory shadow claim exactly once:
    // the same IPv4 tuple becomes available rather than remaining owned by a
    // stale byte-array dictionary entry.
    worker.destroyEndpoint(koid: 5)
    XCTAssertNil(worker.bindDatagramEndpoint(
      6, process: 7, local: [10, 0, 0, 1], port: 5200, packets: 4, bytes: 8192,
      entitlements: client))
  }

  func testDestroyingDualStackListenerReleasesShadowPortAndAssociations() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 9, family: 1, proto: 0, dualStack: true))
    XCTAssertNil(worker.listenEndpoint(
      9, local: wildcard6, port: 5300, backlog: 2, receiveBytes: 4096, entitlements: server))
    XCTAssertTrue(worker.createEndpoint(koid: 10, family: 0, proto: 0))
    XCTAssertEqual(
      worker.listenEndpoint(
        10, local: [10, 0, 0, 1], port: 5300, backlog: 2, receiveBytes: 4096,
        entitlements: server),
      .addressInUse)

    worker.destroyEndpoint(koid: 9)
    XCTAssertNil(worker.listenEndpoint(
      10, local: [10, 0, 0, 1], port: 5300, backlog: 2, receiveBytes: 4096,
      entitlements: server))
  }
}
