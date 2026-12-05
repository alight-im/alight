//! How much the machine cache may hold: the blob store's limit, the free
//! space the volume keeps, and how many recent snapshot lists stay. Kept
//! in `<home>/cache-policy.kten`; `cairn cache limit` changes it.

import CairnAPIExternalFramework
import Foundation
import Kten

/// The machine cache's policy (see `docs/MACHINE-CACHE-AND-FSKIT.md`).
public struct CachePolicy: Codable, Sendable, Equatable {
  /// The blob store's default limit: 4 GiB.
  public static let defaultBlobLimit: UInt64 = 4 << 30
  /// The free space a trim keeps on the cache's volume by default: 2 GiB,
  /// the floor the client already refuses to download into.
  public static let defaultFreeSpaceFloor: UInt64 = 2 << 30
  /// Snapshot lists kept per repository and prefix beyond the bases of
  /// this machine's workspaces.
  public static let defaultNewestSnapshotsKept = 2
  /// Folder listings kept by tree id. They are immutable cache entries, but
  /// one file per accessed folder version otherwise grows without bound.
  public static let defaultTreeListingsKept = 1_024

  /// The most the blob store holds after a trim, in bytes.
  public var blobLimit: UInt64
  /// The free space a trim leaves on the volume, evicting below the limit
  /// when the volume is fuller than that.
  public var freeSpaceFloor: UInt64
  /// How many of the newest snapshot lists stay per repository and prefix.
  public var newestSnapshotsKept: Int
  /// How many recently used folder listings stay in the tree cache.
  public var treeListingsKept: Int

  public init(
    blobLimit: UInt64 = CachePolicy.defaultBlobLimit,
    freeSpaceFloor: UInt64 = CachePolicy.defaultFreeSpaceFloor,
    newestSnapshotsKept: Int = CachePolicy.defaultNewestSnapshotsKept,
    treeListingsKept: Int = CachePolicy.defaultTreeListingsKept
  ) {
    self.blobLimit = blobLimit
    self.freeSpaceFloor = freeSpaceFloor
    self.newestSnapshotsKept = newestSnapshotsKept
    self.treeListingsKept = treeListingsKept
  }

  private enum CodingKeys: String, CodingKey {
    case blobLimit, freeSpaceFloor, newestSnapshotsKept, treeListingsKept
  }

  /// Reads a policy saved before a field existed. Every absent field takes
  /// its default rather than invalidating the machine's saved blob limit.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    blobLimit = try container.decodeIfPresent(UInt64.self, forKey: .blobLimit)
      ?? Self.defaultBlobLimit
    freeSpaceFloor = try container.decodeIfPresent(UInt64.self, forKey: .freeSpaceFloor)
      ?? Self.defaultFreeSpaceFloor
    newestSnapshotsKept = try container.decodeIfPresent(Int.self, forKey: .newestSnapshotsKept)
      ?? Self.defaultNewestSnapshotsKept
    treeListingsKept = try container.decodeIfPresent(Int.self, forKey: .treeListingsKept)
      ?? Self.defaultTreeListingsKept
  }

  /// `<home>/cache-policy.kten`.
  public static func file(in store: LocalStore) -> URL {
    store.home.appendingPathComponent("cache-policy.kten")
  }

  /// The saved policy, or the defaults when none was saved.
  public static func load(from store: LocalStore) -> CachePolicy {
    store.load(CachePolicy.self, from: file(in: store)) ?? CachePolicy()
  }

  /// Saves the policy for every Cairn process on this machine.
  public func save(to store: LocalStore) throws {
    try store.save(self, to: CachePolicy.file(in: store))
  }
}

// MARK: - sizes as people write them

/// A size as `cairn cache limit` takes it: bytes, or a number with `K`,
/// `M`, `G` or `T` (powers of 1024, an optional `B`/`iB`): `4G`, `512M`,
/// `1.5GiB`.
public func parseByteSize(_ text: String) throws -> UInt64 {
  let trimmed = text.trimmingCharacters(in: .whitespaces).uppercased()
  var number = trimmed
  for suffix in ["IB", "B"] where number.hasSuffix(suffix) && number.count > suffix.count {
    number.removeLast(suffix.count)
    break
  }
  let units: [Character: Double] = ["K": 0x1p10, "M": 0x1p20, "G": 0x1p30, "T": 0x1p40]
  var multiplier = 1.0
  if let last = number.last, let unit = units[last] {
    multiplier = unit
    number.removeLast()
  }
  guard let value = Double(number), value.isFinite, value >= 0,
    value * multiplier < Double(UInt64.max)
  else {
    throw ClientError("`\(text)` is not a size (write it like 4G, 512M or 1048576)")
  }
  return UInt64((value * multiplier).rounded())
}

/// A byte count for people: `4.0 GiB`, `512 MiB`, `17 KiB`, `12 B`.
public func formatByteSize(_ bytes: UInt64) -> String {
  let units = ["B", "KiB", "MiB", "GiB", "TiB"]
  var value = Double(bytes)
  var unit = 0
  while value >= 1024, unit < units.count - 1 {
    value /= 1024
    unit += 1
  }
  if unit == 0 { return "\(bytes) B" }
  return value >= 100
    ? "\(Int(value.rounded())) \(units[unit])"
    : "\(String(format: "%.1f", value)) \(units[unit])"
}
