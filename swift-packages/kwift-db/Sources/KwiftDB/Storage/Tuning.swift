/// Default size and count settings used by the KiraDB-compatible storage engine.
///
/// These values tune memory and I/O cost; they do not alter the file formats or
/// the visibility rules for a key. They are kept in one place so embedded and
/// server uses of KwiftDB share the same behavior.
internal enum Tuning {
  /// Flush the memory table after its measured bytes exceed four MiB.
  static let memoryTableBytes = 4_194_304
  /// The size compaction cuts its output tables at, so a later compaction
  /// rewrites only the tables whose keys it overlaps.
  static let tableBytes = 2_097_152
  /// Close a sorted-table data block once its entries reach thirty-two KiB.
  /// Blocks are stored compressed, so a larger block costs little on disk and
  /// shortens the index while giving compression more context.
  static let blockBytes = 32_768
  /// Keep the most recently checked blocks in the point-read cache: 64 MiB
  /// of blocks. Decoded blocks hold each entry's bytes, so the count scales
  /// down as ``blockBytes`` scales up to bound the memory the cache can hold.
  /// At 256 (8 MiB) a store of a few hundred MiB missed on nearly every
  /// point read, and decoding a whole block per lookup took over half of
  /// Cairn's CPU.
  static let cachedBlocks = 2_048

  /// Shared decoded-block cache for scans: large enough for the few index/data
  /// blocks repeated narrow scans touch, small enough that a streaming scan
  /// cannot monopolize memory the way a point-read-sized cache would.
  static let cachedScanBlocks = 256
  /// Allocate ten filter bits for each distinct key in a table.
  static let filterBitsPerKey = 10
  /// Set seven Bloom-filter bits per distinct key.
  static let filterProbes = 7
  /// Compact level zero when it contains four tables.
  static let levelZeroTables = 4
  /// Merge the newest level-0 tables into one (``Store/nextJob(lane:)``)
  /// once level 0 holds this many times ``StoreWriteTuning/levelZeroTables``
  /// beside a compaction in flight.
  static let levelZeroMergeMultiple = 2
  /// Pace writes once level 0 holds this many times
  /// ``StoreWriteTuning/levelZeroTables`` beside a compaction in flight:
  /// merges are falling behind, so writes are spaced out, more the further
  /// behind (``Store/levelZeroPace``).
  static let levelZeroSlowdownMultiple = 3
  /// The spacing between paced writes at the slowdown.
  static let levelZeroSlowdownStep = Duration.milliseconds(1)
  /// The widest spacing between paced writes.
  static let levelZeroSlowdownLimit = Duration.seconds(1)
  /// The last resort: stop flushing into level zero once it holds this many
  /// times ``StoreWriteTuning/levelZeroTables`` in all, so a disk too slow
  /// for any pacing still bounds what a read merges.
  static let levelZeroStopMultiple = 9
  /// Give level one a ten MiB target; deeper levels grow by a factor of ten.
  static let levelBytes: UInt64 = 10_485_760
  /// Use sixteen levels in the deterministic skip-list implementation.
  static let skipListLevels = 16
  /// Choose a higher skip-list level once in four draws.
  static let skipListBranching = 4
  /// Count this fixed overhead for every in-memory version entry.
  static let entryOverhead = 32
}
