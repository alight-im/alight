import Crypto
import Foundation

/// What peers exchange over the signal channel to find each other.
/// `hello` announces candidate endpoints; `helloAck` completes the
/// rendezvous both directions, after which the pair attempts direct UDP.
public struct SignalPayload: Sendable, Hashable, Codable {
  public var peerID: PeerID
  /// Candidate endpoints the sender believes it is reachable at: observed
  /// reflexive addresses plus its local listen port.
  public var endpoints: [Endpoint]
  /// Correlates a hello with its ack so roaming re-hellos don't confuse a
  /// pair that is already mid-handshake.
  public var nonce: Data

  public init(peerID: PeerID, endpoints: [Endpoint], nonce: Data = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })) {
    self.peerID = peerID
    self.endpoints = endpoints
    self.nonce = nonce
  }
}

/// A sealed signal message routed by the signal server. The server sees
/// only `from`, `to` and `timestamp`; the payload is ChaChaPoly-sealed with
/// a key derived from the two peers' WireGuard keypairs, so the control
/// plane cannot read or forge rendezvous traffic.
public struct SignalEnvelope: Sendable, Hashable, Codable {
  public var from: WireGuardPublicKey
  public var to: WireGuardPublicKey
  /// ChaChaPoly nonce for the sealed payload.
  public var nonce: Data
  /// Domain-separation salt for the HKDF that produces the sealing key.
  public var salt: Data
  public var ciphertext: Data
  public var timestamp: Date

  /// Seals a payload from `sender` to `recipient`.
  public static func seal(
    _ payload: SignalPayload,
    from sender: WireGuardPrivateKey,
    to recipient: WireGuardPublicKey
  ) throws -> SignalEnvelope {
    let nonce = randomBytes(12)
    let salt = randomBytes(16)
    let shared = try sender.sharedSecret(with: recipient)
    let key = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: salt,
      sharedInfo: Data("meshscale-signal-v1".utf8), outputByteCount: 32)
    let box = try ChaChaPoly.seal(
      JSONEncoder().encode(payload), using: key, nonce: ChaChaPoly.Nonce(data: nonce))
    return SignalEnvelope(
      from: sender.publicKey, to: recipient,
      nonce: nonce, salt: salt, ciphertext: box.combined, timestamp: Date())
  }

  /// Opens a sealed envelope addressed to `recipient`.
  public static func open(
    _ envelope: SignalEnvelope,
    recipient: WireGuardPrivateKey
  ) throws -> SignalPayload {
    guard envelope.to == recipient.publicKey else {
      throw MeshScaleError.cryptographicFailure("envelope addressed to a different peer")
    }
    let shared = try recipient.sharedSecret(with: envelope.from)
    let key = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: envelope.salt,
      sharedInfo: Data("meshscale-signal-v1".utf8), outputByteCount: 32)
    let box = try ChaChaPoly.SealedBox(combined: envelope.ciphertext)
    let plain = try ChaChaPoly.open(box, using: key)
    return try JSONDecoder().decode(SignalPayload.self, from: plain)
  }

  private static func randomBytes(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    _ = bytes.withUnsafeMutableBytes { SecRandomCompat.fill($0) }
    return Data(bytes)
  }
}
