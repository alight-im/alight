import Foundation

/// Finding damaged sorted tables and salvaging what is still readable in one.
///
/// Both work on a database directory no store has open, holding its lock: a
/// table whose filter or index block is damaged cannot be opened by a
/// ``Store`` at all, so they open each table on its own and tolerate an
/// unreadable filter, which only speeds up reads.
extension Store {
  /// Reads every block of every sorted table the manifest names and reports
  /// each table with a part it cannot read. Changes nothing.
  ///
  /// - Parameter directory: A database directory no store has open.
  /// - Throws: `KwiftDBError.io` when the directory is open elsewhere or a
  ///   file cannot be read at all.
  public static func damagedTables(in directory: URL) throws -> [DamagedTable] {
    try withDirectoryLock(directory) {
      let manifest = try ManifestFile.load(from: directory)
      var damaged: [DamagedTable] = []
      for record in manifest.tables {
        if let report = try inspect(record, in: directory) { damaged.append(report) }
      }
      return damaged
    }
  }

  /// Replaces sorted table `number` with a new table holding every entry of
  /// its readable data blocks, with a freshly built filter, and keeps the
  /// damaged file beside the database as `<number>.table.corrupt`; nothing is
  /// deleted.
  ///
  /// The new table takes the damaged one's level and lies inside its key
  /// range, so the level's tables stay disjoint, and entries keep their
  /// sequence numbers. When only the filter was damaged nothing is lost. The
  /// entries of unreadable data blocks are lost: where a deeper table holds
  /// an older version of one of their keys, that older version becomes
  /// visible again. The report bounds the keys affected.
  ///
  /// - Parameters:
  ///   - number: The table's file number, as in `<number>.table`.
  ///   - directory: A database directory no store has open.
  /// - Throws: `KwiftDBError.io` when the manifest names no such table, the
  ///   table is intact, or a file operation fails; `KwiftDBError.corruptStorage`
  ///   when even the table's footer is unreadable.
  public static func salvageTable(number: String, in directory: URL) throws -> DamagedTable {
    try withDirectoryLock(directory) {
      var manifest = try ManifestFile.load(from: directory)
      guard let record = manifest.tables.first(where: { "\($0.number)" == number }) else {
        throw KwiftDBError.io("the manifest names no table \(number)")
      }
      let (kept, report) = try readable(record, in: directory)
      guard report.filterFailure != nil || report.indexFailure != nil || !report.lost.isEmpty else {
        throw KwiftDBError.io("table \(number) reads cleanly; there is nothing to salvage")
      }

      // Never reuse a number a file in the directory already has.
      try advanceNextFile(&manifest, past: directory)
      manifest.tables.removeAll { $0.number == record.number }
      if !kept.isEmpty {
        let newNumber = manifest.takeFileNumber()
        let written = try SortedTable.write(entries: kept, level: record.level, number: newNumber, at: tableURL(directory, number: newNumber))
        try SortedTable.readBack(written.record, at: tableURL(directory, number: newNumber))
        manifest.tables.append(written.record)
      }
      manifest.tables = sortedRecords(manifest.tables)
      try ManifestFile.store(manifest, in: directory)

      let source = tableURL(directory, number: record.number)
      let corrupt = directory.appending(path: "\(record.number).table.corrupt", directoryHint: .notDirectory)
      do { try FileManager.default.moveItem(at: source, to: corrupt) }
      catch { throw KwiftDBError.io("could not move \(source.path) to \(corrupt.path): \(error)") }
      try synchronizeDirectory(directory)
      return report
    }
  }

  /// Opens one table tolerating a bad filter and reads every data block.
  private static func inspect(_ record: TableRecord, in directory: URL) throws -> DamagedTable? {
    let report = try readable(record, in: directory, keepingEntries: false).report
    let damaged = report.filterFailure != nil || report.indexFailure != nil || !report.lost.isEmpty
    return damaged ? report : nil
  }

