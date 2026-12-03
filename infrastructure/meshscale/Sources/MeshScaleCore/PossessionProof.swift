import Crypto
import Foundation

/// Proof of possession for control-plane registration.
///
/// The signal and relay servers route by claimed public key, so a claim
/// must be proven: anyone could otherwise register a victim's key and
/// starve its rendezvous. The proof is a one-round challenge: the server
/// mints an ephemeral X25519 keypair and a nonce, the client answers with
/// HMAC over the nonce keyed by the ephemeral–static shared secret —
/// which only the holder of the claimed key's private half can compute.
/// Challenges are per-connection and single-use, so a proof never replays
/// onto another connection.
public enum PossessionProof {
  /// What the server sends: its ephemeral public half and the nonce.
  public struct Challenge: Sendable, Codable {
    public var ephemeralPublicKey: Data
    public var nonce: Data

    public init(ephemeralPublicKey: Data, nonce: Data) {
      self.ephemeralPublicKey = ephemeralPublicKey
      self.nonce = nonce
    }
  }

  /// A fresh challenge and the ephemeral private half the server keeps
  /// until the answer arrives.
  public static func makeChallenge() -> (Challenge, Curve25519.KeyAgreement.PrivateKey) {
    let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    var nonce = [UInt8](repeating: 0, count: 32)
    _ = nonce.withUnsafeMutableBytes { SecRandomCompat.fill($0) }
    return (
      Challenge(
        ephemeralPublicKey: ephemeral.publicKey.rawRepresentation,
        nonce: Data(nonce)),
      ephemeral
    )
  }

  /// The client's answer: proof it holds `privateKey`.
  public static func answer(
    _ challenge: Challenge, proving privateKey: WireGuardPrivateKey
  ) throws -> Data {
    guard let ephemeralPublic = try? Curve25519.KeyAgreement.PublicKey(
      rawRepresentation: challenge.ephemeralPublicKey)
    else {
      throw MeshScaleError.malformed("the challenge's ephemeral key is invalid")
    }
    let shared = try privateKey.key.sharedSecretFromKeyAgreement(with: ephemeralPublic)
    return Data(mac(shared: shared, nonce: challenge.nonce))
  }

  /// The server's side: recompute the shared secret against the claimed
  /// public key and compare in constant time.
  public static func verify(
    _ proof: Data, challenge: Challenge,
    ephemeral: Curve25519.KeyAgreement.PrivateKey,
    claimedPublicKey: WireGuardPublicKey
  ) throws -> Bool {
    let claimed = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: claimedPublicKey.raw)
    let shared = try ephemeral.sharedSecretFromKeyAgreement(with: claimed)
    let expected = mac(shared: shared, nonce: challenge.nonce)
    return proof.constantTimeEquals(Data(expected))
  }

  private static func mac(shared: SharedSecret, nonce: Data) -> HMAC<SHA256>.MAC {
    let key = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: Data(),
      sharedInfo: Data("meshscale-registration-proof-v1".utf8), outputByteCount: 32)
    return HMAC<SHA256>.authenticationCode(for: nonce, using: key)
  }
}

extension Data {
  /// Constant-time equality for authentication data — a proof comparison
  /// must not leak where it failed.
  func constantTimeEquals(_ other: Data) -> Bool {
    guard count == other.count else { return false }
    var difference: UInt8 = 0
    for index in 0 ..< count { difference |= self[index] ^ other[index] }
    return difference == 0
  }
}
