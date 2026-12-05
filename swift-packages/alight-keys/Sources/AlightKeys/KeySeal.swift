import Crypto
import Foundation

/// AES-256-GCM sealing with a bound context, the one envelope every key
/// and secret in the hierarchy travels in.
///
/// The context is additional authenticated data, in the spirit of AWS's
/// EncryptionContext: what the key is for is part of the ciphertext, so a
/// ciphertext cut from one purpose cannot be pasted into another. Wire
/// format: `nonce(12) ‖ ciphertext ‖ tag(16)`.
public enum KeySeal {

  public enum SealError: Error, Equatable {
    case malformed
    case wrongKeyOrContext
  }

  public static func seal(
    _ plaintext: Data, with key: SymmetricKey, context: Data
  ) throws -> Data {
    let nonce = AES.GCM.Nonce()
    let box = try AES.GCM.seal(
      plaintext, using: key, nonce: nonce, authenticating: context)
    guard let combined = box.combined else {
      // `combined` is nil only when the pieces were assembled by hand;
      // seal always produces a complete box.
      throw SealError.malformed
    }
    return combined
  }

  public static func open(
    _ sealed: Data, with key: SymmetricKey, context: Data
  ) throws -> Data {
    guard sealed.count >= 12 + 16 else { throw SealError.malformed }
    do {
      let box = try AES.GCM.SealedBox(combined: sealed)
      return try AES.GCM.open(box, using: key, authenticating: context)
    } catch {
      // GCM authentication failure conflates a wrong key, a wrong context
      // and a tampered ciphertext by design — they are indistinguishable
      // and must stay so.
      throw SealError.wrongKeyOrContext
    }
  }

  /// Convenience for the common string context.
  public static func seal(
    _ plaintext: Data, with key: SymmetricKey, context: String
  ) throws -> Data {
    try seal(plaintext, with: key, context: Data(context.utf8))
  }

  public static func open(
    _ sealed: Data, with key: SymmetricKey, context: String
  ) throws -> Data {
    try open(sealed, with: key, context: Data(context.utf8))
  }
}
