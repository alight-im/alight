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
