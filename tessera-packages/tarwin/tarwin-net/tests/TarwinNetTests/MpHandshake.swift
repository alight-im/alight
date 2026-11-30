import XCTest
@testable import TarwinNet

final class Sha256Tests: XCTestCase {
  private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }
  func testFipsKnownAnswers() {
    XCTAssertEqual(
      hex(sha256(Array("abc".utf8))),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    XCTAssertEqual(
      hex(sha256([])),
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    XCTAssertEqual(
      hex(sha256(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
  }
  func testMillionAVector() {
    let input = [UInt8](repeating: 0x61, count: 1_000_000)
    XCTAssertEqual(
      hex(sha256(input)),
      "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
  }
  func testHmacRfc4231Case1() {
    let digest = hmacSha256(key: [UInt8](repeating: 0x0b, count: 20), message: Array("Hi There".utf8))
    XCTAssertEqual(
      hex(digest),
      "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
  }
}

final class MpHandshakeTests: XCTestCase {
  private func responderSynAck(
    responderKey: UInt64, flags: UInt8 = MpCapable.flagHmacSha256
  ) -> [UInt8] {
    MpCapable(
      version: 1, flags: flags, senderKey: responderKey, receiverKey: nil, dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
  }

  func testSuccessfulNegotiation() {
    var h = MpHandshake(key: 0x1111_2222_3333_4444)
    let syn = h.synOptionBody()
    XCTAssertEqual(syn.count, 2)
    XCTAssertEqual(syn[0] & 0x0f, 1)
    XCTAssertEqual(syn[1] & MpCapable.flagHmacSha256, MpCapable.flagHmacSha256)
    h.receiveSynAck(responderSynAck(responderKey: 0xaaaa_bbbb_cccc_dddd)[...])
    guard case .capable(let checksum) = h.outcome else {
      return XCTFail("expected capable, got \(h.outcome)")
    }
    XCTAssertFalse(checksum)
    guard let ack = h.ackOptionBody() else { return XCTFail() }
    XCTAssertEqual(ack.count, 18)
    XCTAssertEqual(h.localToken, mptcpToken(0x1111_2222_3333_4444, sha256: TarwinNet.sha256))
    XCTAssertEqual(h.peerToken, mptcpToken(0xaaaa_bbbb_cccc_dddd, sha256: TarwinNet.sha256))
    XCTAssertEqual(h.localIdsn, mptcpIdsn(0x1111_2222_3333_4444, sha256: TarwinNet.sha256))
    XCTAssertNotNil(h.peerIdsn)
  }

  func testResponderRetainsPeerSourceJoinRestrictionAfterConfirmation() {
    guard var responder = MpResponder(key: 2) else { return XCTFail("no responder") }
    let flags = MpCapable.flagHmacSha256 | MpCapable.flagNoSubflowsToSource
    let syn = MpCapable(
      version: 1, flags: flags, senderKey: nil, receiverKey: nil, dataLevelLength: nil
    ).encode(role: .syn, checksum: false)
    responder.receiveSyn(syn[...])
    XCTAssertFalse(responder.peerProhibitsSourceJoins)
    let ack = MpCapable(
      version: 1, flags: flags, senderKey: 1, receiverKey: 2, dataLevelLength: nil
    ).encode(role: .ack, checksum: false)
    responder.receiveAck(ack[...])
    XCTAssertTrue(responder.peerProhibitsSourceJoins)
  }

  func testMissingOptionFallsBack() {
    var h = MpHandshake(key: 1)
    h.receiveSynAck(nil)
    XCTAssertEqual(h.outcome, .fallback)
    XCTAssertNil(h.ackOptionBody())
    XCTAssertNil(h.localToken)
  }

  func testCryptoMismatchFallsBack() {
    var h = MpHandshake(key: 1)
    h.receiveSynAck(responderSynAck(responderKey: 9, flags: 0x02)[...])
    XCTAssertEqual(h.outcome, .fallback)
  }

  func testMultipleCryptoBitsFallBack() {
    var h = MpHandshake(key: 1)
    h.receiveSynAck(responderSynAck(responderKey: 9, flags: 0x03)[...])
    XCTAssertEqual(h.outcome, .fallback)
  }

  func testChecksumAdoptedWhenEitherRequires() {
    var h = MpHandshake(key: 1, requireChecksum: true)
    h.receiveSynAck(responderSynAck(responderKey: 9)[...])
    guard case .capable(let checksum) = h.outcome else { return XCTFail() }
    XCTAssertTrue(checksum)
  }

  func testMalformedBodyFallsBack() {
    var h = MpHandshake(key: 1)
    h.receiveSynAck([0xff, 0xff, 0xff][...])
    XCTAssertEqual(h.outcome, .fallback)
  }

  func testDecisionIsIdempotent() {
    var h = MpHandshake(key: 1)
    h.receiveSynAck(responderSynAck(responderKey: 9)[...])
    let first = h.outcome
    h.receiveSynAck(nil)
    XCTAssertEqual(h.outcome, first)
  }
}
