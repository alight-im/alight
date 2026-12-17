/// The ordered in-memory index of writes that have not yet been flushed.
///
/// Entries remain ordered by key ascending and, for the same key, sequence
/// descending, and snapshots use the same read rules as sorted tables. The
/// measured size follows KiraDB's fixed 32-byte entry overhead plus the key
/// and put-value byte counts.
///
/// The entries are kept in sorted runs of at most ``runLimit`` (a two-level
/// array) rather than one flat array. Every read snapshot holds a copy of the
/// table, so the next write after a snapshot copies what it changes: with one
/// array that was the whole table, every entry retained and later released,
/// on nearly every commit of a store that is read while it is written. In
/// Cairn's server under 400 clients that copy was the largest part of each
/// commit (2026-12-07). Now a write copies the list of runs and the one run it
/// touches.
internal struct MemoryTable: Sendable {
  /// Sorted, non-empty runs whose concatenation is the table in order.
  private var runs: [[Entry]] = []
  private(set) var bytes = 0
  /// How many entries the table holds.
  private(set) var count = 0

  /// The most entries a run holds before it is split in two.
  static let runLimit = 512

  /// Every entry, in order; for writing the table out.
  var entries: [Entry] {
    var all: [Entry] = []
    all.reserveCapacity(count)
    for run in runs { all.append(contentsOf: run) }
    return all
  }

  var isEmpty: Bool { count == 0 }

  /// The entry with the largest key (and smallest sequence among those).
  var last: Entry? { runs.last?.last }

  /// Inserts every operation in one committed batch at its assigned sequence.
  ///
  /// A small batch goes in entry by entry, each into its run. A large one
  /// (a bulk rewrite commits batches of tens of thousands) is sorted and
  /// merged with the table in one pass, `n + b log b` rather than `b` runs
  /// split over and over.
  mutating func insert(_ batch: SequencedBatch) {
    let incoming = batch.operations.enumerated().map { position, operation in
      switch operation {
      case .put(let key, let value):
        (position, Entry(key: key, sequence: batch.sequence, version: .put(value)))
      case .delete(let key):
        (position, Entry(key: key, sequence: batch.sequence, version: .delete))
      }
    }
    // Entry by entry, each insert moves at most one run's tail; a batch
    // large against the table (a bulk rewrite's) is merged in one pass
    // instead, which rebuilds every run.
    guard incoming.count > max(Self.runLimit, count / 8) else {
      // Inserting in batch order puts a later operation on the same key
      // first, as its own sequence rule requires: equal sequences go before
      // the ones already there.
      for (_, entry) in incoming { insert(entry) }
      return
    }
    // One sequence for the whole batch: of two operations on one key, the
    // later goes first, as inserting them in order would place it.
    let sorted = incoming.sorted { left, right in
      let order = KeyOrder.compare(left.1.key, right.1.key)
      return order != 0 ? order < 0 : left.0 > right.0
    }.map(\.1)
    for entry in sorted { bytes += entry.key.count + entry.version.valueByteCount + Tuning.entryOverhead }
    // The batch's sequence is above every entry's already here, so on equal
    // keys the batch's entries come first.
    let existing = entries
    var merged: [Entry] = []
    merged.reserveCapacity(existing.count + sorted.count)
    var index = existing.startIndex
    for entry in sorted {
      while index < existing.endIndex, KeyOrder.compare(existing[index].key, entry.key) < 0 {
        merged.append(existing[index])
        index += 1
      }
      merged.append(entry)
    }
    merged.append(contentsOf: existing[index...])
    count = merged.count
    runs = stride(from: 0, to: merged.count, by: Self.runLimit).map {
      Array(merged[$0..<min($0 + Self.runLimit, merged.count)])
    }
  }

