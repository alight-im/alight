/// A recorded run's held writes: in write order, for committing them as one
/// batch, and in key order, so a range read visits only the held writes
/// inside its range, nearest first, however many the run holds elsewhere.
struct HeldWrites: Sendable {
  /// The writes in order, one per key (a later write replaces an earlier one).
  private(set) var batch = WriteBatch()
  /// Every key ``batch`` holds, in key order.
  private var keys = OrderedKeys()

  /// The held operations in write order.
  var operations: [WriteOperation] { batch.operations }

  /// The held operation on `key`, or nil when there is none.
  func operation(for key: [UInt8]) -> WriteOperation? { batch.operation(for: key) }

  /// Holds a put, replacing any earlier write to `key`.
  mutating func put(_ value: [UInt8], for key: [UInt8]) {
    if batch.operation(for: key) == nil { keys.insert(key) }
    batch.put(value, for: key)
  }

  /// Holds a delete, replacing any earlier write to `key`.
  mutating func delete(_ key: [UInt8]) {
    if batch.operation(for: key) == nil { keys.insert(key) }
    batch.delete(key)
  }

  /// The held operations whose keys are in `[start, end)`, in key order,
  /// read one at a time: a reader that stops early never visits the rest.
  func operations(from start: [UInt8], below end: [UInt8]) -> Cursor {
    Cursor(writes: self, keys: keys.keys(from: start, below: end))
  }

  /// Held operations in key order over one range (``operations(from:below:)``).
  struct Cursor {
    fileprivate let writes: HeldWrites
    fileprivate var keys: OrderedKeys.Cursor

    /// The next operation, without moving past it.
    var current: WriteOperation? { keys.current.flatMap { writes.batch.operation(for: $0) } }

    /// Moves to the next operation in key order.
    mutating func advance() { keys.advance() }
  }
}

/// A set of byte keys kept in key order, as sorted runs of at most
/// ``runLimit`` keys: an insert moves one run's keys, never the whole set.
struct OrderedKeys: Sendable {
  /// Sorted, non-empty runs whose concatenation is the set in order.
  private var runs: [[[UInt8]]] = []

  /// The most keys a run holds before it is split in two.
  static let runLimit = 512

  /// Adds `key`, which must not be in the set yet.
  mutating func insert(_ key: [UInt8]) {
    guard !runs.isEmpty else {
      runs = [[key]]
      return
    }
    let (found, position) = lowerBound(for: key)
    let run = min(found, runs.count - 1)
    let index = found < runs.count ? position : runs[run].count
    runs[run].insert(key, at: index)
    if runs[run].count > Self.runLimit {
      let full = runs[run]
      let half = full.count / 2
      runs[run] = Array(full[..<half])
      runs.insert(Array(full[half...]), at: run + 1)
    }
  }

  /// The keys in `[start, end)`, in order, read one at a time.
  func keys(from start: [UInt8], below end: [UInt8]) -> Cursor {
    let (run, index) = lowerBound(for: start)
    return Cursor(runs: runs, run: run, index: index, end: end)
  }

  /// Keys in order over one range (``keys(from:below:)``).
  struct Cursor {
    fileprivate let runs: [[[UInt8]]]
    fileprivate var run: Int
    fileprivate var index: Int
    fileprivate let end: [UInt8]

    /// The next key, or nil past the range's end.
    var current: [UInt8]? {
      guard run < runs.count else { return nil }
      let key = runs[run][index]
      return KeyOrder.precedes(key, end) ? key : nil
    }

    /// Moves to the next key.
    mutating func advance() {
      guard run < runs.count else { return }
      index += 1
      if index == runs[run].count {
        run += 1
        index = 0
      }
    }
  }

  /// The run and index of the first key not below `key`; `(runs.count, 0)`
  /// when every key is below it.
  private func lowerBound(for key: [UInt8]) -> (run: Int, index: Int) {
    var lower = 0
    var upper = runs.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if KeyOrder.precedes(runs[middle][runs[middle].count - 1], key) {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    guard lower < runs.count else { return (runs.count, 0) }
    let keys = runs[lower]
    var position = 0
    var end = keys.count
    while position < end {
      let middle = position + (end - position) / 2
      if KeyOrder.precedes(keys[middle], key) {
        position = middle + 1
      } else {
        end = middle
      }
    }
    return (lower, position)
  }
}
