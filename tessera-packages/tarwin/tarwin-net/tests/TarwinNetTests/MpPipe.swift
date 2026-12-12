import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class MpPipeTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var clientIdsn: UInt64 { mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1 }
  private var serverIdsn: UInt64 { mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1 }

  private func confirmCapable(_ connection: inout TcpConnection, timestamp: Bool = false) -> Bool {
    let body = DssOption(
      dataAck: clientIdsn, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    if timestamp { options += tcpTimestamp(51, echo: 10) }
    while options.count % 4 != 0 { options.append(1) }
    guard let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return false }
    return connection.input(segment, at: 2) { _ in true }
  }

  private func openExternal(confirmed: Bool = true, timestamp: Bool = false) -> TcpConnection? {
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + synAckBody.count)] + synAckBody
    if timestamp { options += tcpTimestamp(50, echo: 10) }
    while options.count % 4 != 0 { options.append(1) }
    let synAckBytes = wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
    guard let synAck = tcpSegment(synAckBytes),
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500),
      var c = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
        timestampOffset: timestamp ? 10 : nil,
        multipathKey: clientKey)
    else { return nil }
    guard (c.connect(at: 0) { _ in true }), (c.input(synAck, at: 1) { _ in true }) else {
      return nil
    }
    _ = c.pump(at: 2) { _ in true }
    guard !confirmed || confirmCapable(&c, timestamp: timestamp) else { return nil }
    guard c.installScheduler() else { return nil }
    return c
  }

  /// An active MP_CAPABLE Fast Open whose SYN data the SYN/ACK did not
  /// acknowledge. Unlike `openExternal`, nothing pumps the fallback data
  /// before the session adopts it: that ordering is exactly the composition
  /// contract the adoption path exists to serve.
  private func openFastOpenCandidate(_ payload: [UInt8]) -> TcpConnection? {
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + synAckBody.count)] + synAckBody
    while options.count % 4 != 0 { options.append(1) }
    let synAckBytes = wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
    guard let synAck = tcpSegment(synAckBytes),
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500),
      var c = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
        multipathKey: clientKey)
    else { return nil }
    let cookie = (1...16).map(UInt8.init)
    guard c.connect(at: 0, fastOpen: .cookie(cookie), data: payload[...], emit: { _ in true }),
      (c.input(synAck, at: 1) { _ in true }),
      c.installScheduler()
    else { return nil }
    return c
  }

  private func makePipe() -> MpPipe {
    MpPipe(session: MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1))
  }

  /// One standalone pipe scheduler over a measured pipe-memory image. The
  /// returned owner must outlive every use of the scheduler; pipe
  /// composition itself supplies the same slices directly rather than
  /// making a scheduler-sized allocation.
  private func standaloneScheduler(
    sendBytes: Int = MpPipeLayout.defaultSendBytes
  ) -> (scheduler: MpPipeScheduler, owner: MpPipeMemoryOwner)? {
    guard let layout = MpPipeLayout(
      receiveBytes: 1024, sendBytes: sendBytes,
      subflows: 1, chunks: MpPipeLayout.defaultChunks,
      events: 1, echoes: 1, receiveRuns: 1)
    else { return nil }
    let owner = MpPipeMemoryOwner(layout: layout)
    guard let memory = MpPipeSchedulerMemory(
      ring: MpPipeLayout.slice(owner.bytes, layout.schedulerRingRange),
      words: MpPipeLayout.slice(owner.words, layout.schedulerWords),
      paths: UnsafeMutableBufferPointer(rebasing: owner.paths[0..<layout.pathCount]),
      flights: MpPipeLayout.slice(owner.words, layout.schedulerFlightWords),
      earlyWords: MpPipeLayout.slice(owner.words, layout.schedulerEarlyWords),
      subflows: layout.subflows)
    else { return nil }
    return (
      MpPipeScheduler(
        idsn: 1, memory: memory, sendBytes: layout.sendBytes, chunks: layout.chunks), owner
    )
  }

  /// Feed the connection an inbound data segment with a DSS mapping.
  private func feedInbound(
    _ c: inout TcpConnection, seq: UInt32, dsn: UInt64, payload: [UInt8], fin: Bool = false, at: UInt64
  ) {
    let dss = DssOption(
      dataAck: nil, dataSequence: dsn, subflowSequence: fin && payload.isEmpty ? 0 : seq &- 70,
      dataLevelLength: UInt16(payload.count + (fin ? 1 : 0)), checksum: nil, dataFin: fin)
    let body = dss.encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(
      wire(seq, payload, flags: fin ? 17 : 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: at) { _ in true })
  }

  func testPipeWriteAssignsOntoWire() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 50)[...]))
    var segments: [TcpSegment] = []
    let moved = pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) {
      segments.append(tcpSegment($0)!)
      return true
    }
    XCTAssertEqual(moved, 50)
    guard let first = segments.first,
      let mp = first.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail("no dss") }
    XCTAssertEqual(dss.dataSequence, clientIdsn)
    XCTAssertEqual(dss.dataLevelLength, 50)
  }

  func testFastOpenSuffixAdoptionPublishesMappedFixedPayload() {
    let payload: [UInt8] = [1, 2, 3]
    guard var connection = openFastOpenCandidate(payload) else { return XCTFail("no fast-open connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    XCTAssertTrue(pipe.adoptFastOpen(subflow: 1, connection: &connection))
    XCTAssertEqual(pipe.bufferedBytes, payload.count)

    var segments: [TcpSegment] = []
    XCTAssertTrue(
      connection.pump(at: 2) { wire in
        segments.append(tcpSegment(wire)!)
        return true
      })
    guard let data = segments.first(where: { Array($0.payload) == payload })
    else { return XCTFail("adopted fast-open suffix did not publish") }

    // The first post-handshake emission may carry the final MP_CAPABLE
    // proof or an ordinary DSS mapping, depending on option packing. Either
    // way the data-level length must describe exactly the adopted suffix;
    // in DSS form its position is the session's first data sequence.
    var mapped = false
    if let body = data.options.multipath.first(where: { $0.subtype == 0 })?.body,
      let capable = MpCapable.decode(body)
    {
      mapped = capable.dataLevelLength == UInt16(payload.count)
    }
    if let body = data.options.multipath.first(where: { $0.subtype == 2 })?.body,
      let dss = DssOption.decode(body, checksumNegotiated: false)
    {
      mapped = dss.dataSequence == clientIdsn && dss.dataLevelLength == UInt16(payload.count)
    }
    XCTAssertTrue(mapped)
  }

  func testFirstCapableDataDoesNotConsumeDataFin() {
    guard var connection = openExternal(confirmed: false) else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    XCTAssertTrue(pipe.write([1, 2, 3][...]))
    XCTAssertTrue(pipe.writeFin())
    var segments: [TcpSegment] = []
    XCTAssertEqual(pipe.service(subflow: 1, connection: &connection, at: 3, limit: 1000) {
      segments.append(tcpSegment($0)!)
      return true
    }, 3)
    guard let first = segments.first,
      let option = first.options.multipath.first(where: { $0.subtype == 0 }),
      let capable = MpCapable.decode(option.body)
    else { return XCTFail("no MP_CAPABLE first mapping") }
    XCTAssertEqual(capable.dataLevelLength, 3)
    _ = pipe.service(subflow: 1, connection: &connection, at: 4, limit: 1000) {
      segments.append(tcpSegment($0)!)
      return true
    }
    guard let last = segments.last,
      let option = last.options.multipath.first(where: { $0.subtype == 2 }),
      let fin = DssOption.decode(option.body, checksumNegotiated: false)
    else { return XCTFail("no DATA_FIN mapping") }
    XCTAssertTrue(fin.dataFin)
    XCTAssertEqual(fin.dataSequence, clientIdsn &+ 3)
    XCTAssertEqual(fin.dataLevelLength, 1)
    XCTAssertEqual(fin.subflowSequence, 0)
  }

  func testPublishedFirstCapableProbeKeepsOriginalMappingLength() {
    guard var connection = openExternal(confirmed: false),
      let closed = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 0))
    else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    XCTAssertTrue(pipe.write([1, 2, 3][...]))
    XCTAssertEqual(pipe.service(subflow: 1, connection: &connection, at: 3, limit: 1000) { _ in true }, 3)
    XCTAssertTrue(connection.input(closed, at: 4) { _ in true })
    guard let deadline = connection.nextDeadline else { return XCTFail("no persist timer") }
    var probe: TcpSegment?
    XCTAssertTrue(connection.pump(at: deadline) {
      probe = tcpSegment($0)
      return true
    })
    guard let option = probe?.options.multipath.first(where: { $0.subtype == 0 }),
      let capable = MpCapable.decode(option.body)
    else { return XCTFail("no first-data probe mapping") }
    XCTAssertEqual(probe.map { Array($0.payload) }, [1])
    XCTAssertEqual(capable.dataLevelLength, 3)
  }

  func testEmptyCloseRetriesConfirmationAfterEgressBackpressure() {
    guard var connection = openExternal(confirmed: false) else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    XCTAssertTrue(pipe.writeFin())
    _ = pipe.service(subflow: 1, connection: &connection, at: 3, limit: 1000) { _ in
      XCTFail("FIN sent before confirmation")
      return true
    }
    XCTAssertEqual(connection.nextDeadline, 3)
    XCTAssertFalse(connection.pump(at: 3) { _ in false })
    XCTAssertEqual(connection.nextDeadline, 4)
    XCTAssertEqual(connection.write([4][...], at: 4) { _ in true }, 0)
    XCTAssertEqual(connection.outputRoom, 0)
    var proof: TcpSegment?
    var calls = 0
    XCTAssertFalse(connection.pump(at: 4) { bytes in
      calls += 1
      if calls == 1 { proof = tcpSegment(bytes); return true }
      return false
    })
    XCTAssertEqual(calls, 2)
    XCTAssertTrue(proof?.options.multipath.contains { $0.subtype == 0 } == true)
    XCTAssertEqual(connection.nextDeadline, 5)
    var probe: TcpSegment?
    XCTAssertTrue(connection.pump(at: 5) { bytes in
      probe = tcpSegment(bytes)
      return true
    })
    XCTAssertEqual(probe?.sequence, 1000)
    XCTAssertEqual(connection.nextDeadline, 1_000_000_005)
    guard let retransmittedSynAck = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 60000))
    else { return XCTFail("invalid SYN/ACK") }
    XCTAssertTrue(connection.input(retransmittedSynAck, at: 6) { _ in true })
    var reply: TcpSegment?
    XCTAssertTrue(connection.pump(at: 6) { bytes in
      reply = tcpSegment(bytes)
      return true
    })
    XCTAssertTrue(reply?.options.multipath.contains { $0.subtype == 0 } == true)
    let body = DssOption(
      dataAck: clientIdsn, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var options = [UInt8(30), UInt8(body.count + 2)] + body
    while options.count % 4 != 0 { options.append(1) }
    guard let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return XCTFail("invalid acknowledgment") }
    XCTAssertTrue(connection.input(ack, at: 7) { _ in true })
    pipe.input(subflow: 1, connection: &connection)
    var fin: TcpSegment?
    _ = pipe.service(subflow: 1, connection: &connection, at: 8, limit: 1000) {
      fin = tcpSegment($0)
      return true
    }
    XCTAssertTrue((fin?.flags ?? 0) & 1 != 0)
    XCTAssertTrue(fin?.options.multipath.contains { $0.subtype == 2 } == true)
  }

  func testUnconfirmedCapableIsRepeatedOnSynAckRetransmission() {
    guard var connection = openExternal(confirmed: false),
      let synAck = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 60000))
    else { return XCTFail("no connection") }
    XCTAssertTrue(connection.input(synAck, at: 3) { _ in true })
    var reply: TcpSegment?
    XCTAssertTrue(connection.pump(at: 3) { bytes in
      reply = tcpSegment(bytes)
      return true
    })
    XCTAssertTrue(reply?.options.multipath.contains { $0.subtype == 0 } == true)
  }

  func testEmptyCloseConfirmationHonorsUserTimeout() {
    guard var connection = openExternal(confirmed: false) else { return XCTFail("no connection") }
    connection.userTimeout = 10
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    XCTAssertTrue(pipe.writeFin())
    _ = pipe.service(subflow: 1, connection: &connection, at: 3, limit: 1000) { _ in true }
    XCTAssertTrue(connection.pump(at: 3) { _ in true })
    XCTAssertEqual(connection.nextDeadline, 13)
    XCTAssertFalse(connection.pump(at: 13) { _ in true })
    XCTAssertEqual(connection.state, .timedOut)
    XCTAssertNil(connection.nextDeadline)
  }

  func testInitialMappingWaitsForFirstSubflowUnderBackpressure() {
    guard var first = openExternal(confirmed: false),
      var joined = openExternal(confirmed: false)
    else { return XCTFail("no connections") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    XCTAssertTrue(pipe.write([1, 2, 3][...]))
    XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: 3, limit: 1000) { _ in
      XCTFail("joined subflow received the initial DSN")
      return true
    }, 0)
    XCTAssertEqual(pipe.service(subflow: 1, connection: &first, at: 3, limit: 1000) { _ in false }, 0)
    XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: 4, limit: 1000) { _ in
      XCTFail("failed publication released the initial DSN")
      return true
    }, 0)
    var initial: [UInt8] = []
    XCTAssertEqual(pipe.service(subflow: 1, connection: &first, at: 5, limit: 1000) {
      initial = $0
      return true
    }, 3)
    guard let segment = tcpSegment(initial),
      let option = segment.options.multipath.first(where: { $0.subtype == 0 }),
      let capable = MpCapable.decode(option.body)
    else { return XCTFail("missing initial MP_CAPABLE mapping") }
    XCTAssertEqual(capable.dataLevelLength, 3)
    XCTAssertTrue(pipe.write([4][...]))
    XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: 6, limit: 1000) { _ in true }, 1)
  }

  func testConfirmedCapableAllowsFirstDataOnJoinedSubflow() {
    guard var first = openExternal(), var joined = openExternal() else {
      return XCTFail("no connections")
    }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    pipe.input(subflow: 1, connection: &first)
    XCTAssertTrue(pipe.write([1][...]))
    XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: 3, limit: 1000) { _ in true }, 1)
  }

  func testDeferredFirstMappingStaysOnInitialSubflowUntilProbe() {
    guard var first = openExternal(confirmed: false),
      var joined = openExternal(confirmed: false),
      let closed = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 0))
    else { return XCTFail("no connections") }
    XCTAssertTrue(first.input(closed, at: 3) { _ in true })
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    XCTAssertTrue(pipe.write([1, 2, 3][...]))
    XCTAssertEqual(pipe.service(subflow: 1, connection: &first, at: 4, limit: 1000) { _ in
      XCTFail("zero-window byte published before persist")
      return true
    }, 1)
    XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: 5, limit: 1000) { _ in
      XCTFail("joined subflow sent before first mapping was published")
      return true
    }, 0)
    guard let deadline = first.nextDeadline else { return XCTFail("no persist timer") }
    var probe: TcpSegment?
    XCTAssertTrue(first.pump(at: deadline) {
      probe = tcpSegment($0)
      return true
    })
    XCTAssertEqual(probe.map { Array($0.payload) }, [1])
    XCTAssertTrue(probe?.options.multipath.contains { $0.subtype == 0 } == true)
    _ = pipe.service(subflow: 1, connection: &first, at: deadline, limit: 1000) { _ in true }
    XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: deadline, limit: 1000) { _ in true }, 2)
  }

  func testFixedAddressWithdrawalMarksExactlyTheSubflowsUsingTheRemovedId() {
    var pipe = makePipe()
    XCTAssertTrue(pipe.addSubflow(1, mss: 1000, first: true))
    XCTAssertTrue(pipe.addSubflow(2, mss: 1000))
    let localA = NetAddress(v4: 0x0a00_0001)
    let localB = NetAddress(v4: 0x0a00_0002)
    let remote = NetAddress(v4: 0xc000_0201)
    XCTAssertTrue(pipe.attachSessionSubflow(
      MpSubflowTuple(
        local: localA, remote: remote, localPort: 1000, remotePort: 2000,
        localAddressId: 7, remoteAddressId: 3, active: true),
      id: 1))
    XCTAssertTrue(pipe.attachSessionSubflow(
      MpSubflowTuple(
        local: localB, remote: remote, localPort: 1001, remotePort: 2000,
        localAddressId: 8, remoteAddressId: 3, active: true),
      id: 2))
    var removed = MpRemoveAddr()
    XCTAssertTrue(removed.append(7))
    let affected = pipe.withdrawLocalAddresses(removed)
    XCTAssertTrue(affected.contains(1))
    XCTAssertFalse(affected.contains(2))
    XCTAssertEqual(affected.count, 1)
  }

  func testPipeReassemblesInOrder() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    let payload = [UInt8](repeating: 9, count: 50)
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: payload, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 50)
    XCTAssertEqual(pipe.peek(upTo: 12), Array(payload.prefix(12)))
    XCTAssertEqual(pipe.readableBytes, 50)
    XCTAssertEqual(pipe.peek(upTo: 100), payload)
    XCTAssertEqual(pipe.readableBytes, 50)
    XCTAssertEqual(pipe.read(upTo: 100), payload)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 50)
  }

  func testDirectMemoryWriteAndReadAreThePipeBytePrimitives() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)

    let roomBefore = pipe.sendBufferRemaining
    let written: [UInt8] = [1, 2, 3, 4, 5]
    written.withUnsafeBytes { raw in
      XCTAssertTrue(pipe.write(PacketBytes(raw)))
    }
    XCTAssertEqual(pipe.sendBufferRemaining, roomBefore - written.count)

    let payload: [UInt8] = [9, 8, 7, 6, 5, 4]
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: payload, at: 5)
    pipe.input(subflow: 1, connection: &c)
    var first = [UInt8](repeating: 0, count: 3)
    let peeked = first.withUnsafeMutableBytes { pipe.peek(upTo: 6, into: $0) }
    XCTAssertEqual(peeked, 3)
    XCTAssertEqual(first, Array(payload.prefix(3)))
    XCTAssertEqual(pipe.readableBytes, payload.count)
    let read = first.withUnsafeMutableBytes { pipe.read(upTo: 6, into: $0) }
    XCTAssertEqual(read, 3)
    XCTAssertEqual(first, Array(payload.prefix(3)))
    XCTAssertEqual(pipe.readableBytes, payload.count - 3)
    var second = [UInt8](repeating: 0, count: 3)
    let rest = second.withUnsafeMutableBytes { pipe.read(upTo: 3, into: $0) }
    XCTAssertEqual(rest, 3)
    XCTAssertEqual(second, Array(payload.suffix(3)))
    XCTAssertEqual(pipe.readableBytes, 0)
  }

  func testAdoptReceiveBufferBeyondCreationMemoryIsRefused() {
    var pipe = MpPipe(
      session: MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1),
      receiveBufferLimit: 64)
    XCTAssertFalse(pipe.adoptReceiveBufferLimit(128))
    XCTAssertEqual(pipe.receiveBufferLimit, 64)
    XCTAssertTrue(pipe.adoptReceiveBufferLimit(32))
    XCTAssertEqual(pipe.receiveBufferLimit, 32)
  }

  func testAdoptedReceiveCapacityBoundsFixedReassemblyWindow() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = MpPipe(
      session: MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1))
    XCTAssertTrue(pipe.adoptReceiveBufferLimit(64))
    pipe.addSubflow(1, mss: 1000)
    // Positions 40..71 do not fit the adopted 64-position reassembly
    // window, even though their 32 payload bytes would fit its byte budget.
    // Fixed creation memory must not silently widen that window.
    feedInbound(&c, seq: 71, dsn: serverIdsn &+ 40, payload: [UInt8](repeating: 4, count: 32), at: 5)
    pipe.input(subflow: 1, connection: &c)
    feedInbound(&c, seq: 103, dsn: serverIdsn, payload: [UInt8](repeating: 3, count: 40), at: 6)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 40)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 40)
  }

  func testReceiveBufferBackpressuresWholeMappingsUntilRead() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = MpPipe(
      session: MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1),
      receiveBufferLimit: 64)
    pipe.addSubflow(1, mss: 1000)
    let first = [UInt8](repeating: 3, count: 40)
    let second = [UInt8](repeating: 4, count: 40)
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: first, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 40)
    feedInbound(&c, seq: 111, dsn: serverIdsn &+ 40, payload: second, at: 6)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 40)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 40)
    XCTAssertEqual(pipe.read(upTo: 20).count, 20)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 80)
    XCTAssertEqual(pipe.read(upTo: 100), Array(first.dropFirst(20)) + second)
  }

  func testOrderedMappingDropsHeldReassemblyUnderPressure() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = MpPipe(
      session: MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1),
      receiveBufferLimit: 64)
    pipe.addSubflow(1, mss: 1000)
    feedInbound(&c, seq: 111, dsn: serverIdsn &+ 40, payload: [UInt8](repeating: 4, count: 40), at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: [UInt8](repeating: 3, count: 40), at: 6)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 40)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 40)
    XCTAssertEqual(pipe.read(upTo: 20).count, 20)
    // Dropping held data is lossless because the data ACK never covered it.
    // Its data-level retransmission is fresh TCP sequence space and is then
    // admitted into the memory the application read released.
    feedInbound(&c, seq: 151, dsn: serverIdsn &+ 40, payload: [UInt8](repeating: 4, count: 40), at: 7)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 80)
    XCTAssertEqual(pipe.readableBytes, 60)
  }

  func testPipeDataAckFlowsBackToWire() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: [UInt8](repeating: 9, count: 50), at: 5)
    pipe.input(subflow: 1, connection: &c)
    // the next outbound segment carries the session ack position
    XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 10)[...]))
    var emitted: TcpSegment?
    _ = pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) {
      emitted = tcpSegment($0)
      return true
    }
    guard let emitted,
      let mp = emitted.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail() }
    XCTAssertEqual(dss.dataAck, serverIdsn &+ 50)
  }

  func testOutOfOrderMappingsReassembleOrdered() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    // peer schedules non-contiguously: the second segment carries the
    // LATER connection positions first (as happens when a fast subflow
    // overtakes a slow one). TCP on this subflow is in-order, so we feed
    // them in subflow order but with a connection-level gap first.
    let first100 = [UInt8](repeating: 1, count: 100)
    // positions 100..200 arrive before positions 0..100 — the plane must
    // hold them and emit nothing until the gap fills
    feedInbound(&c, seq: 71, dsn: serverIdsn &+ 100, payload: first100, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)
    // now the missing prefix arrives (in subflow order behind — but on a
    // real second subflow it would be the other connection; the plane
    // only sees positions)
    let head = [UInt8](repeating: 2, count: 100)
    feedInbound(&c, seq: 171, dsn: serverIdsn, payload: head, at: 6)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 200)
    let out = pipe.read(upTo: 200)
    XCTAssertEqual(Array(out.prefix(100)), head)
    XCTAssertEqual(Array(out.suffix(100)), first100)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 200)
  }

  func testDuplicateMappingIgnored() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    let payload = [UInt8](repeating: 9, count: 50)
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: payload, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 50)
    // retransmitted copy: in-order gate drops it before the plane — the
    // stream neither duplicates nor desynchronizes
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: payload, at: 6)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 50)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 50)
  }

  /// Feed a control-only inbound segment carrying one multipath option body.
  private func feedControl(_ c: inout TcpConnection, body: [UInt8], at: UInt64, timestamp: UInt32? = nil) {
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    if let timestamp { options += tcpTimestamp(timestamp, echo: 10) }
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(
      wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    _ = c.input(segment, at: at) { _ in true }
  }

  func testFastcloseEmissionCarriesPeerKeyAndClosesPipe() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    var frames: [[UInt8]] = []
    XCTAssertTrue(pipe.fastclose(subflow: 1, connection: &c) { frame in
      frames.append(frame)
      return true
    })
    XCTAssertTrue(pipe.fastClosed)
    XCTAssertFalse(pipe.write([1, 2, 3][...]))
    // wire proof: kind-30 option, subtype 7, the PEER's key
    guard let frame = frames.first, let segment = tcpSegment(frame),
      let opt = segment.options.multipath.first(where: { $0.subtype == 7 }),
      let decoded = MpFastClose.decode(opt.body[...])
    else { return XCTFail("no fastclose on wire") }
    XCTAssertEqual(decoded.receiverKey, serverKey)
    XCTAssertTrue(segment.flags & 4 != 0)
    XCTAssertEqual(c.state, .reset)
  }

  func testOutboundFastcloseRetriesEverySubflowWithPeerKey() {
    guard var first = openExternal(), var second = openExternal() else {
      return XCTFail("no connection")
    }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    XCTAssertTrue(pipe.write([1, 2, 3]))
    XCTAssertFalse(pipe.fastclose(subflow: 3, connection: &first) { _ in true })
    XCTAssertFalse(pipe.fastClosed)
    XCTAssertFalse(pipe.fastclose(subflow: 1, connection: &first) { _ in false })
    XCTAssertTrue(pipe.fastClosed)
    XCTAssertFalse(pipe.write([4]))
    XCTAssertFalse(pipe.writeFin())
    XCTAssertEqual(first.state, .established)
    var frames: [[UInt8]] = []
    _ = pipe.service(subflow: 2, connection: &second, at: 5, limit: 1000) {
      frames.append($0)
      return true
    }
    _ = pipe.service(subflow: 1, connection: &first, at: 5, limit: 1000) {
      frames.append($0)
      return true
    }
    XCTAssertEqual(frames.count, 2)
    for frame in frames {
      guard let segment = tcpSegment(frame),
        let option = segment.options.multipath.first(where: { $0.subtype == 7 }),
        let decoded = MpFastClose.decode(option.body[...])
      else { return XCTFail("missing MP_FASTCLOSE reset") }
      XCTAssertTrue(segment.flags & 4 != 0)
      XCTAssertEqual(decoded.receiverKey, serverKey)
    }
    XCTAssertEqual(first.state, .reset)
    XCTAssertEqual(second.state, .reset)
  }

  func testInboundFastcloseWithCorrectKeyClosesPipe() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    // peer's fastclose carries OUR key — the one we declared in MP_CAPABLE
    feedControl(&c, body: MpFastClose(receiverKey: clientKey).encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertTrue(pipe.fastClosed)
    XCTAssertEqual(pipe.drainControl(), [.fastClose])
    XCTAssertFalse(pipe.write([1][...]))
  }

  func testTakeControlDrainsTheFixedMemoryControlPrimitive() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    feedControl(&c, body: MpFastClose(receiverKey: clientKey).encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.takeControl(), .fastClose)
    XCTAssertNil(pipe.takeControl())
    XCTAssertTrue(pipe.drainControl().isEmpty)
  }

  func testInboundFastcloseResetsAllSubflowsAndRetriesBackpressure() {
    guard var first = openExternal(), var second = openExternal() else {
      return XCTFail("no connection")
    }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    XCTAssertTrue(pipe.write([1, 2, 3]))
    feedControl(&first, body: MpFastClose(receiverKey: clientKey).encode(), at: 5)
    pipe.input(subflow: 1, connection: &first)
    XCTAssertTrue(pipe.fastClosed)
    var rejected: [[UInt8]] = []
    _ = pipe.service(subflow: 1, connection: &first, at: 6, limit: 1000) {
      rejected.append($0)
      return false
    }
    XCTAssertEqual(first.state, .established)
    XCTAssertEqual(rejected.count, 1)
    XCTAssertTrue(tcpSegment(rejected[0])!.flags & 4 != 0)
    var sent: [[UInt8]] = []
    _ = pipe.service(subflow: 2, connection: &second, at: 7, limit: 1000) {
      sent.append($0)
      return true
    }
    _ = pipe.service(subflow: 1, connection: &first, at: 7, limit: 1000) {
      sent.append($0)
      return true
    }
    XCTAssertEqual(sent.count, 2)
    XCTAssertTrue(sent.allSatisfy { tcpSegment($0)!.flags & 4 != 0 })
    XCTAssertEqual(first.state, .reset)
    XCTAssertEqual(second.state, .reset)
  }

  func testInboundFastcloseOnTcpResetClosesSession() {
    for valid in [false, true] {
      guard var first = openExternal(), var second = openExternal() else {
        return XCTFail("no connection")
      }
      var pipe = makePipe()
      pipe.addSubflow(1, mss: 1000, first: true)
      pipe.addSubflow(2, mss: 1000)
      let body = MpFastClose(receiverKey: valid ? clientKey : 0xdead_beef).encode()
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let reset = tcpSegment(wire(71, [], flags: 4, options: options))!
      XCTAssertTrue(first.input(reset, at: 5) { _ in true })
      pipe.input(subflow: 1, connection: &first)
      XCTAssertEqual(pipe.fastClosed, valid)
      XCTAssertEqual(pipe.drainControl().contains(.fastClose), valid)
      if valid {
        var frames: [[UInt8]] = []
        _ = pipe.service(subflow: 2, connection: &second, at: 6, limit: 1000) {
          frames.append($0)
          return true
        }
        XCTAssertEqual(second.state, .reset)
        XCTAssertEqual(frames.count, 1)
        XCTAssertTrue(tcpSegment(frames[0])!.flags & 4 != 0)
      }
    }
  }

  func testInboundFastcloseForgedKeyDropped() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    feedControl(&c, body: MpFastClose(receiverKey: 0xdead_beef).encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertFalse(pipe.fastClosed)
    XCTAssertTrue(pipe.drainControl().isEmpty)
    XCTAssertTrue(pipe.write([1][...]))
  }

  func testNonTransientTcpRstDropsSubflowFromScheduling() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    feedControl(&c, body: MpTcpRst(transient: false, reason: 2).encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.drainControl(), [.subflowReset(id: 1, transient: false, reason: 2)])
    // subflow dead at multipath level: scheduling grants nothing on it
    XCTAssertTrue(pipe.write([UInt8](repeating: 1, count: 100)[...]))
    var moved = 0
    _ = pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) { _ in
      moved += 1
      return true
    }
    XCTAssertEqual(moved, 0)
  }

  func testTransientTcpRstKeepsSubflow() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    feedControl(&c, body: MpTcpRst(transient: true, reason: 1).encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.drainControl(), [.subflowReset(id: 1, transient: true, reason: 1)])
    // transient: still schedulable
    XCTAssertTrue(pipe.write([UInt8](repeating: 1, count: 100)[...]))
    var emitted = 0
    let moved = pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) { _ in
      emitted += 1
      return true
    }
    XCTAssertGreaterThan(moved, 0)
    XCTAssertEqual(emitted, 1)
  }

  func testInboundPrioAppliesBackupToScheduling() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    feedControl(&c, body: MpPrio(backup: true).encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)
    // the event still surfaces for observability
    XCTAssertTrue(pipe.drainControl().contains(.priority(backup: true)))
    // the marking took: scheduler sees subflow 1 as backup
    XCTAssertTrue(pipe.isBackup(1))
  }

  func testInboundDataAckFreesSendBuffer() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 100)[...]))
    let bufferedBefore = pipe.bufferedBytes
    XCTAssertGreaterThan(bufferedBefore, 0)
    _ = pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) { _ in true }
    // peer's answer: a pure ACK whose DSS data-ack covers the chunk
    let clientIdsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    let dss = DssOption(
      dataAck: clientIdsn &+ 100, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false)
    let body = dss.encode(ack64: true, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    // ack the subflow sequence too — the data left the connection's
    // retransmission state as well
    let segment = tcpSegment(
      wire(71, [], flags: 16, options: options, ack: 1101, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertLessThan(pipe.bufferedBytes, bufferedBefore)
  }

  func testOutOfRangeDataAckDoesNotPoisonLaterValidAck() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 100)))
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) { _ in true }, 100)
    let clientIdsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    for (dataAck, tcpAck, now) in [
      (clientIdsn &+ 1000, UInt32(1001), UInt64(5)),
      (clientIdsn &+ 100, UInt32(1101), UInt64(6)),
    ] {
      let body = DssOption(
        dataAck: dataAck, dataSequence: nil, subflowSequence: nil,
        dataLevelLength: nil, checksum: nil, dataFin: false
      ).encode(ack64: true, dsn64: false)
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let packet = tcpSegment(wire(71, [], flags: 16, options: options, ack: tcpAck, window: 60000))!
      XCTAssertTrue(c.input(packet, at: now) { _ in true })
      pipe.input(subflow: 1, connection: &c)
    }
    XCTAssertEqual(pipe.bufferedBytes, 0)
  }

  func testAddAddrForgedHmacDropped() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    let forged = MpAddAddr(
      echoing: false, addressId: 9, address: [10, 0, 0, 1], port: nil,
      truncatedHmac: [1, 2, 3, 4, 5, 6, 7, 8])!
    feedControl(&c, body: forged.encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertTrue(pipe.drainControl().isEmpty)
    XCTAssertTrue(pipe.session.advertisedPeerAddresses(for: 9).isEmpty)
  }

  func testAddAddrValidHmacSurfaces() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    XCTAssertTrue(pipe.write([1, 2][...]))
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 4, limit: 1000) { _ in true }, 2)
    // the peer (serverKey) proves toward us (clientKey)
    let hmac = mpAddAddrHmac(
      ownKey: serverKey, peerKey: clientKey, addressId: 9, address: [10, 0, 0, 1], port: nil,
      sha256: TarwinNet.sha256)
    let valid = MpAddAddr(
      echoing: false, addressId: 9, address: [10, 0, 0, 1], port: nil, truncatedHmac: hmac)!
    var body = valid.encode()
    body[0] |= 0x0e
    feedControl(&c, body: body, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.drainControl(), [.addressAdded(id: 9, address: [10, 0, 0, 1], port: nil, echo: false)])
    XCTAssertEqual(pipe.session.advertisedPeerAddresses(for: 9), [
      .init(address: [10, 0, 0, 1], port: 80)
    ])
    XCTAssertTrue(pipe.hasPendingControl(1))
    _ = pipe.service(subflow: 1, connection: &c, at: 6, limit: 0) { _ in false }
    XCTAssertTrue(pipe.hasPendingControl(1))
    var reply: TcpSegment?
    _ = pipe.service(subflow: 1, connection: &c, at: 7, limit: 0) { bytes in
      reply = tcpSegment(bytes)
      return true
    }
    XCTAssertFalse(pipe.hasPendingControl(1))
    XCTAssertEqual(reply?.sequence, 1003)
    guard let option = reply?.options.multipath.first(where: { $0.subtype == 3 }),
      let echo = MpAddAddr.decode(option.body)
    else { return XCTFail("missing ADD_ADDR echo") }
    XCTAssertEqual(echo, MpAddAddr(
      echoing: true, addressId: 9, address: [10, 0, 0, 1], port: nil, truncatedHmac: [])!)
    feedControl(&c, body: echo.encode(), at: 8)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertFalse(pipe.hasPendingControl(1))
  }

  func testAddAddrEchoSurvivesSubflowRemoval() {
    guard var first = openExternal(), var survivor = openExternal() else {
      return XCTFail("no connections")
    }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    let address: [UInt8] = [10, 0, 0, 1]
    let hmac = mpAddAddrHmac(
      ownKey: serverKey, peerKey: clientKey, addressId: 9, address: address, port: nil,
      sha256: TarwinNet.sha256)
    let body = MpAddAddr(
      echoing: false, addressId: 9, address: address, port: nil, truncatedHmac: hmac)!.encode()
    feedControl(&first, body: body, at: 5)
    pipe.input(subflow: 1, connection: &first)
    pipe.removeSubflow(1)
    XCTAssertTrue(pipe.hasPendingControl(2))
    var reply: TcpSegment?
    _ = pipe.service(subflow: 2, connection: &survivor, at: 6, limit: 0) {
      reply = tcpSegment($0)
      return true
    }
    XCTAssertFalse(pipe.hasPendingControl(2))
    XCTAssertTrue(reply?.options.multipath.contains { $0.subtype == 3 } == true)
  }

  func testAuthenticatedAdvertisementIdCannotChangeUntilRemoved() {
    guard var connection = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let first: [UInt8] = [10, 0, 0, 1]
    let second: [UInt8] = [10, 0, 0, 2]
    func advertisement(_ address: [UInt8]) -> [UInt8] {
      let hmac = mpAddAddrHmac(
        ownKey: serverKey, peerKey: clientKey, addressId: 9, address: address, port: nil,
        sha256: TarwinNet.sha256)
      return MpAddAddr(
        echoing: false, addressId: 9, address: address, port: nil, truncatedHmac: hmac)!.encode()
    }
    feedControl(&connection, body: advertisement(first), at: 5)
    pipe.input(subflow: 1, connection: &connection)
    XCTAssertEqual(pipe.drainControl(), [.addressAdded(id: 9, address: first, port: nil, echo: false)])
    feedControl(&connection, body: advertisement(second), at: 6)
    pipe.input(subflow: 1, connection: &connection)
    XCTAssertTrue(pipe.drainControl().isEmpty)
    XCTAssertEqual(pipe.session.advertisedPeerAddresses(for: 9), [.init(address: first, port: 80)])
    feedControl(&connection, body: MpRemoveAddr(addressIds: [3, 9])!.encode(), at: 7)
    pipe.input(subflow: 1, connection: &connection)
    XCTAssertEqual(pipe.drainControl(), [.addressRemoved(ids: [9])])
    XCTAssertTrue(pipe.session.advertisedPeerAddresses(for: 9).isEmpty)
    feedControl(&connection, body: advertisement(second), at: 8)
    pipe.input(subflow: 1, connection: &connection)
    XCTAssertEqual(pipe.drainControl(), [.addressAdded(id: 9, address: second, port: nil, echo: false)])
    XCTAssertEqual(pipe.session.advertisedPeerAddresses(for: 9), [.init(address: second, port: 80)])
  }

  func testAddressControlsKeepNegotiatedTimestamps() {
    guard var connection = openExternal(timestamp: true) else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let address: [UInt8] = [10, 0, 0, 1]
    let hmac = mpAddAddrHmac(
      ownKey: serverKey, peerKey: clientKey, addressId: 9, address: address, port: nil,
      sha256: TarwinNet.sha256)
    let body = MpAddAddr(
      echoing: false, addressId: 9, address: address, port: nil, truncatedHmac: hmac)!.encode()
    feedControl(&connection, body: body, at: 5, timestamp: 52)
    pipe.input(subflow: 1, connection: &connection)
    var reply: TcpSegment?
    _ = pipe.service(subflow: 1, connection: &connection, at: 6, limit: 0) {
      reply = tcpSegment($0)
      return true
    }
    XCTAssertNotNil(reply?.options.timestamp)
    XCTAssertEqual(reply?.options.timestampEcho, 52)
    XCTAssertTrue(reply?.options.multipath.contains { $0.subtype == 3 } == true)

    let v6 = MpAddAddr(
      echoing: false, addressId: 10, address: [UInt8](repeating: 1, count: 16),
      port: 443, truncatedHmac: [UInt8](repeating: 1, count: 8))!.encode()
    var advertisement: TcpSegment?
    XCTAssertTrue(connection.sendMultipathControl(body: v6, at: 7) {
      advertisement = tcpSegment($0)
      return true
    })
    XCTAssertNotNil(advertisement?.options.timestamp)
    XCTAssertEqual(advertisement?.options.multipath.first(where: { $0.subtype == 3 })?.body, v6[...])
    var failure: TcpSegment?
    XCTAssertTrue(connection.sendMultipathFail(dataSequence: 123, at: 8) {
      failure = tcpSegment($0)
      return true
    })
    XCTAssertNotNil(failure?.options.timestamp)
    let option = failure?.options.multipath.first(where: { $0.subtype == 6 })
    XCTAssertEqual(option.flatMap { MpFail.decode($0.body) }?.dataSequence, 123)
  }

  func testSubflowDeathRetransmitsOnSurvivor() {
    guard var c1 = openExternal() else { return XCTFail("no connection") }
    guard var c2 = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    pipe.addSubflow(2, mss: 1000)
    let payload = [UInt8](repeating: 11, count: 300)
    XCTAssertTrue(pipe.write(payload[...]))
    // subflow 1 takes the first chunk onto the wire but the peer never
    // acknowledges: the subflow dies with data in flight
    var wire1 = 0
    _ = pipe.service(subflow: 1, connection: &c1, at: 3, limit: 200) { _ in
      wire1 += 1
      return true
    }
    XCTAssertGreaterThan(wire1, 0)
    pipe.removeSubflow(1)
    // everything — including what subflow 1 carried — must now move on
    // subflow 2: the resilience promise of the mapping layer
    var bytes2: [UInt8] = []
    var rounds = 0
    while rounds < 20 {
      rounds += 1
      _ = pipe.service(subflow: 2, connection: &c2, at: 10 + UInt64(rounds), limit: 1000) { frame in
        if let segment = tcpSegment(frame) { bytes2.append(contentsOf: segment.payload) }
        return true
      }
      if bytes2.count >= payload.count { break }
    }
    XCTAssertEqual(Array(bytes2.prefix(payload.count)), payload)
  }

  func testTcpResetWithMpFailReinjectsUndeliveredData() {
    for tcpAcknowledged in [false, true] {
      guard var failed = openExternal(), var survivor = openExternal() else {
        return XCTFail("no connection")
      }
      var pipe = makePipe()
      pipe.addSubflow(1, mss: 1000, first: true)
      pipe.addSubflow(2, mss: 1000)
      let payload = [UInt8](repeating: 11, count: 40)
      XCTAssertTrue(pipe.write(payload))
      XCTAssertEqual(pipe.service(subflow: 1, connection: &failed, at: 3, limit: 1000) {
        _ in true
      }, payload.count)
      if tcpAcknowledged {
        let dss = DssOption(
          dataAck: clientIdsn, dataSequence: nil, subflowSequence: nil,
          dataLevelLength: nil, checksum: nil, dataFin: false)
          .encode(ack64: true, dsn64: true)
        var options: [UInt8] = [30, UInt8(2 + dss.count)] + dss
        while options.count % 4 != 0 { options.append(1) }
        let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1041, window: 60000))!
        XCTAssertTrue(failed.input(ack, at: 4) { _ in true })
        pipe.input(subflow: 1, connection: &failed)
      }
      let fail = MpFail(dataSequence: clientIdsn).encode()
      var options: [UInt8] = [30, UInt8(2 + fail.count)] + fail
      while options.count % 4 != 0 { options.append(1) }
      let challenge = tcpSegment(wire(72, [], flags: 4, options: options))!
      XCTAssertTrue(failed.input(challenge, at: 5) { _ in true })
      pipe.input(subflow: 1, connection: &failed)
      XCTAssertFalse(pipe.drainControl().contains(.fail))
      let reset = tcpSegment(wire(71, [], flags: 4, options: options))!
      XCTAssertTrue(failed.input(reset, at: 6) { _ in true })
      pipe.input(subflow: 1, connection: &failed)
      XCTAssertTrue(pipe.drainControl().contains(.fail))
      var retransmitted: [UInt8] = []
      XCTAssertEqual(pipe.service(subflow: 2, connection: &survivor, at: 7, limit: 1000) {
        frame in
        if let segment = tcpSegment(frame) { retransmitted.append(contentsOf: segment.payload) }
        return true
      }, payload.count)
      XCTAssertEqual(retransmitted, payload)
    }
  }

  func testAckWithoutDssTriggersFallbackOnInitialSubflow() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 100)[...]))
    _ = pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) { _ in true }
    // peer acknowledges the data with NO multipath option at all — the
    // middlebox-stripping signature of RFC 8684 §3.7
    let stripped = tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!
    XCTAssertTrue(c.input(stripped, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertTrue(pipe.drainControl().contains(.fail))
  }

  func testStrippedDssResetsJoinedSubflowAndReinjects() {
    guard var joined = openExternal(), var survivor = openExternal() else {
      return XCTFail("no connection")
    }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    pipe.input(subflow: 1, connection: &survivor)
    let payload = [UInt8](repeating: 7, count: 100)
    XCTAssertTrue(pipe.write(payload))
    XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: 3, limit: 1000) { _ in true }, 100)
    let stripped = tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!
    XCTAssertTrue(joined.input(stripped, at: 5) { _ in true })
    pipe.input(subflow: 2, connection: &joined)
    XCTAssertTrue(pipe.drainControl().contains(.subflowReset(id: 2, transient: false, reason: 6)))
    var retransmitted: [UInt8] = []
    XCTAssertEqual(pipe.service(subflow: 1, connection: &survivor, at: 6, limit: 1000) { bytes in
      if let segment = tcpSegment(bytes) { retransmitted.append(contentsOf: segment.payload) }
      return true
    }, payload.count)
    XCTAssertEqual(retransmitted, payload)
    _ = pipe.service(subflow: 2, connection: &joined, at: 6, limit: 1000) { _ in false }
    XCTAssertEqual(joined.state, .established)
    XCTAssertTrue(pipe.hasSubflow(2))
    var frames: [[UInt8]] = []
    _ = pipe.service(subflow: 2, connection: &joined, at: 7, limit: 1000) {
      frames.append($0)
      return true
    }
    guard let frame = frames.first, let segment = tcpSegment(frame),
      let option = segment.options.multipath.first(where: { $0.subtype == 8 }),
      let reset = MpTcpRst.decode(option.body[...])
    else { return XCTFail("missing MP_TCPRST") }
    XCTAssertTrue(segment.flags & 4 != 0)
    XCTAssertEqual(reset.reason, 6)
    XCTAssertFalse(reset.transient)
    XCTAssertEqual(joined.state, .reset)
    XCTAssertFalse(pipe.hasSubflow(2))
  }

  func testInitialSubflowStrippingAfterJoinResetsInsteadOfFallingBack() {
    for removeJoined in [false, true] {
      guard var initial = openExternal(), var joined = openExternal() else {
        return XCTFail("no connection")
      }
      var pipe = makePipe()
      pipe.addSubflow(1, mss: 1000, first: true)
      pipe.addSubflow(2, mss: 1000)
      if removeJoined { pipe.removeSubflow(2) }
      let payload = [UInt8](repeating: 7, count: 100)
      XCTAssertTrue(pipe.write(payload))
      XCTAssertEqual(pipe.service(subflow: 1, connection: &initial, at: 3, limit: 1000) { _ in true }, 100)
      let stripped = tcpSegment(wire(71, [], flags: 16, ack: 1101, window: 60000))!
      XCTAssertTrue(initial.input(stripped, at: 5) { _ in true })
      pipe.input(subflow: 1, connection: &initial)
      let events = pipe.drainControl()
      XCTAssertTrue(events.contains(.subflowReset(id: 1, transient: false, reason: 6)))
      XCTAssertFalse(events.contains(.fail))
      if !removeJoined {
        var received: [UInt8] = []
        XCTAssertEqual(pipe.service(subflow: 2, connection: &joined, at: 6, limit: 1000) { frame in
          if let segment = tcpSegment(frame) { received.append(contentsOf: segment.payload) }
          return true
        }, 100)
        XCTAssertEqual(received, payload)
      }
      var frames: [[UInt8]] = []
      _ = pipe.service(subflow: 1, connection: &initial, at: 7, limit: 1000) {
        frames.append($0)
        return true
      }
      guard let frame = frames.first, let reset = tcpSegment(frame) else {
        return XCTFail("missing reset")
      }
      XCTAssertTrue(reset.flags & 4 != 0)
      XCTAssertTrue(reset.options.multipath.contains { $0.subtype == 8 })
      XCTAssertEqual(initial.state, .reset)
    }
  }

  func testAckWithDssConfirmsWithoutFallback() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 100)[...]))
    _ = pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) { _ in true }
    let clientIdsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    let dss = DssOption(
      dataAck: clientIdsn &+ 100, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false)
    let body = dss.encode(ack64: true, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let clean = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1101, window: 60000))!
    XCTAssertTrue(c.input(clean, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertFalse(pipe.drainControl().contains(.fail))
  }

  func testDssWithoutValidDataAckDoesNotConfirmSubflow() {
    let mapping = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 0, checksum: nil, dataFin: false)
      .encode(ack64: false, dsn64: true)
    let truncatedAck: [UInt8] = [0x20, DssOption.flagAckPresent]
    for body in [mapping, truncatedAck] {
      guard var c = openExternal() else { return XCTFail("no connection") }
      var pipe = makePipe()
      pipe.addSubflow(1, mss: 1000, first: true)
      XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 100)[...]))
      _ = pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) { _ in true }
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1101, window: 60000))!
      XCTAssertTrue(c.input(ack, at: 5) { _ in true })
      pipe.input(subflow: 1, connection: &c)
      XCTAssertTrue(pipe.drainControl().contains(.fail))
    }
  }

  /// Checksummed variant of openExternal: SYN/ACK requiring checksums.
  private func openExternalChecksum() -> TcpConnection? {
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256 | MpCapable.flagChecksum, senderKey: serverKey,
      receiverKey: nil, dataLevelLength: nil
    ).encode(role: .synAck, checksum: true)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + synAckBody.count)] + synAckBody
    while options.count % 4 != 0 { options.append(1) }
    let synAckBytes = wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
    guard let synAck = tcpSegment(synAckBytes),
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500),
      var c = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
        multipathKey: clientKey)
    else { return nil }
    guard (c.connect(at: 0) { _ in true }), (c.input(synAck, at: 1) { _ in true }) else {
      return nil
    }
    _ = c.pump(at: 2) { _ in true }
    guard confirmCapable(&c) else { return nil }
    guard c.installScheduler() else { return nil }
    return c
  }

  private func feedInboundChecksummed(
    _ c: inout TcpConnection, seq: UInt32, dsn: UInt64, payload: [UInt8], corrupt: Bool, at: UInt64
  ) {
    var sum = mpDssChecksum(
      dsn: dsn, subflowSequence: seq &- 70, dataLevelLength: UInt16(payload.count), payload: payload)
    if corrupt { sum = sum ^ 0xffff }
    let dss = DssOption(
      dataAck: nil, dataSequence: dsn, subflowSequence: seq &- 70,
      dataLevelLength: UInt16(payload.count), checksum: sum, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(
      wire(seq, payload, flags: 16, options: options, ack: 1001, window: 60000))!
    _ = c.input(segment, at: at) { _ in true }
  }

  func testOutboundMappingCarriesChecksumWhenNegotiated() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    XCTAssertTrue(pipe.write([UInt8](repeating: 7, count: 50)[...]))
    var frames: [[UInt8]] = []
    _ = pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) { frame in
      frames.append(frame)
      return true
    }
    guard let frame = frames.first, let segment = tcpSegment(frame),
      let opt = segment.options.multipath.first(where: { $0.subtype == 2 }),
      let decoded = DssOption.decode(opt.body[...], checksumNegotiated: true),
      let sum = decoded.checksum, let dsn = decoded.dataSequence,
      let ssn = decoded.subflowSequence, let length = decoded.dataLevelLength
    else { return XCTFail("no checksummed mapping on wire") }
    let expect = mpDssChecksum(
      dsn: dsn, subflowSequence: ssn, dataLevelLength: length, payload: Array(segment.payload))
    XCTAssertEqual(sum, expect)
  }

  func testInboundCorruptChecksumNeverIngests() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let payload = [UInt8](repeating: 3, count: 40)
    feedInboundChecksummed(&c, seq: 71, dsn: serverIdsn, payload: payload, corrupt: true, at: 5)
    pipe.input(subflow: 1, connection: &c)
    // corrupt data never reaches the stream
    XCTAssertEqual(pipe.readableBytes, 0)
    XCTAssertEqual(c.readable, 0)
    // Even a later valid segment must not expose bytes from the failed
    // subflow before fallback or teardown resolves the corrupted mapping.
    feedInboundChecksummed(
      &c, seq: 71, dsn: serverIdsn, payload: payload, corrupt: false, at: 6)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)
    XCTAssertEqual(c.readable, 0)
    // and the fallback machine decided: single contiguous subflow means
    // the infinite-mapping fallback surfaces
    XCTAssertTrue(pipe.drainControl().contains(.fail))
  }

  func testChecksumPresenceViolationResetsAndReinjects() {
    for required in [false, true] {
      guard var failed = required ? openExternalChecksum() : openExternal(),
        var survivor = required ? openExternalChecksum() : openExternal()
      else { return XCTFail("no connection") }
      var pipe = makePipe()
      pipe.addSubflow(1, mss: 1000, first: true)
      pipe.addSubflow(2, mss: 1000)
      let outbound: [UInt8] = [4, 5, 6]
      XCTAssertTrue(pipe.write(outbound[...]))
      XCTAssertEqual(pipe.service(subflow: 1, connection: &failed, at: 3, limit: 1000) { _ in true }, 3)
      let payload: [UInt8] = [1, 2, 3]
      let body = DssOption(
        dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1, dataLevelLength: 3,
        checksum: required ? nil : 0x1234, dataFin: false
      ).encode(ack64: false, dsn64: true)
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let segment = tcpSegment(wire(71, payload, flags: 16, options: options, ack: 1001, window: 60000))!
      XCTAssertTrue(failed.input(segment, at: 5) { _ in true })
      pipe.input(subflow: 1, connection: &failed)
      XCTAssertEqual(failed.readable, 0)
      XCTAssertEqual(pipe.readableBytes, 0)
      XCTAssertEqual(failed.writableBytes, 0)
      XCTAssertTrue(pipe.drainControl().contains(.subflowReset(id: 1, transient: false, reason: 1)))
      XCTAssertEqual(pipe.service(subflow: 1, connection: &failed, at: 6, limit: 1000) { _ in false }, 0)
      XCTAssertEqual(failed.state, .established)
      var reinjected: [UInt8] = []
      XCTAssertEqual(pipe.service(subflow: 2, connection: &survivor, at: 7, limit: 1000) { bytes in
        if let frame = tcpSegment(bytes) { reinjected += frame.payload }
        return true
      }, 3)
      XCTAssertEqual(reinjected, outbound)
      var frames: [[UInt8]] = []
      XCTAssertEqual(pipe.service(subflow: 1, connection: &failed, at: 8, limit: 1000) { bytes in
        frames.append(bytes)
        return true
      }, 0)
      guard let frame = frames.first, let reset = tcpSegment(frame),
        let option = reset.options.multipath.first(where: { $0.subtype == 8 }),
        let reason = MpTcpRst.decode(option.body)
      else { return XCTFail("missing MP_TCPRST") }
      XCTAssertEqual(reset.flags & 4, 4)
      XCTAssertEqual(reason.reason, 1)
      XCTAssertEqual(failed.state, .reset)
    }
  }

  func testChecksumPresenceViolationArmsStandaloneReset() {
    for payload in [[], [UInt8](arrayLiteral: 1, 2, 3)] {
      guard var connection = openExternalChecksum() else { return XCTFail("no connection") }
      let body = DssOption(
        dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1, dataLevelLength: 3,
        checksum: nil, dataFin: false
      ).encode(ack64: false, dsn64: true)
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let bad = tcpSegment(wire(71, payload, flags: 16, options: options, ack: 1001, window: 60000))!
      XCTAssertTrue(connection.input(bad, at: 5) { _ in true })
      XCTAssertEqual(connection.readable, 0)
      XCTAssertEqual(connection.writableBytes, 0)
      XCTAssertEqual(connection.nextDeadline, 5)
      feedInboundChecksummed(
        &connection, seq: 71, dsn: serverIdsn, payload: [1, 2, 3], corrupt: false, at: 6)
      XCTAssertEqual(connection.readable, 0)
      XCTAssertFalse(connection.pump(at: 7) { _ in false })
      var resetBytes: [UInt8] = []
      XCTAssertTrue(connection.pump(at: 8) { resetBytes = $0; return true })
      guard let reset = tcpSegment(resetBytes),
        let option = reset.options.multipath.first(where: { $0.subtype == 8 }),
        let reason = MpTcpRst.decode(option.body)
      else { return XCTFail("missing MP_TCPRST") }
      XCTAssertEqual(reset.flags & 4, 4)
      XCTAssertEqual(reason.reason, 1)
      XCTAssertEqual(connection.state, .reset)
    }
  }

  func testMultiSubflowChecksumFailureResetsWithExactMpFail() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    let payload = [UInt8](repeating: 3, count: 40)
    feedInboundChecksummed(&c, seq: 71, dsn: serverIdsn, payload: payload, corrupt: true, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)
    XCTAssertTrue(pipe.drainControl().contains(.fail))

    var frames: [[UInt8]] = []
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) { frame in
      frames.append(frame)
      return true
    }, 0)
    XCTAssertEqual(c.state, .reset)
    guard let frame = frames.first, let segment = tcpSegment(frame) else {
      return XCTFail("no reset frame")
    }
    XCTAssertTrue(segment.flags & 0x04 != 0)
    guard let opt = segment.options.multipath.first(where: { $0.subtype == 6 }),
      let decoded = MpFail.decode(opt.body[...])
    else { return XCTFail("reset lacks MP_FAIL") }
    XCTAssertEqual(decoded.dataSequence, serverIdsn)
  }

  func testSingleSubflowChecksumFailureSendsRetryableMpFailAck() {
    for first in [true, false] {
      guard var c = openExternalChecksum() else { return XCTFail("no connection") }
      var pipe = makePipe()
      pipe.addSubflow(1, mss: 1000, first: first)
      feedInboundChecksummed(&c, seq: 71, dsn: serverIdsn, payload: [1, 2, 3], corrupt: true, at: 5)
      pipe.input(subflow: 1, connection: &c)
      var rejected: [[UInt8]] = []
      _ = pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) {
        rejected.append($0)
        return false
      }
      XCTAssertEqual(rejected.count, 1)
      XCTAssertEqual(c.state, .established)
      var sent: [[UInt8]] = []
      _ = pipe.service(subflow: 1, connection: &c, at: 7, limit: 1000) {
        sent.append($0)
        return true
      }
      guard let frame = sent.first, let segment = tcpSegment(frame),
        let option = segment.options.multipath.first(where: { $0.subtype == 6 }),
        let failure = MpFail.decode(option.body[...])
      else { return XCTFail("missing MP_FAIL ACK") }
      XCTAssertEqual(segment.flags & 0x14, 0x10)
      XCTAssertEqual(failure.dataSequence, serverIdsn)
      XCTAssertEqual(c.state, .established)
      XCTAssertEqual(pipe.readableBytes, 0)
    }
  }

  func testSingleSubflowMpFailRetransmitsUntilReverseFail() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    feedInboundChecksummed(&c, seq: 71, dsn: serverIdsn, payload: [1, 2, 3], corrupt: true, at: 5)
    pipe.input(subflow: 1, connection: &c)
    var sent: [[UInt8]] = []
    _ = pipe.service(subflow: 1, connection: &c, at: 7, limit: 1000) {
      sent.append($0)
      return true
    }
    XCTAssertEqual(sent.count, 1)

    var early: [[UInt8]] = []
    _ = pipe.service(subflow: 1, connection: &c, at: 1_000_000_006, limit: 1000) {
      early.append($0)
      return true
    }
    XCTAssertEqual(early.count, 0)
    _ = pipe.service(subflow: 1, connection: &c, at: 1_000_000_007, limit: 1000) {
      sent.append($0)
      return true
    }
    XCTAssertEqual(sent.count, 2)
    early.removeAll()
    _ = pipe.service(subflow: 1, connection: &c, at: 3_000_000_006, limit: 1000) {
      early.append($0)
      return true
    }
    XCTAssertEqual(early.count, 0)
    _ = pipe.service(subflow: 1, connection: &c, at: 3_000_000_007, limit: 1000) {
      sent.append($0)
      return true
    }
    XCTAssertEqual(sent.count, 3)

    let reverseDsn = clientIdsn
    let body = MpFail(dataSequence: reverseDsn).encode()
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let reverse = tcpSegment(wire(74, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(reverse, at: 3_000_000_008) { _ in true })
    pipe.input(subflow: 1, connection: &c)

    var afterReverse: [[UInt8]] = []
    _ = pipe.service(subflow: 1, connection: &c, at: 9_000_000_008, limit: 1000) {
      afterReverse.append($0)
      return true
    }
    XCTAssertEqual(afterReverse.count, 0)
  }

  func testChecksumFailureDiscardsBufferedSuffixAcrossSubflows() {
    guard var failed = openExternalChecksum(), var survivor = openExternalChecksum() else {
      return XCTFail("no connection")
    }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    feedInboundChecksummed(
      &survivor, seq: 71, dsn: serverIdsn &+ 3, payload: [7, 8, 9], corrupt: false, at: 3)
    pipe.input(subflow: 2, connection: &survivor)
    XCTAssertEqual(pipe.readableBytes, 0)
    feedInboundChecksummed(
      &failed, seq: 71, dsn: serverIdsn &+ 4, payload: [8, 9], corrupt: true, at: 4)
    pipe.input(subflow: 1, connection: &failed)
    feedInboundChecksummed(
      &survivor, seq: 74, dsn: serverIdsn, payload: [1, 2, 3], corrupt: false, at: 5)
    pipe.input(subflow: 2, connection: &survivor)
    XCTAssertEqual(pipe.read(upTo: 10), [1, 2, 3, 7])
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 4)
    feedInboundChecksummed(
      &survivor, seq: 77, dsn: serverIdsn &+ 4, payload: [8, 9], corrupt: false, at: 6)
    pipe.input(subflow: 2, connection: &survivor)
    XCTAssertEqual(pipe.read(upTo: 10), [8, 9])
  }

  func testMpFailResetBackpressureRetriesBeforeLocalClose() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    feedInboundChecksummed(
      &c, seq: 71, dsn: serverIdsn, payload: [UInt8](repeating: 3, count: 40), corrupt: true, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(
      pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) { _ in false }, 0)
    XCTAssertNotEqual(c.state, .reset)
    var emitted = false
    XCTAssertEqual(
      pipe.service(subflow: 1, connection: &c, at: 7, limit: 1000) { _ in
        emitted = true
        return true
      }, 0)
    XCTAssertTrue(emitted)
    XCTAssertEqual(c.state, .reset)
  }

  func testInboundValidChecksumIngests() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let payload = [UInt8](repeating: 3, count: 40)
    feedInboundChecksummed(&c, seq: 71, dsn: serverIdsn, payload: payload, corrupt: false, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 40)
    XCTAssertEqual(pipe.read(upTo: 40), payload)
    XCTAssertFalse(pipe.drainControl().contains(.fail))
  }

  func testChecksumFailureExpandsShortDsnAgainstSessionAck() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    let dsn = serverIdsn &+ 0x1_0000_0000
    c.overrideDataAck(dsn)
    let payload: [UInt8] = [3, 4]
    let checksum = mpDssChecksum(
      dsn: dsn, subflowSequence: 1, dataLevelLength: 2, payload: payload) ^ 0xffff
    let body = DssOption(
      dataAck: nil, dataSequence: dsn, subflowSequence: 1,
      dataLevelLength: 2, checksum: checksum, dataFin: false
    ).encode(ack64: false, dsn64: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(
      wire(71, payload, flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    XCTAssertEqual(c.drainMultipathChecksumFailures(), [dsn])
    XCTAssertEqual(c.readable, 0)
  }

  func testControlEventsIgnoreUnknownAddressRemoval() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    let prio = MpPrio(backup: true).encode()
    let remove = MpRemoveAddr(addressIds: [3])!.encode()
    var options: [UInt8] = []
    for body in [prio, remove] {
      options += [30, UInt8(2 + body.count)] + body
    }
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    let events = pipe.drainControl()
    XCTAssertEqual(events, [.priority(backup: true)])
    XCTAssertTrue(pipe.drainControl().isEmpty)
  }

  func testAddressRemovalFiltersUnknownIdsWithoutClosingLiveSubflow() {
    guard var connection = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let subflow = MpSession.Subflow(
      local: connection.path.local, remote: connection.path.remote,
      localPort: connection.path.localPort, remotePort: connection.path.remotePort,
      localAddressId: 0, remoteAddressId: 7, active: true)
    XCTAssertTrue(pipe.attachSessionSubflow(subflow, id: 1))
    feedControl(&connection, body: MpRemoveAddr(addressIds: [3, 7, 7])!.encode(), at: 5)
    pipe.input(subflow: 1, connection: &connection)
    XCTAssertEqual(pipe.drainControl(), [.addressRemoved(ids: [7])])
    XCTAssertEqual(pipe.session.subflowCount, 1)
    XCTAssertEqual(pipe.session.observedPeerAddresses(for: 7), [subflow.remote])
    XCTAssertTrue(pipe.hasPendingControl(1))
    _ = pipe.service(subflow: 1, connection: &connection, at: 6, limit: 0) { _ in false }
    XCTAssertTrue(pipe.hasPendingControl(1))
    var probe: TcpSegment?
    _ = pipe.service(subflow: 1, connection: &connection, at: 7, limit: 0) {
      probe = tcpSegment($0)
      return true
    }
    XCTAssertFalse(pipe.hasPendingControl(1))
    XCTAssertEqual(probe?.sequence, 1000)
    XCTAssertEqual(connection.state, .established)
    feedControl(&connection, body: MpRemoveAddr(addressIds: [7])!.encode(), at: 8)
    pipe.input(subflow: 1, connection: &connection)
    XCTAssertTrue(pipe.drainControl().isEmpty)
  }

  func testRemovalProbeDisarmsWhenPathAlreadyReset() {
    guard var connection = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let subflow = MpSession.Subflow(
      local: connection.path.local, remote: connection.path.remote,
      localPort: connection.path.localPort, remotePort: connection.path.remotePort,
      localAddressId: 0, remoteAddressId: 7, active: true)
    XCTAssertTrue(pipe.attachSessionSubflow(subflow, id: 1))
    feedControl(&connection, body: MpRemoveAddr(addressIds: [7])!.encode(), at: 5)
    pipe.input(subflow: 1, connection: &connection)
    XCTAssertTrue(pipe.hasPendingControl(1))
    connection.abort()
    var emitted = false
    _ = pipe.service(subflow: 1, connection: &connection, at: 6, limit: 0) { _ in
      emitted = true
      return true
    }
    XCTAssertFalse(emitted)
    XCTAssertFalse(pipe.hasPendingControl(1))
  }

  func testRemoveAddrProbesEveryMatchingSubflowOnly() {
    guard var first = openExternal(), var second = openExternal(), var other = openExternal()
    else { return XCTFail("no connections") }
    var pipe = makePipe()
    for (id, peerId) in [(UInt64(1), UInt8(7)), (2, 7), (3, 8)] {
      pipe.addSubflow(id, mss: 1000, first: id == 1)
      let subflow = MpSession.Subflow(
        local: first.path.local, remote: first.path.remote,
        localPort: first.path.localPort + UInt16(id), remotePort: first.path.remotePort,
        localAddressId: 0, remoteAddressId: peerId, active: true)
      XCTAssertTrue(pipe.attachSessionSubflow(subflow, id: id))
    }
    feedControl(&first, body: MpRemoveAddr(addressIds: [7])!.encode(), at: 5)
    pipe.input(subflow: 1, connection: &first)
    XCTAssertTrue(pipe.hasPendingControl(1))
    XCTAssertTrue(pipe.hasPendingControl(2))
    XCTAssertFalse(pipe.hasPendingControl(3))
    var probes = 0
    _ = pipe.service(subflow: 1, connection: &first, at: 6, limit: 0) { _ in
      probes += 1
      return true
    }
    _ = pipe.service(subflow: 2, connection: &second, at: 6, limit: 0) { _ in
      probes += 1
      return true
    }
    _ = pipe.service(subflow: 3, connection: &other, at: 6, limit: 0) { _ in
      XCTFail("unaffected path emitted a probe")
      return true
    }
    XCTAssertEqual(probes, 2)
    XCTAssertEqual(pipe.session.subflowCount, 3)
  }

  func testPipeFinCompletes() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000)
    feedInbound(&c, seq: 71, dsn: serverIdsn, payload: [UInt8](repeating: 9, count: 50), fin: true, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertTrue(pipe.finished)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 51)
  }

  func testStandaloneDataFinWaitsForTcpFinAcknowledgment() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    let dsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    XCTAssertTrue(c.assignMapping(dsn: dsn, payloadBytes: 0, fin: true))
    XCTAssertTrue(c.finish(at: 3) { _ in true })
    let noProgress = tcpSegment(wire(71, [], flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(noProgress, at: 4) { _ in true })
    XCTAssertTrue(c.drainMultipathSubflowAcked().isEmpty)
    let finAck = tcpSegment(wire(71, [], flags: 16, ack: 1002, window: 60000))!
    XCTAssertTrue(c.input(finAck, at: 5) { _ in true })
    XCTAssertEqual(c.drainMultipathSubflowAcked(), [dsn])
    XCTAssertTrue(c.drainMultipathSubflowAcked().isEmpty)
  }

  func testDataFinWithPayloadOnlyNeedsPayloadTcpAcknowledgment() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    let dsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1
    XCTAssertTrue(c.assignMapping(dsn: dsn, payloadBytes: 3, fin: true))
    XCTAssertEqual(c.write([1, 2, 3][...], at: 3) { _ in true }, 3)
    let ack = tcpSegment(wire(71, [], flags: 16, ack: 1004, window: 60000))!
    XCTAssertTrue(c.input(ack, at: 4) { _ in true })
    XCTAssertEqual(c.drainMultipathSubflowAcked(), [dsn])
    XCTAssertTrue(c.drainMultipathSubflowAcked().isEmpty)
  }

  func testMissingDataAckStartsInfiniteMappingThenStopsMultipathOptions() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    XCTAssertTrue(pipe.write([UInt8](repeating: 1, count: 10)[...]))
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 3, limit: 1000) { _ in true }, 10)

    let strippedAck = tcpSegment(wire(71, [], flags: 16, ack: 1011, window: 60000))!
    XCTAssertTrue(c.input(strippedAck, at: 4) { _ in true })
    pipe.input(subflow: 1, connection: &c)

    XCTAssertTrue(pipe.write([UInt8](repeating: 2, count: 5)[...]))
    var frames: [[UInt8]] = []
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 5, limit: 1000) { frame in
      frames.append(frame)
      return true
    }, 5)
    guard let frame = frames.last, let segment = tcpSegment(frame),
      let option = segment.options.multipath.first(where: { $0.subtype == 2 }),
      let infinite = DssOption.decode(option.body[...], checksumNegotiated: false)
    else { return XCTFail("missing infinite fallback mapping") }
    XCTAssertEqual(infinite.dataSequence, clientIdsn)
    XCTAssertEqual(infinite.subflowSequence, 1)
    XCTAssertEqual(infinite.dataLevelLength, 0)
    XCTAssertFalse(infinite.dataFin)

    let acked = tcpSegment(wire(71, [], flags: 16, ack: 1016, window: 60000))!
    XCTAssertTrue(c.input(acked, at: 6) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.bufferedBytes, 0)

    XCTAssertTrue(pipe.write([UInt8](repeating: 3, count: 5)[...]))
    frames.removeAll()
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 7, limit: 1000) { frame in
      frames.append(frame)
      return true
    }, 5)
    guard let last = frames.last, let plain = tcpSegment(last) else {
      return XCTFail("missing post-fallback data")
    }
    XCTAssertNil(plain.options.multipath.first(where: { $0.subtype == 2 }))
  }

  func testInboundInfiniteMappingAcceptsPlainTcpAndStopsDataAcks() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let infinite = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 0, checksum: 0, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + infinite.count)] + infinite
    while options.count % 4 != 0 { options.append(1) }
    let first = tcpSegment(
      wire(71, [1, 2, 3], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(first, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.read(upTo: 10), [1, 2, 3])
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 3)

    var acknowledgments: [TcpSegment] = []
    XCTAssertTrue(c.pump(at: 6) { frame in
      acknowledgments.append(tcpSegment(frame)!)
      return true
    })
    guard let acknowledgment = acknowledgments.last else { return XCTFail("missing ACK") }
    XCTAssertNil(acknowledgment.options.multipath.first(where: { $0.subtype == 2 }))

    let outOfOrder = tcpSegment(wire(75, [5], flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(outOfOrder, at: 7) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)
    let hole = tcpSegment(wire(74, [4], flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(hole, at: 8) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.read(upTo: 10), [4, 5])
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 5)

    let fin = tcpSegment(wire(76, [], flags: 17, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(fin, at: 9) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertTrue(pipe.finished)
    XCTAssertEqual(pipe.dataAckPosition, serverIdsn &+ 6)
  }

  func testInboundInfiniteMappingKeepsOneSubflowAndResetsTheRest() {
    guard var carrying = openExternalChecksum(), var extra = openExternalChecksum() else {
      return XCTFail("no connection")
    }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    pipe.addSubflow(2, mss: 1000)
    let infinite = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 0, checksum: 0, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + infinite.count)] + infinite
    while options.count % 4 != 0 { options.append(1) }
    let first = tcpSegment(
      wire(71, [1, 2, 3], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(carrying.input(first, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &carrying)

    XCTAssertTrue(pipe.fellBackToTcp)
    XCTAssertEqual(pipe.read(upTo: 10), [1, 2, 3])
    XCTAssertTrue(pipe.hasPendingControl(2))

    // Reset publication is retryable: backpressure must not strand the extra
    // subflow half-open, and success closes exactly that subflow.
    XCTAssertEqual(pipe.service(subflow: 2, connection: &extra, at: 6, limit: 1000) { _ in false }, 0)
    XCTAssertEqual(extra.state, .established)
    var resets: [TcpSegment] = []
    XCTAssertEqual(pipe.service(subflow: 2, connection: &extra, at: 7, limit: 1000) { frame in
      resets.append(tcpSegment(frame)!)
      return true
    }, 0)
    XCTAssertEqual(extra.state, .reset)
    XCTAssertEqual((resets.last?.flags ?? 0) & 4, 4)
    XCTAssertNil(resets.last?.options.multipath.first(where: { $0.subtype == 2 }))

    // The carrying subflow remains the sole data path and starts its own
    // infinite-mapping signaling normally.
    XCTAssertTrue(pipe.write([UInt8](repeating: 9, count: 3)[...]))
    var frames: [[UInt8]] = []
    XCTAssertEqual(pipe.service(subflow: 1, connection: &carrying, at: 8, limit: 1000) { frame in
      frames.append(frame)
      return true
    }, 3)
    guard let dataFrame = frames.last, let data = tcpSegment(dataFrame),
      let option = data.options.multipath.first(where: { $0.subtype == 2 }),
      let outbound = DssOption.decode(option.body[...], checksumNegotiated: true)
    else { return XCTFail("missing survivor infinite mapping") }
    XCTAssertEqual(outbound.dataLevelLength, 0)
  }

  func testInboundMpFailAnswersReverseAndFallsBackBehindInfiniteMapping() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    feedControl(&c, body: MpFail(dataSequence: serverIdsn).encode(), at: 5)
    pipe.input(subflow: 1, connection: &c)

    var frames: [[UInt8]] = []
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) { frame in
      frames.append(frame)
      return true
    }, 0)
    guard let responseFrame = frames.first, let response = tcpSegment(responseFrame),
      let responseOption = response.options.multipath.first(where: { $0.subtype == 6 }),
      let reverse = MpFail.decode(responseOption.body[...])
    else { return XCTFail("missing reverse MP_FAIL") }
    XCTAssertEqual(response.flags & 0x14, 0x10)
    XCTAssertEqual(reverse.dataSequence, clientIdsn)

    XCTAssertTrue(pipe.write([UInt8](repeating: 4, count: 6)[...]))
    frames.removeAll()
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 7, limit: 1000) { frame in
      frames.append(frame)
      return true
    }, 6)
    guard let dataFrame = frames.last, let data = tcpSegment(dataFrame),
      let dssOption = data.options.multipath.first(where: { $0.subtype == 2 }),
      let infinite = DssOption.decode(dssOption.body[...], checksumNegotiated: true)
    else { return XCTFail("missing infinite mapping after MP_FAIL") }
    XCTAssertEqual(infinite.dataSequence, clientIdsn)
    XCTAssertEqual(infinite.subflowSequence, 1)
    XCTAssertEqual(infinite.dataLevelLength, 0)
    XCTAssertEqual(infinite.checksum, 0)
  }

  func testChecksumFailureCompletesBehindReverseFailAndInfiniteMapping() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    feedInboundChecksummed(&c, seq: 71, dsn: serverIdsn, payload: [1, 2, 3], corrupt: true, at: 5)
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)

    var frames: [[UInt8]] = []
    _ = pipe.service(subflow: 1, connection: &c, at: 6, limit: 1000) { frame in
      frames.append(frame)
      return true
    }
    guard let failFrame = frames.first, let failSegment = tcpSegment(failFrame),
      failSegment.options.multipath.contains(where: { $0.subtype == 6 })
    else { return XCTFail("missing checksum MP_FAIL") }

    feedControl(&c, body: MpFail(dataSequence: clientIdsn).encode(), at: 7)
    pipe.input(subflow: 1, connection: &c)
    let infinite = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 0, checksum: 0, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + infinite.count)] + infinite
    while options.count % 4 != 0 { options.append(1) }
    let repaired = tcpSegment(
      wire(71, [1, 2, 3], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(repaired, at: 8) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.read(upTo: 10), [1, 2, 3])

    XCTAssertTrue(pipe.write([UInt8](repeating: 9, count: 4)[...]))
    frames.removeAll()
    XCTAssertEqual(pipe.service(subflow: 1, connection: &c, at: 9, limit: 1000) { frame in
      frames.append(frame)
      return true
    }, 4)
    guard let dataFrame = frames.last, let data = tcpSegment(dataFrame),
      let dssOption = data.options.multipath.first(where: { $0.subtype == 2 }),
      let outbound = DssOption.decode(dssOption.body[...], checksumNegotiated: true)
    else { return XCTFail("missing outbound infinite mapping") }
    XCTAssertEqual(outbound.dataLevelLength, 0)
    XCTAssertEqual(outbound.checksum, 0)
  }


  func testSpanningChecksumMappingReassemblesBeforeValidation() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let payload: [UInt8] = [1, 2, 3, 4, 5]
    let sum = mpDssChecksum(
      dsn: serverIdsn, subflowSequence: 1, dataLevelLength: UInt16(payload.count), payload: payload)
    let dss = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: UInt16(payload.count), checksum: sum, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + dss.count)] + dss
    while options.count % 4 != 0 { options.append(1) }
    let first = tcpSegment(
      wire(71, [1, 2], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(first, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)

    let rest = tcpSegment(wire(73, [3, 4, 5], flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(rest, at: 6) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.read(upTo: 10), payload)
  }


  func testSpanningChecksumMappingReassemblesOutOfOrderFragments() {
    guard var c = openExternalChecksum() else { return XCTFail("no connection") }
    var pipe = makePipe()
    pipe.addSubflow(1, mss: 1000, first: true)
    let payload: [UInt8] = [1, 2, 3, 4, 5]
    let sum = mpDssChecksum(
      dsn: serverIdsn, subflowSequence: 1, dataLevelLength: UInt16(payload.count), payload: payload)
    let dss = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: UInt16(payload.count), checksum: sum, dataFin: false
    ).encode(ack64: false, dsn64: true)
    var options: [UInt8] = [30, UInt8(2 + dss.count)] + dss
    while options.count % 4 != 0 { options.append(1) }
    let first = tcpSegment(
      wire(71, [1, 2], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(first, at: 5) { _ in true })
    pipe.input(subflow: 1, connection: &c)

    let tail = tcpSegment(wire(74, [4, 5], flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(tail, at: 6) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.readableBytes, 0)

    let hole = tcpSegment(wire(73, [3], flags: 16, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(hole, at: 7) { _ in true })
    pipe.input(subflow: 1, connection: &c)
    XCTAssertEqual(pipe.read(upTo: 10), payload)
  }

  func testPipeSendBufferCannotOutrunFixedMemory() {
    var pipe = makePipe()
    XCTAssertFalse(pipe.setSendBufferLimit(MpPipeScheduler.byteCapacity + 1))
    XCTAssertTrue(pipe.setSendBufferLimit(MpPipeScheduler.byteCapacity))
    XCTAssertTrue(pipe.setSendBufferLimit(0))
  }

  func testPipeKeepsEarlyBackupMarkingAcrossRegistration() {
    var pipe = makePipe()
    pipe.setBackup(7, true)
    XCTAssertTrue(pipe.isBackup(7))
    XCTAssertTrue(pipe.addSubflow(7, mss: 1000))
    XCTAssertTrue(pipe.isBackup(7))
    pipe.setBackup(7, false)
    XCTAssertFalse(pipe.isBackup(7))
  }

  func testPipeSchedulerReusesFixedRingAcrossAcknowledgments() {
    guard let fixture = standaloneScheduler() else { return XCTFail("no scheduler memory") }
    defer { withExtendedLifetime(fixture.owner) {} }
    var scheduler = fixture.scheduler
    XCTAssertTrue(scheduler.addSubflow(1, mss: 1000))
    let rounds = MpPipeScheduler.byteCapacity / 1024 + 2
    for round in 0..<rounds {
      let byte = UInt8(truncatingIfNeeded: round)
      let piece = [UInt8](repeating: byte, count: 1024)
      XCTAssertTrue(scheduler.write(piece[...]))
      guard let assignment = scheduler.assignment(subflow: 1, limit: piece.count)
      else { return XCTFail("fixed ring stopped scheduling settled data") }
      XCTAssertEqual(assignment.payload.count, piece.count)
      XCTAssertEqual(assignment.payload[0], byte)
      XCTAssertEqual(assignment.payload[assignment.payload.count - 1], byte)
      scheduler.chunkAcknowledged(dsn: assignment.mapping.dsn, subflow: 1)
      XCTAssertTrue(scheduler.dataAck(assignment.mapping.end))
    }
    XCTAssertEqual(scheduler.bufferedBytes, 0)
  }

  func testPipeSchedulerSplitWriteCrossesRingWrapAtomically() {
    guard let fixture = standaloneScheduler(sendBytes: 16) else { return XCTFail("no scheduler memory") }
    defer { withExtendedLifetime(fixture.owner) {} }
    var scheduler = fixture.scheduler
    XCTAssertTrue(scheduler.addSubflow(1, mss: 1000))

    // Settle ten bytes so the fixed send ring's write cursor is ten bytes
    // from its end. The split write below then crosses the ring wrap.
    XCTAssertTrue(scheduler.write([UInt8](repeating: 0, count: 10)[...]))
    guard let initial = scheduler.assignment(subflow: 1, limit: 10)
    else { return XCTFail("initial wrap-positioning write did not schedule") }
    scheduler.chunkAcknowledged(dsn: initial.mapping.dsn, subflow: 1)
    XCTAssertTrue(scheduler.dataAck(initial.mapping.end))
    XCTAssertEqual(scheduler.bufferedBytes, 0)

    let first: [UInt8] = [1, 2, 3, 4]
    let second: [UInt8] = [5, 6, 7, 8]
    first.withUnsafeBytes { firstBytes in
      second.withUnsafeBytes { secondBytes in
        XCTAssertTrue(scheduler.write(TcpPayload(PacketBytes(firstBytes), PacketBytes(secondBytes))))
      }
    }
    XCTAssertEqual(scheduler.bufferedBytes, 8)

    guard let across = scheduler.assignment(subflow: 1, limit: 8)
    else { return XCTFail("split write did not schedule") }
    XCTAssertEqual(across.payload.count, 6)
    var acrossBytes: [UInt8] = []
    for index in 0..<across.payload.count { acrossBytes.append(across.payload[index]) }
    XCTAssertEqual(acrossBytes, [1, 2, 3, 4, 5, 6])

    guard let tail = scheduler.assignment(subflow: 1, limit: 8)
    else { return XCTFail("wrapped split tail did not schedule") }
    XCTAssertEqual(tail.payload.count, 2)
    XCTAssertEqual(tail.payload[0], 7)
    XCTAssertEqual(tail.payload[1], 8)

    // Admission is still all-or-none for a split logical write: capacity
    // refusal changes neither the occupied bytes nor the schedulable tail.
    let occupied = scheduler.bufferedBytes
    let extraFirst: [UInt8] = [9, 9, 9, 9, 9]
    let extraSecond: [UInt8] = [9, 9, 9, 9]
    extraFirst.withUnsafeBytes { firstBytes in
      extraSecond.withUnsafeBytes { secondBytes in
        XCTAssertFalse(scheduler.write(TcpPayload(PacketBytes(firstBytes), PacketBytes(secondBytes))))
      }
    }
    XCTAssertEqual(scheduler.bufferedBytes, occupied)
    XCTAssertNil(scheduler.assignment(subflow: 1, limit: 8))
  }

  func testPipeSchedulerRollbackReusesUnsentTail() {
    guard let fixture = standaloneScheduler() else { return XCTFail("no scheduler memory") }
    defer { withExtendedLifetime(fixture.owner) {} }
    var scheduler = fixture.scheduler
    XCTAssertTrue(scheduler.addSubflow(1, mss: 1000))
    let original = [UInt8](repeating: 7, count: 100)
    XCTAssertTrue(scheduler.write(original[...]))
    guard let first = scheduler.assignment(subflow: 1, limit: original.count)
    else { return XCTFail("initial tail was not schedulable") }
    scheduler.subflowFailed(1)
    XCTAssertTrue(scheduler.discardUnassignedTail(original.count))
    XCTAssertEqual(scheduler.bufferedBytes, 0)
    XCTAssertEqual(scheduler.nextDataSequence, first.mapping.dsn)

    let replacement = [UInt8](repeating: 9, count: original.count)
    XCTAssertTrue(scheduler.write(replacement[...]))
    guard let second = scheduler.assignment(subflow: 1, limit: replacement.count)
    else { return XCTFail("rolled-back tail did not schedule again") }
    XCTAssertEqual(second.mapping.dsn, first.mapping.dsn)
    XCTAssertEqual(second.payload.count, replacement.count)
    XCTAssertEqual(second.payload[0], replacement[0])
    XCTAssertEqual(second.payload[second.payload.count - 1], replacement[replacement.count - 1])
  }

  func testPipePendingPayloadReconstructsAcrossShortening() {
    guard let fixture = standaloneScheduler() else { return XCTFail("no scheduler memory") }
    defer { withExtendedLifetime(fixture.owner) {} }
    var scheduler = fixture.scheduler
    XCTAssertTrue(scheduler.addSubflow(1, mss: 1000))
    let original: [UInt8] = [1, 2, 3, 4]
    XCTAssertTrue(scheduler.write(original[...]))
    guard let assigned = scheduler.assignment(subflow: 1, limit: original.count)
    else { return XCTFail("nothing schedulable") }
    guard let reconstructed = scheduler.payloadView(for: assigned.mapping)
    else { return XCTFail("issued payload was not reconstructable") }
    XCTAssertEqual(reconstructed.count, original.count)
    for index in original.indices { XCTAssertEqual(reconstructed[index], original[index]) }

    guard let shortened = scheduler.shortenUnsent(assigned.mapping, to: 2),
      let shortenedPayload = scheduler.payloadView(for: shortened)
    else { return XCTFail("shortened payload was not reconstructable") }
    XCTAssertEqual(shortened.payloadBytes, 2)
    XCTAssertEqual(shortenedPayload.count, 2)
    XCTAssertEqual(shortenedPayload[0], 1)
    XCTAssertEqual(shortenedPayload[1], 2)
    XCTAssertNil(scheduler.payloadView(for: assigned.mapping))
  }

}
