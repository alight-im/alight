import TarwinNetIPv6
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
  private var serverIdsn: UInt64 { mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1 }

  func testWorkerAdoptsEstablishedSessionBeforeEndpointOperations() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (123, nil) })
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144,
      remotePort: 80, mtu: 1500)!
    let connection = worker.pump.add(TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, multipathKey: clientKey)!)!
    XCTAssertTrue(worker.createEndpoint(koid: 42))
    worker.rebindStream(42, connection: connection)
    XCTAssertTrue(worker.pump.connect(connection, at: 0) { _ in true })
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    worker.deliver(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))
    var sessionSeen: UInt64?
    worker.submit(NetWorker.Operation { now in
      if case .stream(_, let session)? = worker.binding(of: 42) { sessionSeen = session }
      XCTAssertEqual(worker.writeStream(42, [1, 2, 3][...], at: now), 3)
      return true
    })
    worker.runPass(at: 1)
    guard let session = sessionSeen else { return XCTFail("endpoint was not rebound") }
    XCTAssertEqual(worker.streamSession(of: 42), session)
    XCTAssertEqual(worker.endpointInfo(of: 42)?.bytesSent, 3)
    guard let first = worker.drainDriver().compactMap({ tcpSegment($0.bytes) })
      .first(where: { !$0.payload.isEmpty })
    else { return XCTFail("no endpoint data") }
    XCTAssertEqual(Array(first.payload), [1, 2, 3])
    XCTAssertTrue(first.options.multipath.contains { $0.subtype == 0 })

    let dss = DssOption(
      dataAck: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 4,
      dataSequence: serverIdsn, subflowSequence: 1, dataLevelLength: 2,
      checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: true)
    options = [30, UInt8(2 + dss.count)] + dss
    while options.count % 4 != 0 { options.append(1) }
    worker.deliver(wire(71, [8, 9], flags: 16, options: options, ack: 1004, window: 60000))
    worker.runPass(at: 3)
    XCTAssertEqual(worker.streamReadable(42), 2)
    XCTAssertEqual(worker.readStream(42, upTo: 10, at: 3), [8, 9])
    XCTAssertEqual(worker.endpointInfo(of: 42)?.bytesReceived, 2)
  }

  /// An established multipath-capable connection inside the pump, with
  /// its scheduler installed. Mirrors the wire() tuple direction.
  private func multipathConnection(
    _ pump: NetPump, checksum: Bool = false, receiveBytes: Int = 65536
  ) -> UInt64? {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    guard let conn = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: receiveBytes, retries: 3,
      multipathKey: clientKey)
    else { return nil }
    guard let id = pump.add(conn) else { return nil }
    let sink = Sink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    // SYN/ACK with MP_CAPABLE and optional checksum negotiation.
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256 | (checksum ? MpCapable.flagChecksum : 0),
      senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
    _ = pump.pump(id, at: 2) { e in sink.publish(e) }
    let confirmation = DssOption(
      dataAck: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1,
      dataSequence: nil, subflowSequence: nil, dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    options = [30, UInt8(2 + confirmation.count)] + confirmation
    while options.count % 4 != 0 { options.append(1) }
    let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(ack, at: 2))
    let armed = pump.withConnectionAccess(id) { conn in conn.installScheduler() }
    XCTAssertEqual(armed, true)
    return id
  }

  private func feedInbound(
    _ pump: NetPump, seq: UInt32, dsn: UInt64, payload: [UInt8], at: UInt64
  ) {
    let dss = DssOption(
      dataAck: nil, dataSequence: dsn, subflowSequence: seq &- 70,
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

  func testSessionReadRetriesReceiveBackpressuredMapping() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, receiveBytes: 64) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertEqual(pump.sessionReceiveBufferLimit(session), 64)
    feedInbound(pump, seq: 71, dsn: serverIdsn, payload: [UInt8](repeating: 3, count: 40), at: 5)
    XCTAssertEqual(pump.sessionReadable(session), 40)
    feedInbound(pump, seq: 111, dsn: serverIdsn &+ 40, payload: [UInt8](repeating: 4, count: 40), at: 6)
    XCTAssertEqual(pump.sessionReadable(session), 40)
    XCTAssertEqual(pump.readSession(session, upTo: 20).count, 20)
    XCTAssertEqual(pump.sessionReadable(session), 60)
    XCTAssertEqual(pump.readSession(session, upTo: 100).count, 60)
  }

  func testSessionWriteServicesOntoWireWithDssMapping() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 7, count: 100)[...]))
    XCTAssertEqual(pump.sessionInfo(session)?.bytesSent, 100)
    XCTAssertEqual(pump.sessionInfo(session)?.subflows, 1)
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

  func testBackpressuredSessionDataArmsRetryWithoutOtherTraffic() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.writeSession(session, [1, 2, 3][...]))
    XCTAssertEqual(pump.serviceSession(session, at: 5) { _ in false }, 0)
    XCTAssertNotNil(pump.nextDeadline())
    pump.expire(at: 6) { _ in false }
    XCTAssertNotNil(pump.nextDeadline())
    let sink = Sink()
    pump.expire(at: 7) { sink.publish($0) }
    let segments = sink.packets.compactMap { tcpSegment($0.bytes) }.filter { !$0.payload.isEmpty }
    XCTAssertEqual(segments.count, 1)
    XCTAssertEqual(segments.first.map { Array($0.payload) }, [1, 2, 3])
  }

  func testAddAddrEchoRetriesAfterEgressBackpressure() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let address: [UInt8] = [203, 0, 113, 9]
    let hmac = mpAddAddrHmac(
      ownKey: serverKey, peerKey: clientKey, addressId: 9, address: address, port: 443,
      sha256: TarwinNet.sha256)
    let body = MpAddAddr(
      echoing: false, addressId: 9, address: address, port: 443, truncatedHmac: hmac)!.encode()
    var options: [UInt8] = [30, UInt8(body.count + 2)] + body
    while options.count % 4 != 0 { options.append(1) }
    guard let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid advertisement") }
    XCTAssertTrue(pump.input(segment, at: 5))
    XCTAssertEqual(pump.nextDeadline(), 5)
    pump.expire(at: 6) { _ in false }
    XCTAssertNotNil(pump.nextDeadline())
    let sink = Sink()
    pump.expire(at: 7) { sink.publish($0) }
    guard let reply = sink.packets.compactMap({ tcpSegment($0.bytes) }).first,
      let option = reply.options.multipath.first(where: { $0.subtype == 3 }),
      let echo = MpAddAddr.decode(option.body)
    else { return XCTFail("missing ADD_ADDR echo") }
    XCTAssertEqual(echo, MpAddAddr(
      echoing: true, addressId: 9, address: address, port: 443, truncatedHmac: [])!)
    XCTAssertEqual(pump.drainSessionControl(session), [
      .addressAdded(id: 9, address: address, port: 443, echo: false)
    ])
    XCTAssertEqual(pump.sessionPeerAdvertisements(session, id: 9), [.init(address: address, port: 443)])
  }

  func testWithdrawnAdvertisementBlocksNewJoinsWithoutClosingSubflow() {
    let pump = NetPump(capacity: 8)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let dss = DssOption(
      dataAck: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1,
      dataSequence: nil, subflowSequence: nil, dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var options: [UInt8] = [30, UInt8(dss.count + 2)] + dss
    while options.count % 4 != 0 { options.append(1) }
    guard let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid DSS") }
    XCTAssertTrue(pump.input(ack, at: 3))
    let address: [UInt8] = [203, 0, 113, 9]
    let hmac = mpAddAddrHmac(
      ownKey: serverKey, peerKey: clientKey, addressId: 9, address: address, port: 443,
      sha256: TarwinNet.sha256)
    let body = MpAddAddr(
      echoing: false, addressId: 9, address: address, port: 443, truncatedHmac: hmac)!.encode()
    options = [30, UInt8(body.count + 2)] + body
    while options.count % 4 != 0 { options.append(1) }
    guard let add = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid ADD_ADDR") }
    XCTAssertTrue(pump.input(add, at: 4))
    let join = TcpPath(
      local: [192, 0, 2, 2], remote: address, localPort: 0x8145, remotePort: 443, mtu: 1500)!
    guard let pendingJoin = pump.joinSubflow(
      session: session, path: join, initialSequence: 2000, receiveBytes: 65536)
    else { return XCTFail("could not create join") }
    let remove = MpRemoveAddr(addressIds: [9])!.encode()
    options = [30, UInt8(remove.count + 2)] + remove
    while options.count % 4 != 0 { options.append(1) }
    guard let withdrawal = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid REMOVE_ADDR") }
    XCTAssertTrue(pump.input(withdrawal, at: 5))
    XCTAssertNil(pump.joinSubflow(session: session, path: join, initialSequence: 3000, receiveBytes: 65536))
    let sink = Sink()
    XCTAssertFalse(pump.connect(pendingJoin, at: 6) { sink.publish($0) })
    XCTAssertTrue(sink.packets.isEmpty)
    XCTAssertEqual(pump.sessionSubflows(session).count, 1)
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertTrue(pump.input(add, at: 7))
    XCTAssertTrue(pump.connect(pendingJoin, at: 8) { sink.publish($0) })
    XCTAssertTrue(sink.packets.contains {
      tcpSegment($0.bytes)?.options.multipath.contains { $0.subtype == 1 } == true
    })
  }

  func testRemoveAddrRetriesAffectedPathProbeAfterBackpressure() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let remove = MpRemoveAddr(addressIds: [0])!.encode()
    var options: [UInt8] = [30, UInt8(remove.count + 2)] + remove
    while options.count % 4 != 0 { options.append(1) }
    guard let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid REMOVE_ADDR") }
    XCTAssertTrue(pump.input(segment, at: 5))
    XCTAssertEqual(pump.nextDeadline(), 5)
    pump.expire(at: 6) { _ in false }
    XCTAssertNotNil(pump.nextDeadline())
    let sink = Sink()
    pump.expire(at: 7) { sink.publish($0) }
    XCTAssertTrue(sink.packets.contains { tcpSegment($0.bytes)?.sequence == 1000 })
    XCTAssertEqual(pump.drainSessionControl(session), [.addressRemoved(ids: [0])])
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertEqual(pump.sessionSubflows(session).count, 1)
  }

  func testRemoveAddrProbeStopsOnlyForValidPeerActivity() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let remove = MpRemoveAddr(addressIds: [0])!.encode()
    var options: [UInt8] = [30, UInt8(remove.count + 2)] + remove
    while options.count % 4 != 0 { options.append(1) }
    guard let withdrawal = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000)),
      let invalid = tcpSegment(wire(71, [], flags: 16, ack: 9000, window: 60000)),
      let valid = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 60000))
    else { return XCTFail("invalid test packet") }
    let sink = Sink()
    XCTAssertTrue(pump.input(withdrawal, at: 5))
    pump.expire(at: 6) { sink.publish($0) }
    guard let firstDeadline = pump.nextDeadline() else { return XCTFail("no probe deadline") }
    XCTAssertTrue(pump.input(invalid, at: 7))
    XCTAssertEqual(pump.nextDeadline(), firstDeadline)
    sink.packets.removeAll()
    pump.expire(at: firstDeadline) { sink.publish($0) }
    XCTAssertEqual(sink.packets.filter { tcpSegment($0.bytes)?.sequence == 1000 }.count, 1)
    guard let secondDeadline = pump.nextDeadline() else { return XCTFail("no second probe deadline") }
    XCTAssertTrue(pump.input(valid, at: firstDeadline))
    sink.packets.removeAll()
    pump.expire(at: secondDeadline) { sink.publish($0) }
    XCTAssertFalse(sink.packets.contains { tcpSegment($0.bytes)?.sequence == 1000 })
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertEqual(pump.sessionSubflows(session).count, 1)
  }

  func testRemoveAddrProbeTimeoutResetsAndDetachesDeadPath() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let remove = MpRemoveAddr(addressIds: [0])!.encode()
    var options: [UInt8] = [30, UInt8(remove.count + 2)] + remove
    while options.count % 4 != 0 { options.append(1) }
    guard let withdrawal = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid REMOVE_ADDR") }
    XCTAssertTrue(pump.input(withdrawal, at: 5))
    let sink = Sink()
    pump.expire(at: 6) { sink.publish($0) }
    guard let firstDeadline = pump.nextDeadline() else { return XCTFail("no probe deadline") }
    sink.packets.removeAll()
    pump.expire(at: firstDeadline) { _ in false }
    XCTAssertEqual(pump.nextDeadline(), firstDeadline)
    pump.expire(at: firstDeadline + 1) { sink.publish($0) }
    XCTAssertEqual(sink.packets.filter { tcpSegment($0.bytes)?.sequence == 1000 }.count, 1)
    guard let secondDeadline = pump.nextDeadline() else { return XCTFail("no second probe deadline") }
    sink.packets.removeAll()
    pump.expire(at: secondDeadline) { sink.publish($0) }
    XCTAssertEqual(sink.packets.filter { tcpSegment($0.bytes)?.sequence == 1000 }.count, 1)
    guard let finalDeadline = pump.nextDeadline() else { return XCTFail("no final probe deadline") }
    sink.packets.removeAll()
    pump.expire(at: finalDeadline) { sink.publish($0) }
    XCTAssertTrue(sink.packets.contains { (tcpSegment($0.bytes)?.flags ?? 0) & 4 != 0 })
    XCTAssertEqual(pump.state(of: id), .reset)
    XCTAssertEqual(pump.sessionSubflows(session).count, 0)
  }

  func testRemoveAddrDeadPathResetRetriesBeforeLocalCleanup() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let remove = MpRemoveAddr(addressIds: [0])!.encode()
    var options: [UInt8] = [30, UInt8(remove.count + 2)] + remove
    while options.count % 4 != 0 { options.append(1) }
    guard let withdrawal = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid REMOVE_ADDR") }
    XCTAssertTrue(pump.input(withdrawal, at: 5))
    let sink = Sink()
    pump.expire(at: 6) { sink.publish($0) }
    guard let firstDeadline = pump.nextDeadline() else { return XCTFail("no probe deadline") }
    pump.expire(at: firstDeadline) { sink.publish($0) }
    guard let secondDeadline = pump.nextDeadline() else { return XCTFail("no second probe deadline") }
    pump.expire(at: secondDeadline) { sink.publish($0) }
    guard let finalDeadline = pump.nextDeadline() else { return XCTFail("no final probe deadline") }
    sink.packets.removeAll()
    pump.expire(at: finalDeadline) { _ in false }
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertEqual(pump.sessionSubflows(session).count, 1)
    XCTAssertNotNil(pump.nextDeadline())
    pump.expire(at: finalDeadline + 1) { sink.publish($0) }
    XCTAssertTrue(sink.packets.contains { (tcpSegment($0.bytes)?.flags ?? 0) & 4 != 0 })
    XCTAssertEqual(pump.state(of: id), .reset)
    XCTAssertEqual(pump.sessionSubflows(session).count, 0)
  }

  func testRemoveAddrValidResponseCancelsPendingDeadPathReset() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let remove = MpRemoveAddr(addressIds: [0])!.encode()
    var options: [UInt8] = [30, UInt8(remove.count + 2)] + remove
    while options.count % 4 != 0 { options.append(1) }
    guard let withdrawal = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000)),
      let valid = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 60000))
    else { return XCTFail("invalid test packet") }
    XCTAssertTrue(pump.input(withdrawal, at: 5))
    let sink = Sink()
    pump.expire(at: 6) { sink.publish($0) }
    guard let firstDeadline = pump.nextDeadline() else { return XCTFail("no probe deadline") }
    pump.expire(at: firstDeadline) { sink.publish($0) }
    guard let secondDeadline = pump.nextDeadline() else { return XCTFail("no second probe deadline") }
    pump.expire(at: secondDeadline) { sink.publish($0) }
    guard let finalDeadline = pump.nextDeadline() else { return XCTFail("no final probe deadline") }
    sink.packets.removeAll()
    pump.expire(at: finalDeadline) { _ in false }
    XCTAssertTrue(pump.input(valid, at: finalDeadline + 1))
    pump.expire(at: finalDeadline + 2) { sink.publish($0) }
    XCTAssertFalse(sink.packets.contains { (tcpSegment($0.bytes)?.flags ?? 0) & 4 != 0 })
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertEqual(pump.sessionSubflows(session).count, 1)
  }

  func testPendingMappingResegmentsAfterWindowNarrows() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.writeSession(session, [1, 2, 3][...]))
    XCTAssertTrue(pump.finishSession(session))
    XCTAssertEqual(pump.serviceSession(session, at: 5) { _ in false }, 0)
    let narrowed = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 1))!
    XCTAssertTrue(pump.input(narrowed, at: 6))
    let sink = Sink()
    XCTAssertEqual(pump.nextDeadline(), 6)
    pump.expire(at: 7) { sink.publish($0) }
    guard let first = sink.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = first.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(option.body, checksumNegotiated: false)
    else { return XCTFail("no shortened mapping") }
    let dsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    XCTAssertEqual(Array(first.payload), [1])
    XCTAssertEqual(mapping.dataSequence, dsn)
    XCTAssertEqual(mapping.dataLevelLength, 1)
    XCTAssertFalse(mapping.dataFin)
    let ack = DssOption(
      dataAck: dsn &+ 1, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var options: [UInt8] = [30, UInt8(2 + ack.count)] + ack
    while options.count % 4 != 0 { options.append(1) }
    let reopened = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1002, window: 60000))!
    XCTAssertTrue(pump.input(reopened, at: 8))
    XCTAssertEqual(pump.serviceSession(session, at: 9) { sink.publish($0) }, 2)
    let segments = sink.packets.compactMap { tcpSegment($0.bytes) }.filter { !$0.payload.isEmpty }
    XCTAssertEqual(segments.map { Array($0.payload) }, [[1], [2, 3]])
    guard let tailOption = segments.last?.options.multipath.first(where: { $0.subtype == 2 }),
      let tail = DssOption.decode(tailOption.body, checksumNegotiated: false)
    else { return XCTFail("no tail mapping") }
    XCTAssertTrue(tail.dataFin)
    XCTAssertEqual(tail.dataSequence, dsn &+ 1)
    XCTAssertEqual(tail.dataLevelLength, 3)
  }

  func testRejectedMappingCanBecomeZeroWindowProbe() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.writeSession(session, [1, 2, 3][...]))
    XCTAssertEqual(pump.serviceSession(session, at: 5) { _ in false }, 0)
    XCTAssertTrue(pump.input(tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 0))!, at: 6))
    XCTAssertEqual(pump.nextDeadline(), 6)
    pump.expire(at: 7) { _ in true }
    guard let deadline = pump.nextDeadline() else { return XCTFail("no persist timer") }
    let sink = Sink()
    pump.expire(at: deadline) { sink.publish($0) }
    guard let probe = sink.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = probe.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(option.body, checksumNegotiated: false)
    else { return XCTFail("no mapped probe") }
    XCTAssertEqual(Array(probe.payload), [1])
    XCTAssertEqual(mapping.dataLevelLength, 1)
  }

  func testRejectedMappingResegmentsAfterMtuDecrease() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let payload = (0..<700).map { UInt8($0 % 251) }
    XCTAssertTrue(pump.writeSession(session, payload[...]))
    XCTAssertEqual(pump.serviceSession(session, at: 5) { _ in false }, 0)
    XCTAssertEqual(pump.withConnectionAccess(id) { $0.reduceMtu(700) } ?? nil, 660)
    let sink = Sink()
    // The first effective-MSS fragment can leave immediately. Nagle keeps
    // the short remainder kernel-owned until that payload is acknowledged;
    // it must not be resegmented into the first mapping or emitted early.
    XCTAssertEqual(pump.serviceSession(session, at: 6) { sink.publish($0) }, 632)
    guard let first = sink.packets.compactMap({ tcpSegment($0.bytes) }).first(where: { !$0.payload.isEmpty })
    else { return XCTFail("no first mapping fragment") }
    XCTAssertTrue(sink.packets.allSatisfy { $0.bytes.count <= 700 })
    XCTAssertEqual(first.payload.count, 632)
    let firstPayload = Array(first.payload)
    func mapping(in segment: TcpSegment) -> DssOption? {
      guard let option = segment.options.multipath.first(where: { $0.subtype == 2 }) else {
        return nil
      }
      return DssOption.decode(option.body, checksumNegotiated: true)
    }
    guard let firstMapping = mapping(in: first) else { return XCTFail("no first DSS mapping") }
    let dsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    // MPTCP acknowledgments must carry DSS evidence; a plain TCP ACK is
    // option-stripping evidence and lawfully starts infinite fallback.
    let ackBody = DssOption(
      dataAck: dsn &+ 632, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var ackOptions: [UInt8] = [30, UInt8(2 + ackBody.count)] + ackBody
    while ackOptions.count % 4 != 0 { ackOptions.append(1) }
    let acked = first.sequence &+ UInt32(first.payload.count)
    XCTAssertTrue(pump.input(
      tcpSegment(wire(71, [], flags: 16, options: ackOptions, ack: acked, window: 60000))!, at: 7))
    sink.packets.removeAll()
    XCTAssertEqual(pump.serviceSession(session, at: 8) { sink.publish($0) }, 68)
    guard let tail = sink.packets.compactMap({ tcpSegment($0.bytes) }).first(where: { !$0.payload.isEmpty }),
      let tailMapping = mapping(in: tail)
    else { return XCTFail("no tail mapping fragment") }
    XCTAssertTrue(sink.packets.allSatisfy { $0.bytes.count <= 700 })
    XCTAssertEqual(tail.payload.count, 68)
    XCTAssertEqual(firstPayload + Array(tail.payload), payload)
    XCTAssertEqual([firstMapping.dataLevelLength, tailMapping.dataLevelLength], [632, 68])
    XCTAssertEqual([firstMapping.dataSequence, tailMapping.dataSequence], [dsn, dsn &+ 632])
    for (segment, mapping) in [(first, firstMapping), (tail, tailMapping)] {
      guard let sequence = mapping.dataSequence, let subflow = mapping.subflowSequence,
        let length = mapping.dataLevelLength
      else { return XCTFail("incomplete mapping") }
      XCTAssertEqual(mapping.checksum, mpDssChecksum(
        dsn: sequence, subflowSequence: subflow, dataLevelLength: length,
        payload: Array(segment.payload)))
    }
  }

  func testPublishedMappingResegmentsAfterMtuDecrease() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let payload = (0..<700).map { UInt8($0 % 251) }
    XCTAssertTrue(pump.writeSession(session, payload[...]))
    let sink = Sink()
    XCTAssertEqual(pump.serviceSession(session, at: 5) { sink.publish($0) }, payload.count)
    XCTAssertEqual(pump.withConnectionAccess(id) { $0.reduceMtu(700) } ?? nil, 660)
    guard let firstDeadline = pump.nextDeadline() else { return XCTFail("no retransmit timer") }
    sink.packets.removeAll()
    pump.expire(at: firstDeadline) { sink.publish($0) }
    guard let first = sink.packets.compactMap({ tcpSegment($0.bytes) }).first(where: { !$0.payload.isEmpty }),
      let option = first.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(option.body, checksumNegotiated: true),
      let dsn = mapping.dataSequence, let subflow = mapping.subflowSequence,
      let length = mapping.dataLevelLength
    else { return XCTFail("no retransmitted mapping") }
    XCTAssertLessThan(first.payload.count, payload.count)
    XCTAssertEqual(length, UInt16(payload.count))
    XCTAssertEqual(mapping.checksum, mpDssChecksum(
      dsn: dsn, subflowSequence: subflow, dataLevelLength: length, payload: payload))

    let firstEnd = first.sequence &+ UInt32(first.payload.count)
    XCTAssertTrue(pump.input(tcpSegment(wire(71, [], flags: 16, ack: firstEnd, window: 60000))!, at: firstDeadline + 1))
    guard let secondDeadline = pump.nextDeadline() else { return XCTFail("no second retransmit timer") }
    sink.packets.removeAll()
    pump.expire(at: secondDeadline) { sink.publish($0) }
    let rest = sink.packets.compactMap { tcpSegment($0.bytes) }.filter { !$0.payload.isEmpty }
    XCTAssertEqual(rest.count, 1)
    XCTAssertEqual(Array(rest[0].payload), Array(payload.dropFirst(first.payload.count)))
  }

  func testPublishedMappingProbeKeepsFullMappingChecksum() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let payload: [UInt8] = [1, 2, 3]
    XCTAssertTrue(pump.writeSession(session, payload[...]))
    let sink = Sink()
    XCTAssertEqual(pump.serviceSession(session, at: 5) { sink.publish($0) }, payload.count)
    sink.packets.removeAll()
    let closed = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 0))!
    XCTAssertTrue(pump.input(closed, at: 6))
    guard let deadline = pump.nextDeadline() else { return XCTFail("no persist timer") }
    pump.expire(at: deadline) { sink.publish($0) }
    guard let probe = sink.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = probe.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(option.body, checksumNegotiated: true),
      let dsn = mapping.dataSequence, let subflow = mapping.subflowSequence,
      let length = mapping.dataLevelLength
    else { return XCTFail("no mapped probe") }
    XCTAssertEqual(Array(probe.payload), [1])
    XCTAssertEqual(length, UInt16(payload.count))
    XCTAssertEqual(mapping.checksum, mpDssChecksum(
      dsn: dsn, subflowSequence: subflow, dataLevelLength: length, payload: payload))
  }

  func testSessionZeroWindowProbeMapsOneByteAndResumes() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let closed = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 0))!
    XCTAssertTrue(pump.input(closed, at: 5))
    XCTAssertTrue(pump.writeSession(session, [1, 2, 3][...]))
    let sink = Sink()
    XCTAssertEqual(pump.serviceSession(session, at: 6) { sink.publish($0) }, 1)
    XCTAssertTrue(sink.packets.isEmpty)
    guard let deadline = pump.nextDeadline() else { return XCTFail("no persist timer") }
    pump.expire(at: deadline) { sink.publish($0) }
    guard let probe = sink.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = probe.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(option.body, checksumNegotiated: false)
    else { return XCTFail("no mapped probe") }
    XCTAssertEqual(Array(probe.payload), [1])
    XCTAssertEqual(mapping.dataSequence, mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1)
    XCTAssertEqual(mapping.dataLevelLength, 1)
    guard let retry = pump.nextDeadline() else { return XCTFail("no next persist timer") }
    sink.packets.removeAll()
    pump.expire(at: retry) { sink.publish($0) }
    let repeated = sink.packets.compactMap { tcpSegment($0.bytes) }
      .filter { !$0.payload.isEmpty }.map { Array($0.payload) }
    XCTAssertEqual(repeated, [[1]])
    // Reopening the window does not acknowledge the probe. Nagle therefore
    // permits only the probe retransmission; the unsent tail remains held
    // behind unacknowledged payload rather than becoming a small segment.
    let reopened = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(reopened, at: retry + 1))
    sink.packets.removeAll()
    pump.expire(at: retry + 2) { sink.publish($0) }
    let inhibited = sink.packets.compactMap { tcpSegment($0.bytes) }
      .filter { !$0.payload.isEmpty }.map { Array($0.payload) }
    XCTAssertEqual(inhibited, [[1]])
    let dataAck = DssOption(
      dataAck: (mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1) &+ 1,
      dataSequence: nil, subflowSequence: nil, dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var acknowledgedOptions: [UInt8] = [30, UInt8(2 + dataAck.count)] + dataAck
    while acknowledgedOptions.count % 4 != 0 { acknowledgedOptions.append(1) }
    let acknowledged = tcpSegment(
      wire(71, [], flags: 16, options: acknowledgedOptions, ack: 1002, window: 60000))!
    XCTAssertTrue(pump.input(acknowledged, at: retry + 3))
    sink.packets.removeAll()
    pump.expire(at: retry + 4) { sink.publish($0) }
    let payloads = sink.packets.compactMap { tcpSegment($0.bytes) }
      .filter { !$0.payload.isEmpty }.map { Array($0.payload) }
    XCTAssertEqual(payloads, [[2, 3]])
  }

  func testSessionInputReassemblesIntoSessionReadable() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let payload = [UInt8](repeating: 3, count: 60)
    feedInbound(pump, seq: 71, dsn: serverIdsn, payload: payload, at: 5)
    // input demux drove the pipe: bytes surfaced at session level
    XCTAssertEqual(pump.sessionReadable(session), 60)
    XCTAssertEqual(pump.sessionInfo(session)?.bytesReceived, 0)
    XCTAssertEqual(pump.readSession(session, upTo: 100), payload)
    XCTAssertEqual(pump.sessionInfo(session)?.bytesReceived, 60)
    XCTAssertEqual(pump.sessionReadable(session), 0)
  }

  func testChecksumFailureResetPrecedesOrdinaryPumpOutput() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else {
      return XCTFail("no connection")
    }
    let session = sessionOne(pump, connection: id)
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8145,
      remotePort: 80, mtu: 1500)!
    guard let other = TcpConnection(
      path: path, initialSequence: 2000, receiveBytes: 65536, retries: 3),
      let otherId = pump.add(other)
    else { return XCTFail("no second subflow") }
    XCTAssertTrue(pump.attachSubflow(session: session, connection: otherId, subflow: 2, mss: 1000))
    let payload: [UInt8] = [1, 2, 3]
    let sum = mpDssChecksum(
      dsn: serverIdsn, subflowSequence: 1, dataLevelLength: 3, payload: payload) ^ 0xffff
    let body = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 3, checksum: sum, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let packet = tcpSegment(
      wire(71, payload, flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(packet, at: 5))
    var attempted: [TcpSegment] = []
    XCTAssertFalse(pump.pump(id, at: 6) { egress in
      if let segment = tcpSegment(egress.bytes) { attempted.append(segment) }
      return false
    })
    XCTAssertEqual(attempted.count, 1)
    XCTAssertTrue(attempted[0].flags & 4 != 0)
    XCTAssertTrue(attempted[0].options.multipath.contains { $0.subtype == 6 })
    XCTAssertEqual(pump.state(of: id), .established)
    let sink = Sink()
    XCTAssertTrue(pump.pump(id, at: 7) { e in sink.publish(e) })
    XCTAssertEqual(sink.packets.count, 1)
    guard let emitted = sink.packets.first.flatMap({ tcpSegment($0.bytes) }) else {
      return XCTFail("reset not emitted")
    }
    XCTAssertTrue(emitted.flags & 4 != 0)
    XCTAssertTrue(emitted.options.multipath.contains { $0.subtype == 6 })
    XCTAssertEqual(pump.state(of: id), .reset)
    XCTAssertEqual(pump.sessionConnections(session), [otherId])
    XCTAssertEqual(pump.sessionInfo(session)?.subflows, 1)
    XCTAssertNil(pump.sessionFor(connection: id))
  }

  func testSingleSubflowMpFailAckPrecedesOrdinaryPumpOutput() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else {
      return XCTFail("no connection")
    }
    let session = sessionOne(pump, connection: id)
    let payload: [UInt8] = [1, 2, 3]
    let sum = mpDssChecksum(
      dsn: serverIdsn, subflowSequence: 1, dataLevelLength: 3, payload: payload) ^ 0xffff
    let body = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 3, checksum: sum, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, payload, flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(segment, at: 5))
    XCTAssertEqual(pump.sessionReadable(session), 0)
    XCTAssertFalse(pump.pump(id, at: 6) { _ in false })
    let sink = Sink()
    XCTAssertTrue(pump.pump(id, at: 7) { sink.publish($0) })
    guard let packet = sink.packets.first, let reply = tcpSegment(packet.bytes),
      let option = reply.options.multipath.first(where: { $0.subtype == 6 }),
      let failure = MpFail.decode(option.body[...])
    else { return XCTFail("missing MP_FAIL ACK") }
    XCTAssertEqual(reply.flags & 0x14, 0x10)
    XCTAssertEqual(failure.dataSequence, serverIdsn)
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testSingleSubflowMpFailRetransmissionArmsPumpDeadline() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else {
      return XCTFail("no connection")
    }
    _ = sessionOne(pump, connection: id)
    let payload: [UInt8] = [1, 2, 3]
    let sum = mpDssChecksum(
      dsn: serverIdsn, subflowSequence: 1, dataLevelLength: 3, payload: payload) ^ 0xffff
    let body = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 3, checksum: sum, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, payload, flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(segment, at: 5))
    let sink = Sink()
    XCTAssertTrue(pump.pump(id, at: 7) { sink.publish($0) })
    XCTAssertEqual(sink.packets.compactMap({ tcpSegment($0.bytes) }).filter {
      $0.options.multipath.contains { $0.subtype == 6 }
    }.count, 1)

    _ = pump.pump(id, at: 1_000_000_006) { sink.publish($0) }
    XCTAssertEqual(sink.packets.compactMap({ tcpSegment($0.bytes) }).filter {
      $0.options.multipath.contains { $0.subtype == 6 }
    }.count, 1)
    _ = pump.pump(id, at: 1_000_000_007) { sink.publish($0) }
    XCTAssertEqual(sink.packets.compactMap({ tcpSegment($0.bytes) }).filter {
      $0.options.multipath.contains { $0.subtype == 6 }
    }.count, 2)
  }

  func testChecksumFormatResetPrecedesOrdinaryPumpOutput() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else {
      return XCTFail("no connection")
    }
    let session = sessionOne(pump, connection: id)
    let body = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 3, checksum: nil, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, [1, 2, 3], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(segment, at: 5))
    XCTAssertEqual(pump.sessionReadable(session), 0)
    XCTAssertFalse(pump.pump(id, at: 6) { _ in false })
    XCTAssertEqual(pump.state(of: id), .established)
    let sink = Sink()
    XCTAssertTrue(pump.pump(id, at: 7) { sink.publish($0) })
    guard let packet = sink.packets.first, let reset = tcpSegment(packet.bytes),
      let option = reset.options.multipath.first(where: { $0.subtype == 8 }),
      let reason = MpTcpRst.decode(option.body)
    else { return XCTFail("missing MP_TCPRST") }
    XCTAssertEqual(reset.flags & 4, 4)
    XCTAssertEqual(reason.reason, 1)
    XCTAssertEqual(pump.state(of: id), .reset)
    XCTAssertNil(pump.sessionFor(connection: id))
  }

  func testJoinedSubflowStrippingResetPrecedesOrdinaryOutput() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = pump.addSession(
      MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1))
    XCTAssertTrue(pump.attachSubflow(session: session, connection: id, subflow: 2, mss: 1000))
    XCTAssertTrue(pump.writeSession(session, [UInt8](repeating: 7, count: 100)[...]))
    XCTAssertEqual(pump.serviceSession(session, at: 3) { _ in true }, 100)
    let stripped = tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!
    XCTAssertTrue(pump.input(stripped, at: 5))
    var attempts: [[UInt8]] = []
    XCTAssertFalse(pump.pump(id, at: 6) {
      attempts.append($0.bytes)
      return false
    })
    XCTAssertEqual(attempts.count, 1)
    let attempted = tcpSegment(attempts[0])!
    XCTAssertTrue(attempted.flags & 4 != 0)
    XCTAssertTrue(attempted.options.multipath.contains { $0.subtype == 8 })
    XCTAssertEqual(pump.sessionConnections(session), [id])
    let sink = Sink()
    XCTAssertTrue(pump.pump(id, at: 7) { sink.publish($0) })
    XCTAssertEqual(pump.state(of: id), .reset)
    XCTAssertTrue(pump.sessionConnections(session).isEmpty)
  }

  func testRemovingConnectionDetachesSessionSubflow() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    pump.remove(id)
    XCTAssertEqual(pump.sessionInfo(session)?.subflows, 0)
    XCTAssertTrue(pump.sessionConnections(session).isEmpty)
    XCTAssertNil(pump.sessionFor(connection: id))
  }

  func testDuplicateSubflowIdDoesNotReplaceExistingBinding() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8145,
      remotePort: 80, mtu: 1500)!
    guard let other = TcpConnection(
      path: path, initialSequence: 2000, receiveBytes: 65536, retries: 3),
      let otherId = pump.add(other)
    else { return XCTFail("no second connection") }
    XCTAssertFalse(pump.attachSubflow(session: session, connection: otherId, subflow: 1, mss: 1000))
    XCTAssertEqual(pump.sessionConnections(session), [id])
    XCTAssertNil(pump.sessionFor(connection: otherId))
    XCTAssertTrue(pump.attachSubflow(session: session, connection: otherId, subflow: 2, mss: 1000))
    XCTAssertEqual(pump.sessionInfo(session)?.subflows, 2)
  }

  func testEndpointStaysConnectedWhenInitialSubflowResets() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (1, nil) })
    let pump = worker.pump
    pump.automaticSessions = false
    guard let initial = multipathConnection(pump) else { return XCTFail("no initial subflow") }
    let session = sessionOne(pump, connection: initial)
    let local: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [2]
    let remote: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [1]
    let path = TcpPath(local: local, remote: remote, localPort: 0x8144, remotePort: 80, mtu: 1500)!
    guard var survivor = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)
    else { return XCTFail("no survivor") }
    XCTAssertTrue(survivor.connect(at: 0) { _ in true })
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey,
      receiverKey: nil, dataLevelLength: nil).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(
      wire(70, [], flags: 18, options: options, v6: true, ack: 1001, window: 60000))!
    XCTAssertTrue(survivor.input(synAck, at: 1) { _ in true })
    _ = survivor.pump(at: 2) { _ in true }
    XCTAssertTrue(survivor.installScheduler())
    guard let survivorId = pump.add(consume survivor) else { return XCTFail("no table slot") }
    XCTAssertTrue(pump.attachSubflow(session: session, connection: survivorId, subflow: 2, mss: 1000))
    XCTAssertTrue(worker.createEndpoint(koid: 42))
    worker.rebind(42, to: .stream(connection: initial, session: session))
    XCTAssertEqual(worker.writeStream(42, [1, 2, 3][...], at: 3), 3)
    let reset = tcpSegment(wire(71, [], flags: 4))!
    XCTAssertTrue(pump.input(reset, at: 4))
    XCTAssertEqual(worker.streamState(42), .established)
    XCTAssertEqual(worker.endpointSignals(42) & 6, 2)
    XCTAssertEqual(worker.endpointInfo(of: 42)?.state, .established)
    XCTAssertEqual(worker.endpointInfo(of: 42)?.subflows, 1)
    XCTAssertEqual(worker.endpointInfo(of: 42)?.bytesSent, 3)
    XCTAssertEqual(worker.endpointInfo(42)?[8], 4)
    pump.remove(initial)
    XCTAssertEqual(worker.endpointInfo(of: 42)?.bytesSent, 3)
    XCTAssertEqual(worker.endpointInfo(of: 42)?.state, .established)
    pump.remove(survivorId)
    XCTAssertEqual(worker.streamState(42), .reset)
    XCTAssertEqual(worker.endpointSignals(42) & 4, 4)
  }

  func testEndpointEofFollowsDataFinNotSubflowFin() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (1, nil) })
    worker.pump.automaticSessions = false
    guard let id = multipathConnection(worker.pump) else { return XCTFail("no connection") }
    let session = sessionOne(worker.pump, connection: id)
    XCTAssertTrue(worker.createEndpoint(koid: 42))
    worker.rebind(42, to: .stream(connection: id, session: session))
    let fin = tcpSegment(wire(71, [], flags: 17, ack: 1001, window: 60000))!
    XCTAssertTrue(worker.pump.input(fin, at: 3))
    XCTAssertEqual(worker.pump.state(of: id), .closeWait)
    XCTAssertEqual(worker.streamState(42), .established)
    XCTAssertEqual(worker.endpointSignals(42) & 1, 0)

    let body = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 0,
      dataLevelLength: 1, checksum: nil, dataFin: true
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let dataFin = tcpSegment(
      wire(72, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(worker.pump.input(dataFin, at: 4))
    XCTAssertEqual(worker.streamState(42), .closeWait)
    XCTAssertEqual(worker.endpointSignals(42) & 1, 1)
  }

  func testStandaloneDataFinChecksumsZeroSubflowSequence() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.finishSession(session))
    let sink = Sink()
    _ = pump.serviceSession(session, at: 5) { sink.publish($0) }
    guard let segment = sink.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = segment.options.multipath.first(where: { $0.subtype == 2 }),
      let fin = DssOption.decode(option.body, checksumNegotiated: true),
      let dsn = fin.dataSequence
    else { return XCTFail("no DATA_FIN") }
    XCTAssertTrue(segment.payload.isEmpty)
    XCTAssertTrue(fin.dataFin)
    XCTAssertEqual(fin.subflowSequence, 0)
    XCTAssertEqual(fin.dataLevelLength, 1)
    XCTAssertEqual(fin.checksum, mpDssChecksum(
      dsn: dsn, subflowSequence: 0, dataLevelLength: 1, payload: []))
  }

  func testIncomingStandaloneDataFinRequiresZeroSubflowSequence() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump, checksum: true) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    func finSegment(ssn: UInt32) -> TcpSegment? {
      let checksum = mpDssChecksum(dsn: serverIdsn, subflowSequence: ssn, dataLevelLength: 1, payload: [])
      let body = DssOption(
        dataAck: nil, dataSequence: serverIdsn, subflowSequence: ssn,
        dataLevelLength: 1, checksum: checksum, dataFin: true
      ).encode(ack64: false, dsn64: true)
      var options = [UInt8(30), UInt8(body.count + 2)] + body
      while options.count % 4 != 0 { options.append(1) }
      return tcpSegment(wire(71, [], flags: 17, options: options, ack: 1001, window: 60000))
    }
    guard let invalid = finSegment(ssn: 1), let valid = finSegment(ssn: 0)
    else { return XCTFail("invalid test packet") }
    XCTAssertTrue(pump.input(invalid, at: 5))
    XCTAssertFalse(pump.sessionFinished(session))
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertTrue(pump.input(valid, at: 6))
    XCTAssertTrue(pump.sessionFinished(session))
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
    XCTAssertTrue(segment.flags & 4 != 0)
    // pipe closed: no more writes
    XCTAssertFalse(pump.writeSession(session, [1][...]))
    XCTAssertEqual(pump.state(of: id), .reset)
    XCTAssertEqual(pump.sessionInfo(session)?.subflows, 0)
  }

  func testOutboundFastcloseRetainsBackpressuredReset() {
    let pump = NetPump(capacity: 4)
    guard let id = multipathConnection(pump) else { return XCTFail("no connection") }
    let session = sessionOne(pump, connection: id)
    XCTAssertTrue(pump.fastcloseSession(session, at: 5) { _ in false })
    XCTAssertTrue(pump.sessionFastClosed(session))
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertNotNil(pump.nextDeadline())
    let sink = Sink()
    pump.expire(at: 6) { sink.publish($0) }
    guard let packet = sink.packets.first, let segment = tcpSegment(packet.bytes),
      let option = segment.options.multipath.first(where: { $0.subtype == 7 }),
      let decoded = MpFastClose.decode(option.body[...])
    else { return XCTFail("missing retried MP_FASTCLOSE") }
    XCTAssertTrue(segment.flags & 4 != 0)
    XCTAssertEqual(decoded.receiverKey, serverKey)
    XCTAssertEqual(pump.state(of: id), .reset)
    XCTAssertEqual(pump.sessionInfo(session)?.subflows, 0)
  }

  func testReceivedFastcloseTerminatesEndpointAndRetriesReset() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (1, nil) })
    worker.pump.automaticSessions = false
    guard let id = multipathConnection(worker.pump) else { return XCTFail("no connection") }
    let session = sessionOne(worker.pump, connection: id)
    XCTAssertTrue(worker.createEndpoint(koid: 42))
    worker.rebind(42, to: .stream(connection: id, session: session))
    let body = MpFastClose(receiverKey: clientKey).encode()
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(worker.pump.input(segment, at: 5))
    XCTAssertEqual(worker.streamState(42), .reset)
    XCTAssertEqual(worker.endpointSignals(42) & 6, 4)
    XCTAssertEqual(worker.endpointInfo(42)?[8], 5)
    XCTAssertEqual(worker.writeStream(42, [1][...], at: 5), 0)
    var attempts: [[UInt8]] = []
    XCTAssertFalse(worker.pump.pump(id, at: 6) {
      attempts.append($0.bytes)
      return false
    })
    XCTAssertEqual(attempts.count, 1)
    XCTAssertTrue(tcpSegment(attempts[0])!.flags & 4 != 0)
    XCTAssertEqual(worker.pump.state(of: id), .established)
    let sink = Sink()
    XCTAssertTrue(worker.pump.pump(id, at: 7) { sink.publish($0) })
    XCTAssertEqual(worker.pump.state(of: id), .reset)
    XCTAssertEqual(worker.pump.sessionInfo(session)?.subflows, 0)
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

  func testSessionCapacityRefusesAndRemovalReusesGeometry() {
    let pump = NetPump(capacity: 1, sessionCapacity: 1)
    let first = pump.tryAddSession(
      MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1))
    XCTAssertNotNil(first)
    XCTAssertNil(
      pump.tryAddSession(
        MpSession(role: .initiator, localKey: clientKey &+ 1, peerKey: serverKey, entropy: 2)))
    pump.removeSession(first!)
    XCTAssertNotNil(
      pump.tryAddSession(
        MpSession(role: .initiator, localKey: clientKey &+ 2, peerKey: serverKey, entropy: 3)))
  }

  func testTokenLookupRejectsAmbiguousOrDeadSessions() {
    let pump = NetPump(capacity: 4)
    let one = pump.addSession(MpSession(
      role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 1))
    let two = pump.addSession(MpSession(
      role: .responder, localKey: serverKey, peerKey: clientKey &+ 1, entropy: 2))
    let path1 = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1],
      localPort: 80, remotePort: 5000, mtu: 1500)!
    let path2 = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1],
      localPort: 80, remotePort: 5001, mtu: 1500)!
    let c1 = pump.add(TcpConnection(path: path1, initialSequence: 100, receiveBytes: 4096)!)!
    let c2 = pump.add(TcpConnection(path: path2, initialSequence: 200, receiveBytes: 4096)!)!
    XCTAssertTrue(pump.attachSubflow(session: one, connection: c1, subflow: 1, mss: 1000))
    let token = mptcpToken(serverKey, sha256: TarwinNet.sha256)
    XCTAssertEqual(pump.sessionKeys(forToken: token)?.peerKey, clientKey)
    XCTAssertTrue(pump.attachSubflow(session: two, connection: c2, subflow: 1, mss: 1000))
    XCTAssertNil(pump.sessionKeys(forToken: token))
    XCTAssertTrue(pump.detachSubflow(session: two, connection: c2))
    XCTAssertEqual(pump.sessionKeys(forToken: token)?.peerKey, clientKey)
    XCTAssertTrue(pump.attachSubflow(session: two, connection: c2, subflow: 1, mss: 1000))
    XCTAssertNil(pump.sessionKeys(forToken: token))
    pump.removeSession(one)
    XCTAssertEqual(pump.sessionKeys(forToken: token)?.peerKey, clientKey &+ 1)
    pump.removeSession(two)
    XCTAssertNil(pump.sessionKeys(forToken: token))
  }

  func testWorkerJoinRepliesUseSessionAddressIdsAndUniqueNonces() {
    let worker = NetWorker(capacity: 8, interface: 7, epoch: 9, entropy: { (77, nil) })
    let firstAddress: [UInt8] = [192, 0, 2, 2]
    let secondAddress: [UInt8] = [192, 0, 2, 3]
    let remote: [UInt8] = [192, 0, 2, 1]
    for (koid, address) in [(UInt64(1), firstAddress), (UInt64(2), secondAddress)] {
      XCTAssertTrue(worker.createEndpoint(koid: koid))
      XCTAssertNil(worker.listenEndpoint(
        koid, local: address, port: 80, backlog: 8, receiveBytes: 4096,
        entitlements: NetWorker.networkServer))
    }
    let initialPath = TcpPath(
      local: firstAddress, remote: remote, localPort: 80, remotePort: 5000, mtu: 1500)!
    let connection = worker.pump.add(
      TcpConnection(path: initialPath, initialSequence: 100, receiveBytes: 4096)!)!
    let session = worker.pump.addSession(MpSession(
      role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 42))
    XCTAssertTrue(worker.pump.attachSubflow(
      session: session, connection: connection, subflow: 1, mss: 1000))
    let token = mptcpToken(serverKey, sha256: TarwinNet.sha256)
    var nonces: Set<UInt32> = []
    for (index, address) in [firstAddress, secondAddress, secondAddress].enumerated() {
      let sourcePort = UInt16(5100 + index)
      let clientPath = TcpPath(
        local: remote, remote: address, localPort: sourcePort, remotePort: 80, mtu: 1500)!
      let serverPath = TcpPath(
        local: address, remote: remote, localPort: 80, remotePort: sourcePort, mtu: 1500)!
      let body = MpJoin(
        backup: false, addressId: 0, receiverToken: token, senderNonce: UInt32(index + 1),
        truncatedHmac: [])!.encode(role: .syn)
      var options = [UInt8(30), UInt8(body.count + 2)] + body
      while options.count % 4 != 0 { options.append(1) }
      guard let syn = tcpSegment(clientPath.encode(100, 0, 2, 4096, options, []))
      else { return XCTFail("invalid SYN") }
      let sink = Sink()
      XCTAssertTrue(worker.pump.inputListening(
        syn, path: serverPath, interface: 7, epoch: 9, at: UInt64(index + 1),
        permit: { _ in true }, initial: { (200, nil) }, canPromote: { true },
        accept: { _, _ in XCTFail("unexpected accept") }, publish: { sink.publish($0) }))
      guard let reply = sink.packets.first.flatMap({ tcpSegment($0.bytes) }),
        let option = reply.options.multipath.first(where: { $0.subtype == 1 }),
        let join = MpJoin.decode(option.body), let nonce = join.senderNonce
      else { return XCTFail("missing MP_JOIN SYN/ACK") }
      XCTAssertEqual(join.addressId, index == 0 ? 0 : 1)
      XCTAssertTrue(nonces.insert(nonce).inserted)
    }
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
  private func capableSyn(checksum: Bool = false, prohibitSourceJoins: Bool = false) -> TcpSegment {
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256 | (checksum ? MpCapable.flagChecksum : 0)
        | (prohibitSourceJoins ? MpCapable.flagNoSubflowsToSource : 0),
      senderKey: clientKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .syn, checksum: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    return tcpSegment(wire(500, [], flags: 2, options: options, ack: 0, window: 60000))!
  }

  /// Completing ACK carrying both keys, echoing the negotiated flags.
  private func capableAck(ack: UInt32, prohibitSourceJoins: Bool = false) -> TcpSegment {
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256
        | (prohibitSourceJoins ? MpCapable.flagNoSubflowsToSource : 0),
      senderKey: clientKey, receiverKey: serverKey,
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
      accept: { first, _ in acceptedId = first }, publish: { e in sink.publish(e) })
    _ = pump.inputListening(
      capableAck(ack: 78), path: outPath(), interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in acceptedId = first }, publish: { e in sink.publish(e) })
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

  func testPassiveSessionHonorsPeerSourceJoinRestriction() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    _ = pump.addListener(makeListener())
    var accepted: UInt64?
    XCTAssertTrue(pump.inputListening(
      capableSyn(prohibitSourceJoins: true), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted = first }, publish: { _ in true }))
    XCTAssertTrue(pump.inputListening(
      capableAck(ack: 78, prohibitSourceJoins: true), path: outPath(), interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted = first }, publish: { _ in true }))
    guard let connection = accepted, let session = pump.sessionFor(connection: connection)
    else { return XCTFail("no session") }
    let dss = DssOption(
      dataAck: mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1,
      dataSequence: nil, subflowSequence: nil, dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var options: [UInt8] = [30, UInt8(2 + dss.count)] + dss
    while options.count % 4 != 0 { options.append(1) }
    guard let ack = tcpSegment(wire(501, [], flags: 16, options: options, ack: 78, window: 60000))
    else { return XCTFail("invalid DSS") }
    XCTAssertTrue(pump.input(ack, at: 300))
    let path = outPath()
    let prohibited = TcpPath(
      local: path.local, remote: path.remote, localPort: 0x8145, remotePort: path.remotePort, mtu: 1500)!
    let alternative = TcpPath(
      local: path.local, remote: [192, 0, 2, 3], localPort: 0x8146, remotePort: path.remotePort, mtu: 1500)!
    XCTAssertNil(pump.joinSubflow(session: session, path: prohibited, initialSequence: 2000, receiveBytes: 65536))
    XCTAssertNotNil(pump.joinSubflow(session: session, path: alternative, initialSequence: 3000, receiveBytes: 65536))
  }

  func testCapableFirstDataTransfersToAdoptedSession() {
    for checksum in [false, true] {
      let pump = NetPump(capacity: 8)
      pump.automaticSessions = true
      _ = pump.addListener(makeListener())
      let sink = Sink()
      var accepted: UInt64?
      XCTAssertTrue(pump.inputListening(
        capableSyn(checksum: checksum), path: outPath(), interface: 7, epoch: 9, at: 100,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { first, _ in accepted = first }, publish: { sink.publish($0) }))
      let payload: [UInt8] = [1, 2, 3, 4, 5]
      let firstDsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
      let sum = checksum
        ? mpDssChecksum(dsn: firstDsn, subflowSequence: 1, dataLevelLength: 5, payload: payload)
        : nil
      let body = MpCapable(
        version: 1, flags: MpCapable.flagHmacSha256 | (checksum ? MpCapable.flagChecksum : 0),
        senderKey: clientKey, receiverKey: serverKey, dataLevelLength: 5, dataChecksum: sum
      ).encode(role: .ackWithData, checksum: checksum)
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let firstData = tcpSegment(wire(501, payload, flags: 16, options: options, ack: 78, window: 60000))!
      XCTAssertTrue(pump.inputListening(
        firstData, path: outPath(), interface: 7, epoch: 9, at: 200,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { first, _ in accepted = first }, publish: { sink.publish($0) }))
      guard let connection = accepted, let session = pump.sessionFor(connection: connection)
      else { return XCTFail("no session adoption") }
      guard let promotionAck = sink.packets.last.flatMap({ tcpSegment($0.bytes) }),
        let promotionOption = promotionAck.options.multipath.first(where: { $0.subtype == 2 }),
        let promotionDss = DssOption.decode(promotionOption.body, checksumNegotiated: checksum)
      else { return XCTFail("no Data ACK during promotion") }
      XCTAssertEqual(promotionDss.dataAck, firstDsn &+ UInt64(payload.count))
      XCTAssertEqual(pump.sessionReadable(session), payload.count)
      XCTAssertEqual(pump.readSession(session, upTo: 100), payload)
      XCTAssertTrue(pump.input(firstData, at: 201))
      XCTAssertEqual(pump.sessionReadable(session), 0)
      sink.packets.removeAll()
      XCTAssertTrue(pump.pump(connection, at: 202) { sink.publish($0) })
      guard let ack = sink.packets.last.flatMap({ tcpSegment($0.bytes) }),
        let option = ack.options.multipath.first(where: { $0.subtype == 2 }),
        let dss = DssOption.decode(option.body, checksumNegotiated: checksum)
      else { return XCTFail("no Data ACK") }
      XCTAssertEqual(dss.dataAck, firstDsn &+ UInt64(payload.count))
    }
  }

  func testCapableIncompleteFirstMappingDoesNotAdvanceTcp() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    _ = pump.addListener(makeListener())
    var accepted: UInt64?
    XCTAssertTrue(pump.inputListening(
      capableSyn(), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted = first }, publish: { _ in true }))
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: clientKey,
      receiverKey: serverKey, dataLevelLength: 3
    ).encode(role: .ackWithData, checksum: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let partial = tcpSegment(wire(501, [1, 2], flags: 16, options: options, ack: 78, window: 60000))!
    XCTAssertTrue(pump.inputListening(
      partial, path: outPath(), interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted = first }, publish: { _ in true }))
    guard let connection = accepted, let session = pump.sessionFor(connection: connection)
    else { return XCTFail("no session adoption") }
    XCTAssertEqual(pump.sessionReadable(session), 0)
    let complete = tcpSegment(wire(501, [1, 2, 3], flags: 16, options: options, ack: 78, window: 60000))!
    XCTAssertTrue(pump.input(complete, at: 201))
    XCTAssertEqual(pump.readSession(session, upTo: 10), [1, 2, 3])
  }

  func testWireInputRetriesFirstDataAckAfterBackpressure() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    _ = pump.addListener(makeListener())
    let sink = Sink()
    var accepted: UInt64?
    let synBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: nil,
      receiverKey: nil, dataLevelLength: nil
    ).encode(role: .syn, checksum: false)
    var options: [UInt8] = [30, UInt8(2 + synBody.count)] + synBody
    while options.count % 4 != 0 { options.append(1) }
    XCTAssertEqual(pump.inputWire(
      wire(500, [], flags: 2, options: options, ack: 0, window: 60000),
      interface: 7, epoch: 9, mtu: 1500, at: 100, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true }, accept: { first, _ in accepted = first },
      datagramPermit: { _, _, _ in true }, publish: { sink.publish($0) }), .listener)
    sink.packets.removeAll()
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: clientKey,
      receiverKey: serverKey, dataLevelLength: 3
    ).encode(role: .ackWithData, checksum: false)
    options = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    XCTAssertEqual(pump.inputWire(
      wire(501, [1, 2, 3], flags: 16, options: options, ack: 78, window: 60000),
      interface: 7, epoch: 9, mtu: 1500, at: 200, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true }, accept: { first, _ in accepted = first },
      datagramPermit: { _, _, _ in true }, publish: { _ in false }), .listener)
    XCTAssertTrue(sink.packets.isEmpty)
    XCTAssertEqual(pump.nextDeadline(), 200)
    pump.expire(at: 201) { sink.publish($0) }
    guard let connection = accepted, let session = pump.sessionFor(connection: connection),
      let response = sink.packets.last.flatMap({ tcpSegment($0.bytes) }),
      let option = response.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(option.body, checksumNegotiated: false)
    else { return XCTFail("no adopted session or immediate Data ACK") }
    XCTAssertEqual(pump.readSession(session, upTo: 10), [1, 2, 3])
    XCTAssertEqual(dss.dataAck, mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 4)
  }

  func testCapableFirstDataChecksumFailuresDoNotDeliver() {
    for missing in [false, true] {
      let pump = NetPump(capacity: 8)
      pump.automaticSessions = true
      _ = pump.addListener(makeListener())
      var accepted: UInt64?
      XCTAssertTrue(pump.inputListening(
        capableSyn(checksum: true), path: outPath(), interface: 7, epoch: 9, at: 100,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { first, _ in accepted = first }, publish: { _ in true }))
      let payload: [UInt8] = [1, 2, 3]
      let firstDsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
      let wrong = mpDssChecksum(
        dsn: firstDsn, subflowSequence: 1, dataLevelLength: 3, payload: payload) ^ 1
      let body = MpCapable(
        version: 1, flags: MpCapable.flagHmacSha256 | MpCapable.flagChecksum,
        senderKey: clientKey, receiverKey: serverKey, dataLevelLength: 3,
        dataChecksum: missing ? nil : wrong
      ).encode(role: .ackWithData, checksum: !missing)
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let bad = tcpSegment(wire(501, payload, flags: 16, options: options, ack: 78, window: 60000))!
      XCTAssertTrue(pump.inputListening(
        bad, path: outPath(), interface: 7, epoch: 9, at: 200,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { first, _ in accepted = first }, publish: { _ in false }))
      guard let connection = accepted, let session = pump.sessionFor(connection: connection)
      else { return XCTFail("no session adoption") }
      XCTAssertEqual(pump.sessionReadable(session), 0)
      XCTAssertNotNil(pump.nextDeadline())
      pump.expire(at: 201) { _ in false }
      XCTAssertNotNil(pump.nextDeadline())
      let sink = Sink()
      pump.expire(at: 202) { sink.publish($0) }
      guard let response = sink.packets.first.flatMap({ tcpSegment($0.bytes) })
      else { return XCTFail("no error response") }
      if missing {
        guard let option = response.options.multipath.first(where: { $0.subtype == 8 }),
          let reset = MpTcpRst.decode(option.body)
        else { return XCTFail("missing protocol reset") }
        XCTAssertEqual(response.flags & 4, 4)
        XCTAssertEqual(reset.reason, 1)
      } else {
        guard let option = response.options.multipath.first(where: { $0.subtype == 6 }),
          let failure = MpFail.decode(option.body)
        else { return XCTFail("missing MP_FAIL") }
        XCTAssertEqual(response.flags & 4, 0)
        XCTAssertEqual(failure.dataSequence, firstDsn)
      }
    }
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
      accept: { first, _ in acceptedId = first }, publish: { e in sink.publish(e) })
    _ = pump.inputListening(
      tcpSegment(wire(501, [], flags: 16, ack: 78, window: 60000))!, path: outPath(),
      interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in acceptedId = first }, publish: { e in sink.publish(e) })
    guard let connectionId = acceptedId else { return XCTFail("no accept") }
    XCTAssertNil(pump.sessionFor(connection: connectionId))
  }

  func testJoinWhoseSessionDisappearsIsResetWithoutAccepting() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    _ = pump.addListener(makeListener())
    let replies = Sink()
    var accepted: [UInt64] = []
    XCTAssertTrue(pump.inputListening(
      capableSyn(), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted.append(first) }, publish: { replies.publish($0) }))
    XCTAssertTrue(pump.inputListening(
      capableAck(ack: 78), path: outPath(), interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted.append(first) }, publish: { replies.publish($0) }))
    guard let first = accepted.first, let session = pump.sessionFor(connection: first)
    else { return XCTFail("no session") }
    var origin = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 9)
    let localAddress: [UInt8] = [192, 0, 2, 1]
    XCTAssertTrue(origin.setInitialLocalAddress(localAddress))
    guard let (join, _) = origin.joinInitiator(localAddress: localAddress)
    else { return XCTFail("no join nonce") }
    let clientPath = TcpPath(
      local: [192, 0, 2, 1], remote: [192, 0, 2, 2],
      localPort: 81, remotePort: 0x8144, mtu: 1500)!
    let serverPath = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1],
      localPort: 0x8144, remotePort: 81, mtu: 1500)!
    var client = TcpConnection(
      path: clientPath, initialSequence: 3000, receiveBytes: 4096, multipathJoin: join)!
    var sent: [[UInt8]] = []
    XCTAssertTrue(client.connect(at: 201) { sent.append($0); return true })
    replies.packets.removeAll()
    XCTAssertTrue(pump.inputListening(
      tcpSegment(sent.removeFirst())!, path: serverPath, interface: 7, epoch: 9, at: 202,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted.append(first) }, publish: { replies.publish($0) }))
    guard let synAck = replies.packets.first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("no JOIN SYN/ACK") }
    XCTAssertTrue(client.input(synAck, at: 203) { _ in true })
    XCTAssertTrue(client.pump(at: 204) { sent.append($0); return true })
    pump.removeSession(session)
    XCTAssertTrue(pump.inputListening(
      tcpSegment(sent.removeFirst())!, path: serverPath, interface: 7, epoch: 9, at: 205,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted.append(first) }, publish: { _ in false }))
    XCTAssertEqual(accepted, [first])
    XCTAssertNotNil(pump.nextDeadline())
    replies.packets.removeAll()
    pump.expire(at: 206) { replies.publish($0) }
    guard let reset = replies.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = reset.options.multipath.first(where: { $0.subtype == 8 }),
      let reason = MpTcpRst.decode(option.body)
    else { return XCTFail("no retried JOIN reset") }
    XCTAssertEqual(reset.flags & 4, 4)
    XCTAssertEqual(reason.reason, 1)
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
          accept: { first, _ in accepted.append(first) },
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
      initialSequence: 1000, receiveBytes: 65536, retries: 3, multipathKey: clientKey,
      multipathRequireChecksum: true)!
    XCTAssertTrue(client1.connect(at: 0) { wirebox.clientToServer.append($0); return true })
    serverInput(1)
    clientInput(&client1, 2, port: 5000)
    _ = client1.pump(at: 3) { wirebox.clientToServer.append($0); return true }
    serverInput(4)
    XCTAssertEqual(accepted.count, 1)
    XCTAssertEqual(client1.state, .established)

    // subflow 2: MP_JOIN
    var clientSession = MpSession(
      role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 99,
      checksumRequired: true)
    XCTAssertTrue(clientSession.setInitialLocalAddress(clientIp))
    guard let (joinMachine, _) = clientSession.joinInitiator(localAddress: clientIp)
    else { return XCTFail("no join nonce") }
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
    XCTAssertEqual(accepted.count, 1)

    // adoption truth: both server connections bind the SAME session
    guard let first = pump.sessionFor(connection: accepted[0]),
      let joined = pump.sessionConnections(first).first(where: { $0 != accepted[0] }),
      let second = pump.sessionFor(connection: joined)
    else { return XCTFail("adoption missing") }
    XCTAssertEqual(first, second)

    // server writes 1500 bytes: services spread across both subflows
    let payload = (0..<1500).map { UInt8($0 % 233) }
    XCTAssertTrue(pump.writeSession(first, payload[...]))
    var moved1 = 0, moved2 = 0, rounds = 0
    var sawJoinedChecksum = false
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
          if segment.destinationPort == 5001 {
            guard let option = segment.options.multipath.first(where: { $0.subtype == 2 }),
              let mapping = DssOption.decode(option.body, checksumNegotiated: true),
              let dsn = mapping.dataSequence, let ssn = mapping.subflowSequence,
              let length = mapping.dataLevelLength, let checksum = mapping.checksum
            else { return XCTFail("joined mapping has no negotiated checksum") }
            XCTAssertEqual(ssn, segment.sequence &- 7000)
            XCTAssertEqual(
              checksum, mpDssChecksum(
                dsn: dsn, subflowSequence: ssn, dataLevelLength: length,
                payload: Array(segment.payload)))
            sawJoinedChecksum = true
          }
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
    XCTAssertTrue(sawJoinedChecksum)
  }
}

