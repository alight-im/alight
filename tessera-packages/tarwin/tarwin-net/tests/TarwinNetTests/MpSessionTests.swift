import TarwinNetIPv6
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

  func testJoinInitiatorReusesAddressIdButMintsFreshNonces() {
    var s = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    let initial: [UInt8] = [192, 0, 2, 1]
    let other: [UInt8] = [192, 0, 2, 2]
    XCTAssertTrue(s.setInitialLocalAddress(initial))
    guard let a = s.joinInitiator(localAddress: initial),
      let b = s.joinInitiator(localAddress: initial),
      let c = s.joinInitiator(localAddress: other),
      let d = s.joinInitiator(localAddress: other)
    else { return XCTFail("no join nonce") }
    XCTAssertEqual(a.addressId, 0)
    XCTAssertEqual(b.addressId, 0)
    XCTAssertEqual(c.addressId, 1)
    XCTAssertEqual(d.addressId, 1)
    XCTAssertNotEqual(a.handshake.synOptionBody(), b.handshake.synOptionBody())
    guard let responder = s.joinParameters(localAddress: other),
      let initiator = MpJoin.decode(c.handshake.synOptionBody()[...])
    else { return XCTFail("no responder nonce") }
    XCTAssertEqual(responder.addressId, 1)
    XCTAssertNotEqual(responder.nonce, initiator.senderNonce)
  }

  func testAddressIdsDoNotWrapOrReplaceInitialAddress() {
    var session = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    let initial: [UInt8] = [198, 51, 100, 1]
    XCTAssertNil(session.joinInitiator(localAddress: initial))
    XCTAssertTrue(session.setInitialLocalAddress(initial))
    XCTAssertFalse(session.setInitialLocalAddress([198, 51, 100, 2]))
    for index in 1...255 {
      let address = [UInt8(192), 0, 2, UInt8(index)]
      guard let join = session.joinInitiator(localAddress: address)
      else { return XCTFail("address ID exhausted early") }
      XCTAssertEqual(join.addressId, UInt8(index))
    }
    XCTAssertNil(session.joinInitiator(localAddress: [203, 0, 113, 1]))
    XCTAssertEqual(session.joinInitiator(localAddress: initial)?.addressId, 0)
  }

  func testAdvertisedIdsAreReusedByJoins() {
    var session = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    let first: [UInt8] = [192, 0, 2, 1]
    let advertised: [UInt8] = [192, 0, 2, 2]
    XCTAssertTrue(session.setInitialLocalAddress(first))
    XCTAssertTrue(session.reserveLocalAddress(advertised, id: 3))
    XCTAssertFalse(session.reserveLocalAddress([192, 0, 2, 3], id: 3))
    XCTAssertFalse(session.reserveLocalAddress(advertised, id: 4))
    XCTAssertEqual(session.joinInitiator(localAddress: advertised)?.addressId, 3)
    XCTAssertEqual(session.joinInitiator(localAddress: [192, 0, 2, 3])?.addressId, 1)
  }

  func testJoinNonceIsKeyedBySeedAndKeysAndNeverRepeats() {
    func stream(entropy: UInt64, localKey: UInt64, count: Int) -> [UInt32] {
      var session = MpSession(
        role: .initiator, localKey: localKey, peerKey: serverKey, entropy: entropy)
      return (0..<count).compactMap { _ in session.drawNonce() }
    }
    let first = stream(entropy: 42, localKey: clientKey, count: 4096)
    XCTAssertEqual(first.count, 4096)
    XCTAssertEqual(Set(first).count, first.count)
    // The same seed and keys give the same stream; another seed or key
    // gives another.
    XCTAssertEqual(stream(entropy: 42, localKey: clientKey, count: 8), Array(first[..<8]))
    XCTAssertNotEqual(stream(entropy: 43, localKey: clientKey, count: 8), Array(first[..<8]))
    XCTAssertNotEqual(stream(entropy: 42, localKey: clientKey &+ 1, count: 8), Array(first[..<8]))
    // Not the draw's number in the clear, nor a fixed offset from it.
    let steps = Set(zip(first, first.dropFirst()).map { $1 &- $0 })
    XCTAssertGreaterThan(steps.count, first.count / 2)
  }

  func testActiveAndPassiveJoinsCompleteThroughSession() {
    // the server session answers what the client session's initiator mints
    var client = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1)
    let server = MpSession(role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 2)
    let address: [UInt8] = [192, 0, 2, 1]
    XCTAssertTrue(client.setInitialLocalAddress(address))
    guard let (initiator, _) = ({
      var c = client
      return c.joinInitiator(localAddress: address)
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
    var badReply = synAckBody
    badReply[badReply.count - 1] ^= 1
    var rejected = initiator
    rejected.receiveSynAck(badReply[...])
    XCTAssertEqual(rejected.outcome, .failed)
    XCTAssertNil(rejected.peerAddressId)
    initiatorMachine.receiveSynAck(synAckBody[...])
    guard case .joined = initiatorMachine.outcome else { return XCTFail() }
    XCTAssertEqual(initiatorMachine.peerAddressId, 3)
    XCTAssertEqual(responder.initiatorAddressId, 0)
    XCTAssertEqual(responder.responderAddressId, 3)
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

  func testPeerIdKeepsDistinctObservedAddressesAfterDetach() {
    var session = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    let first = MpSession.Subflow(
      local: [192, 0, 2, 1], remote: [198, 51, 100, 1], localPort: 5000, remotePort: 80,
      localAddressId: 0, remoteAddressId: 7, active: true)
    let translated = MpSession.Subflow(
      local: [192, 0, 2, 1], remote: [203, 0, 113, 1], localPort: 5001, remotePort: 80,
      localAddressId: 0, remoteAddressId: 7, active: true)
    XCTAssertTrue(session.attach(first))
    XCTAssertTrue(session.attach(translated))
    XCTAssertEqual(session.observedPeerAddresses(for: 7), [first.remote, translated.remote])
    XCTAssertTrue(session.detach(
      local: first.local, remote: first.remote, localPort: first.localPort, remotePort: first.remotePort))
    XCTAssertEqual(session.observedPeerAddresses(for: 7), [first.remote, translated.remote])
  }

  func testPeerAdvertisementsCorrelateWithObservedIdsAndWithdrawals() {
    var session = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    let subflow = MpSession.Subflow(
      local: [192, 0, 2, 1], remote: [198, 51, 100, 1], localPort: 5000, remotePort: 80,
      localAddressId: 0, remoteAddressId: 7, active: true)
    XCTAssertTrue(session.attach(subflow))
    let privateAddress: [UInt8] = [10, 0, 0, 2]
    XCTAssertTrue(session.recordPeerAdvertisement(id: 7, address: privateAddress, port: nil, sourcePort: 80))
    XCTAssertTrue(session.recordPeerAdvertisement(id: 7, address: privateAddress, port: 443, sourcePort: 80))
    XCTAssertEqual(session.advertisedPeerAddresses(for: 7), [
      .init(address: privateAddress, port: 80), .init(address: privateAddress, port: 443)
    ])
    let replacement: [UInt8] = [10, 0, 0, 3]
    XCTAssertFalse(session.recordPeerAdvertisement(id: 7, address: replacement, port: nil, sourcePort: 80))
    XCTAssertFalse(session.withdrawPeerAddress(id: 8))
    XCTAssertTrue(session.withdrawPeerAddress(id: 7))
    XCTAssertFalse(session.withdrawPeerAddress(id: 7))
    XCTAssertTrue(session.advertisedPeerAddresses(for: 7).isEmpty)
    XCTAssertEqual(session.observedPeerAddresses(for: 7), [subflow.remote])
    XCTAssertFalse(session.permitsPeerJoin(address: privateAddress, port: 80))
    XCTAssertFalse(session.permitsPeerJoin(address: privateAddress, port: 444))
    XCTAssertFalse(session.permitsPeerJoin(address: subflow.remote, port: 80))
    XCTAssertTrue(session.permitsPeerJoin(address: replacement, port: 81))
    XCTAssertTrue(session.recordPeerAdvertisement(id: 7, address: replacement, port: nil, sourcePort: 81))
    XCTAssertEqual(session.advertisedPeerAddresses(for: 7), [.init(address: replacement, port: 81)])
    XCTAssertFalse(session.permitsPeerJoin(address: privateAddress, port: 80))
    XCTAssertTrue(session.recordPeerAdvertisement(id: 8, address: privateAddress, port: 8443, sourcePort: 80))
    XCTAssertTrue(session.permitsPeerJoin(address: privateAddress, port: 8443))
    XCTAssertFalse(session.permitsPeerJoin(address: privateAddress, port: 80))
  }

  func testAuthenticatedJoinReintroducesWithdrawnPeerId() {
    var session = MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 42)
    let first = MpSession.Subflow(
      local: [192, 0, 2, 1], remote: [198, 51, 100, 1], localPort: 5000, remotePort: 80,
      localAddressId: 0, remoteAddressId: 7, active: true)
    let joined = MpSession.Subflow(
      local: [192, 0, 2, 1], remote: [198, 51, 100, 2], localPort: 5001, remotePort: 80,
      localAddressId: 0, remoteAddressId: 7, active: false)
    XCTAssertTrue(session.attach(first))
    XCTAssertTrue(session.withdrawPeerAddress(id: 7))
    XCTAssertTrue(session.attach(joined))
    XCTAssertFalse(session.permitsPeerJoin(address: first.remote, port: first.remotePort))
    XCTAssertTrue(session.permitsPeerJoin(address: joined.remote, port: joined.remotePort))
    XCTAssertTrue(session.withdrawPeerAddress(id: 7))
    XCTAssertFalse(session.permitsPeerJoin(address: joined.remote, port: joined.remotePort))
    XCTAssertEqual(session.observedPeerAddresses(for: 7), [first.remote, joined.remote])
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
