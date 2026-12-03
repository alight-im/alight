import Crypto
import Foundation
import MeshScaleCore
import Testing
@testable import MeshScaleWireGuard

/// The Noise_IK handshake run between two in-process peers — no network,
/// just the wire messages passed across. Proves both halves derive the
/// same transport keys.
@Suite("WireGuard handshake")
struct HandshakeTests {
  let alice = WireGuardPrivateKey()
  let bob = WireGuardPrivateKey()

  @Test func initiationWireFormat() throws {
    var handshake = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: nil)
    let initiation = try handshake.makeInitiation().serialize()
    #expect(initiation.count == 148)
    #expect(initiation.loadLE32(0) == 1)
  }

  @Test func handshakeDerivesMatchingKeys() throws {
    var initiator = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: nil)
    let initiation = try initiator.makeInitiation()
    let responder = ResponderHandshake(localStatic: bob)
    var claimedInitiator: WireGuardPublicKey?
    let responded = try responder.consume(initiation) { publicKey, _ in
      claimedInitiator = publicKey
      return nil
    }
    #expect(claimedInitiator == alice.publicKey)
    let finished = try initiator.consume(responded.response)
    let sendA = finished.keys.send.withUnsafeBytes { Data($0) }
    let recvA = finished.keys.receive.withUnsafeBytes { Data($0) }
    let sendB = responded.keys.send.withUnsafeBytes { Data($0) }
    let recvB = responded.keys.receive.withUnsafeBytes { Data($0) }
    #expect(sendA == recvB)
    #expect(recvA == sendB)
    #expect(sendA != sendB)
  }

  @Test func responseRoundTripsThroughItsWireFormat() throws {
    var initiator = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: nil)
    let responded = try ResponderHandshake(localStatic: bob)
      .consume(try initiator.makeInitiation()) { _, _ in nil }
    let bytes = responded.response.serialize()
    #expect(bytes.count == WireGuardMessage.responseLength)
    let parsed = try #require(HandshakeResponse(parsing: bytes))
    #expect(parsed == responded.response)
    _ = try initiator.consume(parsed)
  }

  /// draft-irtf-cfrg-xchacha §2.2.1.
  @Test func hChaCha20MatchesTheDraftTestVector() {
    let key = Data(0..<32)
    let nonce = Data([
      0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x4a,
      0x00, 0x00, 0x00, 0x00, 0x31, 0x41, 0x59, 0x27,
    ])
    let subkey = ChaCha20.hChaCha20(key: key, nonce: nonce)
    let hex = subkey.map { String(format: "%02x", $0) }.joined()
    #expect(hex == "82413b4227b27bfed30e42508a877d73a0f9e4d58a74a853c12ec41326d3ecdc")
  }

  @Test func transportRoundTripBothDirections() throws {
    var initiator = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: nil)
    let initiation = try initiator.makeInitiation()
    let responder = ResponderHandshake(localStatic: bob)
    let responded = try responder.consume(initiation) { _, _ in nil }
    let finished = try initiator.consume(responded.response)

    var aliceSession = TransportSession(
      peerIndex: finished.peerIndex, localIndex: initiation.sender,
      keys: finished.keys, isInitiator: true)
    var bobSession = TransportSession(
      peerIndex: responded.peerIndex, localIndex: responded.response.sender,
      keys: responded.keys, isInitiator: false)

    let packet = Data("hello mesh".utf8)
    var datagram = try aliceSession.seal(packet)
    #expect(datagram.loadLE32(0) == 4)
    let parsed = try #require(TransportDatagram(parsing: datagram))
    #expect(try bobSession.open(parsed) == packet)

    datagram = try bobSession.seal(Data("reply".utf8))
    let reply = try #require(TransportDatagram(parsing: datagram))
    #expect(try aliceSession.open(reply) == Data("reply".utf8))
  }

  @Test func tamperedInitiationIsRejected() throws {
    var initiator = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: nil)
    var raw = try initiator.makeInitiation().serialize()
    raw[20] ^= 0xFF
    let tampered = try #require(HandshakeInitiation(parsing: raw))
    let responder = ResponderHandshake(localStatic: bob)
    #expect(throws: (any Error).self) {
      try responder.consume(tampered) { _, _ in nil }
    }
  }

  @Test func presharedKeyMismatchFails() throws {
    let psk = PresharedKey(raw: Data(repeating: 0xAB, count: 32))
    var initiator = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: psk)
    let initiation = try initiator.makeInitiation()
    let responder = ResponderHandshake(localStatic: bob)
    let responded = try responder.consume(initiation) { _, _ in nil }
    #expect(throws: (any Error).self) {
      try initiator.consume(responded.response)
    }
  }
}
