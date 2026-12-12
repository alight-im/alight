import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class MpJoinPassiveTests: XCTestCase {
  let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 1]
  let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  let clientKey: UInt64 = 0x1111_2222_3333_4444

  private func joinOption(_ body: [UInt8]) -> [UInt8] {
    var opt = [30, UInt8(2 + body.count)] + body
    while opt.count % 4 != 0 { opt.append(1) }
    return opt
  }

  private final class Box {
    var transmissions: [[UInt8]] = []
  }

  private func makeListener() -> TcpListener {
    TcpListener(
      serverEntitled: true, local: local, port: 80, interface: 7, epoch: 9, backlog: 4,
      receiveBytes: 4096,
      multipathJoin: (
        lookup: { [serverKey, clientKey] token in
          token == mptcpToken(serverKey, sha256: TarwinNet.sha256)
            ? (localKey: serverKey, peerKey: clientKey) : nil
        },
        nonce: { 0xfeed_beef },
        addressId: 3
      ))!
  }

  /// A full passive MP_JOIN: SYN with token+nonce, SYN/ACK proof, ACK proof.
  func testPassiveJoinHandshake() {
    var l = makeListener()
    let rig = Box()
    let clientNonce: UInt32 = 0x0102_0304
    let synBody = MpJoin(
      backup: false, addressId: 7,
      receiverToken: mptcpToken(serverKey, sha256: TarwinNet.sha256),
      senderNonce: clientNonce, truncatedHmac: []
    )!.encode(role: .syn)
    let out = TcpPath(local: local, remote: peer, localPort: 80, remotePort: 5000, mtu: 1500)!
    let back = TcpPath(local: peer, remote: local, localPort: 5000, remotePort: 80, mtu: 1500)!
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, joinOption(synBody), []))!
    let result = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, bytes in
        rig.transmissions.append(bytes)
        return true
      })
    guard case .pending = result else { return XCTFail("join syn not pending") }
    // SYN/ACK must carry a valid MP_JOIN proof for the responder
    XCTAssertEqual(rig.transmissions.count, 1)
    guard let synAck = tcpSegment(rig.transmissions[0]),
      let mp = synAck.options.multipath.first(where: { $0.subtype == 1 }),
      let reply = MpJoin.decode(mp.body)
    else { return XCTFail("no mp_join on syn-ack") }
    XCTAssertEqual(reply.senderNonce, 0xfeed_beef)
    XCTAssertEqual(reply.addressId, 3)
    let expect = mpJoinHmac(
      ownKey: serverKey, peerKey: clientKey, ownNonce: 0xfeed_beef, peerNonce: clientNonce,
      sha256: TarwinNet.sha256)
    XCTAssertEqual(reply.truncatedHmac, Array(expect[0..<8]))
    // final ACK with the initiator's 160-bit proof
    let proof = mpJoinHmac(
      ownKey: clientKey, peerKey: serverKey, ownNonce: clientNonce, peerNonce: 0xfeed_beef,
      sha256: TarwinNet.sha256)
    let ackBody = MpJoin(
      backup: false, addressId: 0, receiverToken: nil, senderNonce: nil,
      truncatedHmac: Array(proof[0..<20])
    )!.encode(role: .ack)
    let ack = tcpSegment(back.encode(11, 78, 16, 4096, joinOption(ackBody), []))!
    let established = l.input(
      ack, path: out, interface: 7, epoch: 9, at: 2, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in true })
    guard case .established = established else {
      return XCTFail("join ack did not establish")
    }
  }

  func testForgedProofNeverAdmits() {
    var l = makeListener()
    let rig = Box()
    let clientNonce: UInt32 = 0x0102_0304
    let synBody = MpJoin(
      backup: false, addressId: 7,
      receiverToken: mptcpToken(serverKey, sha256: TarwinNet.sha256),
      senderNonce: clientNonce, truncatedHmac: []
    )!.encode(role: .syn)
    let out = TcpPath(local: local, remote: peer, localPort: 80, remotePort: 5000, mtu: 1500)!
    let back = TcpPath(local: peer, remote: local, localPort: 5000, remotePort: 80, mtu: 1500)!
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, joinOption(synBody), []))!
    _ = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in true })
    // wrong HMAC — attacker without the keys
    let ackBody = MpJoin(
      backup: false, addressId: 0, receiverToken: nil, senderNonce: nil,
      truncatedHmac: [UInt8](repeating: 0xee, count: 20)
    )!.encode(role: .ack)
    let ack = tcpSegment(back.encode(11, 78, 16, 4096, joinOption(ackBody), []))!
    let result = l.input(
      ack, path: out, interface: 7, epoch: 9, at: 2, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, bytes in rig.transmissions.append(bytes); return true })
    guard case .pending = result else { return XCTFail("forged proof admitted") }
    guard let reset = rig.transmissions.first.flatMap({ tcpSegment($0) }) else {
      return XCTFail("missing reset")
    }
    XCTAssertEqual(reset.flags & 4, 4)
    XCTAssertEqual(l.pending, 0)
  }

  func testUnknownTokenIsReset() {
    var l = makeListener()
    let rig = Box()
    let synBody = MpJoin(
      backup: false, addressId: 7, receiverToken: 0xdead_beef, senderNonce: 1,
      truncatedHmac: []
    )!.encode(role: .syn)
    let out = TcpPath(local: local, remote: peer, localPort: 80, remotePort: 5000, mtu: 1500)!
    let back = TcpPath(local: peer, remote: local, localPort: 5000, remotePort: 80, mtu: 1500)!
    let syn = tcpSegment(back.encode(10, 0, 2, 4096, joinOption(synBody), []))!
    rig.transmissions = []
    let result = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, bytes in
        rig.transmissions.append(bytes)
        return true
      })
    guard case .pending = result else { return XCTFail() }
    guard let reset = tcpSegment(rig.transmissions[0]),
      let option = reset.options.multipath.first(where: { $0.subtype == 8 }),
      let reason = MpTcpRst.decode(option.body)
    else { return XCTFail("missing reset") }
    XCTAssertEqual(reset.flags & 0x14, 0x14)
    XCTAssertEqual(reason.reason, 1)
  }

  func testBothSidesAgreeWithInitiatorMachine() {
    // cross-validate against MpJoinHandshake: the initiator accepts what
    // the responder emits and vice versa
    let clientNonce: UInt32 = 0x0102_0304
    var initiator = MpJoinHandshake(
      localKey: clientKey, peerKey: serverKey,
      peerToken: mptcpToken(serverKey, sha256: TarwinNet.sha256),
      nonce: clientNonce, addressId: 7)
    var responder = MpJoinResponder(
      localKey: serverKey, peerKey: clientKey, nonce: 0xfeed_beef, addressId: 3)
    responder.receiveSyn(initiator.synOptionBody()[...])
    guard let synAckBody = responder.synAckOptionBody() else { return XCTFail() }
    initiator.receiveSynAck(synAckBody[...])
    guard case .joined = initiator.outcome else { return XCTFail("initiator rejected") }
    guard let ackBody = initiator.ackOptionBody() else { return XCTFail() }
    responder.receiveAck(ackBody[...])
    XCTAssertEqual(responder.outcome, .joined)
  }
}
