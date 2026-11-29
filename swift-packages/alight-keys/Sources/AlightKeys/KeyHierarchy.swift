import Crypto
import Foundation

/// Alight's symmetric key hierarchy: one root, every other key derived
/// deterministically along a typed path.
///
/// The hierarchy exists because asymmetric key establishment is the layer
/// quantum computers — and increasingly classical cryptanalysis — attack.
/// Nothing here depends on a hard mathematical problem: a 256-bit key's
/// security is brute force alone, which physics, not cryptography, bounds.
///
/// Paths are typed segments, `customer/acme` `user/u-123` `device/d-abc`
/// `purpose/meshscale-transport` `hour/474837`. Each step is one HKDF
/// expansion, so an intermediate key can be handed down without the root:
/// a customer's own infrastructure derives its device keys, never holding
/// the ACS master. Keys for different customers, purposes or hours are
/// independent — compromise of one is compromise of nothing else.
///
/// The mirror image of a derivation path is the IAM resource the key
/// belongs to, so policy speaks about keys in the same spelling as every
/// other resource.
public enum KeyHierarchy {

  /// One typed segment of a derivation path.
  public struct Segment: Sendable, Hashable, Codable, CustomStringConvertible {
    public var type: String
    public var id: String

    public init(_ type: String, _ id: String) {
      self.type = type
      self.id = id
    }

    public var description: String { "\(type)/\(id)" }

    /// The HKDF info string. NUL separates type from id — neither may hold
    /// one — so no pair of distinct segments can encode alike.
    var info: Data {
      var data = Data(type.utf8)
      data.append(0)
      data.append(contentsOf: id.utf8)
      return data
    }
  }

  /// A path of segments, root to leaf.
  public struct Path: Sendable, Hashable, Codable, CustomStringConvertible {
    public var segments: [Segment]

    public init(_ segments: [Segment]) {
      self.segments = segments
    }

    public var description: String { segments.map(\.description).joined(separator: " ") }

    public func appending(_ type: String, _ id: String) -> Path {
      Path(segments + [Segment(type, id)])
    }
  }

  /// Errors the hierarchy raises. Keys are never optional: either the
  /// inputs are well-formed and the derivation runs, or this is why not.
  public enum KeyError: Error, Equatable {
    case emptySegmentType
    case segmentHoldsNul
  }

  /// Derives the key at `path` under `root`. One HKDF expansion per
  /// segment, SHA-256 — the primitive hardware already accelerates on
  /// every device the fleet runs.
  public static func derive(root: SymmetricKey, path: Path) throws -> SymmetricKey {
    var key = root
    for segment in path.segments {
      guard !segment.type.isEmpty else { throw KeyError.emptySegmentType }
      guard !segment.type.utf8.contains(0), !segment.id.utf8.contains(0) else {
        throw KeyError.segmentHoldsNul
      }
      key = HKDF<SHA256>.deriveKey(
        inputKeyMaterial: key,
        salt: Data(),
        info: segment.info,
        outputByteCount: 32
      )
    }
    return key
  }

  /// The epoch hour a date falls in: hours since the unix epoch. Hourly
  /// keys rotate on this boundary; both sides of any channel derive the
  /// same key at the same time without a byte of distribution.
  public static func epochHour(at date: Date = Date()) -> UInt64 {
    UInt64(date.timeIntervalSince1970) / 3600
  }

  /// The hourly derivation of `key` at `hour` for `purpose`: the leaf
  /// every rotating channel key is. `purpose` separates uses so one
  /// channel's compromise never cascades into another's.
  public static func hourly(
    key: SymmetricKey, purpose: String, hour: UInt64
  ) throws -> SymmetricKey {
    var hourId = Data()
    var big = hour.bigEndian
    withUnsafeBytes(of: &big) { hourId.append(contentsOf: $0) }
    return try derive(
      root: key,
      path: Path([
        Segment("purpose", purpose),
        Segment("hour", hourId.base64EncodedString()),
      ])
    )
  }

  /// The hours a receiver accepts at `date`: the current hour and the one
  /// before, so a sender up to an hour behind — or a message crossing the
  /// boundary — never breaks. Rotation means anything older is poison:
  /// keys outside the window must be refused, or rotation is decoration.
  public static func acceptanceWindow(at date: Date = Date()) -> [UInt64] {
    let hour = epochHour(at: date)
    return hour > 0 ? [hour, hour - 1] : [hour]
  }
}
