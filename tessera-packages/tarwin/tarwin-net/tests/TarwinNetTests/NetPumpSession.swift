import XCTest

@testable import TarwinNet

private final class Sink {
  var packets: [NetEgress] = []
  func publish(_ e: NetEgress) -> Bool {
    packets.append(e)
    return true
  }
}

final class NetPumpSessionTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var serverIdsn: UInt64 { mptcpIdsn(serverKey, sha256: TarwinNet.sha256) }

  /// An established multipath-capable connection inside the pump, with
  /// its scheduler installed. Mirrors the wire() tuple direction.
  private func multipathConnection(_ pump: NetPump) -> UInt64? {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    guard let conn = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)
    else { return nil }
    guard let id = pump.add(conn) else { return nil }
    let sink = Sink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    // SYN/ACK with MP_CAPABLE: server key, no checksum.
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
    let armed = pump.withConnectionAccess(id) { conn in conn.installScheduler() }
    XCTAssertEqual(armed, true)
    return id
  }

  private func feedInbound(
    _ pump: NetPump, seq: UInt32, dsn: UInt64, payload: [UInt8], at: UInt64
  ) {
    let dss = DssOption(
      dataAck: nil, dataSequence: dsn, subflowSequence: seq,
      dataLevelLength: UInt16(payload.count), checksum: nil, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(seq, payload, flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(segment, at: at))
  }

  private func sessionOne(_ pump: NetPump, connection id: UInt64) -> UInt64 {
    let session = pump.addSession(
      MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1))
    XCTAssertTrue(pump.attachSubflow(session: session, connection: id, subflow: 1, mss: 1000))
    return session
  }

  func testSessionWriteServicesOntoWireWithDssMapping() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 7, count: 100)[...]))
    let sink = Sink()
    let moved = pump.serviceSession(session, at: 5) { e in sink.publish(e) }
    XCTAssertEqual(moved, 100)
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes) else {
      return XCTFail("nothing on wire")
    }
    XCTAssertEqual(packet.connection, id)
    XCTAssertEqual(Array(segment.payload), [UInt8](repeating: 7, count: 100))
    // the wire proof: DSS mapping rides the segment
    XCTAssertTrue(segment.options.multipath.contains { $0.subtype == 2 })
  }

  func testSessionInputReassemblesIntoSessionReadable() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let payload = [UInt8](repeating: 3, count: 60)
    feedInbound(pump, seq: 71, dsn: serverIdsn, payload: payload, at: 5)
    // input demux drove the pipe: bytes surfaced at session level
    XCTAssertEqual(pump.sessionReadable(session), 60)
    XCTAssertEqual(pump.readSession(session, upTo: 100), payload)
    XCTAssertEqual(pump.sessionReadable(session), 0)
  }

  func testUnboundConnectionInputDoesNotTouchSessions() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    // no attach: feeding data must not crash or misroute — the connection
    // owns its window in the ordinary way
    let payload = [UInt8](repeating: 9, count: 20)
    feedInbound(pump, seq: 71, dsn: serverIdsn, payload: payload, at: 5)
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testDetachStopsService() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.detachSubflow(session: session, connection: id))
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 1, count: 50)[...]))
    let sink = Sink()
    let moved = pump.serviceSession(session, at: 5) { e in sink.publish(e) }
    XCTAssertEqual(moved, 0)
    XCTAssertTrue(sink.packets.isEmpty)
  }

  func testFastcloseSessionEmitsSubtype7OnWire() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let sink = Sink()
    XCTAssertTrue(pump.fastcloseSession(session, at: 5) { e in sink.publish(e) })
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes),
      let opt = segment.options.multipath.first(where: { $0.subtype == 7 }),
      let decoded = MpFastClose.decode(opt.body[...])
    else { return XCTFail("no fastclose on wire") }
    XCTAssertEqual(decoded.receiverKey, serverKey)
    // pipe closed: no more writes
    XCTAssertFalse(pump.writeSession(session, [1][...]))
  }

  func testRemoveSessionUnbindsConnection() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    pump.removeSession(session)
    // feeding data after removal: no pipe input — connection-level truth only
    let payload = [UInt8](repeating: 2, count: 10)
    feedInbound(pump, seq: 71, dsn: serverIdsn, payload: payload, at: 5)
    XCTAssertEqual(pump.readSession(session, upTo: 100), [])
  }
}

