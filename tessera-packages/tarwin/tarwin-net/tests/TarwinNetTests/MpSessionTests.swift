import XCTest

@testable import TarwinNet

final class MpSessionTests: XCTestCase {
  let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  let clientKey: UInt64 = 0x1111_2222_3333_4444

  func testTokenAndIdsnDerivation() {
    let s = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    XCTAssertEqual(s.receiverToken, mptcpToken(clientKey, sha256: TarwinNet.sha256))
    XCTAssertEqual(s.peerToken, mptcpToken(serverKey, sha256: TarwinNet.sha256))
    XCTAssertEqual(s.localIdsn, mptcpIdsn(clientKey, sha256: TarwinNet.sha256))
    XCTAssertEqual(s.peerIdsn, mptcpIdsn(serverKey, sha256: TarwinNet.sha256))
    XCTAssertNotEqual(s.receiverToken, s.peerToken)
  }

  func testJoinLookupRoundTrip() {
    let s = MpSession(role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 42)
    let lookup = s.joinLookup()
    let hit = lookup(s.receiverToken)
    XCTAssertEqual(hit?.localKey, serverKey)
    XCTAssertEqual(hit?.peerKey, clientKey)
    XCTAssertNil(lookup(s.receiverToken &+ 1))
    XCTAssertNil(lookup(0))
  }

  func testJoinInitiatorMintsDistinctNoncesAndIds() {
    var s = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    guard let a = s.joinInitiator(), let b = s.joinInitiator()
    else { return XCTFail("no join nonce") }
    XCTAssertNotEqual(a.addressId, b.addressId)
    XCTAssertNotEqual(a.handshake.synOptionBody(), b.handshake.synOptionBody())
  }

  func testJoinNonceUsesKeyedPrfAndNeverRepeats() {
    var session = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    XCTAssertEqual(session.drawNonce(), 0xf38f_d8a1)
    XCTAssertEqual(session.drawNonce(), 0xc34a_9797)
    var differentSeed = MpSession(
      role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 43)
    XCTAssertNotEqual(differentSeed.drawNonce(), 0xf38f_d8a1)
    var issued: Set<UInt32> = [0xf38f_d8a1, 0xc34a_9797]
    for _ in 0..<1024 {
      guard let nonce = session.drawNonce() else { return XCTFail("nonce stream exhausted") }
      XCTAssertTrue(issued.insert(nonce).inserted)
    }
  }

  func testActiveAndPassiveJoinsCompleteThroughSession() {
    // the server session answers what the client session's initiator mints
    var client = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1)
    let server = MpSession(role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 2)
    guard let (initiator, _) = ({
      var c = client
      return c.joinInitiator()
    }()) else { return XCTFail("no join nonce") }
    var initiatorMachine = initiator
    // passive side: registry lookup resolves, responder validates
    var registry = MpSessionRegistry()
    XCTAssertTrue(registry.register(server))
    let token = MpJoin.decode(initiatorMachine.synOptionBody()[...])!.receiverToken!
    guard let keys = registry.lookup()(token) else { return XCTFail("token did not resolve") }
    XCTAssertEqual(keys.localKey, serverKey)
    var responder = MpJoinResponder(
      localKey: keys.localKey, peerKey: keys.peerKey, nonce: 0xfeed_beef, addressId: 3)
    responder.receiveSyn(initiatorMachine.synOptionBody()[...])
    guard let synAckBody = responder.synAckOptionBody() else { return XCTFail() }
    initiatorMachine.receiveSynAck(synAckBody[...])
    guard case .joined = initiatorMachine.outcome else { return XCTFail() }
    responder.receiveAck(initiatorMachine.ackOptionBody()?[...])
    XCTAssertEqual(responder.outcome, .joined)
  }

  func testSubflowAttachmentIdempotent() {
    var s = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    let f = MpSession.Subflow(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: 5000,
      localAddressId: nil, remoteAddressId: nil, active: false)
    XCTAssertTrue(s.attach(f))
    XCTAssertFalse(s.attach(f))
    XCTAssertEqual(s.subflowCount, 1)
    XCTAssertTrue(s.detach(local: f.local, remote: f.remote, localPort: 80, remotePort: 5000))
    XCTAssertEqual(s.subflowCount, 0)
    XCTAssertFalse(s.detach(local: f.local, remote: f.remote, localPort: 80, remotePort: 5000))
  }

  func testRegistryCollisionRefused() {
    var registry = MpSessionRegistry()
    let a = MpSession(role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 1)
    // same local key => same token => collision
    let b = MpSession(role: .responder, localKey: serverKey, peerKey: 0xdead, entropy: 2)
    XCTAssertTrue(registry.register(a))
    XCTAssertFalse(registry.register(b))
    registry.unregister(a)
    XCTAssertTrue(registry.register(b))
  }
}
