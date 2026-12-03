/// Streaming range scans: the merge ``Store/scan(from:to:)`` performs, but
/// yielding each visible pair instead of materializing the range. Migration
/// and verification passes over large databases use this so memory stays
/// constant however big the keyspace's values are.
extension Store {
  /// Visits every visible key-value pair in `[start, end)` in key order.
  ///
  /// The merge holds one block per overlapping table rather than every entry
  /// in the range, so scanning a database whose values are gigabytes costs a
  /// few megabytes. The visible version of a key is the newest at the scan's
  /// snapshot; tombstones are skipped, exactly as in ``scan(from:to:)``.
  ///
  /// - Throws: `KwiftDBError` for a corrupt or unreadable table block, and
  ///   rethrows the visitor's errors.
  public func scanEach(from start: [UInt8], to end: [UInt8], _ visit: sending (KeyValue) throws -> Void) throws {
    try scan(from: start, to: end, visitingWhile: { pair in
      try visit(pair)
      return true
    })
  }

  /// Visits visible pairs in `[start, end)` in key order, as
  /// ``scanEach(from:to:_:)`` does, until `visit` answers false. A pass
  /// that works through a range in chunks stops here and resumes later
  /// from the key after the last one it took.
  ///
  /// The merge holds one source per memory table, per level-zero table and
  /// per disjoint run of a deeper level's tables, each with one decoded
  /// block, so its cost follows the levels, not the number of tables.
  ///
  /// - Throws: `KwiftDBError` for a corrupt or unreadable table block, and
  ///   rethrows the visitor's errors.
  public func scan(from start: [UInt8], to end: [UInt8], visitingWhile visit: (KeyValue) throws -> Bool) throws {
    try scan(start: start, below: end, visitingWhile: visit)
  }

  /// Visits every visible pair at or after `start` through the end of the
  /// byte keyspace. Full-store replacement uses this because no finite byte
  /// string is an upper bound for every key.
  func scanUnbounded(from start: [UInt8] = [], visitingWhile visit: (KeyValue) throws -> Bool) throws {
    try scan(start: start, below: nil, visitingWhile: visit)
  }

  private func scan(start: [UInt8], below end: [UInt8]?, visitingWhile visit: (KeyValue) throws -> Bool) throws {
    try ensureOpen()
    if let end, !start.lexicographicallyPrecedes(end) { return }
    let snapshot = manifest.lastSequence

    var arrays: [[Entry]] = [memory.entries(from: start, below: end, at: snapshot)]
    for held in frozen { arrays.append(held.memory.entries(from: start, below: end, at: snapshot)) }
    var merge = MergedScan(
      arrays: arrays, tables: tables, from: start, to: end, snapshot: snapshot)
    while let pair = try merge.next(cache: scanCache) {
      guard try visit(pair) else { return }
    }
  }
}
