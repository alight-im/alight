/// How much a store buffers and how large its levels grow before upkeep
/// rewrites data: the write-amplification side of ``Store``'s tuning.
///
/// The defaults suit small, read-mostly stores. A store that takes a steady
/// stream of large values (a spool of uploaded bytes, say) rewrites each value
/// once per level it passes through, so larger buffers and level targets cut
/// the bytes its upkeep writes. Larger values cost memory: the memory table is
/// held in RAM until it is flushed.
public struct StoreWriteTuning: Sendable, Equatable {
  /// Bytes the memory table holds before it is frozen and flushed.
  public var memoryTableBytes: Int
  /// Size at which compaction cuts its output tables.
  public var tableBytes: Int
  /// Level-zero tables that trigger a compaction into level one.
  public var levelZeroTables: Int
  /// Level one's byte target; each deeper level's is ten times the one above.
  public var levelBytes: UInt64

  /// Sets every field; see each property for its meaning.
  public init(memoryTableBytes: Int, tableBytes: Int, levelZeroTables: Int, levelBytes: UInt64) {
    precondition(memoryTableBytes > 0 && tableBytes > 0 && levelZeroTables > 0 && levelBytes > 0)
    self.memoryTableBytes = memoryTableBytes
    self.tableBytes = tableBytes
    self.levelZeroTables = levelZeroTables
    self.levelBytes = levelBytes
  }

  /// The settings every store uses unless it asks for others.
  public static let standard = StoreWriteTuning(
    memoryTableBytes: Tuning.memoryTableBytes, tableBytes: Tuning.tableBytes,
    levelZeroTables: Tuning.levelZeroTables, levelBytes: Tuning.levelBytes)

  /// For stores that ingest a stream of large values: 64 MiB memory table,
  /// 32 MiB tables, a 512 MiB level one.
  public static let largeValueIngest = StoreWriteTuning(
    memoryTableBytes: 64 << 20, tableBytes: 32 << 20, levelZeroTables: 4, levelBytes: 512 << 20)
}
