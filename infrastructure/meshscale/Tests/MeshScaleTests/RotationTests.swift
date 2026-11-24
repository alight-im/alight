import Crypto
import Foundation
import MeshScaleCore
import Testing
@testable import MeshScaleWireGuard

/// Rotating transport keys end to end: the initiator keys its handshake
/// with the current hour's pair key, the responder reads the hour back out
/// of the initiation's timestamp and answers with the same key — the two
/// sides converge without ever exchanging the key, and a wrong or missing
/// key fails the handshake outright.
@Suite("rotating transport keys")
struct RotationTests {
  let alice = WireGuardPrivateKey()
  let bob = WireGuardPrivateKey()

  /// Runs a handshake where the initiator carries `initiatorKey` and the
  /// responder answers from `table`, keyed by the initiation's own hour —
  /// the exact lookup the engine performs.
  private func runHandshake(
    initiatorKey: PresharedKey?, table: [UInt64: PresharedKey]
  ) throws -> (initiator: TransportKeys, responder: TransportKeys) {
    var initiator = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: initiatorKey)
    let initiation = try initiator.makeInitiation()
    let responder = ResponderHandshake(localStatic: bob)
    let responded = try responder.consume(initiation) { _, timestamp in
      guard let hour = KeyRotation.hour(ofTimestamp: timestamp) else { return nil }
      return table[hour]
    }
    let finished = try initiator.consume(responded.response)
    return (finished.keys, responded.keys)
  }

  private func key(_ byte: UInt8) -> PresharedKey {
    PresharedKey(raw: Data(repeating: byte, count: 32))
  }

  @Test func bothEndsConvergeOnTheHoursKey() throws {
    let hour = KeyRotation.hour()
    let pairKey = key(7)
    let keys = try runHandshake(initiatorKey: pairKey, table: [hour: pairKey])
    let sendA = keys.initiator.send.withUnsafeBytes { Data($0) }
    let recvB = keys.responder.receive.withUnsafeBytes { Data($0) }
    #expect(sendA == recvB)
  }

  @Test func theWrongHoursKeyFailsTheHandshake() throws {
    let hour = KeyRotation.hour()
    // The initiator holds the current hour's key; the responder's table
    // was never refreshed and only knows last hour's — different bytes.
    // The initiation must fail, not silently downgrade.
    #expect(throws: (any Error).self) {
      _ = try runHandshake(initiatorKey: key(7), table: [hour - 1: key(9)])
    }
  }

  @Test func aMismatchedKeyNeverYieldsASession() throws {
    let hour = KeyRotation.hour()
    #expect(throws: (any Error).self) {
      _ = try runHandshake(initiatorKey: key(7), table: [hour: key(8)])
    }
  }

  @Test func theOverlapWindowAnswersThePreviousHour() throws {
    // Boundary overlap, as the engine tables it: the pull after the
    // boundary keeps both hours, so an initiation stamped in the previous
    // hour — in flight when the boundary crossed — still answers. The
    // closure sees the initiation's hour; here we prove the lookup shape
    // converges when the table carries the window.
    let hour = KeyRotation.hour()
    let pairKey = key(7)
    let keys = try runHandshake(
      initiatorKey: pairKey, table: [hour - 1: key(3), hour: pairKey])
    let sendA = keys.initiator.send.withUnsafeBytes { Data($0) }
    let recvB = keys.responder.receive.withUnsafeBytes { Data($0) }
    #expect(sendA == recvB)
  }

  @Test func tai64nTimestampsLandInTheirHour() throws {
    // The conversion the whole rotation keys on: a TAI64N timestamp made
    // now reads back as the current hour.
    var initiator = InitiatorHandshake(
      localStatic: alice, remoteStatic: bob.publicKey, presharedKey: nil)
    let initiation = try initiator.makeInitiation()
    var stamped: Data?
    _ = try ResponderHandshake(localStatic: bob).consume(initiation) { _, timestamp in
      stamped = timestamp
      return nil
    }
    let hour = try #require(stamped.flatMap(KeyRotation.hour(ofTimestamp:)))
    #expect(hour == KeyRotation.hour())
  }

  @Test func missingKeysFallBackToNoRotation() throws {
    // A peer outside the rotating fleet: the table is empty, the closure
    // answers nil, and the handshake proceeds unkeyed — the pre-rotation
    // behavior, unchanged.
    let keys = try runHandshake(initiatorKey: nil, table: [:])
    let sendA = keys.initiator.send.withUnsafeBytes { Data($0) }
    let recvB = keys.responder.receive.withUnsafeBytes { Data($0) }
    #expect(sendA == recvB)
  }
}
