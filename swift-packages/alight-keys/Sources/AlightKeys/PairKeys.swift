import Crypto
import Foundation

/// A pair key: the shared secret two devices alone hold, brokered by the
/// key authority.
///
/// Symmetric cryptography cannot manufacture a secret between two parties
/// out of nothing — someone both ends trust has to introduce them. That is
/// the authority's one irreducible role: it holds the hierarchy root, so
/// it can derive every device's keys, and it uses them only to deliver
/// pair keys sealed for each end. Every other operation in the system —
/// rotation, channel sealing, purpose separation — both sides derive
/// locally without the authority in the middle.
public struct PairKey: Sendable, Hashable, Codable {
  /// The two devices the key is for, canonical order — a pair has no
  /// direction, so the lexicographically smaller id always comes first
  /// and either side computing the pair's identity finds the same one.
  public var devices: (first: String, second: String)
  /// The key itself, 32 bytes. The authority derives it from the
  /// hierarchy root for the pair, purpose and hour — never random, never
  /// stored — so both ends asking in the same hour receive the same key
  /// and the authority keeps no key database. Derivation is safe here
  /// because devices never hold ancestor keys: only the authority can
  /// compute anything in the hierarchy.
  public var key: SymmetricKey
  /// The hour this key becomes usable. Rotation distributes keys ahead of
  /// their hour, so the boundary never interrupts traffic.
  public var hour: UInt64

  public init(device first: String, device second: String, key: SymmetricKey, hour: UInt64) {
    let ordered = [first, second].sorted()
    self.devices = (ordered[0], ordered[1])
    self.key = key
    self.hour = hour
  }

}

extension PairKey {
  /// Equality and hashing are the key's bytes, not the box they came in.
  public static func == (one: PairKey, other: PairKey) -> Bool {
    one.devices == other.devices && one.hour == other.hour
      && one.key.withUnsafeBytes { Data($0) } == other.key.withUnsafeBytes { Data($0) }
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(devices.first)
    hasher.combine(devices.second)
    hasher.combine(hour)
    hasher.combine(key.withUnsafeBytes { Data($0) })
  }

  enum CodingKeys: String, CodingKey {
    case first, second, key, hour
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    devices = (
      try container.decode(String.self, forKey: .first),
      try container.decode(String.self, forKey: .second)
    )
    key = SymmetricKey(data: try container.decode(Data.self, forKey: .key))
    hour = try container.decode(UInt64.self, forKey: .hour)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(devices.first, forKey: .first)
    try container.encode(devices.second, forKey: .second)
    try container.encode(key.withUnsafeBytes { Data($0) }, forKey: .key)
    try container.encode(hour, forKey: .hour)
  }
}
