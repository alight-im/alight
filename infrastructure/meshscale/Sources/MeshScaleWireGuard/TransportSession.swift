import Crypto
import Foundation
import MeshScaleCore

/// A live WireGuard session: seals outbound packets, opens inbound
/// datagrams with replay protection. One session per peer; a new handshake
/// replaces it wholesale.
///
/// Not an actor itself — owned by `PeerSession`, which serializes access.
struct TransportSession {
  /// The peer's session index — goes in the `receiver` field we send.
  let peerIndex: UInt32
  /// Our index for this session — filters inbound datagrams.
  let localIndex: UInt32
  private var sendKey: SymmetricKey
  private var receiveKey: SymmetricKey
  /// WireGuard rekeys after this many transport messages or `lifetime`.
  private(set) var sentCount: UInt64 = 0
  /// Highest counter accepted so far, with a 2048-message replay window
  /// as a ring of bits indexed `counter mod 2048`.
  private var receiveTop: UInt64 = 0
  private var receiveBitmap = [UInt64](repeating: 0, count: Self.replayWindow / 64)
  private var receivedAny = false
  let establishedAt = Date()
  /// Whether this side sent the initiation. Only the initiator re-keys a
  /// session on age, so two peers never race each other's handshakes.
  let isInitiator: Bool

  static let replayWindow = 2048
  /// The initiator starts a new handshake after two minutes (WireGuard's
  /// REKEY_AFTER_TIME) …
  static let lifetime: TimeInterval = 120
  /// … and nobody sends or accepts on a session after three
  /// (REJECT_AFTER_TIME).
  static let rejectAfter: TimeInterval = 180

  init(peerIndex: UInt32, localIndex: UInt32, keys: TransportKeys, isInitiator: Bool) {
    self.peerIndex = peerIndex
    self.localIndex = localIndex
    self.isInitiator = isInitiator
    sendKey = keys.send
    receiveKey = keys.receive
  }

  /// Whether this side should start a new handshake: it initiated this
  /// session and the session aged past ``lifetime``, or the send counter
  /// nears exhaustion (either side).
  var needsRekey: Bool {
    (isInitiator && Date().timeIntervalSince(establishedAt) > Self.lifetime)
      || sentCount > UInt64.max - UInt64(Self.replayWindow) * 2
  }

  /// Whether the session is too old to send or receive on at all.
  var isExpired: Bool {
    Date().timeIntervalSince(establishedAt) > Self.rejectAfter
  }

  /// Seals an IP packet into a transport datagram.
  mutating func seal(_ packet: Data) throws -> Data {
    let counter = sentCount
    var nonceBytes = Data(repeating: 0, count: 4)
    var le = counter.littleEndian
    nonceBytes.append(Data(bytes: &le, count: 8))
    let box = try ChaChaPoly.seal(
      packet, using: sendKey, nonce: ChaChaPoly.Nonce(data: nonceBytes))
    sentCount += 1
    // WireGuard carries ciphertext+tag without the nonce — the counter
    // in the header reconstructs it.
    return TransportDatagram(
      receiver: peerIndex, counter: counter,
      ciphertext: Data(box.ciphertext) + box.tag
    ).serialize()
  }

  /// Opens a transport datagram. Rejects replays outside the window.
  mutating func open(_ datagram: TransportDatagram) throws -> Data {
    guard datagram.receiver == localIndex else {
      throw MeshScaleError.sessionFailed("datagram for another session")
    }
    let counter = datagram.counter
    guard receivedAny ? accept(counter: counter) : true else {
      throw MeshScaleError.cryptographicFailure("replayed transport datagram")
    }
    var nonceBytes = Data(repeating: 0, count: 4)
    var le = counter.littleEndian
    nonceBytes.append(Data(bytes: &le, count: 8))
    guard datagram.ciphertext.count >= 16 else {
      throw MeshScaleError.malformed("transport datagram too short")
    }
    let tag = datagram.ciphertext.suffix(16)
    let body = datagram.ciphertext.prefix(
      datagram.ciphertext.count - 16)
    let plaintext = try ChaChaPoly.open(
      ChaChaPoly.SealedBox(
        nonce: ChaChaPoly.Nonce(data: nonceBytes),
        ciphertext: body, tag: tag),
      using: receiveKey)
    // Commit the window only after a successful open.
    commitWindow(counter: counter)
    return plaintext
  }

  /// Whether `counter` is inside the sliding accept window and not already
  /// seen. Does not mutate — `open` commits after decryption succeeds.
  private func accept(counter: UInt64) -> Bool {
    guard receivedAny else { return true }
    if counter > receiveTop { return true }
    guard receiveTop - counter < Self.replayWindow else { return false }
    return !bit(counter)
  }

  private mutating func commitWindow(counter: UInt64) {
    if !receivedAny {
      receivedAny = true
      receiveTop = counter
      setBit(counter)
      return
    }
    if counter > receiveTop {
      if counter - receiveTop >= Self.replayWindow {
        receiveBitmap = [UInt64](repeating: 0, count: Self.replayWindow / 64)
      } else {
        for stale in (receiveTop + 1)...counter { clearBit(stale) }
      }
      receiveTop = counter
    }
    setBit(counter)
  }

  private func bit(_ counter: UInt64) -> Bool {
    receiveBitmap[Int(counter % UInt64(Self.replayWindow)) / 64]
      & (1 << (counter % 64)) != 0
  }

  private mutating func setBit(_ counter: UInt64) {
    receiveBitmap[Int(counter % UInt64(Self.replayWindow)) / 64] |= 1 << (counter % 64)
  }

  private mutating func clearBit(_ counter: UInt64) {
    receiveBitmap[Int(counter % UInt64(Self.replayWindow)) / 64] &= ~(1 << (counter % 64))
  }
}
