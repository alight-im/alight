import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class MpJoinHandshakeTests: XCTestCase {
  private let keyA: UInt64 = 0x1111_2222_3333_4444  // initiator
  private let keyB: UInt64 = 0xaaaa_bbbb_cccc_dddd  // responder
  private let nonceA: UInt32 = 0x01020304
  private let nonceB: UInt32 = 0xa0b0c0d0

  private func honestSynAck() -> [UInt8] {
    // responder's proof: HMAC(key=(B,A), msg=(nonce-B, nonce-A)) truncated 8
    let hmac = mpJoinHmac(
      ownKey: keyB, peerKey: keyA, ownNonce: nonceB, peerNonce: nonceA,
      sha256: TarwinNet.sha256)
    return MpJoin(
      backup: false, addressId: 2, receiverToken: nil, senderNonce: nonceB,
      truncatedHmac: Array(hmac[0..<8])
    )!.encode(role: .synAck)
  }
  private func handshake() -> MpJoinHandshake {
    MpJoinHandshake(
      localKey: keyA, peerKey: keyB, peerToken: mptcpToken(keyB, sha256: TarwinNet.sha256),
      nonce: nonceA, addressId: 1)
  }

  func testSynCarriesTokenAndNonce() {
    let h = handshake()
    let body = h.synOptionBody()
    guard let decoded = MpJoin.decode(body[...]) else { return XCTFail("syn decode") }
    XCTAssertEqual(decoded.receiverToken, mptcpToken(keyB, sha256: TarwinNet.sha256))
    XCTAssertEqual(decoded.senderNonce, nonceA)
    XCTAssertEqual(decoded.addressId, 1)
  }

  func testHonestResponderAuthenticates() {
    var h = handshake()
    h.receiveSynAck(honestSynAck()[...])
    guard case .joined(let peerNonce) = h.outcome else {
      return XCTFail("expected joined, got \(h.outcome)")
    }
    XCTAssertEqual(peerNonce, nonceB)
    // final ACK: initiator proof, 160 bits
    guard let ack = h.ackOptionBody() else { return XCTFail() }
    guard let decoded = MpJoin.decode(ack[...]) else { return XCTFail("ack decode") }
    XCTAssertEqual(decoded.truncatedHmac.count, 20)
    let expect = mpJoinHmac(
      ownKey: keyA, peerKey: keyB, ownNonce: nonceA, peerNonce: nonceB,
      sha256: TarwinNet.sha256)
    XCTAssertEqual(decoded.truncatedHmac, Array(expect[0..<20]))
  }

  func testWrongKeyProofFails() {
    var h = handshake()
    // responder proof computed with wrong keys
    let bad = mpJoinHmac(
      ownKey: 0xdead, peerKey: 0xbeef, ownNonce: nonceB, peerNonce: nonceA,
      sha256: TarwinNet.sha256)
    let synAck = MpJoin(
      backup: false, addressId: 2, receiverToken: nil, senderNonce: nonceB,
      truncatedHmac: Array(bad[0..<8])
    )!.encode(role: .synAck)
    h.receiveSynAck(synAck[...])
    XCTAssertEqual(h.outcome, .failed)
    XCTAssertNil(h.ackOptionBody())
  }

  func testMissingSynAckFails() {
    var h = handshake()
    h.receiveSynAck(nil)
    XCTAssertEqual(h.outcome, .failed)
  }

  func testMalformedSynAckFails() {
    var h = handshake()
    h.receiveSynAck([0x10, 0, 1, 2, 3][...])
    XCTAssertEqual(h.outcome, .failed)
  }
}
