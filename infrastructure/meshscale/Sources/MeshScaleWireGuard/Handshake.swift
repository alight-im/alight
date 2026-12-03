import Crypto
import Foundation
import MeshScaleCore
#if canImport(Darwin)
import Security
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The Noise_IKpsk2 handshake WireGuard runs on. One side initiates, the
/// other responds; both end holding the same two transport keys, swapped.
enum Noise {

  /// `HASH(CONSTRUCTION)` and `HASH(HASH(CONSTRUCTION) || IDENTIFIER)`,
  /// the handshake's fixed starting state.
  static let chainingKey0 = Blake2s.hash(
    Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8))
  static let hash0 = Blake2s.hash(
    chainingKey0 + Data("WireGuard v1 zx2c4 Jason@zx2c4.com".utf8))

  /// `KDFn`: HMAC-BLAKE2s expansion from the whitepaper.
  static func kdf(_ chainingKey: Data, _ input: Data, outputs: Int) -> [Data] {
    let t0 = input
    let t1 = Blake2s.hmac(key: chainingKey, t0 + Data([0x01]))
    guard outputs > 1 else { return [t1] }
    let t2 = Blake2s.hmac(key: chainingKey, t1 + t0 + Data([0x02]))
    guard outputs > 2 else { return [t1, t2] }
    let t3 = Blake2s.hmac(key: chainingKey, t2 + t0 + Data([0x03]))
    return [t1, t2, t3]
  }

  /// `MAC(key = HASH("mac1----" || peerStaticPub), message)` — `message` is
  /// everything before the mac1 field.
  static func mac1Key(for peerStaticPublic: WireGuardPublicKey) -> Data {
    Blake2s.hash(Data("mac1----".utf8) + peerStaticPublic.raw)
  }

  /// Handshake AEAD: the nonce is twelve zero bytes for every seal —
  /// each handshake key seals exactly once, `hash` is the ad.
  static func aead(
    key: Data, plaintext: Data, authenticating hash: Data
  ) throws -> Data {
    let nonce = try ChaChaPoly.Nonce(data: Data(repeating: 0, count: 12))
    let box = try ChaChaPoly.seal(
      plaintext, using: SymmetricKey(data: key),
      nonce: nonce, authenticating: hash)
    // WireGuard handshake fields are ciphertext+tag — the nonce is
    // implicitly zero.
    return Data(box.ciphertext) + box.tag
  }

  static func aeadOpen(
    key: Data, combined: Data, authenticating hash: Data
  ) throws -> Data {
    let nonce = try ChaChaPoly.Nonce(data: Data(repeating: 0, count: 12))
    guard combined.count >= 16 else {
      throw MeshScaleError.malformed("handshake aead field too short")
    }
    return try ChaChaPoly.open(
      ChaChaPoly.SealedBox(
        nonce: nonce,
        ciphertext: combined.prefix(combined.count - 16),
        tag: combined.suffix(16)),
      using: SymmetricKey(data: key), authenticating: hash)
  }

  /// X25519 with an all-zero check — a low-order point would collapse the
  /// session to a known key.
  static func dh(
    private privateKey: WireGuardPrivateKey, public publicKey: WireGuardPublicKey
  ) throws -> Data {
    try checkedSecret(privateKey.sharedSecret(with: publicKey))
  }

  static func dh(
    private privateKey: Curve25519.KeyAgreement.PrivateKey,
    public publicKey: WireGuardPublicKey
  ) throws -> Data {
    try checkedSecret(
      privateKey.sharedSecretFromKeyAgreement(
        with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey.raw)))
  }

  private static func checkedSecret(_ secret: SharedSecret) throws -> Data {
    let bytes = secret.withUnsafeBytes { Data($0) }
    guard bytes.count == 32, bytes.contains(where: { $0 != 0 }) else {
      throw MeshScaleError.cryptographicFailure("low-order Diffie-Hellman output")
    }
    return bytes
  }

  static func randomIndex() -> UInt32 {
    var value: UInt32 = 0
    _ = withUnsafeMutableBytes(of: &value) { fillRandom($0) }
    return value
  }

  static func fillRandom(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
    #if canImport(Darwin)
    return SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!) == errSecSuccess
    #elseif canImport(Glibc) || canImport(Musl)
    return getrandom(buffer.baseAddress, buffer.count, 0) == buffer.count
    #else
    var rng = SystemRandomNumberGenerator()
    return buffer.withMemoryRebound(to: UInt8.self) { ptr in
      for i in 0..<ptr.count { ptr[i] = UInt8.random(in: .min ... .max, using: &rng) }
      return true
    }
    #endif
  }

  static func randomBytes(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    _ = bytes.withUnsafeMutableBytes { fillRandom($0) }
    return Data(bytes)
  }
}

