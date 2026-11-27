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
    try ensureOpen()
    guard start.lexicographicallyPrecedes(end) else { return }
    let snapshot = manifest.lastSequence

    // Every source yields its entries in (key ascending, sequence
    // descending) order: the memory tables from their sorted arrays, the
    // sorted tables block by block through cursors.
    var arrays: [[Entry]] = [memory.entries(from: start, to: end, at: snapshot)]
    for held in frozen { arrays.append(held.memory.entries(from: start, to: end, at: snapshot)) }
    var cursors: [TableCursor] = []
    for table in tables where table.record.overlaps(start, end) { cursors.append(TableCursor(table)) }

    // A binary heap of the sources' current entries, ordered by key then by
    // sequence descending, so the merge emits versions of one key newest
    // first, exactly the order the visibility walk needs.
    struct Head {
      var entry: Entry
      var source: Int
    }
    var heads: [Head] = []
    var arrayPositions: [Int] = Array(repeating: 0, count: arrays.count)
    func precedes(_ a: Head, _ b: Head) -> Bool {
      if a.entry.key != b.entry.key { return a.entry.key.lexicographicallyPrecedes(b.entry.key) }
      return a.entry.sequence > b.entry.sequence
    }
    func siftUp(_ index: Int) {
      var child = index
      while child > 0 {
        let parent = (child - 1) / 2
        guard precedes(heads[child], heads[parent]) else { return }
        heads.swapAt(child, parent)
        child = parent
      }
    }
    func siftDown(_ index: Int) {
      var parent = index
      while true {
        var smallest = parent
        for child in [parent * 2 + 1, parent * 2 + 2] where child < heads.count {
          if precedes(heads[child], heads[smallest]) { smallest = child }
        }
        guard smallest != parent else { return }
        heads.swapAt(parent, smallest)
        parent = smallest
      }
    }

    // Sources are the arrays first, then the cursors. Advance returns the
    // source's next entry in range order, or nil at its end.
    func advance(_ source: Int) throws -> Entry? {
      if source < arrays.count {
        let entries = arrays[source]
        let position = arrayPositions[source]
        guard position < entries.count else { return nil }
        arrayPositions[source] = position + 1
        return entries[position]
      }
      let index = source - arrays.count
      while true {
        guard let entry = try cursors[index].current(cache: &cache) else { return nil }
        cursors[index].advance()
        if entry.key.lexicographicallyPrecedes(start) { continue }
        guard entry.key.lexicographicallyPrecedes(end) else { return nil }
        return entry
      }
    }

    let sources = arrays.count + cursors.count
    for source in 0..<sources {
      if let entry = try advance(source) {
        heads.append(Head(entry: entry, source: source))
        siftUp(heads.count - 1)
      }
    }

    // The visibility walk: versions of one key arrive newest first; the
    // first at or before the snapshot is the visible one, and every later
    // version of the key is shadowed.
    var lastKey: [UInt8]?
    var pending = false
    while !heads.isEmpty {
      let head = heads[0]
      if let entry = try advance(head.source) {
        heads[0] = Head(entry: entry, source: head.source)
      } else {
        heads[0] = heads[heads.count - 1]
        heads.removeLast()
      }
      if !heads.isEmpty { siftDown(0) }

      let entry = head.entry
      if entry.key != lastKey {
        lastKey = entry.key
        pending = true
      }
      if pending, entry.sequence <= snapshot {
        pending = false
        if case .put(let value) = entry.version {
          try visit(KeyValue(key: entry.key, value: value))
        }
      }
    }
  }
}
