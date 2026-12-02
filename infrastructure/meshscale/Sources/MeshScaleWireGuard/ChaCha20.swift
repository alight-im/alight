import Crypto
import Foundation
import MeshScaleCore

/// HChaCha20 and XChaCha20-Poly1305, built on the ChaCha round function.
/// WireGuard only needs the AEAD for one thing: encrypting the cookie in a
/// cookie-reply message (the DoS-mitigation path).
enum ChaCha20 {
  /// HChaCha20 derives the XChaCha20 subkey from a 16-byte nonce prefix.
  static func hChaCha20(key: Data, nonce: Data) -> Data {
    precondition(key.count == 32 && nonce.count == 16)
    var state = [UInt32](repeating: 0, count: 16)
    state[0] = 0x6170_7865
    state[1] = 0x3320_646E
    state[2] = 0x7962_2D32
    state[3] = 0x6B20_6574
    // Eight key words, then the nonce's four.
    for i in 0..<8 { state[4 + i] = load32(key, i * 4) }
    for i in 0..<4 { state[12 + i] = load32(nonce, nonce.startIndex + i * 4) }
    for _ in 0..<10 { doubleRound(&state) }
    var out = Data(capacity: 32)
    for i in [0, 1, 2, 3, 12, 13, 14, 15] { append32(&out, state[i]) }
    return out
  }

  static func load32(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(data[offset])
      | UInt32(data[offset + 1]) << 8
      | UInt32(data[offset + 2]) << 16
      | UInt32(data[offset + 3]) << 24
  }

  private static func append32(_ data: inout Data, _ value: UInt32) {
    data.append(UInt8(value & 0xFF))
    data.append(UInt8(value >> 8 & 0xFF))
    data.append(UInt8(value >> 16 & 0xFF))
    data.append(UInt8(value >> 24 & 0xFF))
  }

  private static func quarterRound(
    _ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int
  ) {
    state[a] = state[a] &+ state[b]
    state[d] = (state[d] ^ state[a]).rotateLeft(16)
    state[c] = state[c] &+ state[d]
    state[b] = (state[b] ^ state[c]).rotateLeft(12)
    state[a] = state[a] &+ state[b]
    state[d] = (state[d] ^ state[a]).rotateLeft(8)
    state[c] = state[c] &+ state[d]
    state[b] = (state[b] ^ state[c]).rotateLeft(7)
  }

  private static func doubleRound(_ state: inout [UInt32]) {
    quarterRound(&state, 0, 4, 8, 12)
    quarterRound(&state, 1, 5, 9, 13)
    quarterRound(&state, 2, 6, 10, 14)
    quarterRound(&state, 3, 7, 11, 15)
    quarterRound(&state, 0, 5, 10, 15)
    quarterRound(&state, 1, 6, 11, 12)
    quarterRound(&state, 2, 7, 8, 13)
    quarterRound(&state, 3, 4, 9, 14)
  }
}

/// XChaCha20-Poly1305 over swift-crypto's ChaChaPoly: HChaCha20 turns the
/// 24-byte nonce into a subkey, then it's an ordinary ChaCha20-Poly1305
/// seal under a nonce of `0x00000000 || nonce[16..<24]`.
enum XChaCha20Poly1305 {
  static func seal(
    _ plaintext: Data, using key: SymmetricKey, nonce: Data,
    authenticating ad: Data
  ) throws -> Data {
    let (subkey, chachaNonce) = try split(key: key, nonce: nonce)
    let box = try ChaChaPoly.seal(
      plaintext, using: subkey, nonce: chachaNonce, authenticating: ad)
    // Callers derive the nonce from the wire message — carry only
    // ciphertext + tag.
    return Data(box.ciphertext) + box.tag
  }

  static func open(
    _ combined: Data, using key: SymmetricKey, nonce: Data,
    authenticating ad: Data
  ) throws -> Data {
    let (subkey, chachaNonce) = try split(key: key, nonce: nonce)
    guard combined.count >= 16 else {
      throw MeshScaleError.malformed("xchacha20 sealed data too short")
    }
    return try ChaChaPoly.open(
      ChaChaPoly.SealedBox(
        nonce: chachaNonce,
        ciphertext: combined.prefix(combined.count - 16),
        tag: combined.suffix(16)),
      using: subkey, authenticating: ad)
  }

  private static func split(
    key: SymmetricKey, nonce: Data
  ) throws -> (SymmetricKey, ChaChaPoly.Nonce) {
    guard nonce.count == 24 else {
      throw MeshScaleError.malformed("XChaCha20 nonces are 24 bytes")
    }
    let keyData = key.withUnsafeBytes { Data($0) }
    let subkey = ChaCha20.hChaCha20(key: keyData, nonce: nonce[..<16])
    var chachaNonce = Data(repeating: 0, count: 4)
    chachaNonce.append(nonce[16..<24])
    return (SymmetricKey(data: subkey), try ChaChaPoly.Nonce(data: chachaNonce))
  }
}

extension UInt32 {
  fileprivate func rotateLeft(_ bits: Int) -> UInt32 {
    (self << bits) | (self >> (32 - bits))
  }
}