/// The initiator's half of one handshake attempt. `makeInitiation` starts
/// it; `consume` finishes it. On any failure the struct is discarded and a
/// fresh one is built for the retry.
struct InitiatorHandshake {
  private let localStatic: WireGuardPrivateKey
  private let remoteStatic: WireGuardPublicKey
  private let presharedKey: Data
  private var ephemeral = Curve25519.KeyAgreement.PrivateKey()
  private var chainingKey = Noise.chainingKey0
  private var hash = Noise.hash0
  /// Our session index — the responder echoes it as `receiver`.
  let localIndex = Noise.randomIndex()
  /// The last cookie the responder sent us, if any; carried into `mac2`.
  var cookie = Data(repeating: 0, count: 16)
  /// The `mac1` of the initiation we sent — the ad a cookie reply's
  /// encrypted cookie is authenticated against.
  private(set) var lastMAC1 = Data()

  init(
    localStatic: WireGuardPrivateKey, remoteStatic: WireGuardPublicKey,
    presharedKey: PresharedKey?
  ) {
    self.localStatic = localStatic
    self.remoteStatic = remoteStatic
    self.presharedKey = presharedKey?.raw ?? Data(repeating: 0, count: 32)
  }

  mutating func makeInitiation() throws -> HandshakeInitiation {
    ephemeral = Curve25519.KeyAgreement.PrivateKey()
    chainingKey = Noise.chainingKey0
    hash = Noise.hash0
    let ephemeralPublic = Data(ephemeral.publicKey.rawRepresentation)
    hash = Blake2s.hash(Noise.hash0 + ephemeralPublic)
    var keys = Noise.kdf(
      chainingKey, try Noise.dh(private: ephemeral, public: remoteStatic), outputs: 2)
    chainingKey = keys[0]
    let encryptedStatic = try Noise.aead(
      key: keys[1], plaintext: localStatic.publicKey.raw, authenticating: hash)
    hash = Blake2s.hash(hash + encryptedStatic)
    keys = Noise.kdf(
      chainingKey, try Noise.dh(private: localStatic, public: remoteStatic),
      outputs: 2)
    chainingKey = keys[0]
    let encryptedTimestamp = try Noise.aead(
      key: keys[1], plaintext: Tai64N.now(), authenticating: hash)
    hash = Blake2s.hash(hash + encryptedTimestamp)

    var initiation = HandshakeInitiation(
      sender: localIndex, ephemeral: ephemeralPublic,
      encryptedStatic: encryptedStatic, encryptedTimestamp: encryptedTimestamp,
      mac1: Data(repeating: 0, count: 16), mac2: Data(repeating: 0, count: 16))
    let serialized = initiation.serialize()
    initiation.mac1 = Blake2s.mac(
      key: Noise.mac1Key(for: remoteStatic),
      serialized[0..<serialized.count - 32],
      outputLength: 16)
    initiation.mac2 = cookie
    lastMAC1 = initiation.mac1
    return initiation
  }

  /// Decrypts a cookie reply: the cookie becomes this handshake's `mac2`
  /// on retry. The ad is our initiation's `mac1`, binding the cookie to
  /// the message that triggered it.
  mutating func applyCookieReply(_ reply: CookieReply) throws {
    guard reply.receiver == localIndex else {
      throw MeshScaleError.sessionFailed("cookie reply for another handshake")
    }
    let key = SymmetricKey(
      data: Blake2s.hash(Data("cookie--".utf8) + localStatic.publicKey.raw))
    cookie = try XChaCha20Poly1305.open(
      reply.encryptedCookie, using: key, nonce: reply.nonce,
      authenticating: lastMAC1)
  }

  /// Finishes the handshake. Returns the responder's session index and the
  /// transport keys — the initiator sends with `keys.send`, receives on
  /// `keys.receive`.
  mutating func consume(
    _ response: HandshakeResponse
  ) throws -> (peerIndex: UInt32, keys: TransportKeys) {
    guard response.receiver == localIndex else {
      throw MeshScaleError.sessionFailed("response addressed to a different index")
    }
    let serialized = response.serialize()
    guard Blake2s.mac(
      key: Noise.mac1Key(for: localStatic.publicKey),
      serialized[0..<serialized.count - 32],
      outputLength: 16) == response.mac1
    else {
      throw MeshScaleError.cryptographicFailure("response mac1 mismatch")
    }

    hash = Blake2s.hash(hash + response.ephemeral)
    let responderEphemeral = WireGuardPublicKey(raw: response.ephemeral)
    chainingKey = Noise.kdf(
      chainingKey, try Noise.dh(private: ephemeral, public: responderEphemeral),
      outputs: 1)[0]
    chainingKey = Noise.kdf(
      chainingKey, try Noise.dh(private: localStatic, public: responderEphemeral),
      outputs: 1)[0]
    let keys3 = Noise.kdf(chainingKey, presharedKey, outputs: 3)
    chainingKey = keys3[0]
    hash = Blake2s.hash(hash + keys3[1])
    _ = try Noise.aeadOpen(
      key: keys3[2], combined: response.encryptedEmpty, authenticating: hash)
    hash = Blake2s.hash(hash + response.encryptedEmpty)

    let transport = Noise.kdf(chainingKey, Data(), outputs: 2)
    return (
      peerIndex: response.sender,
      keys: TransportKeys(
        send: SymmetricKey(data: transport[0]),
        receive: SymmetricKey(data: transport[1]))
    )
  }
}