// MARK: - passive adoption

final class NetPumpAdoptionTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var serverToken: UInt32 { mptcpToken(serverKey, sha256: TarwinNet.sha256) }

  private func outPath() -> TcpPath {
    TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80, mtu: 1500)!
  }

  private func makeListener() -> TcpListener {
    TcpListener(
      serverEntitled: true, local: [192, 0, 2, 2], port: 0x8144, interface: 7, epoch: 9,
      backlog: 8, receiveBytes: 65536,
      multipathKeys: { self.serverKey },
      multipathJoin: (
        lookup: { token in
          token == self.serverToken ? (localKey: self.serverKey, peerKey: self.clientKey) : nil
        },
        nonce: { 0x1234_5678 },
        addressId: 1
      ))!
  }

  /// SYN seq 500 with an MP_CAPABLE initiator offer.
  private func capableSyn() -> TcpSegment {
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: clientKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .syn, checksum: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    return tcpSegment(wire(500, [], flags: 2, options: options, ack: 0, window: 60000))!
  }

  /// Completing ACK carrying both keys, echoing the negotiated flags.
  private func capableAck(ack: UInt32) -> TcpSegment {
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: clientKey, receiverKey: serverKey,
      dataLevelLength: nil
    ).encode(role: .ack, checksum: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    return tcpSegment(wire(501, [], flags: 16, options: options, ack: ack, window: 60000))!
  }

  func testCapableAcceptAdoptsSessionAutomatically() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    _ = pump.addListener(makeListener())
    let sink = Sink()
    var acceptedId: UInt64?
    _ = pump.inputListening(
      capableSyn(), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { acceptedId = $0 }, publish: { e in sink.publish(e) })
    _ = pump.inputListening(
      capableAck(ack: 78), path: outPath(), interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { acceptedId = $0 }, publish: { e in sink.publish(e) })
    guard let connectionId = acceptedId else { return XCTFail("no accept") }
    // adoption: the connection is bound to a session
    guard let session = pump.sessionFor(connection: connectionId) else {
      return XCTFail("no session adoption")
    }
    // and the session carries data end to end through pump machinery
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 4, count: 80)[...]))
    sink.packets.removeAll()
    let moved = pump.serviceSession(session, at: 300) { e in sink.publish(e) }
    XCTAssertEqual(moved, 80)
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes) else {
      return XCTFail("nothing on wire")
    }
    XCTAssertEqual(Array(segment.payload), [UInt8](repeating: 4, count: 80))
    XCTAssertTrue(segment.options.multipath.contains { $0.subtype == 2 })
  }

  func testPlainAcceptAdoptsNothing() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    _ = pump.addListener(makeListener())
    let sink = Sink()
    var acceptedId: UInt64?
    _ = pump.inputListening(
      tcpSegment(wire(500, [], flags: 2, ack: 0, window: 60000))!, path: outPath(),
      interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { acceptedId = $0 }, publish: { e in sink.publish(e) })
    _ = pump.inputListening(
      tcpSegment(wire(501, [], flags: 16, ack: 78, window: 60000))!, path: outPath(),
      interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { acceptedId = $0 }, publish: { e in sink.publish(e) })
    guard let connectionId = acceptedId else { return XCTFail("no accept") }
    XCTAssertNil(pump.sessionFor(connection: connectionId))
  }
}

// MARK: - pump-level multi-subflow e2e

final class NetPumpJoinAdoptionTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var serverToken: UInt32 { mptcpToken(serverKey, sha256: TarwinNet.sha256) }
  private let clientIp: [UInt8] = [192, 0, 2, 1]
  private let serverIp: [UInt8] = [192, 0, 2, 2]

  /// Full pump-level multi-subflow integration: a real client drives two
  /// subflows through the server pump's listener; both adopts bind one
  /// session and server writes spread across both subflows.
  func testJoinedSubflowAdoptsIntoSameSessionAndSpreadsData() {
    final class Wire {
      var clientToServer: [[UInt8]] = []
      var serverToClient: [[UInt8]] = []
    }
    let wirebox = Wire()
    let pump = NetPump(capacity: 16)
    pump.automaticSessions = true
    let listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9,
      backlog: 8, receiveBytes: 65536,
      multipathKeys: { self.serverKey },
      multipathJoin: (
        lookup: { token in
          token == self.serverToken ? (localKey: self.serverKey, peerKey: self.clientKey) : nil
        },
        nonce: { 0x1234_5678 },
        addressId: 1
      ))!
    _ = pump.addListener(listener)

    // inbound router: wire frames demux into listener or connections
    var accepted: [UInt64] = []
    func serverInput(_ at: UInt64) {
      while !wirebox.clientToServer.isEmpty {
        let frame = wirebox.clientToServer.removeFirst()
        guard let segment = tcpSegment(frame) else { continue }
        let path = TcpPath(
          local: self.serverIp, remote: self.clientIp, localPort: 80,
          remotePort: segment.sourcePort, mtu: 1500)!
        if pump.input(segment, at: at) { continue }
        _ = pump.inputListening(
          segment, path: path, interface: 7, epoch: 9, at: at,
          permit: { _ in true }, initial: { (7000, nil) }, canPromote: { true },
          accept: { accepted.append($0) },
          publish: { e in wirebox.serverToClient.append(e.bytes); return true })
      }
    }
    func clientInput(_ c: inout TcpConnection, _ at: UInt64, port: UInt16) {
      var rest: [[UInt8]] = []
      for frame in wirebox.serverToClient {
        guard let segment = tcpSegment(frame) else { continue }
        if segment.destinationPort == port {
          XCTAssertTrue(c.input(segment, at: at) { _ in true })
        } else {
          rest.append(frame)
        }
      }
      wirebox.serverToClient = rest
    }

    // subflow 1: MP_CAPABLE handshake
    var client1 = TcpConnection(
      path: TcpPath(local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!,
      initialSequence: 1000, receiveBytes: 65536, retries: 3, multipathKey: clientKey)!
    XCTAssertTrue(client1.connect(at: 0) { wirebox.clientToServer.append($0); return true })
    serverInput(1)
    clientInput(&client1, 2, port: 5000)
    _ = client1.pump(at: 3) { wirebox.clientToServer.append($0); return true }
    serverInput(4)
    XCTAssertEqual(accepted.count, 1)
    XCTAssertEqual(client1.state, .established)

    // subflow 2: MP_JOIN
    var clientSession = MpSession(
      role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 99)
    let (joinMachine, _) = clientSession.joinInitiator()
    var client2 = TcpConnection(
      path: TcpPath(local: clientIp, remote: serverIp, localPort: 5001, remotePort: 80, mtu: 1500)!,
      initialSequence: 5000, receiveBytes: 65536, retries: 3, multipathJoin: joinMachine)!
    XCTAssertTrue(client2.connect(at: 5) { wirebox.clientToServer.append($0); return true })
    serverInput(6)
    clientInput(&client2, 7, port: 5001)
    guard case .joined = client2.multipathJoinOutcome else {
      return XCTFail("join did not validate")
    }
    _ = client2.pump(at: 8) { wirebox.clientToServer.append($0); return true }
    serverInput(9)
    XCTAssertEqual(accepted.count, 2)

    // adoption truth: both server connections bind the SAME session
    guard let first = pump.sessionFor(connection: accepted[0]),
      let second = pump.sessionFor(connection: accepted[1])
    else { return XCTFail("adoption missing") }
    XCTAssertEqual(first, second)

    // server writes 1500 bytes: services spread across both subflows
    let payload = (0..<1500).map { UInt8($0 % 233) }
    XCTAssertTrue(pump.writeSession(first, payload[...]))
    var moved1 = 0, moved2 = 0, rounds = 0
    while moved1 + moved2 < 1500, rounds < 60 {
      rounds += 1
      let before = wirebox.serverToClient.count
      let moved = pump.serviceSession(first, at: 100 + UInt64(rounds)) { e in
        wirebox.serverToClient.append(e.bytes)
        return true
      }
      // attribute by destination port of emitted frames
      let newFrames = wirebox.serverToClient.suffix(wirebox.serverToClient.count - before)
      var portBytes: [UInt16: Int] = [:]
      for frame in newFrames {
        if let segment = tcpSegment(frame), !segment.payload.isEmpty {
          portBytes[segment.destinationPort, default: 0] += segment.payload.count
        }
      }
      moved1 += portBytes[5000] ?? 0
      moved2 += portBytes[5001] ?? 0
      // deliver to clients so windows/acks move
      for frame in wirebox.serverToClient {
        guard let segment = tcpSegment(frame) else { continue }
        if segment.destinationPort == 5000 {
          _ = client1.input(segment, at: 100 + UInt64(rounds)) { _ in true }
        } else {
          _ = client2.input(segment, at: 100 + UInt64(rounds)) { _ in true }
        }
      }
      wirebox.serverToClient.removeAll()
      _ = client1.pump(at: 100 + UInt64(rounds)) { wirebox.clientToServer.append($0); return true }
      _ = client2.pump(at: 100 + UInt64(rounds)) { wirebox.clientToServer.append($0); return true }
      serverInput(101 + UInt64(rounds))
      if moved == 0 && rounds > 20 { break }
    }
    XCTAssertEqual(moved1 + moved2, 1500)
    // THE multipath proof at pump level: both subflows carried data
    XCTAssertGreaterThan(moved1, 0)
    XCTAssertGreaterThan(moved2, 0)
  }
}

