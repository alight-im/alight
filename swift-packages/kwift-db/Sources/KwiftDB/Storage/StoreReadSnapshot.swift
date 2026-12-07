import Foundation

/// One bounded piece of an unbounded keyspace scan. `nextStart` is the first
/// key not included in `pairs`; nil means the scan reached the end.
struct StoreScanChunk: Sendable {
  /// A conservative allowance for the typed-document fields and lengths that
  /// surround one pair's key and value bytes on the replication wire. Counting
  /// it keeps a piece of many empty values bounded as well as one of large
  /// values.
  static let encodedPairAllowance = 64

  var pairs: [KeyValue]
  var nextStart: [UInt8]?
}

/// A consistent, immutable view of one committed store state.
///
/// Capturing a snapshot is an actor-turn-sized copy of the memory-table
/// references and table list. The point reads and scans below then run outside
/// both the database and store actors, so concurrent readers use the machine's
/// cores instead of queueing behind compactions, writes and one another.
/// Sorted tables are immutable; pins keep retired tables' paths on disk until the
/// last snapshot using them is released.
final class StoreReadSnapshot: @unchecked Sendable {
  private let memory: MemoryTable
  private let frozen: [FrozenMemory]
  private let pins: PinnedTables
  private var tables: [SortedTable] { pins.tables }
  private let sequence: DatabaseUInt
  private let pointCache: KeptBlocks
  private let scanCache: KeptBlocks

  init(memory: MemoryTable, frozen: [FrozenMemory], pins: PinnedTables, sequence: DatabaseUInt, pointCache: KeptBlocks, scanCache: KeptBlocks) {
    self.memory = memory
    self.frozen = frozen
    self.pins = pins
    self.sequence = sequence
    self.pointCache = pointCache
    self.scanCache = scanCache
  }

  /// Returns the newest visible version of `key`, or nil when it is absent or
  /// deleted.
  func get(_ key: [UInt8]) throws -> [UInt8]? {
    return try find(key, cache: pointCache)
  }

  /// Reads every key in order, sharing decoded blocks across the batch.
  func getAll(_ keys: [[UInt8]]) throws -> [[UInt8]?] {
    var result: [[UInt8]?] = []
    result.reserveCapacity(keys.count)
    for key in keys { result.append(try find(key, cache: pointCache)) }
    return result
  }

  /// Visits visible pairs in `[start, end)` in key order until `visit`
  /// answers false. The merge holds one decoded block per source, so large
  /// scans do not materialize their ranges.
  func scan(from start: [UInt8], to end: [UInt8], visitingWhile visit: (KeyValue) throws -> Bool) throws {
    try scan(from: start, below: end, visitingWhile: visit)
  }

  /// Visits visible pairs at or after `start` through the end of the byte
  /// keyspace. No byte array is a highest key: `[UInt8.max]` is below both
  /// `[UInt8.max, 0]` and longer extensions, so full snapshots cannot use it
  /// as their upper bound.
  func scanUnbounded(from start: [UInt8], visitingWhile visit: (KeyValue) throws -> Bool) throws {
    try scan(from: start, below: nil, visitingWhile: visit)
  }

  /// Reads the next unbounded-scan piece whose small pairs carry at most
  /// `maximumBytes` of key, value and fixed per-pair wire content. One pair
  /// larger than the limit forms a piece alone rather than being split or
  /// dropped.
  func scanChunk(from start: [UInt8], maximumBytes: Int) throws -> StoreScanChunk {
    var pairs: [KeyValue] = []
    var bytes = 0
    var nextStart: [UInt8]?
    try scanUnbounded(from: start) { pair in
      let pairBytes = pair.key.count + pair.value.count + StoreScanChunk.encodedPairAllowance
      if !pairs.isEmpty, bytes + pairBytes > maximumBytes {
        nextStart = pair.key
        return false
      }
      pairs.append(pair)
      bytes += pairBytes
      return true
    }
    return StoreScanChunk(pairs: pairs, nextStart: nextStart)
  }

  /// Visits every visible pair in `[start, end)` in key order.
  func scanEach(from start: [UInt8], to end: [UInt8], _ visit: (KeyValue) throws -> Void) throws {
    try scan(from: start, to: end, visitingWhile: { pair in
      try visit(pair)
      return true
    })
  }

  /// The shared bounded-or-unbounded scan implementation.
  private func scan(from start: [UInt8], below end: [UInt8]?, visitingWhile visit: (KeyValue) throws -> Bool) throws {
    if let end, !KeyOrder.precedes(start, end) { return }
    var arrays: [[Entry]] = [memory.entries(from: start, below: end, at: sequence)]
    for held in frozen { arrays.append(held.memory.entries(from: start, below: end, at: sequence)) }
    let cache = scanCache
    var merge = MergedScan(arrays: arrays, tables: tables, from: start, to: end, snapshot: sequence)
    while let pair = try merge.next(cache: cache) {
      guard try visit(pair) else { return }
    }
  }

  /// Reads visible key/value pairs in `[start, end)` in key order.
  func scanPairs(from start: [UInt8], to end: [UInt8]) throws -> [KeyValue] {
    var result: [KeyValue] = []
    try scanEach(from: start, to: end) { result.append($0) }
    return result
  }

  private func find(_ key: [UInt8], cache: KeptBlocks) throws -> [UInt8]? {
    if let version = memory.find(key, at: sequence) { return value(of: version) }
    for held in frozen.reversed() {
      if let version = held.memory.find(key, at: sequence) { return value(of: version) }
    }
    for table in tables where table.record.covers(key) {
      if let version = try table.find(key, at: sequence, cache: cache) {
        return value(of: version)
      }
    }
    return nil
  }

  private func value(of version: Version) -> [UInt8]? {
    if case .put(let bytes) = version { return bytes }
    return nil
  }
}

extension Store {
  /// Captures the current committed state for reads performed outside the
  /// store actor.
  func readSnapshot() throws -> StoreReadSnapshot {
    try ensureOpen()
    let pins = readPins ?? PinnedTables(tables)
    readPins = pins
    return StoreReadSnapshot(memory: memory, frozen: frozen, pins: pins, sequence: manifest.lastSequence, pointCache: cache, scanCache: scanCache)
  }
}

/// One read pin on every table of a store's table list, shared by all the
/// read snapshots taken while that list stands.
///
/// A snapshot used to pin and unpin each table itself, under each table's
/// lock: hundreds of lock round trips per point read on a store of hundreds
/// of tables, taken inside the store actor and contended by every reader
/// releasing its own. Under 400 concurrent clients Cairn's server spent more
/// time waiting on those locks than reading (2026-12-07). Now the pins are
/// taken once per table list, and a snapshot only retains this object; the
/// tables are released when the store has moved on to a new list and the
/// last snapshot of this one is gone.
final class PinnedTables: @unchecked Sendable {
  let tables: [SortedTable]

  init(_ tables: [SortedTable]) {
    self.tables = tables
    for table in tables { table.pinForRead() }
  }

  deinit {
    for table in tables { table.unpinForRead() }
  }
}
