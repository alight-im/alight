import Foundation

/// One piece of storage upkeep: a frozen memory table to write out, or tables
/// to merge one level down.
///
/// The store plans a job from its state, the job writes its new tables from
/// inputs that no longer change (a frozen memory table, immutable table files),
/// and the store installs the result. Writing is the expensive part, and it
/// needs nothing from the store, so it runs off the store's actor while reads
/// and writes go on.
struct MaintenanceJob: Sendable {
  enum Work: Sendable {
    /// Writes a frozen memory table as one level-0 table.
    case flush(MemoryTable)
    /// Merges `inputs` into tables at the job's level, keeping each key's
    /// newest version and dropping every deletion that no table in
    /// `shadowing` needs it to hide.
    case compact(inputs: [TableRecord], shadowing: [TableRecord])
    /// Merges level-0 `inputs`, the newest level-0 tables, into one
    /// level-0 table, keeping every deletion: older tables may still hold
    /// what they hide. It costs what those tables hold, never what the
    /// levels below hold, so it keeps level 0 small while a long compaction
    /// into level 1 runs (``Store/nextJob(lane:)``).
    case mergeLevelZero(inputs: [TableRecord])
  }

  /// The tables the job replaces; none for a flush.
  var inputs: [TableRecord] {
    switch work {
    case .flush: []
    case .compact(let inputs, _), .mergeLevelZero(let inputs): inputs
    }
  }

  let work: Work
  /// The level the new tables join.
  let level: Int
  /// File numbers reserved for the new tables, used in order.
  let numbers: [DatabaseUInt]
  let directory: URL
  /// Where compaction cuts its output tables.
  var tableBytes: Int = Tuning.tableBytes

  /// Writes the job's tables, synchronized, and returns them.
  func run() throws -> [WrittenTable] {
    switch work {
    case .flush(let memory):
      guard !memory.isEmpty, let number = numbers.first else { return [] }
      return [try write(memory.entries, number: number)]
    case .compact(let inputs, let shadowing):
      return try compact(inputs, shadowing: shadowing)
    case .mergeLevelZero(let inputs):
      return try merge(inputs)
    }
  }

  /// The job's name in reports: `flush` or `compaction`.
  var operationName: String {
    switch work {
    case .flush: "flush"
    case .compact: "compaction"
    case .mergeLevelZero: "level-0 merge"
    }
  }

  /// Runs ``run()`` off the caller's actor.
  @concurrent func runConcurrently() async throws -> [WrittenTable] { try run() }

  /// Merges level-0 `inputs` into one table, streamed: it holds a block
  /// of output at a time, however large the inputs, and keeps every
  /// key's newest version, deletions included.
  private func merge(_ inputs: [TableRecord]) throws -> [WrittenTable] {
    guard let number = numbers.first else { return [] }
    let tables = try inputs.map {
      try SortedTable.open(record: $0, at: Store.tableURL(directory, number: $0.number), toleratingFilter: true)
    }
    defer { for table in tables { try? table.close() } }
    var cursors = tables.map(TableCursor.init)
    let cache = KeptBlocks()
    var lastKey: [UInt8]?
    let url = Store.tableURL(directory, number: number)
    let artifact = try SortedTable.write(level: level, number: number, at: url) {
      while let index = try Self.smallest(&cursors, cache: cache) {
        guard let entry = try cursors[index].current(cache: cache) else { return nil }
        cursors[index].advance()
        if entry.key == lastKey { continue }
        lastKey = entry.key
        return entry
      }
      return nil
    }
    try SortedTable.readBack(artifact.record, at: url)
    return [WrittenTable(record: artifact.record, size: artifact.size)]
  }

  private func compact(_ inputs: [TableRecord], shadowing: [TableRecord]) throws -> [WrittenTable] {
    let tables = try inputs.map {
      try SortedTable.open(record: $0, at: Store.tableURL(directory, number: $0.number), toleratingFilter: true)
    }
    let shadows = try shadowing.map {
      try SortedTable.open(record: $0, at: Store.tableURL(directory, number: $0.number), toleratingFilter: true)
    }
    defer {
      for table in tables { try? table.close() }
      for table in shadows { try? table.close() }
    }
    var cursors = tables.map(TableCursor.init)
    let smallestInput = inputs.map(\.smallest).min { $0.lexicographicallyPrecedes($1) } ?? []
    var shadowKeys = ShadowKeys(tables: shadows, from: smallestInput)
    let cache = KeptBlocks()
    let shadowCache = KeptBlocks()
    var written: [WrittenTable] = []
    var pending: [Entry] = []
    var pendingBytes = 0
    var nextNumber = numbers.startIndex

    func cut() throws {
      guard !pending.isEmpty else { return }
      // The reservation covers the expected output; a larger one keeps
      // writing into its last table rather than running out of names.
      let number = numbers[min(nextNumber, numbers.count - 1)]
      written.append(try write(pending, number: number))
      nextNumber += 1
      pending.removeAll(keepingCapacity: true)
      pendingBytes = 0
    }

    // Merge by key ascending, newest version first; the first version of a
    // key is the one to keep.
    var lastKey: [UInt8]?
    while let index = try Self.smallest(&cursors, cache: cache) {
      guard let entry = try cursors[index].current(cache: cache) else { break }
      cursors[index].advance()
      if entry.key == lastKey { continue }
      lastKey = entry.key
      if case .delete = entry.version, !(try shadowKeys.contains(entry.key, cache: shadowCache)) { continue }
      // Cut only between keys, and never in the last reserved table.
      if pendingBytes >= tableBytes, nextNumber < numbers.count - 1 { try cut() }
      pending.append(entry)
      pendingBytes += entry.key.count + entry.version.valueByteCount + Tuning.entryOverhead
    }
    try cut()
    return written
  }

  /// A forward merge over the deeper tables whose keys a compaction input
  /// can shadow. Input keys arrive ascending, so each shadow cursor advances
  /// through its sorted table once; checking a tombstone costs no point reads
  /// and the whole check stays linear in the compaction plus overlap size.
  private struct ShadowKeys {
    var cursors: [TableCursor]

    init(tables: [SortedTable], from start: [UInt8]) {
      cursors = tables.map { TableCursor($0, from: start) }
    }

    /// Whether any deeper table physically holds `key`, so its deletion
    /// still has something to hide. `key` must never decrease between calls.
    mutating func contains(_ key: [UInt8], cache: KeptBlocks) throws -> Bool {
      var found = false
      for index in cursors.indices {
        while let entry = try cursors[index].current(cache: cache) {
          if entry.key.lexicographicallyPrecedes(key) {
            cursors[index].advance()
            continue
          }
          if entry.key == key { found = true }
          break
        }
      }
      return found
    }
  }

  /// The cursor whose current entry comes first, or nil when all are done.
  private static func smallest(_ cursors: inout [TableCursor], cache: KeptBlocks) throws -> Int? {
    var best: Int?
    var bestEntry: Entry?
    for index in cursors.indices {
      guard let entry = try cursors[index].current(cache: cache) else { continue }
      if let current = bestEntry, !entry.precedes(key: current.key, sequence: current.sequence) { continue }
      best = index
      bestEntry = entry
    }
    return best
  }

  private func write(_ entries: [Entry], number: DatabaseUInt) throws -> WrittenTable {
    let url = Store.tableURL(directory, number: number)
    let artifact = try SortedTable.write(entries: entries, level: level, number: number, at: url)
    try SortedTable.readBack(artifact.record, at: url)
    return WrittenTable(record: artifact.record, size: artifact.size)
  }
}