  /// Inserts one version at its sorted position.
  mutating func insert(_ entry: Entry) {
    bytes += entry.key.count + entry.version.valueByteCount + Tuning.entryOverhead
    count += 1
    guard !runs.isEmpty else {
      runs = [[entry]]
      return
    }
    // The first run whose last entry does not precede the new one; past the
    // end, the last run.
    var lower = 0
    var upper = runs.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if runs[middle][runs[middle].count - 1].precedes(key: entry.key, sequence: entry.sequence) {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    let runIndex = min(lower, runs.count - 1)
    var position = 0
    var end = runs[runIndex].count
    while position < end {
      let middle = position + (end - position) / 2
      if runs[runIndex][middle].precedes(key: entry.key, sequence: entry.sequence) {
        position = middle + 1
      } else {
        end = middle
      }
    }
    runs[runIndex].insert(entry, at: position)
    if runs[runIndex].count > Self.runLimit {
      let run = runs[runIndex]
      let half = run.count / 2
      runs[runIndex] = Array(run[..<half])
      runs.insert(Array(run[half...]), at: runIndex + 1)
    }
  }

  /// Finds the newest version of `key` that is visible at `snapshot`.
  func find(_ key: [UInt8], at snapshot: DatabaseUInt) -> Version? {
    var (run, index) = lowerBound(for: key)
    while run < runs.count {
      let entries = runs[run]
      while index < entries.count {
        let entry = entries[index]
        guard KeyOrder.compare(entry.key, key) == 0 else { return nil }
        if entry.sequence <= snapshot { return entry.version }
        index += 1
      }
      run += 1
      index = 0
    }
    return nil
  }

  /// Returns all entries in the half-open key range visible at `snapshot`.
  func entries(from start: [UInt8], to end: [UInt8], at snapshot: DatabaseUInt) -> [Entry] {
    entries(from: start, below: end, at: snapshot)
  }

  /// Returns all entries at or after `start` and below `end` when one is
  /// supplied. A nil end scans the otherwise unbounded byte keyspace to its
  /// last key, including keys at and beyond `[UInt8.max]`.
  func entries(from start: [UInt8], below end: [UInt8]?, at snapshot: DatabaseUInt) -> [Entry] {
    if let end, !KeyOrder.precedes(start, end) { return [] }
    var result: [Entry] = []
    var (run, index) = lowerBound(for: start)
    while run < runs.count {
      let entries = runs[run]
      while index < entries.count {
        let entry = entries[index]
        if let end, !KeyOrder.precedes(entry.key, end) { return result }
        if entry.sequence <= snapshot { result.append(entry) }
        index += 1
      }
      run += 1
      index = 0
    }
    return result
  }

  /// A cursor over the entries in `[start, end)` visible at `snapshot`,
  /// read one at a time: a bounded page of a long range reads only the
  /// entries it returns, where ``entries(from:below:at:)`` copies the whole
  /// range first. The cursor holds its own copy of the table (the runs are
  /// shared until the table next changes), so later writes do not move it.
  func cursor(from start: [UInt8], below end: [UInt8]?, at snapshot: DatabaseUInt) -> Cursor {
    let (run, index) = lowerBound(for: start)
    return Cursor(table: self, run: run, index: index, end: end, snapshot: snapshot)
  }

  /// See ``cursor(from:below:at:)``.
  struct Cursor: Sendable {
    fileprivate let table: MemoryTable
    fileprivate var run: Int
    fileprivate var index: Int
    fileprivate let end: [UInt8]?
    fileprivate let snapshot: DatabaseUInt

    /// The next visible entry in range, or nil past its end.
    mutating func next() -> Entry? {
      while run < table.runs.count {
        let entries = table.runs[run]
        while index < entries.count {
          let entry = entries[index]
          if let end, !KeyOrder.precedes(entry.key, end) {
            run = table.runs.count
            return nil
          }
          index += 1
          if entry.sequence <= snapshot { return entry }
        }
        run += 1
        index = 0
      }
      return nil
    }
  }

  /// Resets the table after its entries have been durably written as a table.
  mutating func removeAll() {
    runs.removeAll(keepingCapacity: true)
    bytes = 0
    count = 0
  }

  /// The run and index of the first entry whose key is not below `key`.
  private func lowerBound(for key: [UInt8]) -> (run: Int, index: Int) {
    var lower = 0
    var upper = runs.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if KeyOrder.precedes(runs[middle][runs[middle].count - 1].key, key) {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    guard lower < runs.count else { return (runs.count, 0) }
    let entries = runs[lower]
    var position = 0
    var end = entries.count
    while position < end {
      let middle = position + (end - position) / 2
      if KeyOrder.precedes(entries[middle].key, key) {
        position = middle + 1
      } else {
        end = middle
      }
    }
    return (lower, position)
  }
}
