import Foundation

/// A consistent, immutable view of one committed store state.
///
/// Capturing a snapshot is an actor-turn-sized copy of the memory-table
/// references and table list. The point reads and scans below then run outside
/// both the database and store actors, so concurrent readers use the machine's
/// cores instead of queueing behind compactions, writes and one another.
/// Sorted tables are immutable; pins keep retired tables' files open until the
/// last snapshot using them is released.
final class StoreReadSnapshot: @unchecked Sendable {
  private let memory: MemoryTable
  private let frozen: [FrozenMemory]
  private let tables: [SortedTable]
  private let sequence: DatabaseUInt
  private let pointCache: KeptBlocks
  private let scanCache: KeptBlocks

  init(memory: MemoryTable, frozen: [FrozenMemory], tables: [SortedTable], sequence: DatabaseUInt, pointCache: KeptBlocks, scanCache: KeptBlocks) {
    self.memory = memory
    self.frozen = frozen
    self.tables = tables
    self.sequence = sequence
    self.pointCache = pointCache
    self.scanCache = scanCache
    for table in tables { table.pinForRead() }
  }

  deinit {
    for table in tables { table.unpinForRead() }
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
    guard KeyOrder.precedes(start, end) else { return }
    var arrays: [[Entry]] = [memory.entries(from: start, to: end, at: sequence)]
    for held in frozen { arrays.append(held.memory.entries(from: start, to: end, at: sequence)) }
    let cache = scanCache
    var merge = MergedScan(arrays: arrays, tables: tables, from: start, to: end, snapshot: sequence)
    while let pair = try merge.next(cache: cache) {
      guard try visit(pair) else { return }
    }
  }

  /// Visits every visible pair in `[start, end)` in key order.
  func scanEach(from start: [UInt8], to end: [UInt8], _ visit: (KeyValue) throws -> Void) throws {
    try scan(from: start, to: end, visitingWhile: { pair in
      try visit(pair)
      return true
    })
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
    return StoreReadSnapshot(memory: memory, frozen: frozen, tables: tables, sequence: manifest.lastSequence, pointCache: cache, scanCache: scanCache)
  }
}
