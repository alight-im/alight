/// A sorted table the store found damaged and works around.
public struct StorageDamage: Sendable, Equatable {
  /// What part of the table is damaged, which decides what the store does.
  public enum Kind: String, Sendable {
    /// The Bloom filter is unreadable. The table is read without it, nothing
    /// is lost, and the next compaction that takes the table rewrites it.
    case filter
    /// The footer or index is unreadable, or the file is missing: every read
    /// that reaches the table's keys fails, and compaction leaves it alone
    /// until it is salvaged (`harmony-database-repair`).
    case unavailable
    /// Data blocks fail their checksums: reads of those blocks fail, and
    /// compaction leaves the table alone until it is salvaged.
    case blocks
  }

  /// The table's file number, as in `<number>.table`.
  public var table: String
  /// The table's compaction level.
  public var level: Int
  /// The smallest and largest keys the table holds, inclusive.
  public var smallest: [UInt8]
  public var largest: [UInt8]
  public var kind: Kind
  /// The error that revealed the damage.
  public var reason: String

  init(_ record: TableRecord, kind: Kind, reason: String) {
    table = "\(record.number)"
    level = record.level
    smallest = record.smallest
    largest = record.largest
    self.kind = kind
    self.reason = reason
  }

  /// Whether compaction must leave the table alone.
  var blocksCompaction: Bool { kind != .filter }
}

/// Something the store's owner must hear about: damage it works around, or
/// upkeep that failed and will be retried.
public enum StorageEvent: Sendable, Equatable {
  /// A damaged table, reported once when first found.
  case damage(StorageDamage)
  /// A flush or compaction failed; ``Store/maintain()`` retries it after
  /// `retryAfterSeconds`.
  case maintenanceFailed(operation: String, error: String, retryAfterSeconds: Int)
}

/// One step of a scrub: the table read, and what it found.
public struct ScrubStep: Sendable, Equatable {
  /// The table read, or nil when the store has no readable tables.
  public var table: String?
  /// Damage this step found, when it found some.
  public var damage: StorageDamage?
  /// True when this step read the last table of a pass over every table.
  public var passFinished: Bool
  /// How many tables the store has.
  public var tables: Int
}
