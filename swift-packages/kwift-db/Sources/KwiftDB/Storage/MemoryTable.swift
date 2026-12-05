/// The ordered in-memory index of writes that have not yet been flushed.
///
/// Entries remain ordered by key ascending and, for the same key, sequence
/// descending. The implementation uses binary insertion into an array, which
/// keeps the ordering explicit and lets snapshots use the same read rules as
/// sorted tables. The measured size follows KiraDB's fixed 32-byte entry
/// overhead plus the key and put-value byte counts.
internal struct MemoryTable: Sendable {
  private(set) var entries: [Entry] = []
  private(set) var bytes = 0

  /// Inserts every operation in one committed batch at its assigned sequence.
  ///
  /// A batch of more than one operation is sorted and merged into the table
  /// in one pass, so a batch of `b` operations into `n` entries costs
  /// `n + b log b` rather than the `b * n` of inserting one at a time: a
  /// bulk rewrite of a large keyspace commits batches of tens of thousands.
  mutating func insert(_ batch: SequencedBatch) {
    let incoming = batch.operations.enumerated().map { position, operation in
      switch operation {
      case .put(let key, let value):
        (position, Entry(key: key, sequence: batch.sequence, version: .put(value)))
      case .delete(let key):
        (position, Entry(key: key, sequence: batch.sequence, version: .delete))
      }
    }
    guard incoming.count > 1 else {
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
    var merged: [Entry] = []
    merged.reserveCapacity(entries.count + sorted.count)
    var existing = entries.startIndex
    for entry in sorted {
      while existing < entries.endIndex, KeyOrder.compare(entries[existing].key, entry.key) < 0 {
        merged.append(entries[existing])
        existing += 1
      }
      merged.append(entry)
    }
    merged.append(contentsOf: entries[existing...])
    entries = merged
  }

  /// Inserts one version at its sorted position.
  mutating func insert(_ entry: Entry) {
    bytes += entry.key.count + entry.version.valueByteCount + Tuning.entryOverhead
    var lower = 0
    var upper = entries.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if entries[middle].precedes(key: entry.key, sequence: entry.sequence) {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    entries.insert(entry, at: lower)
  }

  /// Finds the newest version of `key` that is visible at `snapshot`.
  func find(_ key: [UInt8], at snapshot: DatabaseUInt) -> Version? {
    var index = lowerBound(for: key)
    while index < entries.count && KeyOrder.compare(entries[index].key, key) == 0 {
      if entries[index].sequence <= snapshot { return entries[index].version }
      index += 1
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
    var index = lowerBound(for: start)
    while index < entries.count {
      let entry = entries[index]
      if let end, !KeyOrder.precedes(entry.key, end) { break }
      if entry.sequence <= snapshot { result.append(entry) }
      index += 1
    }
    return result
  }

  /// Resets the table after its entries have been durably written as a table.
  mutating func removeAll() {
    entries.removeAll(keepingCapacity: true)
    bytes = 0
  }

  private func lowerBound(for key: [UInt8]) -> Int {
    var lower = 0
    var upper = entries.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if KeyOrder.precedes(entries[middle].key, key) {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    return lower
  }
}