  /// Every readable entry of a table and what could not be read. A table
  /// whose index is unreadable has its blocks recovered by walking the file
  /// (``SortedTableRecovery``).
  private static func readable(
    _ record: TableRecord, in directory: URL, keepingEntries: Bool = true
  ) throws -> (entries: [Entry], report: DamagedTable) {
    let url = tableURL(directory, number: record.number)
    let table: SortedTable
    do {
      table = try SortedTable.open(record: record, at: url, toleratingFilter: true)
    } catch let error as KwiftDBError {
      guard case .corruptStorage = error else { throw error }
      let recovered = try SortedTableRecovery.recover(at: url, keepingEntries: keepingEntries)
      var lost: [LostBlock] = []
      if recovered.stoppedAt < recovered.dataEnd {
        lost.append(LostBlock(
          block: recovered.blocks,
          keysAfter: recovered.lastKey ?? record.smallest,
          firstIsInclusive: recovered.lastKey == nil,
          lastKey: record.largest,
          reason: "no block ends between byte \(recovered.stoppedAt) and the data's end at \(recovered.dataEnd)"))
      }
      return (recovered.entries, DamagedTable(
        number: "\(record.number)", level: record.level, blocks: recovered.blocks + lost.count,
        filterFailure: nil, lost: lost, indexFailure: "\(error)"))
    }
    let cache = KeptBlocks(count: 1)
    var entries: [Entry] = []
    var lost: [LostBlock] = []
    do {
      for block in 0..<table.blockCount {
        do {
          let decoded = try table.entries(inBlock: block, cache: cache)
          if keepingEntries { entries.append(contentsOf: decoded) }
        } catch let error as KwiftDBError {
          guard case .corruptStorage = error else { throw error }
          lost.append(lostBlock(block, of: table, reason: "\(error)"))
        }
      }
      try table.close()
    } catch {
      try table.close()
      throw error
    }
    return (entries, DamagedTable(
      number: "\(record.number)", level: record.level, blocks: table.blockCount,
      filterFailure: table.filterFailure, lost: lost))
  }

  private static func lostBlock(_ block: Int, of table: SortedTable, reason: String) -> LostBlock {
    LostBlock(
      block: block,
      keysAfter: block == 0 ? table.record.smallest : table.lastKey(ofBlock: block - 1),
      firstIsInclusive: block == 0,
      lastKey: table.lastKey(ofBlock: block),
      reason: reason)
  }

  /// Moves the manifest's next file number past every numbered file in the
  /// directory, as recovery does.
  private static func advanceNextFile(_ manifest: inout Manifest, past directory: URL) throws {
    let names: [String]
    do { names = try FileManager.default.contentsOfDirectory(atPath: directory.path) }
    catch { throw KwiftDBError.io("could not list \(directory.path): \(error)") }
    for name in names {
      let parts = name.split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count >= 2, parts[1] == "log" || parts[1] == "table",
            !parts[0].isEmpty, parts[0].allSatisfy(\.isNumber) else { continue }
      let number = try DatabaseUInt(String(parts[0]))
      if !(number < manifest.nextFile) { manifest.nextFile = number.incremented() }
    }
  }

  private static func withDirectoryLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
    let lock = try StoreDirectoryLock(directory: directory)
    let result: T
    do {
      result = try body()
    } catch let bodyError {
      do { try lock.close() } catch let closeError {
        throw KwiftDBError.io("\(bodyError); and releasing the lock on \(directory.path) failed: \(closeError)")
      }
      throw bodyError
    }
    try lock.close()
    return result
  }
}

/// A sorted table with parts that cannot be read.
public struct DamagedTable: Sendable, Equatable {
  /// The table's file number, as in `<number>.table`.
  public var number: String
  /// The table's compaction level.
  public var level: Int
  /// How many data blocks the table has (zero when it cannot be opened).
  public var blocks: Int
  /// Why the filter block cannot be read, when it cannot. A filter only
  /// speeds up reads; salvage rebuilds it with nothing lost.
  public var filterFailure: String?
  /// The data blocks that cannot be read.
  public var lost: [LostBlock]
  /// Why the index cannot be read, when it cannot. The data blocks are then
  /// found by walking the file, and `blocks` counts the recovered ones plus
  /// one for the lost remainder.
  public var indexFailure: String?

  /// Creates a report.
  public init(number: String, level: Int, blocks: Int, filterFailure: String?, lost: [LostBlock], indexFailure: String? = nil) {
    self.number = number
    self.level = level
    self.blocks = blocks
    self.filterFailure = filterFailure
    self.lost = lost
    self.indexFailure = indexFailure
  }
}

/// One unreadable data block and the keys it held.
public struct LostBlock: Sendable, Equatable {
  /// The block's position in its table.
  public var block: Int
  /// The block's keys come after this one (or start at it, for the first
  /// block: see `firstIsInclusive`).
  public var keysAfter: [UInt8]
  /// Whether `keysAfter` is itself among the block's keys.
  public var firstIsInclusive: Bool
  /// The block's last key, inclusive.
  public var lastKey: [UInt8]
  /// Why the block cannot be read.
  public var reason: String
}