/// The responder's half. `consume` takes an initiation, produces the
/// response datagram and the finished session — or throws, in which case
/// nothing was learned and the datagram is dropped.
struct ResponderHandshake {
  private let localStatic: WireGuardPrivateKey
  private let localIndex = Noise.randomIndex()

  init(localStatic: WireGuardPrivateKey) {
    self.localStatic = localStatic
  }

  /// Consumes an initiation. `presharedKey` is evaluated once the
  /// initiator's identity is recovered from its encrypted static field —
  /// it looks the peer up and returns its preshared key, or throws (e.g.
  /// for an unenrolled key) to drop the datagram. The initiation's own
  /// TAI64N timestamp comes with it: rotating keys are chosen by the hour
  /// the initiator stamped, so a handshake crossing a rotation boundary
  /// answers with the key the initiator used, never the wrong side of it.
  func consume(
    _ initiation: HandshakeInitiation,
    presharedKey: (WireGuardPublicKey, Data) throws -> PresharedKey?
  ) throws -> (
    initiator: WireGuardPublicKey, response: HandshakeResponse,
    peerIndex: UInt32, keys: TransportKeys, timestamp: Data
  ) {
    let initiationBytes = initiation.serialize()
    guard Blake2s.mac(
      key: Noise.mac1Key(for: localStatic.publicKey),
      initiationBytes[0..<initiationBytes.count - 32],
      outputLength: 16) == initiation.mac1
    else {
      throw MeshScaleError.cryptographicFailure("initiation mac1 mismatch")
    }

    var chainingKey = Noise.chainingKey0
    var hash = Noise.hash0
    hash = Blake2s.hash(hash + initiation.ephemeral)
    var keys = Noise.kdf(
      chainingKey,
      try Noise.dh(
        private: localStatic, public: WireGuardPublicKey(raw: initiation.ephemeral)),
      outputs: 2)
    chainingKey = keys[0]
    let initiatorRaw = try Noise.aeadOpen(
      key: keys[1], combined: initiation.encryptedStatic, authenticating: hash)
    guard initiatorRaw.count == 32 else {
      throw MeshScaleError.cryptographicFailure("bad initiator static key")
    }
    let initiator = WireGuardPublicKey(raw: initiatorRaw)
    hash = Blake2s.hash(hash + initiation.encryptedStatic)
    keys = Noise.kdf(
      chainingKey, try Noise.dh(private: localStatic, public: initiator), outputs: 2)
    chainingKey = keys[0]
    let timestamp = try Noise.aeadOpen(
      key: keys[1], combined: initiation.encryptedTimestamp, authenticating: hash)
    guard timestamp.count == 12 else {
      throw MeshScaleError.cryptographicFailure("bad handshake timestamp")
    }
    // Freshness (anti-replay) is the engine's: it remembers each peer's
    // newest TAI64N and drops initiations that aren't strictly newer.
    hash = Blake2s.hash(hash + initiation.encryptedTimestamp)

    let peerPreshared = try presharedKey(initiator, timestamp)

    let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    let ephemeralPublic = Data(ephemeral.publicKey.rawRepresentation)
    hash = Blake2s.hash(hash + ephemeralPublic)
    chainingKey = Noise.kdf(
      chainingKey,
      try Noise.dh(
        private: ephemeral, public: WireGuardPublicKey(raw: initiation.ephemeral)),
      outputs: 1)[0]
    chainingKey = Noise.kdf(
      chainingKey, try Noise.dh(private: ephemeral, public: initiator), outputs: 1)[0]
    let keys3 = Noise.kdf(
      chainingKey, peerPreshared?.raw ?? Data(repeating: 0, count: 32), outputs: 3)
    chainingKey = keys3[0]
    hash = Blake2s.hash(hash + keys3[1])
    let encryptedEmpty = try Noise.aead(
      key: keys3[2], plaintext: Data(), authenticating: hash)
    hash = Blake2s.hash(hash + encryptedEmpty)

    var response = HandshakeResponse(
      sender: localIndex, receiver: initiation.sender,
      ephemeral: ephemeralPublic, encryptedEmpty: encryptedEmpty,
      mac1: Data(repeating: 0, count: 16), mac2: Data(repeating: 0, count: 16))
    let responseBytes = response.serialize()
    response.mac1 = Blake2s.mac(
      key: Noise.mac1Key(for: initiator),
      responseBytes[0..<responseBytes.count - 32],
      outputLength: 16)

    let transport = Noise.kdf(chainingKey, Data(), outputs: 2)
    return (
      initiator: initiator,
      response: response,
      peerIndex: initiation.sender,
      keys: TransportKeys(
        send: SymmetricKey(data: transport[1]),
        receive: SymmetricKey(data: transport[0])),
      timestamp: timestamp
    )
  }
}

/// The symmetric transport state after a completed handshake. `send` seals
/// outbound packets under an increasing counter; `receive` opens datagrams
/// against a replay window.
struct TransportKeys {
  var send: SymmetricKey
  var receive: SymmetricKey
}