// MARK: - active adoption

final class NetPumpActiveAdoptionTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd

  func testPeerSourceJoinRestrictionSurvivesInitialSubflowDetachment() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144,
      remotePort: 80, mtu: 1500)!
    let connection = pump.add(TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, multipathKey: clientKey)!)!
    XCTAssertTrue(pump.connect(connection, at: 0) { _ in true })
    let capable = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256 | MpCapable.flagNoSubflowsToSource,
      senderKey: serverKey, receiverKey: nil, dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + capable.count)] + capable
    while options.count % 4 != 0 { options.append(1) }
    guard let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid SYN/ACK") }
    XCTAssertTrue(pump.input(synAck, at: 1))
    XCTAssertTrue(pump.pump(connection, at: 2) { _ in true })
    guard let session = pump.sessionFor(connection: connection) else { return XCTFail("no session") }
    let dss = DssOption(
      dataAck: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1,
      dataSequence: nil, subflowSequence: nil, dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    options = [30, UInt8(2 + dss.count)] + dss
    while options.count % 4 != 0 { options.append(1) }
    guard let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid DSS") }
    XCTAssertTrue(pump.input(ack, at: 3))
    let prohibited = TcpPath(
      local: path.local, remote: path.remote, localPort: 0x8145, remotePort: 80, mtu: 1500)!
    let otherPort = TcpPath(
      local: path.local, remote: path.remote, localPort: 0x8146, remotePort: 81, mtu: 1500)!
    let otherAddress = TcpPath(
      local: path.local, remote: [192, 0, 2, 3], localPort: 0x8147, remotePort: 80, mtu: 1500)!
    XCTAssertNil(pump.joinSubflow(session: session, path: prohibited, initialSequence: 2000, receiveBytes: 65536))
    XCTAssertNotNil(pump.joinSubflow(session: session, path: otherPort, initialSequence: 2000, receiveBytes: 65536))
    XCTAssertNotNil(pump.joinSubflow(session: session, path: otherAddress, initialSequence: 3000, receiveBytes: 65536))
    XCTAssertTrue(pump.detachSubflow(session: session, connection: connection))
    XCTAssertNil(pump.joinSubflow(session: session, path: prohibited, initialSequence: 4000, receiveBytes: 65536))
  }

  func testJoinRequiresValidatedDssOnInitialPath() {
    let pump = NetPump(capacity: 8)
    pump.automaticSessions = true
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144,
      remotePort: 80, mtu: 1500)!
    let joinPath = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8145,
      remotePort: 80, mtu: 1500)!
    let connection = pump.add(TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, multipathKey: clientKey)!)!
    XCTAssertTrue(pump.connect(connection, at: 0) { _ in true })
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(synAck, at: 1))
    XCTAssertTrue(pump.pump(connection, at: 2) { _ in true })
    guard let session = pump.sessionFor(connection: connection) else { return XCTFail("no session") }
    XCTAssertNil(pump.joinSubflow(
      session: session, path: joinPath, initialSequence: 2000, receiveBytes: 65536))

    let initialDsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    let invalid = DssOption(
      dataAck: initialDsn &+ 1, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    options = [30, UInt8(2 + invalid.count)] + invalid
    while options.count % 4 != 0 { options.append(1) }
    let badAck = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(badAck, at: 3))
    XCTAssertNil(pump.joinSubflow(
      session: session, path: joinPath, initialSequence: 2000, receiveBytes: 65536))

    // A complete DSS mapping without a Data ACK also validates the path.
    let inbound = DssOption(
      dataAck: nil, dataSequence: mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1,
      subflowSequence: 1, dataLevelLength: 3, checksum: nil, dataFin: false
    ).encode(ack64: false, dsn64: true)
    options = [30, UInt8(2 + inbound.count)] + inbound
    while options.count % 4 != 0 { options.append(1) }
    let data = tcpSegment(wire(71, [7, 8, 9], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(data, at: 4))
    XCTAssertEqual(pump.readSession(session, upTo: 10), [7, 8, 9])
    let secondAddress = [UInt8(192), 0, 2, 3]
    let alternate = TcpPath(
      local: secondAddress, remote: path.remote, localPort: 0x8146,
      remotePort: 80, mtu: 1500)!
    let alternateAgain = TcpPath(
      local: secondAddress, remote: path.remote, localPort: 0x8147,
      remotePort: 80, mtu: 1500)!
    for (joinPath, expectedId) in [(joinPath, UInt8(0)), (alternate, 1), (alternateAgain, 1)] {
      guard let joined = pump.joinSubflow(
        session: session, path: joinPath, initialSequence: 2000, receiveBytes: 65536)
      else { return XCTFail("could not mint join") }
      let sink = Sink()
      XCTAssertTrue(pump.connect(joined, at: 5) { sink.publish($0) })
      guard let segment = sink.packets.first.flatMap({ tcpSegment($0.bytes) }),
        let option = segment.options.multipath.first(where: { $0.subtype == 1 }),
        let join = MpJoin.decode(option.body)
      else { return XCTFail("missing MP_JOIN SYN") }
      XCTAssertEqual(join.addressId, expectedId)
    }
  }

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
    XCTAssertTrue(segment.options.multipath.contains { $0.subtype == 0 })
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
  private var serverIdsn: UInt64 { mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1 }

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
    // The first data rides MP_CAPABLE, which has no room for a DATA_FIN;
    // the peer's Data ACK of it is what lets the fin's own mapping leave.
    let dataAck = DssOption(
      dataAck: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 41,
      dataSequence: nil, subflowSequence: nil, dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var options: [UInt8] = [30, UInt8(2 + dataAck.count)] + dataAck
    while options.count % 4 != 0 { options.append(1) }
    let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1041, window: 60000))!
    XCTAssertTrue(pump.input(ack, at: 6))
    _ = pump.pump(id, at: 7) { e in sink.publish(e) }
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
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 10, checksum: nil, dataFin: false)
    var body = dssData.encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let dataSeg = tcpSegment(
      wire(71, [UInt8](repeating: 1, count: 10), flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(dataSeg, at: 5))
    XCTAssertFalse(pump.sessionFinished(session))
    let dssFin = DssOption(
      dataAck: nil, dataSequence: serverIdsn &+ 10, subflowSequence: 0,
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
    _ = pump.pump(id, at: 2) { e in sink.publish(e) }
    let confirmation = DssOption(
      dataAck: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1,
      dataSequence: nil, subflowSequence: nil, dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    options = [30, UInt8(2 + confirmation.count)] + confirmation
    while options.count % 4 != 0 { options.append(1) }
    let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(pump.input(ack, at: 2))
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
    XCTAssertFalse(pump.advertiseAddress(
      session: session, id: 3, address: [192, 0, 2, 98], port: nil, at: 6) { sink.publish($0) })
    XCTAssertFalse(pump.advertiseAddress(
      session: session, id: 4, address: [192, 0, 2, 99], port: nil, at: 6) { sink.publish($0) })
    XCTAssertFalse(pump.advertiseAddress(
      session: session, id: 0, address: [192, 0, 2, 98], port: nil, at: 6) { sink.publish($0) })
    XCTAssertEqual(sink.packets.count, 1)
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

  func testRemoveAddressClosesAffectedLiveSubflowWithFin() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (id, session) = boundSession(pump) else { return XCTFail("no session") }
    let sink = Sink()
    XCTAssertTrue(pump.removeAddress(session: session, ids: [0], at: 5) { e in sink.publish(e) })
    let segments = sink.packets.compactMap { tcpSegment($0.bytes) }
    guard let removal = segments.first(where: {
      $0.options.multipath.contains { $0.subtype == 4 }
    }), let fin = segments.last
    else { return XCTFail("missing REMOVE_ADDR or FIN") }
    XCTAssertTrue(fin.flags & 1 != 0)
    XCTAssertFalse(fin.flags & 4 != 0)
    XCTAssertEqual(fin.sequence, removal.sequence)
    XCTAssertEqual(pump.state(of: id), .finWait1)
    XCTAssertEqual(pump.sessionSubflows(session).count, 1)
  }

  func testRemoveAddressDoesNotCloseUnaffectedSubflow() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (id, session) = boundSession(pump) else { return XCTFail("no session") }
    let sink = Sink()
    XCTAssertTrue(pump.removeAddress(session: session, ids: [3], at: 5) { e in sink.publish(e) })
    XCTAssertFalse(sink.packets.compactMap { tcpSegment($0.bytes) }.contains { $0.flags & 1 != 0 })
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testRemoveAddressFinRetriesAfterBackpressure() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (id, session) = boundSession(pump) else { return XCTFail("no session") }
    XCTAssertFalse(pump.removeAddress(session: session, ids: [0], at: 5) { _ in false })
    XCTAssertEqual(pump.state(of: id), .established)
    let sink = Sink()
    _ = pump.serviceSession(session, at: 6) { e in sink.publish(e) }
    guard let fin = sink.packets.compactMap({ tcpSegment($0.bytes) }).last
    else { return XCTFail("no retry output") }
    XCTAssertTrue(fin.flags & 1 != 0)
    XCTAssertEqual(pump.state(of: id), .finWait1)
  }

  func testRemoveAddressStopsNewDataOnWithdrawnSubflow() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (id, session) = boundSession(pump) else { return XCTFail("no session") }
    XCTAssertTrue(pump.writeSession(session, [1, 2, 3][...]))
    let sink = Sink()
    XCTAssertTrue(pump.removeAddress(session: session, ids: [0], at: 5) { e in sink.publish(e) })
    let segments = sink.packets.compactMap { tcpSegment($0.bytes) }
    XCTAssertFalse(segments.contains { !$0.payload.isEmpty })
    XCTAssertTrue(segments.contains { $0.flags & 1 != 0 })
    XCTAssertEqual(pump.state(of: id), .finWait1)
  }

  func testRemoveAddressFlushesAssignedDataBeforeFin() {
    let pump = NetPump(capacity: 4)
    pump.automaticSessions = true
    guard let (id, session) = boundSession(pump) else { return XCTFail("no session") }
    XCTAssertTrue(pump.writeSession(session, [1, 2, 3][...]))
    _ = pump.serviceSession(session, at: 4) { _ in false }
    let sink = Sink()
    XCTAssertTrue(pump.removeAddress(session: session, ids: [0], at: 5) { e in sink.publish(e) })
    let segments = sink.packets.compactMap { tcpSegment($0.bytes) }
    guard let data = segments.first(where: { !$0.payload.isEmpty }),
      let fin = segments.first(where: { $0.flags & 1 != 0 })
    else { return XCTFail("assigned data or FIN missing") }
    XCTAssertEqual(Array(data.payload), [1, 2, 3])
    XCTAssertGreaterThan(fin.sequence, data.sequence)
    XCTAssertEqual(pump.state(of: id), .finWait1)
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

// MARK: - pump-to-pump capstone

final class NetPumpDuplexE2ETests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var serverToken: UInt32 { mptcpToken(serverKey, sha256: TarwinNet.sha256) }
  private let clientIp: [UInt8] = [192, 0, 2, 1]
  private let serverIp: [UInt8] = [192, 0, 2, 2]

  func testEmptyCloseRecoversLostCapableAcknowledgment() {
    let client = NetPump(capacity: 8)
    let server = NetPump(capacity: 8)
    client.automaticSessions = true
    server.automaticSessions = true
    guard let listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9,
      backlog: 4, receiveBytes: 65536, multipathKeys: { self.serverKey }),
      let clientPath = TcpPath(
        local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500),
      let serverPath = TcpPath(
        local: serverIp, remote: clientIp, localPort: 80, remotePort: 5000, mtu: 1500),
      let connection = TcpConnection(
        path: clientPath, initialSequence: 1000, receiveBytes: 65536, timestampOffset: 10,
        multipathKey: clientKey, multipathRequireChecksum: true),
      let id = client.add(connection)
    else { return XCTFail("setup failed") }
    _ = server.addListener(listener)
    let outgoing = Sink()
    let replies = Sink()
    var accepted: UInt64?
    func deliverToListener(_ segment: TcpSegment, at now: UInt64) {
      _ = server.inputListening(
        segment, path: serverPath, interface: 7, epoch: 9, at: now, permit: { _ in true },
        initial: { (7000, 20) }, canPromote: { true }, accept: { first, _ in accepted = first },
        publish: { replies.publish($0) })
    }
    XCTAssertTrue(client.connect(id, at: 0) { outgoing.publish($0) })
    guard let syn = outgoing.packets.first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("no SYN") }
    outgoing.packets.removeAll()
    deliverToListener(syn, at: 1)
    guard let synAck = replies.packets.first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("no SYN/ACK") }
    replies.packets.removeAll()
    XCTAssertTrue(client.input(synAck, at: 2))
    XCTAssertTrue(client.pump(id, at: 3) { _ in true }) // Lose the third ACK.
    guard let session = client.sessionFor(connection: id) else { return XCTFail("no session") }
    XCTAssertTrue(client.finishSession(session))
    _ = client.serviceSession(session, at: 4) { outgoing.publish($0) }
    XCTAssertTrue(outgoing.packets.isEmpty)
    client.expire(at: 4) { outgoing.publish($0) }
    XCTAssertEqual(outgoing.packets.count, 2)
    guard outgoing.packets.count == 2,
      let firstProof = tcpSegment(outgoing.packets[0].bytes),
      let firstProbe = tcpSegment(outgoing.packets[1].bytes)
    else { return XCTFail("no confirmation attempt") }
    XCTAssertTrue(firstProof.options.multipath.contains { $0.subtype == 0 })
    XCTAssertNotNil(firstProof.options.timestamp)
    XCTAssertEqual(firstProbe.sequence, firstProof.sequence &- 1)
    deliverToListener(firstProbe, at: 5) // Lose the repeated proof too.
    XCTAssertNil(accepted)
    outgoing.packets.removeAll()
    client.expire(at: 1_000_000_004) { outgoing.publish($0) }
    guard outgoing.packets.count == 2,
      let proof = tcpSegment(outgoing.packets[0].bytes),
      let probe = tcpSegment(outgoing.packets[1].bytes)
    else { return XCTFail("no retry") }
    XCTAssertTrue(proof.options.multipath.contains { $0.subtype == 0 })
    deliverToListener(proof, at: 1_000_000_005)
    guard let peer = accepted, let peerSession = server.sessionFor(connection: peer)
    else { return XCTFail("proof did not establish the multipath session") }
    XCTAssertTrue(server.input(probe, at: 1_000_000_006))
    _ = server.pump(peer, at: 1_000_000_006) { replies.publish($0) }
    guard let ack = replies.packets.last.flatMap({ tcpSegment($0.bytes) }),
      ack.options.multipath.contains(where: { $0.subtype == 2 })
    else { return XCTFail("no confirmation Data ACK") }
    XCTAssertTrue(client.input(ack, at: 1_000_000_007))
    outgoing.packets.removeAll()
    _ = client.serviceSession(session, at: 1_000_000_008) { outgoing.publish($0) }
    guard let fin = outgoing.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = fin.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(option.body, checksumNegotiated: true)
    else { return XCTFail("no DATA_FIN") }
    XCTAssertTrue(fin.flags & 1 != 0)
    XCTAssertTrue(mapping.dataFin)
    XCTAssertEqual(mapping.subflowSequence, 0)
    XCTAssertTrue(server.input(fin, at: 1_000_000_009))
    XCTAssertTrue(server.sessionFinished(peerSession))
  }

  func testFirstDataRecoversLostCapableAck() {
    let client = NetPump(capacity: 8)
    let server = NetPump(capacity: 8)
    client.automaticSessions = true
    server.automaticSessions = true
    let listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9,
      backlog: 4, receiveBytes: 65536, multipathKeys: { self.serverKey })!
    _ = server.addListener(listener)
    let clientPath = TcpPath(
      local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!
    let serverPath = TcpPath(
      local: serverIp, remote: clientIp, localPort: 80, remotePort: 5000, mtu: 1500)!
    let clientJoinPath = TcpPath(
      local: clientIp, remote: serverIp, localPort: 5001, remotePort: 80, mtu: 1500)!
    let serverJoinPath = TcpPath(
      local: serverIp, remote: clientIp, localPort: 81, remotePort: 5001, mtu: 1500)!
    let connection = client.add(TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 65536,
      multipathKey: clientKey, multipathRequireChecksum: true)!)!
    let outbound = Sink()
    let replies = Sink()
    XCTAssertTrue(client.connect(connection, at: 0) { outbound.publish($0) })
    let syn = tcpSegment(outbound.packets.removeFirst().bytes)!
    var accepted: UInt64?
    XCTAssertTrue(server.inputListening(
      syn, path: serverPath, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true }, accept: { first, _ in accepted = first },
      publish: { replies.publish($0) }))
    let synAck = tcpSegment(replies.packets.removeFirst().bytes)!
    XCTAssertTrue(client.input(synAck, at: 2))
    XCTAssertTrue(client.pump(connection, at: 3) { _ in true }) // Lost final ACK.
    guard let session = client.sessionFor(connection: connection)
    else { return XCTFail("no client session") }
    XCTAssertNil(client.joinSubflow(
      session: session, path: clientJoinPath, initialSequence: 3000, receiveBytes: 65536))
    let payload: [UInt8] = [1, 2, 3]
    XCTAssertTrue(client.writeSession(session, payload[...]))
    XCTAssertEqual(client.serviceSession(session, at: 4) { outbound.publish($0) }, 3)
    let data = tcpSegment(outbound.packets.removeFirst().bytes)!
    XCTAssertTrue(data.options.multipath.contains { $0.subtype == 0 })
    XCTAssertTrue(server.inputListening(
      data, path: serverPath, interface: 7, epoch: 9, at: 5, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true }, accept: { first, _ in accepted = first },
      publish: { replies.publish($0) }))
    guard let peer = accepted, let peerSession = server.sessionFor(connection: peer)
    else { return XCTFail("no server session") }
    XCTAssertEqual(server.readSession(peerSession, upTo: 100), payload)
    XCTAssertNil(server.joinSubflow(
      session: peerSession, path: serverJoinPath, initialSequence: 8000, receiveBytes: 65536))
    guard let ack = replies.packets.last.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("no Data ACK") }
    XCTAssertTrue(client.input(ack, at: 7))
    XCTAssertNotNil(client.joinSubflow(
      session: session, path: clientJoinPath, initialSequence: 3000, receiveBytes: 65536))
    XCTAssertTrue(client.writeSession(session, [4][...]))
    XCTAssertEqual(client.serviceSession(session, at: 8) { outbound.publish($0) }, 1)
    guard let next = outbound.packets.last.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("no subsequent data") }
    XCTAssertTrue(next.options.multipath.contains { $0.subtype == 2 })
    XCTAssertFalse(next.options.multipath.contains { $0.subtype == 0 })
    XCTAssertTrue(server.input(next, at: 9))
    XCTAssertNotNil(server.joinSubflow(
      session: peerSession, path: serverJoinPath, initialSequence: 8000, receiveBytes: 65536))
  }

  /// The full composition proof: two NetPumps, both automatic. Client
  /// connects multipath, joins a second subflow, data flows both ways
  /// reassembling ordered — no manual arming anywhere.
  func testPumpToPumpDuplexBothAutomatic() {
    final class Wire {
      var clientToServer: [NetEgress] = []
      var serverToClient: [NetEgress] = []
    }
    let wirebox = Wire()
    let serverWorker = NetWorker(
      capacity: 16, interface: 7, epoch: 9, entropy: { (0x1234_5678, nil) })
    let serverPump = serverWorker.pump
    let clientPump = NetPump(capacity: 16)
    clientPump.automaticSessions = true

    XCTAssertTrue(serverWorker.createEndpoint(koid: 1))
    XCTAssertNil(serverWorker.listenEndpoint(
      1, local: serverIp, port: 80, backlog: 8, receiveBytes: 65536,
      entitlements: NetWorker.networkServer, multipathKeys: { self.serverKey }))
    let alternateServerIp: [UInt8] = [192, 0, 2, 4]
    XCTAssertTrue(serverWorker.createEndpoint(koid: 2))
    XCTAssertNil(serverWorker.listenEndpoint(
      2, local: alternateServerIp, port: 80, backlog: 8, receiveBytes: 65536,
      entitlements: NetWorker.networkServer, multipathKeys: { self.serverKey }))

    var serverAccepted: [UInt64] = []
    func deliverClientToServer(_ at: UInt64) {
      while !wirebox.clientToServer.isEmpty {
        let frame = wirebox.clientToServer.removeFirst()
        guard let segment = tcpSegment(frame.bytes) else { continue }
        if serverPump.input(segment, at: at) { continue }
        let path = TcpPath(
          local: segment.destination, remote: segment.source, localPort: 80,
          remotePort: segment.sourcePort, mtu: 1500)!
        _ = serverPump.inputListening(
          segment, path: path, interface: 7, epoch: 9, at: at,
          permit: { _ in true }, initial: { (7000, nil) }, canPromote: { true },
          accept: { first, _ in serverAccepted.append(first) },
          publish: { e in wirebox.serverToClient.append(e); return true })
      }
    }
    func deliverServerToClient(_ at: UInt64) {
      while !wirebox.serverToClient.isEmpty {
        let frame = wirebox.serverToClient.removeFirst()
        guard let segment = tcpSegment(frame.bytes) else { continue }
        _ = clientPump.input(segment, at: at)
      }
    }

    // client first subflow through the pump's own connect path
    let path1 = TcpPath(local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!
    let c1 = TcpConnection(
      path: path1, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey, multipathRequireChecksum: true)!
    let clientConn1 = clientPump.add(c1)!
    _ = clientPump.connect(clientConn1, at: 0) { e in wirebox.clientToServer.append(e); return true }
    deliverClientToServer(1)
    deliverServerToClient(2)
    _ = clientPump.pump(clientConn1, at: 3) { e in wirebox.clientToServer.append(e); return true }
    deliverClientToServer(4)
    deliverServerToClient(5)
    XCTAssertEqual(serverAccepted.count, 1)
    XCTAssertEqual(clientPump.state(of: clientConn1), .established)
    // both sides adopted sessions on their own
    guard let clientSession = clientPump.sessionFor(connection: clientConn1),
      let serverSession = serverPump.sessionFor(connection: serverAccepted[0])
    else { return XCTFail("adoption missing") }

    // client writes before joining: proves single-subflow operation
    let early = (0..<400).map { UInt8($0 % 241) }
    XCTAssertTrue(clientPump.writeSession(clientSession, early[...]))
    var rounds: UInt64 = 0
    var serverGot = 0
    while serverGot < 400, rounds < 80 {
      rounds += 1
      clientPump.expire(at: 10 + rounds * 1000) { e in wirebox.clientToServer.append(e); return true }
      serverPump.expire(at: 10 + rounds * 1000) { e in wirebox.serverToClient.append(e); return true }
      deliverClientToServer(10 + rounds * 1000)
      deliverServerToClient(11 + rounds * 1000)
      serverGot = serverPump.sessionReadable(serverSession)
    }
    XCTAssertEqual(serverPump.readSession(serverSession, upTo: 400), early)
    // A new subflow requires an actual DSS to have crossed the first path.
    _ = serverPump.pump(serverAccepted[0], at: 12 + rounds * 1000) {
      e in wirebox.serverToClient.append(e); return true
    }
    deliverServerToClient(13 + rounds * 1000)

    // second subflow: the pump mints the join itself
    let alternateClientIp: [UInt8] = [192, 0, 2, 3]
    let path2 = TcpPath(
      local: alternateClientIp, remote: alternateServerIp, localPort: 5001, remotePort: 80, mtu: 1500)!
    guard let clientConn2 = clientPump.joinSubflow(
      session: clientSession, path: path2, initialSequence: 5000, receiveBytes: 65536)
    else { return XCTFail("join minting failed") }
    _ = clientPump.connect(clientConn2, at: 200) { e in wirebox.clientToServer.append(e); return true }
    deliverClientToServer(201)
    deliverServerToClient(202)
    // the validated join owes its proof-carrying ACK — the writable
    // notification drives it out, exactly like the first subflow's
    _ = clientPump.pump(clientConn2, at: 203) { e in wirebox.clientToServer.append(e); return true }
    deliverClientToServer(204)
    var joinRounds: UInt64 = 0
    while (serverPump.sessionConnections(serverSession).count < 2
      || clientPump.sessionFor(connection: clientConn2) != clientSession),
      joinRounds < 40
    {
      joinRounds += 1
      clientPump.expire(at: 300 + joinRounds * 1000) { e in wirebox.clientToServer.append(e); return true }
      serverPump.expire(at: 300 + joinRounds * 1000) { e in wirebox.serverToClient.append(e); return true }
      deliverClientToServer(300 + joinRounds * 1000)
      deliverServerToClient(301 + joinRounds * 1000)
    }
    let serverConnections = serverPump.sessionConnections(serverSession)
    guard serverConnections.count == 2,
      let serverJoined = serverConnections.first(where: { $0 != serverAccepted[0] })
    else { return XCTFail("join never completed") }
    XCTAssertEqual(serverAccepted.count, 1)
    XCTAssertEqual(serverPump.sessionFor(connection: serverJoined), serverSession)
    XCTAssertEqual(clientPump.sessionFor(connection: clientConn2), clientSession)
    let clientSubflows = clientPump.sessionSubflows(clientSession)
    let serverSubflows = serverPump.sessionSubflows(serverSession)
    XCTAssertEqual(clientSubflows.first(where: { $0.localPort == 5000 })?.localAddressId, 0)
    XCTAssertEqual(clientSubflows.first(where: { $0.localPort == 5001 })?.localAddressId, 1)
    XCTAssertEqual(clientSubflows.first(where: { $0.localPort == 5001 })?.remoteAddressId, 1)
    XCTAssertEqual(serverSubflows.first(where: { $0.remotePort == 5001 })?.localAddressId, 1)
    XCTAssertEqual(serverSubflows.first(where: { $0.remotePort == 5001 })?.remoteAddressId, 1)
    XCTAssertEqual(serverPump.sessionPeerAddresses(serverSession, id: 0), [clientIp])
    XCTAssertEqual(serverPump.sessionPeerAddresses(serverSession, id: 1), [alternateClientIp])
    XCTAssertEqual(clientPump.sessionPeerAddresses(clientSession, id: 0), [serverIp])
    XCTAssertEqual(clientPump.sessionPeerAddresses(clientSession, id: 1), [alternateServerIp])

    // bidirectional spread: exceed the first subflow's initial window,
    // both must reassemble exactly across both subflows
    let up = (0..<4000).map { UInt8($0 % 239) }
    let down = (0..<1200).map { UInt8(($0 * 7) % 251) }
    XCTAssertTrue(clientPump.writeSession(clientSession, up[...]))
    XCTAssertTrue(serverPump.writeSession(serverSession, down[...]))
    var clientRead: [UInt8] = []
    var spread1 = 0, spread2 = 0
    var clientJoinNext: UInt32 = 5001
    var rounds2: UInt64 = 0
    while (serverPump.sessionReadable(serverSession) < up.count || clientRead.count < down.count), rounds2 < 200 {
      rounds2 += 1
      let t = 1000 + rounds2 * 1000
      let beforeServer = wirebox.clientToServer.count
      clientPump.expire(at: t) { e in wirebox.clientToServer.append(e); return true }
      serverPump.expire(at: t) { e in wirebox.serverToClient.append(e); return true }
      // attribute spread by the connection that owns each emitted frame
      for frame in wirebox.clientToServer {
        if frame.connection == clientConn1, let seg = tcpSegment(frame.bytes), !seg.payload.isEmpty {
          spread1 += seg.payload.count
        }
        if frame.connection == clientConn2, let seg = tcpSegment(frame.bytes), !seg.payload.isEmpty {
          spread2 += seg.payload.count
          clientJoinNext = seg.sequence &+ UInt32(seg.payload.count)
          guard let option = seg.options.multipath.first(where: { $0.subtype == 2 }),
            let mapping = DssOption.decode(option.body, checksumNegotiated: true),
            let dsn = mapping.dataSequence, let ssn = mapping.subflowSequence,
            let length = mapping.dataLevelLength, let checksum = mapping.checksum
          else { return XCTFail("active join mapping has no negotiated checksum") }
          XCTAssertEqual(ssn, seg.sequence &- 5000)
          XCTAssertEqual(
            checksum, mpDssChecksum(
              dsn: dsn, subflowSequence: ssn, dataLevelLength: length, payload: Array(seg.payload)))
        }
      }
      _ = beforeServer
      deliverClientToServer(t)
      // inputWire normally pumps owed ACKs immediately; these tests use
      // the lower-level segment input and must perform that step explicitly.
      for connection in serverPump.sessionConnections(serverSession) {
        _ = serverPump.pump(connection, at: t) { e in wirebox.serverToClient.append(e); return true }
      }
      deliverServerToClient(t + 1)
      for connection in [clientConn1, clientConn2] {
        _ = clientPump.pump(connection, at: t + 1) { e in wirebox.clientToServer.append(e); return true }
      }
      clientRead += clientPump.readSession(clientSession, upTo: down.count - clientRead.count)
    }
    XCTAssertEqual(serverPump.sessionReadable(serverSession), up.count)
    XCTAssertTrue(serverPump.readSession(serverSession, upTo: up.count) == up)
    XCTAssertEqual(clientRead, down)
    // THE multipath proof, both pumps fully automatic: client data
    // spread across both subflows
    XCTAssertGreaterThan(spread1, 0)
    XCTAssertGreaterThan(spread2, 0)

    // A corrupt mapping on the joined path must be checked too, not
    // delivered or silently treated as checksum-free.
    let failureDsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1 &+ UInt64(up.count)
    let badPayload: [UInt8] = [7, 8, 9]
    let checksum = mpDssChecksum(
      dsn: failureDsn, subflowSequence: clientJoinNext &- 5000,
      dataLevelLength: UInt16(badPayload.count), payload: badPayload) ^ 1
    let badMapping = DssOption(
      dataAck: nil, dataSequence: failureDsn, subflowSequence: clientJoinNext &- 5000,
      dataLevelLength: UInt16(badPayload.count), checksum: checksum, dataFin: false)
      .encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + badMapping.count)] + badMapping
    while options.count % 4 != 0 { options.append(1) }
    let bad = tcpSegment(path2.encode(clientJoinNext, 7001, 16, 65535, options, badPayload))!
    let failureTime = 1000 + (rounds2 + 2) * 1000
    XCTAssertTrue(serverPump.input(bad, at: failureTime))
    XCTAssertEqual(serverPump.sessionReadable(serverSession), 0)
    var resets: [NetEgress] = []
    _ = serverPump.serviceSession(serverSession, at: failureTime + 1) {
      resets.append($0)
      return true
    }
    guard let reset = resets.first(where: { $0.connection == serverJoined }),
      let resetSegment = tcpSegment(reset.bytes),
      let option = resetSegment.options.multipath.first(where: { $0.subtype == 6 }),
      let failure = MpFail.decode(option.body)
    else { return XCTFail("joined checksum failure did not emit MP_FAIL") }
    XCTAssertEqual(resetSegment.flags & 4, 4)
    XCTAssertEqual(failure.dataSequence, failureDsn)
    XCTAssertFalse(serverPump.sessionSubflows(serverSession).contains { $0.remotePort == 5001 })
    XCTAssertEqual(serverPump.sessionPeerAddresses(serverSession, id: 1), [alternateClientIp])
  }
}

final class NetPumpMultipathFastOpenTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private let clientIp: [UInt8] = [192, 0, 2, 1]
  private let serverIp: [UInt8] = [192, 0, 2, 2]

  func testFastOpenPrefixesAndRetransmittedSuffixUseSeparateDataSpace() {
    for accepted in [0, 2, 3] {
      for checksum in [false, true] {
        for earlyRead in (accepted == 0 ? [0] : (accepted == 2 ? [1, 2] : [0, 1, 3])) {
          verifyFastOpen(accepted: accepted, checksum: checksum, earlyRead: earlyRead)
        }
      }
    }
  }

  func testLargeFastOpenSuffixSegmentsUnderOneImmutableMapping() {
    let client = NetPump(capacity: 8)
    let server = NetPump(capacity: 8)
    client.automaticSessions = true
    server.automaticSessions = true
    let authority = TcpFastOpenCookieAuthority(lifetime: 10_000) {
      ([UInt8](repeating: 7, count: 32), nil)
    }!
    let cookie = authority.issue(client: clientIp, at: 0)!
    let listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9,
      backlog: 4, receiveBytes: 65536,
      fastOpen: nil, multipathKeys: { self.serverKey })!
    _ = server.addListener(listener)
    let clientPath = TcpPath(
      local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!
    // A small server MSS forces the retained 536-byte suffix to continue in
    // more than one post-handshake segment.
    let serverPath = TcpPath(
      local: serverIp, remote: clientIp, localPort: 80, remotePort: 5000, mtu: 600)!
    let payload = (0..<536).map { UInt8(truncatingIfNeeded: $0) }
    let connection = client.add(TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 65536,
      multipathKey: clientKey, multipathRequireChecksum: true)!)!
    let outbound = Sink(), replies = Sink()
    XCTAssertTrue(client.connect(
      connection, at: 0, fastOpen: .cookie(cookie), data: payload[...]
    ) { outbound.publish($0) })
    guard let syn = outbound.packets.first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("missing SYN") }
    outbound.packets.removeAll()
    var peer: UInt64?
    XCTAssertTrue(server.inputListening(
      syn, path: serverPath, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true }, accept: { first, _ in peer = first },
      publish: { replies.publish($0) }))
    guard let synAck = replies.packets.first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("missing SYN/ACK") }
    XCTAssertEqual(synAck.ack, 1001)
    replies.packets.removeAll()

    XCTAssertTrue(client.input(synAck, at: 2))
    guard client.sessionFor(connection: connection) != nil
    else { return XCTFail("no client session") }
    XCTAssertTrue(client.pump(connection, at: 3) { outbound.publish($0) })
    let frames = outbound.packets.compactMap { tcpSegment($0.bytes) }.filter { !$0.payload.isEmpty }
    XCTAssertGreaterThan(frames.count, 1)
    XCTAssertEqual(frames.map(\.payload.count).reduce(0, +), 536)
    XCTAssertEqual(frames.first?.sequence, 1001)
    for pair in zip(frames, frames.dropFirst()) {
      XCTAssertEqual(pair.1.sequence, pair.0.sequence &+ UInt32(pair.0.payload.count))
    }
    guard let first = frames.first,
      let firstOption = first.options.multipath.first(where: { $0.subtype == 0 }),
      let capable = MpCapable.decode(firstOption.body)
    else { return XCTFail("first continuation segment lacks MP_CAPABLE") }
    XCTAssertEqual(capable.dataLevelLength, 536)
    XCTAssertEqual(
      capable.dataChecksum,
      mpDssChecksum(
        dsn: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1,
        subflowSequence: 1, dataLevelLength: 536, payload: payload))
    for frame in frames.dropFirst() {
      XCTAssertFalse(frame.options.multipath.contains { $0.subtype == 0 })
    }

    XCTAssertTrue(server.inputListening(
      first, path: serverPath, interface: 7, epoch: 9, at: 5, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true }, accept: { first, _ in peer = first },
      publish: { replies.publish($0) }))
    // A retransmitted first fragment repeats the same immutable mapping
    // while the span is pending; it must not look like a competing mapping.
    XCTAssertTrue(server.input(first, at: 6))
    for frame in frames.dropFirst() { XCTAssertTrue(server.input(frame, at: 6)) }
    guard let serverConnection = peer, let session = server.sessionFor(connection: serverConnection)
    else { return XCTFail("no server session") }
    XCTAssertEqual(server.readSession(session, upTo: 600), payload)
  }

  private func verifyFastOpen(accepted: Int, checksum: Bool, earlyRead: Int) {
    let client = NetPump(capacity: 8)
    let server = NetPump(capacity: 8)
    client.automaticSessions = true
    server.automaticSessions = true
    let authority = TcpFastOpenCookieAuthority(lifetime: 10_000) {
      ([UInt8](repeating: 7, count: 32), nil)
    }!
    let cookie = authority.issue(client: clientIp, at: 0)!
    let listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9,
      backlog: 4, receiveBytes: accepted == 2 ? 2 : 65536,
      fastOpen: accepted == 0 ? nil : authority, multipathKeys: { self.serverKey })!
    _ = server.addListener(listener)
    let clientPath = TcpPath(
      local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!
    let serverPath = TcpPath(
      local: serverIp, remote: clientIp, localPort: 80, remotePort: 5000, mtu: 1500)!
    let connection = client.add(TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 65536,
      multipathKey: clientKey, multipathRequireChecksum: checksum)!)!
    let outbound = Sink(), replies = Sink()
    XCTAssertTrue(client.connect(
      connection, at: 0, fastOpen: .cookie(cookie), data: [1, 2, 3][...]
    ) { outbound.publish($0) })
    guard let syn = outbound.packets.first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("missing SYN") }
    outbound.packets.removeAll()
    var peer: UInt64?
    XCTAssertTrue(server.inputListening(
      syn, path: serverPath, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true }, accept: { first, _ in peer = first },
      publish: { replies.publish($0) }))
    guard let synAck = replies.packets.first.flatMap({ tcpSegment($0.bytes) })
    else { return XCTFail("missing SYN/ACK") }
    replies.packets.removeAll()
    XCTAssertEqual(synAck.ack, 1001 + UInt32(accepted))
    if accepted > 0 {
      guard let early = peer else { return XCTFail("no early accept") }
      let prefix = server.withConnectionAccess(early) { conn -> [UInt8] in
        var bytes: [UInt8] = []
        _ = conn.read(upTo: earlyRead) { bytes.append(contentsOf: $0); return true }
        return bytes
      }
      XCTAssertEqual(prefix, Array([UInt8(1), 2, 3].prefix(earlyRead)))
      XCTAssertNil(server.sessionFor(connection: early))
    }
    XCTAssertTrue(client.input(synAck, at: 2))
    guard let clientSession = client.sessionFor(connection: connection)
    else { return XCTFail("no client session") }
    XCTAssertEqual(client.sessionInfo(clientSession)?.bytesSent, 3)
    XCTAssertTrue(client.pump(connection, at: 3) { outbound.publish($0) })

    if accepted == 3 {
      // Lose the bare third ACK: first non-TFO data must carry the key.
      outbound.packets.removeAll()
      XCTAssertTrue(client.writeSession(clientSession, [4, 5][...]))
      XCTAssertEqual(client.serviceSession(clientSession, at: 4) { outbound.publish($0) }, 2)
    }
    guard let first = outbound.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let option = first.options.multipath.first(where: { $0.subtype == 0 }),
      let capable = MpCapable.decode(option.body)
    else { return XCTFail("no first-data MP_CAPABLE") }
    let mapped = accepted == 3 ? [UInt8(4), 5] : Array([UInt8(1), 2, 3].dropFirst(accepted))
    XCTAssertEqual(Array(first.payload), mapped)
    XCTAssertEqual(first.sequence, 1001 + UInt32(accepted))
    XCTAssertEqual(capable.dataLevelLength, UInt16(mapped.count))
    if checksum {
      XCTAssertEqual(capable.dataChecksum, mpDssChecksum(
        dsn: mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1,
        subflowSequence: 1, dataLevelLength: UInt16(mapped.count), payload: mapped))
    }
    if accepted == 0 {
      XCTAssertTrue(server.inputListening(
        first, path: serverPath, interface: 7, epoch: 9, at: 5, permit: { _ in true },
        initial: { (7000, nil) }, canPromote: { true }, accept: { first, _ in peer = first },
        publish: { replies.publish($0) }))
    } else {
      XCTAssertTrue(server.input(first, at: 5))
    }
    guard let serverConnection = peer, let serverSession = server.sessionFor(connection: serverConnection)
    else { return XCTFail("no server session") }
    let expected = Array([UInt8(1), 2, 3][earlyRead..<accepted]) + mapped
    XCTAssertEqual(server.readSession(serverSession, upTo: 100), expected)
    XCTAssertEqual(server.sessionInfo(serverSession)?.bytesReceived, UInt64(expected.count + earlyRead))
    if accepted > 0 {
      XCTAssertTrue(server.pump(serverConnection, at: 6) { replies.publish($0) })
    }
    guard let ack = replies.packets.last.flatMap({ tcpSegment($0.bytes) }),
      let ackOption = ack.options.multipath.first(where: { $0.subtype == 2 }),
      let dssAck = DssOption.decode(ackOption.body, checksumNegotiated: checksum)
    else { return XCTFail("no Data ACK") }
    let firstDsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    XCTAssertEqual(dssAck.dataAck, firstDsn &+ UInt64(mapped.count))
    XCTAssertTrue(client.input(ack, at: 7))
    outbound.packets.removeAll()
    XCTAssertTrue(client.writeSession(clientSession, [6][...]))
    XCTAssertEqual(client.serviceSession(clientSession, at: 8) { outbound.publish($0) }, 1)
    guard let next = outbound.packets.first.flatMap({ tcpSegment($0.bytes) }),
      let nextOption = next.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(nextOption.body, checksumNegotiated: checksum)
    else { return XCTFail("no next DSS mapping") }
    XCTAssertEqual(mapping.dataSequence, firstDsn &+ UInt64(mapped.count))
    XCTAssertEqual(mapping.subflowSequence, 1 + UInt32(mapped.count))
    XCTAssertTrue(server.input(next, at: 9))
    XCTAssertEqual(server.readSession(serverSession, upTo: 10), [6])
  }
}
