import Crypto
import Foundation
#if canImport(Darwin)
import Security
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A one-shot or limited-use enrollment secret. An operator mints setup
/// keys on the control plane; a device trades one for a peer token at
/// enrollment. TCS-gated meshes may skip setup keys entirely and enroll
/// against a TCS bearer token instead.
public struct SetupKey: Sendable, Hashable, Codable {
  public var id: PeerID
  /// The secret itself, `ms_key_…`. Only returned at creation; the registry
  /// stores the hash.
  public var label: String
  public var secretHash: Data
  public var expiresAt: Date?
  /// `nil` means unlimited use.
  public var usesRemaining: Int?

  public init(
    id: PeerID = PeerID(), label: String, secretHash: Data,
    expiresAt: Date? = nil, usesRemaining: Int? = nil
  ) {
    self.id = id
    self.label = label
    self.secretHash = secretHash
    self.expiresAt = expiresAt
    self.usesRemaining = usesRemaining
  }

  /// The wire form of a freshly minted setup key.
  public static func makeSecret() -> String {
    var bytes = [UInt8](repeating: 0, count: 24)
    _ = bytes.withUnsafeMutableBytes { SecRandomCompat.fill($0) }
    return "ms_key_" + Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// Hash stored instead of the secret — enrollment compares hashes.
  public static func hashSecret(_ secret: String) -> Data {
    Data(SHA256.hash(data: Data(secret.utf8)))
  }

  /// Whether the key can still enroll a device.
  public var isUsable: Bool {
    if let expiresAt, expiresAt < Date() { return false }
    if let usesRemaining, usesRemaining <= 0 { return false }
    return true
  }
}

/// Minimal system entropy wrapper so MeshScaleCore stays dependency-light.
/// `SecRandomCopyBytes` on Darwin, `getrandom(2)` elsewhere — both are
/// kernel CSPRNGs behind the same signature.
public enum SecRandomCompat {
  public static func fill(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
    #if canImport(Darwin)
    return SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!) == errSecSuccess
    #elseif canImport(Glibc) || canImport(Musl)
    return getrandom(buffer.baseAddress, buffer.count, 0) == buffer.count
    #elseif canImport(WASILibc)
    return buffer.withMemoryRebound(to: UInt8.self) { ptr in
      for i in 0..<ptr.count { ptr[i] = UInt8.random(in: .min ... .max) }
      return true
    }
    #else
    _ = buffer.withMemoryRebound(to: UInt8.self) { ptr in
      for i in 0..<ptr.count { ptr[i] = UInt8.random(in: .min ... .max) }
    }
    return true
    #endif
  }
}