// MARK: - active adoption

final class NetPumpActiveAdoptionTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd

  func testActiveCapableConnectAdoptsOnEstablishedTransition() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let conn = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)!
    let id = pump.add(conn)!
    let sink = Sink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    // not yet: no negotiation, no adoption
    XCTAssertNil(pump.sessionFor(connection: id))
    // SYN/ACK with MP_CAPABLE completes the negotiation
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
    // adoption fired on the transition: session exists, carries data
    guard let session = pump.sessionFor(connection: id) else {
      return XCTFail("no active adoption")
    }
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 6, count: 40)[...]))
    sink.packets.removeAll()
    let moved = pump.serviceSession(session, at: 5) { e in sink.publish(e) }
    XCTAssertEqual(moved, 40)
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes) else {
      return XCTFail("nothing on wire")
    }
    XCTAssertTrue(segment.options.multipath.contains { $0.subtype == 2 })
  }

  func testPlainConnectAdoptsNothing() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let conn = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3)!
    let id = pump.add(conn)!
    let sink = Sink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let synAck = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertNil(pump.sessionFor(connection: id))
  }
}

// MARK: - auto-service

final class NetPumpAutoServiceTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd

  private func multipathConnection(_ pump: NetPump) -> UInt64? {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    guard let conn = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)
    else { return nil }
    guard let id = pump.add(conn) else { return nil }
    let sink = Sink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    return id
  }

  func testPumpCycleServicesSessionWithoutExplicitCall() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    guard let session = pump.sessionFor(connection: id) else { return XCTFail("no adoption") }
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 8, count: 90)[...]))
    let sink = Sink()
    // no serviceSession call: the connection's own pump cycle moves data
    _ = pump.pump(id, at: 5) { e in sink.publish(e) }
    let dataFrames = sink.packets.filter {
      tcpSegment($0.bytes).map { !$0.payload.isEmpty } ?? false
    }
    XCTAssertFalse(dataFrames.isEmpty)
    if let segment = tcpSegment(dataFrames[0].bytes) {
      XCTAssertEqual(Array(segment.payload), [UInt8](repeating: 8, count: 90))
    }
  }

  func testExpireCycleServicesSession() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    guard let session = pump.sessionFor(connection: id) else { return XCTFail("no adoption") }
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 2, count: 30)[...]))
    let sink = Sink()
    pump.expire(at: 10_000_000_000) { e in sink.publish(e) }
    XCTAssertTrue(sink.packets.contains {
      tcpSegment($0.bytes).map { !$0.payload.isEmpty } ?? false
    })
  }
}

// MARK: - fin lifecycle

