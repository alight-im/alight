/// The visible key-value pairs of a key range, one at a time, in key order:
/// the merge every streaming read of the store performs.
///
/// Its sources are sorted entry arrays (memory tables) and chains of sorted
/// tables (``TableChainCursor``), each yielding entries by key ascending and
/// sequence descending. A binary heap of the sources' current entries emits
/// every version of one key newest first, and the visibility walk keeps the
/// first version at or before the snapshot. Memory holds one decoded block
/// per source, however large the range.
struct MergedScan {
  private struct Head {
    var entry: Entry
    var source: Int
  }

  private let start: [UInt8]
  private let end: [UInt8]
  private let snapshot: DatabaseUInt
  private let arrays: [[Entry]]
  private var arrayPositions: [Int]
  private var cursors: [TableChainCursor]
  private var heads: [Head] = []
  private var lastKey: [UInt8]?
  private var pending = false
  private var started = false

  /// A scan of `[start, end)` over `arrays` (each sorted, versions already
  /// limited to the snapshot) and `tables`, as of `snapshot`.
  init(arrays: [[Entry]], tables: [SortedTable], from start: [UInt8], to end: [UInt8], snapshot: DatabaseUInt) {
    self.start = start
    self.end = end
    self.snapshot = snapshot
    self.arrays = arrays
    arrayPositions = Array(repeating: 0, count: arrays.count)
    cursors = TableChainCursor.chains(of: tables.filter { $0.record.overlaps(start, end) })
      .map { TableChainCursor($0, from: start) }
  }

  /// The next visible pair, or nil past the range's end.
  ///
  /// - Throws: `KwiftDBError` for a corrupt or unreadable table block.
  mutating func next(cache: inout KeptBlocks) throws -> KeyValue? {
    guard start.lexicographicallyPrecedes(end) else { return nil }
    if !started {
      started = true
      for source in 0..<(arrays.count + cursors.count) {
        if let entry = try advance(source, cache: &cache) {
          heads.append(Head(entry: entry, source: source))
          siftUp(heads.count - 1)
        }
      }
    }
    while !heads.isEmpty {
      let head = heads[0]
      if let entry = try advance(head.source, cache: &cache) {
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
      guard pending, entry.sequence <= snapshot else { continue }
      pending = false
      if case .put(let value) = entry.version { return KeyValue(key: entry.key, value: value) }
    }
    return nil
  }

  /// The source's next entry in range order, or nil at its end. Sources are
  /// the arrays first, then the cursors.
  private mutating func advance(_ source: Int, cache: inout KeptBlocks) throws -> Entry? {
    if source < arrays.count {
      let position = arrayPositions[source]
      guard position < arrays[source].count else { return nil }
      arrayPositions[source] = position + 1
      return arrays[source][position]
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

  private func precedes(_ a: Head, _ b: Head) -> Bool {
    let order = KeyOrder.compare(a.entry.key, b.entry.key)
    if order != 0 { return order < 0 }
    return a.entry.sequence > b.entry.sequence
  }

  private mutating func siftUp(_ index: Int) {
    var child = index
    while child > 0 {
      let parent = (child - 1) / 2
      guard precedes(heads[child], heads[parent]) else { return }
      heads.swapAt(child, parent)
      child = parent
    }
  }

  private mutating func siftDown(_ index: Int) {
    var parent = index
    while true {
      let left = parent * 2 + 1
      guard left < heads.count else { return }
      var smallest = precedes(heads[left], heads[parent]) ? left : parent
      if left + 1 < heads.count, precedes(heads[left + 1], heads[smallest]) { smallest = left + 1 }
      guard smallest != parent else { return }
      heads.swapAt(parent, smallest)
      parent = smallest
    }
  }
}
