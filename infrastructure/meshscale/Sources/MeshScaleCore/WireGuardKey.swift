import Crypto
import Foundation

/// A WireGuard static private key (Curve25519), serialized as base64 like
/// `wg` tooling prints it.
public struct WireGuardPrivateKey: Sendable {
  let key: Curve25519.KeyAgreement.PrivateKey

  /// Generates a fresh keypair.
  public init() {
    key = Curve25519.KeyAgreement.PrivateKey()
  }

  /// Restores a key from its 32-byte base64 form.
  public init(base64: String) throws {
    guard let raw = Data(base64Encoded: base64), raw.count == 32 else {
      throw MeshScaleError.malformed("WireGuard private key must be 32 bytes of base64")
    }
    key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
  }

  public var publicKey: WireGuardPublicKey {
    WireGuardPublicKey(raw: key.publicKey.rawRepresentation)
  }

  /// The 44-character base64 encoding `wg` uses.
  public var base64: String { key.rawRepresentation.base64EncodedString() }

  /// X25519 agreement against another party's public key — used by the
  /// handshake and by the signal channel's message sealing.
  public func sharedSecret(with publicKey: WireGuardPublicKey) throws -> SharedSecret {
    try key.sharedSecretFromKeyAgreement(
      with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey.raw))
  }
}

/// A peer's WireGuard public key: the identity every MeshScale protocol
/// message is addressed by.
public struct WireGuardPublicKey: Sendable, Hashable, Codable, CustomStringConvertible {
  /// The 32-byte X25519 public key.
  public let raw: Data

  public init(raw: Data) {
    precondition(raw.count == 32, "WireGuard public keys are 32 bytes")
    self.raw = raw
  }

  public init?(base64: String) {
    guard let raw = Data(base64Encoded: base64), raw.count == 32 else { return nil }
    self.raw = raw
  }

  public var base64: String { raw.base64EncodedString() }
  public var description: String { base64 }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let key = WireGuardPublicKey(base64: text) else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "invalid WireGuard public key \(text)")
    }
    self = key
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(base64)
  }
}

/// An optional WireGuard preshared key, mixed into session derivation for
/// post-quantum hedging.
public struct PresharedKey: Sendable, Hashable {
  public let raw: Data

  public init(raw: Data) {
    precondition(raw.count == 32, "preshared keys are 32 bytes")
    self.raw = raw
  }
}