final class NetPumpSessionFinTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var serverIdsn: UInt64 { mptcpIdsn(serverKey, sha256: TarwinNet.sha256) }

  private func boundSession(_ pump: NetPump) -> (id: UInt64, session: UInt64)? {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    guard let conn = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)
    else { return nil }
    guard let id = pump.add(conn) else { return nil }
    let sink = Sink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    guard let session = pump.sessionFor(connection: id) else { return nil }
    return (id, session)
  }

  func testFinishSessionEmitsDataFinMappingOnWire() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (id, session) = boundSession(pump) else { return XCTFail("no session") }
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 5, count: 40)[...]))
    XCTAssertTrue(pump.finishSession(session))
    let sink = Sink()
    _ = pump.pump(id, at: 5) { e in sink.publish(e) }
    // some frame carries a DSS mapping whose data-level length exceeds
    // its payload by exactly one — the fin position
    var finSeen = false
    for packet in sink.packets {
      guard let segment = tcpSegment(packet.bytes) else { continue }
      for opt in segment.options.multipath where opt.subtype == 2 {
        if let dss = DssOption.decode(opt.body[...], checksumNegotiated: false),
          let length = dss.dataLevelLength
        {
          if Int(length) == segment.payload.count + 1 { finSeen = true }
        }
      }
    }
    XCTAssertTrue(finSeen)
  }

  func testInboundDataFinCompletesSession() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (_, session) = boundSession(pump) else { return XCTFail("no session") }
    XCTAssertFalse(pump.sessionFinished(session))
    // data then fin: positions 0..10 data, position 10 the fin
    let dssData = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 71,
      dataLevelLength: 10, checksum: nil, dataFin: false)
    var body = dssData.encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let dataSeg = tcpSegment(
      wire(71, [UInt8](repeating: 1, count: 10), flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(dataSeg, at: 5))
    XCTAssertFalse(pump.sessionFinished(session))
    let dssFin = DssOption(
      dataAck: nil, dataSequence: serverIdsn &+ 10, subflowSequence: 81,
      dataLevelLength: 1, checksum: nil, dataFin: true)
    body = dssFin.encode(ack64: false, dsn64: true)
    options = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    // the TCP-level FIN consumes one subflow sequence position
    let finSeg = tcpSegment(
      wire(81, [], flags: 17, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(finSeg, at: 6))
    XCTAssertEqual(pump.sessionReadable(session), 10)
    XCTAssertTrue(pump.sessionFinished(session))
  }
}

// MARK: - address management

final class NetPumpAddressTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd

  private func boundSession(_ pump: NetPump) -> (id: UInt64, session: UInt64)? {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    guard let conn = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)
    else { return nil }
    guard let id = pump.add(conn) else { return nil }
    let sink = Sink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    guard let session = pump.sessionFor(connection: id) else { return nil }
    return (id, session)
  }

  func testAdvertiseAddressEmitsHmacProvenAddAddr() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (_, session) = boundSession(pump) else { return XCTFail("no session") }
    let sink = Sink()
    XCTAssertTrue(
      pump.advertiseAddress(session: session, id: 3, address: [192, 0, 2, 99], port: nil, at: 5) {
        e in sink.publish(e)
      })
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes),
      let opt = segment.options.multipath.first(where: { $0.subtype == 3 }),
      let decoded = MpAddAddr.decode(opt.body[...])
    else { return XCTFail("no ADD_ADDR on wire") }
    XCTAssertEqual(decoded.addressId, 3)
    XCTAssertEqual(decoded.address, [192, 0, 2, 99])
    XCTAssertNil(decoded.port)
    XCTAssertFalse(decoded.echoing)
    // the proof validates exactly as the peer would validate it
    let expect = mpAddAddrHmac(
      ownKey: clientKey, peerKey: serverKey, addressId: 3, address: [192, 0, 2, 99], port: nil,
      sha256: TarwinNet.sha256)
    XCTAssertEqual(decoded.truncatedHmac, expect)
  }

  func testRemoveAddressEmitsIds() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (_, session) = boundSession(pump) else { return XCTFail("no session") }
    let sink = Sink()
    XCTAssertTrue(pump.removeAddress(session: session, ids: [3, 4], at: 5) { e in sink.publish(e) })
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes),
      let opt = segment.options.multipath.first(where: { $0.subtype == 4 }),
      let decoded = MpRemoveAddr.decode(opt.body[...])
    else { return XCTFail("no REMOVE_ADDR on wire") }
    XCTAssertEqual(decoded.addressIds, [3, 4])
  }
}

extension NetPumpAddressTests {
  func testMarkSubflowPriorityEmitsPrioOnThatSubflow() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (_, session) = boundSession(pump) else { return XCTFail("no session") }
    let sink = Sink()
    XCTAssertTrue(
      pump.markSubflowPriority(session: session, subflow: 1, backup: true, at: 5) {
        e in sink.publish(e)
      })
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes),
      let opt = segment.options.multipath.first(where: { $0.subtype == 5 }),
      let decoded = MpPrio.decode(opt.body[...])
    else { return XCTFail("no MP_PRIO on wire") }
    XCTAssertTrue(decoded.backup)
  }
}
