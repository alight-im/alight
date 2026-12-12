import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpMptcpTests: XCTestCase {
  private let responderKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private func mpSynAck() -> [UInt8] {
    // SYN/ACK with MSS + MP_CAPABLE (responder key)
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: responderKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4]
    options += [30, UInt8(2 + body.count)] + body
    // pad to 4-byte alignment: 4 + 12 = 16 already aligned
    return wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
  }
  private final class Box {
    var connection: TcpConnection?
    var synOut: [UInt8] = []
  }
  private func open(_ box: Box, multipathKey: UInt64?) {
    let synAckBytes = mpSynAck()
    let synAck = tcpSegment(synAckBytes)!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    box.connection = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3,
      multipathKey: multipathKey)!
    XCTAssertTrue(box.connection?.connect(at: 0) { box.synOut = $0; return true } == true)
    XCTAssertTrue(box.connection?.input(synAck, at: 1) { _ in true } == true)
  }

  func testSynCarriesMpCapableWhenNegotiating() {
    let box = Box()
    open(box, multipathKey: 0x1111_2222_3333_4444)
    guard let syn = tcpSegment(box.synOut) else { return XCTFail("syn decode") }
    XCTAssertEqual(syn.options.multipath.count, 1)
    XCTAssertEqual(syn.options.multipath[0].subtype, 0)
    let capable = MpCapable.decode(syn.options.multipath[0].body)
    XCTAssertEqual(capable?.version, 1)
    XCTAssertNotNil(capable)
  }

  func testHandshakeNegotiatesAndThirdAckCarriesBothKeys() {
    let box = Box()
    open(box, multipathKey: 0x1111_2222_3333_4444)
    guard box.connection != nil else { return XCTFail() }
    XCTAssertEqual(box.connection?.multipathOutcome, .capable(checksum: false))
    // the pure ACK completing the handshake carries the negotiated option
    var ackOut: [UInt8] = []
    XCTAssertTrue(box.connection?.pump(at: 2) { ackOut = $0; return true } == true)
    guard !ackOut.isEmpty, let ack = tcpSegment(ackOut) else {
      return XCTFail("no handshake ack emitted")
    }
    let mp = ack.options.multipath.first(where: { $0.subtype == 0 })
    XCTAssertNotNil(mp)
    guard let body = mp?.body, let capable = MpCapable.decode(body) else {
      return XCTFail("no MP_CAPABLE in third ack")
    }
    XCTAssertEqual(capable.senderKey, 0x1111_2222_3333_4444)
    XCTAssertEqual(capable.receiverKey, responderKey)
    // exactly one such option, exactly once: a later pure ack carries none
    var later: [[UInt8]] = []
    _ = box.connection?.pump(at: 3) { later.append($0); return true }
    for bytes in later {
      if let seg = tcpSegment(bytes) {
        XCTAssertTrue(seg.options.multipath.isEmpty)
      }
    }
  }

  func testNoMultipathKeyNoOptionsAnywhere() {
    let box = Box()
    open(box, multipathKey: nil)
    guard box.connection != nil else { return XCTFail() }
    guard let syn = tcpSegment(box.synOut) else { return XCTFail() }
    XCTAssertTrue(syn.options.multipath.isEmpty)
    XCTAssertNil(box.connection?.multipathOutcome)
    var ackOut: [UInt8] = []
    _ = box.connection?.pump(at: 2) { ackOut = $0; return true }
    if !ackOut.isEmpty, let ack = tcpSegment(ackOut) {
      XCTAssertTrue(ack.options.multipath.isEmpty)
    }
  }

  func testPlainSynAckAnswerFallsBackSilently() {
    // responder answers without MP_CAPABLE: fallback, connection still works
    let synAckBytes = wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000)
    let synAck = tcpSegment(synAckBytes)!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3,
      multipathKey: 0x1111_2222_3333_4444)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(synAck, at: 1) { _ in true })
    XCTAssertEqual(c.multipathOutcome, .fallback)
    // data still flows as plain TCP
    var sent = 0
    let n = c.write([UInt8](repeating: 7, count: 1460)[...], at: 2) { _ in sent += 1; return true }
    XCTAssertEqual(n, 1460)
    XCTAssertEqual(sent, 1)
  }

  func testRejectedJoinResetsAndRetriesPublication() {
    let localKey: UInt64 = 0x1111_2222_3333_4444
    let badJoin = MpJoin(
      backup: false, addressId: 1, receiverToken: nil, senderNonce: 0x1234_5678,
      truncatedHmac: [UInt8](repeating: 0, count: 8)
    )!.encode(role: .synAck)
    for body in [nil, badJoin] as [[UInt8]?] {
      var options: [UInt8] = [2, 4, 5, 0xb4]
      if let body { options += [30, UInt8(2 + body.count)] + body }
      while options.count % 4 != 0 { options.append(1) }
      let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500)!
      var session = MpSession(
        role: .initiator, localKey: localKey, peerKey: responderKey, entropy: 99)
      XCTAssertTrue(session.setInitialLocalAddress(path.local))
      guard let (join, _) = session.joinInitiator(localAddress: path.local)
      else { return XCTFail("no join nonce") }
      var c = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3,
        multipathJoin: join)!
      XCTAssertTrue(c.connect(at: 0) { _ in true })
      XCTAssertTrue(c.input(synAck, at: 1) { _ in true })
      XCTAssertEqual(c.multipathJoinOutcome, .failed)
      XCTAssertEqual(c.writableBytes, 0)
      XCTAssertEqual(c.write([1, 2, 3][...], at: 2) { _ in true }, 0)
      XCTAssertNotNil(c.nextDeadline)
      XCTAssertFalse(c.pump(at: 3) { _ in false })
      XCTAssertNotEqual(c.state, .reset)
      var frames: [[UInt8]] = []
      XCTAssertTrue(c.pump(at: 4) { frames.append($0); return true })
      guard let frame = frames.first, let segment = tcpSegment(frame),
        let option = segment.options.multipath.first(where: { $0.subtype == 8 }),
        let reset = MpTcpRst.decode(option.body)
      else { return XCTFail("missing MP_TCPRST") }
      XCTAssertTrue(segment.flags & 4 != 0)
      XCTAssertEqual(reset.reason, 1)
      XCTAssertEqual(c.state, .reset)
    }
  }

  func testJoinProofIsRetriedUntilPeerConfirms() {
    let localKey: UInt64 = 0x1111_2222_3333_4444
    var session = MpSession(role: .initiator, localKey: localKey, peerKey: responderKey, entropy: 99)
    let localAddress: [UInt8] = [192, 0, 2, 1]
    XCTAssertTrue(session.setInitialLocalAddress(localAddress))
    guard let (join, _) = session.joinInitiator(localAddress: localAddress)
    else { return XCTFail("no join nonce") }
    var responder = MpJoinResponder(
      localKey: responderKey, peerKey: localKey, nonce: 0x1234_5678, addressId: 1)
    responder.receiveSyn(join.synOptionBody()[...])
    guard let body = responder.synAckOptionBody() else { return XCTFail("missing join proof") }
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    let clientPath = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    if let _ = TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 4096,
      multipathKey: localKey, multipathJoin: join)
    {
      XCTFail("MP_CAPABLE and MP_JOIN must not share a connection")
    }
    var client = TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 4096, retries: 3,
      multipathJoin: join)!
    XCTAssertFalse(client.connect(at: 0, fastOpen: .cookie([1, 2, 3, 4]), data: [9][...]) { _ in true })
    var synBytes: [UInt8] = []
    XCTAssertTrue(client.connect(at: 0) { synBytes = $0; return true })
    XCTAssertTrue(client.input(synAck, at: 1) { _ in true })
    XCTAssertNil(client.multipathJoinSessionKeys)
    XCTAssertEqual(client.write([1][...], at: 2) { _ in true }, 0)
    let premature = tcpSegment(wire(71, [9], flags: 24, ack: 1001, window: 60000))!
    XCTAssertTrue(client.input(premature, at: 2) { _ in true })
    XCTAssertEqual(client.readable, 0)
    XCTAssertFalse(client.pump(at: 2) { _ in false })
    var proofBytes: [UInt8] = []
    XCTAssertTrue(client.pump(at: 3) { proofBytes = $0; return true })
    guard let syn = tcpSegment(synBytes), let proof = tcpSegment(proofBytes),
      let proofOption = proof.options.multipath.first(where: { $0.subtype == 1 })
    else { return XCTFail("missing MP_JOIN ACK") }
    responder.receiveAck(proofOption.body)
    XCTAssertEqual(responder.outcome, .joined)
    let serverPath = TcpPath(
      local: clientPath.remote, remote: clientPath.local,
      localPort: clientPath.remotePort, remotePort: clientPath.localPort, mtu: 1500)!
    var server = TcpConnection(
      accepted: serverPath, localNext: 71, peer: TcpPeerSyn(syn), capacity: 4096,
      timestampOffset: nil, now: 3, multipathJoinResponder: responder)!
    XCTAssertTrue(server.input(proof, at: 3) { _ in true })
    XCTAssertFalse(server.pump(at: 4) { _ in false })
    var droppedReply: [UInt8] = []
    XCTAssertTrue(server.pump(at: 5) { droppedReply = $0; return true })
    XCTAssertNotNil(tcpSegment(droppedReply))
    XCTAssertNil(client.multipathJoinSessionKeys)
    guard let deadline = client.nextDeadline else { return XCTFail("missing proof timer") }
    XCTAssertFalse(client.pump(at: deadline) { _ in false })
    var retryBytes: [UInt8] = []
    XCTAssertTrue(client.pump(at: deadline &+ 1) { retryBytes = $0; return true })
    guard let retry = tcpSegment(retryBytes),
      let retryOption = retry.options.multipath.first(where: { $0.subtype == 1 })
    else { return XCTFail("missing retried proof") }
    XCTAssertEqual(Array(retryOption.body), Array(proofOption.body))
    XCTAssertTrue(server.input(retry, at: deadline &+ 1) { _ in true })
    var replyBytes: [UInt8] = []
    XCTAssertTrue(server.pump(at: deadline &+ 2) { replyBytes = $0; return true })
    guard let reply = tcpSegment(replyBytes) else { return XCTFail("missing confirmation") }
    XCTAssertTrue(client.input(reply, at: deadline &+ 3) { _ in true })
    XCTAssertNotNil(client.multipathJoinSessionKeys)
    XCTAssertGreaterThan(client.writableBytes, 0)
  }

  func testJoinProofTimesOutAfterRetryBudget() {
    let localKey: UInt64 = 0x1111_2222_3333_4444
    var session = MpSession(role: .initiator, localKey: localKey, peerKey: responderKey, entropy: 99)
    let localAddress: [UInt8] = [192, 0, 2, 1]
    XCTAssertTrue(session.setInitialLocalAddress(localAddress))
    guard let (join, _) = session.joinInitiator(localAddress: localAddress)
    else { return XCTFail("no join nonce") }
    var responder = MpJoinResponder(
      localKey: responderKey, peerKey: localKey, nonce: 0x1234_5678, addressId: 1)
    responder.receiveSyn(join.synOptionBody()[...])
    guard let body = responder.synAckOptionBody() else { return XCTFail("missing join proof") }
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    var client = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 1,
      multipathJoin: join)!
    XCTAssertTrue(client.connect(at: 0) { _ in true })
    XCTAssertTrue(client.input(synAck, at: 1) { _ in true })
    XCTAssertTrue(client.pump(at: 2) { _ in true })
    guard let retry = client.nextDeadline else { return XCTFail("missing retry timer") }
    XCTAssertTrue(client.pump(at: retry) { _ in true })
    guard let timeout = client.nextDeadline else { return XCTFail("missing timeout") }
    XCTAssertFalse(client.pump(at: timeout) { _ in XCTFail("unexpected retransmission"); return true })
    XCTAssertEqual(client.state, .timedOut)
    XCTAssertNil(client.multipathJoinSessionKeys)
  }
}

