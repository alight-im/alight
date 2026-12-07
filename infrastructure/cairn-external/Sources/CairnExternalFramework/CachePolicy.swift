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

  /// The share of the volume's free space (counting what the cache holds)
  /// the cache may use by default: a fifth.
  public static let defaultBudgetFraction = 0.2

  /// Generated output is removed while the volume has less free than this
  /// share of its size (or `freeSpaceFloor`, whichever is more): a tenth.
  public static let defaultOutputFreeSpaceFraction = 0.1
  /// A workspace used more recently than this keeps its output whatever
  /// the volume holds: a build may be running there. One hour.
  public static let defaultOutputMinimumIdle: TimeInterval = 60 * 60
  /// A workspace idle this long with nothing unpushed is pruned: seven days.
  public static let defaultPruneIdle: TimeInterval = 7 * 24 * 60 * 60

  /// The most the blob store holds after a trim, in bytes: the budget's cap.
  public var blobLimit: UInt64
  /// The share of the volume the cache may hold: free space plus the
  /// cache's own bytes, times this. The budget is the smaller of that and
  /// `blobLimit`, so a filling disk shrinks the cache before it is full.
  public var budgetFraction: Double
  /// The share of the volume kept free by removing generated output, least
  /// recently used workspace first. 0 turns that off.
  public var outputFreeSpaceFraction: Double
  /// How long a workspace must be unused before its output can go.
  public var outputMinimumIdle: TimeInterval
  /// How long a workspace must be unused before it is pruned (its folder
  /// removed, its record kept). 0 turns pruning off.
  public var pruneIdle: TimeInterval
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
    treeListingsKept: Int = CachePolicy.defaultTreeListingsKept,
    budgetFraction: Double = CachePolicy.defaultBudgetFraction,
    outputFreeSpaceFraction: Double = CachePolicy.defaultOutputFreeSpaceFraction,
    outputMinimumIdle: TimeInterval = CachePolicy.defaultOutputMinimumIdle,
    pruneIdle: TimeInterval = CachePolicy.defaultPruneIdle
  ) {
    self.blobLimit = blobLimit
    self.budgetFraction = budgetFraction
    self.outputFreeSpaceFraction = outputFreeSpaceFraction
    self.outputMinimumIdle = outputMinimumIdle
    self.pruneIdle = pruneIdle
    self.freeSpaceFloor = freeSpaceFloor
    self.newestSnapshotsKept = newestSnapshotsKept
    self.treeListingsKept = treeListingsKept
  }

  private enum CodingKeys: String, CodingKey {
    case blobLimit, freeSpaceFloor, newestSnapshotsKept, treeListingsKept, budgetFraction
    case outputFreeSpaceFraction, outputMinimumIdle, pruneIdle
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
    budgetFraction = try container.decodeIfPresent(Double.self, forKey: .budgetFraction)
      ?? Self.defaultBudgetFraction
    outputFreeSpaceFraction =
      try container.decodeIfPresent(Double.self, forKey: .outputFreeSpaceFraction)
      ?? Self.defaultOutputFreeSpaceFraction
    outputMinimumIdle = try container.decodeIfPresent(TimeInterval.self, forKey: .outputMinimumIdle)
      ?? Self.defaultOutputMinimumIdle
    pruneIdle = try container.decodeIfPresent(TimeInterval.self, forKey: .pruneIdle)
      ?? Self.defaultPruneIdle
  }

  /// The bytes of generated output to remove from a volume of `capacity`
  /// bytes with `available` free: what brings it back to its free-space
  /// target.
  public func outputBytesToFree(available: UInt64?, capacity: UInt64?) -> UInt64 {
    guard let available, outputFreeSpaceFraction > 0 else { return 0 }
    let share = capacity.map { UInt64(Double($0) * min(1, outputFreeSpaceFraction)) } ?? 0
    let target = max(freeSpaceFloor, share)
    return target > available ? target - available : 0
  }

  /// The machine-wide budget for a cache holding `cached` bytes on a volume
  /// with `available` bytes free: the cap, or the volume share when that is
  /// smaller.
  public func budget(cached: UInt64, available: UInt64?) -> UInt64 {
    guard let available, budgetFraction > 0 else { return blobLimit }
    let share = Double(available &+ cached) * min(1, budgetFraction)
    return min(blobLimit, share >= Double(UInt64.max) ? blobLimit : UInt64(share))
  }

  /// The bytes to free from a cache holding `cached` bytes: what is over
  /// the budget, or more when the volume is under its free-space floor.
  public func bytesToFree(cached: UInt64, available: UInt64?) -> UInt64 {
    let budget = budget(cached: cached, available: available)
    var toFree = cached > budget ? cached - budget : 0
    if let available, available < freeSpaceFloor {
      toFree = max(toFree, freeSpaceFloor - available)
    }
    return toFree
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
