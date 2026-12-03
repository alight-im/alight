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
  private let end: [UInt8]?
  private let snapshot: DatabaseUInt
  private let arrays: [[Entry]]
  private var arrayPositions: [Int]
  private var cursors: [TableChainCursor]
  private var heads: [Head] = []
  private var lastKey: [UInt8]?
  private var pending = false
  private var started = false

  /// A scan of `[start, end)` over `arrays` (each sorted, versions already
  /// limited to the snapshot) and `tables`, as of `snapshot`. A nil end scans
  /// the unbounded byte keyspace rather than treating any byte string as its
  /// highest key.
  init(arrays: [[Entry]], tables: [SortedTable], from start: [UInt8], to end: [UInt8]?, snapshot: DatabaseUInt) {
    self.start = start
    self.end = end
    self.snapshot = snapshot
    self.arrays = arrays
    arrayPositions = Array(repeating: 0, count: arrays.count)
    cursors = TableChainCursor.chains(of: tables.filter { $0.record.overlaps(start, below: end) })
      .map { TableChainCursor($0, from: start) }
  }

  /// The next visible pair, or nil past the range's end.
  ///
  /// - Throws: `KwiftDBError` for a corrupt or unreadable table block.
  mutating func next(cache: KeptBlocks) throws -> KeyValue? {
    if let end, KeyOrder.compare(start, end) >= 0 { return nil }
    if !started {
      started = true
      for source in 0..<(arrays.count + cursors.count) {
        if let entry = try advance(source, cache: cache) {
          heads.append(Head(entry: entry, source: source))
          siftUp(heads.count - 1)
        }
      }
    }
    while !heads.isEmpty {
      // Take the smallest head out by moving it, so its key and value
      // buffers are not retained and released for the copy.
      let source = heads[0].source
      let next = try advance(source, cache: cache)
      let head: Head
      if let next {
        head = heads[0]
        heads[0] = Head(entry: next, source: source)
      } else {
        head = heads.swapRemoveFirst()
      }
      if heads.count > 1 { siftDown(0) }

      let entry = head.entry
      // Only a key's newest visible version matters; a key different from
      // the last one starts a new walk.
      if let lastKey, KeyOrder.compare(entry.key, lastKey) == 0 {
        // Another version of the same key.
      } else {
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
  private mutating func advance(_ source: Int, cache: KeptBlocks) throws -> Entry? {
    if source < arrays.count {
      let position = arrayPositions[source]
      guard position < arrays[source].count else { return nil }
      arrayPositions[source] = position + 1
      return arrays[source][position]
    }
    let index = source - arrays.count
    while true {
      guard let entry = try cursors[index].current(cache: cache) else { return nil }
      cursors[index].advance()
      if KeyOrder.compare(entry.key, start) < 0 { continue }
      if let end, KeyOrder.compare(entry.key, end) >= 0 { return nil }
      return entry
    }
  }

  /// Whether the head at `a` is emitted before the one at `b`, compared in
  /// place: the heap sifts through an unsafe buffer so a comparison copies
  /// no head (each copy would retain and release its key and value).
  private static func precedes(_ heads: UnsafeMutableBufferPointer<Head>, _ a: Int, _ b: Int) -> Bool {
    let order = KeyOrder.compare(heads[a].entry.key, heads[b].entry.key)
    if order != 0 { return order < 0 }
    return heads[a].entry.sequence > heads[b].entry.sequence
  }

  private mutating func siftUp(_ index: Int) {
    heads.withUnsafeMutableBufferPointer { buffer in
      var child = index
      while child > 0 {
        let parent = (child - 1) / 2
        guard Self.precedes(buffer, child, parent) else { return }
        buffer.swapAt(child, parent)
        child = parent
      }
    }
  }

  private mutating func siftDown(_ index: Int) {
    heads.withUnsafeMutableBufferPointer { buffer in
      var parent = index
      while true {
        let left = parent * 2 + 1
        guard left < buffer.count else { return }
        var smallest = Self.precedes(buffer, left, parent) ? left : parent
        if left + 1 < buffer.count, Self.precedes(buffer, left + 1, smallest) { smallest = left + 1 }
        guard smallest != parent else { return }
        buffer.swapAt(parent, smallest)
        parent = smallest
      }
    }
  }
}

private extension Array {
  /// Removes and returns the first element by moving the last into its
  /// place, the heap's way of dropping its root.
  mutating func swapRemoveFirst() -> Element {
    swapAt(0, count - 1)
    return removeLast()
  }
}