final class TcpMptcpPassiveTests: XCTestCase {
  private let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 1]
  private let port: UInt16 = 713
  private let initiatorKey: UInt64 = 0x1111_2222_3333_4444
  private let responderKey: UInt64 = 0xaaaa_bbbb_cccc_dddd

  private func mpOption(_ body: [UInt8]) -> [UInt8] {
    [30, UInt8(2 + body.count)] + body
  }
  private func synOption() -> [UInt8] {
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: nil, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .syn, checksum: false)
    return mpOption(body)
  }
  private func listener(multipath: Bool) -> TcpListener {
    TcpListener(
      serverEntitled: true, local: local, port: port, interface: 7, epoch: 9, backlog: 4,
      receiveBytes: 4096,
      multipathKeys: multipath ? { [responderKey] in responderKey } : nil)!
  }
  private func paths() -> (TcpPath, TcpPath) {
    (
      TcpPath(local: local, remote: peer, localPort: port, remotePort: 30, mtu: 1500)!,
      TcpPath(local: peer, remote: local, localPort: 30, remotePort: port, mtu: 1500)!
    )
  }
  private func input(
    _ l: inout TcpListener, _ packet: TcpSegment, path: TcpPath, at now: UInt64,
    emitted: inout [[UInt8]]
  ) -> Bool {
    if case .established = l.input(
      packet, path: path, interface: 7, epoch: 9, at: now, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    {
      return true
    }
    return false
  }

  func testSynAckAnswersMpCapableWithResponderKey() {
    var l = listener(multipath: true)
    let (out, back) = paths()
    var emitted: [[UInt8]] = []
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, synOption(), []))!
    XCTAssertFalse(input(&l, syn, path: out, at: 1, emitted: &emitted))
    XCTAssertEqual(emitted.count, 1)
    guard let synAck = tcpSegment(emitted[0]) else { return XCTFail() }
    let mp = synAck.options.multipath.first(where: { $0.subtype == 0 })
    XCTAssertNotNil(mp)
    guard let body = mp?.body, let capable = MpCapable.decode(body) else {
      return XCTFail("no MP_CAPABLE in SYN/ACK")
    }
    XCTAssertEqual(capable.senderKey, responderKey)
    XCTAssertNil(capable.receiverKey)
  }

  func testEstablishedConnectionNegotiatesCapable() {
    var l = listener(multipath: true)
    let (out, back) = paths()
    var emitted: [[UInt8]] = []
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, synOption(), []))!
    _ = input(&l, syn, path: out, at: 1, emitted: &emitted)
    // third ACK: both keys, negotiated flags
    let ackBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: initiatorKey,
      receiverKey: responderKey, dataLevelLength: nil
    ).encode(role: .ack, checksum: false)
    let ack = tcpSegment(back.encode(11, 78, 16, 4096, mpOption(ackBody), []))!
    XCTAssertTrue(input(&l, ack, path: out, at: 2, emitted: &emitted))
  }

  func testPlainSynGetsPlainSynAck() {
    var l = listener(multipath: true)
    let (out, back) = paths()
    var emitted: [[UInt8]] = []
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, [], []))!
    XCTAssertFalse(input(&l, syn, path: out, at: 1, emitted: &emitted))
    guard let synAck = tcpSegment(emitted[0]) else { return XCTFail() }
    XCTAssertTrue(synAck.options.multipath.isEmpty)
  }

  func testDisabledListenerNeverAnswersMultipath() {
    var l = listener(multipath: false)
    let (out, back) = paths()
    var emitted: [[UInt8]] = []
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, synOption(), []))!
    XCTAssertFalse(input(&l, syn, path: out, at: 1, emitted: &emitted))
    guard let synAck = tcpSegment(emitted[0]) else { return XCTFail() }
    XCTAssertTrue(synAck.options.multipath.isEmpty)
  }

  func testAckWithWrongReceiverKeyFallsBackButPromotes() {
    var l = listener(multipath: true)
    let (out, back) = paths()
    var emitted: [[UInt8]] = []
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, synOption(), []))!
    _ = input(&l, syn, path: out, at: 1, emitted: &emitted)
    // wrong receiver key echo: negotiation fails, but the TCP connection
    // itself still promotes (fallback is plain TCP, not a reset)
    let badAck = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: initiatorKey,
      receiverKey: 0xdead, dataLevelLength: nil
    ).encode(role: .ack, checksum: false)
    let ack = tcpSegment(back.encode(11, 78, 16, 4096, mpOption(badAck), []))!
    XCTAssertTrue(input(&l, ack, path: out, at: 2, emitted: &emitted))
  }

  private func joinListener() -> TcpListener {
    let localKey = responderKey
    let remoteKey = initiatorKey
    let token = mptcpToken(localKey, sha256: TarwinNet.sha256)
    return TcpListener(
      serverEntitled: true, local: local, port: port, interface: 7, epoch: 9,
      backlog: 4, receiveBytes: 4096,
      multipathJoin: (
        lookup: { $0 == token ? (localKey: localKey, peerKey: remoteKey) : nil },
        nonce: { 0x1234_5678 }, addressId: 1))!
  }

  func testUnknownJoinTokenResetSurvivesBackpressure() {
    var listener = joinListener()
    let (out, back) = paths()
    let body = MpJoin(
      backup: false, addressId: 1, receiverToken: 0, senderNonce: 123, truncatedHmac: []
    )!.encode(role: .syn)
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, mpOption(body), []))!
    guard case .pending = listener.input(
      syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in false })
    else { return XCTFail("reset was not queued") }
    XCTAssertEqual(listener.pending, 1)
    XCTAssertEqual(listener.nextDeadline, 1)
    listener.pump(at: 2) { _, _ in false }
    XCTAssertEqual(listener.pending, 1)
    var frames: [[UInt8]] = []
    listener.pump(at: 3) { _, frame in frames.append(frame); return true }
    guard let frame = frames.first, let segment = tcpSegment(frame),
      let option = segment.options.multipath.first(where: { $0.subtype == 8 }),
      let reset = MpTcpRst.decode(option.body)
    else { return XCTFail("missing MP_TCPRST") }
    XCTAssertEqual(segment.flags & 0x14, 0x14)
    XCTAssertEqual(segment.ack, 11)
    XCTAssertEqual(reset.reason, 1)
    XCTAssertEqual(listener.pending, 0)
    XCTAssertNil(listener.nextDeadline)

    var canceled = joinListener()
    guard case .pending = canceled.input(
      syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in false })
    else { return XCTFail("reset was not queued") }
    let peerReset = tcpSegment(back.encode(11, 0, 4, 0, [], []))!
    var responses = 0
    _ = canceled.input(
      peerReset, path: out, interface: 7, epoch: 9, at: 2, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, _ in responses += 1; return true })
    XCTAssertEqual(responses, 0)
    XCTAssertEqual(canceled.pending, 0)
  }

  func testJoinDisabledOnMultipathListenerResets() {
    var listener = listener(multipath: true)
    let (out, back) = paths()
    let body = MpJoin(
      backup: false, addressId: 1, receiverToken: 0, senderNonce: 123, truncatedHmac: []
    )!.encode(role: .syn)
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, mpOption(body), []))!
    var frames: [[UInt8]] = []
    guard case .pending = listener.input(
      syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, frame in frames.append(frame); return true })
    else { return XCTFail("join rejection not handled") }
    guard let frame = frames.first, let segment = tcpSegment(frame),
      let option = segment.options.multipath.first(where: { $0.subtype == 8 }),
      let reset = MpTcpRst.decode(option.body)
    else { return XCTFail("missing MP_TCPRST") }
    XCTAssertEqual(segment.flags & 0x14, 0x14)
    XCTAssertEqual(reset.reason, 3)
    XCTAssertEqual(listener.pending, 0)
  }

  func testInvalidJoinProofResetsEvenWhenPromotionIsFull() {
    let invalid = MpJoin(
      backup: false, addressId: 0, receiverToken: nil, senderNonce: nil,
      truncatedHmac: [UInt8](repeating: 0, count: 20)
    )!.encode(role: .ack)
    for proof in [nil, invalid] as [[UInt8]?] {
      var listener = joinListener()
      let (out, back) = paths()
      let token = mptcpToken(responderKey, sha256: TarwinNet.sha256)
      let join = MpJoin(
        backup: false, addressId: 1, receiverToken: token, senderNonce: 123, truncatedHmac: []
      )!.encode(role: .syn)
      let syn = tcpSegment(back.encode(10, 0, 2, 4096, mpOption(join), []))!
      guard case .pending = listener.input(
        syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
        initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in true })
      else { return XCTFail("join was not admitted") }
      let ack = tcpSegment(back.encode(11, 78, 16, 4096, proof.map(mpOption) ?? [], []))!
      guard case .pending = listener.input(
        ack, path: out, interface: 7, epoch: 9, at: 2, permit: { _ in true },
        initial: { (77, nil) }, canPromote: { false }, emit: { _, _ in false })
      else { return XCTFail("invalid proof did not queue reset") }
      XCTAssertEqual(listener.pending, 1)
      var frames: [[UInt8]] = []
      listener.pump(at: 3) { _, frame in frames.append(frame); return true }
      guard let frame = frames.first, let segment = tcpSegment(frame),
        let option = segment.options.multipath.first(where: { $0.subtype == 8 }),
        let reset = MpTcpRst.decode(option.body)
      else { return XCTFail("missing MP_TCPRST") }
      XCTAssertEqual(segment.flags & 4, 4)
      XCTAssertEqual(segment.sequence, 78)
      XCTAssertEqual(reset.reason, 1)
      XCTAssertEqual(listener.pending, 0)
    }
  }

  func testJoinProofCannotCarryPreEstablishedData() {
    var listener = joinListener()
    let (out, back) = paths()
    var session = MpSession(
      role: .initiator, localKey: initiatorKey, peerKey: responderKey, entropy: 99)
    XCTAssertTrue(session.setInitialLocalAddress(back.local))
    guard let (machine, _) = session.joinInitiator(localAddress: back.local)
    else { return XCTFail("no join nonce") }
    var join = machine
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, mpOption(join.synOptionBody()), []))!
    var frames: [[UInt8]] = []
    guard case .pending = listener.input(
      syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, frame in frames.append(frame); return true })
    else { return XCTFail("join was not admitted") }
    guard let synAck = frames.first.flatMap({ tcpSegment($0) }),
      let option = synAck.options.multipath.first(where: { $0.subtype == 1 })
    else { return XCTFail("missing MP_JOIN SYN/ACK") }
    join.receiveSynAck(option.body)
    guard let proof = join.ackOptionBody() else { return XCTFail("missing proof") }
    let ack = tcpSegment(back.encode(11, 78, 16, 4096, mpOption(proof), [1]))!
    frames.removeAll()
    guard case .pending = listener.input(
      ack, path: out, interface: 7, epoch: 9, at: 2, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, frame in frames.append(frame); return true })
    else { return XCTFail("premature data was not rejected") }
    guard let reset = frames.first.flatMap({ tcpSegment($0) }) else { return XCTFail("missing reset") }
    XCTAssertEqual(reset.flags & 4, 4)
    XCTAssertEqual(listener.pending, 0)
  }
}
